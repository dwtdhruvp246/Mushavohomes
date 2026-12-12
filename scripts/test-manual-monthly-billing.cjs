const assert = require('node:assert/strict');
const { after, before, test } = require('node:test');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const db = new PGlite({ extensions: { pgcrypto } });
const admin = randomUUID();
const payer = randomUUID();
const second = randomUUID();
const foreign = randomUUID();
const root = path.join(__dirname, '..');
const version = 'ZW-monthly-2026-12-11';
const quote = randomUUID();
const base = 10;
let offer, plan, payment;
const milestones = [{ label: 'Agreed setup', amount: 24 }];
const read = file => readFileSync(path.join(root, file), 'utf8').replaceAll('\r', '');
async function value(sql, args = []) {
  return Object.values((await db.query(sql,args)).rows[0])[0];
}
async function login(user) {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)", [user || '']);
  await db.exec(user ? 'set role authenticated' : 'set role anon');
}
async function issue(id, buyer = payer, quotedOffer = offer) {
  return value('select public.billing_issue_quote($1,$2,$3,$4,$5,$6,$7,$8)',
    [buyer,plan,'USD',base,JSON.stringify(milestones),version,id,JSON.stringify(quotedOffer)]);
}

before(async () => {
  await providerFixture(db);
  await install(db,read('rentradar_loop1_schema.sql'));
  await install(db,read('supabase/migrations/20261211110000_cancellation_receipts.sql'));
  await install(db,read('supabase/migrations/20261211120000_manual_monthly_billing.sql'));
  await install(db,read('supabase/migrations/20261211120000_manual_monthly_billing.sql'));
  const today = await value("select (now() at time zone 'UTC')::date::text");
  offer = { seller_name:'Fixture Operator',seller_address:'Fixture Address',seller_email:'billing@example.invalid',
    service_description:'Monthly property-management access',payment_instructions:'Fixture transfer',tax_summary:'Total inclusive', start_date:today };
  const country = await value("select id from public.countries where code='ZW'");
  const other = await value("select id from public.countries where code='MY'");
  for (const [id,role,market] of [[admin,'super_admin',country],[payer,'landlord',country],[second,'landlord',country],[foreign,'landlord',other]]) {
    const email = id+'@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())',[id,email]);
    await db.query('insert into profiles(id,full_name,email,role,country_id) values($1,$2,$3,$4,$5)',[id,'Fixture',email,role,market]);
  }
  plan = 'growth';
  await db.query("insert into public.pricing_plans(country_id,country_code,currency_code,account_type,plan_key,plan_name,monthly_amount,property_limit,unit_limit) values($1,'ZW','USD','landlord','growth','Growth',10,6,35) on conflict(country_code,account_type,plan_key) do update set monthly_amount=10, public_active=true",[country]);
});
after(() => db.close());

