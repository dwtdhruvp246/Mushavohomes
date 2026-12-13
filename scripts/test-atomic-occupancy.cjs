const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const id = n => '10000000-0000-4000-8000-' + String(n).padStart(12,'0');

test('Vacancy and archives use only a confirmed action and the reviewed lease', async () => {
  const source = [...read('client.html').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
  const calls = [], questions = [];
  const api = { rpc: async (method, args) => {
    calls.push([method, args.p_action, args.p_target_id, args.p_expected_lease_id]);
    return {data: args.p_target_id};
  }};
  const app = vm.runInNewContext(source + '\nmushavoApp()', {window:{supabase:{createClient:() => api}}});
  let confirm = false;
  Object.assign(app, {profile:{role:'landlord', id:id(1)}, loadDashboardData:async()=>{},
    loadTenantLeaseData:async()=>{}, loadPropertyUnitData:async()=>{},
    requestConfirm:async options => {questions.push(options); return confirm;}});
  const property = {id:id(11), name:'Building'};
  const unit = {id:id(21), property_id:id(11), unit_number:'A', status:'occupied'};
  const lease = {id:id(41), unit_id:id(21), status:'active', tenant:{full_name:'Example Tenant'}};
  Object.assign(app.propertyUnit, {units:[unit], leases:[lease]});
  await app.deleteProperty(property);
  assert.match(app.propertyUnit.error,/Unit A .*Example Tenant/);
  await app.deleteUnit(unit);
  assert.match(app.propertyUnit.error,/end it separately/);
  assert.equal(questions.length,0);
  await app.markUnitVacant(unit);
  assert.match(questions[0].message,/End the active lease for Example Tenant/);
  assert.equal(calls.length,0);
  confirm = true;
  await app.markUnitVacant(unit);
  assert.deepEqual(calls,[['change_unit_occupancy','mark_vacant',unit.id,lease.id]]);
  unit.status = 'vacant';
  lease.status = 'terminated';
  confirm = false;
  await app.deleteProperty(property);
  await app.deleteUnit(unit);
  assert.equal(calls.length,1);
  confirm = true;
  await app.deleteProperty(property);
  assert.deepEqual(calls[1],['change_unit_occupancy','archive_property',property.id,null]);
  api.rpc = async () => ({error:{code:'23514',message:'An active lease prevents this change.'}});
  await app.deleteUnit(unit);
  assert.match(app.propertyUnit.error,/active lease/);
  assert.equal(app.propertyUnit.saving,false);
});

test('Scoped occupancy is atomic across hidden, stale, occupied and vacant records', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
  const query = async (text,args=[]) => (await db.query(sql(text),args)).rows;
  const actor = async n => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
    await db.exec('set role authenticated;select public.mushavo_guard_data_request()');
  };
  const change = (action, target, lease = null) => query(
    'select public.change_unit_occupancy($1,$2,$3) as changed', [action,id(target),lease && id(lease)]);
  const state = async () => {
    await db.exec('reset role');
    return query(`select u.unit_number, u.status, u.archived_at is not null as archived,
      p.archived_at is not null as property_archived, l.status as lease_status, l.monthly_rent
      from units u join properties p on p.id=u.property_id left join leases l on l.unit_id=u.id
      where p.id=#11 order by u.id`);
  };
  await providerFixture(db);
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261213110000_atomic_occupancy.sql');
  assert.ok(schema.includes(migration.trim()) && read('existing_database_patch.sql').includes(migration.trim()));
  await install(db, schema);
  await install(db, migration);
  await db.exec(sql(`
    insert into auth.users(id,email) values (#1,'owner@test.invalid'),(#2,'other@test.invalid'),(#3,'vacancy@test.invalid'),
      (#4,'both@test.invalid'),(#5,'archive@test.invalid'),(#6,'tenant@test.invalid'),(#7,'full@test.invalid');
    insert into profiles(id,email,role,full_name,landlord_id) select id,email,
      case when id in (#1,#2) then 'landlord' when id=#6 then 'tenant' else 'staff' end::public.user_role,
      email,case when id in (#3,#4,#5,#7) then #1::uuid end from auth.users;
    insert into landlord_subscriptions(landlord_id,unit_limit,property_limit,personal_staff_limit)
      values (#1,10,10,5),(#2,1,1,0);
    insert into staff_permissions(staff_profile_id,landlord_id,all_properties,can_mark_units_vacant,can_view_leases)
      values(#3,#1,true,true,false),(#4,#1,true,true,true);
    insert into staff_permissions(staff_profile_id,landlord_id,all_properties,can_archive_properties,can_archive_units)
      values(#5,#1,true,true,false),(#7,#1,true,true,true);
    insert into properties(id,landlord_id,name,city,address) values(#11,#1,'Building','City','Address'),(#12,#1,'Other','City','Address');
    insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A',500),(#22,#11,'B',500),(#23,#12,'C',500);
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted)
      values (#32,#6,#1,'tenant@test.invalid','Tenant',true);
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent) values
      (#41,#21,#1,#32,current_date,current_date+300,500),(#42,#23,#1,#32,current_date,current_date+300,500);
  `));
  assert.equal((await query("select has_function_privilege('anon','public.change_unit_occupancy(text,uuid,uuid)','execute') allowed"))[0].allowed,false);
  const initial = await state();
  await actor(3);
  assert.equal((await query('select id from leases')).length,0);
  await assert.rejects(change('mark_vacant',21),/active lease/);
  await assert.rejects(change('mark_vacant',21,41),/lease changed/);
  await assert.rejects(query("update units set status='vacant' where id=#21"),/active lease/);
  await actor(5);
  assert.equal((await query('select id from units')).length,0);
  await assert.rejects(change('archive_property',11),/Every unit/);
  await assert.rejects(query('update properties set archived_at=now() where id=#11'),/Every unit/);
  await actor(2);
  await assert.rejects(change('mark_vacant',21,41),/permission/);
  await assert.rejects(change('archive_property',11),/permission/);
  await actor(1);
  await assert.rejects(change('mark_vacant',21,42),/lease changed/);
  await assert.rejects(change('archive_unit',21),/tenancy/);
  await assert.rejects(change('archive_property',11),/Every unit/);
  await assert.rejects(query('update units set archived_at=now() where id=#21'),/occupied unit/);
  assert.deepEqual(await state(),initial,'denials and failed mixed-property cascade must roll back');
  await actor(4);
  await change('mark_vacant',21,41);
  const ended = await state();
  assert.deepEqual(ended,[{...initial[0],status:'vacant',lease_status:'terminated'},initial[1]]);
  await actor(5);
  await assert.rejects(change('archive_property',11),/Every unit/);
  // Simulate a trigger suppressing one child update without raising an error.
  await db.exec(`reset role;
    create function skip_one_unit() returns trigger language plpgsql as $$
      begin if old.unit_number = 'B' then return null; end if; return new; end; $$;
    create trigger skip_one before update on units for each row execute function skip_one_unit();`);
  await actor(7);
  await assert.rejects(change('archive_property',11),/Every unit/);
  assert.deepEqual(await state(),ended,'one skipped update must roll back all changes');
  await db.exec('drop trigger skip_one on units');
  await actor(7);
  await change('archive_property',11);
  assert.deepEqual(await state(),ended.map(row=>({...row,archived:true,property_archived:true})));
  await actor(1);
  await assert.rejects(query("update leases set status='active' where id=#41"),/occupied unit/);
  await assert.rejects(query("insert into units(property_id,unit_number,monthly_rent) values (#11,'D',500)"),/active property|Property not found/);
  await change('mark_vacant',23,42);
  await change('archive_unit',23);
  assert.deepEqual(await query('select status,archived_at is not null as archived from units where id=#23'),[{status:'vacant',archived:true}]);
});
