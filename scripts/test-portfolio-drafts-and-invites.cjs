const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { install, providerFixture } = require('./rehearse-ledger-upgrade.cjs');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const source = [...read('client.html').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const id = n => '11111111-1111-4111-8111-' + String(n).padStart(12, '0');

function client(db, role) {
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window: {supabase: {createClient: () => db}}, sessionStorage: {setItem() {}}
  });
  const leader = role === 'management_leader';
  const context = leader ? app.managementContext : app.staffContext;
  context.activeLandlordId = id(1);
  context.company = {id: id(10)};
  context.relationships = [1, 2].map(n => ({
    management_company_id: id(10), landlord_id: id(n), status: 'approved',
    all_properties: n === 1, property_ids: [id(n+20)], can_view_properties: true, can_add_properties: true
  }));
  Object.assign(app, {
    profile: {id: id(leader ? 3 : 4), role, landlord_id: leader ? null : id(1)},
    permissions: app.permissionStateFromRow(context.relationships[0]),
    loadStaffData() {}, loadPropertyUnitData() {}, loadDashboardData() {}, refreshCurrentPagePreservingView() {},
    generateSecureToken: () => 'fixture-token', buildInviteLink: () => 'fixture-link'
  });
  return app;
}

test('IPM keeps the draft and original selector on cancel or failure, and cannot save under a different landlord', async () => {
  let writes = [], attempts = 0;
  const app = client({
    rpc() { attempts++; return {error: {message: 'Offline'}}; },
    from(table) { return {insert(row) { writes.push({table, row}); return {}; }}; }
  }, 'staff');
  app.startAddProperty();
  app.propertyUnit.propertyForm.name = 'Owner A';
  const selector = {value: id(2)};
  app.requestConfirm = async () => false;
  await app.switchStaffLandlord(id(2), selector);
  assert.equal(selector.value, id(1));
  assert.equal(attempts, 0);
  app.requestConfirm = async () => true;
  selector.value = id(2);
  await app.switchStaffLandlord(id(2), selector);
  assert.equal(app.staffContext.error, 'Offline');
  assert.equal(selector.value, id(1));
  assert.equal(app.currentLandlordId(), id(1));
  assert.equal(app.propertyUnit.propertyForm.name, 'Owner A');
  app.profile.landlord_id = id(2);
  await app.submitPropertyForm();
  assert.equal(writes.length, 0);
  app.profile.landlord_id = id(1);
  await app.submitPropertyForm();
  assert.equal(writes.length, 1);
  assert.equal(writes[0].row.landlord_id, id(1));
});

test('confirmed switch discards the draft and a cancelled PMC switch stops navigation', async () => {
  const app = client({rpc: () => ({})}, 'staff');
  app.startAddProperty();
  app.propertyUnit.propertyForm.name = 'Discard me';
  app.requestConfirm = async () => true;
  await app.switchStaffLandlord(id(2));
  assert.equal(app.currentLandlordId(), id(2));
  assert.equal(app.propertyUnit.showPropertyForm, false);
  assert.equal(app.propertyUnit.propertyForm.name, '');
  const pmc = client({}, 'management_leader');
  pmc.startAddProperty();
  pmc.requestConfirm = async () => false;
  pmc.navigate = () => assert.fail('Unexpected navigation');
  await pmc.openManagementLandlordProperties(id(2));
  assert.equal(pmc.currentLandlordId(), id(1));
  assert.equal(pmc.propertyUnit.showPropertyForm, true);
});

test('PMC invitation owner and building selection stay paired across portfolio changes', async () => {
  const writes = [];
  const app = client({from() { return {insert(row) { writes.push(row); return {}; }}; }}, 'management_leader');
  app.propertyUnit.properties = [
    {id: id(21), landlord_id: id(1)}, {id: id(22), landlord_id: id(2)}, {id: id(23), landlord_id: id(2)}
  ];
  app.openStaffInviteModal();
  assert.deepEqual(Array.from(app.staffFormProperties(), p => p.id), [id(21)]);
  app.staff.form.propertyIds = [id(21)];
  app.selectStaffInviteLandlord(id(2));
  assert.equal(app.staff.form.propertyIds.length, 0);
  assert.equal(app.staff.form.allProperties, false);
  assert.deepEqual(Array.from(app.staffFormProperties(), p => p.id), [id(22)]);
  for (const invalid of [[id(21)], [id(23)], []]) {
    app.staff.form.propertyIds = invalid;
    await app.createStaffInvite();
    assert.match(app.staff.error, /landlord/);
  }
  assert.equal(writes.length, 0);
  app.staff.form.propertyIds = [id(22)];
  await app.createStaffInvite();
  assert.equal(writes.length, 1);
  assert.equal(writes[0].landlord_id, id(2));
  assert.deepEqual(writes[0].metadata.property_ids, [id(22)]);
});

