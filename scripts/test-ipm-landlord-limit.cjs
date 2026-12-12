// Local regression checks: exercise the actual client, not a copy of its quota logic.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const passwordSecurity = fs.readFileSync(path.join(__dirname, '..', 'password-security.js'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));

function fixture() {
  const writes = [];
  const db = {
    auth: {
      signOut: async () => ({}),
      signInWithPassword: async () => ({ data: { session: {} } }),
      signUp: async () => ({ data: { session: {}, user: { id: 'ipm' } } }),
    },
    rpc(name, params) { writes.push({ rpc: name, params }); return { error: null }; },
    from(table) {
      const query = {
        insert(data) { writes.push({ table, data }); return this; },
        update(data) { writes.push({ table, data }); return this; },
        eq() { return this; }, select() { return this; },
        single() { return { data: { id: 'invite', token: 'test-token' } }; },
      };
      return query;
    },
  };
  const app = vm.runInNewContext(passwordSecurity + '\n' + source + '\nmushavoApp()', {
    TextEncoder, window: { supabase: { createClient: () => db } }, sessionStorage: { setItem() {} },
  });
  // Stub display, navigation and network refreshes unrelated to the limit.
  Object.assign(app, {
    confirmRecentSignIn: async () => true,
    inferIpmPlanStatus: () => 'custom:active', adminStaffCountryId: () => 'market',
    loadSuperAdminData() {}, closeAdminModal() {}, blockUnassignedAdminStaffCountry: () => false,
    generateSecureToken: () => 'test-token', buildInviteLink: () => '', goToLogin() {},
    staffSubscriptionLabel: x => x.staff_max_landlords, staffSubscriptionBadgeClass: x => x.staff_max_landlords,
  });
  return { app, writes };
}

for (const [input, expected] of [[0, 0], [1, 1], [8, 8], [null, 2], [undefined, 2]]) {
  test(`IPM landlord limit: ${input} becomes ${expected} across edits, invites and account display`, async () => {
    const { app, writes } = fixture();
    const row = { id: 'ipm', role: 'staff', staff_type: 'freelancer', staff_max_landlords: input };
    for (const accepted of [true, false]) {
      const target = { ...row, accepted, invite_id: 'invite' };
      for (const [open, save, form] of [
        ['openAdminFreelancerEdit', 'saveFreelancerProfile', 'freelancerForm'],
        ['openAdminStaffLimit', 'saveAdminStaffLimit', 'staffLimitForm'],
      ]) {
        app[open](target);
        assert.equal(app.admin[form].maxLandlords, expected, open);
        await app[save]();
        const { table, data } = writes.pop();
        assert.equal(table, accepted ? 'profiles' : 'invite_tokens', save);
        assert.equal((accepted ? data : data.metadata).staff_max_landlords, expected, save);
      }
    }
    app.admin.freelancerForm = { countryId: 'market', maxLandlords: input };
    await app.createFreelancerInvite();
    const invite = writes.pop().data;
    assert.equal(invite.metadata.staff_max_landlords, expected);
    app.invite.tokenRow = { ...invite, id: 'invite', metadata: { ...invite.metadata, staff_max_landlords: input } };
    app.invite.token = 'test-token';
    Object.assign(app.invite.form, { fullName: 'Fixture IPM', password: 'fixture-password', confirmPassword: 'fixture-password' });
    await app.acceptInvite();
    const acceptance = writes.pop();
    assert.equal(acceptance.rpc, 'accept_profile_invitation');
    assert.equal(acceptance.params.p_token, 'test-token');
    assert.deepEqual(Object.keys(acceptance.params).sort(), ['p_full_name','p_id_number','p_phone','p_token']);
    // The SQL integration suite verifies the approved limit stored for the new IPM.
    assert.ok(!writes.some(write => write.table === 'profiles'));
    app.profile = row;
    await app.loadMyAccountData();
    assert.equal(app.account.subscription.landlord_limit, expected, 'My Account');
    assert.equal(app.staffProfileSubscriptionLabel(), expected);
    assert.equal(app.staffProfileSubscriptionBadgeClass(), expected);
  });
}

test('both admin IPM forms accept zero', () => {
  for (const form of ['freelancerForm', 'staffLimitForm']) {
    const input = [...html.matchAll(/<input\b[^>]*>/g)].find(([tag]) => tag.includes(`x-model.number="admin.${form}.maxLandlords"`));
    assert.ok(input && input[0].includes('min="0"'), form);
  }
});
