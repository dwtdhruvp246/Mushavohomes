// Isolated database regression with invented tenant, landlord and staff records.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const root = path.join(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8').replaceAll('\r', '');
const id = number => '20000000-0000-4000-9000-' + String(number).padStart(12, '0');

async function checkClientActions() {
  const html = read('client.html');
  const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
  const calls = [];
  const database = { rpc: async (method, args) => { calls.push([method,args.p_tenant_id,args.p_archived]); return {}; } };
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window:{supabase:{createClient:() => database}}
  });
  app.requestConfirm = async () => true;
  app.confirmRecentSignIn = async () => true;
  app.loadSuperAdminData = async () => {};
  const row = {id:id(33),landlord_id:id(1),full_name:'Demo tenant'};
  await app.archiveAdminTenant(row);
  await app.unarchiveAdminTenant(row);
  app.requestConfirm = async () => false;
  await app.archiveAdminTenant(row);
  await app.archiveAdminTenant({id:id(30),landlord_id:null});
  assert.deepEqual(calls,[
    ['set_tenant_relationship_archived',id(33),true],['set_tenant_relationship_archived',id(33),false]
  ]);
}

async function test() {
  await checkClientActions();
  const db = new PGlite({ extensions: { pgcrypto } });
  const query = (sql, values = []) => db.query(sql, values);
  const first = async (sql, values = []) => (await query(sql, values)).rows[0];
  const seed = sql => db.exec(sql.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
  const actor = async number => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)", [id(number)]);
    await db.exec('set role authenticated');
  };
  const managementArchive = row => query('select public.delete_tenant_account($1)', [id(row)]);
  const adminArchive = (row, archived) => query('select public.set_tenant_relationship_archived($1,$2)', [id(row), archived]);
  try {
    await providerFixture(db);
    const schema = read('rentradar_loop1_schema.sql');
    const patch = read('existing_database_patch.sql');
    const migration = read('supabase/migrations/20261208205000_scoped_tenant_archive.sql');
    assert.ok(schema.includes(migration.trim()) && patch.includes(migration.trim()));
    await install(db, schema);
    await install(db, migration);
    await install(db, migration);
    await seed(`
      insert into countries(id,name,code) values (#91,'Demo country A','XQ'),(#92,'Demo country B','XR');
      insert into auth.users(id,email) select account,email from (values
        (#1::uuid,'owner-a@example.invalid'),(#2::uuid,'owner-b@example.invalid'),(#3::uuid,'tenant@example.invalid'),
        (#4::uuid,'other@example.invalid'),(#5::uuid,'worker@example.invalid'),(#6::uuid,'company@example.invalid'),
        (#7::uuid,'admin-a@example.invalid'),(#8::uuid,'admin-b@example.invalid')) as actors(account,email);
      insert into profiles(id,full_name,email,role,country_id) values
        (#1,'Owner A','owner-a@example.invalid','landlord',#91),(#2,'Owner B','owner-b@example.invalid','landlord',#92),
        (#3,'Tenant','tenant@example.invalid','tenant',#91),(#4,'Other tenant','other@example.invalid','tenant',#91),
        (#6,'PMC','company@example.invalid','management_leader',#91),
        (#7,'Region A','admin-a@example.invalid','admin_staff',#91),(#8,'Region B','admin-b@example.invalid','admin_staff',#92);
      insert into profiles(id,full_name,email,role,landlord_id) values (#5,'Employee','worker@example.invalid','staff',#1);
      insert into landlord_subscriptions(landlord_id,property_limit,unit_limit) values (#1,4,4),(#2,4,4);
      insert into properties(id,landlord_id,name,city,address) values
        (#11,#1,'A1','City','A1'),(#12,#1,'A2','City','A2'),(#13,#2,'B','City','B');
      insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A1',300),(#22,#12,'A2',300),(#23,#13,'B',300);
      insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted) values
        (#30,#3,null,'Independent tenant','tenant@example.invalid',true),
        (#31,#3,#1,'First relationship','tenant@example.invalid',true),(#32,#3,#2,'Second relationship','tenant@example.invalid',true),
        (#33,#4,#1,'Inactive tenancy','other@example.invalid',true), (#34,#4,#2,'Other inactive tenancy','other@example.invalid',true);
      insert into leases(id,landlord_id,tenant_id,unit_id,start_date,end_date,monthly_rent,lease_document_path) values
        (#41,#1,#31,#21,current_date,current_date+180,300,null),(#42,#1,#31,#22,current_date,current_date+180,300,null),
        (#43,#2,#32,#23,current_date,current_date+180,300,#2::text || '/' || #43::text || '/lease.pdf');
      insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,receipt_number)
        values (#51,#43,50,current_date,'cash','other',#2,'DEMO-RECEIPT');
      insert into storage.objects(id,bucket_id,name,owner_id) values (#61,'lease-documents',#2::text || '/' || #43::text || '/lease.pdf',#3::text);
      insert into staff_permissions(staff_profile_id,landlord_id,all_properties,property_ids,can_view_tenants,can_archive_tenants,can_view_units,can_mark_units_vacant)
        values (#5,#1,false,array[#11::uuid],true,true,true,true);
      insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,can_view_units,can_view_tenants,can_archive_tenants,can_terminate_leases)
        select mc.id,#6,contract.owner,true,true,true,contract.archives,true from management_companies mc
          cross join (values (#1::uuid,false),(#2::uuid,true)) as contract(owner,archives) where mc.leader_profile_id=#6;
    `);
    assert.equal((await first("select has_function_privilege('anon','public.delete_tenant_account(uuid)','execute') allowed")).allowed,false);
    const lookup = read('supabase/migrations/20261213130000_tenant_link_lookup.sql');
    assert.ok(schema.includes(lookup.trim()) && patch.includes(lookup.trim()));
    await install(db, lookup);
    // Older tabs still request a link on every refresh. Verify no tenant row changed.
    const linkVersions = async () => (await query('select id, xmin::text from tenants order by id')).rows;
    const beforeRefresh = await linkVersions();
    await actor(3);
    for (let n = 0; n < 3; n++) {
      const { linked } = await first('select public.link_current_tenant_account() as linked');
      assert.ok([30, 31, 32].some(n => id(n) === linked));
    }
    assert.equal((await query('select * from public.tenant_landlord_relationships()')).rows.length, 2);
    assert.equal((await query("select id from leases where status='active'")).rows.length, 3);
    for (const lease of [41,42,43]) {
      const periods = (await query('select * from public.get_payment_form_rent_periods($1)', [id(lease)])).rows;
      assert.ok(periods.length && periods.every(row => row.lease_id === id(lease) && !row.review_reason));
    }
    await db.exec('reset role');
    assert.deepEqual(await linkVersions(), beforeRefresh);
    await actor(7);
    await assert.rejects(adminArchive(30,true), /unavailable/i);
    await assert.rejects(adminArchive(31,true), /active leases/i);
    await adminArchive(33,true);
    await adminArchive(33,true);
    await adminArchive(33,false);
    await adminArchive(33,false);
    await assert.rejects(query('update tenants set archived_at=now() where id=$1',[id(33)]),/archive action|permission/i);
    await assert.rejects(query('update profiles set archived_at=now() where id=$1',[id(3)]),/independent tenant account|permission/i);
    await actor(2);
    await managementArchive(34);
    await actor(8);
    await assert.rejects(adminArchive(33,true), /unavailable/i);
    await actor(5);
    await assert.rejects(managementArchive(31), /within your assignment/i);
    await actor(6);
    await assert.rejects(managementArchive(31), /unavailable/i);
    await managementArchive(32);
    await managementArchive(32);
    await actor(3);
    await assert.rejects(managementArchive(31), /unavailable/i);
    await db.exec('reset role');
    assert.deepEqual((await query('select id,status from leases order by id')).rows, [
      {id:id(41),status:'active'}, {id:id(42),status:'active'}, {id:id(43),status:'terminated'}
    ]);
    assert.deepEqual((await query('select id,status from units order by id')).rows, [
      {id:id(21),status:'occupied'}, {id:id(22),status:'occupied'}, {id:id(23),status:'vacant'}
    ]);
    assert.equal((await first('select count(*)::int n from auth.users where id=$1',[id(3)])).n,1);
    assert.equal((await first('select archived_at from profiles where id=$1',[id(3)])).archived_at,null);
    assert.deepEqual((await query('select id,archived_at is null as active,profile_id from tenants where profile_id=$1 order by id',[id(3)])).rows,[
      {id:id(30),active:true,profile_id:id(3)}, {id:id(31),active:true,profile_id:id(3)}, {id:id(32),active:false,profile_id:id(3)}
    ]);
    assert.deepEqual(await first('select amount_paid::int as amount,receipt_number from payments where id=$1',[id(51)]),{amount:50,receipt_number:'DEMO-RECEIPT'});
    assert.equal((await first('select o.name from storage.objects o join leases l on l.lease_document_path=o.name where l.id=$1 and o.id=$2',[id(43),id(61)])).name,
      id(2)+'/'+id(43)+'/lease.pdf');
    await actor(2);
    await assert.rejects(query("update leases set status='active' where id=$1",[id(43)]), /accepted this landlord relationship/i);
    await actor(4);
    await query('select drop_tenant_landlord($1)',[id(33)]);
    await actor(7);
    await assert.rejects(adminArchive(33,false), /fresh tenant invitation/i);
    await db.exec('reset role');
    await seed('update profiles set access_suspended_at=now() where id=#1');
    await actor(1);
    await assert.rejects(managementArchive(31), /active account/i);
    console.log('PASS: scoped archive and retry, country and contract permissions, all-lease rollback, tenant consent, login, other tenancy, receipt, evidence and occupancy.');
  } finally { await db.close(); }
}
test().catch(error => { console.error(error.message); process.exitCode=1; });
