const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { before, after, test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const db = new PGlite({ extensions: { pgcrypto } });
const root = path.join(__dirname, '..');
const admin = randomUUID(), regional = randomUUID(), landlord = randomUUID();
let zw, my;
const read = file => readFileSync(path.join(root, file), 'utf8').replaceAll('\r', '');
async function value(sql, args = []) {
  return Object.values((await db.query(sql, args)).rows[0])[0];
}
async function asUser(user) {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)", [user || '']);
  await db.exec(user ? 'set role authenticated' : 'set role anon');
}
async function receipt(country, currency, amount, day) {
  return value(`insert into platform_payments(landlord_id,country_id,currency_code,amount_paid,paid_at,period_start,period_end)
    values($1,$2,$3,$4,$5,$5,$5) returning id`, [landlord, country, currency, amount, day]);
}
async function report() { return value('select public.admin_platform_cash_report()'); }
function row(report, country, currency, period = 'all') {
  return report.find(o => o.country === country && o.currency === currency && o.period === period);
}

before(async () => {
  await providerFixture(db);
  await install(db, read('rentradar_loop1_schema.sql'));
  await db.exec(read('supabase/migrations/20261211130000_platform_refund_reporting.sql'));
  zw = await value("select id from countries where code='ZW'");
  my = await value("select id from countries where code='MY'");
  for (const [id,role] of [[admin,'super_admin'], [regional,'admin_staff'], [landlord,'landlord']]) {
    const email = role+'@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())', [id,email]);
    await db.query("insert into profiles(id,full_name,email,role,country_id) values($1,$2,$3,$4,$5)", [id,role,email,role,zw]);
  }
  const today = await value("select (now() at time zone 'UTC')::date::text");
  const lastMonth = await value("select (date_trunc('month',now() at time zone 'UTC')::date-1)::text");
  const original = await receipt(zw,'USD',100,lastMonth);
  const duplicate = await receipt(zw,'USD',100,lastMonth);
  await receipt(null,'USD',30,today); // historic receipt: use payer's country if the receipt omitted it.
  // Only this isolated history fixture predates USD-only platform billing.
  await db.exec('alter table platform_payments disable trigger platform_receipt_usd');
  await receipt(my,'MYR',12,today);
  // Seed an old pre-currency receipt, exactly as a database upgraded in place can contain.
  await db.exec('alter table platform_payments disable trigger platform_payment_currency_guard');
  await receipt(zw,null,1000,today);
  await db.exec('alter table platform_payments enable trigger platform_payment_currency_guard');
  await db.exec('alter table platform_payments enable trigger platform_receipt_usd');
  await assert.rejects(receipt(my,'MYR',12,today),/USD/);

  const quote = randomUUID();
  await db.query(`insert into mushavo_private.billing_quotes
    (id,account_id,kind,period_no,plan,plan_id,plan_data,country_id,payer_type,currency,recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
    values($1,$2,'new',1,'starter',$3,'{}',$4,'landlord','USD',100,'[]','{}','fixture',$5,$5,$6)`, [quote,landlord,randomUUID(),zw,lastMonth,admin]);
  for (const [id, duplicateOf] of [[original,null],[duplicate,original]]) {
    await db.query(`insert into mushavo_private.billing_payments(id,quote_id,request_id,reference,amount,currency,verified_by,duplicate_of)
      values ($1,$2,$3,$1::uuid::text,100,'USD',$4,$5)`, [id,quote,randomUUID(),admin,duplicateOf]);
  }
  await db.query(`insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on,returned_at,returned_by,reference)
    values($1,50,'USD','fixture',$3::date,$3::date::timestamp at time zone 'UTC',$4,'refunded-transfer'),
    ($2,100,'USD','duplicate',$3::date,null,null,null)`, [original,duplicate,today,admin]);
});
after(() => db.close());

test('cash totals honor refund dates, pending obligations, currencies, and unknown legacy currency', async () => {
  await asUser(admin);
  const data = await report();
  const dollar = row(data, 'all', 'USD');
  assert.deepEqual([dollar.gross,dollar.refunded,dollar.net], ['230.00','50.00','180.00']);
  const month = row(data, 'all', 'USD', 'month');
  assert.deepEqual([month.gross,month.refunded,month.net], ['30.00','50.00','-20.00']);
  assert.equal(row(data, 'all', 'MYR').net,'12.00');
  assert.equal(row(data, zw, 'USD').net,'180.00');
  const unknown = row(data,'all',null);
  assert.deepEqual([unknown.receipt_count,unknown.gross,unknown.net], [1,null,null]);
  assert.ok(data.every(r => !('payment_id' in r) && !('reference' in r)));
});

test('assigned admins see only their scoped aggregates, and suspension or the wrong role denies the report', async () => {
  await asUser(regional);
  const data = await report();
  assert.ok(data.length > 0);
  assert.ok(data.every(r => [zw,'all'].includes(r.country) && r.currency !== 'MYR'));
  assert.equal(row(data, 'all', 'USD', 'month').net, '-20.00');
  await asUser(landlord);
  await assert.rejects(report(), { code: '42501' });
  await asUser(null);
  await assert.rejects(report(), { code: '42501' });
  await db.exec('reset role');
  await db.query('update profiles set access_suspended_at=now() where id=$1', [regional]);
  await asUser(regional);
  await assert.rejects(report(), { code: '42501' });
});
