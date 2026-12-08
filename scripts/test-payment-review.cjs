// Isolated regression fixture. Run with @electric-sql/pglite available to Node.
const {PGlite}=require('@electric-sql/pglite');
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const root=path.join(__dirname,'..'), marker='-- Audit fixes:';
// Exercise this original isolated migration only; later migrations have their own fixtures.
const block=f=>{
 const source=fs.readFileSync(path.join(root,f),'utf8').replaceAll('\r','');
 const start=source.indexOf(marker), endStatement="notify pgrst, 'reload schema';";
 const grant=source.indexOf("grant execute on function public.accept_payment_submission(uuid) to authenticated;",start);
 const end=source.indexOf(endStatement,grant);
 assert.ok(start>=0 && grant>start && end>grant,'missing payment-review migration bounds');
 return source.slice(start,end+endStatement.length);
};
const migration=block('existing_database_patch.sql');
assert.equal(block('rentradar_loop1_schema.sql'),migration);
async function main(){
 const db=new PGlite(), ids=s=>s.replace(/#(\d+)/g,(_,n)=>"'00000000-0000-0000-0000-"+n.padStart(12,'0')+"'");
 const run=s=>db.exec(ids(s)), read=async s=>(await db.query(ids(s))).rows;
 await run(`create role anon;create role authenticated;create schema auth;
 create function auth.uid() returns uuid language sql as $$select current_setting('test.actor')::uuid$$;
 create table profiles(id uuid,role text,landlord_id uuid);
 create table units(id uuid,property_id uuid);create table leases(id uuid,tenant_id uuid,landlord_id uuid,unit_id uuid,status text,start_date date,end_date date,monthly_rent numeric);
 create table lease_charges(id uuid,lease_id uuid,tenant_id uuid,landlord_id uuid,period_start date,due_date date,charge_type text,charge_status text,voided_at date,amount numeric,amount_paid numeric);
 create table payment_allocations(payment_id uuid,charge_id uuid,amount numeric);
 create table payments(id uuid default gen_random_uuid(),submission_id uuid,lease_id uuid,amount_paid numeric,payment_date date,payment_method text,rent_period_start date,rent_period_end date,rent_period_label text,payment_purpose text,purpose_description text,is_historical boolean,notes text,recorded_by uuid);
 create table payment_submissions(id uuid,lease_id uuid,tenant_id uuid,amount_claimed numeric,payment_date date,payment_method text,rent_period_start date,rent_period_end date,rent_period_label text,payment_purpose text,purpose_description text,is_historical boolean,reference_note text,status text,reviewed_by uuid,reviewed_at timestamptz,rejection_reason text);
 create table staff_permissions(staff_profile_id uuid,landlord_id uuid,status text,all_properties boolean,property_ids uuid[],can_view_payments boolean,can_verify_payments boolean,can_reject_payments boolean);
 create table management_landlord_permissions(management_company_id uuid,landlord_id uuid,status text,all_properties boolean,property_ids uuid[],can_view_payments boolean,can_verify_payments boolean,can_reject_payments boolean);
 create table management_staff_permissions(management_company_id uuid,staff_profile_id uuid,status text,all_properties boolean,property_ids uuid[],can_view_payments boolean,can_verify_payments boolean,can_reject_payments boolean);
 create function current_management_company_id() returns uuid language sql as $$select #70::uuid$$;
 create function current_user_can_access_lease_finance(uuid) returns boolean language sql as $$select $1<>#99::uuid$$;
 grant usage on schema auth to authenticated;grant select,update on all tables in schema public to authenticated;
 insert into profiles values (#1,'landlord',null),(#2,'staff',#1),(#3,'staff',#1),(#4,'staff',#1),(#5,'management_leader',null),(#6,'management_staff',#1);
 insert into units values(#8,#9);insert into leases values(#10,#20,#1,#8,'active','2020-01-01','2020-02-29',1000);
 insert into lease_charges values (#30,#10,#20,#1,'2020-01-01','2020-01-01','rent','partially_paid',null,1000,800),(#31,#10,#20,#1,'2020-02-01','2020-02-01','rent','partially_paid',null,1000,800);
 insert into payments(id,lease_id,amount_paid,payment_date,rent_period_start,rent_period_end,payment_purpose) values(#40,#10,1600,'2020-01-01','2020-01-01','2020-02-29','rent'),(#41,#10,300,'2020-02-01','2020-02-01',null,'deposit');
 insert into payment_allocations values(#40,#30,800),(#40,#31,800);
 insert into staff_permissions values(#2,#1,'approved',true,'{}',true,false,true),(#3,#1,'approved',true,'{}',true,true,false),(#4,#1,'approved',true,'{}',true,false,false);
 insert into management_landlord_permissions values(#70,#1,'approved',true,'{}',true,false,true);
 insert into management_staff_permissions values(#70,#6,'approved',false,array[#9::uuid],true,false,true);
 insert into payment_submissions(id,lease_id,tenant_id,status,amount_claimed,payment_purpose,rent_period_start,payment_date)
 select n,#10,#20,'pending',50,'rent','2020-02-01','2020-02-01' from unnest(array[#51::uuid,#52::uuid,#53::uuid,#54::uuid,#55::uuid]) n;`);
 await db.exec(marker+migration);await db.exec(marker+migration);
 await run('set role authenticated;set test.actor=#1;');
 const sums=()=>read('select charged-verified_paid as due,submitted,review_reason from get_active_rent_periods(#10) order by period_start');
 let r=await sums();assert.deepEqual(r.map(x=>+x.due),[200,200]);assert.equal(+r[1].submitted,250);
 await run("select accept_payment_submission(#51)");
 const deny=async s=>assert.rejects(run(s),/already reviewed|not allowed|pending|permission denied/);
 await deny("select reject_payment_submission(#51,'stale')");await deny("select accept_payment_submission(#51)");
 assert.equal((await read('select count(*)::int n from payments where submission_id=#51'))[0].n,1);
 r=await sums();assert.deepEqual(r.map(x=>+x.due),[200,150]);
 await run('set test.actor=#2');await deny('select accept_payment_submission(#52)');await run("select reject_payment_submission(#52,'Rejected test proof')");
 await deny('select accept_payment_submission(#52)');await deny("select reject_payment_submission(#52,'stale')");
 await run('set test.actor=#3');await deny("select reject_payment_submission(#53,'No permission')");
 await run('set test.actor=#4');await deny('select accept_payment_submission(#53)');await deny("select reject_payment_submission(#53,'No permission')");
 await run('set test.actor=#5');await run("select reject_payment_submission(#53,'Test')");
 await run('set test.actor=#6');await run("select reject_payment_submission(#54,'Test')");
 await run("reset role; update management_staff_permissions set property_ids='{}';set role authenticated");
 await deny("select reject_payment_submission(#55,'Test')");await deny("update payment_submissions set status='rejected' where id=#55");
 await run("reset role;update lease_charges set amount_paid=700 where id=#30;set role authenticated");
 assert.match((await sums())[0].review_reason,/reconciliation/);
 await run("reset role;set role anon");await deny("select reject_payment_submission(#55,'Test')");await deny('select * from get_active_rent_periods()');
 await db.close();console.log('PASS: split and direct rent, deposits, pending proof, inconsistent records, atomic review, reviewer permissions, scope and grants.');
}
main().catch(e=>{console.error(e.message);process.exitCode=1});
