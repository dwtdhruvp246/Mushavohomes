const assert = require('node:assert/strict');
const { test } = require('node:test');
const gateway = import('../supabase/functions/currency-rates/handler.mjs');
const start = Date.parse('2026-12-16T12:00:00Z');
const hour = 3600000;
const config = {
  SUPABASE_URL:'https://qa.example.invalid',
  SUPABASE_ANON_KEY:'example-public',
  CURRENCYAPI_KEY:'example-provider'
};
const request = (body = {currencies:['USD','ZAR']}, token = 'Bearer example-user', method = 'POST') =>
  new Request(config.SUPABASE_URL + '/functions/v1/currency-rates', {
    method, headers:{authorization:token, 'Content-Type':'application/json'},
    body:method === 'POST' ? JSON.stringify(body) : undefined
  });
const snapshot = (at = start) => ({
  meta:{last_updated_at:new Date(at).toISOString(), base_currency:'USD'},
  data:{USD:{code:'USD',value:1}, ZAR:{code:'ZAR',value:18}, EUR:{code:'EUR',value:0.9}}
});

async function setup() {
  const { makeHandler } = await gateway;
  const state = {
    now:start, env:{...config}, calls:[],
    authorize:() => Response.json(true),
    provider:() => Response.json(snapshot())
  };
  state.handle = makeHandler(name => state.env[name], async (url, init) => {
    state.calls.push({url:String(url), ...init});
    return String(url).startsWith(config.SUPABASE_URL) ? state.authorize() : state.provider();
  }, () => state.now);
  return state;
}

test('only signed POSTs with a bounded list of currency codes reach the database', async () => {
  const { handle, calls } = await setup();
  const preflight = await handle(request({}, '', 'OPTIONS'));
  assert.equal(preflight.status, 204);
  assert.match(preflight.headers.get('Access-Control-Allow-Headers'), /authorization/);
  assert.equal((await handle(request({}, '', 'GET'))).status, 405);
  assert.equal((await handle(request(undefined, ''))).status, 401);
  for (const input of [null, {}, {currencies:[]}, {currencies:['ZAR'], amount:500},
    {currencies:['USD'], landlord_id:'someone-else'}, {currencies:Array(201).fill('USD')},
    ...['usd', 'U$D', 'USD\n', 'x'.repeat(3000), 123, null].map(code => ({currencies:[code]}))
  ]) {
    assert.equal((await handle(request(input))).status, 400);
  }
  assert.equal(calls.length, 0);
});

test('the caller needs an explicit entitlement before provider access, including on a warm cache', async () => {
  const state = await setup();
  assert.equal((await state.handle(request())).status, 200);
  for (const [decision, status] of [
    [Response.json(false),403], [Response.json('true'),403], [Response.json(null),403],
    [new Response(null,{status:401}),401], [new Response(null,{status:403}),403],
    [new Response(null,{status:500}),503]
  ]) {
    state.authorize = () => decision;
    const response = await state.handle(request(undefined, 'Bearer other-caller'));
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), {error:'Rates unavailable'});
    assert.equal(state.calls.at(-1).headers.authorization, 'Bearer other-caller');
  }
  assert.equal(state.calls.length, 8);
  const cold = await setup();
  cold.authorize = () => Response.json(false);
  assert.equal((await cold.handle(request())).status, 403);
  assert.equal(cold.calls.length, 1);
});

test('the provider gets only its own key and a fixed request, the caller gets only requested valid rates', async () => {
  const state = await setup();
  const feed = snapshot();
  delete feed.meta.base_currency; // Standard feed may omit the explicitly requested USD base.
  feed.data.GBP = {code:'JPY',value:99};
  feed.data.CAD = {code:'CAD',value:'1.25'};
  feed.data.KES = {code:'KES',value:0};
  feed.data.TZS = {code:'TZS',value:-5};
  state.provider = () => Response.json(feed);
  const response = await state.handle(request({currencies:['ZAR','ABC','CAD','GBP','KES','TZS']}));
  assert.equal(response.status, 200);
  assert.match(response.headers.get('cache-control'), /no-store/);
  assert.deepEqual(await response.json(), {
    base:'USD', asOf:new Date(start).toISOString(), rates:{USD:1,ZAR:18}
  });
  const [check, provider] = state.calls;
  assert.equal(check.url, config.SUPABASE_URL + '/rest/v1/rpc/can_use_currency_rates');
  assert.equal(check.headers.authorization, 'Bearer example-user');
  assert.equal(check.headers.apikey, 'example-public');
  assert.equal(check.body, '{}');
  assert.equal(provider.url, 'https://api.currencyapi.com/v3/latest?base_currency=USD&type=fiat');
  assert.deepEqual(provider.headers, {apikey:'example-provider'});
  assert.equal(provider.redirect, 'error');
  assert.equal(provider.body, undefined);
});

test('concurrent queries share a refresh and an old snapshot expires even during the cache period', async () => {
  const state = await setup();
  let release;
  const waiting = new Promise(resolve => { release = resolve; });
  state.provider = async () => {
    await waiting;
    return Response.json(snapshot(start - 48 * hour + 1000));
  };
  const pending = Promise.all([state.handle(request()), state.handle(request({currencies:['EUR']}))]);
  await new Promise(resolve => setImmediate(resolve));
  release();
  const [first, second] = await pending;
  assert.deepEqual((await first.json()).rates, {USD:1,ZAR:18});
  assert.deepEqual((await second.json()).rates, {USD:1,EUR:0.9});
  assert.equal(state.calls.length, 3);
  state.now += 1000;
  assert.equal((await state.handle(request())).status, 503);
  state.provider = () => Response.json(snapshot(state.now));
  assert.equal((await state.handle(request())).status, 200);
  state.now += hour;
  assert.equal((await state.handle(request())).status, 200);
  assert.equal(state.calls.length, 9);
});

test('missing configuration, outages and invalid snapshots fail closed without leaking provider details', async () => {
  const state = await setup();
  for (const bad of [
    () => { throw new Error('example-provider'); },
    () => new Response('example-provider', {status:429}),
    () => new Response('invalid json'),
    () => Response.json(snapshot(start - 49 * hour)),
    () => Response.json(snapshot(start + hour)),
    () => Response.json({...snapshot(), meta:{base_currency:'USD',last_updated_at:'bad'}}),
    () => Response.json({...snapshot(), meta:{...snapshot().meta, base_currency:'EUR'}}),
    () => Response.json({...snapshot(), data:{USD:{code:'USD',value:2},ZAR:{code:'ZAR',value:18}}}),
    () => Response.json({...snapshot(), data:{}})
  ]) {
    state.provider = bad;
    const response = await state.handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), {error:'Rates unavailable'});
  }
  const unconfigured = await setup();
  delete unconfigured.env.CURRENCYAPI_KEY;
  assert.equal((await unconfigured.handle(request())).status, 503);
  assert.equal(unconfigured.calls.length, 1);
});
