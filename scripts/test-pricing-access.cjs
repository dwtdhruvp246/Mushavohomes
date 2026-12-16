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
function fixture(role) {
  const calls = [];
  const db = {from(table) {
    assert.equal(table, 'pricing_plans');
    return {
      update(fields) { assert.equal(fields.currency_code,'USD'); calls.push(['update',fields.updated_by]); return {eq: () => ({})}; },
      upsert(fields) { assert.equal(fields.currency_code,'USD'); calls.push(['upsert',fields.updated_by]); return {}; }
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
  Object.assign(app.admin.pricingForm, {countryId:'zw',accountType:'landlord',planKey:'growth',planName:'Growth'});
  return {app,calls};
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
  const {app,calls} = fixture('super_admin');
  assert.equal(app.restorePage(home),pricing);
  app.openPricingPlanModal({id:'plan',country_id:'zw',currency_code:'USD',account_type:'landlord',plan_key:'growth',plan_name:'Growth'});
  assert.equal(app.admin.modal,'pricing-plan');
  await app.savePricingPlan();
  app.openPricingPlanModal();
  Object.assign(app.admin.pricingForm,{countryId:'zw',planKey:'custom',planName:'Custom'});
  await app.savePricingPlan();
  assert.deepEqual(calls,[['update','one'],['refresh'],['upsert','one'],['refresh']]);
});

test('platform pricing stays in USD across market changes and never relabels old tariffs', async () => {
  const {app,calls} = fixture('super_admin');
  app.admin.countries.push({id:'my',code:'MY',name:'Malaysia',currency_code:'MYR'});
  app.openPricingPlanModal({id:'old',country_id:'my',currency_code:'MYR',monthly_amount:19});
  assert.notEqual(app.admin.modal,'pricing-plan');
  assert.match(app.admin.error,/new plan key/);
  app.openPricingPlanModal();
  app.admin.pricingForm.countryId='my';
  app.syncPricingFormCountry();
  assert.equal(app.admin.pricingForm.currencyCode,'USD');
  app.admin.pricingForm.planKey='new-plan';
  await app.savePricingPlan();
  assert.deepEqual(calls,[['upsert','one'],['refresh']]);
  assert.equal(app.admin.countries[1].currency_code,'MYR');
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
