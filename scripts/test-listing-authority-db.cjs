// No hosted connection. Every actor, session, unit and Storage object lives in memory.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '74000000-0000-4000-8000-' + String(n).padStart(12, '0');
const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
const photo = (actor, unit) => id(actor) + '/' + id(unit) + '/front.jpg';
const denied = { code: '42501' };

// Reapply each migration against its own return types. Exercise the upgrade
// on saved listings as well as the complete fresh schema.
test('Available Units publishing authority survives an upgrade from AU2', t => publishingAuthority(t, true));
test('Available Units publishing authority follows each property and current account', t => publishingAuthority(t, false));

async function publishingAuthority(t, upgrade) {
  const db = new PGlite({extensions: {pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261224120000_listing_publishing_authority.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  const routing = read('supabase/migrations/20261224140000_enquiry_routing.sql').trim();
  const handover = read('supabase/migrations/20261224160000_listing_handover.sql').trim();
  const beforeRouting = schema.indexOf(routing);
  assert.ok(routing && beforeRouting > schema.indexOf(migration));
  await providerFixture(db);
  await install(db, upgrade ? schema.slice(0, beforeRouting) : schema);

  const exec = query => db.exec(sql(query));
  const rows = async (query, args = []) => (await db.query(sql(query), args)).rows;
  const value = async (query, args) => Object.values((await rows(query, args))[0])[0];
  const login = async actor => {
    await exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)", [Number.isInteger(actor) ? id(actor) : actor || '']);
    if (actor) await exec('set role authenticated');
  };
  const listing = async unit => (await rows(`select can_publish, publishing_scope, public_visible, listing_status,
    listing_id, photo_paths from get_manageable_listing_units() where unit_id=$1`, [id(unit)]))[0];
  const save = (unit, status, paths) => value(`select upsert_unit_listing(
    $1,$2,'Fixture vacancy','A test unit','Test area','available',current_date,true,true,$3::text[])`,
    [id(unit), status, paths]);
  const upload = key => rows("insert into storage.objects(bucket_id,name) values ('listing-photos',$1)", [key]);
  const managesPhoto = key => value('select can_manage_listing_photo($1)', [key]);
  const readsPhoto = key => value('select can_read_listing_photo($1)', [key]);
  const checkPublic = async (saved, actor, unit, visible) => {
    await login();
    await login(await value('select landlord_id from unit_listings where id=$1', [saved]));
    if (await value('select my_account_access_state()') === 'active') {
      assert.equal((await listing(unit)).public_visible, visible);
    }
    await login();
    await exec('set role anon');
    assert.equal(await value('select exists(select from get_public_unit_listings() where id=$1)', [saved]), visible);
    assert.equal(await readsPhoto(photo(actor, unit)), visible);
    if (!visible) {
      await assert.rejects(value(`select submit_listing_lead($1,'Test','lead@example.invalid','55501234',
        'Viewing',now()+interval '1 day')`, [saved]), /listing is no longer available/i);
    }
  };

  const blocked = async (actor, unit, scope) => {
    await login(actor);
    const row = await listing(unit);
    const label = 'account ' + actor + ' on unit ' + unit;
    if (scope) assert.equal(row?.publishing_scope, scope, label);
    if (row) assert.equal(row.can_publish, false, label);
    assert.equal(await managesPhoto(photo(actor, unit)), false, label);
    await assert.rejects(upload(photo(actor, unit)), denied, label);
    for (const status of ['draft', 'published', 'paused']) {
      await assert.rejects(save(unit, status, row?.photo_paths || []), /Listing publishing permission required/i, label);
    }
    return row;
  };
  const publish = async (actor, unit, scope, status = 'published') => {
    await login(actor);
    const row = await listing(unit);
    assert.equal(row?.publishing_scope, scope);
    assert.equal(row.can_publish, true);
    const key = photo(actor, unit);
    assert.equal(await managesPhoto(key), true);
    assert.equal(await managesPhoto(photo(10, unit)), false);
    await upload(key);
    const saved = await save(unit, status, [...row.photo_paths, key]);
    const expectedRole = {1:'landlord', 2:'ipm', 3:'pmc', 4:'landlord_staff', 5:'pmc_staff', 9:'ipm'};
    assert.deepEqual(await rows('select published_by,manager_role from unit_listings where id=$1', [saved]),
      [{published_by:id(actor), manager_role:expectedRole[actor]}]);
    assert.equal((await listing(unit)).listing_status, status);
    return saved;
  };

  // The provider fixture supplies the Storage table. Enable its policies as on Supabase.
  await exec(`
    alter table storage.objects enable row level security;
    grant select,insert,delete on storage.objects to authenticated;
    set storage.operation='object.upload';
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'paid@example.invalid',now()),(#2,'ipm@example.invalid',now()),
      (#3,'leader@example.invalid',now()),(#4,'personal@example.invalid',now()),
      (#5,'company@example.invalid',now()),(#6,'free@example.invalid',now()),
      (#7,'free-ipm@example.invalid',now()),(#8,'free-pmc@example.invalid',now()),
      (#9,'other-ipm@example.invalid',now()),(#10,'tenant@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#2,#4,#9) then 'staff'
        when id=#3 then 'management_leader' when id=#5 then 'management_staff'
        when id=#10 then 'tenant' else 'landlord' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,
        case when id in (#2,#9) then 'freelancer' else 'landlord' end,
        (select id from countries where code='ZW') from auth.users;
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,
        personal_staff_limit,partner_connection_limit) values (#1,'growth',5,10,2,2);
    insert into landlord_subscriptions(landlord_id) values (#6),(#7),(#8);
    update profiles set staff_subscription_status='active' where id in (#2,#9);
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'Self','City','Street'),(#12,#1,'IPM','City','Street'),(#13,#1,'PMC','City','Street'),
      (#14,#1,'Owner only','City','Street'),(#15,#1,'Leader only','City','Street'),
      (#16,#6,'Free','City','Street'),(#17,#7,'Free IPM','City','Street'),(#18,#8,'Free PMC','City','Street');
    insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values
      (#21,#11,'A',1,300),(#22,#12,'A',1,300),(#23,#13,'A',1,300),(#24,#14,'A',1,300),
      (#25,#15,'A',1,300),(#26,#16,'A',1,300),(#27,#17,'A',1,300),(#28,#18,'A',1,300);
    insert into staff_permissions(landlord_id,staff_profile_id,all_properties,property_ids,
        can_view_units,can_publish_listings,status,accepted_at) values
      (#1,#2,false,array[#12::uuid],true,true,'pending',null),
      (#1,#4,false,array[#11::uuid,#12::uuid,#13::uuid],true,false,'approved',now());
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,
        property_ids,can_view_units,can_publish_listings)
      select id,#3,#1,array[#13::uuid,#15::uuid],true,true from management_companies where leader_profile_id=#3;
    insert into staff_landlord_requests(id,staff_profile_id,landlord_id,landlord_code)
      select #31,#9,id,landlord_code from profiles where id=#7;
    insert into management_landlord_requests(id,management_company_id,leader_profile_id,landlord_id,landlord_code)
      select #32,c.id,#3,p.id,p.landlord_code from management_companies c
      join profiles p on p.id=#8 where c.leader_profile_id=#3;
    insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,
        can_view_units,can_publish_listings,status,accepted_at)
      select id,#5,array[#13::uuid],true,false,'approved',now() from management_companies where leader_profile_id=#3;
  `);

  await t.test('paid owners can publish, Free owners can view, outsiders cannot write', async () => {
    const saved = await publish(1, 24, 'self');
    const direct = rows("update unit_listings set status='paused' where id=$1 returning id", [saved]);
    assert.deepEqual(await direct.catch(error => { assert.equal(error.code, denied.code); return []; }), []);
    await blocked(6, 26, 'self');
    for (const actor of [2,3,4,5,6,9,10]) assert.equal(await blocked(actor, 24), undefined);
    await checkPublic(saved, 1, 24, true);
    await assert.rejects(listing(24), denied);
    await assert.rejects(save(24, 'paused', []), denied);
  });

  await t.test('personal staff need explicit permission and a self-managed property in scope', async () => {
    await blocked(4, 21);
    await login(1);
    await exec('update staff_permissions set can_publish_listings=true where staff_profile_id=#4');
    const saved = await publish(4, 21, 'self');
    assert.equal(await blocked(4, 24), undefined);
    await blocked(4, 23);
    await login(1);
    await exec('update staff_permissions set can_publish_listings=false where staff_profile_id=#4');
    await blocked(4, 21);
    await exec("set storage.operation='object.delete'");
    assert.deepEqual(await rows('delete from storage.objects where name=$1 returning id', [photo(4, 21)]), []);
    await exec("set storage.operation='object.upload'");
    await checkPublic(saved, 4, 21, false);
    await login(1);
    await exec('update staff_permissions set can_publish_listings=true where staff_profile_id=#4');
    if (!upgrade) {
      await checkPublic(saved, 4, 21, false);
      await login(4);
      assert.equal((await listing(21)).listing_status, 'paused');
      assert.equal(await save(21, 'published', [photo(4, 21)]),saved);
    }
    await checkPublic(saved, 4, 21, true);
  });

  await t.test('only an approved IPM with publishing permission writes on an assigned property', async () => {
    await blocked(2, 22);
    await login(1);
    assert.equal((await listing(22)).can_publish, true);
    await exec("update staff_permissions set status='approved',accepted_at=now() where staff_profile_id=#2");
    const saved = await publish(2, 22, 'ipm', 'draft');
    const owner = await blocked(1, 22, 'ipm');
    assert.equal(owner.listing_id, saved);
    assert.equal(owner.listing_status, 'draft');
    assert.equal(await readsPhoto(photo(2, 22)), true);
    await checkPublic(saved, 2, 22, false);
    await blocked(4, 22);
    await login(2);
    assert.equal(await save(22, 'published', [photo(2, 22)]), saved);
    await checkPublic(saved, 2, 22, true);
    await login(1);
    await exec('update staff_permissions set can_publish_listings=false where staff_profile_id=#2');
    await blocked(2, 22);
    await blocked(1, 22, 'ipm');
    await checkPublic(saved, 2, 22, false);
    await login(1);
    await exec('update staff_permissions set can_publish_listings=true where staff_profile_id=#2');
  });

  await t.test('PMC employees need both grants and their own property assignment', async () => {
    await publish(3, 25, 'pmc');
    await blocked(5, 23);
    await login(3);
    await exec('update management_staff_permissions set can_publish_listings=true where staff_profile_id=#5');
    const saved = await publish(5, 23, 'pmc');
    await checkPublic(saved, 5, 23, true);
    assert.equal((await blocked(1, 23, 'pmc')).listing_id, saved);
    assert.equal(await blocked(5, 25), undefined);
    await login(1);
    await exec('update management_landlord_permissions set can_publish_listings=false where landlord_id=#1');
    for (const actor of [1,3,5]) await blocked(actor, 23);
    await checkPublic(saved, 5, 23, false);
    await login(1);
    await exec('update management_landlord_permissions set can_publish_listings=true where landlord_id=#1');
    await login(3);
    await exec("update management_staff_permissions set status='pending' where staff_profile_id=#5");
    await blocked(5, 23);
    await login(3);
    await exec("update management_staff_permissions set status='approved' where staff_profile_id=#5");
    // A stale property grant cannot keep the listing live after the employee changes portfolios.
    await login();
    await exec('update profiles set landlord_id=#8 where id=#5');
    assert.equal(await blocked(5, 23), undefined);
    await checkPublic(saved, 5, 23, false);
    await login();
    await exec('update profiles set landlord_id=#1 where id=#5');
    if (!upgrade) {
      await checkPublic(saved, 5, 23, false);
      await login(5);
      assert.equal((await listing(23)).listing_status, 'paused');
      assert.equal(await save(23, 'published', [photo(5, 23)]),saved);
    }
    await checkPublic(saved, 5, 23, true);
  });

  await t.test('Free owners approve IPM and PMC publishing explicitly on each new request', async () => {
    for (const [owner, actor, unit, scope, request] of [[7,9,27,'ipm',31], [8,3,28,'pmc',32]]) {
      const kind = scope === 'ipm' ? 'staff' : 'management';
      const grants = scope === 'ipm' ? 'staff_permissions' : 'management_landlord_permissions';
      const approve = permissions => value(`select approve_${kind}_landlord_request_with_permissions($1,$2::jsonb)`,
        [id(request), JSON.stringify({all_properties:true,can_view_units:true,...permissions})]);
      await blocked(actor, unit);
      await login(owner);
      const grant = await approve({can_publish_listings:true});
      assert.equal(await value(`select can_publish_listings from ${grants} where id=$1`, [grant]), true);
      const saved = await publish(actor, unit, scope);
      const row = await blocked(owner, unit, scope);
      assert.equal(row.listing_id, saved);
      assert.equal(row.listing_status, 'published');
      assert.equal(await readsPhoto(photo(actor, unit)), true);
      await checkPublic(saved, actor, unit, true);
      assert.equal(await blocked(5, unit), undefined);

      // Reopen the fixture request with the previous grant suspended to exercise ON CONFLICT.
      await login();
      await rows(`update ${grants} set status='suspended' where id=$1`, [grant]);
      await rows(`update ${kind}_landlord_requests set status='pending',reviewed_by=null,reviewed_at=null where id=$1`,
        [id(request)]);
      await login(owner);
      assert.equal(await approve({}), grant);
      assert.equal(await value(`select can_publish_listings from ${grants} where id=$1`, [grant]), false);
      await blocked(actor, unit, scope);
      await checkPublic(saved, actor, unit, false);
    }
  });

  await t.test('contract dates are inclusive in UTC and an inactive manager retains exclusive scope', async () => {
    const today = "(now() at time zone 'UTC')::date";
    for (const [start,end,active] of [[today+'+1','null',false], ['null',today+'-1',false], [today,today,true]]) {
      await login(1);
      for (const table of ['staff_permissions','management_landlord_permissions']) {
        await exec(`update ${table} set contract_start_date=${start}, contract_end_date=${end} where landlord_id=#1`);
      }
      for (const [actor,unit] of [[4,21],[2,22],[5,23],[3,25]]) {
        await login(1);
        const owner = await listing(unit);
        assert.equal(owner.can_publish, unit === 21);
        if (active && !upgrade) {
          assert.equal(owner.listing_status, 'paused');
          await checkPublic(owner.listing_id, actor, unit, false);
          await login(actor);
          assert.equal(await save(unit, 'published', [photo(actor, unit)]), owner.listing_id);
        }
        await checkPublic(owner.listing_id, actor, unit, active);
        if (active) {
          await login(actor);
          assert.equal((await listing(unit)).can_publish, true);
        } else await blocked(actor, unit);
      }
    }
    await login(1);
    await exec(`update staff_permissions set contract_start_date=null, contract_end_date=null where landlord_id=#1;
      update management_landlord_permissions set contract_start_date=null, contract_end_date=null where landlord_id=#1`);
  });

  await t.test('partner expiry, trial or suspension does not transfer publishing to the owner', async () => {
    for (const [status, expiry, suspended] of [
      ['trial','null','null'], ['active','current_date-2','null'], ['active','null','now()']
    ]) {
      await login();
      await exec(`update profiles set staff_subscription_status='${status}',staff_subscription_expires_at=${expiry},
        access_suspended_at=${suspended} where id=#2;
        update management_companies set subscription_status='${status}',subscription_expires_at=${expiry},
        access_suspended_at=${suspended} where leader_profile_id=#3`);
      for (const [actor, unit] of [[2,22],[3,23],[5,23],[1,22],[1,23]]) await blocked(actor, unit);
    }
  });

  await t.test('trial, expired, suspended and downgraded owner plans also block personal staff', async () => {
    await login(1);
    const ownerListing = (await listing(24)).listing_id;
    await checkPublic(ownerListing, 1, 24, true);
    for (const change of ["status='trial'", "status='active',expires_at=now()-interval '2 days'",
        "expires_at=now()+interval '2 days',access_suspended_at=now()", "access_suspended_at=null,subscription_plan='free'"]) {
      await login();
      await exec('update landlord_subscriptions set ' + change + ' where landlord_id=#1');
      for (const actor of [1,4]) await blocked(actor, 21);
      await checkPublic(ownerListing, 1, 24, false);
    }
    await login();
    for (const table of ['listing_leads','viewing_requests','lead_activity']) {
      assert.equal(await value('select count(*)::int from ' + table), 0, table);
    }
    if (upgrade) await install(db, migration);
    if (upgrade) await install(db, routing);
    if (upgrade) await install(db, handover);
    await install(db, read('supabase/migrations/20261224180000_listing_lease_and_enquiry_controls.sql'));
    const retained = await blocked(1, 24);
    assert.equal(retained.listing_status, 'paused');
    // Upgrading changes the effective display status without writing to older rows.
    assert.equal(await value('select status from unit_listings where id=$1',[ownerListing]),upgrade ? 'published' : 'paused');
    assert.equal(retained.public_visible, false);
    assert.equal(await value('select enquiries_enabled from get_manageable_listing_units() where unit_id=#24'), false);
    assert.equal((await blocked(1, 21)).listing_status, 'paused');
  });
}
