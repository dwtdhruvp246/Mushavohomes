// A disposable PostgreSQL database and invented identities only. No hosted accounts or files.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname,'..',file),'utf8').replaceAll('\r','');
const id = n => '88000000-0000-4000-8000-' + String(n).padStart(12,'0');
const archive = 'mushavo_private.legacy_identity_data';

test('Phase 2 isolates old identity numbers and stops collecting them during registration and invitations', async t => {
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  const migration = read('supabase/migrations/20261212120738_phase_two_tenant_privacy.sql').trim();
  const schema = read('rentradar_loop1_schema.sql');
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration),
    'canonical privacy migration');
  await providerFixture(db);
  await install(db,schema.split(migration)[0]);
  const rows = async (sql, args = []) => (await db.query(sql,args)).rows;
  const first = async (sql,args) => (await rows(sql,args))[0];
  const fixture = sql => db.exec('reset role; ' + sql.replace(/#(\d+)/g, (_,n) => "'" + id(n) + "'"));
  const login = async n => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id(n)]);
    await db.exec('set role authenticated');
  };
  const denied = action => assert.rejects(action, {code:'42501'});
  const register = (phone = '0000555666') =>
    first("select register_tenant_account('Test tenant',$1,p_country_id => $2) as id",[phone,id(10)]);
  await fixture(`
    insert into public.countries(id,name,code,market_enabled_at) values (#10,'Test market','XZ',now());
    insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
      (#1,'owner@example.invalid',now(),'{}'),
      (#2,'tenant@example.invalid',now(),'{"mushavo_signup":"tenant_direct","id_number":"FIXTURE-USER","keep":true}'),
      (#3,'other@example.invalid',now(),'{}'),(#4,'admin@example.invalid',now(),'{}'),
      (#5,'new@example.invalid',now(),'{}'),(#6,'invitee@example.invalid',now(),'{}'),
      (#7,'legacy@example.invalid',now(),'{}'),(#8,'staff@example.invalid',now(),'{}'),
      (#9,'unrelated@example.invalid',now(),'{}');
    insert into auth.identities(id,user_id,provider,identity_data) values
      (#21,#2,'email','{"id_number":"FIXTURE-EMAIL","keep":true}'),
      (#22,#2,'google','{"id_number":"other-provider"}');
    insert into public.profiles(id,email,full_name,role) values
      (#1,'owner@example.invalid','Owner','landlord'),(#2,'tenant@example.invalid','Tenant','tenant'),
      (#3,'other@example.invalid','Other','landlord'),(#4,'admin@example.invalid','Admin','super_admin'),
      (#9,'unrelated@example.invalid','Unrelated','tenant');
    insert into public.profiles(id,email,full_name,role,landlord_id)
      values (#8,'staff@example.invalid','Staff','staff',#1);
    insert into public.landlord_subscriptions(landlord_id) values (#1),(#3) on conflict do nothing;
    insert into public.staff_permissions(staff_profile_id,landlord_id,all_properties,can_view_tenants)
      values (#8,#1,true,true);
    set request.jwt.claim.sub = #1;
    insert into public.tenants(id,landlord_id,profile_id,full_name,email,phone,id_number,invite_accepted)
      values (#11,#1,#2,'Tenant','tenant@example.invalid','0000111222','FIXTURE-TENANT',true);
    insert into public.tenant_applications(id,landlord_id,tenant_id,applicant_name,applicant_email,applicant_id_number)
      values (#12,#1,#11,'Tenant','tenant@example.invalid','FIXTURE-APPLICATION');
    insert into public.invite_tokens(id,landlord_id,role,token,email,metadata)
      values (#13,#1,'tenant','fixture-invitation','invitee@example.invalid','{"id_number":"FIXTURE-INVITE","full_name":"Invited"}'),
      (#15,#1,'tenant','blank-invitation','blank@example.invalid','{"id_number":"","full_name":"Blank"}');
    insert into public.audit_logs(id,target_table,action,target_id,details)
      values (#14,'tenants','update',#11,'{"old":{"id_number":"FIXTURE-OLD","phone":"old"},"new":{"id_number":"FIXTURE-NEW","phone":"new"}}');
    reset request.jwt.claim.sub;
  `);
  // A published full before-image could include the old ID during the cleanup.
  await db.exec('alter table public.tenants replica identity full');
  await assert.rejects(install(db,migration),/Realtime/);
  await db.exec('rollback; alter table public.tenants replica identity default');
  assert.deepEqual(await first('select id_number from tenants'),{id_number:'FIXTURE-TENANT'});
  await install(db,migration);
  const saved = await rows(`select * from ${archive} order by source_id`);
  await install(db,migration);
  assert.deepEqual(await rows(`select * from ${archive} order by source_id`),saved,'rerun must not alter archived records');

  await t.test('quarantine preserves only the affected data and leaves other claims, history and links intact', async () => {
    const bySource = Object.fromEntries(saved.map(row => [row.source_table,row.payload]));
    assert.deepEqual(bySource['public.tenants'],{id_number:'FIXTURE-TENANT'});
    assert.deepEqual(bySource['public.tenant_applications'],{applicant_id_number:'FIXTURE-APPLICATION'});
    assert.deepEqual(bySource['public.invite_tokens'],{id_number:'FIXTURE-INVITE'});
    assert.deepEqual(bySource['auth.users'],{id_number:'FIXTURE-USER'});
    assert.deepEqual(bySource['auth.identities'],{id_number:'FIXTURE-EMAIL'});
    assert.deepEqual(bySource['public.audit_logs'],{old:{id_number:'FIXTURE-OLD'},new:{id_number:'FIXTURE-NEW'}});
    assert.deepEqual(await first('select raw_user_meta_data from auth.users where id=$1',[id(2)]),
      {raw_user_meta_data:{mushavo_signup:'tenant_direct',keep:true}});
    assert.deepEqual(await rows('select identity_data from auth.identities order by id'),
      [{identity_data:{keep:true}},{identity_data:{id_number:'other-provider'}}]);
    assert.deepEqual(await first('select landlord_id,profile_id,id_number,invite_accepted from tenants where id=$1',[id(11)]),
      {landlord_id:id(1),profile_id:id(2),id_number:null,invite_accepted:true});
    assert.deepEqual(await first('select tenant_id,applicant_id_number from tenant_applications'),
      {tenant_id:id(11),applicant_id_number:null});
    assert.deepEqual(await rows('select metadata from invite_tokens order by id'),
      [{metadata:{full_name:'Invited'}},{metadata:{full_name:'Blank'}}]);
    assert.equal(saved.length,6,'blank identity fields do not need a retention hold');
    assert.deepEqual(await first('select details from audit_logs where id=$1',[id(14)]),
      {details:{old:{phone:'old'},new:{phone:'new'}}});
  });

  await t.test('no browser role, including super admin, can retrieve the archive or a full ID via routine reads', async () => {
    assert.deepEqual(await first("select relrowsecurity from pg_class where oid=$1::regclass",[archive]),{relrowsecurity:true});
    assert.deepEqual(await rows("select * from pg_publication_tables where tablename='legacy_identity_data'"),[]);
    for (const role of ['anon','authenticated','service_role']) {
      assert.deepEqual(await first("select has_table_privilege($1,$2,'select,insert,update,delete') as direct",[role,archive]),
        {direct:false});
    }
    await db.exec('set role anon');
    await denied(rows(`select * from ${archive}`));
    await denied(register());
    assert.deepEqual(await first("select metadata from validate_invite_token('fixture-invitation')"),{metadata:{full_name:'Invited'}});
    for (const who of [1,2,3,4,8,9]) {
      await login(who);
      await denied(rows(`select * from ${archive}`));
      const tenants = await rows('select * from tenants where id=$1',[id(11)]);
      assert.equal(tenants.length, [3,9].includes(who) ? 0 : 1, 'tenant visibility for account ' + who);
      for (const table of ['tenant_applications','invite_tokens','audit_logs']) {
        assert.doesNotMatch(JSON.stringify(await rows('select * from ' + table)),/FIXTURE-/);
      }
      assert.doesNotMatch(JSON.stringify(tenants),/FIXTURE-/);
    }
    await login(1);
    assert.deepEqual(await first("select * from search_tenant_by_email('tenant@example.invalid',$1)",[id(1)]),
      {tenant_profile_id:null,full_name:null,email:'tenant@example.invalid',phone:null,account_found:true});
  });

  await t.test('direct identity writes are rejected, while ordinary contact edits remain possible', async () => {
    await login(1);
    for (const sql of [
      "update tenants set id_number='DISALLOWED' where id=$1",
      "update tenant_applications set applicant_id_number='DISALLOWED' where tenant_id=$1",
      "update invite_tokens set metadata=metadata || '{\"id_number\":\"DISALLOWED\"}' where id=$1"
    ]) {
      await assert.rejects(rows(sql,[id(sql.includes('invite_tokens') ? 13 : 11)]), err => ['23514','42501'].includes(err.code));
    }
    assert.deepEqual(await first("update tenants set phone='0000222333' where id=$1 returning phone",[id(11)]),
      {phone:'0000222333'});
  });

  await t.test('pending legacy values keep their source records until reviewed, without blocking ordinary archiving', async () => {
    await login(4);
    for (const archived of [true,false]) {
      await rows('select set_tenant_relationship_archived($1,$2)',[id(11),archived]);
      assert.deepEqual(await first('select archived_at is not null as archived from tenants where id=$1',[id(11)]),{archived});
    }
    await db.exec('reset role');
    const sources = [['tenant_applications',12],['invite_tokens',13],['audit_logs',14],['tenants',11],['auth.users',2]];
    for (const [table,key] of sources) {
      const refusal = table === 'auth.users' ? {code:'23503',constraint:'legacy_identity_data_auth_user_id_fkey'} : {code:'23503'};
      await assert.rejects(rows('delete from ' + table + ' where id=$1',[id(key)]),refusal);
    }
    await assert.rejects(rows('update invite_tokens set id=$1 where id=$2',[id(41),id(13)]),{code:'23503'});
    // Simulate an authorized disposal in a transaction that cannot affect any other test.
    await db.exec('begin');
    try {
      assert.deepEqual(await first('delete from invite_tokens where id=$1 returning id',[id(15)]),{id:id(15)});
      await db.exec(`delete from ${archive}`);
      for (const [table,key] of sources) {
        assert.deepEqual(await first('delete from ' + table + ' where id=$1 returning id',[id(key)]),{id:id(key)});
      }
    } finally { await db.exec('rollback'); }
    assert.deepEqual(await rows(`select * from ${archive} order by source_id`),saved);
  });

  await t.test('new and old signup clients preserve phone uniqueness and idempotence without collecting or matching IDs', async () => {
    await login(2);
    assert.deepEqual(await register(),{id:id(11)});
    await login(1);
    await assert.rejects(register(),/eligible/i);
    await login(5);
    await assert.rejects(register('000 0222333'),/already exists/i);
    const account = await register();
    assert.deepEqual(await register(),account);
    await fixture(`
      update auth.users set raw_user_meta_data='{"mushavo_signup":"tenant_direct","id_number":"STALE","keep":true}'
        where id in (#7,#9);
      insert into auth.identities(id,user_id,provider,identity_data)
        values (#23,#7,'email','{"id_number":"STALE","keep":true}');`);
    await login(7);
    const legacy = await first("select register_tenant_account('Legacy','0000111999','FIXTURE-TENANT',$1) as id",[id(10)]);
    assert.notEqual(legacy.id,account.id);
    await db.exec('reset role');
    assert.deepEqual(await first('select raw_user_meta_data from auth.users where id=$1',[id(7)]),
      {raw_user_meta_data:{mushavo_signup:'tenant_direct',keep:true}});
    assert.deepEqual(await first('select identity_data from auth.identities where id=$1',[id(23)]),{identity_data:{keep:true}});
    assert.deepEqual(await first("select raw_user_meta_data->>'id_number' as value from auth.users where id=$1",[id(9)]),
      {value:'STALE'});
    assert.deepEqual(await rows('select id from tenants where id_number is not null'),[]);
    assert.deepEqual(await rows(`select * from ${archive} order by source_id`),saved);
    await fixture('update profiles set access_suspended_at=now() where id=#5');
    await login(5);
    await assert.rejects(register(),/eligible|suspended/i);
  });

  await t.test('tenant invitations still require the intended email, a phone and explicit acceptance', async () => {
    await login(3);
    await assert.rejects(rows("select * from create_tenant_invite($1,'Guest','0000888999','newguest@example.invalid')",[id(1)]),/permission/);
    await login(1);
    const invite = await first("select * from create_tenant_invite($1,'Guest','0000888999','newguest@example.invalid')",[id(1)]);
    assert.ok(invite.tenant_id && invite.invite_token);
    assert.deepEqual(await rows('select has_signup_invitation(t) as pending from tenants t order by invite_accepted'),
      [{pending:true},{pending:false}]);
    await rows("select * from create_tenant_invite($1,'Legacy','0000888000','legacyguest@example.invalid','DISALLOWED')",[id(1)]);
    const accept = () => rows("select accept_profile_invitation('fixture-invitation','Invited','0000999000')");
    await login(9);
    await denied(accept());
    await login(6);
    await assert.rejects(rows("select accept_profile_invitation('fixture-invitation','Invited')"),/phone/i);
    await accept();
    await accept();
    assert.deepEqual(await rows('select landlord_id,invite_accepted from tenants'),[{landlord_id:id(1),invite_accepted:true}]);
    await db.exec('reset role');
    assert.deepEqual(await rows("select id from invite_tokens where metadata ? 'id_number'"),[]);
    assert.deepEqual(await rows('select id from tenants where id_number is not null'),[]);
    assert.deepEqual(await rows(`select * from ${archive} order by source_id`),saved);
  });
});
