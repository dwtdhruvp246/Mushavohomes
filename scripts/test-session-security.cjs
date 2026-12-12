// Isolated clock, browser storage and auth events. No Supabase requests.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const vm = require('node:vm');
const source = require('node:fs').readFileSync(require.resolve('../session-security.js'), 'utf8');

function fixture(role = 'super_admin') {
  const minute = 60_000;
  let now = 1_900_000_000_000;
  const calls = [], timers = new Map();
  function events() {
    const handlers = new Map();
    return {
      addEventListener: (name, listener) => handlers.set(name, listener),
      fire: (name, event = {}) => handlers.get(name)(event)
    };
  }
  function storage() {
    const values = new Map();
    return {
      getItem: key => values.get(key) ?? null,
      setItem: (key, value) => values.set(key, value),
      removeItem: key => values.delete(key)
    };
  }
  const localStorage = storage(), sessionStorage = storage();
  const window = {
    ...events(),
    location: { pathname: '/client', replace: path => calls.push(path), reload: () => calls.push('reload') },
    alert: () => calls.push('error')
  };
  const document = {
    ...events(), createElement: () => ({}), hidden: false,
    body: { replaceChildren: () => calls.push('clear private DOM') }
  };
  const user = { id: 'test-account' };
  const model = {
    currentShell: role, user,
    checkServerAccountAccess: async () => calls.push('account check'),
    withTimeout: async promise => promise,
    writeScopedState: (key, value) => calls.push(key + '=' + value),
    resetSessionState() { this.user = null; calls.push('reset'); }
  };
  const auth = {
    onAuthStateChange(fn) { this.emit = fn; },
    signOut: async ({scope}) => { calls.push(scope); return {}; }
  };
  const db = { auth, rpc: async name => { calls.push(name); return {data:true}; } };
  const clock = {
    Date: { now: () => now },
    setTimeout(fn, ms) { timers.set(fn, now + ms); return fn; },
    clearTimeout: fn => timers.delete(fn),
    setInterval(fn, ms) { assert.equal(ms, 30_000); clock.poll = fn; },
    clearInterval() { clock.poll = null; }
  };
  vm.runInNewContext(source, { ...clock, URL, localStorage, sessionStorage, window, document });
  const security = window.MushavoSessionSecurity;
  security.init(model, db, 'https://fixture.invalid', 'test');
  security.startAdminTimer();
  return { calls, db, model, window, document, localStorage, sessionStorage, security, clock,
    advance(minutes) { now += minutes * minute; return now; },
    runDue() { for (const [fn, at] of [...timers]) if (at <= now) fn(); }
  };
}

test('trusted admin gestures update the server at most once per minute, never on polling or hidden inputs', async () => {
  const h = fixture();
  await h.clock.poll();
  h.document.fire('keydown', {isTrusted:false});
  h.document.hidden = true;
  h.document.fire('pointerdown', {isTrusted:true});
  h.document.hidden = false;
  h.document.fire('keydown', {isTrusted:true});
  h.document.fire('wheel', {isTrusted:true});
  h.advance(1);
  h.document.fire('touchstart', {isTrusted:true});
  assert.deepEqual(h.calls, ['account check', 'record_admin_activity', 'record_admin_activity']);
});

test('backgrounded admin expires at the deadline, before the next interaction can extend it', async () => {
  for (const delayedTimer of [true, false]) {
    const h = fixture();
    h.document.hidden = true;
    h.advance(15);
    if (delayedTimer) {
      h.document.hidden = false;
      h.document.fire('keydown', {isTrusted:true});
    } else h.runDue();
    assert.equal(h.model.user, null);
    assert.deepEqual(h.calls, ['management_landlord_id=null', 'reset', 'clear private DOM', 'local']);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(h.calls.at(-1), '/client');
    assert.match(h.sessionStorage.getItem('mushavo_session_notice'), /inactivity/);
  }
});

test('activity from a sibling tab postpones the local timer but future timestamps are ignored', () => {
  const h = fixture();
  h.localStorage.setItem('mushavo_admin_activity', String(h.advance(14)));
  h.advance(1);
  h.runDue();
  assert.deepEqual(h.calls, []);
  h.localStorage.setItem('mushavo_admin_activity', '9999999999999');
  h.advance(14);
  h.runDue();
  assert.ok(h.calls.includes('local'));
});

test('all signed-in shells recheck on focus and while open but non-admin users do not hit the admin timeout', async () => {
  for (const role of ['app', 'tenant', 'suspended', 'tenant-setup']) {
    const h = fixture(role);
    h.advance(30);
    h.runDue();
    await h.window.fire('focus');
    await h.clock.poll();
    h.document.fire('keydown', {isTrusted:true});
    assert.deepEqual(h.calls, ['account check', 'account check']);
  }
});

test('sign-out, cross-tab storage removal and identity change clear state once, without ending a replacement session', () => {
  for (const signal of ['SIGNED_OUT', 'storage', 'SIGNED_IN']) {
    const h = fixture('tenant');
    h.db.auth.emit('TOKEN_REFRESHED', {user:{id:h.model.user.id}});
    assert.deepEqual(h.calls, []);
    if (signal === 'storage') h.window.fire('storage', {key:'sb-fixture-auth-token', newValue:null});
    else h.db.auth.emit(signal, signal === 'SIGNED_OUT' ? null : {user:{id:'new-account'}});
    h.db.auth.emit('SIGNED_OUT', null);
    assert.deepEqual(h.calls, ['management_landlord_id=null', 'reset', 'clear private DOM', '/client']);
  }
});

test('back/forward cache never restores a previously rendered private screen', () => {
  const h = fixture('tenant');
  h.window.fire('pagehide', {persisted:true});
  assert.equal(h.document.body.hidden, true);
  h.window.fire('pageshow', {persisted:true});
  assert.deepEqual(h.calls, ['reload']);
});

test('network failure on local logout removes this account from browser storage and reports unconfirmed revocation', async () => {
  const h = fixture('app');
  const key = 'sb-fixture-auth-token';
  h.localStorage.setItem(key, JSON.stringify({user:h.model.user}));
  h.db.auth.signOut = async () => ({error:new Error('offline')});
  await h.security.logout();
  assert.equal(h.localStorage.getItem(key), null);
  assert.match(h.sessionStorage.getItem('mushavo_session_notice'), /could not confirm/);
});

test('recent sign-in is server checked on each action and fails closed on concurrency, identity change, error or expiry', async () => {
  const h = fixture();
  const pending = h.security.confirmRecentSignIn();
  assert.equal(await h.security.confirmRecentSignIn(), false);
  assert.equal(await pending, true);
  const changed = h.security.confirmRecentSignIn();
  h.model.user = {id:'another'};
  assert.equal(await changed, false);
  h.db.rpc = async () => ({error:{code:'not_available'}});
  assert.equal(await h.security.confirmRecentSignIn(), false);
  assert.equal(h.calls.at(-1), 'error');
  h.db.rpc = async () => ({status:401, error:{code:'PT401'}});
  assert.equal(await h.security.confirmRecentSignIn(), false);
  assert.ok(h.calls.includes('local'));
});
