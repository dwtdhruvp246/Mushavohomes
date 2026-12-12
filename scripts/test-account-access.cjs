// Local PostgreSQL authority checks using synthetic accounts and Storage metadata.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const root = path.resolve(__dirname, '..');
const id = n => `00000000-0000-0000-0000-${String(n).padStart(12, '0')}`;

async function install(db) {
  await db.exec(fs.readFileSync(path.join(__dirname, 'test-support/account-platform.sql'), 'utf8'));
  await db.exec(fs.readFileSync(path.join(__dirname, 'test-support/session-fixture.sql'), 'utf8'));
  const schema = fs.readFileSync(path.join(root, 'rentradar_loop1_schema.sql'), 'utf8').replaceAll('\r', '');
  for (const section of schema.split(/^commit;[ \t]*$/mi)) {
    if (section.trim()) await db.exec(section + (/^begin;[ \t]*$/mi.test(section) ? '\ncommit;' : ''));
  }
}

test('account status, private row, API and file boundaries', async t => {
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  await install(db);
  const run = (sql, args = []) => db.query(sql, args);
  const first = async (sql, args = []) => Object.values((await run(sql,args)).rows[0])[0];
  const role = async (num, name = 'authenticated') => {
    await db.exec(`reset role; set request.jwt.claim.sub = '${num ? id(num) : ''}'; set role ${name}`);
  };
  const admin = () => role(90, 'postgres');
  const state = () => first('select public.my_account_access_state()');
  const allowsRequest = async (url, method = 'POST') => {
    await run("select set_config('request.path',$1,false), set_config('request.method',$2,false)",[url,method]);
    return run('select public.mushavo_guard_data_request()');
  };
  await run('insert into auth.users(id,email) values ($1,$2)',[id(10),'onboarding@example.invalid']);
  const profiles = [[90,'super_admin'],[1,'landlord'],[2,'landlord'],[3,'tenant'],[4,'staff'],[5,'staff'],[6,'management_leader'],[7,'management_staff'],[8,'admin_staff'],[9,'staff']];
  for (const [n, roleName] of profiles) {
    await run('insert into auth.users(id,email) values ($1,$2)',[id(n),`test${n}@example.invalid`]);
    await run(`insert into public.profiles(id,role,full_name,email,staff_type,landlord_id) values($1,$2,$3,$4,$5,$6)`,
      [id(n),roleName,`Test ${n}`,`test${n}@example.invalid`,n===5?'freelancer':'landlord',n===4?id(1):null]);
  }
  await admin();
  for (const n of [1,2]) await run("insert into public.landlord_subscriptions(landlord_id) values($1) on conflict do nothing",[id(n)]);
  await run('insert into public.staff_permissions(staff_profile_id,landlord_id) values ($1,$2)',[id(4),id(1)]);
  const companyId = await first("update public.management_companies set subscription_status='active' where leader_profile_id=$1 returning id",[id(6)]);
  await run('insert into public.management_staff_permissions(management_company_id,staff_profile_id) values($1,$2)',[companyId,id(7)]);
  await run("insert into public.properties(id,landlord_id,name,address,city) values($1,$2,'Test home','Test street','Test city')",[id(21),id(1)]);
  await run("insert into public.units(id,property_id,unit_number,monthly_rent) values($1,$2,'A',100)",[id(22),id(21)]);
  await run("insert into public.tenants(id,landlord_id,profile_id,full_name,email,invite_accepted) values($1,$2,$3,'Fixture tenant','test3@example.invalid',true)",[id(23),id(1),id(3)]);
  const fileName = `${id(1)}/${id(24)}/fixture.pdf`;
  await run("insert into public.leases(id,landlord_id,tenant_id,unit_id,start_date,end_date,monthly_rent,lease_document_path) values($1,$2,$3,$4,current_date-1,current_date+30,100,$5)",[id(24),id(1),id(23),id(22),fileName]);
  await run("set storage.operation='object.get_authenticated'");
  await run("insert into storage.objects(bucket_id,name) values ('lease-documents',$1)",[fileName]);
  const privateRows = () => first('select count(*)::int from public.properties');
  const canDownload = () => first("select public.can_download_private_file('lease-documents',$1)",[fileName]);

  await t.test('current owner, independent tenant, other owner, personal staff, IPM and PMC initial entitlements',async () => {
    for (const n of [1,2,3,4,5,6,7,8,90]) { await role(n); assert.equal(await state(),'active',`account ${n}`); }
    await role(1); assert.equal(await privateRows(),1); assert.equal(await canDownload(),true);
    assert.deepEqual((await run("select name from storage.objects where bucket_id='lease-documents'")).rows,[]);
    await role(2); assert.equal(await privateRows(),0); assert.equal(await canDownload(),false);
    await role(9); assert.equal(await state(),'pending');
    await role(10); assert.equal(await state(),'onboarding'); await allowsRequest('/rpc/register_tenant_account');
    await allowsRequest('/countries','GET'); await allowsRequest('/rpc/signup_markets'); await allowsRequest('/rpc/signup_market_enabled'); await assert.rejects(allowsRequest('/rpc/get_admin_dashboard'), {code:'42501'});
    await role(0,'anon'); await allowsRequest('/rpc/get_public_unit_listings','GET');
    await assert.rejects(state(), {code:'42501'});
  });
  await t.test('suspension hides existing rows/files, blocks private RPC requests, preserves account support and reactivation',async () => {
    await admin(); await run("update public.landlord_subscriptions set access_suspended_at=now() where landlord_id=$1",[id(1)]);
    for (const n of [1,4]) { await role(n); assert.equal(await state(),'suspended'); assert.equal(await privateRows(),0); assert.equal(await canDownload(),false); }
    await role(1); await assert.rejects(allowsRequest('/rpc/get_current_profile'),{code:'42501'});
    await assert.rejects(run("insert into public.properties(landlord_id,name,address,city) values($1,'Blocked','Example','Test')",[id(1)]),{code:'42501'});
    await allowsRequest('/rpc/my_account_access_state'); await allowsRequest('/rpc/submit_account_request'); await allowsRequest('/rpc/delete_push_subscription');
    await role(3); assert.equal(await state(),'active'); assert.equal(await canDownload(),true);
    await role(0,'service_role'); await allowsRequest('/rpc/get_current_profile');
    await admin(); await run("update public.landlord_subscriptions set access_suspended_at=null where landlord_id=$1",[id(1)]);
    await role(1); assert.equal(await privateRows(),1); assert.equal(await canDownload(),true);
  });
  await t.test('expiry, UTC last day and free plan exception; parent archive, company subscription, and IPM',async () => {
    await admin(); await run("update public.landlord_subscriptions set expires_at=(now() at time zone 'UTC')::date-1 where landlord_id=$1",[id(1)]);
    await role(1); assert.equal(await state(),'active');
    for (const status of ['trial','active']) {
      await admin(); await run("update public.landlord_subscriptions set subscription_plan='starter',status=$1 where landlord_id=$2",[status,id(1)]);
      for (const n of [1,4]) { await role(n); assert.equal(await state(),'expired'); }
    }
    await admin(); await run("update public.landlord_subscriptions set expires_at=((now() at time zone 'UTC')::date at time zone 'UTC') where landlord_id=$1",[id(1)]);
    await role(1); assert.equal(await state(),'active');
    await admin(); await run('update public.profiles set archived_at=now() where id=$1',[id(1)]);
    await role(1); assert.equal(await state(),'archived'); await role(4); assert.equal(await state(),'suspended');
    await admin(); await run("update public.management_companies set subscription_expires_at=(now() at time zone 'UTC')::date-1 where id=$1",[companyId]);
    for (const n of [6,7]) { await role(n); assert.equal(await state(),'expired'); }
    await admin(); await run("update public.management_companies set subscription_status='suspended' where id=$1",[companyId]);
    for (const n of [6,7]) { await role(n); assert.equal(await state(),'suspended'); }
    await admin(); await run("update public.profiles set staff_subscription_status='trial',staff_subscription_expires_at=(now() at time zone 'UTC')::date-1 where id=$1",[id(5)]);
    await role(5); assert.equal(await state(),'expired');
    await admin(); await run('update public.profiles set access_suspended_at=now() where id=$1',[id(8)]);
    await role(8); assert.equal(await state(),'suspended');
  });
  await t.test('every current public RLS table and six Storage buckets have the restrictive policy after repeat application',async () => {
    await admin(); await db.exec(fs.readFileSync(path.join(root,'supabase/migrations/20261208170500_account_access_boundary.sql'),'utf8'));
    const missing = await run(`select relname from pg_class c where c.relnamespace='public'::regnamespace and c.relrowsecurity
      and not exists(select from pg_policy p where p.polrelid=c.oid and p.polname='mushavo_account_access' and not p.polpermissive)`);
    assert.deepEqual(missing.rows,[]);
    const rule = await first("select qual from pg_policies where schemaname='storage' and tablename='objects' and policyname='mushavo_account_access'");
    for (const bucket of ['lease-documents','tenant-documents','inspection-files','listing-photos','maintenance-photos','payment-proofs']) assert.ok(rule.includes(bucket));
  });
});
