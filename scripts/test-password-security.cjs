// Exercise actual form handlers against an in-memory Auth fixture. No users, mail or network.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const passphrase = '  wild  '; // Exactly 8 code points, including significant whitespace.
const credentials = password => ({ password, confirmPassword: password });

function fixture(page = 'client') {
  const calls = [];
  const auth = {
    getSession: async () => ({ data: { session: null } }),
    signOut: async () => ({ error: null }),
    async signInWithPassword() {
      calls.push('signIn');
      return { data: { session: {} } };
    },
    async signUp() {
      calls.push('signUp');
      return { data: { session: null } };
    },
    async updateUser() {
      calls.push('updateUser');
      return { data: { user: { id: 'fixture' } } };
    }
  };
  const provider = {
    auth,
    async rpc(name) {
      calls.push(name);
      return { data: true };
    }
  };
  const window = { supabase: { createClient: () => provider }, setTimeout() {} };
  const context = vm.createContext({ window, TextEncoder, URLSearchParams, sessionStorage: { setItem() {} } });
  const fn = page === 'client' ? 'mushavoApp' : page + 'SignupPage';
  const html = read(page === 'client' ? 'client.html' : page + '-signup.html');
  const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(match => match[1]).find(body => body.includes('function ' + fn + '()'));
  for (const file of ['password-security.js', page === 'client' ? 'login-security.js' : 'signup-markets.js']) {
    assert.ok(html.includes('src="' + file + '"'));
    vm.runInContext(read(file), context);
  }
  const app = vm.runInContext(script + '\n' + fn + '()', context);
  app.goToLogin = () => {};
  return { app, auth, calls, security: window.MushavoPasswordSecurity };
}

test('new passwords count Unicode code points and UTF-8 bytes, preserving whitespace and exact confirmation', () => {
  const { security } = fixture();
  const check = value => security.validateNewPassword(credentials(value));
  assert.match(check('😄'.repeat(7)), /8 characters/);
  assert.equal(check('😄'.repeat(8)), '');
  assert.equal(check('😄'.repeat(18)), '');
  assert.match(check('😄'.repeat(18) + 'a'), /72 bytes/);
  assert.equal(check(passphrase), '');
  assert.equal(check('x'.repeat(72)), '');
  assert.match(check('x'.repeat(73)), /72 bytes/);
  assert.match(security.validateNewPassword({ password: passphrase, confirmPassword: passphrase.trim() }), /match/);
});

for (const page of ['landlord', 'tenant']) {
  test(page + ' signup rejects short Unicode passwords before Auth and handles provider rejection safely', async () => {
    const { app, auth, calls } = fixture(page);
    Object.assign(app.form, {
      fullName: 'Fixture', email: 'person@example.invalid', phone: '000123456',
      countryId: 'test', ...credentials('😄'.repeat(7))
    });
    app.publicCountries = [{ id: 'test', signup_enabled: true }];
    await app.signUp();
    assert.match(app.authError, /8 characters/);
    assert.deepEqual(calls, []);
    Object.assign(app.form, credentials(passphrase));
    auth.signUp = async input => {
      assert.equal(input.password, passphrase);
      return { error: { code: 'weak_password', message: 'Untrusted provider detail' } };
    };
    await app.signUp();
    assert.match(app.authError, /different, unique/);
    assert.doesNotMatch(app.authError, /Untrusted/);
    assert.equal(app.authLoading, false);
  });
}

test('staff signup checks the policy before landlord lookup and clears credentials after Auth', async () => {
  const { app, calls } = fixture();
  Object.assign(app.staffSignupForm, { landlordCode: '123456', ...credentials('short') });
  await app.signUpStaff();
  assert.match(app.authError, /8 characters/);
  assert.deepEqual(calls, []);
  Object.assign(app.staffSignupForm, credentials(passphrase));
  await app.signUpStaff();
  assert.deepEqual(calls, ['validate_landlord_code', 'signUp']);
  assert.equal(app.staffSignupForm.password, '');
  assert.equal(app.staffSignupForm.confirmPassword, '');
});

function invitation() {
  const f = fixture();
  Object.assign(f.app.invite, { token: 'fixture', tokenRow: { role: 'staff', email: 'staff@example.invalid' } });
  Object.assign(f.app.invite.form, { fullName: 'Sample', ...credentials('short') });
  return f;
}

test('new invitations validate first, send no failed sign-in and await email confirmation', async () => {
  const { app, calls } = invitation();
  await app.acceptInvite();
  assert.match(app.invite.submitError, /8 characters/);
  assert.deepEqual(calls, []);
  Object.assign(app.invite.form, credentials(passphrase));
  await app.acceptInvite();
  assert.deepEqual(calls, ['signUp']);
  assert.match(app.invite.submitError, /Check your email/);
  assert.equal(app.invite.form.password, '');
});

test('existing invitation accepts a short legacy password and never signs up after failed or limited sign-in', async () => {
  const { app, auth, calls } = invitation();
  app.invite.existingAccount = true;
  app.invite.form.confirmPassword = '';
  await app.acceptInvite();
  assert.deepEqual(calls, ['signIn', 'accept_profile_invitation']);
  calls.length = 0;
  for (const error of [{ code: 'invalid_credentials' }, { status: 429 }]) {
    app.invite.form.password = 'short';
    auth.signInWithPassword = async () => ({ error });
    await app.acceptInvite();
    assert.match(app.invite.submitError, error.status ? /Too many requests/ : /Could not sign in/);
    assert.deepEqual(calls, []);
    assert.equal(app.invite.form.password, '');
  }
});

