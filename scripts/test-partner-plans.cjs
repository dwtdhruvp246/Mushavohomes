// Real admin forms, disposable records and intercepted writes.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');
const html = readFileSync(join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(body => body.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');
const routes = [
  ['ipm','staffLimitForm','openAdminStaffLimit','applyStaffPlanStatusSelection','saveAdminStaffLimit'],
  ['ipm','freelancerForm','openAdminFreelancerEdit','applyFreelancerPlanStatusSelection','saveFreelancerProfile'],
  ['pmc','managementLimitForm','openManagementLimit','applyManagementPlanStatusSelection','saveManagementLimit'],
  ['pmc','managementAddForm','openManagementEdit','applyManagementAddPlanStatusSelection','saveManagementProfile']
];

function fixture(role, [type,key,open,apply,save], pending = false, overrides = {}) {
  const ipm = type === 'ipm';
  const terms = ipm
    ? {staff_max_landlords:51, staff_max_properties_per_landlord:43, staff_subscription_status:'trial',staff_subscription_expires_at:'2035-05-03'}
    : {max_landlords:45,max_properties:410,max_staff:70,subscription_status:'trial',subscription_expires_at:'2035-05-03'};
  Object.assign(terms, overrides);
  const row = {...terms, id:pending ? null : 'partner', accepted:!pending, country_id:'zw', email:'partner@example.invalid',
    full_name:'Partner', company_name:'Company', leader_name:'Leader', role:'staff', staff_type:'freelancer'};
  if (pending) Object.assign(row,{invite_id:'invitation',metadata:{...terms,extra:'keep'}});
  const account = pending ? {id:row.invite_id,metadata:{...row.metadata},used:false} : {...row};
  const writes = [], decisions = [];
  let accept = false;
  const database = {from(table) {
    let payload, matched = true;
    return {
      insert(changes) { payload = changes; return this; },
      update(changes) { payload = changes; return this; },
      eq(key,value) {
        const actual = key.startsWith('metadata->>') ? String(account.metadata[key.slice(11)]) : account[key];
        matched &&= actual === value;
        return this;
      },
      is(key,value) {
        const actual = key.startsWith('metadata->>') ? account.metadata[key.slice(11)] : account[key];
        matched &&= (actual ?? null) === value;
        return this;
      },
      select() { return this; },
      async single() {
        if (!matched) return {data:null,error:{code:'PGRST116'}};
        writes.push({table,payload});
        Object.assign(account,payload);
        return {data:{id:account.id}};
      },
      then(resolve,reject) { return this.single().then(resolve,reject); }
    };
  }};
  const app = client.runInNewContext({window:{supabase:{createClient:()=>database}}});
  Object.assign(app,{profile:{id:'actor',role,country_ids:['zw'],country_id:'zw'},
    confirmRecentSignIn:async()=>true,loadSuperAdminData(){},generateSecureToken:()=>'test',buildInviteLink:()=>'',
    requestConfirm:async opts=>{decisions.push(opts);return accept;}});
  app.admin.countries = [{id:'zw',code:'ZW',name:'Zimbabwe'}];
  app[open](row);
  const form = app.admin[key];
  const select = choice => { form.planStatus = choice; app[apply](); };
  return {app,account,form,decisions,writes,select,allow:()=>{accept=true;},save:()=>app[save]()};
}

for (const role of ['super_admin','admin_staff']) {
  for (const route of routes) {
    const ipm = route[0] === 'ipm';
    const columns = ipm ? ['staff_max_landlords','staff_max_properties_per_landlord'] : ['max_landlords','max_properties','max_staff'];
    const limits = ipm ? [51,43] : [45,410,70];
    const status = ipm ? 'staff_subscription_status' : 'subscription_status';
    const label = role+' '+route[1];
    for (const pending of route[1]==='managementLimitForm' ? [false] : [false,true]) {
      test(label+' keeps negotiated terms on status change for '+(pending?'an invitation':'an active account'), async () => {
        const f = fixture(role,route,pending);
        assert.equal(f.form.planStatus,'custom:trial');
        f.select('custom:active');
        await f.save();
        assert.equal(f.app.admin.formError,'');
        assert.equal(f.writes.length,1);
        const result = pending ? f.account.metadata : f.account;
        assert.deepEqual(columns.map(key=>result[key]),limits);
        assert.equal(result[status],'active');
        assert.equal(result[status.replace('status','expires_at')],'2035-05-03');
        if (pending) assert.equal(result.extra,'keep');
        assert.equal(f.decisions.length,0);
      });
    }
    test(label+' restores a draft, confirms each reduction and applies it once',async () => {
      const f = fixture(role,route);
      f.form.maxLandlords = 0;
      f.select('growth:active');
      assert.equal(f.form.maxLandlords,ipm ? 15 : 12);
      f.select('custom:active');
      assert.equal(f.form.maxLandlords,0);
      const other = ipm ? 'maxPropertiesPerLandlord' : 'maxProperties';
      f.form[other] = limits[1]-1;
      if (!ipm) f.form.maxStaff = 69;
      await f.save();
      assert.equal(f.writes.length,0);
      assert.equal(f.decisions.length,1);
      for (const amount of [...limits,0,limits[1]-1,...(ipm?[]:[69])]) assert.ok(f.decisions[0].message.includes(String(amount)));
      assert.equal(f.app.admin.saving,false);
      f.allow();
      await Promise.all([f.save(),f.save()]);
      assert.equal(f.writes.length,1);
      assert.equal(f.account[columns[0]],0);
      assert.equal(f.account[columns[1]],limits[1]-1);
    });
    test(label+' rejects blank limits, changed targets and stale negotiated terms',async () => {
      const f = fixture(role,route);
      f.form.maxLandlords = '';
      await f.save();
      assert.ok(f.app.admin.formError);
      f.form.maxLandlords = limits[0];
      f.account[columns[0]]++;
      await f.save();
      assert.match(f.app.admin.formError,/Refresh/);
      assert.equal(f.writes.length,0);
      const other = fixture(role,route);
      other.form.maxLandlords = 0;
      other.app.requestConfirm = async () => { other.app.admin.selectedRow = {id:'other'}; return true; };
      await other.save();
      assert.equal(other.writes.length,0);
    });
  }
}

for (const role of ['super_admin','admin_staff']) {
  for (const route of routes) {
    const status = route[0]==='ipm' ? 'staff_subscription_status' : 'subscription_status';
    const expires = status.replace('status','expires_at');
    const label = role+' '+route[1];
    test(label+' requires a chosen and confirmed partner trial end date',async () => {
      const f = fixture(role,route,false,{[status]:'active',[expires]:'2035-05-03'});
      f.select('custom:trial');
      assert.equal(f.form.expiresAt,'');
      for (const bad of ['', '2099-12-31', '2001-01-01', '2030-02-30']) {
        f.form.expiresAt = bad;
        await f.save();
        assert.ok(f.app.admin.formError);
      }
      assert.equal(f.decisions.length,0);
      assert.equal(f.writes.length,0);
      const end = f.app.toDateInputValue(f.app.addDaysIso(15));
      f.form.expiresAt = end;
      f.select('custom:active');
      assert.equal(f.form.expiresAt,'2035-05-03');
      f.select('custom:trial');
      assert.equal(f.form.expiresAt,end);
      f.form.maxLandlords = 1;
      await f.save();
      assert.equal(f.decisions.length,1);
      assert.ok(f.decisions[0].message.includes(end));
      assert.match(f.decisions[0].message,/Landlord limit/);
      assert.equal(f.writes.length,0);
      f.allow();
      await f.save();
      assert.equal(f.account[status],'trial');
      assert.equal(f.account[expires],end);
    });
    test(label+' blocks a trial on a legacy suspended account and preserves unchanged trial notes',async () => {
      const f = fixture(role,route,false,{[status]:'suspended'});
      f.select('custom:trial');
      f.form.expiresAt = f.app.toDateInputValue(f.app.addDaysIso(10));
      f.allow();
      await f.save();
      assert.match(f.app.admin.formError,/suspension/);
      assert.equal(f.writes.length,0);
      assert.equal(f.decisions.length,0);
      assert.equal(f.account[status],'suspended');
      const unchanged = fixture(role,route);
      unchanged.form.notes = 'Internal reminder';
      await unchanged.save();
      assert.equal(unchanged.decisions.length,0);
      assert.equal(unchanged.account[status],'trial');
      assert.equal(unchanged.account[expires],'2035-05-03');
    });
    if (route[1]==='managementLimitForm') continue;
    test(label+' rejects a stale invite if another admin supplied a missing term',async () => {
      const f = fixture(role,route,true);
      delete f.app.admin.selectedRow.metadata[expires];
      f.app.admin.selectedRow[expires] = null;
      f.account.metadata[expires] = '2041-08-09';
      f.select('custom:active');
      await f.save();
      assert.match(f.app.admin.formError,/Refresh/);
      assert.equal(f.writes.length,0);
    });
  }

  for (const ipm of [true,false]) test(role+' reviews a new '+(ipm?'IPM':'PMC')+' trial invitation before creating it',async () => {
    const f = fixture(role,ipm ? routes[1] : routes[3]);
    f.app.openAdminModal(ipm ? 'freelancer-add' : 'management-add');
    const form = ipm ? f.app.admin.freelancerForm : f.app.admin.managementAddForm;
    Object.assign(form,{countryId:'zw',email:'new@example.invalid'});
    if (ipm) {
      form.planStatus='pro:trial';
      f.app.applyFreelancerPlanStatusSelection();
    }
    const create = () => ipm ? f.app.createFreelancerInvite() : f.app.createManagementInvite();
    assert.equal(form.expiresAt,'');
    await create();
    assert.ok(f.app.admin.formError);
    form.expiresAt='2099-12-31';
    await create();
    assert.equal(f.decisions.length,0);
    const end = f.app.toDateInputValue(f.app.addDaysIso(28));
    form.expiresAt = end;
    await create();
    assert.ok(f.decisions[0].message.includes(end));
    assert.equal(f.writes.length,0);
    f.allow();
    await create();
    assert.equal(f.writes.length,1);
    const metadata = f.writes[0].payload.metadata;
    assert.equal(ipm ? metadata.staff_subscription_expires_at : metadata.subscription_expires_at,end);
  });
}
