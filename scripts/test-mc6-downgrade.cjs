// Exercise the real subscription event handler against a synthetic landlord and in-memory data.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require.resolve('../client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(row => row[1]).find(script => script.includes('function mushavoApp()'));

function fixture(page) {
  const owner = {id:'owner', role:'landlord', country_id:'ZA', default_currency_code:'ZAR'};
  const property = {id:'away', landlord_id:owner.id, country_id:'BW', currency_code:'BWP'};
  const unit = {id:'unit', property_id:property.id, status:'vacant', monthly_rent:900, currency_code:'BWP'};
  const paid = {landlord_id:owner.id, status:'active', subscription_plan:'growth', property_limit:6,unit_limit:35,expires_at:'2099-01-01'};
  const free = {...paid, subscription_plan:'free', property_limit:1,unit_limit:1,expires_at:'2099-12-31T23:59:59Z'};
  const rows = {profiles:owner, landlord_subscriptions:paid, units:[unit], leases:[], tenants:[{id:'tenant',landlord_id:owner.id}],
    properties:[{...property, effective_currency_code:'BWP'}]};
  const writes = [];
  const db = {
    rpc(name, args) {
      assert.equal(name, 'property_market_settings');
      assert.equal(args.p_landlord_id, owner.id);
      return {data:[{country_id:owner.country_id, default_currency_code:'ZAR', multi_country:rows.landlord_subscriptions === paid}]};
    },
    from(table) {
      assert.ok(Object.hasOwn(rows, table), table);
      return {
        select() {return this;}, eq() {return this;}, is() {return this;},
        order() {return {data:rows[table]};}, maybeSingle() {return {data:rows[table]};},
        insert(row) {writes.push({table,row}); return this;},
        single() {return {data:{id:'new',landlord_id:owner.id}};}
      };
    }
  };
  // Run the actual debounced refresh synchronously with the test. Timeout guards never fire.
  const timers = new Set();
  const app = vm.runInNewContext(source + '\nmushavoApp()', {window:{
    supabase:{createClient:() => db}, MushavoSessionSecurity:{expiredResponse:() => false},
    setTimeout(fn) {timers.add(fn); return fn;}, clearTimeout(fn) {timers.delete(fn);}
  }});
  Object.assign(app, {user:{id:owner.id}, profile:{...owner}, currentShell:'app', currentPage:page,
    subscription:paid, publicCountries:[{id:'ZA',name:'South Africa'},{id:'BW',name:'Botswana'}],
    $refs:{}, $nextTick() {}, loadUnreadCount() {}, loadDashboardData() {}, tenantsAvailableForLease:() => rows.tenants});
  Object.assign(app.propertyUnit, {properties:rows.properties, units:rows.units});
  Object.assign(app.tenantLease, {properties:rows.properties, units:rows.units});
  async function downgrade() {
    assert.equal(app.multiCurrencyAccount(), true);
    rows.landlord_subscriptions = free;
    rows.properties = [{...property, effective_currency_code:'ZAR'}];
    app.handleRealtimeChange({table:'landlord_subscriptions', eventType:'UPDATE', old:paid, new:free});
    for (const timer of timers) {
      timers.delete(timer);
      await timer();
    }
    assert.equal(app.subscription.subscription_plan, 'free');
    assert.equal(app.multiCurrencyAccount(), false);
  }
  return {app, downgrade, writes, db, rows, free};
}

test('an open paid property editor loses country and currency overrides on downgrade', async () => {
  const {app, downgrade} = fixture('properties');
  const state = app.propertyUnit;
  await app.startEditProperty(state.properties[0]);
  Object.assign(state.propertyForm, {address:'Unfinished address',countryId:'ZA',currencyCode:'EUR'});
  assert.equal(app.propertyMarketFields().currency_code, 'EUR');
  await downgrade();
  assert.equal(state.market?.multi_country, false, 'paid controls still enabled');
  assert.equal(state.showPropertyForm,true);
  assert.equal(state.propertyForm.address,'Unfinished address');
  assert.equal(state.propertyForm.countryId,'BW');
  assert.equal(app.propertyMarketFields(),null);
  assert.equal(state.market.needsReview,true);
  state.market.reviewed = true;
  assert.ok(app.propertyMarketFields());
  assert.deepEqual({...app.propertyMarketFields()}, {});
  assert.equal(app.propertyCurrency('away'), 'ZAR');
  app.cancelPropertyEdit();
  await app.startEditProperty(state.properties[0]);
  assert.equal(state.market.multi_country, false);
  assert.deepEqual([app.profile.country_id,state.propertyForm.countryId,state.properties[0].currency_code], ['ZA','BW','BWP']);
  assert.ok(app.propertyMarketFields());
  assert.deepEqual({...app.propertyMarketFields()}, {});
});

