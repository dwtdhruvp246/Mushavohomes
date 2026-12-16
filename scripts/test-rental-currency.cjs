// Run the actual client logic with synthetic records and in-memory PDF output.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require.resolve('../client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(row => row[1]).find(script => script.includes('function mushavoApp()'));

function fixture() {
  const printed = [], writes = [];
  const db = {from(table) {return {
    insert(row) {writes.push({table, row}); return this;},
    select() {return this;},
    single() {return {data:{id:'result', landlord_id:'owner'}};}
  };}};
  class PDF {
    setFontSize() {}
    text(line) {printed.push(line);}
    save() {}
  }
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window:{supabase:{createClient:() => db}, jspdf:{jsPDF: PDF}}
  });
  const profile = {role:'landlord', id:'owner', default_currency_code:'ZAR'};
  Object.assign(app, {profile, user:{id:profile.id}, $refs:{},
    loadDashboardData() {}, loadTenantLeaseData() {}, loadPropertyUnitData() {},
    loadMaintenanceData() {}, loadUnreadCount() {}});
  return {app, printed, writes, profile};
}

test('lease, deposit, proof, tenant balance and inspection use the original lease denomination', () => {
  const {app} = fixture();
  const lease = {id:'a', unit_id:'u', monthly_rent:300, currency_code:'BWP',
    deposit_amount:100, verified_deposit_total:15, status:'active'};
  app.propertyUnit.currentLease = lease;
  app.propertyUnit.leases = [lease, {...lease,id:'b',currency_code:'USD'}];
  assert.equal(app.inspectionCurrency({lease_id:'b',unit_id:'u'}),'USD');
  assert.equal(app.inspectionCurrency({lease_id:'b',unit_id:'other'}),'');
  assert.match(app.manualLeaseLabel(lease), /BWP 300\.00/);
  assert.match(app.leaseDepositLabel(lease), /BWP 85\.00/);
  assert.match(app.leaseDepositLabel({...lease,currency_code:null}), /currency unrecorded/);
  Object.assign(app.tenant, {leases:[lease], activeLease:lease, rentBalanceId:'a', rentBalance:60});
  app.profile = {role:'tenant', id:'tenant'};
  assert.equal(app.tenantBalanceLabel(),'BWP 60.00');
  assert.equal(app.inspectionCurrency({lease_id:'a',unit_id:'u'}),'BWP');
  app.tenant.paymentForm.rentSchedule = {state:'ready'};
  app.selectedPaymentPeriod = () => ({pending:15});
  assert.match(app.paymentAmountLabel('tenantPayment'), /BWP/);
  assert.match(app.paymentRentNote('tenantPayment'), /BWP 15\.00/);
  assert.equal(app.paymentCurrency('unitPayment'),'BWP');
  app.manualPaymentLeases = () => [{id:'m',currency_code:'EUR'}];
  app.payments.manualForm.leaseId = 'm';
  assert.equal(app.paymentCurrency('manualPayment'),'EUR');
});

test('old and alternate asking prices require fresh amounts with the current landlord currency', async () => {
  const {app, profile, writes} = fixture();
  const state = app.tenantLease;
  state.units = [{id:'u', property_id:'p', status:'vacant', currency_code:'USD', monthly_rent:700}];
  state.properties = [{id:'p', landlord_id:'owner'}];
  app.tenantsAvailableForLease = () => [{id:'t'}];
  app.startLeaseDraft();
  const form = state.leaseForm;
  Object.assign(form, {tenantId:'t', unitId:'u', propertyId:'p', startDate:'2027-01-01', endDate:'2027-12-31'});
  app.prefillLeaseRent();
  assert.equal(form.rent,'');
  assert.equal(app.leaseFormCurrency(),'ZAR');
  assert.equal(app.suggestedLeaseRent({monthly_rent:80},'ZAR'),'');
  assert.equal(app.suggestedLeaseRent({monthly_rent:80,currency_code:'ZAR'},'ZAR'),80);
  await app.addLeaseFromPage();
  assert.equal(writes.length,0);
  Object.assign(form,{rent:600,depositAmount:200,depositPaid:true});
  profile.default_currency_code = 'BWP';
  await app.addLeaseFromPage();
  assert.equal(writes.length,0);
  app.prefillLeaseRent();
  assert.deepEqual([form.rent,form.depositAmount,form.depositPaid],['',0,false]);
  form.rent = 500;
  await app.addLeaseFromPage();
  assert.equal(writes.length,1);
  assert.deepEqual([writes[0].table,writes[0].row.currency_code,writes[0].row.monthly_rent],['leases','BWP',500]);
});

