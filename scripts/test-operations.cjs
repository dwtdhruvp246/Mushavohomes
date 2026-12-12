const assert = require('node:assert/strict');
const { test } = require('node:test');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = name => readFileSync(path.resolve(__dirname, name), 'utf8').replaceAll('\r','');
const alerts = read('operations/business-alerts.sql');

test('operator signals include access changes and refund exceptions without exposing customer data', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db,read('../rentradar_loop1_schema.sql'));
  const rows = async (sql,params) => (await db.query(sql,params)).rows;
  const events = async () => (await rows(alerts)).map(record => {
    assert.deepEqual(Object.keys(record).sort(),['case_ref','observed_utc','signal','time_kind']);
    assert.match(record.case_ref,/^[0-9a-f]{12}$/);
    assert.match(record.observed_utc,/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
    assert.equal(record.time_kind,record.signal.startsWith('refund_') ? 'due_date' : 'event_time');
    return record.signal;
  }).sort();
  assert.deepEqual(await events(),[]);
  const [country] = await rows("select id from countries where code='ZW'");
  const owner=randomUUID(), admin=randomUUID(), staff=randomUUID();
  async function add(id,role) {
    const email = role+'@example.invalid';
    await rows('insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())',[id,email]);
    await rows('insert into profiles(id,full_name,email,role,country_id) values ($1,$2,$3,$4,$5)',
      [id,'Fictional Name',email,role,country.id]);
  }
  await add(owner,'landlord');
  await rows("update profiles set full_name='Test User' where id=$1",[owner]);
  assert.deepEqual(await events(),[]);
  await add(admin,'super_admin');
  await add(staff,'admin_staff');
  // Staff profile creation also assigns the initial country through a trigger.
  await rows('update profiles set access_suspended_at=now() where id=$1',[staff]);
  assert.deepEqual(await events(),['permission_change',...Array(3).fill('profile_access_change')]);
  await db.exec("update audit_logs set created_at=now()-interval '71 minutes'");
  assert.deepEqual(await events(),[]);

  const [{id: payment}] = await rows(`insert into platform_payments
    (landlord_id,country_id,currency_code,amount_paid,paid_at,period_start,period_end)
    values ($1,$2,'USD',100,current_date,current_date,current_date) returning id`,[owner,country.id]);
  const [{id: quote}] = await rows(`insert into mushavo_private.billing_quotes(id,account_id,kind,period_no,plan,
    plan_id,plan_data,country_id,payer_type,currency,recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
    values (gen_random_uuid(),$1,'new',1,'starter',gen_random_uuid(),'{}',$2,'landlord','USD',100,'[]','{}','fixture',current_date,current_date,$3) returning id`,
    [owner,country.id,admin]);
  await rows(`insert into mushavo_private.billing_payments (id,quote_id,request_id,reference,amount,currency,verified_by)
    values ($1,$2,gen_random_uuid(),'private-fixture',100,'USD',$3)`,[payment,quote,admin]);
  await rows(`insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
    values ($1,50,'USD','private reason',(now() at time zone 'UTC')::date)`,[payment]);
  assert.deepEqual(await events(),[]);
  await db.exec('update mushavo_private.billing_refunds set due_on=due_on-1');
  assert.deepEqual(await events(),['refund_overdue']);
  await db.exec("update mushavo_private.billing_refunds set currency='MYR'");
  assert.deepEqual(await events(),['refund_mismatch']);
  await db.exec("update mushavo_private.billing_refunds set currency='USD',amount=101");
  assert.deepEqual(await events(),['refund_mismatch']);
  await db.exec('update mushavo_private.billing_refunds set amount=50,returned_at=now()');
  assert.deepEqual(await events(),[]);
  for (const role of ['anon','authenticated']) {
    await db.exec('set role '+role);
    await assert.rejects(db.query(alerts),{code:'42501'});
    await db.exec('reset role');
  }
});
