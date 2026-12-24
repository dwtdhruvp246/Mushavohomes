// AU7. Exercise the actual editor, confirmation dialog and RPC arguments in isolation.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const html = readFileSync(require.resolve('../client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m=>m[1]).find(s=>s.includes('function mushavoApp()'));
const blocked = 'The landlord or authorised manager must confirm non-renewal before publishing.';

async function fixture(role='landlord',scope='ipm',changes={}) {
  const owner = role==='landlord';
  const profile = {id:owner?'owner':'other',role,landlord_id:'owner',staff_subscription_status:'active',
    staff_type:scope==='ipm'?'freelancer':'landlord'};
  const grant = {all_properties:true,landlord_id:'owner',status:'approved',can_view_properties:true,
    can_view_units:true,can_publish_listings:true,can_view_leases:true,can_edit_leases:true};
  const state = {
    unit:{landlord_id:'owner',property_id:'court',unit_id:'unit',property_name:'Test Court',unit_number:'A',
      listing_id:null,unit_status:'occupied',can_publish:!owner || scope==='self',publishing_scope:scope,
      listing_summary:'Home',monthly_rent:450,bathrooms:1,public_area:'City',photo_paths:['other/unit/photo.jpg'],
      listing_eligible:false,listing_block_reason:blocked,can_confirm_non_renewal:true,confirmation_lease_id:'term',
      non_renewal_confirmed:false,lease_end_date:'2099-12-31',...changes},
    writes:[], errors:null, leadReads:0
  };
  const db = {rpc(name,args) {
    if (name==='get_manageable_listing_units') return {data:[{...state.unit}]};
    if (name==='get_listing_leads') { state.leadReads++; return {data:[]}; }
    state.writes.push([name,{...args}]);
    if (state.errors) return {error:state.errors};
    if (name==='set_listing_non_renewal') {
      Object.assign(state.unit,{non_renewal_confirmed:args.p_confirmed,listing_eligible:args.p_confirmed,
        listing_block_reason:args.p_confirmed?null:blocked});
      return {data:null};
    }
    assert.equal(name,'upsert_unit_listing');
    return state.saveResponse ? state.saveResponse() : {data:'saved'};
  }};
  const app = vm.runInNewContext(source+'\nmushavoApp()', {
    window:{supabase:{createClient:()=>db},MushavoSessionSecurity:{expiredResponse:()=>false}}
  });
  Object.assign(app,{profile,user:{id:profile.id},currentShell:'app',currentPage:'leads',$refs:{},$nextTick(){},
    subscription:{status:'active',subscription_plan:owner && scope!=='self'?'free':'growth',expires_at:'2099-01-01'},
    permissions:app.permissionStateFromRow(owner?{}:grant)});
  if (role==='staff') Object.assign(app.staffContext,{activeLandlordId:'owner',relationships:[grant]});
  if (role==='management_leader') Object.assign(app.managementContext,{activeLandlordId:'owner',
    company:{id:'company',subscription_status:'active'},relationships:[grant]});
  await app.loadLeadsPage();
  const unit = ()=>app.leads.units[0];
  const edit = ()=>{app.editUnitListing(unit());return app.leads.listingForm;};
  return {app,unit,edit,state};
}

