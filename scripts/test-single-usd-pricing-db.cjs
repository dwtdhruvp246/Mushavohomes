// Exercise the transition on an isolated database with invented receipts and accounts.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r','');

test('one USD price list preserves legacy Malaysian prices and receipts', async t => {
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261216193000_single_usd_pricing.sql').trim();
  const previous = read('supabase/migrations/20261216095000_operating_currencies.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  assert.ok(schema.indexOf(previous)>0 && schema.indexOf(migration)>schema.indexOf(previous));
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const rows = async (text,args=[]) => (await db.query(text,args)).rows;
  const value = async (text,args) => Object.values((await rows(text,args))[0])[0];
  const plans = code => rows('select * from pricing_plans where country_code=$1 order by id',[code]);
  const login = async user => {
    await db.exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)",[user || '']);
    await db.exec(user ? 'set role authenticated' : 'set role anon');
  };
  const admin = randomUUID(), owner = randomUUID();
  const invalid = {code:'23514'};
  await providerFixture(db);
  await install(db,schema.slice(0,schema.indexOf(previous)));
  const zw = await value("select id from countries where code='ZW'");
  const my = await value("select id from countries where code='MY'");
  assert.equal((await plans('MY')).length,0,'fresh schema must not publish Malaysian prices');
  assert.equal((await plans('ZW')).length,13);
  for (const [id,role] of [[admin,'super_admin'],[owner,'landlord']]) {
    const email = id+'@example.invalid';
    await rows('insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())',[id,email]);
    await rows("insert into profiles(id,email,role,country_id,full_name) values($1,$2,$3,$4,'Fixture')",[id,email,role,my]);
  }
  await rows("insert into landlord_subscriptions(landlord_id,country_id,subscription_plan) values($1,$2,'free')",[owner,my]);
  // Reproduce older pricing while the pre-USD schema is still installed.
  await rows(`insert into pricing_plans(country_id,country_code,country_name,currency_code,account_type,
       plan_key,plan_name,monthly_amount,yearly_amount,custom_price_label,updated_by)
    select $1,'MY','Malaysia','MYR',account_type,plan_key,plan_name,monthly_amount*4,yearly_amount*4,
       case when plan_key='custom' then 'Custom MYR offer' end,$2
    from pricing_plans where country_code='ZW'`,[my,admin]);
  await rows(`insert into platform_payments(landlord_id,country_id,amount_paid,period_start,period_end,
       pricing_plan_id,plan_key,plan_name,currency_code)
    select $1,country_id,monthly_amount,current_date-30,current_date,id,plan_key,plan_name,currency_code
    from pricing_plans where country_code='MY' and account_type='landlord' and monthly_amount>0`,[owner]);
  await install(db,schema.slice(schema.indexOf(previous),schema.indexOf(migration)));
  const original = await plans('MY'), canonical = await plans('ZW');
  const history = () => value(`select jsonb_build_object(
    'receipts',(select jsonb_agg(to_jsonb(r) order by id) from platform_payments r),
    'subscriptions',(select jsonb_agg(to_jsonb(s) order by id) from landlord_subscriptions s),
    'market',(select to_jsonb(c) from countries c where c.code='MY'))`);
  const before = await history();
  assert.equal(original.length,13);
  assert.ok(original.every(p=>p.public_active));
  assert.equal(before.receipts.length,3);
  assert.ok(before.receipts.every(r=>original.some(p=>p.id===r.pricing_plan_id && r.currency_code===p.currency_code)));
  await install(db,migration);

  await t.test('retirement and seed replays preserve every price, receipt link, subscription and signup setting', async () => {
    const retired = await plans('MY');
    assert.deepEqual(retired,original.map((p,i)=>({...p,public_active:false,updated_at:retired[i].updated_at})));
    await install(db,migration);
    const seed = schema.match(/insert into public\.pricing_plans \([\s\S]*?on conflict \(country_code, account_type, plan_key\) do nothing;/)[0];
    await db.exec(seed);
    assert.deepEqual(await plans('MY'),retired);
    assert.deepEqual(await plans('ZW'),canonical);
    assert.deepEqual(await history(),before);
    await login(null);
    assert.equal((await plans('MY')).length,0);
    assert.equal((await plans('ZW')).length,13);
    await login(owner);
    assert.equal((await plans('MY')).length,0);
    assert.equal((await rows('update pricing_plans set monthly_amount=1 returning id')).length,0);
  });

  await t.test('legacy rows cannot be republished, relabelled, overwritten or deleted', async () => {
    await login(admin);
    assert.equal((await plans('MY')).length,13);
    const id = original[0].id;
    for (const change of ["public_active=true","country_code='ZW'","currency_code='USD'","plan_name='Replacement'"]) {
      await assert.rejects(rows('update pricing_plans set '+change+' where id=$1',[id]),invalid);
    }
    await assert.rejects(rows("delete from pricing_plans where country_code='MY'"),invalid);
    assert.deepEqual(await history(),before);
  });

  await t.test('super admin can update the canonical USD list but cannot add another market', async () => {
    await login(admin);
    const insert = `insert into pricing_plans(country_id,country_code,country_name,currency_code,account_type,plan_key,plan_name)
      values($1,$2,'Translated label',$3,'landlord','fixture','Fixture') returning id`;
    for (const params of [[my,'MY','USD'],[my,'ZW','USD'],[null,null,'USD'],[zw,'ZW','MYR']]) {
      await assert.rejects(rows(insert,params),invalid);
    }
    const id = await value(insert,[null,'ZW','USD']);
    assert.equal(await value('select country_name from pricing_plans where id=$1',[id]),'Zimbabwe');
    assert.equal(await value('update pricing_plans set country_id=$2, monthly_amount=24 where id=$1 returning monthly_amount::int',[id,zw]),24);
    await assert.rejects(rows('update pricing_plans set country_id=$2 where id=$1',[id,my]),invalid);
    await assert.rejects(rows("update pricing_plans set country_code='MY' where id=$1",[id]),invalid);
    const existing = canonical.find(p=>p.account_type==='landlord' && p.plan_key==='growth');
    assert.equal(await value('update pricing_plans set monthly_amount=12 where id=$1 returning monthly_amount::int',[existing.id]),12);
    assert.deepEqual(await history(),before);
  });
});
