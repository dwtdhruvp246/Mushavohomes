// Isolated PostgreSQL with invented people, tenancy records and Storage metadata.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { before, after, test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const db = new PGlite({ extensions: { pgcrypto } });
const read = name => readFileSync(path.join(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const id = n => '40000000-0000-4000-8000-' + String(n).padStart(12, '0');
const seed = sql => db.exec(sql.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
const rows = async (sql, args = []) => (await db.query(sql, args)).rows;
const first = async (sql, args = []) => (await rows(sql, args))[0];
const code = expected => error => error.code === expected;
const runAs = async n => {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)", [n ? id(n) : '']);
  await db.exec(n ? 'set role authenticated' : 'set role anon');
};
const landlordRpc = (name, n, invite) => db.query('select public.' + name + '($1,$2)', [n ? id(n) : null, invite ? id(invite) : null]);
const archive = (n, invite) => landlordRpc('delete_landlord_account', n, invite);
const remove = (n, invite) => landlordRpc('permanently_delete_landlord_account', n, invite);
const restore = n => db.query('select public.unarchive_landlord_account($1)', [id(n)]);
const removeTenant = n => db.query('select public.permanently_delete_tenant_account($1)', [id(n)]);
const lead = () => db.query("select public.submit_listing_lead($1,'Demo Visitor','viewer@example.invalid','0100000000',null,null)",[id(210)]);

before(async () => {
  await providerFixture(db);
  await install(db, read('rentradar_loop1_schema.sql'));
  await install(db, read('supabase/migrations/20261208163001_account_requests_and_account_lifecycle.sql'));
  await install(db, read('supabase/migrations/20261208203000_private_listing_photos.sql'));
  // The legacy account and photo migrations above also replace listing RPCs.
  // Check restoration with the current routing and publishing rules in place.
  await install(db, read('supabase/migrations/20261224140000_enquiry_routing.sql'));
  await install(db, read('supabase/migrations/20261224160000_listing_handover.sql'));
  await install(db, read('supabase/migrations/20261224180000_listing_lease_and_enquiry_controls.sql'));
  const people = [
    [1,'super_admin'],[2,'admin_staff'],[3,'landlord'],[4,'landlord'],[5,'landlord'],[6,'landlord'],
    [7,'tenant',4],[8,'staff',4,'freelancer'],[9,'management_staff',4],[10,'staff',4],[11,'tenant'],[12,'landlord'],
    [13,'landlord'],[14,'landlord'],[15,'tenant'],[16,'tenant'],[17,'landlord'],[18,'management_leader'],[19,'tenant']
  ];
  for (const [n, role, legacyLandlord, kind = 'landlord'] of people) {
    const email = 'person-' + n + '@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())', [id(n),email]);
    await db.query('insert into profiles(id,full_name,email,role,landlord_id,staff_type) values ($1,$2,$3,$4,$5,$6)',
      [id(n),'Demo Person '+n,email,role,legacyLandlord ? id(legacyLandlord) : null,kind]);
  }
  await seed(`
    insert into landlord_subscriptions(landlord_id,property_limit,unit_limit) select id,4,4 from public.profiles where role='landlord' on conflict do nothing;
    update profiles set access_suspended_at='2021-02-03' where id=#8;
    insert into management_staff_permissions(management_company_id,staff_profile_id,status)
      select id,#9,'approved' from management_companies where leader_profile_id=#18;
    insert into invite_tokens(id,email,role,landlord_id,metadata) values (#100,'candidate@example.invalid','landlord',null,'{}'),
      (#101,'person-17@example.invalid','landlord',null,'{}'),(#102,'relative@example.invalid','tenant',#3,'{}'),
      (#103,'employee@example.invalid','staff',#3,'{}'),(#104,'outside@example.invalid','staff',#3,'{"staff_type":"freelancer"}'),
      (#105,'other@example.invalid','tenant',#5,'{}');
    update landlord_subscriptions set invite_token_id=#101 where landlord_id=#17;
    update invite_tokens set accepted_by=#17,used=true where id=#101;
    insert into landlord_subscriptions(invite_token_id) values (#100);
    insert into properties(id,landlord_id,name,city,address) values (#200,#3,'Demo building','City','Demo street');
    insert into units(id,property_id,unit_number,monthly_rent,bathrooms) values (#209,#200,'A',350,1),(#211,#200,'B',350,1);
    update landlord_subscriptions set subscription_plan='starter',status='active',expires_at=now()+interval '1 year' where landlord_id=#3;
    insert into unit_listings(id,landlord_id,property_id,unit_id,status,title,manager_profile_id,published_by,manager_role,photo_urls)
      values (#210,#3,#200,#209,'published','Demo vacancy',#8,#3,'landlord',array['https://example.invalid/old.jpg']);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted) values
      (#202,#11,#3,'Occupant','person-11@example.invalid',true),(#203,#11,#5,'Other relationship','person-11@example.invalid',true),
      (#204,#11,null,'Independent','person-11@example.invalid',true),(#205,#15,#5,'Empty link','person-15@example.invalid',true),
      (#206,#15,#6,'Other retained link','person-15@example.invalid',true),(#207,#19,#5,'Document link','person-19@example.invalid',true),
      (#208,#16,#5,'Storage link','person-16@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent) values
      (#220,#3,#211,#202,current_date-30,current_date+330,350);
    insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,receipt_number)
      values (#221,#220,75,current_date,'cash','rent',#3,'DEMO-PAYMENT');
    insert into tenant_documents(id,landlord_id,tenant_id,title,file_path,file_name) values
      (#222,#5,#207,'Demo tenancy attachment','private/demo.pdf','demo.pdf');
    insert into storage.objects(id,bucket_id,name,owner_id) values
      (#223,'lease-documents','demo/old-upload.pdf',#12::text),(#224,'tenant-documents',#5::text || '/' || #208::text || '/scan.pdf',null);
    insert into platform_payments(id,payer_type,landlord_id,amount_paid,period_start,period_end,currency_code)
      values (#225,'landlord',#13,17,'2020-01-01','2020-01-31','USD');
    insert into invite_tokens(id,landlord_id,email,role,metadata) values
      (#230,#5,'person-15@example.invalid','tenant',jsonb_build_object('tenant_id',#205::text)),
      (#231,#6,'person-15@example.invalid','tenant',jsonb_build_object('tenant_id',#206::text)),
      (#232,#5,'person-15@example.invalid','tenant',jsonb_build_object('tenant_id',#207::text));
  `);
});
after(() => db.close());

test('only a current super administrator can archive, restore or remove a relationship or account', async () => {
  await db.exec('reset role');
  for (const fn of ['delete_landlord_account(uuid,uuid)','permanently_delete_landlord_account(uuid,uuid)',
                    'permanently_delete_tenant_account(uuid)', 'unarchive_landlord_account(uuid)']) {
    assert.equal((await first("select has_function_privilege('anon',$1,'execute') allowed", ['public.' + fn])).allowed, false);
  }
  await runAs(2);
  for (const call of [() => archive(3), () => restore(3), () => remove(4), () => removeTenant(205)]) {
    await assert.rejects(call(), code('42501'));
  }
  for (const [pause, undo] of [['archived_at=now()','archived_at=null'],['access_suspended_at=now()','access_suspended_at=null'],
                               ["staff_subscription_status='suspended'","staff_subscription_status='free'"]]) {
    await db.exec('reset role'); await seed('update profiles set '+pause+' where id=#1');
    await runAs(1);
    await assert.rejects(remove(4), code('42501'));
    await db.exec('reset role'); await seed('update profiles set '+undo+' where id=#1');
  }
});

test('landlord archive preserves signed records and old entitlements, removes public leads, and restores only the profile', async () => {
  await db.exec('reset role');
  const preserved = () => first(`select (select to_jsonb(s) from landlord_subscriptions s where s.landlord_id=$1) subscription,
    (select to_jsonb(t) from tenants t where t.id=$2) tenant,(select to_jsonb(l) from leases l where l.id=$3) lease,
    (select to_jsonb(p) from payments p where p.id=$4) payment`,[id(3),id(202),id(220),id(221)]);
  const before = await preserved();
  await runAs(null);
  assert.equal((await rows('select id from public.get_public_unit_listings()')).length,1);
  await runAs(1); await archive(3); await archive(3);
  await runAs(null); assert.equal((await rows('select id from public.get_public_unit_listings()')).length,0);
  await assert.rejects(lead(), /no longer available/i);
  await db.exec('reset role');
  assert.deepEqual(await preserved(), before);
  assert.deepEqual((await rows('select used from invite_tokens where id=any($1::uuid[]) order by id',[[102,103,104,105].map(id)])).map(x=>x.used),
    [true,true,false,false]);
  await seed("update landlord_subscriptions set status='suspended', access_suspended_at='2022-03-04', expires_at='2020-01-01' where landlord_id=#3");
  await runAs(1); await restore(3); await restore(3);
  await runAs(null); await assert.rejects(lead(), /no longer available/i);
  await db.exec('reset role');
  assert.deepEqual(await first("select status, access_suspended_at is not null held,expires_at < now() expired from landlord_subscriptions where landlord_id=$1",[id(3)]),
    { status:'suspended',held:true,expired:true });
  assert.equal((await first('select used from invite_tokens where id=$1',[id(102)])).used,true);
  await seed("update landlord_subscriptions set status='active',access_suspended_at=null,subscription_plan='starter' where landlord_id=#3");
  await runAs(null); await assert.rejects(lead(), /no longer available/i);
  await db.exec('reset role'); await seed("update landlord_subscriptions set subscription_plan='free' where landlord_id=#3");
  await runAs(null);
  assert.equal((await rows('select id from public.get_public_unit_listings()')).length,0);
  await assert.rejects(lead(), /no longer available/i);
  const republish = () => db.query(`select public.upsert_unit_listing($1,'published','Demo vacancy',
    'Restored home','City','available',current_date,true,true,'{}'::text[],array['https://example.invalid/old.jpg'])`,[id(209)]);
  await runAs(3);
  await assert.rejects(republish(),code('42501'));
  await runAs(null);
  await db.exec('reset role');
  await seed("update landlord_subscriptions set subscription_plan='starter',expires_at=now()+interval '1 year' where landlord_id=#3");
  await runAs(null);
  await assert.rejects(lead(), /no longer available/i);
  await runAs(3);
  assert.equal((await first('select listing_status from get_manageable_listing_units() where unit_id=$1',[id(209)])).listing_status,'paused');
  await republish();
  await runAs(null);
  assert.equal((await rows('select id from public.get_public_unit_listings()')).length,1);
  await lead();
  await db.exec('reset role'); assert.equal((await first('select count(*)::int n from listing_leads where listing_id=$1',[id(210)])).n,1);
  assert.deepEqual(await rows("select profile_id,position('Demo Visitor' in message)>0 named from notifications where related_id in (select id from listing_leads where listing_id=$1)",[id(210)]),
    [{profile_id:id(3),named:false}]);
});

test('paired invitations require the exact verified landlord and pending invite removal is scoped', async () => {
  await runAs(1);
  for (const call of [() => archive(4,101),() => remove(4,101),() => archive(null,101),() => remove(null,101),() => remove(4,100)]) {
    await assert.rejects(call(),code('22023'));
  }
  await archive(17,101); await restore(17);
  await archive(null,100);
  await db.exec('reset role');
  assert.deepEqual(await first('select used, expires_at<=now() expired from invite_tokens where id=$1',[id(100)]),{used:true,expired:true});
  assert.equal((await rows('select id from landlord_subscriptions where invite_token_id=$1',[id(100)])).length,1);
  await runAs(1); await remove(null,100);
  await db.exec('reset role');
  assert.equal((await rows('select id from invite_tokens where id=$1',[id(100)])).length,0);
  assert.equal((await rows('select id from landlord_subscriptions where invite_token_id=$1',[id(100)])).length,0);
  assert.equal((await rows('select id from invite_tokens where id=$1',[id(101)])).length,1);
});

test('hard removal refuses retained history, paid plans, documents, and unlinked private objects', async () => {
  await db.exec('reset role'); await seed("update landlord_subscriptions set subscription_plan='starter' where landlord_id=#14");
  await runAs(1);
  for (const owner of [3,5,12,13,14]) await assert.rejects(remove(owner),code('23503'));
  for (const tenant of [202,204,207,208]) await assert.rejects(removeTenant(tenant),code('23503'));
  await db.exec('reset role');
  assert.equal((await first('select receipt_number from payments where id=$1',[id(221)])).receipt_number,'DEMO-PAYMENT');
  assert.equal((await rows('select id from platform_payments where landlord_id=$1',[id(13)])).length,1);
  assert.equal((await rows('select id from tenant_documents where tenant_id=$1',[id(207)])).length,1);
  assert.equal((await rows('select id from storage.objects where id=any($1::uuid[])',[[id(223),id(224)]])).length,2);
  assert.equal((await rows('select id from auth.users where id=any($1::uuid[])',[[3,5,12,13,14].map(id)])).length,5);
});

test('an empty landlord can be removed without cascading to any other login, subscription, or company membership', async () => {
  await db.exec('reset role');
  const children = async () => rows("select (to_jsonb(p)-'landlord_id') profile,to_jsonb(u) principal from profiles p join auth.users u on u.id=p.id where p.id=any($1::uuid[]) order by p.id",[[7,8,9,10].map(id)]);
  const before = await children();
  const membership = () => first('select to_jsonb(m) membership from management_staff_permissions m where staff_profile_id=$1',[id(9)]);
  const priorMembership = await membership();
  await runAs(1); await remove(4);
  await db.exec('reset role');
  assert.equal((await rows('select id from auth.users where id=$1',[id(4)])).length,0);
  assert.deepEqual(await children(),before);
  assert.deepEqual(await membership(),priorMembership);
  assert.deepEqual(await rows('select id from profiles where landlord_id=$1',[id(4)]),[]);
  assert.equal((await rows('select id from auth.users where id=$1',[id(5)])).length,1);
});

test('empty tenant relationship removal retires its own credential and leaves every independent login and other relationship intact', async () => {
  await runAs(1); await removeTenant(205);
  await db.exec('reset role');
  assert.equal((await rows('select id from tenants where id=$1',[id(205)])).length,0);
  assert.equal((await rows('select id from tenants where id=$1',[id(206)])).length,1);
  assert.equal((await rows('select id from profiles where id=$1',[id(15)])).length,1);
  assert.equal((await rows('select id from auth.users where id=$1',[id(15)])).length,1);
  assert.deepEqual((await rows('select used from invite_tokens where id=any($1::uuid[]) order by id',[[230,231,232].map(id)])).map(x=>x.used),[true,false,false]);
});
