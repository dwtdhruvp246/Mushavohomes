const assert = require('node:assert/strict');
const { test } = require('node:test');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const gateway = import('../supabase/functions/private-download/handler.mjs');

const config = {
  SUPABASE_URL: 'https://qa.example.invalid',
  SUPABASE_ANON_KEY: 'example-public',
  SUPABASE_SERVICE_ROLE_KEY: 'example-server'
};
const file = { bucket: 'lease-documents', path: 'a1/b2/Example 1.pdf' };
const bytes = '%PDF-1.7 test';
const request = (body = file, method = 'POST', token = 'Bearer example-caller') =>
  new Request('https://qa.example.invalid/functions/v1/private-download', {
    method,
    headers: { authorization: token, 'Content-Type': 'application/json' },
    body: method === 'POST' ? JSON.stringify(body) : undefined
  });

async function setup(...responses) {
  const { makeHandler } = await gateway;
  const calls = [];
  const handle = makeHandler(k => config[k], async (url, init) => {
    calls.push({ url, ...init });
    const result = responses.shift();
    if (result instanceof Error) throw result;
    assert.ok(result instanceof Response);
    return result;
  });
  return { calls, handle };
}

test('private downloads reject unsupported requests without contacting Storage', async () => {
  const { calls, handle } = await setup();
  const preflight = await handle(request(file,'OPTIONS',''));
  assert.equal(preflight.status,204);
  assert.match(preflight.headers.get('Access-Control-Allow-Headers'),/cache-control/);
  assert.equal((await handle(request(file,'GET'))).status,405);
  assert.equal((await handle(request(file,'POST',''))).status,401);
  for (const invalid of [
    null, { ...file, bucket:'listing-photos' }, { ...file, versionId:'x' },
    ...['a/b/..','a/b/.','a/b/a%2Fb','a/b/c?versionId=1','https://example.invalid/c',
        'a/b/c/d','a/b/c#fragment','a/b/c\n','a/b/' + 'x'.repeat(4200)].map(path => ({...file,path}))
  ]) assert.equal((await handle(request(invalid))).status,400);
  assert.equal(calls.length,0);
});

test('only an explicit true decision for the caller can reach the server-side file request', async () => {
  for (const [response,code] of [
    [Response.json(false),403], [Response.json('true'),403], [Response.json(null),403],
    [new Response(null,{status:401}),401], [new Response(null,{status:403}),403],
    [new Response(null,{status:500}),503], [new Error('upstream error'),503]
  ]) {
    const {calls,handle} = await setup(response);
    const out = await handle(request());
    assert.equal(out.status,code);
    assert.equal(calls.length,1);
    assert.equal(calls[0].headers.authorization,'Bearer example-caller');
    assert.match(out.headers.get('cache-control'),/no-store/);
    assert.deepEqual(await out.json(),{error:'File unavailable'});
  }
});

test('private responses are bounded, uncached attachments and recheck permissions on every request', async () => {
  const object = () => new Response(bytes,{headers:{
    'cache-control':'public, max-age=86400', 'set-cookie':'test=private', 'etag':'upstream'
  }});
  const yes = () => Response.json(true);
  const { calls,handle } = await setup(yes(),object(),yes(),yes(),object(),yes(),Response.json(false));
  for (let i=0;i<2;i++) {
    const res = await handle(request());
    assert.equal(res.status,200);
    assert.equal(await res.text(),bytes);
    assert.equal(res.headers.get('content-type'),'application/octet-stream');
    assert.equal(res.headers.get('content-disposition'),'attachment');
    assert.match(res.headers.get('cache-control'),/no-store/);
    assert.equal(res.headers.get('cdn-cache-control'),'no-store');
    assert.equal(res.headers.get('set-cookie'),null);
    assert.equal(res.headers.get('etag'),null);
  }
  assert.equal((await handle(request())).status,403);
  assert.equal(calls.length,7);
  for (const [i,c] of calls.entries()) {
    assert.equal(c.url.origin, config.SUPABASE_URL);
    assert.equal(c.redirect,'error');
    if (i===1 || i===4) {
      assert.equal(c.headers.authorization,'Bearer example-server');
      assert.equal(c.url.pathname,'/storage/v1/object/authenticated/lease-documents/a1/b2/Example%201.pdf');
      assert.ok(c.url.searchParams.get('cacheNonce'));
    } else {
      assert.equal(c.url.pathname,'/rest/v1/rpc/can_download_private_file');
      assert.equal(c.headers.authorization,'Bearer example-caller');
      assert.equal(c.headers.apikey,'example-public');
      assert.deepEqual(JSON.parse(c.body),{p_bucket:file.bucket,p_key:file.path});
    }
  }
  assert.notEqual(calls[1].url.search,calls[4].url.search);
});

test('a file is withheld if permission changes during retrieval or the upstream fails', async () => {
  for (const [object,code] of [
    [new Response(bytes),403], [new Response(null,{status:404}),404],
    [new Response(bytes,{headers:{'Content-Length':'30000000'}}),413],
    [new Error('internal credentials'),503]
  ]) {
    const { handle } = await setup(Response.json(true),object,Response.json(false));
    const out = await handle(request());
    assert.equal(out.status,code);
    assert.deepEqual(await out.json(),{error:'File unavailable'});
  }
  assert.doesNotMatch(readFileSync(resolve(__dirname,'../scripts/public-files.json'),'utf8'),/supabase\/functions/);
});
