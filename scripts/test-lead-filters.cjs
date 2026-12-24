// Isolated Leads reads. Resolve individual list and unit queries in any order.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');

function fixture(role='landlord') {
  const leads = [], units = [];
  const db = {rpc(method,args) {
    const gate = Promise.withResolvers();
    if (method === 'get_listing_leads') leads.push({...gate,status:args.p_status,
      resolve:result=>gate.resolve({...result,data:result.data?.map((row,i)=>({
        lead_id:'fixture-'+i,landlord_id:role==='landlord'?'member':'owner',property_id:'site',...row
      }))})});
    else {
      assert.equal(method,'get_manageable_listing_units');
      units.push(gate);
    }
    return gate.promise;
  }};
  const app = client.runInNewContext({window:{supabase:{createClient:()=>db}}});
  Object.assign(app,{user:{id:'member'},profile:{id:'member',role},currentShell:'app',currentPage:'leads'});
  // Simulate explicit CRM access independently of publishing authority.
  if (role==='staff') Object.assign(app.profile,{landlord_id:'owner',staff_type:'landlord'});
  if (['staff','management_leader'].includes(role)) Object.assign(app.permissions,{
    can_view_properties:true,can_view_units:true,can_manage_leads:true,all_properties:true
  });
  if (role === 'management_leader') app.managementContext.relationships = [{
    status:'approved', landlord_id:'owner', all_properties:true, can_view_properties:true,
    can_view_units:true, can_publish_listings:true, can_manage_leads:true
  }];
  function start(status) {
    app.leads.filterStatus = status;
    const pending = app.loadLeadsPage();
    const list = leads.at(-1);
    assert.equal(list.status,status || null);
    return {list,unit:units.at(-1),pending};
  }
  return {app,start,units};
}

test('lead cards count requests separately from scheduled viewings for both pages and return zero for an empty result',async () => {
  const {app,start} = fixture();
  const cards = [...html.matchAll(/x-text="leadStats\(\)\.(\w+)"/g)].map(m=>m[1]);
  const values = () => cards.map(k => app.leadStats()[k]);
  const first = start('');
  first.unit.resolve({data:[]});
  first.list.resolve({data:['new','new','viewing_requested','viewing_scheduled','follow_up','follow_up','follow_up','converted','lost'].map(status=>({status}))});
  await first.pending;
  assert.deepEqual(values(),[2,1,3,1,2,1,3,1]);
  const empty = start('lost');
  assert.equal(app.leads.items.length,0);
  empty.list.resolve({data:[]});
  empty.unit.resolve({data:[]});
  await empty.pending;
  assert.deepEqual(values(),Array(8).fill(0));
});

test('new → follow up → new rejects an earlier same-filter response, late units and a superseded error',async () => {
  const {app,start} = fixture();
  const first = start('new');
  first.list.resolve({data:[{lead_id:'old'}]});
  const second = start('follow_up');
  const latest = start('new');
  second.list.reject(Error('Offline'));
  second.unit.resolve({data:[]});
  await second.pending;
  assert.equal(app.leads.loading,true);
  assert.equal(app.leads.error,'');
  latest.unit.resolve({data:[{unit_id:'current',landlord_id:'member'}]});
  latest.list.resolve({data:[{lead_id:'latest'}]});
  await latest.pending;
  first.unit.resolve({data:[{unit_id:'obsolete',landlord_id:'member'}]});
  await first.pending;
  assert.equal(app.leads.items[0].lead_id,'latest');
  assert.equal(app.leads.units[0].unit_id,'current');
  assert.equal(app.leads.loading,false);
  assert.equal(app.leads.error,'');
});

