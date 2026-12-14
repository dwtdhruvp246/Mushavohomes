// Use the built client and real Supabase browser library, with all HTTP and socket traffic intercepted.
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const engine = process.env.MUSHAVO_TEST_ENGINE || 'chromium';

const root = path.resolve(process.env.MUSHAVO_TEST_SITE || path.join(__dirname, '..', 'dist'));
const siteHeaders = require('../scripts/test-support/site-headers.cjs')(root);
const client = fs.readFileSync(path.join(root, 'client.html'), 'utf8');
const initial = JSON.parse(fs.readFileSync(path.join(root, 'version.json'), 'utf8')).version;
const site = 'https://mushavo.test';
const address = site + '/client?source=bookmark#workspace';
const api = new URL(client.match(/SUPABASE_URL\s*=\s*['"]([^'"]+)['"]/)[1]);
const key = 'sb-' + api.hostname.split('.')[0] + '-auth-token';
const busyMessage = 'Please wait for the current action to finish, then try again.';

async function dashboard(t, role, afterReload = {}) {
  const user = {id: randomUUID(), email: 'owner@example.invalid', aud: 'authenticated', user_metadata: {}};
  const country = randomUUID();
  const now = Math.floor(Date.now() / 1000);
  const part = data => Buffer.from(JSON.stringify(data)).toString('base64url');
  const claims = {sub: user.id, role: 'authenticated', aud: user.aud, session_id: randomUUID(),
    iat: now, exp: now + 3600, amr: [{method: 'password', timestamp: now}]};
  const session = {
    user, access_token: [part({alg: 'HS256', typ: 'JWT'}), part(claims), 'Zml4dHVyZQ'].join('.'),
    refresh_token: 'fixture-' + randomUUID(), token_type: 'bearer', expires_in: 3600, expires_at: claims.exp
  };
  const browser = await require('playwright')[engine].launch(engine === 'chromium' ? {
    executablePath: process.env.MUSHAVO_TEST_CHROMIUM || undefined,
    args: ['--host-resolver-rules=MAP * ~NOTFOUND', '--disable-background-networking', '--disable-gpu', '--no-zygote']
  } : {});
  t.after(() => browser.close());
  // Seed the session once. An init script that writes on every load would mask a lost session.
  const page = await browser.newPage({
    viewport: {width: 1366, height: 900}, serviceWorkers: 'block',
    storageState: {cookies: [], origins: [{origin: site, localStorage: [{name: key, value: JSON.stringify(session)}]}]}
  });
  page.setDefaultTimeout(7500);
  const errors = [], navigations = [], calls = [];
  page.on('pageerror', error => errors.push(error.message));
  // Keep the mock channel idle. Closing it triggers the app's unrelated
  // 700 ms realtime recovery, which repopulates the profile form.
  await page.routeWebSocket('**/*', () => {});
  let version = initial;
  const release = Promise.withResolvers();
  const quote = {id: randomUUID(), kind: 'quote', terms_version: 'ZW-monthly-2026-12-11',
    plan: 'growth', period_start: '2099-01-01', period_end: '2099-01-31', recurring_amount: 10, currency: 'USD'};
  const billingWrites = [];
  t.after(() => release.resolve());
  await page.route('**/*', async route => {
    const request = route.request();
    const {origin, pathname} = new URL(request.url());
    if (origin === site) {
      if (pathname === '/version.json') return route.fulfill({headers: siteHeaders, json: {version}});
      if (pathname === '/client') {
        if (request.isNavigationRequest()) navigations.push(version);
        return route.fulfill({headers: siteHeaders, contentType: 'text/html', body: client.replaceAll(initial, version)});
      }
      const file = path.join(root, pathname);
      if (file.startsWith(root + path.sep) && fs.existsSync(file)) return route.fulfill({headers: siteHeaders, path: file});
      errors.push(pathname);
      return route.fulfill({status: 404});
    }
    if (origin !== api.origin || (!pathname.startsWith('/rest/v1/') && pathname !== '/auth/v1/logout')) {
      errors.push(pathname);
      return route.abort();
    }
    const headers = {'access-control-allow-origin': site, 'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,HEAD,PATCH,OPTIONS'};
    if (request.method() === 'OPTIONS') return route.fulfill({status: 204, headers});
    calls.push(pathname);
    if (pathname === '/auth/v1/logout') return route.fulfill({status: 204, headers});
    if (pathname === '/rest/v1/profiles' && request.method() === 'PATCH') {
      await release.promise;
      return route.fulfill({status: 400, headers, json: {message: 'Fixture save failed'}});
    }
    let json = [];
    const changes = navigations.length > 1 ? afterReload : {};
    if (pathname.endsWith('/billing_activate_due_access')) json = null;
    if (pathname.endsWith('/my_account_access_state')) json = changes.access || 'active';
    if (pathname.endsWith('/has_recent_sign_in') || pathname.endsWith('/record_admin_activity')) json = true;
    if (pathname.endsWith('/billing_my_overview')) json = {quotes: [quote]};
    if (pathname.endsWith('/billing_accept_quote')) {
      billingWrites.push(request.postDataJSON());
      await release.promise;
      quote.accepted_at = new Date().toISOString();
      json = null;
    }
    if (pathname === '/rest/v1/profiles' && new URL(request.url()).searchParams.has('id')) {
      if (request.headers().authorization !== 'Bearer ' + session.access_token) errors.push('Missing session');
      json = [{id: user.id, role: changes.role || role, country_id: country, email: user.email, full_name: 'Fixture Owner'}];
    }
    if (pathname === '/rest/v1/landlord_subscriptions') json = [{status: 'active', subscription_plan: 'free'}];
    if (pathname === '/rest/v1/notifications' && request.method() === 'GET') {
      json = [{id: randomUUID(), profile_id: user.id, type: role === 'tenant' ? 'tenant_link_request' : 'maintenance_update',
        message: 'Fixture account alert', related_id: randomUUID(), created_at: new Date().toISOString(), is_read: true}];
    }
    return route.fulfill({headers, json});
  });
  await page.goto(address);
  const refresh = page.getByRole('button', {name: 'Refresh page', exact: true});
  async function publish() {
    assert.equal(await refresh.count(), 0);
    version = randomUUID();
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await refresh.waitFor();
  }
  async function verifyReload(destination) {
    await page.locator('meta[name="mushavo-build"][content="' + version + '"]').waitFor({state: 'attached'});
    await destination.waitFor();
    assert.equal(page.url(), address);
    assert.equal(await page.evaluate(() => sessionStorage.getItem('mushavo-update-page')), null);
    assert.equal(await page.evaluate(k => JSON.parse(localStorage.getItem(k))?.refresh_token, key), session.refresh_token);
    assert.deepEqual(navigations, [initial, version]);
    assert.equal(await refresh.count(), 0);
    assert.deepEqual(errors, []);
  }
  return {page, publish, refresh, verifyReload, release, quote, billingWrites, calls, navigations, errors};
}