test('a subscription event prevents saving a stale BWP lease or relabelling its deposit as ZAR', async () => {
  const {app, downgrade, writes} = fixture('leases');
  const state = app.tenantLease;
  app.startLeaseDraft();
  const form = state.leaseForm;
  Object.assign(form, {tenantId:'tenant',propertyId:'away',unitId:'unit',startDate:'2027-01-01',endDate:'2027-12-31'});
  app.prefillLeaseRent();
  Object.assign(form, {depositAmount:200,depositPaid:true});
  assert.deepEqual([form.rentCurrency,form.rent], ['BWP',900]);
  await downgrade();
  await app.addLeaseFromPage();
  assert.equal(writes.length, 0, 'stale rent reached the database');
  if (!state.showLeaseForm) app.startLeaseDraft();
  Object.assign(state.leaseForm, {propertyId:'away',unitId:'unit'});
  app.prefillLeaseRent();
  const fresh = state.leaseForm;
  assert.deepEqual([fresh.rentCurrency,fresh.rent,fresh.depositAmount,fresh.depositPaid], ['ZAR','',0,false]);
  assert.deepEqual([state.units[0].monthly_rent,state.units[0].currency_code], [900,'BWP']);
  fresh.rent = 1300;
  await app.addLeaseFromPage();
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].table,writes[0].row.monthly_rent,writes[0].row.currency_code], ['leases',1300,'ZAR']);
});

test('a new property draft returns to the registration country and respects the Free quota', async () => {
  const {app, downgrade, writes} = fixture('properties');
  const state = app.propertyUnit;
  await app.startAddProperty();
  Object.assign(state.propertyForm,{countryId:'BW',currencyCode:'BWP',name:'Unfinished property'});
  assert.deepEqual({...app.propertyMarketFields()},{country_id:'BW',currency_code:'BWP'});
  await downgrade();
  assert.equal(state.propertyForm.name,'Unfinished property');
  assert.deepEqual([state.propertyForm.countryId,state.propertyForm.currencyCode],['ZA','']);
  assert.equal(app.propertyMarketFields(),null);
  state.market.reviewed = true;
  assert.deepEqual({...app.propertyMarketFields()},{country_id:'ZA'});
  await app.addProperty();
  assert.match(state.error,/Property limit reached/);
  assert.equal(writes.length,0);
});

test('a delayed paid country lookup cannot unlock the editor after a downgrade', async () => {
  const {app, downgrade, db} = fixture('properties');
  const state = app.propertyUnit;
  let resolveLookup;
  db.rpc = () => new Promise(resolve => {resolveLookup = resolve;});
  const opening = app.startEditProperty(state.properties[0]);
  assert.equal(state.market,null);
  await downgrade();
  resolveLookup({data:[{country_id:'ZA',default_currency_code:'ZAR',multi_country:true}]});
  await opening;
  assert.equal(state.market?.multi_country,false);
  assert.deepEqual([state.propertyForm.countryId,state.propertyForm.currencyCode],['BW','']);
  assert.ok(app.propertyMarketFields());
  assert.deepEqual({...app.propertyMarketFields()},{});
});

test('an open unit draft keeps its original denomination and cannot submit an old price', async () => {
  const {app, downgrade, writes} = fixture('properties');
  const state = app.propertyUnit;
  state.selectedPropertyId = 'away';
  app.toggleAddUnitForm('away');
  Object.assign(state.unitForm,{unitNumber:'2',monthlyRent:900});
  assert.equal(state.unitForm.currencyCode,'BWP');
  await downgrade();
  await app.addUnit('away');
  assert.equal(writes.length,0);
  assert.match(state.error,/property currency changed/);
  assert.deepEqual([state.unitForm.monthlyRent,state.unitForm.currencyCode],[900,'BWP']);
  app.toggleAddUnitForm('away');
  app.toggleAddUnitForm('away');
  assert.deepEqual([state.unitForm.monthlyRent,state.unitForm.currencyCode],[0,'ZAR']);
});