test('a matching refresh preserves the last snapshot, a failed filter never shows mismatched rows and retry works',async () => {
  const {app,start,units} = fixture('staff');
  const first = start('new');
  first.list.resolve({data:[{lead_id:'previous'}]});
  await first.pending;
  const slow = start('new');
  assert.equal(app.leads.items[0].lead_id,'previous');
  const failed = start('lost');
  assert.equal(app.leads.items.length,0);
  failed.list.resolve({error:{message:'internal details'}});
  await failed.pending;
  slow.list.resolve({data:[{lead_id:'late'}]});
  await slow.pending;
  assert.equal(app.leads.error,'Listing leads could not be loaded.');
  assert.equal(app.leads.loading,false);
  assert.equal(app.leads.items.length,0);
  assert.equal(app.leads.loadedStatus,null);
  const retry = start('lost');
  retry.list.resolve({data:[{lead_id:'retry'}]});
  await retry.pending;
  assert.equal(app.leads.items[0].lead_id,'retry');
  assert.equal(app.leads.error,'');
  assert.equal(units.length,0);
});

test('leaving Leads or changing member, portfolio or permissions invalidates pending reads',async () => {
  for (const change of [
    app => app.navigationToken++,
    app => app.currentPage = 'dashboard',
    app => app.currentShell = 'login',
    app => app.profile.id = 'replacement',
    app => app.user.id = 'different',
    app => app.profile.role = 'management_staff',
    app => app.managementContext.activeLandlordId = 'other',
    app => app.permissions.property_ids = ['replacement'],
    app => app.profile.country_ids = ['different'],
    app => app.managementContext.relationships[0].can_publish_listings = false,
    app => app.permissions.can_publish_listings = false
  ]) {
    const {app,start} = fixture('management_leader');
    app.managementContext.activeLandlordId = 'owner';
    app.permissions.can_publish_listings = true;
    const read = start('new');
    change(app);
    read.list.resolve({data:[{lead_id:'old'}]});
    read.unit.resolve({data:[{unit_id:'old'}]});
    await read.pending;
    assert.equal(app.leads.loading,false);
    assert.equal(app.leads.error,'');
    assert.equal(app.leads.items.length+app.leads.units.length,0);
  }
});

test('signing out cancels a delayed read even if the same account signs back in',async () => {
  const {app,start,units} = fixture();
  const read = start('new');
  app.leads.listingFormOpen = true;
  app.leads.listingForm.title = 'Private draft';
  const {profile,user,currentPage,currentShell} = app;
  app.resetSessionState();
  assert.equal(app.leads.filterStatus,'');
  assert.equal(app.leads.listingFormOpen,false);
  assert.equal(app.leads.listingForm.title,'');
  await app.loadLeadsPage();
  assert.equal(units.length,1,'no signed-out reads');
  Object.assign(app,{profile,user,currentPage,currentShell});
  app.leads.filterStatus = 'new';
  read.list.resolve({data:[{lead_id:'old'}]});
  read.unit.resolve({data:[{unit_id:'old'}]});
  await read.pending;
  assert.equal(app.leads.items.length+app.leads.units.length,0);
});

test('listing labels follow the building location, rents keep their recorded currency and staff see only assigned markets', async () => {
  const {app,start} = fixture('admin_staff');
  Object.assign(app.profile, {country_id:'zw',country_ids:['my']});
  app.publicCountries = [{id:'zw',name:'Zimbabwe',currency_code:'USD'},{id:'my',name:'Malaysia',currency_code:'MYR'}];
  const unit = {unit_id:'unit',country_id:'my',property_name:'Court',unit_number:'1',monthly_rent:20,currency_code:'ZAR'};
  const read = start('');
  read.unit.resolve({data:[unit,{...unit,unit_id:'other',country_id:'zw'}]});
  read.list.resolve({data:[{...unit,lead_id:'lead',status:'new'},{country_id:'zw',status:'new'}]});
  await read.pending;
  assert.equal(app.leads.units.length,1);
  assert.equal(app.canPublishListingUnit({...unit,publishing_scope:'self',can_publish:true}),false);
  assert.equal(app.leadStats().new,1);
  assert.equal(app.listingUnitLabel(app.leads.units[0]),'Court / Unit 1 · Malaysia');
  assert.equal(app.listingUnitLabel(app.leads.items[0]),'Court / Unit 1 · Malaysia');
  assert.equal(app.listingAskingRent(unit),'ZAR 20.00');
  assert.match(app.listingAskingRent({...unit,currency_code:'XXX'}),/currency unrecorded/);
});
