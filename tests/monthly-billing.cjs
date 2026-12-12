// Exercise the production billing dialogs against a disposable PostgreSQL database.
// The local adapter binds the browser's named RPC arguments under the synthetic caller's API role.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { test } = require('node:test');
const { chromium } = require('playwright');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { install, providerFixture } = require('../scripts/rehearse-ledger-upgrade.cjs');
const root = path.resolve(__dirname,'..');
const read = name => fs.readFileSync(path.join(root,name),'utf8').replaceAll('\r','');
const admin = randomUUID(), payer = randomUUID(), resident = randomUUID();
const payerEmail = 'payer@example.invalid';

async function rpc(db, actor, name, args = {}) {
  assert.match(name,/^(billing_[a-z_]+|my_account_access_state|has_recent_sign_in|submit_cancellation_request|admin_platform_cash_report)$/);
  const entries = Object.entries(args);
  const parameters = entries.map(([key], index) => {
    assert.match(key,/^p_[a-z_]+$/);
    return key + ' => $' + (index + 1);
  });
  const values = entries.map(([,val]) => typeof val === 'object' && val !== null ? JSON.stringify(val) : val);
  return db.transaction(async tx => {
    await tx.exec(actor ? 'set local role authenticated' : 'set local role anon');
    await tx.query("select set_config('request.jwt.claim.sub',$1,true),set_config('request.path',$2,true),set_config('request.method','POST',true)",[actor || '', '/rpc/'+name]);
    await tx.query('select public.mushavo_guard_data_request()');
    const res = await tx.query('select public.'+name+'('+parameters.join(',')+') as result',values);
    return res.rows[0].result;
  });
}

async function billingDialog(browser,db,actor,plan,errors) {
  const page = await browser.newPage({viewport:{width:720,height:760},serviceWorkers:'block'});
  page.setDefaultTimeout(5000);
  const site = 'https://billing-fixture.invalid/';
  const assetRoot = process.env.MUSHAVO_TEST_SITE || path.join(root,'dist');
  const headers = require('../scripts/test-support/site-headers.cjs')(assetRoot);
  await page.route('**/*', route => route.request().url() === site
      ? route.fulfill({headers,contentType:'text/html; charset=utf-8',body:'<!doctype html><html lang="en"><title>Billing test</title><body></body></html>'})
      : route.abort());
  await page.route(site + 'monthly-billing.js', route => route.fulfill({
    path:path.join(assetRoot,'monthly-billing.js'), headers, contentType:'application/javascript; charset=utf-8'
  }));
  await page.goto(site);
  await page.exposeFunction('billingRpc',async (name,args) => {
    try { return {data:await rpc(db,actor,name,args),error:null}; }
    catch (e) { errors.push(name+': '+e.message); return {data:null,error:{code:e.code,message:e.message}}; }
  });
  await page.addScriptTag({url:site + 'monthly-billing.js'});
  await page.evaluate(options => window.MushavoMonthlyBilling.open({
    ...options, client:{rpc:window.billingRpc},
    confirmRecentSignIn:async () => (await window.billingRpc('has_recent_sign_in',{})).data === true
  }),
    {accountId:payer,actorId:actor,admin:actor===admin,mayQuote:actor===admin,accountName:'Fixture Payer',plans:[plan]});
  return page.getByRole('dialog',{name:'Monthly billing'});
}

function summary(dialog, pattern) {
  return dialog.locator('summary').filter({hasText:pattern});
}

