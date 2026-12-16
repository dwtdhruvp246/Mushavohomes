// Run the real navigation and pricing handlers without a network or a hosted account.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(body => body.includes('function mushavoApp()'));
const appScript = new vm.Script(script + '\nmushavoApp()');
const pricing = 'admin-pricing';
const home = 'admin-dashboard';
function fixture(role, insertError = null) {
  const calls = [];
  const prices = [];
  const db = {from(table) {
    assert.equal(table, 'pricing_plans');
    return {
      update(fields) { prices.push(fields); calls.push(['update',fields.updated_by]); return {eq: () => ({})}; },
      insert(fields) { prices.push(fields); calls.push(['insert',fields.updated_by]); return {error:insertError}; }
    };
  }};
  const localStorage = {getItem: () => pricing, setItem() {}};
  const app = appScript.runInNewContext({window:{supabase:{createClient:()=>db},localStorage,sessionStorage:localStorage}});
  Object.assign(app, {
    user:{id:'one'}, profile:{id:'one',role}, currentShell:'super_admin', currentPage:'',
    confirmRecentSignIn:async()=>true,
    loadSuperAdminData:async()=>{calls.push(['refresh']);}
  });
  app.admin.countries = [{id:'zw', name:'Zimbabwe',code:'ZW',currency_code:'USD'}];
  Object.assign(app.admin.pricingForm, {accountType:'landlord',planKey:'growth',planName:'Growth'});
  return {app,calls,prices};
}

test('admin staff cannot restore, navigate to, open or submit the pricing editor', async () => {
  const {app,calls} = fixture('admin_staff');
  assert.equal(app.restorePage(home),home);
  assert.equal(app.resolveActivePage(home,'super_admin',pricing),home);
  app.currentPage = home;
  app.restoreViewState({...app.captureViewState(),currentPage:pricing});
  await app.navigate(' admin-pricing ');
  await app.navigate('',{currentTarget:{dataset:{page:pricing}}});
  assert.equal(app.currentPage,home);
  assert.equal(app.isPageAllowed(pricing),false);
  assert.equal(app.isPageAllowed('admin-finance'),true);
  app.openPricingPlanModal();
  assert.notEqual(app.admin.modal,'pricing-plan');
  await app.savePricingPlan();
  assert.deepEqual(calls,[]);
});

test('super admin keeps pricing access and can still edit and add plans', async () => {
  const {app,calls,prices} = fixture('super_admin');
  assert.equal(app.restorePage(home),pricing);
  app.openPricingPlanModal({id:'plan',country_id:'zw',currency_code:'USD',account_type:'landlord',plan_key:'growth',plan_name:'Growth'});
  assert.equal(app.admin.modal,'pricing-plan');
  await app.savePricingPlan();
  app.openPricingPlanModal();
  Object.assign(app.admin.pricingForm,{planKey:'custom',planName:'Custom'});
  await app.savePricingPlan();
  assert.deepEqual(calls,[['update','one'],['refresh'],['insert','one'],['refresh']]);
  assert.ok(prices.every(p => p.country_code==='ZW' && p.country_id==='zw' && p.currency_code==='USD'));
});

test('pricing ignores old country fields and cannot relabel historical prices', async () => {
  const {app,calls,prices} = fixture('super_admin');
  app.admin.countries.unshift({id:'my',code:'MY',name:'Malaysia',currency_code:'MYR'});
  app.openPricingPlanModal({id:'old',country_id:'my',currency_code:'MYR',monthly_amount:19});
  assert.notEqual(app.admin.modal,'pricing-plan');
  assert.match(app.admin.error,/USD price list/);
  app.openPricingPlanModal({id:'wrong',country_code:'MY',currency_code:'USD'});
  assert.notEqual(app.admin.modal,'pricing-plan');
  app.openPricingPlanModal();
  assert.equal('countryId' in app.admin.pricingForm,false);
  assert.equal(app.admin.pricingForm.currencyCode,'USD');
  Object.assign(app.admin.pricingForm,{countryId:'my',countryCode:'MY',currencyCode:'MYR',planKey:'new-plan',planName:'New'});
  await app.savePricingPlan();
  assert.deepEqual(calls,[['insert','one'],['refresh']]);
  assert.deepEqual(prices.map(p=>[p.country_code,p.currency_code,p.country_id]),[['ZW','USD','zw']]);
  assert.equal(app.admin.countries[0].currency_code,'MYR');
  assert.equal(app.defaultPricingPlans().length,13);
  assert.ok(app.defaultPricingPlans().every(p=>p.currency_code==='USD' && p.country_code==='ZW'));
});

test('Add Plan cannot overwrite a published price when the plan key already exists', async () => {
  const {app,calls} = fixture('super_admin',{code:'23505'});
  app.openPricingPlanModal();
  assert.equal(app.admin.pricingForm.planKey,'');
  Object.assign(app.admin.pricingForm,{planKey:'starter',planName:'Starter'});
  await app.savePricingPlan();
  assert.deepEqual(calls,[['insert','one']]);
  assert.match(app.admin.formError,/already exists/);
  assert.equal(app.admin.modal,'pricing-plan');
  assert.equal(app.admin.saving,false);
});

test('one plan supplies the same limits for different markets without exposing hidden rates to staff', () => {
  const {app} = fixture('admin_staff');
  app.profile.country_ids=['my'];
  app.admin.countries.unshift({id:'my',code:'MY',name:'Malaysia',currency_code:'MYR'});
  const plan={country_id:'zw',country_code:'ZW',currency_code:'USD',account_type:'ipm',plan_key:'pro',
    plan_name:'Pro',landlord_limit:9,properties_per_landlord_limit:6,public_active:true};
  app.admin.pricingPlans=[
    {...plan,id:'legacy',country_code:'MY',country_id:'my',currency_code:'MYR',landlord_limit:3},
    {...plan,id:'published'}, {...plan,id:'hidden',plan_key:'draft',public_active:false}
  ];
  assert.deepEqual(Array.from(app.pricingPlanRows('ipm'),p=>p.id),['published']);
  assert.equal(app.subscriptionPlanDefaults('ipm','pro').maxLandlords,9);
  assert.equal(app.inferIpmPlanStatus({country_id:'my',staff_max_landlords:9,staff_max_properties_per_landlord:6}),'pro:active');
  assert.equal(app.isPageAllowed('admin-pricing'),false);
});

test('changing role or account during confirmation cancels a pending price change', async () => {
  for (const change of [{role:'admin_staff'}, {id:'other'}]) {
    const {app,calls} = fixture('super_admin');
    app.confirmRecentSignIn = async () => { Object.assign(app.profile,change); return true; };
    await app.savePricingPlan();
    assert.deepEqual(calls,[]);
    assert.equal(app.admin.saving,false);
  }
});

test('super admin listens for its own role change without treating other profile edits as a role change', () => {
  const {app} = fixture('super_admin');
  const changed = (id,role) => app.realtimeChangeAffectsCurrentAccount('profiles',{new:{id,role}});
  assert.equal(changed('one','admin_staff'),true);
  assert.equal(changed('other','admin_staff'),false);
  assert.equal(changed('one','super_admin'),false);
});
