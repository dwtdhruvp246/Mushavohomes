const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const id = n => '10000000-0000-4000-8000-' + String(n).padStart(12,'0');

test('Changing a tenant replaces only the reviewed lease and rolls back a failed replacement', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
  const query = async (text,args=[]) => (await db.query(sql(text),args)).rows;
  const actor = async n => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
    await db.exec('set role authenticated;select public.mushavo_guard_data_request()');
  };
  const replace = (unit=21, lease=41, tenant=33, days=300, rent=675.25, deposit=230.50) => query(
    'select public.replace_unit_tenant($1,$2,$3,current_date,current_date+$4::int,$5,$6,false) as replacement',
    [id(unit), lease == null ? null : id(lease), id(tenant), days, rent, deposit]);
  const state = async () => {
    await db.exec('reset role');
    return query(`select u.id as unit, u.status as occupancy, l.* from units u
      left join leases l on l.unit_id=u.id order by u.id,l.id`);
  };
  await providerFixture(db);
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261215130000_replace_unit_tenant.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db, schema);
  await install(db, migration);
  await db.exec(sql(`
    insert into auth.users(id,email) values (#1,'owner@test.invalid'),(#2,'other@test.invalid'),
      (#3,'create@test.invalid'),(#4,'terminate@test.invalid'),(#5,'scoped@test.invalid'),
      (#6,'a@test.invalid'),(#7,'b@test.invalid'),(#8,'c@test.invalid'),(#9,'pending@test.invalid');
    insert into profiles(id,email,role,full_name,landlord_id) select id,email,
      case when id in (#1,#2) then 'landlord' when id in (#3,#4,#5) then 'staff' else 'tenant' end::public.user_role,
      email,case when id in (#3,#4,#5) then #1::uuid end from auth.users;
    insert into landlord_subscriptions(landlord_id,unit_limit,property_limit,personal_staff_limit)
      values (#1,10,10,5),(#2,1,1,0);
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'North','City','Address'),(#12,#1,'South','City','Address');
    insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A',500),(#22,#12,'B',600);
    insert into staff_permissions(staff_profile_id,landlord_id,all_properties,property_ids,
      can_view_properties,can_view_units,can_view_tenants,can_create_leases,can_terminate_leases,can_mark_units_vacant)
      values (#3,#1,true,'{}',true,true,true,true,false,true),
             (#4,#1,true,'{}',true,true,true,false,true,false),
             (#5,#1,false,array[#11::uuid],true,true,true,true,true,false);
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted) values
      (#31,#6,#1,'a@test.invalid','First',true),(#32,#7,#1,'b@test.invalid','Second',true),
      (#33,#8,#1,'c@test.invalid','Next',true),(#34,#9,#1,'pending@test.invalid','Pending',false),
      (#35,#6,#2,'a@test.invalid','Other owner',true);
    -- The previous tenancy gives property-scoped staff visibility of the returning tenant.
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount,deposit_paid,status)
      values (#43,#21,#1,#33,current_date-400,current_date-200,410,100,true,'expired'),
             (#41,#21,#1,#31,current_date-100,current_date+100,500,350,true,'active'),
             (#42,#22,#1,#32,current_date-100,current_date+100,600,450,false,'active');
  `));
  assert.equal((await query(`select has_function_privilege('anon',
    'public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean)','execute') as allowed`))[0].allowed,false);
  const initial = await state();
  for (const [who, args, reason] of [
    [2, [], 'different landlord'], [3, [], 'create and vacancy without termination'],
    [4, [], 'termination without creation'], [5, [22,42], 'outside assigned property'],
    [1, [21,null], 'missing lease'], [1, [21,42], 'different unit'], [1, [21,43], 'expired lease'],
    [1, [21,41,34], 'pending relationship'], [1, [21,41,35], 'wrong landlord relationship'],
    [1, [21,41,31], 'same tenant'], [1, [21,41,33,-1], 'end before start'],
    [1, [21,41,33,300,-1], 'negative rent'], [1, [21,41,33,300,675.25,10.005], 'fractional deposit cent']
  ]) {
    await actor(who);
    await assert.rejects(replace(...args),reason);
    assert.deepEqual(await state(),initial,reason);
  }

  // A BEFORE trigger can silently skip the INSERT. The earlier termination must also disappear.
  await db.exec(`create function skip_replacement() returns trigger language plpgsql as $$
      begin return null; end; $$;
    create trigger skip_replacement before insert on leases for each row execute function skip_replacement();`);
  await actor(5);
  await assert.rejects(replace(), /Could not verify the replacement/);
  assert.deepEqual(await state(),initial,'a suppressed insert must preserve the current lease and occupancy');
  await db.exec(`create or replace function skip_replacement() returns trigger language plpgsql as $$
    begin raise exception 'Simulated insert rejection'; end; $$;`);
  await actor(1);
  await assert.rejects(replace(), /Simulated insert rejection/);
  assert.deepEqual(await state(),initial,'an insert error must undo the termination and vacancy');
  await db.exec('drop trigger skip_replacement on leases');

  const success = async (who,unit,oldLease,tenant) => {
    const before = await state();
    await actor(who);
    const [{replacement}] = await replace(unit,oldLease,tenant);
    const after = await state();
    const added = after.find(row => row.id===replacement);
    assert.ok(added && replacement && !before.some(row=>row.id===replacement));
    assert.deepEqual(after.filter(row=>row.id!==replacement),
      before.map(row=>row.id===id(oldLease) ? {...row,status:'terminated'} : row),
      'only the old status may change, including its original dates, rent and deposit');
    assert.deepEqual([added.unit,added.landlord_id,added.tenant_id,added.status,added.occupancy,
      Number(added.monthly_rent),Number(added.deposit_amount),added.deposit_paid],
      [id(unit),id(1),id(tenant),'active','occupied',675.25,230.50,false]);
    await actor(who);
    await assert.rejects(replace(unit,oldLease,tenant),'stale retry');
    assert.deepEqual(await state(),after);
  };
  await success(5,21,41,33); // Both lease permissions, no unit edit or vacancy permission.
  const changed = await state();
  await actor(1);
  await assert.rejects(replace(21,41,31),'same reviewed ID, different proposed tenant after a competing change');
  assert.deepEqual(await state(),changed);
  await success(1,22,42,31);
});
