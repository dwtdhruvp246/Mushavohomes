const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { test } = require('node:test');
const { chromium } = require('playwright');

const root = path.resolve(process.env.MUSHAVO_TEST_SITE || path.join(__dirname, '..', 'dist'));
const headers = require('../scripts/test-support/site-headers.cjs')(root);
const mime = {'.html':'text/html', '.js':'application/javascript', '.webmanifest':'application/manifest+json', '.png':'image/png', '.css':'text/css', '.woff2':'font/woff2'};

test('a real installed service worker returns a generic offline screen and never caches synthetic private data', async t => {
  let online = true;
  const server = http.createServer((req, res) => {
    if (!online) return req.socket.destroy();
    const url = new URL(req.url, 'http://localhost');
    for (const [name,value] of Object.entries(headers)) res.setHeader(name,value);
    res.setHeader('Cache-Control','no-store');
    if (url.pathname === '/sample-private') {
      res.setHeader('Content-Type','text/html');
      return res.end('<!doctype html><html lang="en"><title>Fixture customer record</title><h1>Synthetic private customer record</h1></html>');
    }
    let file = path.join(root,url.pathname === '/' ? 'index.html' : url.pathname);
    if (!path.extname(file)) file += '.html';
    if (!file.startsWith(root + path.sep) || !fs.existsSync(file)) {
      res.writeHead(404);
      return res.end();
    }
    res.setHeader('Content-Type',mime[path.extname(file)] || 'application/octet-stream');
    fs.createReadStream(file).pipe(res);
  });
  await new Promise((resolve,reject) => {
    server.once('error',reject);
    server.listen(0,'127.0.0.1',resolve);
  });
  t.after(() => { server.closeAllConnections(); return new Promise(resolve => server.close(resolve)); });
  const origin = 'http://127.0.0.1:' + server.address().port;
  const browser = await chromium.launch({
    executablePath:process.env.MUSHAVO_TEST_CHROMIUM || undefined,
    args:['--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1','--disable-background-networking','--disable-gpu','--no-zygote']
  });
  t.after(() => browser.close());
  const context = await browser.newContext();
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  const otherOrigins = [];
  await context.route('**/*',route => {
    const url = new URL(route.request().url());
    if (url.origin === origin) return route.continue();
    otherOrigins.push(url.origin);
    return route.abort();
  });
  await page.goto(origin + '/index.html');
  await page.waitForFunction(() => Boolean(navigator.serviceWorker.controller));
  await page.goto(origin + '/sample-private');
  await page.getByRole('heading',{name:'Synthetic private customer record'}).waitFor();
  const cachedPaths = await page.evaluate(async () => {
    const paths = [];
    for (const name of await caches.keys()) {
      const cache = await caches.open(name);
      for (const request of await cache.keys()) paths.push(new URL(request.url).pathname);
    }
    return paths.sort();
  });
  assert.ok(cachedPaths.some(p => p === '/offline' || p === '/offline.html'));
  assert.ok(cachedPaths.every(p => p === '/offline' || p === '/offline.html' || p === '/manifest.webmanifest' || p === '/mushavo-logo.png' || p.startsWith('/icons/')),JSON.stringify(cachedPaths));
  online = false;
  await context.setOffline(true);
  await page.reload();
  await page.getByRole('heading',{name:/offline/i}).waitFor();
  assert.ok(!(await page.locator('body').innerText()).includes('Synthetic private customer record'));
  online = true;
  await context.setOffline(false);
  await page.reload();
  await page.getByRole('heading',{name:'Synthetic private customer record'}).waitFor();
  assert.deepEqual(otherOrigins,[]);
});
