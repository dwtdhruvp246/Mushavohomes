'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
assert.ok(source);
const program = new vm.Script(source + '\nmushavoApp()');
const id = n => '10000000-0000-4000-8000-' + String(n).padStart(12, '0');

async function editor({owner = false, finance = false, loaded = true} = {}) {
  const property = {id:id(11), landlord_id:id(1), name:'North House', archived_at:null};
  const record = {id:id(21), property_id:property.id, properties:property, unit_number:'C2',
    status:'occupied', bedrooms:2, bathrooms:1, currency_code:'USD', monthly_rent:850};
  const writes = [], reply = {data:{id:record.id}, error:null};
  const db = {from(table) {
    return {
      select(fields) {
        const unit = {...record};
        if (!loaded || !fields.includes('monthly_rent')) delete unit.monthly_rent;
        const data = table === 'properties' ? [property] : table === 'units' ? [unit] : [];
        return {is() {return this;}, order() {return {data, error:null};}};
      },
      update(values) {
        const write = {table, values:{...values}, filters:{}};
        writes.push(write);
        return {
          eq(key, value) {write.filters[key] = value; return this;},
          is() {return this;}, select() {return this;},
          single:async () => reply, maybeSingle:async () => reply,
          then(resolve, reject) {return Promise.resolve(reply).then(resolve, reject);}
        };
      }
    };
  }};
  const app = program.runInNewContext({window:{supabase:{createClient:() => db}}});
  const profile = owner ? {role:'landlord', id:id(1)} :
    {role:'staff', staff_type:'landlord', id:id(2), landlord_id:id(1)};
  Object.assign(app, {
    profile, user:{id:profile.id}, currentShell:'app', currentPage:'properties',
    permissions:app.permissionStateFromRow({all_properties:false, property_ids:[property.id],
      can_view_properties:true, can_view_units:true, can_edit_units:true,
      can_view_payments:finance, can_view_finance:finance}),
    async loadUnitDetail() {}, async loadDashboardData() {}
  });
  const state = app.propertyUnit;
  await app.loadPropertyUnitData();
  state.selectedPropertyId = property.id;
  state.selectedUnit = state.units[0];
  app.startEditSelectedUnit();
  assert.equal(state.detailMode, 'edit');
  return {app, state, record, reply, writes, form:state.editUnitForm,
    save:() => app.saveSelectedUnitEdit()};
}

function saved(f) {
  assert.equal(f.writes.length, 1);
  const [write] = f.writes;
  assert.equal(write.table, 'units');
  assert.equal(write.filters.id, f.record.id);
  assert.equal(f.state.saving, false);
  assert.notEqual(f.state.detailMode, 'edit');
  return write.values;
}

for (const [label, options] of [
  ['hidden from personal staff', {}], ['absent from the result', {owner:true, loaded:false}],
  ['visible and unchanged', {owner:true}], ['refreshed by another editor', {finance:true}]
]) {
  test('Room changes omit rent when it is ' + label, async () => {
    const f = await editor(options);
    if (!f.app.canViewFinancials() || options.loaded === false) {
      assert.equal(f.state.selectedUnit.monthly_rent, undefined);
    }
    f.form.bedrooms = 3;
    if (options.finance) {
      f.record.monthly_rent = 900;
      await f.app.loadPropertyUnitData();
      assert.equal(f.state.selectedUnit.monthly_rent, 900);
    }
    await f.save();
    const values = saved(f);
    assert.equal(values.bedrooms, 3);
    assert.ok(!Object.hasOwn(values, 'monthly_rent'));
  });
}

for (const rent of [0, 912.75]) {
  test('A deliberate visible rent edit saves ' + rent, async () => {
    const f = await editor({owner:rent === 0, finance:true});
    assert.equal(Number(f.form.monthlyRent), 850);
    f.form.monthlyRent = rent;
    await f.save();
    assert.equal(saved(f).monthly_rent, rent);
    assert.equal(f.writes[0].filters.monthly_rent, 850);
  });
}

test('Losing financial visibility prevents a pending rent change', async () => {
  const f = await editor({finance:true});
  f.form.monthlyRent = 925;
  f.app.permissions.can_view_payments = f.app.permissions.can_view_finance = false;
  assert.equal(f.app.canViewFinancials(), false);
  await f.save();
  assert.ok(f.writes.every(w => !Object.hasOwn(w.values, 'monthly_rent')));
});