test('even with room on Free, a foreign address cannot be silently filed in the home country', async () => {
  const {app, downgrade, writes} = fixture('properties');
  const state = app.propertyUnit;
  state.properties = [];
  await app.startAddProperty();
  Object.assign(state.propertyForm,{countryId:'BW',currencyCode:'BWP',name:'Draft',address:'Test address',city:'Gaborone'});
  await downgrade();
  assert.equal(state.market.needsReview,true);
  assert.equal(state.propertyForm.city,'Gaborone');
  await app.addProperty();
  assert.equal(writes.length,0);
  assert.equal(app.propertyMarketFields(),null);
  state.propertyForm.city = 'Johannesburg';
  state.market.reviewed = true;
  assert.deepEqual({...app.propertyMarketFields()},{country_id:'ZA'});
});

test('a missing registered country cannot strand a pending add or allow a retry on Free', async () => {
  const {app, downgrade, db} = fixture('properties');
  const state = app.propertyUnit;
  state.properties = [];
  db.rpc = () => ({data:[{country_id:null,default_currency_code:'ZAR',multi_country:true}]});
  await app.startAddProperty();
  Object.assign(state.propertyForm,{countryId:'BW',name:'Draft',address:'Test address',city:'Gaborone'});
  let finish;
  const from = db.from;
  db.from = table => table === 'properties'
    ? {insert:() => new Promise(resolve => {finish = resolve;})} : from(table);
  const saving = app.addProperty();
  assert.equal(state.saving,true);
  await downgrade();
  finish({error:{message:'Upgrade required'}});
  await saving;
  assert.equal(state.saving,false);
  assert.equal(state.market.missingCountry,true);
  assert.equal(app.propertyMarketFields(),null);
});

test('an unchanged foreign market leaves an address-only draft usable without retyping', async () => {
  const {app, downgrade} = fixture('properties');
  const state = app.propertyUnit;
  await app.startEditProperty(state.properties[0]);
  state.propertyForm.address = 'Updated address';
  await downgrade();
  assert.equal(state.market.needsReview,false);
  assert.equal(state.propertyForm.address,'Updated address');
  assert.ok(app.propertyMarketFields());
  assert.deepEqual({...app.propertyMarketFields()},{});
});

test('a superseded response cannot restore paid access or sign out a downgraded landlord', async () => {
  for (const delay of ['profiles','landlord_subscriptions']) {
    const {app,db,rows,free} = fixture('leases');
    let release, started;
    const reading = new Promise(resolve => {started = resolve;});
    const from = db.from;
    db.from = table => {
      const request = from(table);
      if (table === delay && !release) {
        const previous = rows[table];
        request.maybeSingle = () => new Promise(resolve => {
          release = () => resolve({data:previous});
          started();
        });
      }
      return request;
    };
    const pending = app.refreshAccountContextFromRealtime();
    await reading;
    rows.landlord_subscriptions = free;
    rows.profiles = {...rows.profiles,default_currency_code:'EUR'};
    assert.equal(await app.refreshAccountContextFromRealtime(),true);
    release();
    assert.equal(await pending,false);
    assert.equal(app.subscription.subscription_plan,'free');
    assert.equal(app.multiCurrencyAccount(),false);
    assert.equal(app.propertyCurrency('away'),'EUR');
  }
});

test('the country review uses the current operating currency even if the paid form opened earlier', async () => {
  const {app,rows,downgrade} = fixture('properties');
  const state = app.propertyUnit;
  await app.startEditProperty(state.properties[0]);
  state.propertyForm.currencyCode = 'GBP';
  rows.profiles = {...rows.profiles,default_currency_code:'EUR'};
  await downgrade();
  assert.equal(state.market.default_currency_code,'EUR');
  assert.equal(state.market.needsReview,true);
  assert.equal(state.properties[0].currency_code,'BWP');
  assert.equal(app.propertyCurrency('away'),'EUR');
});
