// Test the actual listing editor with local accounts and a simulated storage bucket.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const html = readFileSync(require.resolve('../client.html'), 'utf8');
const script = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(source => source.includes('function mushavoApp()'));
const saveDisabled = html.match(/@click="saveUnitListing" :disabled="([^"]+)"/)[1];
const onInput = html.match(/@input="([^"]+data-listing-review[^"]+)"/)[1];
const evaluate = (app, expression, checkbox = false) =>
  vm.runInNewContext('(function(){ with (app) { return (' + expression + '); } })()', {
    app, $event:{target:{hasAttribute:name=>checkbox && name==='data-listing-review'}}
  });

async function fixture(changes = {}, owner = false) {
  const profile = owner ? {id:'owner',role:'landlord'}
    : {id:'manager',role:'staff',staff_type:'freelancer',landlord_id:'owner',staff_subscription_status:'active'};
  const grant = {landlord_id:'owner',status:'approved',all_properties:true,can_view_properties:true,
    can_view_units:true,can_publish_listings:true,can_manage_leads:false};
  const state = {
    unit:{property_id:'property',landlord_id:'owner',unit_id:'unit',listing_id:'listing',
      listing_title:'Garden flat',listing_summary:'Separate entrance',monthly_rent:600,currency_code:'ZAR',
      bathrooms:1,unit_status:'vacant',listing_status:'paused',public_visible:false,
      availability_status:'available',available_from:'2099-01-01',public_area:'Central',
      photo_paths:['previous/unit/a.jpg','manager/unit/b.jpg'],publishing_scope:'ipm',
      can_publish:!owner,enquiry_count:owner?3:null,...changes},
    writes:[],deletions:[]
  };
  const db = {
    rpc(name, args) {
      if (name==='get_manageable_listing_units') return {data:[{...state.unit}]};
      if (name==='get_listing_leads') return {data:[]};
      assert.equal(name,'upsert_unit_listing');
      state.writes.push(args);
      return {data:'listing'};
    },
    storage:{from:()=>({remove:paths=>{state.deletions.push(...paths);return {};}})}
  };
  const app = vm.runInNewContext(script+'\nmushavoApp()', {
    window:{supabase:{createClient:()=>db},MushavoSessionSecurity:{expiredResponse:()=>false}}
  });
  Object.assign(app,{profile,user:{id:profile.id},currentShell:'app',currentPage:'leads',$refs:{},$nextTick(){},
    subscription:{status:'active',subscription_plan:'growth',expires_at:'2099-01-01'},
    permissions:app.permissionStateFromRow(owner?{}:grant)});
  if (!owner) Object.assign(app.staffContext,{activeLandlordId:'owner',relationships:[grant]});
  await app.loadLeadsPage();
  app.editUnitListing(app.leads.units[0]);
  return {app,state,form:app.leads.listingForm};
}

test('a managed owner sees paused status and counts without edit or photo controls',async()=>{
  const {app,state,form}=await fixture({},true);
  const row=app.savedUnitListings()[0];
  assert.equal(app.listingDisplayStatus(row),'paused');
  assert.equal(app.listingEnquiryCount(row),3);
  assert.equal(app.leads.listingFormOpen,false);
  assert.match(html,/data-listing-paused/);
  form.unitId='unit';
  form.status='published';
  form.reviewed=true;
  app.leads.listingFormOpen=true;
  assert.equal(app.canDetachListingPhoto(row.photo_paths[0]),false);
  await app.saveUnitListing();
  assert.equal(state.writes.length,0);
});

