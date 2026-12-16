'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
assert.ok(source, 'Missing client application');
const program = new vm.Script(source + '\nmushavoApp()');
const id = n => '10000000-0000-4000-8000-' + String(n).padStart(12, '0');

async function fixture({staff = false, create = true, terminate = true, vacant = false} = {}) {
  const property = {id: id(11), landlord_id: id(1), name: 'Example Court', archived_at: null};
  const unit = {id: id(21), property_id: property.id, property, unit_number: 'A2',
    status: vacant ? 'vacant' : 'occupied', monthly_rent: 750};
  const tenant = n => ({id: id(n), landlord_id: id(1), profile_id: id(n + 20),
    full_name: 'Tenant ' + n, email: n + '@example.invalid', invite_accepted: true, archived_at: null});
  const current = tenant(31), next = tenant(32);
  const lease = vacant ? null : {id: id(41), unit_id: unit.id, landlord_id: id(1),
    tenant_id: current.id, tenant: current, status: 'active', start_date: '2026-01-01',
    end_date: '2026-12-31', monthly_rent: 750, deposit_amount: 600, deposit_paid: true};
  const writes = [], calls = [], questions = [], refreshes = [];
  const behavior = {confirm: () => true, replace: () => ({data: id(42), error: null})};
  const api = {
    async rpc(method, args) {
      calls.push([method, {...args}]);
      return behavior.replace();
    },
    from(table) {
      return {
        update(row) {
          writes.push([table, 'update', {...row}]);
          return {eq: () => ({error: null})};
        },
        insert(row) {
          writes.push([table, 'insert', {...row}]);
          return {select: () => ({single: () => ({data: {id: id(42), landlord_id: id(1)}, error: null})})};
        }
      };
    }
  };
  const app = program.runInNewContext({window: {supabase: {createClient: () => api}}});
  const reload = app.loadPropertyUnitData.bind(app);
  const detail = app.loadUnitDetail.bind(app);
  const profile = staff ? {id: id(2), role: 'staff', staff_type: 'landlord', landlord_id: id(1)}
    : {id: id(1), role: 'landlord'};
  Object.assign(app, {
    profile, user: {id: profile.id}, currentShell: 'app', currentPage: 'properties',
    permissions: app.permissionStateFromRow({
      all_properties: false, property_ids: [property.id], can_view_properties: true,
      can_view_units: true, can_view_tenants: true, can_view_leases: true,
      can_create_leases: create, can_terminate_leases: terminate
    }),
    async requestConfirm(options) { questions.push(options); return behavior.confirm(); },
    async loadUnitDetail() { this.propertyUnit.currentLease = lease; },
    async loadPropertyUnitData() { refreshes.push('units'); },
    async loadTenantLeaseData() { refreshes.push('leases'); },
    async loadDashboardData() { refreshes.push('dashboard'); }
  });
  const state = app.propertyUnit;
  Object.assign(state, {properties: [property], units: [unit], leases: lease ? [lease] : [],
    tenants: [current, next], selectedPropertyId: property.id, selectedUnit: unit, currentLease: lease});
  await app.prepareAssignTenant(unit);
  Object.assign(state.assignForm, {tenantId: next.id, startDate: '2027-01-01', endDate: '2027-12-31',
    rent: 820.50, depositAmount: 400, depositPaid: true});
  return {state, calls, writes, questions, refreshes, behavior, next,
    refresh: async () => {
      const rows = {properties:[property], units:[unit], tenants:[current,next], leases:[lease]};
      api.from = name => ({
        select(){ return this; }, is(){ return this; }, eq(){ return this; },
        order(){ return {data:rows[name] || []}; }
      });
      app.loadUnitDetail = detail;
      app.loadPropertyUnitData = reload;
      await app.refreshCurrentPagePreservingView();
    },
    submit: () => app.assignTenantToSelectedUnit()};
}

function noWrite(f) {
  assert.deepEqual(f.writes, []);
  assert.deepEqual(f.calls, []);
  assert.equal(f.state.saving, false);
}

function oneReplacement(f) {
  assert.deepEqual(f.writes, [], 'No direct lease update or insert on replacement');
  assert.deepEqual(f.calls, [['replace_unit_tenant', {
    p_unit_id: id(21), p_expected_lease_id: id(41), p_tenant_id: id(32),
    p_start_date: '2027-01-01', p_end_date: '2027-12-31', p_monthly_rent: 820.50,
    p_deposit_amount: 400, p_deposit_paid: true, p_currency_code: 'USD'
  }]]);
  assert.equal(f.questions.length, 1);
  assert.equal(f.state.saving, false);
}

for (const staff of [false, true]) {
  test((staff ? 'Authorised staff' : 'Landlord') + ' confirms one atomic tenant replacement', async () => {
    const f = await fixture({staff});
    f.behavior.confirm = () => {
      assert.equal(f.calls.length + f.writes.length, 0, 'Confirmation must precede any writes');
      return true;
    };
    await f.submit();
    oneReplacement(f);
    assert.ok(f.refreshes.includes('units'));
    assert.notEqual(f.state.detailMode, 'assign');
    assert.equal(f.state.error, '');
  });
}

for (const missing of ['create', 'terminate']) {
  test('Staff cannot replace a tenant without ' + missing + ' permission', async () => {
    const f = await fixture({staff: true, [missing]: false});
    await f.submit();
    noWrite(f);
    assert.equal(f.questions.length, 0);
  });
}