for (const [role,scope] of [['landlord','ipm'],['landlord','pmc'],['landlord','self'],
  ['staff','ipm'],['management_leader','pmc']]) {
  test(role+' can confirm the exact '+scope+' lease before a listing exists and withdraw separately',async()=>{
    const {app,state,unit}=await fixture(role,scope);
    assert.equal(app.listingCards().length,1);
    assert.equal(app.savedUnitListings().length,0);
    assert.equal(app.listingBlockReason(unit()),blocked);
    const request=app.confirmListingNonRenewal(unit());
    assert.equal(app.confirmDialog.open,true);
    assert.match(app.confirmDialog.message,/Test Court .*Unit A.*2099/);
    assert.equal(state.writes.length,0);
    app.resolveConfirm(true);
    await request;
    const payload={p_unit_id:'unit',p_lease_id:'term',p_end_date:'2099-12-31',p_confirmed:true};
    assert.deepEqual(state.writes,[['set_listing_non_renewal',payload]]);
    assert.equal(app.listingBlockReason(unit()),'');
    if (role==='landlord' && scope!=='self') {
      assert.equal(app.canPublishListingUnit(unit()),false);
      assert.equal(state.leadReads,0);
    }
    const undo=app.confirmListingNonRenewal(unit());
    assert.equal(app.confirmDialog.title,'Withdraw confirmation');
    app.resolveConfirm(true);
    await undo;
    assert.deepEqual(state.writes[1],['set_listing_non_renewal',{...payload,p_confirmed:false}]);
    assert.equal(app.listingBlockReason(unit()),blocked);
  });
}

test('occupancy and confirmation rights are separate from draft and publishing permissions',async()=>{
  for (const [role,scope,overrides] of [['staff','self',{}],['management_staff','pmc',{}],
    ['staff','ipm',{can_confirm_non_renewal:false}],['landlord','self',{confirmation_lease_id:null}],
    ['landlord','ipm',{landlord_id:'somebody-else'}]]) {
    const {app,state,unit}=await fixture(role,scope,overrides);
    if (unit()) {
      assert.equal(app.canConfirmNonRenewal(unit()),false);
      await app.confirmListingNonRenewal(unit());
    }
    assert.equal(state.writes.length,0);
  }
  const {app,state,edit}=await fixture('landlord','self');
  const form=edit();
  form.status='published';
  await app.saveUnitListing();
  assert.equal(app.leads.error,blocked);
  assert.equal(state.writes.length,0);
  form.status='draft';
  await app.saveUnitListing();
  assert.equal(state.writes[0][1].p_status,'draft');
});

test('confirmation fails closed on cancellation, navigation, new rows or changed lease details',async()=>{
  for (const reason of ['cancel','navigate','replace','end-date','lease','owner']) {
    const {app,state,unit}=await fixture();
    const pending=app.confirmListingNonRenewal(unit());
    if (reason==='navigate') app.currentPage='dashboard';
    if (reason==='replace') app.leads.units=[{...unit()}];
    if (reason==='end-date') unit().lease_end_date='2099-12-30';
    if (reason==='lease') unit().confirmation_lease_id='replacement';
    if (reason==='owner') app.user.id='other';
    app.resolveConfirm(reason!=='cancel');
    await pending;
    assert.equal(state.writes.length,0,reason);
  }
});

test('an unsuccessful confirmation reloads state and cannot unlock publication',async()=>{
  for (const code of ['42501','22023']) {
    const {app,state,unit}=await fixture('landlord','self');
    state.errors={code,message:'Untrusted details'};
    const request=app.confirmListingNonRenewal(unit());
    state.unit.can_confirm_non_renewal=false;
    app.resolveConfirm(true);
    await request;
    assert.match(app.leads.error,code==='42501'?/permission/:/Refresh/);
    assert.equal(app.canConfirmNonRenewal(unit()),false);
    assert.equal(app.listingBlockReason(unit()),blocked);
    assert.equal(app.leads.saving,false);
  }
});