test('password changes reject missing, short, mismatched or unchanged inputs before the provider', async () => {
  const { app, calls } = fixture();
  for (const fields of [
    { currentPassword: '', ...credentials(passphrase) },
    { currentPassword: 'old', ...credentials('shorter') },
    { currentPassword: 'old', password: passphrase, confirmPassword: passphrase.trim() },
    { currentPassword: passphrase, ...credentials(passphrase) }
  ]) {
    Object.assign(app.settings.passwordForm, fields);
    await app.changePassword();
    assert.ok(app.settings.passwordFeedback.error);
    assert.equal(app.settings.passwordFeedback.message, '');
    assert.equal(app.settings.savingPassword, false);
  }
  assert.deepEqual(calls, []);
});

test('password update makes one request with current_password and the exact passphrase, and clears the form', async () => {
  const { app, auth } = fixture();
  Object.assign(app.settings.passwordForm, { currentPassword: 'old', ...credentials(passphrase) });
  let updates = 0;
  auth.updateUser = async input => {
    updates++;
    assert.deepEqual({ ...input }, { current_password: 'old', password: passphrase });
    return { data: { user: { id: 'fixture' } } };
  };
  await Promise.all([app.changePassword(), app.changePassword()]);
  assert.equal(updates, 1);
  assert.equal(app.settings.passwordFeedback.message, 'Password updated.');
  assert.equal(app.settings.savingPassword, false);
  assert.ok(Object.values(app.settings.passwordForm).every(v => v === ''));
});

test('provider denials, missing user and network failure never report a successful change or echo raw errors', async () => {
  const { app, auth } = fixture();
  for (const result of [
    { error: { code: 'invalid_credentials', message: 'untrusted' } },
    { error: { status: 429 } },
    { data: { user: null } },
    null
  ]) {
    Object.assign(app.settings.passwordForm, { currentPassword: 'old', ...credentials(passphrase) });
    auth.updateUser = async () => {
      if (!result) throw new Error('untrusted');
      return result;
    };
    await app.changePassword();
    assert.ok(app.settings.passwordFeedback.error);
    assert.doesNotMatch(app.settings.passwordFeedback.error, /untrusted/);
    assert.equal(app.settings.passwordFeedback.message, '');
    assert.equal(app.settings.savingPassword, false);
    assert.ok(Object.values(app.settings.passwordForm).every(v => v === ''));
  }
});

test('client alerts and account controls have Malay and Chinese translations', () => {
  const window = {};
  vm.runInNewContext(read('i18n.js'), {
    window, document: { readyState: 'loading', addEventListener() {} },
    localStorage: { getItem: () => null }
  });
  for (const lang of ['ms', 'zh']) {
    for (const message of [
      'Current password', 'Use at least 8 characters for your new password.',
      'Too many sign-in attempts. Please wait a minute and try again.',
      'I already have a Mushavo Homes account', 'Manage sessions', 'Confirm your identity',
      'Signed-in devices', 'This device', 'Last active', 'Sign out other devices'
    ]) {
      assert.notEqual(window.MushavoI18n.t(message, lang), message);
    }
  }
});

test('notification draft contains instructions and no login URL, tracking resource or credential template variable', () => {
  const template = read('supabase/templates/password_changed_notification.html');
  assert.match(template, /Your password changed/);
  assert.match(template, /Contact Support/);
  assert.doesNotMatch(template, /\{\{|\b(src|href|action)\s*=|<(?:form|input|script|img)\b/i);
});

test('automatic reconnect preserves a password result and input, while reopening settings clears both', () => {
  const { app } = fixture();
  app.currentPage = 'tenant-settings';
  app.realtimeRefreshInProgress = true;
  app.settings.passwordFeedback.error = 'Sample denial';
  app.settings.passwordForm.password = 'fixture';
  app.loadSettingsData();
  assert.equal(app.settings.passwordFeedback.error, 'Sample denial');
  assert.equal(app.settings.passwordForm.password, 'fixture');
  app.realtimeRefreshInProgress = false;
  app.loadSettingsData();
  assert.equal(app.settings.passwordFeedback.error, '');
  assert.equal(app.settings.passwordForm.password, '');
});

for (const [role, shell, source, destination, loader] of [
  ['landlord', 'app', 'dashboard', 'settings', 'loadDashboardData'],
  ['tenant', 'tenant', 'tenant-home', 'tenant-settings', 'loadTenantData']
]) {
  test(role + ' settings edits survive a late response from the previous page', async () => {
    const { app } = fixture();
    const pending = Promise.withResolvers();
    app.currentShell = shell;
    app.currentPage = source;
    app.profile = { role, full_name: 'Fixture Owner' };
    app[loader] = () => pending.promise;
    app.loadTenantSettingsLandlords = () => {};
    const previous = app.refreshCurrentPage();

    app.currentPage = destination;
    await app.refreshCurrentPage();
    assert.equal(app.settings.profileForm.fullName, 'Fixture Owner');
    app.settings.profileForm.fullName = 'Unsaved draft';
    app.settings.passwordForm.currentPassword = 'fixture';
    pending.resolve();
    await previous;
    assert.equal(app.settings.profileForm.fullName, 'Unsaved draft');
    assert.equal(app.settings.passwordForm.currentPassword, 'fixture');
  });
}