test('Cancelling replacement keeps the current lease and proposed tenancy', async () => {
  const f = await fixture();
  const draft = {...f.state.assignForm};
  f.behavior.confirm = () => false;
  await f.submit();
  assert.equal(f.questions.length, 1);
  noWrite(f);
  assert.equal(f.state.currentLease.status, 'active');
  assert.deepEqual({...f.state.assignForm}, draft);
});

test('Reversed dates are rejected before confirmation', async () => {
  const f = await fixture();
  f.state.assignForm.endDate = '2026-12-31';
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 0);
  assert.ok(f.state.error);
});

test('An unaccepted tenant cannot replace an active tenant', async () => {
  const f = await fixture();
  f.next.invite_accepted = false;
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 0);
});

test('Changing the selected unit during confirmation invalidates the request', async () => {
  const f = await fixture();
  const other = {...f.state.selectedUnit, id: id(22), unit_number: 'A3'};
  f.state.units.push(other);
  f.behavior.confirm = () => { f.state.selectedUnit = other; return true; };
  await f.submit();
  assert.equal(f.questions.length, 1);
  noWrite(f);
});

test('A second submit while the request is in flight cannot replace twice', async () => {
  const f = await fixture();
  let release;
  f.behavior.replace = () => new Promise(resolve => { release = resolve; });
  const first = f.submit();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.calls.length, 1);
  const second = f.submit();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.calls.length, 1);
  release({data: id(42), error: null});
  await Promise.all([first, second]);
  oneReplacement(f);
});

test('RPC failure preserves the existing lease and editable replacement form', async () => {
  const f = await fixture();
  const draft = {...f.state.assignForm};
  f.behavior.replace = () => ({data: null, error: {code: '23514', message: 'The active lease changed.'}});
  await f.submit();
  oneReplacement(f);
  assert.equal(f.state.assignForm.submitError, 'The active lease changed.');
  assert.equal(f.state.detailMode, 'assign');
  assert.equal(f.state.currentLease.id, id(41));
  assert.equal(f.state.currentLease.status, 'active');
  assert.deepEqual({...f.state.assignForm}, {...draft, submitError: 'The active lease changed.'});
});

test('Create-only staff can still assign a tenant to a vacant unit', async () => {
  const f = await fixture({staff: true, terminate: false, vacant: true});
  await f.submit();
  assert.deepEqual(f.calls, []);
  assert.equal(f.questions.length, 0);
  assert.equal(f.writes.length, 1);
  const [table, method, row] = f.writes[0];
  assert.equal(table, 'leases');
  assert.equal(method, 'insert');
  assert.equal(row.unit_id, id(21));
  assert.equal(row.tenant_id, id(32));
  assert.equal(row.landlord_id, id(1));
  assert.equal(row.status, 'active');
  assert.equal(f.state.saving, false);
});

test('A refreshed lease cannot be substituted for the lease shown when the form opened', async () => {
  const f = await fixture();
  f.state.currentLease = {...f.state.currentLease, id: id(99)};
  await f.submit();
  noWrite(f);
  assert.ok(f.state.error);
  assert.equal(f.questions.length, 0);
});

test('An occupied unit with a hidden lease cannot fall back to a direct insertion', async () => {
  const f = await fixture();
  f.state.currentLease = null;
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 0);
});

test('A changed lease during confirmation cancels the request', async () => {
  const f = await fixture();
  f.behavior.confirm = () => {
    f.state.currentLease = {...f.state.currentLease, id: id(98)};
    return true;
  };
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 1);
});

test('An edited amount during confirmation needs a new review', async () => {
  const f = await fixture();
  f.behavior.confirm = () => { f.state.assignForm.rent = 1; return true; };
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 1);
});

test('Another landlord’s tenant is unavailable even if already accepted', async () => {
  const f = await fixture();
  f.next.landlord_id = id(99);
  await f.submit();
  noWrite(f);
  assert.equal(f.questions.length, 0);
});

test('An unconfirmed or lost reply never reports success or retries a separate write', async () => {
  for (const reply of [() => ({data:null}), () => { throw Error('Network failure'); }]) {
    const f = await fixture();
    f.behavior.replace = reply;
    await f.submit();
    oneReplacement(f);
    assert.match(f.state.assignForm.submitError, /refresh/i);
    assert.equal(f.state.detailMode, 'assign');
    assert.equal(f.refreshes.length, 0);
  }
});

test('Negative and fractional-cent amounts are blocked before confirmation', async () => {
  for (const patch of [{rent: -5}, {depositAmount: 10.005}, {rent: ''}]) {
    const f = await fixture();
    Object.assign(f.state.assignForm, patch);
    await f.submit();
    noWrite(f);
    assert.equal(f.questions.length, 0);
  }
});

test('Rejected replacement stays visible through a property refresh until another attempt', async () => {
  const f = await fixture({staff: true});
  const message = 'The active lease changed.';
  f.behavior.replace = () => ({data: null, error: {code:'23514', message}});
  await f.submit();
  const warning = () => f.state.assignForm.submitError || f.state.error;
  assert.equal(warning(), message);
  await f.refresh();
  assert.equal(f.state.detailMode, 'assign');
  assert.equal(f.state.currentLease.id, id(41));
  assert.equal(f.state.assignForm.tenantId, id(32));
  assert.equal(warning(), message);
  f.behavior.replace = () => ({data: id(42), error:null});
  await f.submit();
  assert.equal(f.state.detailMode, '');
  assert.equal(warning(), '');
  assert.equal(f.calls.length, 2);
});
