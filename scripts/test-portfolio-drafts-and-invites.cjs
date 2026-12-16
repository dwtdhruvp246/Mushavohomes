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
    window: {supabase: {createClient: () => ({
      ...db,
      rpc:(name,args) => name === 'property_market_settings'
        ? {data:[{country_id:id(90),default_currency_code:'USD',multi_country:false}]}
        : db.rpc(name,args)
    })}}, sessionStorage: {setItem() {}}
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
    publicCountries:[{id:id(90),name:'Zimbabwe'}],
    profile: {id: id(leader ? 3 : 4), role, landlord_id: leader ? null : id(1)},
    permissions: app.permissionStateFromRow(context.relationships[0]),
    loadStaffData() {}, loadPropertyUnitData() {}, loadDashboardData() {}, refreshCurrentPagePreservingView() {},
    generateSecureToken: () => 'fixture-token', buildInviteLink: () => 'fixture-link'
  });
  return app;
}

for (const role of ['landlord','staff']) {
  test(role+' cannot add a property with zero allowance, even after opening a draft', async () => {
    const writes = [];
    const app = client({from:table => ({insert:row => {writes.push([table,row]);return {};}})},role);
    if (role === 'staff') app.profile.staff_type = 'landlord';
    app.subscription = {subscription_plan:'custom', property_limit:0};
    app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,false);
    assert.match(app.propertyUnit.error,/limit.*0 properties/);
    app.subscription.property_limit = 1;
    app.propertyUnit.properties = [{landlord_id:id(2)}, {landlord_id:app.currentLandlordId(),archived_at:'2025-01-01'}];
    await app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,true);
    app.propertyUnit.propertyForm.name = 'Current building';
    app.subscription.property_limit = 0;
    await app.submitPropertyForm();
    assert.deepEqual(writes,[]);
    assert.equal(app.propertyUnit.propertyForm.name,'Current building');
    assert.equal(app.propertyUnit.saving,false);
    assert.match(app.propertyUnit.error,/limit.*0 properties/);
    app.subscription.property_limit = 1;
    await app.submitPropertyForm();
    assert.equal(writes.length,1);
    assert.equal(writes[0][0],'properties');
    assert.equal(writes[0][1].landlord_id,app.currentLandlordId());
  });
}

test('only a missing landlord limit falls back to one and a partner plan is separate', () => {
  for (const limit of [null,undefined]) {
    const app = client({},'landlord');
    app.subscription = {subscription_plan:'free',property_limit:limit};
    app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,true);
    app.cancelPropertyEdit();
    app.propertyUnit.properties = [{landlord_id:app.profile.id}];
    app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,false);
    assert.match(app.propertyUnit.error,/limit.*1 property/);
  }
  for (const role of ['staff','management_leader','management_staff']) {
    const app = client({},role);
    if (role === 'staff') app.profile.staff_type = 'freelancer';
    app.subscription = {property_limit:0};
    app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,true);
  }
});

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

function companyEditor() {
  const updates = [];
  const app = client({
    from(table) {
      const filters = {};
      return {
        update(values) { updates.push({table,values,filters}); return this; },
        eq(k,v) { filters[k] = v; return this; },
        select() { return {data:[{id:filters.id}]}; }
      };
    }
  }, 'management_leader');
  app.confirmRecentSignIn = async () => true;
  app.propertyUnit.properties = [
    {id:id(21), landlord_id:id(1), name:'Building A'},
    {id:id(22), landlord_id:id(2), name:'Building B'},
    {id:id(23), landlord_id:id(2), name:'Unassigned'},
    {id:id(24), landlord_id:id(1), name:'Archived', archived_at:'2026-01-01'}
  ];
  const member = {
    accepted:true, permission_id:id(41), profile_id:id(4), management_company_id:id(10),
    staff_profile:{id:id(4),landlord_id:id(2)}, all_properties:false, property_ids:[id(22)]
  };
  return {app,updates,member};
}

