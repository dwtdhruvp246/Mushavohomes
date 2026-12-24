// Exercise the real account handlers against temporary, in-memory enquiry records.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const html = readFileSync(require.resolve('../client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m=>m[1]).find(script=>script.includes('function mushavoApp()'));
const client = new vm.Script(source+'\nmushavoApp()');

function lead(owner='a',can_schedule=true) {
  return {landlord_id:owner, property_id:'site-'+owner, listing_id:'listing-'+owner, unit_id:'unit-'+owner,
    lead_id:'lead-'+owner, lead_name:'Visitor '+owner, can_schedule, status:'new', saved:false};
}

function grant(owner='a',changes={}) {
  return {management_company_id:'company',landlord_id:owner,status:'approved',all_properties:false,
    property_ids:['site-'+owner],can_view_properties:true,can_view_units:true,can_manage_leads:true,
    can_schedule_viewings:true,can_publish_listings:false,...changes};
}

function fixture(role='staff',initial=grant(),staffType='landlord') {
  const company = {id:'company',subscription_status:'active'};
  const profile = {id:role==='landlord'?'a':'actor',role,staff_type:staffType,landlord_id:'a',
    staff_subscription_status:'active'};
  const state = {rows:[lead()], units:[], requests:0, writes:[], prompts:[], owner:{...initial},
    employee:{...initial,staff_profile_id:profile.id,company}};
  const db = {
    rpc(name,args) {
      if (name==='get_manageable_listing_units') return {data:state.units};
      if (name==='get_listing_leads') {
        state.requests++;
        return {data:state.rows};
      }
      state.writes.push([name,args.p_lead_id]);
      return {data:'tenant-id'};
    },
    from(table) {
      const row = table==='management_staff_permissions'?state.employee:state.owner;
      return {select(){return this;},eq(){return this;},maybeSingle(){return {data:row};}};
    }
  };
  const app = client.runInNewContext({window:{supabase:{createClient:()=>db},
    prompt(label) {state.prompts.push(label);return label.includes('note')?'Call tomorrow':'2099-06-01 13:00';}
  }});
  state.confirm=app.requestConfirm;
  Object.assign(app,{profile,user:{id:profile.id},currentShell:'app',currentPage:'leads',$refs:{},
    subscription:{status:'active',subscription_plan:'growth',expires_at:'2099-01-01'},
    permissions:app.permissionStateFromRow(initial),
    requestConfirm:async()=>{state.prompts.push('Confirm');return true;}});
  if (role==='staff') Object.assign(app.staffContext,{activeLandlordId:'a',relationships:[initial]});
  if (role==='management_leader') Object.assign(app.managementContext,{activeLandlordId:'a',company,relationships:[initial]});
  return {app,state};
}

async function attemptActions(app,row) {
  await app.toggleLeadSaved(row);
  await app.promptScheduleLead(row);
  await app.promptLeadFollowup(row);
  await app.updateLeadStatus(row,{value:'follow_up'});
  await app.convertListingLead(row);
}

test('publishing permission never enables contact reads, scheduling or direct lead actions', async () => {
  for (const [role,type] of [['staff','landlord'],['staff','freelancer'],['management_leader'],['management_staff']]) {
    const {app,state} = fixture(role,grant('a',{can_publish_listings:true,can_manage_leads:false}),type);
    if (role==='management_staff') await app.loadManagementStaffPermissions('actor');
    await app.loadLeadsPage();
    assert.equal(state.requests,0,role);
    await attemptActions(app,state.rows[0]);
    assert.deepEqual(state.writes,[]);
    assert.deepEqual(state.prompts,[]);
  }
});

test('Manage leads permits follow-up and status changes without booking a viewing',async () => {
  const {app,state} = fixture('staff',grant('a',{can_schedule_viewings:false}),'freelancer');
  await app.loadLeadsPage();
  const row = app.leads.items[0];
  await app.promptScheduleLead(row);
  assert.deepEqual(state.prompts,[]);
  assert.equal(app.leadStatusOptions(row).some(item=>item.value==='viewing_scheduled'),false);
  await app.updateLeadStatus(row,{value:'viewing_scheduled'});
  assert.deepEqual(state.writes,[]);
  await app.toggleLeadSaved(row);
  await app.promptLeadFollowup(row);
  await app.updateLeadStatus(app.leads.items[0],{value:'follow_up'});
  assert.deepEqual(state.writes,[['toggle_listing_lead_saved','lead-a'],['add_listing_lead_followup','lead-a'],
    ['set_listing_lead_status','lead-a']]);
});

test('viewing permission requires an explicit per-lead decision and a real booking',async () => {
  const {app,state} = fixture();
  for (const flag of [false,null,'true',undefined]) {
    state.rows=[{...lead(),can_schedule:flag}];
    await app.loadLeadsPage();
    await app.promptScheduleLead(app.leads.items[0]);
  }
  assert.deepEqual(state.prompts,[]);
  state.rows=[lead()];
  await app.loadLeadsPage();
  const row=app.leads.items[0];
  await app.updateLeadStatus(row,{value:'viewing_scheduled'});
  await app.updateLeadStatus(row,{value:'converted'});
  assert.deepEqual(state.writes,[]);
  await app.promptScheduleLead(row);
  assert.deepEqual(state.writes,[['schedule_listing_viewing','lead-a']]);
});

test('a PMC leader can act across authorized owners without borrowing another property’s grant',async () => {
  const {app,state}=fixture('management_leader',grant('a',{can_manage_leads:false,can_schedule_viewings:false}));
  app.managementContext.relationships.push(grant('b'),grant('c',{can_schedule_viewings:false}));
  state.rows=[lead(),lead('b'),lead('c'),lead('d'),{...lead('b'),lead_id:'out',property_id:'other'}];
  await app.loadLeadsPage();
  assert.deepEqual(Array.from(app.leads.items,r=>r.lead_id),['lead-b','lead-c']);
  await app.promptScheduleLead(app.leads.items[1]);
  await app.promptScheduleLead(app.leads.items[0]);
  assert.deepEqual(state.writes,[['schedule_listing_viewing','lead-b']]);
});

test('PMC employees need both company and employee approval for each action',async () => {
  for (const party of ['owner','employee']) {
    for (const flag of ['can_manage_leads','can_schedule_viewings']) {
      const {app,state} = fixture('management_staff');
      state[party][flag]=false;
      assert.ok(await app.loadManagementStaffPermissions('actor'));
      await app.loadLeadsPage();
      assert.equal(state.requests,Number(flag==='can_schedule_viewings'));
      await app.promptScheduleLead(state.rows[0]);
      assert.deepEqual(state.writes,[]);
    }
  }
});

test('a pending conversion cannot survive a grant revocation or a replacement of its row',async () => {
  for (const change of ['grant','refresh']) {
    const {app,state}=fixture();
    app.requestConfirm=state.confirm;
    await app.loadLeadsPage();
    const original=app.leads.items[0];
    const response=app.convertListingLead(original);
    assert.equal(app.confirmDialog.open,true);
    if (change==='grant') app.permissions.can_manage_leads=false;
    else state.rows=[{...original}];
    await app.loadLeadsPage();
    if (change==='grant') {
      assert.equal(app.leads.items.length,0);
      assert.equal(state.requests,1);
    }
    assert.equal(app.confirmDialog.open,false);
    assert.equal(app.leads.confirming,null);
    app.resolveConfirm(true);
    await response;
    assert.equal(app.canActOnLead(original),false);
    await attemptActions(app,original);
    assert.deepEqual(state.writes,[]);
  }
});
