const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(require.resolve('../client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');

function fixture(role, staffType, permissions = {}) {
  const unexpected = () => assert.fail('Restricted page requested private data or prompted for an action');
  const db = {from:unexpected, rpc:unexpected};
  const app = client.runInNewContext({window:{supabase:{createClient:()=>db}},sessionStorage:{setItem(){}}});
  Object.assign(app,{currentShell:'app',currentPage:'dashboard',user:{id:'viewer'},
    profile:{role,staff_type:staffType,id:'viewer',landlord_id:'owner'},
    permissions:app.permissionStateFromRow(permissions),requestConfirm:unexpected,confirmRecentSignIn:unexpected});
  return app;
}

for (const [role,type] of [['staff','landlord'],['staff','freelancer'],['management_staff','management']]) {
  test(type+' delegate can open the Staff explanation without access to the directory or actions',async () => {
    const app = fixture(role,type,{can_manage_staff:true});
    const member = {id:'previous',request_id:'request',accepted:true};
    Object.assign(app.staff,{members:[member],selectedMember:member,generatedInviteLink:'private',modal:'edit'});
    assert.equal(app.appNavItems().some(item=>item.page==='staff'),true);
    await app.navigate('staff');
    assert.equal(app.currentPage,'staff');
    assert.match(app.staff.error,role==='management_staff'?/Only the PMC leader/:/Only the landlord/);
    assert.equal(app.staff.members.length,0);
    assert.equal(app.staff.generatedInviteLink,'');
    assert.equal(app.staff.selectedMember,null);
    for (const method of ['openStaffInviteModal','openStaffPermissionsModal','openManagementPermissionsModal',
      'approveStaffRequest','rejectStaffRequest','approveManagementRequest','rejectManagementRequest',
      'unassignManagementPartner','createStaffInvite','regenerateLandlordCode','removeStaff']) {
      await app[method](member);
      assert.equal(app.staff.modal,'',method);
    }
    app.staff.selectedMember = member;
    await app.saveStaffPermissions();
    await app.saveManagementCompanyPermissions();
    assert.equal(app.staff.saving,false);
  });
}

test('personal staff with payment access cannot read or export private Finance records',async () => {
  const app = fixture('staff','landlord',{can_view_finance:true,can_view_payments:true});
  app.finance.payments = [{amount:100}];
  app.finance.reconciliations = [{management_fee:20}];
  await app.navigate('finance');
  assert.equal(app.currentPage,'finance');
  assert.match(app.finance.error,/Only the landlord/);
  assert.equal(app.finance.payments.length,0);
  assert.equal(app.finance.reconciliations.length,0);
  assert.equal(app.canViewPayments(),true);
  app.finance.payments = [{amount:200}];
  app.downloadFinanceCsv();
  await app.refreshCurrentPage();
  assert.equal(app.finance.payments.length,0);
});

test('the restricted explanations do not add navigation grants',() => {
  for (const role of ['staff','management_staff']) {
    const app = fixture(role,'landlord');
    for (const page of ['finance','staff']) {
      assert.equal(app.appNavItems().some(item=>item.page===page),false);
      assert.equal(app.isPageAllowed(page),false);
    }
  }
});