test('database enforces invitation scope, repeat acceptance and IPM property ownership', async () => {
  const db = new PGlite({extensions:{pgcrypto}});
  const sql = stmt => db.exec(stmt.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
  const as = async n => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id(n)]);
    await db.exec('set role authenticated');
  };
  try {
    await providerFixture(db);
    const schema = read('rentradar_loop1_schema.sql');
    const migration = read('supabase/migrations/20261213120000_management_staff_invite_scope.sql').trim();
    assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
    await install(db, schema);
    await db.exec(migration);
    await sql(`insert into auth.users(id,email) values (#1,'a@example.invalid'),(#2,'b@example.invalid'),
        (#3,'leader@example.invalid'),(#4,'staff@example.invalid'),(#5,'ipm@example.invalid'),
        (#6,'c@example.invalid'),(#7,'d@example.invalid');
      insert into profiles(id,email,full_name,role) values (#1,'a@example.invalid','Owner A','landlord'),
        (#2,'b@example.invalid','Owner B','landlord'),(#3,'leader@example.invalid','Leader','management_leader'),
        (#6,'c@example.invalid','Owner C','landlord'),(#7,'d@example.invalid','Owner D','landlord');
      insert into profiles(id,email,full_name,role,landlord_id,staff_type,staff_max_landlords)
        values (#5,'ipm@example.invalid','Manager','staff',#6,'freelancer',3);
      insert into landlord_subscriptions(landlord_id,property_limit,unit_limit) values (#1,5,5),(#2,5,5),(#6,5,5),(#7,5,5);
      insert into staff_permissions(staff_profile_id,landlord_id,all_properties,can_view_properties,can_add_properties)
        values (#5,#6,true,true,true),(#5,#7,true,true,true);
      insert into properties(id,landlord_id,name,city,address) values
        (#21,#1,'Building A','City','Address 1'),(#22,#2,'Building B','City','Address 2'),(#23,#2,'Other','City','Address 3');
      insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,property_ids,can_view_properties)
        select mc.id,#3,owner,full_access,array[building],true from management_companies mc
        cross join (values (#1::uuid,true,#21::uuid),(#2::uuid,false,#22::uuid)) v(owner,full_access,building)
        where mc.leader_profile_id=#3;`);
    const company = (await db.query('select id from management_companies where leader_profile_id=$1',[id(3)])).rows[0].id;
    await as(3);
    const issue = (owner, ids, all = false) => db.query(
      `insert into invite_tokens(token,email,role,landlord_id,metadata,expires_at)
        values ('fixture-token','staff@example.invalid','management_staff',$1,$2,now()+interval '48 hours')`,
      [id(owner), JSON.stringify({management_company_id: company, all_properties: all, property_ids: ids.map(id), can_view_properties: true})]
    );
    await assert.rejects(issue(1, [21,22]), /selected landlord/);
    await assert.rejects(issue(2, [23]), /selected landlord/);
    await assert.rejects(issue(2, [], true), /selected landlord/);
    await issue(1, [21]);
    await assert.rejects(sql("update invite_tokens set landlord_id=#2 where token='fixture-token'"), /selected landlord/);
    await as(4);
    for (let i = 0; i < 2; i++) await db.query("select accept_profile_invitation('fixture-token','Employee')");
    assert.deepEqual((await db.query('select property_ids from management_staff_permissions')).rows, [{property_ids: [id(21)]}]);
    assert.deepEqual((await db.query('select id,landlord_id from properties')).rows, [{id: id(21),landlord_id: id(1)}]);
    await as(5);
    const ipm = client({
      rpc: (name, parameters) => db.query('select switch_staff_landlord($1)', [parameters.p_landlord_id]),
      from: () => ({insert: row => db.query('insert into properties(landlord_id,name,city,address) values($1,$2,$3,$4)',
        [row.landlord_id, row.name, row.city, row.address])})
    }, 'staff');
    ipm.profile = {id: id(5), role: 'staff', landlord_id: id(6)};
    ipm.staffContext.activeLandlordId = id(6);
    ipm.staffContext.relationships = [6,7].map(n => ({landlord_id: id(n), can_view_properties: true, can_add_properties: true}));
    ipm.startAddProperty();
    ipm.propertyUnit.propertyForm = {name: 'Owner C building', city: 'City', address: 'Street'};
    ipm.requestConfirm = async () => false;
    await ipm.switchStaffLandlord(id(7));
    await ipm.submitPropertyForm();
    assert.deepEqual((await db.query('select landlord_id,name from properties')).rows,
      [{landlord_id: id(6), name: 'Owner C building'}]);
    await ipm.switchStaffLandlord(id(7));
    assert.equal((await db.query('select * from properties')).rows.length, 0);
  } finally {
    await db.close();
  }
});