for (const [label, change] of [
  ['unit editing permission revoked', f => { f.app.permissions.can_edit_units = false; }],
  ['unit no longer selected', f => { f.state.selectedUnit = null; }],
  ['another unit selected', f => {
    f.state.selectedUnit = {...f.state.selectedUnit, id:id(22), unit_number:'C3'};
    f.state.units.push(f.state.selectedUnit);
  }]
]) {
  test('An obsolete unit draft makes no write with ' + label, async () => {
    const f = await editor({finance:true});
    f.form.bathrooms = 2;
    change(f);
    await f.save();
    assert.equal(f.writes.length, 0);
    assert.equal(f.state.saving, false);
  });
}

for (const [label, error] of [['no matching unit', null], ['database failure', {message:'Could not update unit'}]]) {
  test('An unconfirmed save retains the room edit after ' + label, async () => {
    const f = await editor();
    f.form.bedrooms = 3;
    Object.assign(f.reply, {data:null, error});
    await f.save();
    assert.equal(f.writes.length, 1);
    assert.ok(f.form.error);
    const warning = f.form.error;
    await f.app.loadPropertyUnitData();
    assert.equal(f.state.editUnitForm.error, warning);
    assert.equal(f.state.saving, false);
    assert.equal(f.state.detailMode, 'edit');
    assert.equal(f.state.editUnitForm.bedrooms, 3);
  });
}

test('A missing opening rent never becomes writable through a later permission change', async () => {
  const f = await editor();
  assert.equal(f.form.monthlyRent, null);
  f.app.permissions.can_view_finance = true;
  await f.app.loadPropertyUnitData();
  f.form.monthlyRent = 0;
  f.form.bathrooms = 2;
  await f.save();
  const values = saved(f);
  assert.equal(values.bathrooms, 2);
  assert.ok(!Object.hasOwn(values, 'monthly_rent'));
});

test('Blank, negative and out-of-range rent cannot replace a valid amount', async () => {
  const f = await editor({owner:true});
  for (const bad of [null, '', '  ', -1, 0.001, 'abc', 10000000000]) {
    f.form.monthlyRent = bad;
    await f.save();
    assert.equal(f.writes.length, 0);
    assert.ok(f.form.error);
  }
});

test('A concurrent rent change leaves a conflicting draft open for review', async () => {
  const f = await editor({owner:true});
  f.form.monthlyRent = 870;
  f.record.monthly_rent = 950;
  await f.app.loadPropertyUnitData();
  f.reply.data = null;
  await f.save();
  assert.equal(f.writes[0].filters.monthly_rent, 850);
  assert.equal(f.writes[0].filters.property_id, f.record.property_id);
  assert.equal(f.state.detailMode, 'edit');
  assert.equal(f.form.monthlyRent, 870);
  assert.match(f.form.error, /review/);
});

test('Two clicks submit one update for the selected unit', async () => {
  const f = await editor();
  f.form.bedrooms = 3;
  await Promise.all([f.save(), f.save()]);
  assert.equal(saved(f).bedrooms, 3);
});

test('A change of landlord makes the open draft obsolete', async () => {
  const f = await editor({finance:true});
  f.app.profile.landlord_id = id(7);
  await f.save();
  assert.equal(f.writes.length, 0);
});

for (const role of ['management_leader','management_staff']) {
  test(role + ' rent editing checks the grant from the unit owner', async () => {
    const f = await editor({finance:true});
    f.app.profile.role = role;
    f.app.managementContext.activeLandlordId = id(1);
    const grant = {landlord_id:id(1), can_edit_units:true, can_view_payments:false};
    f.app.managementContext.relationships = [grant, {landlord_id:id(7), can_edit_units:true, can_view_payments:true}];
    f.app.startEditSelectedUnit();
    assert.equal(f.state.editUnitForm.monthlyRent, null);
    grant.can_view_payments = true;
    f.app.startEditSelectedUnit();
    assert.equal(f.state.editUnitForm.monthlyRent, 850);
    f.state.editUnitForm.monthlyRent = 875;
    await f.save();
    assert.equal(saved(f).monthly_rent, 875);
  });
}

test('revising an asking rent after a currency change needs a fresh amount', async () => {
  const f = await editor({owner:true});
  f.app.profile.default_currency_code = 'ZAR';
  f.app.startEditSelectedUnit();
  assert.equal(f.state.editUnitForm.monthlyRent,'');
  f.state.editUnitForm.bedrooms = 4;
  await f.save();
  assert.ok(!('monthly_rent' in saved(f)));
  f.app.startEditSelectedUnit();
  f.state.editUnitForm.monthlyRent = 17000;
  await f.save();
  assert.equal(f.writes[1].values.currency_code,'ZAR');
  assert.equal(f.writes[1].filters.currency_code,'USD');
});