test('the editor enforces the day after the lease and rejects a stale or altered publication',async()=>{
  assert.match(html,/select [^>]*:disabled="selectedListingUnit\(\)\?\.unit_status === 'occupied'" x-model="leads.listingForm.availabilityStatus"/);
  assert.match(html,/type="date" :disabled="selectedListingUnit\(\)\?\.unit_status === 'occupied'" x-model="leads.listingForm.availableFrom"/);
  assert.match(html,/option value="published" :disabled="Boolean\(listingBlockReason/);
  const {app,state,edit,unit}=await fixture('staff','ipm',{listing_eligible:true,listing_block_reason:null,
    non_renewal_confirmed:true,availability_status:'available',available_from:'2020-01-01'});
  assert.equal(app.listingAfterLease({lease_end_date:'2028-02-28'}),'2028-02-29');
  assert.equal(app.listingAfterLease({lease_end_date:'2027-02-29'}),'');
  const form=edit();
  assert.equal(form.availabilityStatus,'available_soon');
  assert.equal(form.availableFrom,'2100-01-01');
  form.status='published';
  form.availableFrom='2099-12-31';
  await app.saveUnitListing();
  assert.match(app.leads.error,/day after/);
  form.availableFrom='2100-01-01';
  unit().lease_end_date='2100-01-12';
  await app.saveUnitListing();
  assert.match(app.leads.error,/reopen/i);
  assert.equal(state.writes.length,0);
  const refreshed=edit();
  refreshed.status='published';
  await app.saveUnitListing();
  assert.equal(state.writes[0][1].p_available_from,'2100-01-13');
  assert.equal(state.writes[0][1].p_availability_status,'available_soon');
});

test('blocked occupied units expose the server reason and never advertise a stale date',async()=>{
  for (const reason of ['Available Soon opens 30 days before the lease ends.',
    'A new lease is already scheduled for this unit.','The lease has ended. Confirm vacancy before advertising this unit.']) {
    const {app,unit}=await fixture('landlord','self',{listing_block_reason:reason,can_confirm_non_renewal:false});
    assert.equal(app.listingBlockReason(unit()),reason);
    assert.equal(app.listingAvailableDateLabel(unit()),'-');
    assert.equal(app.canConfirmNonRenewal(unit()),false);
  }
});

for (const role of ['landlord','staff']) {
  test(role+' saving a listing draft is independent of a late dashboard response',async()=>{
    const {app,state,edit}=await fixture(role,'self',{listing_id:'saved',listing_status:'draft',
      unit_status:'vacant',listing_eligible:true,listing_block_reason:null,can_confirm_non_renewal:false,
      confirmation_lease_id:null,lease_end_date:null});
    let finishDashboard, finishWrite, reportWrite;
    const submitted = new Promise(resolve=>{reportWrite=resolve;});
    app.currentPage='dashboard';
    app.loadDashboardData=()=>new Promise(resolve=>{finishDashboard=resolve;});
    const pendingDashboard=app.refreshCurrentPage();
    app.currentPage='leads';
    app.navigationToken++;
    await app.loadLeadsPage();
    const form=edit();
    form.title='Updated draft';
    state.saveResponse=()=>new Promise(resolve=>{finishWrite=resolve;reportWrite();});
    const pendingSave=app.saveUnitListing();
    await submitted;
    finishDashboard();
    await pendingDashboard;
    finishWrite({data:'saved'});
    await pendingSave;
    assert.equal(state.writes.length,1);
    assert.equal(state.writes[0][1].p_title,'Updated draft');
    assert.equal(app.leads.listingFormOpen,false);
    assert.match(app.leads.message,/Listing saved/);
  });
}

test('a save receipt follows the same editor through a refresh, never another session or form',async()=>{
  for (const change of ['refresh','permission','switch','reopen','navigate']) {
    const {app,state,edit,unit}=await fixture('landlord','self',{listing_id:'saved',listing_status:'draft',
      unit_status:'vacant',listing_eligible:true,listing_block_reason:null});
    edit().title='Save draft';
    state.saveResponse=async()=>{
      await app.loadLeadsPage();
      if (change==='permission') unit().can_publish=false;
      if (change==='switch') app.user.id='other';
      if (change==='reopen') app.syncListingFormUnit();
      if (change==='navigate') app.navigationToken++;
      return {data:'saved'};
    };
    await app.saveUnitListing();
    assert.equal(state.writes.length,1);
    assert.equal(app.leads.listingFormOpen,change!=='refresh',change);
    assert.equal(app.leads.message.includes('Listing saved.'),change==='refresh',change);
  }
});
