// AU7. Only disposable PGlite tenants, login claims, photos and listings.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname,'..',file),'utf8').replaceAll('\r','');
const id = n => '77000000-0000-4000-8000-' + String(n).padStart(12,'0');
const sql = text => text.replace(/#(\d+)/g,(_, n) => "'" + id(n) + "'");
const forbidden = {code:'42501'};
const ineligible = {code:'22023'};

test('Available Units requires confirmed non-renewal against the current lease and date', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261224180000_listing_lease_and_enquiry_controls.sql').trim();
  const cut = schema.indexOf(migration);
  assert.ok(migration && cut > 0 && read('existing_database_patch.sql').includes(migration));
  await providerFixture(db);
  await install(db,schema.slice(0,cut));
  const exec = q => db.exec(sql(q));
  const rows = async (q,args=[]) => (await db.query(sql(q),args)).rows;
  const value = async (q,args) => Object.values((await rows(q,args))[0])[0];
  const login = async actor => {
    await exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)",[actor && actor!=='anon' ? id(actor) : '']);
    if (actor) await exec(actor==='anon' ? 'set role anon' : 'set role authenticated');
  };
  const owner = async q => { await login(1); await exec(q); };
  const listings = {}, paths = {};
  const card = async unit => (await rows(`select listing_status,public_visible,can_publish,listing_eligible,
    listing_block_reason,confirmation_lease_id,can_confirm_non_renewal,non_renewal_confirmed
    from get_manageable_listing_units() where unit_id=$1`,[id(unit)]))[0];
  const save = (unit,availability,days) => value(`select upsert_unit_listing(
    $1,'published','Courtyard','Fixture summary','City',$2,current_date+$3::int,true,true,array[$4::text])`,
    [id(unit),availability,days,paths[unit]]);
  const confirm = (unit,days,yes=true,lease=id(unit+10)) => value(
    'select set_listing_non_renewal($1,$2,current_date+$3::int,$4)',[id(unit),lease,days,yes]);
  const publish = async (unit,days) => {
    const saved = await save(unit,'available_soon',days+1);
    if (listings[unit]) assert.equal(saved,listings[unit]);
    listings[unit] = saved;
  };
  let sequence = 0;
  const enquire = unit => {
    const n = ++sequence;
    return value("select submit_listing_lead($1,'Test viewer',$2,$3,'Is this available?')",
      [listings[unit],`visitor${n}@example.invalid`,String(263771000000+n)]);
  };
  const visibility = async (unit,visible) => {
    await login('anon');
    assert.equal(await value('select exists(select from get_public_unit_listings() where id=$1)',[listings[unit]]),
      visible,'catalogue '+unit);
    assert.equal(await value('select can_read_listing_photo($1)',[paths[unit]]),visible,'photo '+unit);
    if (!visible) await assert.rejects(enquire(unit),/no longer available|unavailable/i);
  };
  const paused = async unit => {
    await login();
    assert.equal(await value('select status from unit_listings where id=$1',[listings[unit]]),'paused','saved pause '+unit);
    await visibility(unit,false);
  };
  const snapshot = () => rows(`select to_jsonb(u) as unit,to_jsonb(l) as lease,to_jsonb(a) as advert
    from units u left join leases l on l.unit_id=u.id left join unit_listings a on a.unit_id=u.id order by u.id`);

  await exec(`
    set timezone='UTC';
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),(#3,'leader@example.invalid',now()),
      (#4,'personal@example.invalid',now()),(#5,'employee@example.invalid',now()),(#6,'other@example.invalid',now()),
      (#41,'a@example.invalid',now()),(#42,'b@example.invalid',now()),(#43,'c@example.invalid',now()),
      (#44,'d@example.invalid',now()),(#45,'e@example.invalid',now()),(#46,'f@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#2,#4) then 'staff' when id=#3 then 'management_leader'
        when id=#5 then 'management_staff' when id in (#1,#6) then 'landlord' else 'tenant' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,case when id=#2 then 'freelancer' else 'landlord' end,
        (select id from countries where code='ZW') from auth.users;
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,
      personal_staff_limit,partner_connection_limit) values (#1,'growth',5,10,2,2);
    insert into landlord_subscriptions(landlord_id) values (#6);
    update profiles set staff_subscription_status='active' where id=#2;
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'Owner homes','City','Street'),(#12,#1,'IPM','City','Street'),(#13,#1,'PMC','City','Street');
    insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values
      (#21,#11,'A',1,300),(#22,#12,'A',1,300),(#23,#13,'A',1,300),(#24,#11,'B',1,300),
      (#25,#11,'C',1,300),(#26,#11,'D',1,300);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      select v.tenant,p.id,#1,p.full_name,p.email,true from profiles p
      join (values (#51::uuid,#41::uuid),(#52,#42),(#53,#43),(#54,#44),(#55,#45),(#56,#46)) v(tenant,person)
      on v.person=p.id;
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_publish_listings,
        can_view_leases,can_edit_leases,can_manage_leads,status,accepted_at) values
      (#1,#4,array[#11::uuid],true,true,true,true,false,'approved',now()),
      (#1,#2,array[#12::uuid],true,true,true,false,true,'approved',now());
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,
        property_ids,can_view_units,can_publish_listings,can_view_leases,can_edit_leases,can_manage_leads)
      select id,#3,#1,array[#13::uuid],true,true,true,true,true from management_companies where leader_profile_id=#3;
    insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,can_view_units,
        can_publish_listings,can_view_leases,can_edit_leases,status,accepted_at)
      select id,#5,array[#13::uuid],true,true,true,true,'approved',now() from management_companies where leader_profile_id=#3;
    insert into leases(id,unit_id,tenant_id,landlord_id,start_date,end_date,monthly_rent)
      values (#34,#24,#54,#1,current_date-60,current_date+12,300);
  `);
  for (const [unit,actor] of [[21,1],[22,2],[23,3],[24,1],[25,1],[26,1]]) {
    paths[unit] = id(actor)+'/'+id(unit)+'/front.jpg';
    await rows("insert into storage.objects(bucket_id,name) values ('listing-photos',$1)",[paths[unit]]);
  }
  await login(1);
  listings[21] = await save(21,'available',0);
  await publish(24,12);
  await visibility(24,true);
  await login();
  const before = await snapshot();

  await t.test('an upgrade and replay hide unconfirmed occupied listings without rewriting any existing rows', async () => {
    await install(db,migration);
    await install(db,migration);
    assert.deepEqual(await snapshot(),before);
    await visibility(21,true);
    await visibility(24,false);
    await login(1);
    assert.equal((await card(24)).listing_eligible,false);
    await confirm(24,12);
    await visibility(24,false);
    await login(1);
    await publish(24,12);
    await visibility(24,true);
  });

  await t.test('an active lease takes down a vacancy, with no implicit consent on day 31 or day 30', async () => {
    await owner(`insert into leases(id,unit_id,tenant_id,landlord_id,start_date,end_date,monthly_rent)
      values (#31,#21,#51,#1,current_date,current_date+31,300)`);
    await paused(21);
    await login(1);
    const early = await card(21);
    assert.equal(early.listing_eligible,false);
    assert.ok(early.listing_block_reason);
    assert.equal(early.can_confirm_non_renewal,false);
    await assert.rejects(confirm(21,31),ineligible);
    await assert.rejects(save(21,'available_soon',32),ineligible);
    await owner('update leases set end_date=current_date+30 where id=#31');
    const due = await card(21);
    assert.equal(due.confirmation_lease_id,id(31));
    assert.equal(due.can_confirm_non_renewal,true);
    assert.equal(due.non_renewal_confirmed,false);
    assert.equal(due.listing_eligible,false);
    assert.ok(due.listing_block_reason);
    await assert.rejects(confirm(21,31),ineligible);
    await assert.rejects(save(21,'available_soon',31),ineligible);
    await assert.rejects(rows(`insert into mushavo_private.listing_non_renewals(unit_id,lease_id,lease_end_date,confirmed_by)
      values (#21,#31,current_date+30,#1)`),forbidden);
    for (const actor of [4,6,41,'anon']) {
      await login(actor);
      if (actor===4) assert.equal((await card(21)).confirmation_lease_id,null);
      await assert.rejects(confirm(21,30),forbidden);
    }
    await login(1);
    await confirm(21,30);
    assert.equal((await card(21)).listing_eligible,true);
    await assert.rejects(save(21,'available',31),ineligible);
    await assert.rejects(save(21,'available_soon',30),ineligible);
    await assert.rejects(save(21,'available_soon',32),ineligible);
    await publish(21,30);
    await visibility(21,true);
    assert.equal(await value(`select available_from=current_date+31 and availability_status='available_soon'
        from get_public_unit_listings() where id=$1`,[listings[21]]),true);
    const lead = await enquire(21);
    await login(1);
    assert.equal(await value('select lead_id from get_listing_leads() where listing_id=$1',[listings[21]]),lead);
    // A repeated confirmation and edits that do not alter the tenancy keep the listing visible.
    await confirm(21,30);
    await owner('update leases set end_date=end_date,monthly_rent=325 where id=#31');
    await visibility(21,true);
  });

  await t.test('withdrawing confirmation, extending and reverting the date all require a fresh decision', async () => {
    await login(1);
    await confirm(21,30,false);
    await paused(21);
    await login(1);
    await confirm(21,30);
    await publish(21,30);
    await owner('update leases set end_date=current_date+70 where id=#31');
    await paused(21);
    await owner('update leases set end_date=current_date+30 where id=#31');
    assert.equal((await card(21)).non_renewal_confirmed,false);
    await assert.rejects(save(21,'available_soon',31),ineligible);
    await confirm(21,30);
    await publish(21,30);
    await owner('update leases set end_date=current_date+29 where id=#31');
    await paused(21);
    await login(1);
    await assert.rejects(confirm(21,30),ineligible);
    await confirm(21,29);
    await publish(21,29);
    await owner('update leases set start_date=current_date-1 where id=#31');
    await paused(21);
    await login(1);
    assert.equal((await card(21)).non_renewal_confirmed,false);
    await confirm(21,29);
    await publish(21,29);
  });

  await t.test('replacing a tenant on the same dates invalidates consent, then vacancy permits manual publication', async () => {
    await login(1);
    const newLease = await value('select replace_unit_tenant(#21,#31,#56,current_date,current_date+29,300,0,false)');
    await paused(21);
    await login(1);
    await assert.rejects(confirm(21,29),ineligible);
    assert.equal((await card(21)).confirmation_lease_id,newLease);
    await assert.rejects(save(21,'available_soon',30),ineligible);
    await confirm(21,29,true,newLease);
    await publish(21,29);
    await rows("update leases set status='terminated' where id=$1",[newLease]);
    await paused(21);
    await login(1);
    assert.equal((await card(21)).listing_eligible,true);
    assert.equal(await save(21,'available',0),listings[21]);
    await visibility(21,true);
  });

  await t.test('only a landlord or the assigned authorised manager may confirm, publishing stays separate', async () => {
    await owner(`insert into leases(id,unit_id,tenant_id,landlord_id,start_date,end_date,monthly_rent)
      values (#32,#22,#52,#1,current_date-60,current_date+15,300),
             (#33,#23,#53,#1,current_date-60,current_date,300)`);
    await login(2);
    assert.equal((await card(22)).can_confirm_non_renewal,false);
    await assert.rejects(confirm(22,15),forbidden);
    await owner('update staff_permissions set can_edit_leases=true where staff_profile_id=#2');
    await login(2);
    assert.equal((await card(22)).can_confirm_non_renewal,true);
    await confirm(22,15);
    await publish(22,15);
    await visibility(22,true);
    await login(1);
    assert.equal((await card(22)).can_publish,false);
    await confirm(22,15,false);
    await paused(22);
    await login(1);
    await confirm(22,15);
    await assert.rejects(save(22,'available_soon',16),forbidden);
    await login(2);
    await publish(22,15);
    await assert.rejects(confirm(23,0),forbidden);
    await login(5);
    assert.equal((await card(23)).can_confirm_non_renewal,false);
    assert.equal((await card(23)).confirmation_lease_id,null);
    await assert.rejects(confirm(23,0),forbidden);
    await login(3);
    await confirm(23,0);
    await publish(23,0);
    await visibility(23,true);
    assert.equal(await value('select available_from=current_date+1 from get_public_unit_listings() where id=$1',[listings[23]]),true);
  });

  await t.test('advance assignment and missing lease details cannot leave a vacancy advertised', async () => {
    await login(1);
    await publish(25,10);
    await owner(`insert into leases(id,unit_id,tenant_id,landlord_id,start_date,end_date,monthly_rent)
      values (#35,#25,#55,#1,current_date+1,current_date+10,300);
      update units set status='occupied' where id=#26`);
    await paused(25);
    await login(1);
    for (const unit of [25,26]) {
      const state = await card(unit);
      assert.ok(state.listing_block_reason);
      assert.equal(state.listing_eligible,false);
      assert.equal(state.can_confirm_non_renewal,false);
      await assert.rejects(save(unit,'available_soon',11),ineligible);
    }
  });
});