test('accepted company employee keeps the same limited scope from either active portfolio', async () => {
  const {app,updates,member} = companyEditor();
  for (const owner of [1,2]) {
    app.managementContext.activeLandlordId = id(owner);
    app.openStaffPermissionsModal(member);
    assert.deepEqual(Array.from(app.staffFormProperties(), row => row.id), [id(22)]);
    assert.equal(app.staffPropertyScopeLabel(member),'Building B');
    for (const invalid of [[id(21)], [id(23)], []]) {
      app.staff.form.propertyIds = invalid;
      await app.saveStaffPermissions();
      assert.ok(app.staff.error);
    }
    app.staff.form.allProperties = true;
    await app.saveStaffPermissions();
    assert.ok(app.staff.error);
    app.staff.form.allProperties = false;
    app.staff.form.propertyIds = [id(22)];
    await app.saveStaffPermissions();
    assert.equal(app.staff.error,'');
  }
  assert.equal(updates.length,2);
  for (const {values,filters,table} of updates) {
    assert.equal(table,'management_staff_permissions');
    assert.deepEqual(Array.from(values.property_ids),[id(22)]);
    assert.deepEqual(filters,{id:id(41),management_company_id:id(10),staff_profile_id:id(4),status:'approved'});
  }
});

test('all properties stays within the accepted employee’s owner, even when the active portfolio is limited',async () => {
  const {app,updates,member} = companyEditor();
  app.managementContext.activeLandlordId = id(2);
  member.staff_profile.landlord_id = id(1);
  member.all_properties = true;
  member.property_ids = [];
  app.openStaffPermissionsModal(member);
  assert.deepEqual(Array.from(app.staffFormProperties(), row => row.id), [id(21)]);
  app.staff.form.allProperties = false;
  for (const invalid of [[id(22)], [id(24)]]) {
    app.staff.form.propertyIds = invalid;
    await app.saveStaffPermissions();
    assert.equal(updates.length,0);
  }
  app.staff.form.allProperties = true;
  await app.saveStaffPermissions();
  assert.equal(updates.length,1);
  assert.equal(updates[0].values.all_properties,true);
});

test('only a current, approved company grant permits an accepted employee update', async () => {
  for (const change of [
    (app,m) => { m.staff_profile = null; },
    (app,m) => { m.management_company_id = id(11); },
    app => { app.managementContext.relationships[1].status = 'suspended'; }
  ]) {
    const {app,updates,member} = companyEditor();
    change(app,member);
    app.openStaffPermissionsModal(member);
    assert.equal(app.staffFormProperties().length,0);
    app.staff.form.propertyIds = [id(22)];
    await app.saveStaffPermissions();
    assert.equal(updates.length,0);
  }
  const {app,updates,member} = companyEditor();
  app.openStaffPermissionsModal(member);
  app.confirmRecentSignIn = async () => { app.managementContext.relationships = []; return true; };
  await app.saveStaffPermissions();
  assert.equal(updates.length,0);
  assert.match(app.staff.error,/landlord/);
});

test('company staff property and unit controls require both grants and their parent views', async () => {
  const flags = {can_view_properties:true, can_add_properties:true, can_edit_properties:true,
    can_archive_properties:true, can_view_units:true, can_add_units:true, can_edit_units:true,
    can_archive_units:true, can_mark_units_vacant:true};
  const company = {id:id(10),subscription_status:'active'};
  const grants = {
    management_staff_permissions:{...flags,management_company_id:id(10),company},
    management_landlord_permissions:{...flags,management_company_id:id(10),landlord_id:id(1),status:'approved'}
  };
  const app = client({from(table) {
    return {
      select(fields) { this.fields = fields.split(', '); return this; }, eq() { return this; },
      maybeSingle() {
        const data = {...grants[table]};
        for (const key of Object.keys(flags)) if (!this.fields.includes(key)) delete data[key];
        return {data};
      }
    };
  }},'management_staff');
  const rights = async () => {
    assert.equal(await app.loadManagementStaffPermissions(app.profile.id),true);
    return [app.canViewProperties(),app.canAddProperties(),app.canEditProperties(),app.canArchiveProperties(),
      app.canViewUnits(),app.canAddUnits(),app.canEditUnits(),app.canArchiveUnits(),app.canMarkUnitsVacant()];
  };
  assert.deepEqual(await rights(),Array(9).fill(true));
  for (const row of Object.values(grants)) {
    Object.assign(row, {can_add_properties:false,can_edit_properties:false,can_archive_properties:false,can_view_units:false});
    assert.deepEqual(await rights(),[true,...Array(8).fill(false)]);
    app.startAddProperty();
    assert.equal(app.propertyUnit.showPropertyForm,false);
    row.can_edit_properties = true;
    assert.deepEqual(await rights(),[true,false,true,...Array(6).fill(false)]);
    Object.assign(row,flags,{can_view_properties:false});
    assert.deepEqual(await rights(),Array(9).fill(false));
    Object.assign(row,flags);
  }
});