test('new unit drafts cannot silently adopt a changed landlord currency', async () => {
  const {app, profile, writes} = fixture();
  const state = app.propertyUnit;
  state.properties = [{id:'p',landlord_id:'owner'}];
  state.selectedPropertyId = 'p';
  app.toggleAddUnitForm('p');
  Object.assign(state.unitForm,{unitNumber:'1',monthlyRent:123});
  profile.default_currency_code = 'BWP';
  await app.addUnit('p');
  assert.equal(writes.length,0);
  assert.match(state.error,/currency changed/);
  app.toggleAddUnitForm('p');
  app.toggleAddUnitForm('p');
  Object.assign(state.unitForm,{unitNumber:'1',monthlyRent:321});
  await app.addUnit('p');
  assert.deepEqual([writes[0].table,writes[0].row.currency_code,writes[0].row.monthly_rent],['units','BWP',321]);
});

test('new quotes respect the maintenance request and reject a mismatched draft', async () => {
  const {app, writes} = fixture();
  const request = {id:'r',landlord_id:'owner',unit_id:'u',currency_code:'EUR'};
  app.maintenance.requests = [request];
  app.openMaintenanceQuoteModal(request);
  const form = app.maintenance.quoteForm;
  assert.equal(form.currencyCode,'EUR');
  Object.assign(form,{vendorName:'Vendor',amount:40,currencyCode:'USD'});
  await app.saveMaintenanceQuote();
  assert.equal(writes.length,0);
  form.currencyCode = 'EUR';
  await app.saveMaintenanceQuote();
  assert.equal(writes[0].row.currency_code,'EUR');
  app.openMaintenanceQuoteModal({...request,currency_code:null});
  assert.equal(app.maintenance.quoteForm.currencyCode,'ZAR');
  assert.match(app.maintenanceActivityDescription({activity_type:'final_cost_updated',
    metadata:{final_cost:12},maintenance_request_id:'r'}),/EUR 12\.00/);
});

test('PDF groups historical receipts by currency and excludes deposits from rent totals', () => {
  const {app,printed} = fixture();
  app.tenantLease.selectedLease = {id:'lease', monthly_rent:100, currency_code:'EUR'};
  app.tenantLease.selectedLeasePayments = [
    {payment_purpose:'rent',amount_paid:20,currency_code:'EUR'},
    {payment_purpose:'rent',amount_paid:30,currency_code:'USD'},
    {payment_purpose:'rent',amount_paid:10,currency_code:null},
    {payment_purpose:'deposit',amount_paid:8,currency_code:'USD'}
  ];
  app.downloadTenantRentalHistoryReport();
  assert.ok(printed.includes('Monthly rent: EUR 100.00'));
  assert.ok(printed.includes('Verified rent paid: EUR 20.00 · USD 30.00 · 1 payment with unrecorded currency'));
  assert.ok(printed.some(line=>line.includes('10.00 (currency unrecorded)')));
});

test('delegates use each landlord’s currency for rentals while fees use their own account', () => {
  const {app} = fixture();
  const owners = ['ZAR','BWP'].map((default_currency_code,index) =>
    ({landlord_id:'landlord-'+index, status:'approved', landlord:{default_currency_code}}));
  app.profile = {id:'manager',role:'staff',staff_type:'freelancer',landlord_id:'landlord-0',default_currency_code:'GBP'};
  app.staffContext.relationships = owners;
  assert.equal(app.landlordCurrency('landlord-0'),'ZAR');
  assert.equal(app.operatingCurrency(),'GBP');
  app.staffContext.relationships = [];
  app.profile = {id:'leader',role:'management_leader'};
  Object.assign(app.managementContext,{activeLandlordId:'landlord-0',relationships:owners,company:{default_currency_code:'EUR'}});
  assert.equal(app.landlordCurrency('landlord-1'),'BWP');
  assert.equal(app.landlordCurrency('landlord-0'),'ZAR');
  assert.equal(app.operatingCurrency(),'EUR');
});

