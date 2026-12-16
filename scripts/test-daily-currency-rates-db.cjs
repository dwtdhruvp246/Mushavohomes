// Disposable PostgreSQL only. No provider calls, keys or hosted database connections.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const migration = read('supabase/migrations/20261216173000_daily_currency_rates.sql').trim();
const table = 'mushavo_private.daily_currency_rates';
const denied = { code:'42501' };
const hour = 3600000;

test('a single daily provider reservation survives retries, deployment and failed updates', async t => {
  assert.ok(migration && read('rentradar_loop1_schema.sql').includes(migration)
    && read('existing_database_patch.sql').includes(migration));
  const db = new PGlite();
  t.after(() => db.close());
  const value = async (query, params=[]) => Object.values((await db.query(query,params)).rows[0])[0];
  const role = name => db.exec('reset role; set role '+name);
  const claim = () => value('select public.claim_daily_currency_rates()');
  const save = (id,snapshot) => value('select public.save_daily_currency_rates($1,$2::jsonb)',[id,JSON.stringify(snapshot)]);
  const state = async () => {
    await db.exec('reset role');
    const row = await value('select to_jsonb(s) from '+table+' s');
    await role('service_role');
    return row;
  };
  const replay = async () => {
    const before = await state();
    await db.exec('reset role');
    await db.exec(migration);
    assert.deepEqual(await state(),before);
  };
  const simulateDeadline = async interval => {
    await db.exec('reset role');
    await db.query('update '+table+' set next_attempt_at=clock_timestamp()+$1::interval',[interval]);
    await role('service_role');
  };
  const clock = () => value('select extract(epoch from clock_timestamp())::float8 * 1000');
  await db.exec(`
    create role anon; create role authenticated; create role service_role bypassrls;
    create role unrelated;
    create schema mushavo_private;
    grant usage on schema mushavo_private to anon,authenticated,service_role,unrelated;
    alter default privileges in schema public grant execute on functions to anon,authenticated,service_role;
    alter default privileges in schema mushavo_private grant all on tables to anon,authenticated,service_role;
  `);
  await db.exec(migration);
  const now = await clock();
  const quote = {asOf:new Date(now-hour).toISOString(),rates:{USD:1,ZAR:18.3,EUR:0.93}};

  await t.test('only the server can call either RPC and no client role can bypass them', async () => {
    assert.equal(await value("select relrowsecurity from pg_class where oid=$1::regclass",[table]),true);
    assert.equal(await value('select count(*)::int from '+table),1);
    await assert.rejects(db.exec('insert into '+table+'(singleton) values(false)'),{code:'23514'});
    for (const name of ['anon','authenticated','unrelated','service_role']) {
      await role(name);
      await assert.rejects(db.query('select * from '+table),denied);
      await assert.rejects(db.query("update "+table+" set next_attempt_at='-infinity'"),denied);
      if (name !== 'service_role') {
        await assert.rejects(claim(),denied);
        await assert.rejects(save(null,quote),denied);
      }
    }
  });

  // PGlite uses one database connection. Queue competing callers and verify that
  // only the first committed reservation can leave the database with a token.
  const start = await clock();
  const batch = await Promise.all(Array.from({length:24},claim));
  const winners = batch.filter(r=>r.claim_id);
  assert.equal(winners.length,1);
  const token = winners[0].claim_id;
  assert.match(token,/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/);
  assert.ok(batch.every(r=>r.snapshot===null));
  const reserved = await state();
  assert.ok(Date.parse(reserved.next_attempt_at) >= Math.floor(start)+24*hour+60000);
  assert.equal(reserved.claim_id,token);

  await t.test('a failed fetch cannot reopen the window, and late or malformed saves cannot replace the cache',async () => {
    await replay();
    assert.deepEqual(await claim(),{claim_id:null,snapshot:null});
    assert.equal(await save(null,quote),false);
    assert.equal(await save('10000000-0000-4000-8000-000000000000',quote),false);
    const many = {USD:1};
    for(let i=0;i<256;i++) many['A'+String.fromCharCode(65+Math.floor(i/26),65+i%26)]=1;
    for (const invalid of [
      null, [], {}, false, {...quote,extra:true}, {...quote,asOf:3},
      ...['2026-02-30T18:04:05Z','infinity','now',new Date(now-49*hour).toISOString(),
        new Date(now+hour).toISOString()].map(asOf=>({...quote,asOf})),
      ...[null,[],many,{USD:1},{GBP:2},{USD:2,GBP:1},{USD:'1',GBP:1},{USD:1,x:2},{USD:1,gbp:2},
        ...['2',null,{},0,-2,1e-21,1e21].map(GBP=>({USD:1,GBP}))].map(rates=>({...quote,rates}))
    ]) assert.equal(await save(token,invalid),false);
    assert.deepEqual(await state(),reserved);
    assert.equal(await save(token,quote),true);
    assert.deepEqual(await claim(),{claim_id:null,snapshot:quote});
    assert.equal(await save(token,quote),false);
    const saved = await state();
    assert.equal(saved.claim_id,null);
    assert.ok(Date.parse(saved.next_attempt_at)>=Date.parse(reserved.next_attempt_at));
    await replay();
  });

  await t.test('superseded tokens cannot write and a later completion extends the next permissible attempt',async () => {
    await simulateDeadline('-1 second');
    const failed = await claim();
    assert.ok(failed.claim_id && failed.claim_id!==token);
    assert.deepEqual(failed.snapshot,quote);
    await replay();
    assert.deepEqual(await claim(),{claim_id:null,snapshot:quote});
    await simulateDeadline('-1 second');
    assert.equal(await save(failed.claim_id,quote),false);
    const next = await claim();
    assert.ok(next.claim_id && next.claim_id!==failed.claim_id);
    assert.equal(await save(failed.claim_id,quote),false);
    assert.equal(await save(next.claim_id,{...quote,asOf:new Date(now-2*hour).toISOString()}),false);
    assert.deepEqual(await claim(),{claim_id:null,snapshot:quote});
    const latest = {...quote,asOf:new Date(now).toISOString()};
    await simulateDeadline('23 hours');
    const before = await clock();
    assert.equal(await save(next.claim_id,latest),true);
    assert.ok(Date.parse((await state()).next_attempt_at)>=Math.floor(before)+24*hour);
    assert.deepEqual(await claim(),{claim_id:null,snapshot:latest});
    await replay();
  });
});
