// Run the client handlers with isolated accounts. No browser, real accounts or hosted writes.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require.resolve('../client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));

function listing(id, publishing_scope, can_publish) {
  return {unit_id:id,property_id:'property-'+id,landlord_id:'owner',unit_number:'1',unit_status:'vacant',
    monthly_rent:650,bathrooms:1,listing_id:'listing-'+id,listing_status:'draft',listing_title:'Unit '+id,
    listing_summary:'Fixture',public_area:'Test suburb',photo_paths:['actor/'+id+'/photo.jpg'],
    available_from:'2099-01-01',publishing_scope,can_publish};
}

function fixture(role='landlord', staff_type) {
  const profile = {id:role==='landlord'?'owner':'actor',role,staff_type,landlord_id:'owner',
    staff_subscription_status:'active'};
  const grant = {landlord_id:'owner',management_company_id:'company',status:'approved',all_properties:true,
    can_view_properties:true,can_view_units:true,can_publish_listings:true,can_manage_leads:false};
  const company = {id:'company',subscription_status:'active'};
  const state = {units:[],contacts:[],writes:[],staff:{...grant,company},owner:{...grant}};
  const db = {
    rpc(name,args) {
      if (name==='get_manageable_listing_units') return {data:state.units};
      if (name==='get_listing_leads') {
        state.contacts.push(args);
        return {data:[{lead_id:'private',landlord_id:'owner',property_id:'property-one'}]};
      }
      assert.equal(name,'upsert_unit_listing');
      state.writes.push(args);
      return {data:'saved'};
    },
    from(table) {
      const row = table==='management_staff_permissions' ? state.staff : state.owner;
      return {
        select(columns) {
          assert.match(columns,/\bcan_publish_listings\b/);
          return this;
        },
        eq() {return this;},
        maybeSingle() {return {data:row};}
      };
    }
  };
  const app = vm.runInNewContext(source+'\nmushavoApp()', {window:{
    supabase:{createClient:()=>db},MushavoSessionSecurity:{expiredResponse:()=>false}
  }});
  Object.assign(app,{profile,user:{id:profile.id},currentShell:'app',currentPage:'leads',$refs:{},$nextTick(){},
    subscription:{status:'active',subscription_plan:'growth',expires_at:'2099-01-01'},
    permissions:app.permissionStateFromRow(role==='landlord'?{}:grant)});
  if (role==='staff') Object.assign(app.staffContext,{activeLandlordId:'owner',relationships:[grant]});
  if (role==='management_leader') Object.assign(app.managementContext,{activeLandlordId:'owner',company,relationships:[grant]});
  return {app,state};
}

test('a mixed portfolio requires an explicit publishing decision per unit, even on direct edit and save', async () => {
  const {app,state} = fixture();
  const own = listing('own','self',true);
  const blocked = [listing('managed','ipm',false),listing('unknown','self'),listing('legacy','self','true'),
    listing('wrong-scope','pmc',true),listing('conflict','unavailable',false)];
  state.units = [own,...blocked];
  await app.loadLeadsPage();
  assert.equal(app.savedUnitListings().length,state.units.length);
  assert.deepEqual(Array.from(app.publishableListingUnits(),row=>row.unit_id),['own']);
  for (const unit of blocked) {
    app.editUnitListing(unit);
    assert.equal(app.leads.listingFormOpen,false);
    app.leads.listingForm.unitId = unit.unit_id;
    app.syncListingFormUnit();
    assert.notEqual(app.leads.listingForm.unitId,unit.unit_id);
    app.leads.listingForm.unitId = unit.unit_id;
    app.leads.listingFormOpen = true;
    await app.saveUnitListing();
    assert.equal(state.writes.length,0);
    app.leads.listingFormOpen = false;
  }
  app.editUnitListing(own);
  app.leads.listingForm.status = 'published';
  await app.saveUnitListing();
  assert.deepEqual(state.writes.map(row=>[row.p_unit_id,row.p_status]),[['own','published']]);
});

test('reassignment closes the former editor even when another unit stays writable', async () => {
  const {app,state} = fixture();
  state.units = [listing('one','self',true),listing('two','self',true)];
  await app.loadLeadsPage();
  app.editUnitListing(state.units[0]);
  assert.equal(app.leads.listingForm.unitId,'one');
  state.units = [listing('one','pmc',false),state.units[1]];
  await app.loadLeadsPage();
  assert.equal(app.leads.listingForm.unitId,'');
  assert.equal(app.leads.listingFormOpen,false);
  assert.equal(app.canPublishListings(),true);
  await app.saveUnitListing();
  assert.equal(state.writes.length,0);
});

