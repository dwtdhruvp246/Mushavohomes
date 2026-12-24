// Runs only against an in-memory PostgreSQL database. Needs @electric-sql/pglite.
const { PGlite } = require('@electric-sql/pglite');
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const schema = read('rentradar_loop1_schema.sql');
const patch = read('existing_database_patch.sql').split('-- Lead conversion integrity:')[1].split('-- End lead conversion integrity.')[0].split('\n').slice(1).join('\n');
const fn = name => schema.match(new RegExp('create or replace function public\\.' + name + '\\([\\s\\S]*?\\n\\$\\$;'))[0];
for (const name of ['convert_listing_lead', 'set_listing_lead_status', 'schedule_listing_viewing', 'add_listing_lead_followup', 'guard_listing_lead_conversion']) {
  assert.ok(patch.includes(fn(name)), name + ' must match in the fresh schema and patch');
}
// PGlite is single-session. Check the serialization contract separately from sequential retry tests.
assert.match(fn('convert_listing_lead'), /select \* into lead_record[^;]+for update;/i);
async function main() {
  const html = read('client.html');
  const source = html.match(/async updateLeadStatus\(lead, select\) \{[\s\S]*?\n        \},/)[0];
  let rpcError = { message:'Not authorized' }, refreshed = 0;
  const client = { async rpc(name, params) {
    assert.equal(name, 'set_listing_lead_status');
    assert.deepEqual(params, {p_lead_id:'abc',p_status:'follow_up',p_lost_reason:null});
    return {error:rpcError};
  } };
  const handler = Function('supabaseClient', 'return ({'+source+'}).updateLeadStatus')(client);
  const ctx = {leads:{error:''}, canActOnLead:()=>true, leadStatusOptions:()=>[{value:'follow_up'}],
    async loadLeadsPage(){refreshed++;},friendlyDatabaseError(e){return e.message;}};
  const select = {value:'follow_up'}, lead={lead_id:'abc',status:'new'};
  await handler.call(ctx,lead,select);
  assert.equal(select.value,'new'); assert.equal(ctx.leads.error,'Not authorized'); assert.equal(refreshed,0);
  select.value='follow_up'; rpcError=null; await handler.call(ctx,lead,select); assert.equal(refreshed,1);
  const db = new PGlite();
  const sql = s => s.replace(/#(\d+)/g, (_, n) => "'00000000-0000-0000-0000-" + n.padStart(12, '0') + "'");
  const run = s => db.exec(sql(s));
  const one = async s => (await db.query(sql(s))).rows[0];
  const count = async (table, where='true') => +(await one('select count(*) as n from ' + table + ' where ' + where)).n;
  try {
    await run(`create role anon; create role authenticated; create schema auth;
    create function auth.uid() returns uuid language sql as $$select current_setting('test.actor')::uuid$$;
    create type user_role as enum ('landlord','tenant','staff','management_leader','management_staff','super_admin');
    create type notification_type as enum ('tenant_link_request','lead_followup_due');
    create table profiles(id uuid primary key, role user_role, landlord_id uuid, full_name text, email text, archived_at timestamptz);
    create table tenants(id uuid primary key default gen_random_uuid(),landlord_id uuid,profile_id uuid,full_name text,phone text,email text,id_number text,invite_token text,invite_accepted boolean,archived_at timestamptz);
    create table invite_tokens(token text,email text,role text,landlord_id uuid,metadata jsonb,expires_at timestamptz);
    create table notifications(profile_id uuid,landlord_id uuid,type notification_type,message text,related_id uuid,response_status text);
    create table management_landlord_permissions(management_company_id uuid,landlord_id uuid,status text);
    create table listing_leads(id uuid primary key,landlord_id uuid,unit_id uuid,property_id uuid,listing_id uuid,country_id uuid,lead_name text,lead_phone text,lead_email text,status text default 'new',saved boolean,lost_reason text,converted_by uuid,converted_at timestamptz,converted_tenant_request_id uuid);
    create table viewing_requests(lead_id uuid, listing_id uuid, unit_id uuid, property_id uuid, landlord_id uuid, country_id uuid, scheduled_for timestamptz,status text,notes text,created_by uuid);
    create table lead_followups(id uuid default gen_random_uuid(),lead_id uuid,due_at timestamptz,assigned_to uuid,note text,created_by uuid);
    create table lead_activity(lead_id uuid,actor_profile_id uuid,activity_type text,details text);
    create function generate_invite_token(int) returns text language sql as $$ select gen_random_uuid()::text $$;
    create function current_profile_role() returns user_role language sql as $$select role from profiles where id=auth.uid()$$;
    create function current_landlord_id() returns uuid language sql as $$select #1::uuid$$;
    create function current_management_company_id() returns uuid language sql as $$select null::uuid$$;
    create function staff_permission_flag(text) returns boolean language sql as $$select false$$;
    create function management_permission_flag(text) returns boolean language sql as $$select false$$;
    create function crm_can_access_lead(uuid,text) returns boolean language sql as $$select auth.uid() in (#1,#3) and exists(select 1 from listing_leads where id=$1 and landlord_id=#1)$$;
    grant usage on schema auth to authenticated; grant select on all tables in schema public to authenticated;
    grant insert,update on listing_leads to authenticated;
    insert into profiles(id,role,full_name,email) values (#1,'landlord','Owner','owner@example.test'), (#2,'tenant','Known tenant','known@example.test'), (#3,'staff','CRM staff','staff@example.test');
    insert into listing_leads(id,landlord_id,lead_name,lead_email,lead_phone,status)
      values (#10,#1,'Known','known@example.test','test','new'),(#11,#1,'New','new@example.test','test','new'),
      (#12,#1,'Legacy','old@example.test','test','converted'),(#13,#1,'Known','known@example.test','test','new'),
      (#14,#1,'Denied','denied@example.test','test','new'),(#15,#1,'Mismatch','mismatch@example.test','test','converted');
    update listing_leads set converted_tenant_request_id=#50 where id=#15;
    insert into tenants(id,landlord_id,email) values (#50,#99,'mismatch@example.test');`);
    await db.exec(fn('create_tenant_invite')); // actual consent- and role-aware invitation function
    await db.exec(patch); await db.exec(patch);
    await run('set role authenticated; set test.actor=#1');
    assert.equal(await count('notifications'),0); assert.equal(await count('invite_tokens'),0);
    const known = (await one('select convert_listing_lead(#10) as id')).id;
    assert.equal((await one('select converted_tenant_request_id as id from listing_leads where id=#10')).id,known);
    assert.equal(await count('notifications',"type='tenant_link_request' and profile_id=#2 and response_status='pending'"),1);
    assert.equal(await count('tenants',"email='known@example.test' and profile_id is null and not invite_accepted"),1);
    assert.equal((await one('select convert_listing_lead(#10) as id')).id, known);
    assert.equal(await count('lead_activity',"lead_id=#10 and activity_type='converted'"),1);
    assert.equal(await count('notifications'),1);
    const fresh = (await one('select convert_listing_lead(#11) as id')).id;
    assert.equal((await one("select metadata->>'tenant_id' as linked from invite_tokens where email='new@example.test'")).linked,fresh);
    await assert.rejects(run('select convert_listing_lead(#13)'),/active record/);
    await assert.rejects(run('select convert_listing_lead(#12)'),/manual review/);
    await assert.rejects(run('select convert_listing_lead(#15)'),/manual review/);
    assert.equal(await count('listing_leads',"id=#13 and status='new' and converted_tenant_request_id is null"),1);
    assert.equal(await count('lead_activity','lead_id in (#12,#13,#15)'),0);
    await run("select set_listing_lead_status(#14,'lost','not available')");
    assert.equal((await one('select lost_reason from listing_leads where id=#14')).lost_reason,'not available');
    await assert.rejects(run("select set_listing_lead_status(#14,'converted')"),/Convert action/);
    await assert.rejects(run("select set_listing_lead_status(#10,'new')"),/already converted/);
    await assert.rejects(run("update listing_leads set status='converted' where id=#14"),/Convert action/);
    await assert.rejects(run("update listing_leads set converted_tenant_request_id=#50 where id=#14"),/Convert action/);
    await assert.rejects(run("insert into listing_leads(id,status) values(#30,'converted')"),/Convert action/);
    await run("select schedule_listing_viewing(#10,now(),null); select add_listing_lead_followup(#10,now(),'Call back'); update listing_leads set saved=true where id=#10;");
    assert.equal(await count('listing_leads',"id=#10 and status='converted' and saved"),1);
    assert.equal(await count('viewing_requests','lead_id=#10'),1); assert.equal(await count('lead_followups','lead_id=#10'),1);
    await run('set test.actor=#3');
    await assert.rejects(run('select convert_listing_lead(#14)'),/permission to invite/);
    await run('set test.actor=#99');
    await assert.rejects(run('select convert_listing_lead(#14)'),/permission to convert/);
    await run('set role anon'); await assert.rejects(run('select convert_listing_lead(#14)'),/permission denied/);
    console.log('PASS: schema parity, reapplication, registered/unregistered invitations, consent, retries, legacy conflicts, atomic failures, role checks, generic/direct status, later viewing and follow-up.');
  } finally { await db.close(); }
}
main().catch(error => { console.error(error); process.exitCode=1; });
