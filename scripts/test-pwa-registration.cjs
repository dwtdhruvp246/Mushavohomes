const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const script = fs.readFileSync(path.join(__dirname, '../pwa-register.js'), 'utf8');
function fixture(permission = 'granted') {
  const calls = [], panels = [], session = {user:{id:'A'}};
  let sub = null, stored = false, fail = false, onAuth;
  const pm = { getSubscription: async () => sub, subscribe: async options => {
    calls.push('subscribe');
    assert.equal(options.userVisibleOnly, true);
    assert.equal(options.applicationServerKey.length, 65);
    sub = { endpoint:'https://example.invalid/push', options:{applicationServerKey:options.applicationServerKey.buffer},
      toJSON: () => ({keys:{p256dh:'example-public',auth:'test-only'}}),
      unsubscribe: async () => { calls.push('unsubscribe'); sub = null; return true; } };
    return sub;
  }};
  const sw = { addEventListener(){}, getRegistration:async () => ({active:{},pushManager:pm}) };
  const Notification = {permission, async requestPermission(){calls.push('permission');return this.permission='granted';}};
  const navigator = {userAgent:'Chrome',serviceWorker:sw};
  const window = {isSecureContext:true, navigator, PushManager:{}, Notification, addEventListener(){}};
  const document = {querySelectorAll:()=>panels, dispatchEvent(){}};
  vm.runInNewContext(script, {window, navigator, document, atob, Uint8Array, Notification, setTimeout,
    clearTimeout,AbortSignal,CustomEvent:class {},});
  const api = window.MushavoPwaNotifications;
  const db = {auth:{onAuthStateChange(fn){onAuth=fn;},getSession: async()=>({data:{session}})},
    rpc(name, args) {
      calls.push(name);
      if (name==='delete_push_subscription') return {abortSignal(){stored=false;return Promise.resolve({error:null});}};
      assert.deepEqual(Object.keys(args).sort(), ['p_auth_key','p_endpoint','p_p256dh_key']);
      if (fail) return Promise.resolve({error:{message:'offline'}});
      stored=true;
      return Promise.resolve({data:'row-id'});
    }, from(){return {select(){return this;},eq(){return this;},maybeSingle:async()=>({data:stored?{id:'row-id'}:null})};}};
  api.bind(db);
  return {api,calls,permission:Notification,fail(v){fail=v;}, changeUser(){session.user.id='B';onAuth('SIGNED_IN',session);},
    state:()=>api.sync(), userSession:session};
}
test('fresh permission registers once; repeated click does not add a subscription', async()=>{
  const f=fixture('default');
  await f.api.requestPermission();
  assert.equal(f.state().buttonLabel,'Device connected');
  await f.api.requestPermission();
  assert.deepEqual(f.calls,['permission','subscribe','upsert_push_subscription']);
});
test('granted permission alone is not connected; retry reuses device after save failure',async()=>{
  const f=fixture();
  assert.equal(f.state().buttonLabel,'Connect this device');
  f.fail(true); await f.api.requestPermission();
  assert.equal(f.state().buttonLabel,'Retry connection');
  f.fail(false); await f.api.requestPermission();
  assert.equal(f.state().buttonLabel,'Device connected');
  assert.deepEqual(f.calls,['subscribe','upsert_push_subscription','upsert_push_subscription']);
});
test('logout disconnects device and removes owner registration before reuse',async()=>{
  const f=fixture();
  await f.api.requestPermission(); await f.api.disconnect(); f.changeUser();
  assert.deepEqual(f.calls.slice(-2),['unsubscribe','delete_push_subscription']);
  assert.equal(f.state().buttonLabel,'Connect this device');
  await f.api.requestPermission();
  assert.equal(f.calls.filter(x=>x==='subscribe').length,2);
});
test('denied permission or signed-out session never writes a subscription',async()=>{
  const blocked=fixture('denied');
  await blocked.api.requestPermission();
  assert.deepEqual(blocked.calls,[]);
  const f=fixture();
  f.api.bind({auth:{onAuthStateChange(){},getSession:async()=>({data:{session:null}})}});
  await f.api.requestPermission();
  assert.equal(f.state().buttonLabel,'Retry connection');
  assert.deepEqual(f.calls,[]);
});