test('a downgrade leaves saved listings visible and clears customer contacts without requesting more',async () => {
  const {app,state} = fixture();
  state.units = [listing('one','self',true)];
  await app.loadLeadsPage();
  assert.equal(app.leads.items.length,1);
  app.subscription.subscription_plan = 'free';
  state.units = [listing('one','self',false)];
  await app.loadLeadsPage();
  assert.equal(app.canShowAppPage('leads'),true);
  assert.equal(app.savedUnitListings().length,1);
  assert.equal(app.canPublishListings(),false);
  assert.match(app.listingPermissionMessage(state.units[0]),/upgrade/i);
  assert.equal(app.leads.items.length,0);
  assert.equal(state.contacts.length,1);
});

test('public links and badges use current visibility while the editor preserves the saved status',async () => {
  const {app,state} = fixture();
  // Evaluate the actual Alpine conditions on the portfolio and individual listing links.
  const links = [...html.matchAll(/<a x-show="([^"]+)"[^>]*href="available-units\.html"/g)];
  assert.equal(links.length,2);
  const visibility = row => links.map(([,rule]) => vm.runInNewContext(rule,{
    listing:row, savedUnitListings:app.savedUnitListings.bind(app), listingDisplayStatus:app.listingDisplayStatus.bind(app)
  }));
  const hidden = {...listing('hidden','self',true),listing_status:'published',public_visible:false};
  const unknown = {...listing('legacy','self',true),listing_status:'published'};
  state.units = [hidden,unknown,listing('draft','self',true)];
  await app.loadLeadsPage();
  for (const row of [hidden,unknown]) {
    assert.equal(app.listingStatusLabel(app.listingDisplayStatus(row)),'Hidden');
    assert.deepEqual(visibility(row),[false,false]);
  }
  app.editUnitListing(hidden);
  assert.equal(app.leads.listingForm.status,'published');

  const managed = {...listing('managed','ipm',false),listing_status:'published',public_visible:true};
  state.units.push(managed);
  app.subscription.subscription_plan = 'free';
  await app.loadLeadsPage();
  assert.equal(app.canPublishListings(),false);
  assert.equal(app.listingStatusLabel(app.listingDisplayStatus(managed)),'Published');
  assert.deepEqual(visibility(managed),[true,true]);
  assert.deepEqual(visibility(hidden),[true,false]);
  assert.equal(state.writes.length,0);
});

test('personal staff cannot publish after a parent permission or the publishing grant is removed',async () => {
  for (const flag of ['can_view_properties','can_view_units','can_publish_listings']) {
    const {app,state} = fixture('staff','landlord');
    state.units = [listing('one','self',true)];
    await app.loadLeadsPage();
    app.editUnitListing(state.units[0]);
    assert.equal(app.leads.listingFormOpen,true);
    app.permissions[flag] = false;
    await app.saveUnitListing();
    assert.equal(state.writes.length,0,flag);
    await app.loadLeadsPage();
    assert.equal(app.savedUnitListings().length,0,flag);
  }
});

for (const [actor,role,staffType,scope] of [
  ['personal staff','staff','landlord','self'],['IPM','staff','freelancer','ipm'],
  ['PMC leader','management_leader',null,'pmc'],['PMC staff','management_staff',null,'pmc']
]) {
  test(actor+' can publish the assigned listing without accessing lead contacts',async () => {
    const {app,state} = fixture(role,staffType);
    if (role==='management_staff') assert.ok(await app.loadManagementStaffPermissions('actor'));
    state.units = [listing('one',scope,true)];
    await app.loadLeadsPage();
    app.editUnitListing(state.units[0]);
    app.leads.listingForm.status = 'published';
    await app.saveUnitListing();
    assert.deepEqual(state.writes.map(row=>[row.p_unit_id,row.p_status]),[['one','published']]);
    assert.equal(state.contacts.length,0);
  });
}

test('PMC staff need publishing permission from both the landlord and the company',async () => {
  for (const revoked of ['owner','staff']) {
    const {app,state} = fixture('management_staff');
    state[revoked].can_publish_listings = false;
    assert.ok(await app.loadManagementStaffPermissions('actor'));
    assert.equal(app.permissions.can_publish_listings,false);
  }
});