test('eligible quote, immutable acceptance, actual receipt and duplicate reconciliation', async () => {
  await login(payer);
  await assert.rejects(issue(quote),/administrator/);
  await login(admin);
  await assert.rejects(issue(randomUUID(),foreign),/Zimbabwe/);
  await assert.rejects(issue(randomUUID(),payer,{...offer,seller_address:''}),/written offer/);
  assert.equal(await issue(quote),quote);
  assert.equal(await issue(quote),quote);
  await assert.rejects(issue(quote,payer,{...offer,service_description:'Different'}),/already used/);
  await assert.rejects(value('select billing_record_payment($1,$2,$3)',[quote,'provider:1',randomUUID()]),/accepted/);
  await login(second);
  assert.deepEqual((await value('select billing_my_overview()')).quotes,[]);
  await assert.rejects(value('select billing_accept_quote($1)',[quote]),/quoted payer/);
  await login(payer);
  assert.equal(await value('select billing_accept_quote($1)',[quote]),quote);
  await login(admin);
  payment=await value('select billing_record_payment($1,$2,$3)',[quote,'fixture-bank:1',randomUUID()]);
  assert.equal(await value('select billing_record_payment($1,$2,$3)',[quote,'fixture-bank:1',randomUUID()]),payment);
  const duplicate=await value('select billing_record_duplicate($1,$2,$3)',[payment,'fixture-bank:2',randomUUID()]);
  assert.equal(await value('select billing_record_duplicate($1,$2,$3)',[payment,'fixture-bank:2',randomUUID()]),duplicate);
  await assert.rejects(value('select billing_record_duplicate($1,$2,$3)',[payment,'fixture-bank:1',randomUUID()]),/distinct/);
  await value('select billing_complete_setup($1,0)',[quote]);
  const ledger=await value('select billing_admin_overview($1)',[payer]);
  assert.equal(ledger.payments.length,2);
  assert.equal(ledger.refunds.length,1);
  assert.equal(ledger.refunds[0].amount,34);
  const ret=ledger.refunds[0].id;
  assert.equal(await value('select billing_record_refund($1,$2)',[ret,'returned:2']),ret);
  assert.equal(await value('select billing_record_refund($1,$2)',[ret,'returned:2']),ret);
  await assert.rejects(value('select billing_record_refund($1,$2)',[ret,'returned:3']),/already/);
  await assert.rejects(value('update public.platform_payments set amount_paid=500 where id=$1 returning amount_paid',[payment]),/immutable/);
});

test('14-day guarantee covers completed setup, receipt date, no future invoicing and no account deletion',async () => {
  await login(admin);
  const next=await value('select billing_issue_invoice($1,$2)',[quote,randomUUID()]);
  await login(null);
  await value("select submit_cancellation_request($1,'immediate',$2)",[randomUUID(),payer+'@example.invalid']);
  await login(admin);
  const inbox=(await value('select billing_admin_overview($1)',[payer])).requests;
  assert.equal(inbox.length,1);
  await assert.rejects(value("select billing_verify_cancellation($1,$2,'period_end')",[quote,inbox[0].id]),/matching/);
  await value("select billing_verify_cancellation($1,$2,'immediate')",[quote,inbox[0].id]);
  await value("select billing_verify_cancellation($1,$2,'immediate')",[quote,inbox[0].id]);
  await assert.rejects(value('select billing_issue_invoice($1,$2)',[quote,randomUUID()]),/unavailable/);
  await login(payer);
  const ledger=await value('select billing_my_overview()');
  assert.equal(ledger.refunds.length,2);
  assert.equal(ledger.refunds.find(x=>x.payment_id===payment).amount,34);
  assert.equal(ledger.agreements[0].status,'cancelled');
  assert.equal(await value('select my_account_access_state()'),'expired');
  await assert.rejects(value('select billing_accept_quote($1)',[next]),/closed/);
});

test('outside guarantee prorates on actual service days and returns unstarted setup',async () => {
  const id=randomUUID();
  await login(admin);
  await issue(id,second);
  await login(second);
  await value('select billing_accept_quote($1)',[id]);
  await login(admin);
  await value('select billing_record_payment($1,$2,$3)',[id,'fixture-bank:3',randomUUID()]);
  // Advance the age of this isolated fixture agreement. A late verification must
  // use its earlier receipt and must not restart the guarantee on an invoice.
  await db.exec('reset role');
  await db.query("update mushavo_private.billing_agreements set accepted_at=now()-interval '25 days' where id=$1",[id]);
  await db.query("update mushavo_private.billing_quotes set period_start=current_date-11,period_end=current_date+18 where id=$1",[id]);
  await login(null);
  await value("select submit_cancellation_request($1,'immediate',$2)",[randomUUID(),second+'@example.invalid']);
  await login(admin);
  const request=(await value('select billing_admin_overview($1)',[second])).requests[0];
  await value("select billing_verify_cancellation($1,$2,'immediate')",[id,request.id]);
  assert.equal((await value('select billing_admin_overview($1)',[second])).refunds[0].amount,30);
});

