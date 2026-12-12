// Run after npm run build. Set MUSHAVO_TEST_ENGINE=firefox or webkit to repeat on those engines.
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { test, before, after } = require('node:test');
const engine = process.env.MUSHAVO_TEST_ENGINE || 'chromium';
const root = path.resolve(__dirname, '..');
const first = path.resolve(process.env.MUSHAVO_TEST_SITE || path.join(root, 'dist'));
const sandbox = fs.mkdtempSync(path.join(os.tmpdir(), 'mushavo-updates-'));
const second = path.join(sandbox, 'dist');
const read = (dir, file) => fs.readFileSync(path.join(dir, file), 'utf8');
const version = dir => JSON.parse(read(dir, 'version.json')).version;
const type = {'.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.png': 'image/png',
  '.json': 'application/json', '.woff2': 'font/woff2', '.webmanifest': 'application/manifest+json'};
const card = '#mushavo-update';
const refresh = page => page.getByRole('button', { name: 'Refresh page', exact: true });
const loaded = page => page.locator('meta[name="mushavo-build"]').getAttribute('content');
let browser;

before(async () => {
  // Re-run the real packager in isolation, including a changed, aggressively cached script.
  for (const file of ['scripts/build-static.cjs', 'scripts/release-pages.cjs', 'scripts/public-files.json',
    '_headers', ...require('../scripts/public-files.json')]) {
    const dest = path.join(sandbox, file);
    fs.mkdirSync(path.dirname(dest), {recursive: true});
    fs.copyFileSync(path.join(root, file), dest);
  }
  fs.appendFileSync(path.join(sandbox, 'pwa-register.js'), '\ndocument.documentElement.dataset.release = "second";\n');
  execFileSync(process.execPath, ['scripts/build-static.cjs'], {cwd: sandbox});
  browser = await require('playwright')[engine].launch(engine === 'chromium' ? {
    executablePath: process.env.MUSHAVO_TEST_CHROMIUM || undefined,
    args: ['--disable-background-networking', '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']
  } : {});
});

after(async () => {
  await browser?.close();
  fs.rmSync(sandbox, {recursive: true, force: true});
});