test('personal staff capacity is rechecked at submission and after a loaded invitation expires', async () => {
  const writes = [];
  const app = client({from() { return {insert(row) { writes.push(row); return {}; }}; }},'landlord');
  app.subscription = {personal_staff_limit:1};
  const expired = {invite_id:id(51),expires_at:'2001-01-01T00:00:00Z'};
  const live = {invite_id:id(52),expires_at:'2099-01-01T00:00:00Z'};
  app.staff.members = [expired, {invite_id:id(53)}, {invite_id:id(54),expires_at:'invalid'}, {...live,used:true},
    {accepted:true,staff_type:'freelancer'}, {accepted:true,status:'suspended'}, {accepted:true,archived_at:'2025-01-01'}];
  assert.equal(app.personalStaffUsageCount(),0);
  app.openStaffInviteModal();
  assert.equal(app.staff.modal,'invite');
  app.staff.members.push(live);
  await app.createStaffInvite();
  assert.match(app.staff.error,/limit/);
  assert.equal(writes.length,0);
  live.expires_at = expired.expires_at;
  app.staff.form.allProperties = true;
  await app.createStaffInvite();
  assert.equal(writes.length,1);
  app.staff.members.push({accepted:true,staff_type:'landlord',status:'approved'});
  app.openStaffInviteModal();
  assert.match(app.staff.error,/limit/);
  assert.equal(app.personalStaffUsageCount(),1);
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
      update profiles set country_id=(select id from countries where code='ZW') where role='landlord';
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
    // Accepted employees are still bound to their landlord. An employer grant alone
    // cannot make a view-only owner grant editable.
    await as(3);
    await assert.rejects(sql("update management_staff_permissions set property_ids=array[#22::uuid] where staff_profile_id=#4"), /only be assigned/);
    await sql("update management_staff_permissions set can_edit_properties=true, can_add_properties=true where staff_profile_id=#4");
    await as(4);
    assert.deepEqual((await db.query("update properties set name='Denied' where id=$1 returning id",[id(21)])).rows,[]);
    await assert.rejects(sql("insert into properties(landlord_id,name,city,address) values (#1,'Denied','City','Road')"), /row-level security/);
    await as(1);
    await sql("update management_landlord_permissions set can_edit_properties=true where landlord_id=#1");
    await as(4);
    assert.deepEqual((await db.query("update properties set name='Allowed' where id=$1 returning id",[id(21)])).rows,[{id:id(21)}]);
    await as(5);
    const ipm = client({
      rpc: (name, parameters) => db.query('select switch_staff_landlord($1)', [parameters.p_landlord_id]),
      from: () => ({insert: row => db.query('insert into properties(landlord_id,name,city,address) values($1,$2,$3,$4)',
        [row.landlord_id, row.name, row.city, row.address])})
    }, 'staff');
    ipm.profile = {id: id(5), role: 'staff', landlord_id: id(6)};
    ipm.staffContext.activeLandlordId = id(6);
    ipm.staffContext.relationships = [6,7].map(n => ({landlord_id: id(n), can_view_properties: true, can_add_properties: true}));
    await ipm.startAddProperty();
    Object.assign(ipm.propertyUnit.propertyForm, {name: 'Owner C building', city: 'City', address: 'Street'});
    ipm.requestConfirm = async () => false;
    await ipm.switchStaffLandlord(id(7));
    await ipm.submitPropertyForm();
    assert.deepEqual((await db.query('select landlord_id,name from properties')).rows,
      [{landlord_id: id(6), name: 'Owner C building'}]);
    await ipm.switchStaffLandlord(id(7));
    assert.equal((await db.query('select * from properties')).rows.length, 0);
    // The owner's limit applies to delegated additions as well as direct ones.
    await db.exec('reset role');
    await sql("update landlord_subscriptions set property_limit=0 where landlord_id=#7");
    for (const actor of [7,5]) {
      await as(actor);
      await assert.rejects(sql("insert into properties(landlord_id,name,city,address) values (#7,'Denied','City','Road')"),{code:'42501'});
    }
    await db.exec('reset role');
    await sql("update landlord_subscriptions set property_limit=1 where landlord_id=#7");
    await as(5);
    await sql("insert into properties(landlord_id,name,city,address) values (#7,'Allowed','City','Road')");
    await as(7);
    assert.deepEqual((await db.query('select name from properties where landlord_id=$1',[id(7)])).rows,[{name:'Allowed'}]);
  } finally {
    await db.close();
  }
});

