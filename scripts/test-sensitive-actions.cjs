// Execute the client handlers with synthetic data. A cancelled recheck must not
// reach a database operation or leave the form stuck in a saving state.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(body => body.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');

function fixture(role = 'super_admin') {
  const calls = [];
  const database = {
    from(table) { assert.fail('unexpected query on ' + table); },
    rpc(name) { calls.push(name); return {}; },
  };
  const app = client.runInNewContext({ window: { supabase: { createClient: () => database } } });
  const row = {
    id: 'target', accepted: true, profile_id: 'profile', permission_id: 'access',
    landlord_id: 'owner', invite_id: 'invitation', subscription: { id: 'plan' },
  };
  Object.assign(app, {
    currentShell: ['super_admin','admin_staff'].includes(role) ? 'super_admin' : 'app',
    profile: { id: 'actor', role },
    requestConfirm: async () => { calls.push('decision'); return true; },
    confirmRecentSignIn: async () => { calls.push('identity'); return false; },
    findAdminFinancePlanOption: () => ({ plan: { id: 'plan', currency_code: 'USD' }, cycle: 'monthly' }),
    staffFormPayload: () => ({ all_properties: true }),
    externalAssignmentConflict: () => false, staffAssignmentValidationError: () => '',
    loadStaffData() {}, closeStaffModal() {}, loadSuperAdminData() {},
  });
  app.staff.selectedMember = row;
  Object.assign(app.admin, {
    selectedCountryId: 'zw', countries: [{ id: 'zw', name: 'Zimbabwe', currency_code: 'USD' }],
    selectedRow: row, countryForm: { countryId: 'zw' }, adminTeamForm: { countryIds: ['zw'] },
    pricingForm: { countryId: 'zw', accountType: 'landlord', planKey: 'growth', planName: 'Growth' },
    financeForm: { amount: 10, currencyCode: 'USD', accountId: 'owner' },
  });
  return { app, calls, row };
}

test('sensitive admin edits, invitations and platform payments stop on a cancelled sign-in', async () => {
  for (const method of [
    'createAdminTeamStaffInvite', 'saveAdminTeamStaff', 'saveFreelancerProfile',
    'recordPlatformPayment', 'createLandlordInvite', 'createCountry', 'savePricingPlan',
    'createFreelancerInvite', 'createManagementInvite', 'saveManagementProfile',
    'saveManagementLimit', 'saveAdminStaffLimit', 'saveLandlordEdit', 'saveSubscription',
    'unarchiveAdminTeamStaff',
  ]) {
    const { app, row, calls } = fixture();
    await app[method](row);
    assert.deepEqual(calls, ['identity'], method);
    assert.equal(app.admin.saving, false, method);
  }
});

test('destructive actions require both a decision and a recent sign-in in that order', async () => {
  for (const method of [
    'suspendAdminTeamStaff', 'reactivateAdminTeamStaff', 'archiveAdminTeamStaff',
    'deleteAdminTeamStaffInvite', 'deletePlatformPayment', 'suspendManagementCompany',
    'unsuspendManagementCompany', 'archiveManagementCompany', 'unarchiveManagementCompany',
    'permanentlyDeleteManagementCompany', 'suspendAdminStaff', 'unsuspendAdminStaff',
    'deleteAdminStaff', 'unarchiveAdminStaff', 'permanentlyDeleteAdminStaff',
    'archiveAdminTenant', 'unarchiveAdminTenant', 'permanentlyDeleteAdminTenant',
    'suspendLandlord', 'unsuspendLandlord', 'deleteLandlord', 'unarchiveLandlord',
    'permanentlyDeleteLandlord', 'deleteTenant', 'unassignManagementPartner', 'removeStaff',
  ]) {
    const landlord = ['deleteTenant', 'unassignManagementPartner', 'removeStaff'].includes(method);
    const { app, row, calls } = fixture(landlord ? 'landlord' : 'super_admin');
    await app[method](row);
    assert.deepEqual(calls, ['decision', 'identity'], method);
    assert.equal(app.admin.saving || app.staff.saving, false, method);
    app.requestConfirm = async () => false;
    await app[method](row);
    assert.deepEqual(calls, ['decision', 'identity'], method);
  }
});

test('permission edits and requests stop on cancellation, and a rechecked grant proceeds once', async () => {
  for (const role of ['management_leader', 'landlord']) {
    const { app, calls, row } = fixture(role);
    await app.saveStaffPermissions();
    await app.removeStaff(row);
    assert.deepEqual(calls, ['identity', 'decision', 'identity']);
    assert.equal(app.staff.saving, false);
  }
  for (const [method, rpc] of [
    ['saveStaffPermissions', 'approve_staff_landlord_request_with_permissions'],
    ['saveManagementCompanyPermissions', 'approve_management_landlord_request_with_permissions'],
  ]) {
    const { app, calls } = fixture('landlord');
    app.staff.selectedMember = { id: 'request', request_id: 'request', managementMode: 'request' };
    await app[method]();
    assert.deepEqual(calls, ['identity']);
    assert.equal(app.staff.saving, false);
    app.confirmRecentSignIn = async () => true;
    await app[method]();
    assert.deepEqual(calls, ['identity', rpc]);
  }
});

test('do not authorize an out-of-scope edit, or save to a different target after the prompt', async () => {
  const { app, calls } = fixture('admin_staff');
  app.admin.financeForm.id = 'payment';
  await app.recordPlatformPayment();
  await app.deleteLandlord({ profile_id: 'owner' });
  assert.deepEqual(calls, []);
  app.profile.role = 'super_admin';
  app.confirmRecentSignIn = async () => {
    app.admin.financeForm = { ...app.admin.financeForm, id: 'another' };
    app.admin.selectedRow = { id: 'another' };
    return true;
  };
  await app.recordPlatformPayment();
  await app.saveManagementLimit();
  assert.equal(app.admin.saving, false);
});