test('a new IPM must choose Published and review the listing before it returns',async()=>{
  const {app,state,form}=await fixture();
  assert.equal(form.status,'paused');
  assert.equal(form.reviewed,false);
  assert.equal(app.listingNeedsReview(),false);
  form.status='published';
  assert.equal(app.listingNeedsReview(),true);
  assert.equal(evaluate(app,saveDisabled),true);
  await app.saveUnitListing();
  assert.match(app.leads.error,/review/i);
  assert.equal(state.writes.length,0);
  form.reviewed=true;
  evaluate(app,onInput,true);
  assert.equal(evaluate(app,saveDisabled),false);
  evaluate(app,onInput);
  assert.equal(evaluate(app,saveDisabled),true);
  form.reviewed=true;
  await app.saveUnitListing();
  assert.equal(state.writes.length,1);
  assert.equal(state.writes[0].p_status,'published');
  assert.deepEqual([...state.writes[0].p_photo_paths],state.unit.photo_paths);
  assert.equal(app.leads.listingForm.reviewed,false);
});

test('a paused listing can drop a previous photo without deleting the uploaded object',async()=>{
  const {app,state,form}=await fixture();
  form.status='published';
  form.reviewed=true;
  assert.equal(app.canDetachListingPhoto('previous/unit/a.jpg'),true);
  assert.equal(app.canDetachListingPhoto('previous/unit/other.jpg'),false);
  app.removeStoredListingPhoto(0);
  assert.equal(form.reviewed,false);
  assert.equal(form.removedPhotoPaths.length,0);
  form.reviewed=true;
  await app.saveUnitListing();
  assert.deepEqual([...state.writes[0].p_photo_paths],['manager/unit/b.jpg']);
  assert.deepEqual(state.deletions,[]);
});

test('drafts and live listings retain uploader-only removal even if the editor selects Paused',async()=>{
  for (const listing_status of ['draft','published']) {
    const {app,state,form}=await fixture({listing_status,public_visible:listing_status==='published'});
    form.status='paused';
    app.removeStoredListingPhoto(0);
    assert.equal(form.photoPaths.length,2);
    assert.match(app.leads.error,/uploaded/i);
    app.removeStoredListingPhoto(1);
    await app.saveUnitListing();
    assert.deepEqual([...state.writes[0].p_photo_paths],['previous/unit/a.jpg']);
    assert.deepEqual(state.deletions,['manager/unit/b.jpg']);
  }
});

test('a change to saved details invalidates an open review, while enquiries do not',async()=>{
  const {app,state,form}=await fixture();
  form.status='published';
  form.reviewed=true;
  Object.assign(state.unit,{enquiry_count:4,enquiries_enabled:false});
  await app.loadLeadsPage();
  assert.equal(evaluate(app,saveDisabled),false);
  state.unit.monthly_rent=700;
  await app.loadLeadsPage();
  assert.equal(evaluate(app,saveDisabled),true);
  await app.saveUnitListing();
  assert.match(app.leads.error,/reopen/i);
  assert.equal(state.writes.length,0);
  app.editUnitListing(app.leads.units[0]);
  assert.equal(app.leads.listingForm.reviewed,false);
  assert.equal(app.listingEditorChanged(),false);
});

test('an eligible occupied unit needs confirmation and the day after the lease ends',async()=>{
  const {app,state,form}=await fixture({unit_status:'occupied',listing_eligible:true,
    non_renewal_confirmed:true,lease_end_date:'2098-12-31'});
  assert.equal(form.availabilityStatus,'available_soon');
  assert.equal(form.availableFrom,'2099-01-01');
  form.availabilityStatus='available';
  form.status='published';
  form.reviewed=true;
  await app.saveUnitListing();
  assert.match(app.leads.error,/available soon/i);
  assert.equal(state.writes.length,0);
  form.availabilityStatus='available_soon';
  await app.saveUnitListing();
  assert.equal(state.writes[0].p_availability_status,'available_soon');
});

test('losing Manage leads alone does not require republication or prevent ordinary edits',async()=>{
  const {app,state,form}=await fixture({listing_status:'published',public_visible:true,enquiries_enabled:false});
  assert.equal(app.listingDisplayStatus(state.unit),'published');
  assert.equal(app.listingNeedsReview(),false);
  form.title='Updated title';
  await app.saveUnitListing();
  assert.equal(state.writes[0].p_status,'published');
});
