const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

const source = fs.readFileSync(path.resolve(__dirname, '../login-security.js'), 'utf8');
function fixture(blocked = false) {
  let now = 1700000000000, requests = 0;
  const saved = new Map();
  const storage = {
    getItem: k => saved.get(k),
    setItem: (k, v) => saved.set(k, v),
    removeItem: k => saved.delete(k)
  };
  const auth = {
    async signInWithPassword({password}) {
      requests += 1;
      if (password === 'throttled') return {error: {status: 429}};
      if (password === 'valid') return {data: {user: {id: 'example'}}};
      if (password === 'offline') throw new Error('private details');
      return {error: {status: 400, code: 'invalid_credentials'}};
    }
  };
  function open() {
    const window = { get localStorage() { if (blocked) throw Error(); return storage; } };
    vm.runInNewContext(source, {window, Date: {now: () => now}});
    return (password = 'invalid') => window.MushavoLogin.signIn(auth, {email: 'synthetic@example.invalid', password});
  }
  return {open, saved, advance: ms => now += ms, requests: () => requests};
}

test('login retry delay is shared across reloads with timestamps only and expires after a minute', async () => {
  const f = fixture();
  const login = f.open();
  for (let i=0; i<4; i++) assert.equal((await login()).error.status, 400);
  assert.deepEqual(Object.keys(JSON.parse([...f.saved.values()][0])), ['failures']);
  assert.equal((await login()).error.status, 429);
  assert.doesNotMatch(JSON.stringify([...f.saved]), /invalid|synthetic|email|password|token/);
  f.advance(59999);
  const other = f.open();
  assert.equal((await other('valid')).error.status, 429);
  assert.equal(f.requests(), 5);
  f.advance(1);
  assert.equal((await other('valid')).data.user.id, 'example');
  assert.equal(f.saved.size, 0);
});

test('provider delays work without local storage and duplicate submits are ignored', async () => {
  const f = fixture(true), login = f.open();
  const pending = login('throttled');
  assert.equal((await login()).error.status, 409);
  assert.equal((await pending).error.status, 429);
  assert.equal((await login()).error.status, 429);
  assert.equal(f.requests(), 1);
  f.advance(60000);
  assert.equal((await login('valid')).data.user.id, 'example');
});

test('old failures expire and network errors neither expose private details nor count as wrong passwords', async () => {
  const f = fixture(), login = f.open();
  for (let i=0; i<4; i++) await login();
  assert.doesNotMatch((await login('offline')).error.message, /private/);
  f.advance(300001);
  assert.equal((await login()).error.status, 400);
  await login('valid');
  assert.equal(f.saved.size, 0);
});
