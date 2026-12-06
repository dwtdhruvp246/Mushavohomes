const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const code = fs.readFileSync(path.join(__dirname, '../sw.js'), 'utf8');
const origin = 'https://homes.example';
function setup(windows = []) {
  const handlers = {}, displayed = [], opened = [];
  const self = { location: { origin }, addEventListener: (key, cb) => handlers[key] = cb,
    registration: { showNotification: async (...args) => displayed.push(args) },
    clients: { matchAll: async () => windows, openWindow: async url => opened.push(url) } };
  vm.runInNewContext(code, { self, URL });
  return { displayed, opened, async dispatch(type, props) {
    let completion;
    handlers[type]({ ...props, waitUntil: p => completion = p });
    assert.ok(completion);
    await completion;
  } };
}
test('push shows generic content and deduplicates the same notification ID', async () => {
  const f = setup(), id = '12345678-1234-1234-1234-123456789abc';
  await f.dispatch('push', { data: { json: () => ({ notification_id: id, body: 'Private rent balance' }) } });
  assert.equal(f.displayed[0][0], 'Mushavo Homes');
  assert.equal(f.displayed[0][1].body, 'You have a new notification.');
  assert.equal(f.displayed[0][1].tag, 'mushavo-' + id);
});
test('missing or malformed content still shows an unobtrusive generic notification', async () => {
  const f = setup();
  for (const data of [null, { json: () => { throw Error(); } }, { json: () => ({notification_id: '../x'}) }]) {
    await f.dispatch('push', { data });
  }
  assert.equal(f.displayed.length, 3);
  assert.ok(f.displayed.every(([, options]) => !options.tag));
});
test('tap opens only the signed-in client entry, never a payload URL', async () => {
  const f = setup([{ url: origin + '/', focus: () => assert.fail() }]);
  let closed = false;
  await f.dispatch('notificationclick', { notification: { close: () => closed = true, data: {url:'https://example.org'} } });
  assert.ok(closed);
  assert.deepEqual(f.opened, [origin + '/client?source=pwa']);
});
test('tap focuses an existing client and recovers if that window closes', async () => {
  let count = 0;
  const f = setup([{ url: origin + '/client.html', focus: async () => { if (count++) throw Error(); } }]);
  for (let i=0; i<2; i++) await f.dispatch('notificationclick', {notification:{close(){}}});
  assert.equal(count, 2);
  assert.deepEqual(f.opened, [origin + '/client?source=pwa']);
});
