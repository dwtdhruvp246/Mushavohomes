const assert = require('node:assert/strict');
const { test } = require('node:test');
const { randomUUID } = require('node:crypto');
const gateway = import('../supabase/functions/currency-rates/handler.mjs');
const start = Date.parse('2026-12-16T12:00:00Z');
const hour = 3600000;
const reservation = 24 * hour + 60000;
const config = {
  SUPABASE_URL:'https://qa.example.invalid',
  SUPABASE_ANON_KEY:'example-public',
  SUPABASE_SERVICE_ROLE_KEY:'example-server',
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
    now:start, env:{...config}, calls:[], attempts:0, nextAt:0, cached:null,
    authorize:() => Response.json(true),
    provider:() => Response.json(snapshot(state.now)),
    claim() {
      let claim_id = null;
      if (state.now >= state.nextAt) {
        state.nextAt = state.now + reservation;
        state.owner = claim_id = randomUUID();
      }
      return Response.json({claim_id, snapshot:state.cached});
    },
    save({p_claim_id, p_snapshot}) {
      if (p_claim_id !== state.owner) return Response.json(false);
      state.cached = p_snapshot;
      return Response.json(true);
    }
  };
  // Each invocation constructs an independent worker with the same database.
  state.worker = () => makeHandler(name => state.env[name], async (url, init) => {
    state.calls.push({url:String(url), ...init});
    switch (new URL(url).pathname) {
      case '/rest/v1/rpc/can_use_currency_rates': return state.authorize();
      case '/rest/v1/rpc/claim_daily_currency_rates': return state.claim();
      case '/rest/v1/rpc/save_daily_currency_rates': return state.save(JSON.parse(init.body));
      case '/v3/latest':
        state.attempts++;
        return state.provider();
      default: throw new Error('Unexpected request');
    }
  }, () => state.now);
  state.handle = state.worker();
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
  assert.equal(state.calls.length, 10);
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
  const [check, claim, provider, save] = state.calls;
  assert.equal(check.url, config.SUPABASE_URL + '/rest/v1/rpc/can_use_currency_rates');
  assert.equal(check.headers.authorization, 'Bearer example-user');
  assert.equal(check.headers.apikey, 'example-public');
  assert.equal(check.body, '{}');
  assert.equal(provider.url, 'https://api.currencyapi.com/v3/latest?base_currency=USD&type=fiat');
  assert.deepEqual(provider.headers, {apikey:'example-provider'});
  assert.equal(provider.redirect, 'error');
  assert.equal(provider.body, undefined);
  assert.equal(claim.url, config.SUPABASE_URL + '/rest/v1/rpc/claim_daily_currency_rates');
  assert.equal(claim.body, '{}');
  assert.equal(save.url, config.SUPABASE_URL + '/rest/v1/rpc/save_daily_currency_rates');
  assert.deepEqual(JSON.parse(save.body), {
    p_claim_id:state.owner, p_snapshot:{asOf:new Date(start).toISOString(), rates:{USD:1,ZAR:18,EUR:0.9}}
  });
  for (const rpc of [claim, save]) {
    assert.equal(rpc.method,'POST');
    assert.equal(rpc.redirect,'error');
    assert.equal(rpc.cache,'no-store');
    assert.deepEqual(rpc.headers,{
      authorization:'Bearer example-server', apikey:'example-server', 'Content-Type':'application/json'
    });
  }
});

test('concurrent users on different workers share a single daily attempt and cannot force a refresh', async () => {
  const state = await setup();
  let release;
  const waiting = new Promise(resolve => { release = resolve; });
  state.provider = async () => {
    await waiting;
    return Response.json(snapshot(state.now));
  };
  const other = () => request({currencies:['EUR']}, 'Bearer another-user');
  const pending = Promise.all([state.handle(request()), state.handle(other())]);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(state.attempts, 1);
  // Another worker races while the first snapshot is still being prepared.
  assert.equal((await state.worker()(other())).status, 503);
  release();
  const [first, second] = await pending;
  assert.deepEqual((await first.json()).rates, {USD:1,ZAR:18});
  assert.deepEqual((await second.json()).rates, {USD:1,EUR:0.9});
  for (const elapsed of [0, 5 * hour, 24 * hour, reservation - 1]) {
    state.now = start + elapsed;
    const cached = await state.worker()(other());
    assert.deepEqual(await cached.json(), {
      base:'USD', asOf:new Date(start).toISOString(), rates:{USD:1,EUR:0.9}
    });
    assert.equal(state.attempts, 1);
  }
  state.now = start + reservation;
  const responses = await Promise.all(Array.from({length:12}, () => state.worker()(other())));
  assert.equal(state.attempts, 2);
  assert.ok(responses.every(response => response.status === 200));
  assert.equal(state.cached.asOf, new Date(state.now).toISOString());
});

