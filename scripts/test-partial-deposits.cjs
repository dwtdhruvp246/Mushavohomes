// Isolated fixtures only. Run as for test-payment-review.cjs with @electric-sql/pglite.
const { PGlite } = require('@electric-sql/pglite');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const read = name => readFileSync(join(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const sql = read('supabase/migrations/20261208130002_partial_deposit_balances.sql').trim();
for (const file of ['rentradar_loop1_schema.sql', 'existing_database_patch.sql']) {
  assert.ok(read(file).includes(sql), 'SQL parity: ' + file);
}
const source = read('client.html');
function uiMethods(names) {
  return Function('return ({' + names.map(name => {
    const start = source.indexOf('        ' + name + '(');
    const end = source.indexOf('\n        },', start);
    assert.ok(start >= 0 && end > start, name);
    return source.slice(start, end + 10);
  }).join(',') + '})')();
}
const ui = uiMethods(['leaseDepositState','leaseDepositLabel','leaseDepositDue','selectedLeaseDepositHeld','selectedLeaseDepositRefund']);
ui.formatCurrency = n => '$' + n;
const lease = { id: '11111111-1111-1111-1111-111111111111', deposit_amount: 500, deposit_paid: false };
const other = '22222222-2222-2222-2222-222222222222';
const db = new PGlite();
async function main() {
  await db.exec(`
    create role authenticated; create role anon;
    create table leases(id uuid primary key, deposit_amount numeric, deposit_paid boolean, tenant_id integer, landlord_id integer);
    create table payments(lease_id uuid, amount_paid numeric, payment_purpose text, rent_period_label text);
    create table payment_submissions(lease_id uuid,amount_claimed numeric,status text,tenant_id integer,payment_purpose text,rent_period_label text);
    create table deposit_settlements(lease_id uuid, landlord_id integer, tenant_id integer, deposit_amount numeric,
      deductions_amount numeric,refund_amount numeric,status text,settled_at timestamptz,notes text);
    insert into deposit_settlements values('${other}',5,7,400,0,400,'paid',now(),'legacy unchanged');
    insert into leases values ('${lease.id}',500,false,6,5),('${other}',500,true,7,5);
    create function current_user_can_access_lease_finance(uuid) returns boolean language sql as $$
      select $1::text = current_setting('fixture.allowed',true) $$;
    create function mark_lease_deposit_paid_from_payment() returns trigger language plpgsql as $$
      begin update leases set deposit_paid=true where id=new.lease_id;return new;end;$$;
    create trigger payments_mark_lease_deposit_paid after insert on payments
      for each row execute function mark_lease_deposit_paid_from_payment();
    grant select on leases to authenticated;
  `);
  await db.exec(sql); await db.exec(sql);
  // Calculate the computed field as PostgREST requests it, with caller scope.
  async function state() {
    await db.exec(`set role authenticated;set fixture.allowed='${lease.id}'`);
    try {
      const { rows } = await db.query('select l.*, verified_deposit_total(l), pending_deposit_total(l) from leases l order by l.id');
      assert.equal(rows[1].verified_deposit_total, null, 'scope denial is not a false zero');
      assert.equal(rows[1].pending_deposit_total, null);
      assert.equal(rows[1].deposit_paid, true, 'legacy flag is never rewritten');
      return rows[0];
    } finally { await db.exec('reset role'); }
  }
  async function expect(status, due) { assert.deepEqual(ui.leaseDepositState(await state()), { status, due }); }
  await expect('unpaid', 500);
  await db.exec(`set fixture.allowed='${lease.id}'`);
  const settlement = (held,deductions,refund,tenant=6) => db.exec(`insert into deposit_settlements
    values('${lease.id}',5,${tenant},${held},${deductions},${refund},'draft',null,'test')`);
  await assert.rejects(settlement(500,0,500), /actually collected/);
  await assert.rejects(settlement(0,0,0,7), /must match/);
  assert.equal(Number((await db.query("select refund_amount from deposit_settlements where notes='legacy unchanged'")).rows[0].refund_amount),400);
  await db.exec(`insert into payment_submissions values('${lease.id}',125,'pending',6,'deposit','Deposit'),
    ('${lease.id}',30,'rejected',6,'deposit','Deposit'),('${lease.id}',125,'pending',7,'deposit','Deposit'),
    ('${lease.id}',30,'pending',6,'rent','December rent'),('${other}',100,'pending',7,'deposit','Deposit');
    insert into payments values('${lease.id}',700,'rent','December rent'),('${lease.id}',90,'other','Repair')`);
  await expect('unpaid', 500);
  await db.exec(`insert into payments values('${lease.id}',100,'deposit','Deposit')`);
  const partial = await state();
  assert.equal(partial.deposit_paid, false);
  assert.equal(ui.leaseDepositLabel(partial), 'Partially paid — $400 remaining');
  ui.tenantLease = {selectedLease:partial, depositSettlementForm:{deductionsAmount:25}};
  assert.equal(ui.selectedLeaseDepositRefund(),75);
  await settlement(100,25,75);
  await assert.rejects(settlement(100,125,0),/actually collected/);
  await assert.rejects(settlement(500,25,475),/actually collected/);
  assert.equal(ui.leaseDepositDue(partial), 275, 'pending proof reduces next suggestion only');
  await db.exec("update payment_submissions set status='rejected' where amount_claimed=125");
  assert.equal(ui.leaseDepositDue(await state()), 400);
  await db.exec(`insert into payments values('${lease.id}',400,'deposit','Deposit')`);
  await expect('paid', 0);
  await db.exec("update payments set amount_paid=300 where amount_paid=400 and payment_purpose='deposit'");
  await expect('partial', 100);
  await db.exec("delete from payments where payment_purpose='deposit' and amount_paid=300");
  await expect('partial', 400);
  await db.exec(`insert into payments values('${lease.id}',5,'rent','Deposit (legacy)')`);
  await expect('partial', 395);
  await db.exec(`update leases set deposit_paid=true where id='${lease.id}'`);
  await expect('review', null);
  await assert.rejects(settlement(500,0,500),/Review deposit receipts/);
  await db.exec("delete from payments where payment_purpose='deposit' or rent_period_label='Deposit (legacy)'");
  await expect('paid', 0);
  await settlement(500,25,475);
  ui.tenantLease.selectedLease=await state();
  assert.equal(ui.selectedLeaseDepositRefund(),475);
  assert.equal(ui.leaseDepositLabel({ ...lease, verified_deposit_total:600 }), 'Needs review — deposit records disagree');
  assert.equal(ui.leaseDepositLabel({ ...lease, deposit_amount:0, verified_deposit_total:0 }), 'Not required');
  assert.equal(ui.leaseDepositLabel({ ...lease, verified_deposit_total:null }), 'Balance unavailable');
  await db.exec('set role anon');
  await assert.rejects(db.query('select public.verified_deposit_total(null::leases)'), /permission denied/);
  await db.close();
  console.log('PASS: verified deposits, partial/final receipts, edits, reversals, separate pending proofs, legacy/manual paid records, settlement limits and history, scope and SQL parity.');
}
main().catch(err => { console.error(err.message); process.exitCode=1; });