test('personal invites require an explicit property choice and preserve the draft for a retry',async () => {
  const writes = [];
  const app = client({from() { return {insert(row) { writes.push(row); return {}; }}; }},'landlord');
  app.subscription = {personal_staff_limit:2};
  app.staff.properties = [{id:id(21)}, {id:id(22),archived_at:'2026-01-01'}];
  app.openStaffInviteModal();
  assert.equal(app.staff.form.allProperties,false);
  app.staff.form.fullName = 'Sample Employee';
  for (const selection of [[],[id(22)],[id(21),id(23)]]) {
    app.staff.form.propertyIds = selection;
    await app.createStaffInvite();
    assert.match(app.staff.error,/Select .*propert/);
    assert.equal(app.staff.saving,false);
    assert.equal(app.staff.modal,'invite');
    assert.equal(app.staff.form.fullName,'Sample Employee');
    assert.equal(app.staff.generatedInviteLink,'');
    assert.equal(writes.length,0);
  }
  app.staff.form.propertyIds = [id(21)];
  await app.createStaffInvite();
  assert.equal(writes.length,1);
  assert.equal(writes[0].metadata.all_properties,false);
  assert.deepEqual(writes[0].metadata.property_ids,[id(21)]);
  app.openStaffInviteModal();
  app.staff.form.allProperties = true;
  await app.createStaffInvite();
  assert.equal(writes[1].metadata.all_properties,true);
  assert.equal(writes[1].metadata.property_ids.length,0);
});

test('a pending invitation can replace a hidden archived property without widening access',async () => {
  const changes = [];
  const db = {from(table) {
    assert.equal(table,'invite_tokens');
    return {
      update(values) { changes.push(values.metadata); return this; },
      eq() { return this; }, gt() { return this; }, select() { return {data:[{id:id(44)}]}; }
    };
  }};
  const app = client(db,'landlord');
  app.staff.properties = [{id:id(21)}];
  const invite = {invite_id:id(44),accepted:false,all_properties:false,property_ids:[id(22)],
    invite_metadata:{full_name:'Sample Employee'}};
  app.openStaffPermissionsModal(invite);
  assert.match(app.staff.error,/no longer available/);
  assert.equal(app.staff.form.propertyIds.length,0);
  assert.equal(app.staff.form.allProperties,false);
  await app.saveStaffPermissions();
  assert.equal(changes.length,0);
  assert.match(app.staff.error,/at least one property/);
  app.staff.form.propertyIds = [id(21)];
  await app.saveStaffPermissions();
  assert.equal(changes.length,1);
  assert.deepEqual(changes[0].property_ids,[id(21)]);
  assert.equal(changes[0].full_name,'Sample Employee');
  assert.deepEqual(invite.property_ids,[id(22)]);
});
