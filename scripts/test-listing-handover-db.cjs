// AU5. All accounts, photos, listings and enquiries live in a disposable PGlite database.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '76000000-0000-4000-8000-' + String(n).padStart(12, '0');
const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
const photo = (actor, unit) => id(actor) + '/' + id(unit) + '/front.jpg';

test('Available Units pauses persist until an authorized publisher reviews the listing', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261224160000_listing_handover.sql').trim();
  const cut = schema.indexOf(migration);
  assert.ok(migration && cut > 0 && read('existing_database_patch.sql').includes(migration));
  await providerFixture(db);
  await install(db, schema.slice(0,cut));

  const exec = query => db.exec(sql(query));
  const rows = async (query,args=[]) => (await db.query(sql(query),args)).rows;
  const value = async (query,args) => Object.values((await rows(query,args))[0])[0];
  const login = async actor => {
    await exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)",[actor && actor !== 'anon' ? id(actor) : '']);
    if (actor) await exec(actor === 'anon' ? 'set role anon' : 'set role authenticated');
  };
  const change = async (actor,query) => { await login(actor); await exec(query); };
  const listings = {};
  const upload = (actor,unit) => rows("insert into storage.objects(bucket_id,name) values ('listing-photos',$1)",
    [photo(actor,unit)]);
  const save = (unit,uploader,status='published') => value(`select upsert_unit_listing(
    $1,$2,'Test vacancy','Test summary','City',$3,current_date+7,true,true,$4::text[])`,
    [id(unit),status,unit===23 ? 'available_soon' : 'available',[photo(uploader,unit)]]);
  const republish = async (actor,unit,uploader=actor) => {
    await login(actor);
    assert.equal(await save(unit,uploader),listings[unit]);
    assert.equal(await value('select published_by from unit_listings where id=$1',[listings[unit]]),id(actor));
  };
  const enquire = unit => value(`select submit_listing_lead(
    $1,'Applicant','fixture@example.invalid','0005551234','Question')`,[listings[unit]]);
  const publicState = async (unit,uploader,visible,enabled=true) => {
    await login('anon');
    const result = await rows('select enquiries_enabled from get_public_unit_listings() where id=$1',[listings[unit]]);
    assert.deepEqual(result,visible ? [{enquiries_enabled:enabled}] : [],'catalogue for unit '+unit);
    assert.equal(await value('select can_read_listing_photo($1)',[photo(uploader,unit)]),visible,'photo for unit '+unit);
    if (!visible) await assert.rejects(enquire(unit),/listing is no longer available/i);
    else if (!enabled) await assert.rejects(enquire(unit),/enquiries are currently unavailable/i);
  };
  const paused = async (unit,uploader) => {
    await login();
    assert.deepEqual(await rows('select status,photo_paths from unit_listings where id=$1',[listings[unit]]),
      [{status:'paused',photo_paths:[photo(uploader,unit)]}],'saved pause for unit '+unit);
    await publicState(unit,uploader,false);
  };
  const inbox = async (actor,expected) => {
    await login(actor);
    assert.deepEqual((await rows('select lead_id from get_listing_leads()')).map(r=>r.lead_id).sort(),[...expected].sort());
    assert.deepEqual((await rows('select id from listing_leads')).map(r=>r.id).sort(),[...expected].sort());
  };

  // Begin under AU4 with active, draft, manually paused and already expired records.
  await exec(`
    alter table storage.objects enable row level security;
    grant select,insert,delete on storage.objects to authenticated;
    set storage.operation='object.upload';
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),
      (#3,'leader@example.invalid',now()),(#4,'personal@example.invalid',now()),
      (#5,'employee@example.invalid',now()),(#6,'other@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#2,#4) then 'staff' when id=#3 then 'management_leader'
        when id=#5 then 'management_staff' else 'landlord' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,case when id=#2 then 'freelancer' else 'landlord' end,
        (select id from countries where code='ZW') from auth.users;
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,
      personal_staff_limit,partner_connection_limit) values (#1,'growth',5,10,2,2),(#6,'growth',5,10,2,2);
    update profiles set staff_subscription_status='active' where id=#2;
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'Handover','City','Street'),(#12,#1,'Availability','City','Street'),
      (#13,#1,'Delegated','City','Street'),(#14,#1,'Control','City','Street'),(#15,#6,'Expired','City','Street');
    insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values
      (#21,#11,'A',1,300),(#22,#12,'A',1,300),(#23,#12,'B',1,300),(#24,#11,'B',1,300),
      (#25,#11,'C',1,300),(#26,#13,'A',1,300),(#27,#14,'A',1,300),(#28,#15,'A',1,300);
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,
      can_publish_listings,status,accepted_at) values (#1,#4,array[#13::uuid],true,true,'approved',now());
  `);
  for (const [unit,actor,status] of [[21,1],[22,1],[23,1],[24,1,'draft'],[25,1,'paused'],[26,4],[27,1],[28,6]]) {
    await login(actor);
    await upload(actor,unit);
    listings[unit] = await save(unit,actor,status);
  }
  await login('anon');
  const ownerLead = await enquire(21);
  await change(null,"update landlord_subscriptions set expires_at=now()-interval '3 days' where landlord_id=#6");
  const snapshot = () => rows('select to_jsonb(l) as record from unit_listings l order by id');
  const before = await snapshot();
  const protectedRows = records => records.filter(({record})=>[24,25,27].some(n=>record.id===listings[n]));

  await t.test('migration and replay leave existing listings untouched, renewal after a lapse keeps them private', async () => {
    await install(db,migration);
    await install(db,migration);
    assert.deepEqual(await snapshot(),before);
    await publicState(21,1,true);
    await publicState(28,6,false);
    await change(null,"update landlord_subscriptions set expires_at=now()+interval '30 days' where landlord_id=#6");
    await paused(28,6);
    await republish(6,28);
    await publicState(28,6,true);
  });

  await t.test('assigning an IPM pauses the owner listing and keeps earlier enquiries private', async () => {
    await change(null,`insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,
      can_publish_listings,can_manage_leads,status,accepted_at)
      values (#1,#2,array[#11::uuid],true,true,true,'approved',now())`);
    await paused(21,1);
    await inbox(1,[]);
    await assert.rejects(save(21,1),{code:'42501'});
    await inbox(2,[]);
    assert.equal(await value('select can_read_listing_photo($1)',[photo(1,21)]),true);
    await republish(2,21,1);
    await publicState(21,1,true);
    const ipmLead = await enquire(21);
    await inbox(2,[ipmLead]);
    await upload(2,21);
    await assert.rejects(save(21,2),/only the person who uploaded/i);
    await change(1,'update staff_permissions set can_manage_leads=false where staff_profile_id=#2');
    await publicState(21,1,true,false);
    await change(1,'update staff_permissions set can_manage_leads=true where staff_profile_id=#2');
    await publicState(21,1,true);
    await inbox(2,[ipmLead]);
    await change(1,'update staff_permissions set contract_end_date=current_date-3 where staff_profile_id=#2');
    await paused(21,1);
    await change(1,'update staff_permissions set contract_end_date=null where staff_profile_id=#2');
    await paused(21,1);
    await republish(2,21,2);
    await publicState(21,2,true);
  });

  await t.test('handover to a PMC permits replacing paused photos without deleting old files or transferring contacts', async () => {
    await change(null,`
      delete from staff_permissions where staff_profile_id=#2;
      insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,
        property_ids,can_view_units,can_publish_listings,can_manage_leads)
        select id,#3,#1,array[#11::uuid],true,true,true from management_companies where leader_profile_id=#3;
      insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,
        can_view_units,can_publish_listings,status,accepted_at)
        select id,#5,array[#11::uuid],true,true,'approved',now() from management_companies where leader_profile_id=#3;
    `);
    await paused(21,2);
    await inbox(2,[]);
    await assert.rejects(save(21,2),{code:'42501'});
    await inbox(3,[]);
    await upload(3,21);
    await republish(3,21);
    await publicState(21,3,true);
    assert.equal(await value('select can_read_listing_photo($1)',[photo(2,21)]),false);
    const pmcLead = await enquire(21);
    await inbox(3,[pmcLead]);
    await inbox(1,[]);
    assert.equal(await value('select enquiry_count::int from get_manageable_listing_units() where unit_id=#21'),3);
    for (const actor of [2,3]) {
      await change(actor,"set storage.operation='object.delete'");
      assert.deepEqual(await rows("delete from storage.objects where name=$1 returning id",[photo(2,21)]),[]);
    }
    await change(null,"set storage.operation='object.upload'");
    assert.equal(await value('select count(*)::int from storage.objects where name=$1',[photo(2,21)]),1);
  });

  await t.test('company, employee and personal publishing grants must remain valid throughout publication', async () => {
    await republish(5,21,3);
    for (const [actor,target] of [[3,'management_staff_permissions'],[1,'management_landlord_permissions']]) {
      await change(actor,`update ${target} set can_publish_listings=false`);
      await paused(21,3);
      await change(actor,`update ${target} set can_publish_listings=true`);
      await paused(21,3);
      await republish(5,21,3);
      await publicState(21,3,true);
    }
    await change(null,"update management_companies set subscription_status='suspended' where leader_profile_id=#3");
    await paused(21,3);
    await change(null,"update management_companies set subscription_status='active' where leader_profile_id=#3");
    await paused(21,3);
    await republish(3,21);
    await change(1,"update management_landlord_permissions set status='suspended' where landlord_id=#1");
    await paused(21,3);
    await inbox(3,[]);
    await inbox(1,[ownerLead]);
    await republish(1,21,3);
    await publicState(21,3,true);
    await change(1,'update staff_permissions set can_publish_listings=false where staff_profile_id=#4');
    await paused(26,4);
    await change(1,'update staff_permissions set can_publish_listings=true where staff_profile_id=#4');
    await paused(26,4);
    await republish(4,26);
  });

  await t.test('occupation pauses Available Now only, and a later vacancy or unarchive does not relist it', async () => {
    await change(1,"update units set status='occupied' where id in (#22,#23)");
    await paused(22,1);
    await publicState(23,1,true);
    await login(1);
    await assert.rejects(save(22,1),/only a vacant unit/i);
    await exec("update units set status='vacant' where id in (#22,#23)");
    await paused(22,1);
    await publicState(23,1,true);
    await republish(1,22);
    await change(1,'update units set archived_at=now() where id=#22');
    await paused(22,1);
    await change(1,'update units set archived_at=null where id=#22');
    await paused(22,1);
    await login();
    assert.deepEqual(protectedRows(await snapshot()),protectedRows(before),'draft, manual pause and unrelated live listing');
  });

  await t.test('restoring a paid plan cannot silently reopen an owner or delegated listing', async () => {
    await change(null,"update landlord_subscriptions set subscription_plan='free' where landlord_id=#1");
    for (const [unit,uploader] of [[21,3],[23,1],[26,4],[27,1]]) await paused(unit,uploader);
    await change(null,"update landlord_subscriptions set subscription_plan='growth' where landlord_id=#1");
    for (const [unit,uploader] of [[21,3],[23,1],[26,4],[27,1]]) await paused(unit,uploader);
    await publicState(28,6,true);
    await republish(1,27);
    await publicState(27,1,true);
    await login();
    assert.equal(await value('select count(*)::int from unit_listings'),8);
    assert.equal(await value('select count(*)::int from listing_leads'),3);
  });
});
