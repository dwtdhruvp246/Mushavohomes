// Exercise new and pre-existing offers against the real billing functions on disposable PostgreSQL.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');
const {readFileSync} = require('node:fs');
const path = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture, install} = require('./rehearse-ledger-upgrade.cjs');
const read = name => readFileSync(path.join(__dirname,'..',name),'utf8').replaceAll('\r','');
const schema = read('rentradar_loop1_schema.sql');
const guards = schema.match(/-- USD platform billing begins\.[\s\S]*?-- USD platform billing ends\./)[0];

test('USD platform controls match the upgrade patch', () => {
  assert.ok(read('existing_database_patch.sql').includes(guards));
});

test('reject non-USD offers, acceptance, renewals and receipts while preserving old refunds', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db, schema.replace(guards, ''));
  const value = async (sql,args = []) => Object.values((await db.query(sql,args)).rows[0])[0];
  const actor = async id => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',\$1,false)",[id || '']);
    if (id) await db.exec('set role authenticated');
  };
  const zw = await value("select id from countries where code='ZW'");
  const admin = randomUUID(), paid = randomUUID(), waiting = randomUUID(), accepted = randomUUID(), fresh = randomUUID();
  for (const id of [admin,paid,waiting,accepted,fresh]) {
    const email = id + '@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values(\$1,\$2,now())',[id,email]);
    await db.query("insert into profiles(id,email,role,full_name,country_id) values(\$1,\$2,\$3,'Fixture',\$4)",
      [id,email,id === admin ? 'super_admin' : 'landlord',zw]);
  }
  const today = await value("select (now() at time zone 'UTC')::date::text");
  const offer = {seller_name:'Fixture', seller_address:'Fixture', seller_email:'billing@example.invalid',
    service_description:'Monthly', payment_instructions:'Fixture transfer', tax_summary:'Included', start_date:today};
  const issue = account => value("select billing_issue_quote(\$1,'growth','MYR',10,'[]','ZW-monthly-2026-12-11',\$2,\$3)",
    [account, randomUUID(), JSON.stringify(offer)]);
  const accept = id => value('select billing_accept_quote(\$1)', [id]);
  const pay = id => value('select billing_record_payment(\$1,\$2,\$3)',[id,randomUUID(),randomUUID()]);
  const plan = await value("update pricing_plans set currency_code='MYR' where country_code='ZW' and account_type='landlord' and plan_key='growth' returning id");
  await actor(admin);
  const original = await issue(paid), pending = await issue(waiting), agreed = await issue(accepted);
  await actor(paid);
  await accept(original);
  await actor(accepted);
  await accept(agreed);
  await actor(admin);
  const payment = await pay(original);
  await value('select billing_record_duplicate(\$1,\$2,\$3)', [payment,randomUUID(),randomUUID()]);
  const [refund] = (await value('select billing_admin_overview(\$1)', [paid])).refunds;
  assert.equal(refund.currency,'MYR');

  await actor(null);
  await db.exec(guards);
  await db.exec(guards);
  const usdRequired = {code:'23514',message:/USD/};
  await assert.rejects(db.query("update pricing_plans set currency_code='USD' where id=\$1",[plan]),usdRequired);
  await assert.rejects(db.query("update pricing_plans set monthly_amount=1 where id=\$1",[plan]),usdRequired);
  await assert.rejects(db.query("insert into pricing_plans(country_code,country_name,currency_code,account_type,plan_key,plan_name) values('ZW','Zimbabwe','ZAR','landlord','new','New')"),usdRequired);
  await assert.rejects(db.query("insert into platform_payments(landlord_id,currency_code,amount_paid,period_start,period_end) values(\$1,'MYR',10,current_date,current_date)",[fresh]),usdRequired);
  await assert.rejects(db.query("update mushavo_private.billing_payments set currency='USD' where id=\$1",[payment]),/cannot be changed/);
  assert.equal(await value('select currency_code from platform_payments where id=\$1',[payment]),'MYR');
  await actor(admin);
  await assert.rejects(issue(fresh),usdRequired);
  await assert.rejects(pay(agreed),usdRequired);
  await assert.rejects(value('select billing_issue_invoice(\$1,\$2)',[original,randomUUID()]),usdRequired);
  assert.equal(await value("select billing_record_refund(\$1,'historic-refund')",[refund.id]),refund.id);
  assert.equal((await value('select billing_admin_overview(\$1)',[paid])).refunds[0].currency,'MYR');
  await actor(waiting);
  await assert.rejects(accept(pending),usdRequired);
  await value("select billing_decline_quote(\$1,'Please reissue in USD')",[pending]);
  await actor(null);
  assert.equal(await value('select count(*)::int from mushavo_private.billing_agreements where account_id=\$1',[waiting]),0);
  assert.equal(await value('select count(*)::int from platform_payments'),2);
});
