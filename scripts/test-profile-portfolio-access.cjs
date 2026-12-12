// Release-candidate access tests against disposable PostgreSQL, using invented identities.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');

const root = path.join(__dirname, '..');
const source = (file) => fs.readFileSync(path.join(root, file), 'utf8').replaceAll('\r', '');
const id = (number) => '10000000-0000-4000-8000-' + String(number).padStart(12, '0');

async function main() {
  const db = new PGlite({ extensions: { pgcrypto } });
  const sql = (query) => db.exec(query.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
  const asUser = async (number) => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id(number)]);
    await db.exec('set role authenticated');
  };
  const one = async (stmt, params = []) => (await db.query(stmt, params)).rows[0];
  try {
    await db.exec(`
      create role anon; create role authenticated; create role service_role bypassrls;
      create schema auth; create schema storage; create schema extensions;
      create table auth.users (id uuid primary key,email text,phone text,email_confirmed_at timestamptz,raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
      create table auth.identities (id uuid primary key,user_id uuid references auth.users(id),provider text,identity_data jsonb default '{}');
      create table storage.buckets (id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
      create table storage.objects (id uuid primary key default gen_random_uuid(),bucket_id text,name text,owner uuid,owner_id text,metadata jsonb);
      create function storage.allow_any_operation(operations text[]) returns boolean language sql stable as $$select coalesce(current_setting('storage.operation',true) = any(operations),false)$$;
      create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
      ${source('scripts/test-support/session-fixture.sql')}
      grant usage on schema auth,storage,public to anon,authenticated,service_role;
      create publication supabase_realtime;`);
    const schema = source('rentradar_loop1_schema.sql');
    for (const part of schema.split(/^commit;[ \t]*$/mi)) {
      if (part.trim()) await db.exec(part + (/^begin;[ \t]*$/mi.test(part) ? '\ncommit;' : ''));
    }
    const migrations = ['20261208162319_profile_and_invite_authorization.sql', '20261208163017_portfolio_scope.sql'];
    for (const filename of migrations) {
      const migration = source('supabase/migrations/' + filename).trim();
      assert.ok(schema.includes(migration) && source('existing_database_patch.sql').includes(migration), filename);
      await db.exec(migration);
      await db.exec(migration);
    }
    await sql(`
      insert into auth.users(id,email) values
      (#1,'owner-a@example.invalid'), (#2,'owner-b@example.invalid'), (#3,'owner-c@example.invalid'),
      (#4,'personal-staff@example.invalid'), (#5,'manager@example.invalid'), (#6,'tenant@example.invalid'),
      (#7,'company-staff@example.invalid'), (#8,'invitee@example.invalid'), (#9,'country-staff@example.invalid'),
      (#10,'second-tenant@example.invalid');
      insert into profiles(id,email,full_name,role) values
      (#1,'owner-a@example.invalid','Owner A','landlord'), (#2,'owner-b@example.invalid','Owner B','landlord'),
      (#3,'owner-c@example.invalid','Owner C','landlord'), (#5,'manager@example.invalid','Manager','management_leader'),
      (#6,'tenant@example.invalid','Fixture tenant','tenant'), (#10,'second-tenant@example.invalid','Other tenant','tenant');
      insert into profiles(id,email,full_name,role,landlord_id) values
      (#4,'personal-staff@example.invalid','Employee','staff',#1), (#7,'company-staff@example.invalid','PMC employee','management_staff',#1);
      insert into landlord_subscriptions(landlord_id,property_limit,unit_limit) values (#1,5,5),(#2,5,5),(#3,5,5);
      insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'A1','City','Demo A1'),(#12,#1,'A2','City','Demo A2'),(#13,#2,'B','City','Demo B'),(#14,#3,'C','City','Demo C');
      insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A1-1',500),(#22,#12,'A2-1',500),(#23,#13,'B-1',500),(#24,#14,'C-1',500);
      insert into staff_permissions(staff_profile_id,landlord_id,all_properties,can_view_units,can_view_lease_documents)
        values (#4,#1,true,true,true);
      insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,can_view_units,can_edit_units)
        select mc.id,#5,owner,true,true,edit_unit from management_companies mc
        cross join (values (#1::uuid,true),(#2::uuid,false)) v(owner,edit_unit) where mc.leader_profile_id=#5;
      insert into management_staff_permissions(management_company_id,staff_profile_id,all_properties,property_ids,can_view_units,can_edit_units)
        select mc.id,#7,false,array[#11::uuid],true,true from management_companies mc where mc.leader_profile_id=#5;
      insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted) values
      (#32,#6,#1,'tenant@example.invalid','Fixture tenant',true),(#33,#10,#3,'second-tenant@example.invalid','Other tenant',true);
      insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent)
        values (#41,#21,#1,#32,current_date,current_date+300,500),(#42,#24,#3,#33,current_date,current_date+300,500);
      insert into invite_tokens(id,token,email,role,landlord_id,metadata) values
      (#51,'test-individual-invite','invitee@example.invalid','staff',#1,'{"can_view_properties":true,"can_view_units":true,"can_edit_units":false,"all_properties":false}');`);
    const acl = await one(`select has_function_privilege('authenticated','public.recalculate_charge_paid(uuid)','execute') as ledger,
      has_function_privilege('anon','public.accept_profile_invitation(text,text,text,text)','execute') as anonymous_invite,
      has_function_privilege('authenticated','public.accept_tenant_invite(uuid)','execute') as old_route`);
    assert.deepEqual(acl, { ledger: false, anonymous_invite: false, old_route: false });
    const portfolio = async () => (await db.query('select name from public.properties order by name')).rows.map(r => r.name);
    await asUser(4);
    assert.deepEqual(await portfolio(), ['A1','A2']);
    const files = await one('select can_read_lease_document($1) as own, can_read_lease_document($2) as unrelated',
      [id(1)+'/'+id(41)+'/fixture.pdf', id(3)+'/'+id(42)+'/fixture.pdf']);
    assert.deepEqual(files,{own:true,unrelated:false});
    await db.query('update profiles set full_name = $1 where id = $2', ['New display name',id(4)]);
    assert.equal((await one('select full_name from profiles where id=$1',[id(4)])).full_name,'New display name');
    await assert.rejects(db.query('update profiles set staff_max_landlords = 3 where id=$1',[id(4)]), /Only your name|access|permission/i);
    await asUser(5);
    assert.deepEqual(await portfolio(), ['A1','A2','B']);
    const contract = await one("select management_permission_flag('can_edit_units',$1) as a, management_permission_flag('can_edit_units',$2) as b",[id(1),id(2)]);
    assert.deepEqual(contract,{a:true,b:false});
    await db.query("update units set monthly_rent=525 where id=$1", [id(21)]);
    const otherMarket = await db.query("update units set monthly_rent=525 where id=$1 returning id", [id(23)]);
    assert.deepEqual(otherMarket.rows,[]);
    await asUser(7);
    assert.deepEqual(await portfolio(), ['A1']);
    await asUser(8);
    await db.query("select accept_profile_invitation($1,$2)",['test-individual-invite','New employee']);
    await db.query("select accept_profile_invitation($1,$2)",['test-individual-invite','New employee']);
    assert.deepEqual(await one('select role,landlord_id from profiles where id = $1',[id(8)]),{role:'staff',landlord_id:id(1)});
    assert.deepEqual(await one('select can_view_units,can_edit_units from staff_permissions where staff_profile_id = $1',[id(8)]),{can_view_units:true,can_edit_units:false});
    for (const [offset, limit, expected] of [[0,0,0],[1,1,1],[2,8,8],[3,null,2],[4,undefined,2]]) {
      await db.exec('reset role');
      const account = 70 + offset;
      const email = 'fixture-ipm-' + offset + '@example.invalid';
      const token = 'fixture-ipm-' + offset;
      await db.query('insert into auth.users(id,email) values($1,$2)', [id(account), email]);
      await db.query("insert into invite_tokens(token,email,role,metadata) values($1,$2,'staff',$3::jsonb)",
        [token,email,JSON.stringify({staff_type:'freelancer',staff_max_landlords:limit})]);
      await asUser(account);
      await db.query('select accept_profile_invitation($1,$2)', [token,'Fixture IPM']);
      assert.deepEqual(await one('select staff_type, staff_max_landlords from profiles where id=$1', [id(account)]),
        {staff_type:'freelancer',staff_max_landlords:expected});
    }
    await db.exec('reset role');
    await sql(`insert into countries(id,name,code,currency_code) values(#62,'Sample market one','XQ','USD'),(#63,'Sample market two','XR','USD');
      insert into invite_tokens(id,token,email,role,country_id,metadata,created_at) values
      (#55,'fixture-assigned-market','country-staff@example.invalid','admin_staff',#62,'{}',now()-interval '1 hour'),
      (#56,'fixture-other-invite','country-staff@example.invalid','admin_staff',#63,'{}',now());`);
    await asUser(9);
    await db.query('select accept_profile_invitation($1,$2)', ['fixture-assigned-market','Country employee']);
    const countries = await one('select is_admin_staff_for_country($1) as assigned,is_admin_staff_for_country($2) as other',[id(62),id(63)]);
    assert.deepEqual(countries, {assigned:true,other:false});
    await assert.rejects(db.query('update profiles set country_id=$1 where id=$2',[id(63),id(9)]),/Only your name|access|permission/i);
    await asUser(1);
    const beforeLink = await one('select * from search_tenant_by_email($1,$2)',['tenant@example.invalid',id(1)]);
    assert.deepEqual(beforeLink,{tenant_profile_id:null,full_name:null,email:'tenant@example.invalid',phone:null,account_found:true});
    await assert.rejects(sql(`insert into leases(unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent)
      values(#23,#1,#32,current_date,current_date+100,500)`),/Choose a unit/i);
    await asUser(6);
    await sql(`insert into payment_submissions(lease_id,tenant_id,amount_claimed,payment_date,payment_method)
      values (#41,#32,25,current_date,'cash')`);
    await sql(`insert into maintenance_requests(unit_id,lease_id,landlord_id,submitted_by_profile_id,description)
      values (#21,#41,#1,#6,'Fixture repair')`);
    await assert.rejects(sql(`insert into maintenance_requests(unit_id,lease_id,landlord_id,submitted_by_profile_id,description)
      values (#22,#41,#1,#6,'Fixture repair')`),/row.level security|permission/i);
    await db.exec('reset role');
    const audit = await one("select details from audit_logs where target_table='profiles' and target_id=$1 and action='update' order by created_at desc limit 1",[id(4)]);
    assert.deepEqual(audit.details,{changed_fields:['full_name']});
    console.log('PASS: fresh schema and repeated migrations; personal staff, PMC leader, PMC staff, scoped updates, invite retry, private lookup, accepted lease and minimized audit.');
  } finally { await db.close(); }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