test('billing dialogs and database reconcile a monthly invoice, cancellation and original-currency refund', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db,read('rentradar_loop1_schema.sql'));
  const query = async (sql,params=[]) => (await db.query(sql,params)).rows;
  const [[zw],[plan]] = await Promise.all([
    query("select id from public.countries where code='ZW'"),
    query("select * from public.pricing_plans where country_code='ZW' and account_type='landlord' and plan_key='growth'")
  ]);
  for (const [id, role, email] of [[admin,'super_admin','operator@example.invalid'],[payer,'landlord',payerEmail],[resident,'tenant','tenant@example.invalid']]) {
    await db.query('insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())',[id,email]);
    await db.query("insert into public.profiles(id,role,full_name,email,country_id) values($1,$2,'Fixture',$3,$4)",[id,role,email,zw.id]);
  }
  await db.query(`insert into public.landlord_subscriptions(landlord_id,status,subscription_plan)
    select $1,'active','free' where not exists (select from public.landlord_subscriptions where landlord_id=$1)`,[payer]);
  const lease = randomUUID();
  await db.transaction(async tx => {
    await tx.query("select set_config('request.jwt.claim.sub',$1,true)",[payer]);
    const property = (await tx.query("insert into public.properties(landlord_id,name,city,address) values($1,'Fixture','Harare','Fixture street') returning id",[payer])).rows[0].id;
    const unit = (await tx.query("insert into public.units(property_id,unit_number,monthly_rent) values($1,'A',500) returning id",[property])).rows[0].id;
    const tenant = (await tx.query("insert into public.tenants(landlord_id,profile_id,email,full_name,invite_accepted) values($1,$2,'tenant@example.invalid','Fixture Tenant',true) returning id",[payer,resident])).rows[0].id;
    await tx.query(`insert into public.leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount,deposit_paid)
      values($1,$2,$3,$4,current_date-10,current_date+100,500,500,true)`,[lease,unit,payer,tenant]);
    await tx.query(`insert into public.payments(lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,receipt_number)
      values($1,125,current_date,'cash','rent',$2,'FIXTURE-RENT'),($1,500,current_date,'cash','deposit',$2,'FIXTURE-DEPOSIT')`,[lease,payer]);
  });
  const rentalRecords = () => query('select id,amount_paid,payment_date,payment_method,payment_purpose,receipt_number from public.payments where lease_id=$1 order by id',[lease]);
  const originalRentAndDeposit = await rentalRecords();
  assert.equal(originalRentAndDeposit.length,2);
  const browser = await chromium.launch({executablePath:process.env.MUSHAVO_TEST_CHROMIUM || undefined,
    args:['--host-resolver-rules=MAP * ~NOTFOUND','--disable-background-networking','--disable-gpu','--no-zygote']});
  t.after(() => browser.close());
  const errors = [];
  t.after(() => assert.deepEqual(errors,[],'Every browser RPC must succeed'));
  const staff = await billingDialog(browser,db,admin,plan,errors);
  await summary(staff,/^Issue monthly quote$/).click();
  await staff.getByLabel('Monthly plan').selectOption('growth');
  await staff.getByLabel('First service date (UTC)').fill(new Date().toISOString().slice(0,10));
  await staff.getByLabel('Legal seller name').fill('Fixture Seller');
  await staff.getByLabel('Seller address for notices').fill('Fixture Address');
  await staff.getByLabel('Seller contact email').fill('support@example.invalid');
  await staff.getByLabel('Taxes and fees included').fill('USD 10 including all fees');
  await staff.getByLabel('Manual payment instructions').fill('Synthetic receipt test');
  await staff.getByRole('button',{name:'Issue monthly quote'}).click();
  await staff.getByText('Quote issued. The payer can review it in My Account.').waitFor();
  const customer = await billingDialog(browser,db,payer,plan,errors);
  await summary(customer,/^Quote · growth/).click();
  await summary(customer,/^Accept quote$/).click();
  await customer.getByRole('checkbox',{name:/I accept this amount/}).check();
  await customer.getByRole('button',{name:'Accept quote'}).click();
  await customer.getByText('Acceptance recorded.').waitFor();
  assert.equal((await query('select count(*)::int as n from public.platform_payments'))[0].n,0);
  await staff.getByRole('button',{name:'Refresh billing records'}).click();
  await summary(staff,/^Quote · growth .*accepted$/).click();
  await summary(staff,/^Record verified payment$/).click();
  await staff.getByLabel('Payment transaction reference').fill('FIXTURE-PAYMENT-01');
  await staff.getByRole('checkbox',{name:/verified the full/}).check();
  await staff.getByRole('button',{name:'Record verified payment'}).click();
  await staff.getByText('Payment recorded.').waitFor();
  assert.equal((await query('select subscription_plan from public.landlord_subscriptions where landlord_id=$1',[payer]))[0].subscription_plan,'growth');
  await summary(staff,/^Monthly agreement/).click();
  await summary(staff,/^Issue next monthly invoice$/).click();
  await staff.getByRole('checkbox',{name:/next monthly invoice/}).check();
  await staff.getByRole('button',{name:'Issue next monthly invoice'}).click();
  await staff.getByText('Next invoice issued.').waitFor();
  const afterInvoice = await rpc(db,payer,'billing_my_overview');
  assert.equal(afterInvoice.payments.length,1);
  const renewal = afterInvoice.quotes.find(q => q.kind === 'invoice');
  assert.ok(renewal && !renewal.accepted_at && !renewal.paid_at,'Renewal requires a fresh instruction');
  const input = {p_request_key:randomUUID(),p_choice:'immediate',p_email:payerEmail,p_name:'',p_country:'',p_message:''};
  const receipt = await rpc(db,null,'submit_cancellation_request',input);
  assert.deepEqual(await rpc(db,null,'submit_cancellation_request',input),receipt);
  assert.equal(await rpc(db,payer,'my_account_access_state'),'active');
  await staff.getByRole('button',{name:'Refresh billing records'}).click();
  await summary(staff,/^Monthly agreement/).click();
  await summary(staff,/^Verify cancellation$/).click();
  await staff.getByLabel('Cancellation request').selectOption(receipt.reference);
  assert.equal(await staff.getByLabel('Verified effective date').inputValue(),'immediate');
  await staff.getByRole('checkbox',{name:/verified the payer independently/}).check();
  await staff.getByRole('button',{name:'Verify cancellation'}).click();
  await staff.getByText('Cancellation recorded.').waitFor();
  assert.equal(await rpc(db,payer,'my_account_access_state'),'expired');
  const afterCancellation = await rpc(db,payer,'billing_my_overview');
  assert.equal(afterCancellation.refunds.length,1);
  const owed = afterCancellation.refunds[0];
  assert.equal(Number(owed.amount),10);
  assert.equal(owed.currency,'USD');
  assert.equal(owed.payment_id,afterCancellation.payments[0].id);
  const netCash = async () => (await rpc(db,admin,'admin_platform_cash_report')).find(r => r.country === 'all' && r.currency === 'USD' && r.period === 'all');
  assert.equal(Number((await netCash()).net),10,'An unreturned refund is still cash received');
  await summary(staff,/^Refund · USD 10.00 · due/).click();
  await summary(staff,/^Record completed refund transfer$/).click();
  await staff.getByLabel('Refund transfer reference').fill('FIXTURE-RETURN-01');
  await staff.getByRole('checkbox',{name:/verified repayment/}).check();
  await staff.getByRole('button',{name:'Record completed refund transfer'}).click();
  await staff.getByText('Refund transfer recorded.').waitFor();
  const final = await rpc(db,payer,'billing_my_overview');
  assert.equal(final.refunds.length,1);
  assert.equal(final.refunds[0].reference,'FIXTURE-RETURN-01');
  assert.ok(final.refunds[0].returned_at);
  assert.equal(final.agreements[0].effective_end,receipt.received_at.slice(0,10));
  const cash = await netCash();
  assert.deepEqual([cash.gross,cash.refunded,cash.net].map(Number),[10,10,0]);
  assert.deepEqual(await rentalRecords(),originalRentAndDeposit);
});