for (const role of ['landlord', 'tenant']) {
  test(role + ' can read account alerts before and after a refresh without a device permission panel', async t => {
    const {page, publish, refresh, verifyReload} = await dashboard(t, role);
    await page.locator('button[aria-label="Notifications"]:visible').click();
    const alert = page.getByText('Fixture account alert', {exact: true});
    await alert.waitFor();
    const panel = page.locator('[data-mushavo-notification-permission], [data-mushavo-enable-notifications]');
    assert.equal(await panel.count(), 0);
    await publish();
    await refresh.click();
    await verifyReload(alert);
    assert.equal(await panel.count(), 0);
    if (role === 'tenant') {
      for (const name of ['Accept', 'Reject']) {
        assert.ok(await page.getByRole('button', {name, exact: true}).isEnabled());
      }
    }
  });
}

test('an update waits for an active save, protects a failed draft and restores the landlord session and page', async t => {
  const {page, publish, refresh, verifyReload, release, calls} = await dashboard(t, 'landlord');
  await page.getByRole('button', {name: 'Settings', exact: true}).click();
  const name = page.getByLabel('Full name', {exact: true});
  await name.fill('Unsaved draft');
  const prompts = [];
  page.on('dialog', dialog => {
    prompts.push([dialog.type(), dialog.message()]);
    return prompts.length === 1 ? dialog.dismiss() : dialog.accept();
  });
  await Promise.all([
    page.waitForRequest(request => request.method() === 'PATCH' && new URL(request.url()).pathname === '/rest/v1/profiles'),
    page.getByRole('button', {name: 'Save Profile'}).click()
  ]);
  await publish();
  await refresh.click();
  await page.getByText(busyMessage).waitFor();
  assert.deepEqual(prompts, []);
  release.resolve();
  await page.getByText('Fixture save failed').waitFor();
  assert.ok(calls.includes('/rest/v1/rpc/has_recent_sign_in'));
  await Promise.all([page.waitForEvent('dialog'), refresh.click()]);
  assert.equal(prompts.length, 1);
  assert.equal(prompts[0][0], 'confirm');
  assert.match(prompts[0][1], /unsaved/i);
  assert.equal(await name.inputValue(), 'Unsaved draft');
  assert.equal(await refresh.count(), 1);
  await refresh.click();
  await verifyReload(name);
  assert.equal(await name.inputValue(), 'Fixture Owner');
  assert.equal(prompts.length, 2);
});

