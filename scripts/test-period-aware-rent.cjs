// Isolated PGlite only. No external connection, API, real notifications or customer data.
const {PGlite} = require('@electric-sql/pglite');
const fs = require('node:fs'), path = require('node:path'), assert = require('node:assert/strict');
const read = f => fs.readFileSync(path.join(__dirname,'..',f),'utf8').replaceAll('\r','');
const migration = read('supabase/migrations/20261208130004_period_aware_rent_reminders.sql').trim();
const schema = read('rentradar_loop1_schema.sql');
assert.ok(schema.includes(migration));
assert.ok(read('existing_database_patch.sql').includes(migration));
const writer = schema.match(/create or replace function public\.create_automation_notification\([\s\S]*?\n\$\$;/)[0];
const actor = '00000000-0000-0000-0000-000000000001';
const id = n => '00000000-0000-0000-0000-'+String(n).padStart(12,'0');
async function main(){
  const db = new PGlite(), exec = s => db.exec(s);
  const q = async (sql,args=[]) => (await db.query(sql,args)).rows;
  try {
    await exec(`
      create role anon;create role authenticated;create schema auth;create schema mushavo_private;
      grant usage on schema auth,mushavo_private to authenticated;
      create function auth.uid() returns uuid language sql as $$select nullif(current_setting('t.actor',true),'')::uuid$$;
      create function current_user_can_access_lease_finance(uuid) returns boolean language sql as
        $$select auth.uid()='${actor}' and $1='${id(11)}'::uuid$$;
      create function is_super_admin() returns boolean language sql as $$select current_setting('t.admin',true)='super'$$;
      create function is_admin_or_admin_staff() returns boolean language sql as $$select current_setting('t.admin',true) in ('super','staff')$$;
      create function admin_staff_can_access_lease(uuid) returns boolean language sql as
        $$select current_setting('t.admin',true)='staff' and current_setting('t.scoped',true)=$1::text$$;
      create function automation_template_message(text,text) returns text language sql as 'select $2';
      create function automation_preference_enabled(uuid,text) returns boolean language sql as $$select $1<>'${id(999)}'::uuid$$;
      create type notification_type as enum ('rent_due_reminder','overdue_rent_alert');
      create table notifications(id uuid default gen_random_uuid(),profile_id uuid,landlord_id uuid,type notification_type,message text,related_id uuid);
      create table automation_rules(rule_key text,is_enabled bool,days_before int,days_after int);
      create table automation_runs(rule_key text,target_table text,target_id uuid,recipient_profile_id uuid,landlord_id uuid,dedupe_key text unique,notification_id uuid,status text,message text);
      create table units(id uuid,property_id uuid,unit_number text,archived_at date);
      create table properties(id uuid,landlord_id uuid,name text,archived_at date);
      create table tenants(id uuid,profile_id uuid,landlord_id uuid,invite_accepted boolean,archived_at date);
      create table leases(id uuid,tenant_id uuid,landlord_id uuid,unit_id uuid,status text,start_date date,end_date date,monthly_rent numeric);
      create table lease_charges(id uuid,lease_id uuid,tenant_id uuid,landlord_id uuid,period_start date,due_date date,charge_type text,charge_status text,voided_at date,amount numeric,amount_paid numeric);
      create table payment_allocations(payment_id uuid,charge_id uuid,amount numeric);
      create table payments(id uuid,lease_id uuid,amount_paid numeric,payment_date date,rent_period_start date,rent_period_end date,rent_period_label text,payment_purpose text);
      create table payment_submissions(id uuid,lease_id uuid,tenant_id uuid,amount_claimed numeric,payment_date date,rent_period_start date,rent_period_end date,rent_period_label text,payment_purpose text,status text);
      grant select on leases,lease_charges,payment_allocations,payments,payment_submissions to authenticated;
    `);
    await exec(writer);
    await exec(migration); await exec(migration);
    const land=id(21),unit=id(31),prop=id(41);
    await q("insert into properties values ($1,$2,'Property A',null)",[prop,land]);
    await q("insert into units values ($1,$2,'1',null)",[unit,prop]);
    const mk = async(n, start='2024-10-16',end='2040-07-31')=>{
      await q('insert into tenants values ($1,$2,$3,true,null)',[id(200+n),id(300+n),land]);
      await q("insert into leases values ($1,$2,$3,$4,'active',$5,$6,500)",[id(n),id(200+n),land,unit,start,end]);
    };
    const pay = (n,k,amt,month,purpose='rent',received='2024-11-27')=>q('insert into payments values ($1,$2,$3,$4,$5,$5,null,$6)',[id(k),id(n),amt,received,month,purpose]);
    const charge = (n,k,month,due,amt,paid,status='open')=>q("insert into lease_charges values ($1,$2,$3,$4,$5,$6,'rent',$7,null,$8,$9)",[id(k),id(n),id(200+n),land,month,due,status,amt,paid]);
    const proof = (n,k,amt,month)=>q("insert into payment_submissions values($1,$2,$3,$4,'2024-11-27',$5,$5,null,'rent','pending')",[id(k),id(n),id(200+n),amt,month]);
    for (const n of [11,12,13,14,15,16,17,18,19,20,22,25,26,27,28,29]) await mk(n);
    await mk(23,'2025-01-15','2025-08-01'); await mk(24,'2024-09-04','2024-11-30');
    await pay(11,101,75,'2024-12-01'); await proof(11,201,25,'2024-12-01');
    await pay(12,102,500,'2024-12-01'); // December paid in advance in November
    await pay(13,103,500,'2024-11-01','rent','2024-12-04'); // December receipt belongs to November
    await pay(14,104,600,'2024-11-01'); await charge(14,114,'2024-11-01','2024-11-01',500,500);
    await charge(14,115,'2024-12-01','2024-12-17',500,100);
    await q('insert into payment_allocations values ($1,$2,500),($1,$3,100)',[id(104),id(114),id(115)]);
    await charge(15,116,'2024-12-01','2024-12-01',500,0,'void');
    await proof(16,202,500,'2024-12-01'); await pay(17,105,500,'2024-12-01','deposit');
    await charge(18,117,'2024-12-01','2024-12-01',500,100); // ambiguous: no recorded allocation
    await q('update tenants set landlord_id=$1 where id=$2',[id(99),id(219)]);
    await q('update tenants set archived_at=current_date where id=$1',[id(220)]);
    await q('update tenants set invite_accepted=false where id=$1',[id(222)]);
    await q('update tenants set profile_id=$1 where id=$2',[id(999),id(225)]); // opt-out
    await q('insert into properties values($1,$2,\'Other property\',null)',[id(42),id(99)]);
    await q('insert into units values($1,$2,\'2\',null)',[id(32),id(42)]);
    await q('update leases set unit_id=$1 where id=$2',[id(32),id(26)]);
    await q('insert into units values($1,$2,\'3\',current_date)',[id(33),prop]);
    await q('update leases set unit_id=$1 where id=$2',[id(33),id(27)]);
    // December already attempted with the legacy start-day key; don't send a duplicate.
    await q("insert into automation_runs(dedupe_key) values ($1)",['rent_due:'+id(28)+':2024-12-16']);
    await q("update leases set status='ended' where id=$1",[id(29)]);
    await exec("set t.admin='super'");
    // Explicit actual charge due date & new-month lead time, not start-day anniversaries.
    const run = async (rule,today,before,after) => +(await q('select mushavo_private.notify_rent_periods($1,$2,$3,$4) n',[rule,today,before,after]))[0].n;
    const sent = async rule => (await q('select related_id,profile_id,message from notifications where type::text=$1',[rule]));
    await run('rent_due_reminder','2024-11-29',3,0);
    let notes=await sent('rent_due_reminder');
    const subset = (rows,n)=>rows.filter(x=>x.related_id===id(n));
    assert.match(subset(notes,11)[0].message,/Dec 01, 2024.*Proof awaiting verification: 25\.00.*400\.00/);
    for(const n of [12,14,15,16,18,19,20,22,23,25,26,27,28,29]) assert.equal(subset(notes,n).length,0,n);
    assert.equal(subset(notes,13).length,1);assert.equal(subset(notes,17).length,1);
    assert.equal(await run('rent_due_reminder','2024-11-29',3,0),0,'repeat run deduplicated');
    await run('overdue_rent_alert','2024-12-04',0,1);
    notes=await sent('overdue_rent_alert');assert.equal(subset(notes,11).length,2);
    for(const n of [12,14,15,16,18,19,20,22,23,24]) assert.equal(subset(notes,n).length,0,n);
    assert.ok(notes.every(x=>x.message.includes('Dec 2024')), 'no arrears backfill');
    await run('overdue_rent_alert','2024-12-18',0,1);
    assert.equal(subset(await sent('overdue_rent_alert'),14).length,0,'grace day');
    await run('overdue_rent_alert','2024-12-19',0,1);
    assert.equal(subset(await sent('overdue_rent_alert'),14).length,2,'split allocation / charge due / grace');
    // A pending claim must not revive a void charge or reduce the verified balance.
    await charge(11,118,'2024-10-01','2024-10-16',850.10,0,'void');
    await proof(11,203,750.06,'2024-10-01');
    await charge(11,119,'2024-11-01','2024-11-01',850.10,0);
    await pay(11,106,100.04,'2024-11-01');
    await proof(11,204,750.06,'2024-11-01');
    // Intake/report share verified accounting and restricted access. Test via owner-supplied ACL metadata and synthetic scope.
    const options = async n => q("select * from public.get_payment_form_rent_periods($1) where period_start='2024-12-01'",[id(n)]);
    await exec(`set t.actor='${actor}';set role authenticated`);
    {const [r]=await options(11);assert.equal(+r.charged-+r.verified_paid,425);assert.equal(+r.submitted,25);}
    assert.equal((await options(13)).length,0,'unrelated lease gated');
    assert.equal((await q("select * from mushavo_private.rent_period_balances($1,'2024-12-01')",[id(13)])).length,0,'direct private invoker remains gated');
    assert.equal((await q("select has_function_privilege(current_user,'mushavo_private.notify_rent_periods(text,date,int,int)','execute') ok"))[0].ok,false);
    assert.equal((await q("select * from get_active_rent_periods($1) where period_start='2024-12-01'",[id(11)])).length,1);
    const outstanding = await q("select * from get_active_rent_periods($1) where period_start < '2024-12-01'",[id(11)]);
    assert.equal(outstanding.length,1,'void October stays excluded despite proof');
    const [rent] = outstanding;
    assert.deepEqual([+rent.charged,+rent.verified_paid,+rent.submitted],[850.10,100.04,750.06]);
    const next = await q("select * from get_payment_form_rent_periods($1) where period_start=(date_trunc('month',current_date)+interval '1 month')::date",[id(11)]);
    assert.equal(next.length,1,'advance month returned to scoped form');
    await exec('reset role');
    // The admin has no personal lease-finance scope; delivery uses role and assigned country via the normal runner.
    await exec(`set t.actor='${id(99)}';set t.admin='staff';insert into automation_rules values ('rent_due_reminder',true,32,0)`);
    await exec('set role authenticated');
    assert.equal((await q('select * from run_automation_checks()'))[0].notifications_created,0,'staff without assignments');
    await exec(`set t.scoped='${id(13)}'`);
    assert.ok((await q('select * from run_automation_checks()'))[0].notifications_created>0,'scoped staff');
    await exec('reset role');
    assert.ok((await sent('rent_due_reminder')).filter(row=>!row.message.includes('2024')).every(row=>row.related_id===id(13)),'staff sent only within scope');
    await exec("set role authenticated;set t.admin='super'");
    assert.ok((await q('select * from run_automation_checks()'))[0].notifications_created>0,'super admin can reach other eligible leases');
    await exec('reset role');
    // Unaccepted, mismatched and archived relationships never become destinations; archiving property suppresses future notices.
    await q('update properties set archived_at=current_date where id=$1',[prop]);
    assert.equal(await run('overdue_rent_alert','2025-01-06',0,1),0);
    console.log('PASS: shared scoped totals, next month, dates/grace, paid/partial/split/void/deposit/proofs, dedupe, relationship checks, no automation backfill.');
  } finally {await db.close();}
}
main().catch(e=>{console.error(e);process.exitCode=1});
