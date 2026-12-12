// Use the built client and real Supabase browser library, with all HTTP and socket traffic intercepted.
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const engine = process.env.MUSHAVO_TEST_ENGINE || 'chromium';

const root = path.resolve(process.env.MUSHAVO_TEST_SITE || path.join(__dirname, '..', 'dist'));
const client = fs.readFileSync(path.join(root, 'client.html'), 'utf8');
const initial = JSON.parse(fs.readFileSync(path.join(root, 'version.json'), 'utf8')).version;
const site = 'https://mushavo.test';
const address = site + '/client?source=pwa#workspace';
const api = new URL(client.match(/SUPABASE_URL\s*=\s*['"]([^'"]+)['"]/)[1]);
const key = 'sb-' + api.hostname.split('.')[0] + '-auth-token';
const busyMessage = 'Please wait for the current action to finish, then try again.';

async function dashboard(t, role) {
  const user = {id: randomUUID(), email: 'owner@example.invalid', aud: 'authenticated', user_metadata: {}};
  const session = {
    user, access_token: 'fixture-access', refresh_token: 'fixture-refresh',
    token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600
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
  const errors = [], navigations = [];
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
      if (pathname === '/version.json') return route.fulfill({json: {version}});
      if (pathname === '/client') {
        if (request.isNavigationRequest()) navigations.push(version);
        return route.fulfill({contentType: 'text/html', body: client.replaceAll(initial, version)});
      }
      const file = path.join(root, pathname);
      if (file.startsWith(root + path.sep) && fs.existsSync(file)) return route.fulfill({path: file});
      return route.fulfill({status: 404});
    }
    if (origin !== api.origin || !pathname.startsWith('/rest/v1/')) {
      errors.push(pathname);
      return route.abort();
    }
    const headers = {'access-control-allow-origin': site, 'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,HEAD,PATCH,OPTIONS'};
    if (request.method() === 'OPTIONS') return route.fulfill({status: 204, headers});
    if (pathname === '/rest/v1/profiles' && request.method() === 'PATCH') {
      await release.promise;
      return route.fulfill({status: 400, headers, json: {message: 'Fixture save failed'}});
    }
    let json = [];
    if (pathname.endsWith('/my_account_access_state')) json = 'active';
    if (pathname.endsWith('/billing_my_overview')) json = {quotes: [quote]};
    if (pathname.endsWith('/billing_accept_quote')) {
      billingWrites.push(request.postDataJSON());
      await release.promise;
      quote.accepted_at = new Date().toISOString();
      json = null;
    }
    if (pathname === '/rest/v1/profiles' && new URL(request.url()).searchParams.has('id')) {
      if (request.headers().authorization !== 'Bearer ' + session.access_token) errors.push('Missing session');
      json = [{id: user.id, role, email: user.email, full_name: 'Fixture Owner'}];
    }
    if (pathname === '/rest/v1/landlord_subscriptions') json = [{status: 'active', subscription_plan: 'free'}];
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
    assert.equal(await page.evaluate(k => JSON.parse(localStorage.getItem(k))?.refresh_token, key), session.refresh_token);
    assert.deepEqual(navigations, [initial, version]);
    assert.equal(await refresh.count(), 0);
    assert.deepEqual(errors, []);
  }
  return {page, publish, refresh, verifyReload, release, quote, billingWrites};
}

test('an update waits for an active save, protects a failed draft and restores the landlord session and page', async t => {
  const {page, publish, refresh, verifyReload, release} = await dashboard(t, 'landlord');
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

test('the refresh action stays accessible inside monthly billing without interrupting or replaying acceptance', async t => {
  const {page, publish, refresh, verifyReload, release, quote, billingWrites} = await dashboard(t, 'landlord');
  await page.getByRole('button', {name: 'My Account', exact: true}).first().click();
  const open = page.getByRole('button', {name: 'Monthly billing', exact: true});
  await open.click();
  const dialog = page.getByRole('dialog', {name: 'Monthly billing'});
  await dialog.locator('summary').filter({hasText: /^Quote · growth/}).click();
  await dialog.locator('summary').filter({hasText: /^Accept quote$/}).click();
  await dialog.getByRole('checkbox', {name: /I accept this amount/}).check();
  await dialog.getByRole('button', {name: 'Accept quote'}).click();
  await dialog.getByText('Saving…').waitFor();
  await publish();
  await refresh.click();
  await page.getByText(busyMessage).waitFor();
  release.resolve();
  await dialog.getByText('Acceptance recorded.').waitFor();
  await dialog.getByRole('button', {name: 'Close', exact: true}).click();
  await dialog.waitFor({state: 'detached'});
  page.once('dialog', prompt => prompt.accept());
  await refresh.click();
  await verifyReload(open);
  assert.deepEqual(billingWrites, [{p_quote_id: quote.id}]);
});

test('a super admin can refresh from an open navigation drawer and return to Landlord Management', async t => {
  const {page, publish, refresh, verifyReload} = await dashboard(t, 'super_admin');
  const menu = page.getByRole('button', {name: 'Open navigation'});
  await menu.click();
  await page.getByRole('button', {name: 'Landlords', exact: true}).first().click();
  const heading = page.getByRole('heading', {name: 'Landlord Management', exact: true});
  await heading.waitFor();
  await menu.click();
  await publish();
  await refresh.click();
  await verifyReload(heading);
});