async function checkBilling(t, dismissWhileSaving) {
  const {page, publish, refresh, verifyReload, release, quote, billingWrites, calls} = await dashboard(t, 'landlord');
  await page.getByRole('button', {name: 'My Account', exact: true}).first().click();
  const open = page.getByRole('button', {name: 'Monthly billing', exact: true});
  await open.click();
  const dialog = page.getByRole('dialog', {name: 'Monthly billing'});
  await dialog.locator('summary').filter({hasText: /^Quote · growth/}).click();
  await dialog.locator('summary').filter({hasText: /^Accept quote$/}).click();
  await dialog.getByRole('checkbox', {name: /I accept this amount/}).check();
  const acceptance = '/rest/v1/rpc/billing_accept_quote';
  const [request] = await Promise.all([
    page.waitForRequest(request => new URL(request.url()).pathname === acceptance && request.method() === 'POST'),
    dialog.getByRole('button', {name: 'Accept quote'}).click()
  ]);
  assert.ok(calls.includes('/rest/v1/rpc/has_recent_sign_in'));
  await dialog.getByText('Saving…').waitFor();
  await publish();
  if (dismissWhileSaving) {
    await page.keyboard.press('Escape');
    await dialog.waitFor({state: 'detached'});
  }
  await refresh.click();
  await page.getByText(busyMessage).waitFor();
  release.resolve();
  assert.equal((await request.response()).status(), 200);
  if (!dismissWhileSaving) {
    await dialog.getByText('Acceptance recorded.').waitFor();
    await dialog.getByRole('button', {name: 'Close', exact: true}).click();
    await dialog.waitFor({state: 'detached'});
  }
  page.once('dialog', prompt => prompt.accept());
  await refresh.click();
  await verifyReload(open);
  assert.deepEqual(billingWrites, [{p_quote_id: quote.id}]);
}

test('the refresh action stays accessible inside monthly billing without interrupting or replaying acceptance',
  t => checkBilling(t, false));
test('monthly quote acceptance remains protected after closing the dialog with Escape',
  t => checkBilling(t, true));

test('a super admin can refresh from an open navigation drawer and return to Landlord Management', async t => {
  const {page, publish, refresh, verifyReload, calls} = await dashboard(t, 'super_admin');
  const menu = page.getByRole('button', {name: 'Open navigation'});
  await menu.click();
  await page.getByRole('button', {name: 'Landlords', exact: true}).first().click();
  const heading = page.getByRole('heading', {name: 'Landlord Management', exact: true});
  await heading.waitFor();
  await menu.click();
  await publish();
  await refresh.click();
  await verifyReload(heading);
  assert.ok(calls.includes('/rest/v1/rpc/record_admin_activity'));
});

test('a change to admin staff on refresh cannot restore super-admin pricing', async t => {
  const {page, publish, refresh, verifyReload} = await dashboard(t, 'super_admin', {role: 'admin_staff'});
  await page.getByRole('button', {name: 'Open navigation'}).click();
  const pricing = page.getByRole('button', {name: 'Pricing', exact: true});
  await pricing.first().click();
  await page.locator('#super-admin-pricing').waitFor();
  await publish();
  await refresh.click();
  await verifyReload(page.locator('#super-admin-dashboard'));
  assert.equal(await page.locator('#super-admin-pricing').isVisible(), false);
  await page.getByRole('button', {name: 'Open navigation'}).click();
  assert.equal(await pricing.count(), 0);
});

test('a suspension on refresh blocks restoration of a private dashboard', async t => {
  const {page, publish, refresh, verifyReload} = await dashboard(t, 'landlord', {access: 'suspended'});
  await page.getByRole('button', {name: 'Settings', exact: true}).click();
  await publish();
  await refresh.click();
  await verifyReload(page.getByRole('heading', {name: 'Account suspended'}));
  assert.equal(await page.locator('#landlord-staff-shell').count(), 0);
  assert.equal(await page.getByText('Fixture Owner').count(), 0);
});

test('a revoked session on refresh ends at sign-in without exposing the saved page', async t => {
  const {page, publish, refresh, calls, navigations, errors} = await dashboard(t, 'landlord', {access: 'session_expired'});
  await page.getByRole('button', {name: 'Settings', exact: true}).click();
  await publish();
  await refresh.click();
  await page.getByRole('button', {name: 'Sign in', exact: true}).waitFor();
  assert.equal(await page.locator('#landlord-staff-shell').count(), 0);
  assert.equal(await page.evaluate(k => localStorage.getItem(k), key), null);
  assert.equal(await page.evaluate(() => sessionStorage.getItem('mushavo-update-page')), null);
  assert.equal(calls.filter(path => path === '/auth/v1/logout').length, 1);
  assert.equal(navigations.length, 3); // Original page, refresh, then the security sign-out redirect.
  assert.equal(await refresh.count(), 0);
  assert.deepEqual(errors, []);
});
