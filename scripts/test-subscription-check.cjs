// Exercise the sign-in and realtime paths with local replies only.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');
const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const script = new vm.Script(source + '\nmushavoApp()');

function fixture(role) {
  const staff = role === 'staff';
  const profile = staff ? {id:'employee',role,staff_type:'landlord',landlord_id:'owner'} : {id:'owner',role};
  const active = {data:{status:'active',subscription_plan:'free',expires_at:'2000-01-01'}};
  const state = {read:() => active,checks:0,opens:0,restricted:0,expired:0};
  const client = {
    async rpc(name) {
      if (name === 'billing_activate_due_access') return {data:null};
      assert.equal(name,'my_account_access_state');
      state.checks++;
      return {data:'active'};
    },
    from(table) {
      return {
        select() {return this;},
        eq(key,value) {
          if (table === 'landlord_subscriptions') assert.deepEqual([key,value],['landlord_id','owner']);
          return this;
        },
        order() {
          if (table === 'staff_permissions') return {data:[{landlord_id:'owner',status:'approved'}]};
          assert.equal(table,'staff_landlord_requests');
          return {data:[]};
        },
        maybeSingle() {
          if (table === 'profiles') return {data:{...profile}};
          assert.equal(table,'landlord_subscriptions');
          return state.read();
        }
      };
    }
  };
  const security = {
    expiredResponse:r => r?.status === 401,
    expired() {state.expired++;app.user = null;},
    restricted() {state.restricted++;}
  };
  const app = script.runInNewContext({window:{supabase:{createClient:()=>client},MushavoSessionSecurity:security,
    setTimeout,clearTimeout}});
  Object.assign(app,{loadUnreadCount(){},startUnreadRefresh(){},startRealtimeSync(){},refreshCurrentPage(){state.opens++;}});
  return {app,state,active,login:()=>app.loadAuthenticatedUser({id:profile.id})};
}

for (const role of ['landlord','staff']) {
  test(role+' stays outside the account on failed or missing subscription reads until a fresh check succeeds',async()=>{
    const {app,state,active,login}=fixture(role);
    for (const read of [()=>({error:{message:'private error'}}),()=>({data:null}),()=>Promise.reject(Error('offline')),
      ()=>({data:{status:'unknown'}}),()=>({data:{status:'active'}}),
      ()=>({data:{status:'trial',subscription_plan:'free',expires_at:'invalid'}}),
      ()=>({data:{status:'active',subscription_plan:'starter',expires_at:null}})]) {
      state.read=read;
      await login();
      assert.equal(app.booting,false);
      assert.equal(app.currentShell,'suspended');
      assert.equal(app.suspendedTitle,'Account check unavailable');
      assert.equal(app.accessCheckUnavailable,true);
      assert.doesNotMatch(app.suspendedMessage,/private error|offline|expired|renew/i);
      assert.equal(app.subscription,null);
      assert.equal(app.isPageAllowed('dashboard'),false);
      assert.equal(state.opens,0);
    }
    state.read=()=>active;
    await login();
    assert.equal(state.checks,8);
    assert.equal(app.currentShell,'app');
    assert.equal(app.accessCheckUnavailable,false);
    assert.equal(state.opens,1);
  });

  test(role+' distinguishes a paused plan, expired trial and revoked session',async()=>{
    const {app,state,login}=fixture(role);
    for (const [status,title] of [['trial','Subscription Expired'],['suspended','Account Suspended']]) {
      state.read=()=>({data:{status,subscription_plan:'free',expires_at:'2000-01-01'}});
      await login();
      assert.equal(app.currentShell,'suspended');
      assert.equal(app.suspendedTitle,title);
      assert.equal(app.accessCheckUnavailable,false);
    }
    state.read=()=>({status:401,error:{code:'PT401'}});
    await login();
    assert.equal(state.expired,1);
    assert.equal(state.opens,0);
  });

  test(role+' rechecks from a clean session view when a background subscription read fails',async()=>{
    const {app,state,login}=fixture(role);
    await login();
    state.read=()=>Promise.reject(Error('offline'));
    assert.equal(await app.refreshAccountContextFromRealtime(),false);
    assert.equal(app.suspendedTitle,'Account check unavailable');
    assert.equal(app.subscription,null);
    assert.equal(state.restricted,1);
    assert.equal(state.opens,1);
  });
}

test('active free access does not require a renewal date and a future paid plan stays valid',async()=>{
  const {app,state,login}=fixture('landlord');
  for (const row of [{status:'active',subscription_plan:'free'},
    {status:'trial',subscription_plan:'starter',expires_at:'2099-12-31'},
    {status:'active',subscription_plan:'starter',expires_at:'2099-12-31'}]) {
    state.read=()=>({data:row});
    await login();
    assert.equal(app.currentShell,'app');
    assert.equal(app.subscription,row);
  }
});

test('a late subscription result after a timeout cannot replace the retry state',async()=>{
  const {app,state,active,login}=fixture('staff');
  const late = Promise.withResolvers();
  state.read=()=>late.promise;
  const original = app.withTimeout.bind(app);
  app.withTimeout=(p,ms,message)=>original(p,p===late.promise ? 1 : ms,message);
  await login();
  assert.equal(app.currentShell,'suspended');
  assert.equal(app.accessCheckUnavailable,true);
  late.resolve(active);
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(app.subscription,null);
  assert.equal(state.opens,0);
});