test('lease drafts and deposits follow the selected property, including a plan downgrade', async () => {
  const {app, writes} = fixture();
  const state = app.tenantLease;
  const abroad = {id:'away', landlord_id:'owner', currency_code:'BWP', effective_currency_code:'BWP'};
  state.properties = [abroad, {id:'home', landlord_id:'owner', currency_code:null, effective_currency_code:'ZAR'}];
  state.units = [{id:'u', property_id:'away', status:'vacant', currency_code:'BWP', monthly_rent:900}];
  app.tenantsAvailableForLease = () => [{id:'t'}];
  app.startLeaseDraft();
  const form = state.leaseForm;
  Object.assign(form, {tenantId:'t', propertyId:'away', startDate:'2027-01-01', endDate:'2027-12-31'});
  app.resetLeaseUnit();
  assert.equal(form.rentCurrency,'BWP');
  form.unitId = 'u';
  app.prefillLeaseRent();
  assert.equal(form.rent,900);
  Object.assign(form, {depositAmount:100, depositPaid:true, propertyId:'home'});
  app.resetLeaseUnit();
  assert.deepEqual([form.unitId,form.rent,form.rentCurrency,form.depositAmount,form.depositPaid],['',0,'ZAR',0,false]);
  Object.assign(form, {propertyId:'away', unitId:'u'});
  app.prefillLeaseRent();
  // A downgrade retains the saved preference but new transactions inherit the owner default.
  abroad.effective_currency_code = 'ZAR';
  await app.addLeaseFromPage();
  assert.equal(writes.length,0);
  app.prefillLeaseRent();
  assert.deepEqual([form.rent,form.rentCurrency],['','ZAR']);
  form.rent = 1300;
  await app.addLeaseFromPage();
  assert.deepEqual([writes[0].row.monthly_rent,writes[0].row.currency_code],[1300,'ZAR']);
});

test('unit entry, rent editing and assignment use the property currency and reject stale amounts', async () => {
  const {app, writes} = fixture();
  const state = app.propertyUnit;
  const property = {id:'p', landlord_id:'owner', currency_code:'EUR', effective_currency_code:'EUR'};
  state.properties = [property];
  state.selectedPropertyId = property.id;
  app.toggleAddUnitForm('p');
  Object.assign(state.unitForm,{unitNumber:'A',monthlyRent:550});
  await app.addUnit('p');
  assert.equal(writes[0].row.currency_code,'EUR');
  const unit = {...writes[0].row, id:'u'};
  state.selectedUnit = unit;
  app.startEditSelectedUnit();
  const edit = state.editUnitForm;
  assert.equal(edit.monthlyRent,550);
  edit.monthlyRent = 575;
  property.currency_code = property.effective_currency_code = 'GBP';
  await app.saveSelectedUnitEdit();
  assert.match(edit.error,/currency changed/);
  app.loadUnitDetail = async () => {};
  app.unassignedTenants = () => [{id:'tenant'}];
  await app.prepareAssignTenant(unit);
  const form = state.assignForm;
  assert.deepEqual([form.rentCurrency,form.rent],['GBP','']);
  Object.assign(form,{tenantId:'tenant',startDate:'2027-01-01',endDate:'2027-12-31',rent:430});
  property.currency_code = property.effective_currency_code = 'USD';
  await app.assignTenantToSelectedUnit();
  assert.match(state.error,/currency changed/);
  assert.equal(writes.length,1);
});

test('legacy maintenance quotes use the property, while existing request currencies stay fixed', async () => {
  const {app, writes} = fixture();
  const property = {id:'p', landlord_id:'owner', currency_code:'EUR', effective_currency_code:'EUR'};
  app.maintenance.properties = [property];
  app.maintenance.units = [{id:'u', property_id:'p'}];
  const request = {id:'r',landlord_id:'owner',unit_id:'u',currency_code:null};
  app.openMaintenanceQuoteModal(request);
  assert.equal(app.maintenance.quoteForm.currencyCode,'EUR');
  Object.assign(app.maintenance.quoteForm,{vendorName:'Vendor',amount:50});
  property.currency_code = property.effective_currency_code = 'GBP';
  await app.saveMaintenanceQuote();
  assert.equal(writes.length,0);
  app.openMaintenanceQuoteModal({...request,currency_code:'BWP'});
  assert.equal(app.maintenance.quoteForm.currencyCode,'BWP');
});
