// Full disposable schema. Payment, allocation and notification triggers run inside PGlite.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture,install} = require('./rehearse-ledger-upgrade.cjs');

test('retrying a unit payment ID preserves one receipt, one credit and one notification per recipient',async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db, readFileSync(join(__dirname,'..','rentradar_loop1_schema.sql'),'utf8').replaceAll('\r',''));
  const id = n => '20000000-0000-4000-8000-'+String(n).padStart(12,'0');
  const sql = text => text.replace(/#(\d+)/g,(_,n) => "'"+id(n)+"'");
  const query = async (text,args=[]) => (await db.query(sql(text),args)).rows;
  const actor = async n => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
    await db.exec('set role authenticated;select public.mushavo_guard_data_request()');
  };
  await db.exec(sql(`
    insert into auth.users(id,email) values (#1,'owner@test.invalid'),(#2,'tenant@test.invalid'),(#3,'other@test.invalid');
    insert into profiles(id,email,role,full_name) select id,email,
      (case when id=#2 then 'tenant' else 'landlord' end)::public.user_role,email from auth.users;
    insert into landlord_subscriptions(landlord_id,status,subscription_plan)
      values (#1,'active','free'),(#3,'active','free') on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,city,address) values (#4,#1,'Property','City','Address');
    insert into units(id,property_id,unit_number,monthly_rent) values (#5,#4,'A',500);
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted)
      values (#6,#2,#1,'tenant@test.invalid','Tenant',true);
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount)
      values (#7,#5,#1,#6,date_trunc('month',current_date)::date,current_date+120,500,0);
  `));
  const submit = key => query(`
    insert into payments(id,lease_id,amount_paid,payment_date,payment_method,rent_period_start,rent_period_end,
                         rent_period_label,payment_purpose,is_historical,recorded_by)
    values ($1,#7,100,current_date,'cash',date_trunc('month',current_date)::date,
      (date_trunc('month',current_date)+interval '1 month - 1 day')::date,'Rent','rent',false,#1)
    returning id,lease_id,receipt_number`,[key]);
  const check = async n => {
    await db.exec('reset role');
    assert.deepEqual(await query(`
      select (select count(*)::int from payments where lease_id=#7) as payments,
        (select count(distinct receipt_number)::int from payments where lease_id=#7) as receipts,
        (select count(*)::int from lease_ledger_entries where lease_id=#7 and entry_type='payment' and credit=100) as credits,
        (select count(*)::int from payment_allocations where amount=100) as allocations,
        (select (amount-amount_paid)::int from lease_charges where lease_id=#7 and charge_type='rent'
          and period_start=date_trunc('month',current_date)::date) as due,
        (select count(*)::int from notifications where type='payment_received' and profile_id=#1) as owner,
        (select count(*)::int from notifications where type='payment_received' and profile_id=#2) as tenant`),
      [{payments:n,receipts:n,credits:n,allocations:n,due:500-100*n,owner:n,tenant:n}]);
  };

  await actor(1);
  const key = randomUUID();
  const first = await submit(key);
  assert.equal(first[0].id,key);
  await assert.rejects(submit(key),{code:'23505',constraint:'payments_pkey'});
  const readById = () => query('select id,lease_id,receipt_number from payments where id=$1',[key]);
  assert.deepEqual(await readById(),first);
  await actor(3);
  assert.deepEqual(await readById(),[],'another landlord cannot recover the receipt by ID');
  await check(1);
  await actor(1);
  await submit(randomUUID());
  await check(2);
});