async function fixture(t, options = {}) {
  const site = {root: first, requests: [], errors: []};
  const siteHeaders = require('../scripts/test-support/site-headers.cjs');
  const headers = new Map([first, second].map(dir => [dir, siteHeaders(dir)]));
  const server = http.createServer((req, res) => {
    const { pathname } = new URL(req.url, 'http://localhost');
    if (pathname === '/version.json') {
      site.requests.push({time: Date.now(), headers: req.headers});
      if (site.fail) return site.fail(req, res);
    }
    const dir = site.stalePage && pathname === '/contact' ? first : site.root;
    for (const [name, value] of Object.entries(headers.get(dir))) res.setHeader(name, value);
    let file = path.join(dir, pathname === '/' ? 'index.html' : pathname);
    if (!path.extname(file)) file += '.html';
    if (!file.startsWith(dir + path.sep) || !fs.existsSync(file)) return res.writeHead(404).end();
    res.setHeader('Content-Type', type[path.extname(file)] || 'text/plain');
    res.setHeader('Cache-Control', /\.(css|js)$/.test(file) && pathname !== '/sw.js' ? 'public,max-age=86400' : 'no-store');
    res.end(fs.readFileSync(file));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  site.origin = 'http://127.0.0.1:' + server.address().port;
  site.context = await browser.newContext(options);
  site.context.on('page', page => page.on('pageerror', error => site.errors.push(error.message)));
  site.open = async route => {
    const page = await site.context.newPage();
    page.setDefaultTimeout(10000);
    const check = page.waitForResponse(site.origin + '/version.json');
    await page.goto(site.origin + route);
    await check;
    return page;
  };
  t.after(async () => {
    await site.context.close();
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    assert.deepEqual(site.errors, []);
  });
  return site;
}

test('each static build stamps every entry point, worker, asset URL and uncached published marker', () => {
  assert.notEqual(version(first), version(second));
  for (const dir of [first, second]) {
    const headers = read(dir, '_headers');
    assert.match(headers, /\/version.json\n  Cache-Control: no-store/);
    assert.ok(read(dir, 'sw.js').includes("const BUILD_VERSION = '" + version(dir) + "'"));
    for (const page of fs.readdirSync(dir).filter(file => file.endsWith('.html'))) {
      const html = read(dir, page);
      assert.ok(html.includes('<meta name="mushavo-build" content="' + version(dir) + '">'), page);
      assert.ok(headers.includes('/' + page + '\n  Cache-Control: no-store'), page);
      if (page === 'offline.html') assert.ok(html.includes(read(dir, 'update-notice.js')));
      else assert.equal((html.match(/src="\/update-notice.js\?v=/g) || []).length, 1, page);
      assert.doesNotMatch(html, /(?:src|href)="[^"]+\.(js|css)"/);
    }
  }
});

test('an open tab polls after 15 seconds, then only the consenting tab reloads and activates the new PWA shell', async t => {
  const site = await fixture(t, {viewport: {width: 1366, height: 850}});
  const address = '/?source=pwa#home';
  const page = await site.open(address);
  await page.waitForFunction(() => Boolean(navigator.serviceWorker.controller));
  assert.equal(await page.locator(card).count(), 0);
  await page.evaluate(() => {
    localStorage.setItem('preference', 'kept');
    sessionStorage.setItem('workspace', 'kept');
  });
  const other = await site.open('/about');
  await other.waitForFunction(() => Boolean(navigator.serviceWorker.controller));
  await page.bringToFront();
  await page.evaluate(() => caches.open('mushavo-pwa-unrelated').then(() => true));
  site.root = second;
  await refresh(page).waitFor({timeout: 22000});
  const delay = site.requests.find(request => request.time - site.requests[0].time > 5000).time - site.requests[0].time;
  t.diagnostic('First poll after ' + delay + ' ms');
  assert.ok(delay >= 14000 && delay < 22000);
  assert.equal(await loaded(page), version(first));
  const notice = page.locator(card);
  assert.equal(await notice.locator('h2').textContent(), 'A new version is ready');
  assert.equal(await notice.locator('p').first().innerText(), 'Refresh the page to use the latest version. This notice will remain until you refresh.');
  assert.equal(await notice.locator('button').count(), 1);
  const box = await notice.boundingBox();
  assert.ok(box.x > 900 && box.y + box.height <= 850);
  assert.ok(site.requests.every(request => !request.headers.referer && !request.headers.cookie));

  // A tab that was hidden checks again as it comes back into view.
  await other.bringToFront();
  await other.evaluate(() => window.dispatchEvent(new Event('online')));
  await refresh(other).waitFor();
  await page.bringToFront();
  await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  assert.equal(await notice.count(), 1);
  await Promise.all([page.waitForEvent('load'), refresh(page).click()]);
  assert.equal(await page.locator('html').getAttribute('data-release'), 'second');
  assert.equal(await loaded(page), version(second));
  assert.equal(page.url(), site.origin + address);
  assert.equal(await notice.count(), 0);
  assert.deepEqual(await page.evaluate(() => [localStorage.preference, sessionStorage.workspace]), ['kept', 'kept']);
  const caches = await page.evaluate(() => window.caches.keys());
  assert.ok(caches.includes('mushavo-pwa-unrelated'));
  assert.deepEqual(caches.filter(k => k.startsWith('mushavo-pwa-shell-')), ['mushavo-pwa-shell-' + version(second)]);
  assert.equal(await loaded(other), version(first));
  assert.equal(await other.locator(card).count(), 1);
  await other.bringToFront();
  await Promise.all([other.waitForEvent('load'), refresh(other).click()]);
  assert.equal(await other.locator('html').getAttribute('data-release'), 'second');
  assert.equal(await other.locator(card).count(), 0);
});

test('failed probes are silent, hidden/offline tabs pause, and a mobile page without a worker can recover', async t => {
  const site = await fixture(t, {viewport: {width: 375, height: 667}, colorScheme: 'dark', serviceWorkers: 'block'});
  const page = await site.open('/privacy?source=test#contact');
  const signal = async () => {
    const response = page.waitForResponse(site.origin + '/version.json');
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await (await response).finished();
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => resolve())));
  };
  for (const [status, body] of [[503, read(second, 'version.json')], [200, 'unavailable'], [200, '{"version":"unknown"}']]) {
    site.fail = (_, res) => res.writeHead(status, {'Content-Type': 'application/json'}).end(body);
    await signal();
    assert.equal(await page.locator(card).count(), 0);
  }
  const count = site.requests.length;
  site.root = second;
  site.fail = null;
  await page.evaluate(() => {
    Object.defineProperty(document, 'hidden', {value: true, configurable: true});
    document.dispatchEvent(new Event('visibilitychange'));
    window.dispatchEvent(new Event('online'));
    delete document.hidden;
    Object.defineProperty(navigator, 'onLine', {value: false, configurable: true});
    window.dispatchEvent(new Event('offline'));
    document.dispatchEvent(new Event('visibilitychange'));
  });
  assert.equal(site.requests.length, count);
  await page.evaluate(() => {
    delete navigator.onLine;
    document.dispatchEvent(new Event('visibilitychange'));
  });
  await refresh(page).waitFor();
  assert.equal(site.requests.length, count + 1);
  const notice = page.locator(card);
  for (const [width, height] of [[375, 667], [768, 1024], [320, 568]]) {
    await page.setViewportSize({width, height});
    const box = await notice.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width && box.y + box.height <= height);
    assert.ok(width > 640 || box.width >= width - 32);
    assert.ok(await refresh(page).evaluate(el => el.getBoundingClientRect().bottom <= innerHeight));
  }
  site.fail = req => req.socket.destroy();
  await refresh(page).click();
  await notice.getByText(/Could not load/).waitFor();
  assert.equal(await loaded(page), version(first));
  site.fail = null;
  await refresh(page).click();
  await page.waitForFunction(id => document.querySelector('meta[name="mushavo-build"]').content === id, version(second));
  assert.equal(page.url(), site.origin + '/privacy?source=test#contact');
  assert.equal(await notice.count(), 0);
});

test('a stale page detects the release on load, keeps late edits, and never retries a reload by itself', async t => {
  const site = await fixture(t, {serviceWorkers: 'block'});
  site.root = second;
  site.stalePage = true;
  const page = await site.open('/contact');
  await refresh(page).waitFor();
  const name = page.locator('[name="fullName"]');
  const pending = Promise.withResolvers();
  site.fail = (_, res) => pending.promise.then(() => res.writeHead(200, {'Content-Type': 'application/json'}).end(read(second, 'version.json')));
  await refresh(page).click();
  await name.fill('Edited during the check');
  pending.resolve();
  await page.getByText(/Your work changed/).waitFor();
  assert.equal(await name.inputValue(), 'Edited during the check');
  site.fail = null;
  let reloads = 0;
  page.on('framenavigated', frame => { if (frame === page.mainFrame()) reloads++; });
  page.on('dialog', dialog => dialog.accept());
  await Promise.all([page.waitForEvent('load'), refresh(page).click()]);
  await refresh(page).waitFor();
  assert.equal(await loaded(page), version(first));
  assert.equal(await page.locator(card).count(), 1);
  assert.equal(reloads, 1);
  site.stalePage = false;
  await refresh(page).click();
  await page.waitForFunction(id => document.querySelector('meta[name="mushavo-build"]').content === id, version(second));
  assert.equal(reloads, 2);
  assert.equal(await page.locator(card).count(), 0);
});

test('two simultaneous refresh requests can share a waiting worker without a second click', async t => {
  const site = await fixture(t);
  const one = await site.open('/');
  await one.waitForFunction(() => Boolean(navigator.serviceWorker.controller));
  const two = await site.open('/about');
  const pages = [one, two];
  site.root = second;
  for (const page of pages) {
    await page.bringToFront();
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await refresh(page).waitFor();
  }
  await one.evaluate(async () => (await navigator.serviceWorker.ready).update().then(() => true));
  await one.waitForFunction(async () => Boolean((await navigator.serviceWorker.ready).waiting));
  await Promise.all(pages.map(page => Promise.all([
    page.waitForEvent('load'),
    refresh(page).evaluate(button => button.click())
  ])));
  for (const page of pages) {
    assert.equal(await page.locator('html').getAttribute('data-release'), 'second');
    assert.equal(await loaded(page), version(second));
    assert.equal(await page.locator(card).count(), 0);
  }
});

test('returning to a tab immediately replaces a stalled version check', async t => {
  const site = await fixture(t, {serviceWorkers: 'block'});
  const page = await site.open('/terms');
  const started = Promise.withResolvers();
  site.fail = () => started.resolve();
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await started.promise;
  site.fail = null;
  site.root = second;
  await page.evaluate(() => {
    Object.defineProperty(document, 'hidden', {value: true, configurable: true});
    document.dispatchEvent(new Event('visibilitychange'));
    delete document.hidden;
    document.dispatchEvent(new Event('visibilitychange'));
  });
  await refresh(page).waitFor({timeout: 4000});
  assert.equal(site.requests.length, 3);
  assert.equal(await page.locator(card).count(), 1);
});

test('the installed offline fallback checks on reconnect and returns to the requested URL', async t => {
  const site = await fixture(t);
  const page = await site.open('/');
  await page.waitForFunction(() => Boolean(navigator.serviceWorker.controller));
  await site.context.setOffline(true);
  await page.goto(site.origin + '/about#team');
  await page.getByRole('heading', {name: /offline/i}).waitFor();
  assert.equal(await page.locator(card).count(), 0);
  site.root = second;
  await site.context.setOffline(false);
  // Chromium can report onLine=true on a worker-served navigation even with
  // transport disabled. Deliver the reconnect signal after restoring transport.
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await refresh(page).waitFor({timeout: 4000});
  await Promise.all([page.waitForEvent('load'), refresh(page).click()]);
  assert.equal(page.url(), site.origin + '/about#team');
  assert.equal(await loaded(page), version(second));
  assert.equal(await page.locator(card).count(), 0);
  assert.equal(await page.getByRole('heading', {name: /offline/i}).count(), 0);
});
