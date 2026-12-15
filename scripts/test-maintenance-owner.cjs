// Two authorised portfolios, tested in disposable PostgreSQL with the application's policies enabled.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '26000000-0000-4000-8000-'+String(n).padStart(12,'0');

test('maintenance is recorded against the selected unit owner and matching lease across two company grants', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const sql = s => db.exec(s.replace(/#(\d+)/g, (_,n)=>"'" + id(n) + "'"));
  const as = n => sql(`reset role; set request.jwt.claim.sub = #${n}; set role authenticated;`);
  await providerFixture(db);
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261215152000_repair_owner_scope.sql');
  assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db, schema);
  await install(db, migration);
  await install(db, migration);
  await sql(`
    insert into auth.users(id,email) values (#1,'a@example.invalid'),(#2,'b@example.invalid'),(#3,'company@example.invalid'),(#4,'tenant-a@example.invalid'),(#5,'tenant-b@example.invalid');
    insert into profiles(id,email,role,full_name) values (#1,'a@example.invalid','landlord','Owner A'),
      (#2,'b@example.invalid','landlord','Owner B'),(#3,'company@example.invalid','management_leader','Company leader'),
      (#4,'tenant-a@example.invalid','tenant','Tenant A'),(#5,'tenant-b@example.invalid','tenant','Tenant B');
    insert into landlord_subscriptions(landlord_id,property_limit,unit_limit) values (#1,5,5),(#2,5,5);
    insert into properties(id,landlord_id,name,address,city) values (#11,#1,'A','Address','City'),(#12,#2,'B','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A1',100),(#22,#12,'B1',200),(#23,#12,'B2',300);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted) values
      (#31,#4,#1,'Tenant A','tenant-a@example.invalid',true),(#32,#5,#2,'Tenant B','tenant-b@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent) values
      (#41,#1,#21,#31,current_date-1,current_date+30,100),(#42,#2,#22,#32,current_date-1,current_date+30,200);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,
      can_view_properties,can_view_units,can_view_leases,can_create_maintenance,can_manage_maintenance,can_assign_maintenance)
      select mc.id,#3,owner,true,true,true,true,true,true,true from management_companies mc
        cross join (values (#1::uuid),(#2::uuid)) v(owner) where mc.leader_profile_id=#3;
  `);
  await as(3);
  const visible = await db.query('select u.id,p.landlord_id from units u join properties p on p.id=u.property_id order by u.id');
  assert.deepEqual(visible.rows, [21,22,23].map(n=>({id:id(n),landlord_id:id(n===21?1:2)})));
  const save = (unit,lease,owner) => db.query(`insert into maintenance_requests(unit_id,lease_id,landlord_id,submitted_by_profile_id,description)
    values ($1,$2,$3,auth.uid(),'Fixture repair') returning id,unit_id,lease_id,landlord_id`,[id(unit),lease ? id(lease) : null,id(owner)]);
  const saved = (await save(22,42,2)).rows[0];
  assert.deepEqual(saved,{id:saved.id,unit_id:id(22),lease_id:id(42),landlord_id:id(2)});
  await assert.rejects(save(22,42,1),/unit and landlord/);
  await assert.rejects(save(22,41,2),/unit and landlord/);
  await assert.rejects(save(23,42,2),/unit and landlord/);
  await assert.rejects(save(23,null,1),/unit and landlord/);
  await assert.rejects(db.query('update maintenance_requests set lease_id=$1 where id=$2',[id(41),saved.id]),/unit and landlord/);
  await as(1);
  assert.deepEqual((await db.query('select id from maintenance_requests')).rows,[]);
  await assert.rejects(save(22,42,1),/unit and landlord/);
  await as(2);
  assert.deepEqual((await db.query('select id,unit_id,lease_id,landlord_id from maintenance_requests')).rows,[saved]);
  assert.equal((await save(23,null,2)).rows[0].lease_id,null);

  // Ending the lease must not prevent progress or the first upload on an earlier repair.
  await db.exec('reset role');
  await sql("update leases set status='terminated' where id=#42");
  await as(2);
  const progress = await db.query("update maintenance_requests set status='in_progress' where id=$1 returning status",[saved.id]);
  assert.equal(progress.rows[0].status,'in_progress');
  await assert.rejects(save(22,42,2),/unit and landlord/);

  // Both tabs saw a pending photo. The later attachment must not replace the first one.
  const key = name => id(2)+'/'+saved.id+'/'+name+'.png';
  const attach = async name => {
    await db.exec('reset role');
    await db.query('insert into storage.objects(bucket_id,name,owner_id) values ($1,$2,$3)', ['maintenance-photos',key(name),id(3)]);
    await as(3);
    return db.query('select attach_maintenance_photo($1,$2,$3,100)',[saved.id,key(name),name+'.png']);
  };
  await attach('first');
  await assert.rejects(attach('second'),/Refresh/);
  await as(3);
  const photo = await db.query('select photo_path,photo_name from maintenance_requests where id=$1',[saved.id]);
  assert.deepEqual(photo.rows,[{photo_path:key('first'),photo_name:'first.png'}]);
});