test('a failed refresh preserves the original timestamp and cannot extend a quote beyond 48 hours', async () => {
  const state = await setup();
  assert.equal((await state.handle(request())).status, 200);
  state.now += reservation;
  state.provider = () => new Response('private error', {status:429});
  for (const elapsed of [reservation, 48 * hour - 1]) {
    state.now = start + elapsed;
    const old = await state.worker()(request());
    assert.deepEqual(await old.json(), {
      base:'USD', asOf:new Date(start).toISOString(), rates:{USD:1,ZAR:18}
    });
  }
  state.now = start + 48 * hour;
  assert.equal((await state.worker()(request())).status, 503);
  assert.equal(state.attempts, 2);
  state.provider = () => Response.json(snapshot(state.now));
  state.now = start + 2 * reservation;
  assert.equal((await state.worker()(request())).status, 200);
  assert.equal(state.attempts, 3);
});

test('provider failures consume the reservation without leaking details or retrying on a cold start', async () => {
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
    const state = await setup();
    state.provider = bad;
    const response = await state.handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), {error:'Rates unavailable'});
    state.now += 24 * hour;
    assert.equal((await state.worker()(request())).status, 503);
    assert.equal(state.attempts, 1);
    assert.equal(state.cached, null);
  }
});

test('missing configuration cannot reserve an attempt, malformed or delayed claims cannot spend one', async () => {
  for (const key of ['CURRENCYAPI_KEY','SUPABASE_SERVICE_ROLE_KEY']) {
    const state = await setup();
    delete state.env[key];
    assert.equal((await state.handle(request())).status, 503);
    assert.equal(state.calls.length, 1);
  }
  const claim_id = randomUUID();
  for (const reply of [
    null, {}, {claim_id}, {claim_id:null,snapshot:null}, {claim_id:true,snapshot:null},
    {claim_id:'00000000-0000-0000-0000-000000000000',snapshot:null},
    {claim_id,snapshot:null,extra:'unexpected'}, {claim_id,snapshot:{asOf:'bad',rates:{USD:1,ZAR:2}}},
    {claim_id,snapshot:{asOf:new Date(start).toISOString(),rates:{USD:1,ZAR:-2}}},
    {claim_id:null,snapshot:{asOf:new Date(start + hour).toISOString(),rates:{USD:1,ZAR:18}}}
  ]) {
    const state = await setup();
    state.claim = () => Response.json(reply);
    assert.equal((await state.handle(request())).status, 503);
    assert.equal(state.attempts, 0);
  }
  for (const delay of [-1,30000,65000]) {
    const state = await setup();
    state.claim = () => {
      state.now += delay;
      return Response.json({claim_id,snapshot:null});
    };
    assert.equal((await state.handle(request())).status, 503);
    assert.equal(state.attempts, 0);
  }
});

test('failed database checks and rejected saves never produce an unconfirmed rate or retry the provider', async () => {
  for (const operation of ['claim','save']) {
    for (const failure of [
      () => { throw new Error('example-server'); },
      () => new Response('private error',{status:500}),
      () => new Response('invalid json'),
      () => Response.json(false),
      () => Response.json('true')
    ]) {
      const state = await setup();
      state[operation] = failure;
      for (let i=0; i<2; i++) {
        const response = await state.worker()(request());
        assert.equal(response.status, 503);
        assert.deepEqual(await response.json(), {error:'Rates unavailable'});
      }
      assert.equal(state.attempts, operation === 'claim' ? 0 : 1);
    }
  }
});
