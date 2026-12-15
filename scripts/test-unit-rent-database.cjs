const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const id = n => '10000000-0000-4000-8000-' + String(n).padStart(12,'0');

test('Unit edits protect hidden rent while preserving scoped room and financial edits', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
  const query = async (text,args=[]) => (await db.query(sql(text),args)).rows;
  const actor = async n => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
    await db.exec('set role authenticated;select public.mushavo_guard_data_request()');
  };
  const state = async () => {
    await db.exec('reset role');
    return query('select id, bedrooms::int, monthly_rent::float8, status from units order by id');
  };
  const internal = async () => assert.deepEqual(await query(`
    select has_function_privilege('anon',tgfoid,'execute') as guest,
           has_function_privilege('authenticated',tgfoid,'execute') as signed_in
    from pg_trigger where tgrelid='public.units'::regclass and tgenabled='O'
      and tgfoid='public.enforce_unit_update_permissions()'::regprocedure`),
    [{guest:false,signed_in:false}]);

  await providerFixture(db);
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261215140000_protect_unit_rent.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db, schema);
  await internal();
  await install(db, migration);
  await internal();
  await db.exec(sql(`
    insert into auth.users(id,email) values (#1,'owner@test.invalid'),(#2,'rooms@test.invalid'),
      (#3,'rates@test.invalid'),(#4,'viewer@test.invalid');
    insert into profiles(id,email,role,full_name,landlord_id) select id,email,
      (case when id=#1 then 'landlord' else 'staff' end)::public.user_role,
      email,case when id<>#1 then #1::uuid end from auth.users;
    insert into landlord_subscriptions(landlord_id,unit_limit,property_limit,personal_staff_limit)
      values (#1,10,10,5);
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'North','City','Address'),(#12,#1,'South','City','Address');
    insert into units(id,property_id,unit_number,bedrooms,monthly_rent) values
      (#21,#11,'A',2,850),(#22,#12,'B',2,950);
    insert into staff_permissions(staff_profile_id,landlord_id,property_ids,
      can_view_properties,can_view_units,can_edit_units,can_view_payments) values
      (#2,#1,array[#11::uuid],true,true,true,false),
      (#3,#1,array[#11::uuid],true,true,true,true),
      (#4,#1,array[#11::uuid],true,true,false,true);
  `));
  const initial = await state();
  await actor(1);
  await query('update units set monthly_rent=0 where id=#21');
  assert.deepEqual(await state(),[{...initial[0],monthly_rent:0},initial[1]]);
  await actor(2);
  await query('update units set bedrooms=3,monthly_rent=0 where id=#21');
  assert.deepEqual(await state(),[{...initial[0],bedrooms:3,monthly_rent:0},initial[1]]);
  await actor(1);
  await query('update units set monthly_rent=850 where id=#21');
  await actor(2);
  await query('update units set bedrooms=4 where id=#21');
  const rooms = [{...initial[0],bedrooms:4},initial[1]];
  assert.deepEqual(await state(),rooms);
  await actor(2);
  await assert.rejects(query('update units set bedrooms=5,monthly_rent=0 where id=#21'),{code:'42501'});
  assert.deepEqual(await state(),rooms,'a stale mixed edit must roll back both fields');

  await actor(3);
  await query('update units set monthly_rent=875.25 where id=#21');
  const changed = [{...rooms[0],monthly_rent:875.25},initial[1]];
  assert.deepEqual(await state(),changed);
  for (const [who,unit] of [[3,22],[4,21]]) {
    await actor(who);
    assert.deepEqual(await query('update units set monthly_rent=1 where id=$1 returning id',[id(unit)]),[]);
    assert.deepEqual(await state(),changed,'scope and edit permissions remain mandatory');
  }
});