test('support-channel receipt fixes the end date even if a later verified period was prepaid',async () => {
  const id=randomUUID();
  await login(admin);
  await issue(id,second);
  await login(second);
  await value('select billing_accept_quote($1)',[id]);
  await login(admin);
  const first=await value('select billing_record_payment($1,$2,$3)',[id,'fixture-bank:4',randomUUID()]);
  const next=await value('select billing_issue_invoice($1,$2)',[id,randomUUID()]);
  await login(second);
  await value('select billing_accept_quote($1)',[next]);
  await login(admin);
  const following=await value('select billing_record_payment($1,$2,$3)',[next,'fixture-bank:5',randomUUID()]);
  await value('select billing_complete_setup($1,0)',[id]);

  await db.exec('reset role');
  await db.query("update mushavo_private.billing_agreements set accepted_at=now()-interval '40 days' where id=$1",[id]);
  await db.query("update mushavo_private.billing_quotes set paid_at=now()-interval '8 days',milestone_times=jsonb_build_object('0',now()-interval '8 days') where id=$1",[id]);
  await db.query("update mushavo_private.billing_payments set received_at=now()-interval '8 days' where id=$1",[first]);
  const received=await value("select (now()-interval '3 days')::text");
  const snapshot=await value('select period_end::text from mushavo_private.billing_quotes where id=$1',[id]);
  await login(admin);
  const key=randomUUID();
  const verify = "select billing_log_cancellation_notice($1,'period_end',$2,$3,$4)";
  const receipt=await value(verify,[id,received,'support-thread-101',key]);
  assert.equal(await value(verify,[id,received,'support-thread-101',key]),receipt);
  await value("select billing_verify_cancellation($1,$2,'period_end')",[id,receipt]);
  const ledger=await value('select billing_admin_overview($1)',[second]);
  assert.equal(ledger.agreements.find(row=>row.id===id).effective_end,snapshot);
  assert.equal(ledger.refunds.find(row=>row.payment_id===following).amount,10);
  assert.ok(!ledger.refunds.some(row=>row.payment_id===first));
  const end=await value("select (expires_at at time zone 'UTC')::date::text from public.landlord_subscriptions where landlord_id=$1",[second]);
  assert.equal(end,snapshot);
});

test('a future-dated payment can settle before activation and cancel with the full setup guarantee',async () => {
  const id=randomUUID();
  await login(admin);
  const tomorrow=await value("select ((now() at time zone 'UTC')::date+1)::text");
  await issue(id,payer,{...offer,start_date:tomorrow});
  await login(payer);
  await value('select billing_accept_quote($1)',[id]);
  await login(admin);
  await db.exec('reset role');
  await db.query("delete from public.pricing_plans where country_code='ZW' and account_type='landlord' and plan_key=$1",[plan]);
  await login(admin);
  const received=await value('select billing_record_payment($1,$2,$3)',[id,'fixture-bank:6',randomUUID()]);
  assert.equal(await value('select pricing_plan_id from public.platform_payments where id=$1',[received]),null);
  const ledger=await value('select billing_admin_overview($1)',[payer]);
  assert.equal(ledger.scheduled_access.find(x=>x.quote_id===id).finished_at,null);
  await login(payer);
  await value('select billing_activate_due_access()');
  assert.equal(await value('select public.my_account_access_state()'),'expired');
  await login(null);
  const request=await value("select public.submit_cancellation_request($1,'period_end',$2)",[randomUUID(),payer+'@example.invalid']);
  await login(admin);
  await value("select billing_verify_cancellation($1,$2,'period_end')",[id,request.reference]);
  const result=await value('select billing_admin_overview($1)',[payer]);
  assert.equal(result.refunds.find(x=>x.payment_id===received).amount,34);
  assert.ok(result.agreements.find(x=>x.id===id).effective_end>tomorrow);
});
