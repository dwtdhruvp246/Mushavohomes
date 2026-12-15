'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const program = new vm.Script(source + '\nmushavoApp()');

function fixture(role = 'staff', withFile = true) {
  const inserts = [], uploads = [], switches = [], prompts = [];
  const input = {value:'', files:[]};
  const pdf = {name:'A-only.pdf',type:'application/pdf',size:1200};
  const db = {
    rpc(name, args) {
      assert.equal(name, 'switch_staff_landlord');
      switches.push(args.p_landlord_id);
      return {error:db.switchError};
    },
    from(table) {
      assert.equal(table, 'leases');
      return {insert(row) {
        inserts.push(row);
        return {select() {return this;}, async single() {
          await db.beforeReply?.();
          return {error:db.insertError, data:{...row, id:'created', ...db.reply}};
        }};
      }};
    }
  };
  const app = program.runInNewContext({window:{supabase:{createClient:()=>db}}});
  const state = app.tenantLease;
  const context = role === 'management_leader' ? app.managementContext : app.staffContext;
  context.activeLandlordId = 'A';
  context.relationships = ['A','B'].map(landlord_id => ({
    landlord_id, status:'approved', all_properties:true, can_add_properties:true, can_view_properties:true,
    can_view_tenants:true, can_view_units:true, can_view_leases:true, can_create_leases:true,
    can_upload_lease_documents:true, can_view_lease_documents:true
  }));
  const profile = {role, id:role === 'landlord' ? 'A' : 'editor', staff_type:'freelancer', landlord_id:'A'};
  Object.assign(app, {
    profile, user:{id:profile.id}, currentPage:'leases', currentShell:'app', $refs:{leaseDocumentInput:input},
    permissions:app.permissionStateFromRow(context.relationships[0]),
    requestConfirm:async prompt => {prompts.push(prompt); return db.confirm !== false;},
    refreshCurrentPagePreservingView() {}, loadDashboardData() {}, loadTenantLeaseData() {}, loadPropertyUnitData() {},
    async uploadLeaseDocument(lease, file) {
      uploads.push([lease.landlord_id,file.name]);
      if (db.uploadError) throw db.uploadError;
      await db.onUpload?.();
    }
  });
  for (const owner of ['A','B']) {
    state.properties.push({id:'p'+owner,landlord_id:owner});
    state.units.push({id:'u'+owner,property_id:'p'+owner,status:'vacant',monthly_rent:750});
    state.tenants.push({id:'t'+owner,landlord_id:owner,profile_id:'r'+owner,invite_accepted:true});
  }
  // A successful switch clears all selections and reloads only the destination portfolio.
  const {properties, units, tenants} = state;
  app.refreshCurrentPagePreservingView = () => {
    const owner = app.currentLandlordId();
    state.properties = properties.filter(row => row.landlord_id === owner);
    state.units = units.filter(row => row.property_id === 'p'+owner);
    state.tenants = tenants.filter(row => row.landlord_id === owner);
  };
  const fill = owner => Object.assign(state.leaseForm, {
    propertyId:'p'+owner, unitId:'u'+owner, tenantId:'t'+owner,
    startDate:'2027-01-01', endDate:'2027-12-31', rent:750, depositAmount:300, depositPaid:true
  });
  app.startLeaseDraft();
  fill('A');
  if (withFile) {
    input.value = pdf.name;
    input.files = [pdf];
    app.handleLeaseDocumentSelection({target:input}, 'new');
    assert.equal(state.leaseForm.documentFile, pdf);
  }
  const change = () => role === 'management_leader' ? app.switchManagementLandlord('B') : app.switchStaffLandlord('B');
  return {app, state, db, input, pdf, fill, inserts, uploads, switches, prompts, change};
}

function cleared({state, input}) {
  assert.equal(state.showLeaseForm, false);
  const f = state.leaseForm;
  assert.deepEqual([f.tenantId,f.propertyId,f.unitId,f.startDate,f.endDate,f.rent,f.depositAmount,f.depositPaid,f.documentFile],
    ['','','','','',0,0,false,null]);
  assert.equal(input.value, '');
}

for (const role of ['staff','management_leader']) {
  test(role + ' keeps the lease on cancellation and starts clean after switching', async () => {
    const f = fixture(role);
    f.db.confirm = false;
    assert.equal(await f.change(), false);
    assert.equal(f.prompts.length, 1);
    assert.equal(f.switches.length, 0);
    assert.equal(f.app.currentLandlordId(), 'A');
    assert.equal(f.state.leaseForm.documentFile, f.pdf);
    assert.equal(f.input.value, f.pdf.name);
    assert.equal(f.state.leaseForm.depositAmount, 300);
    f.db.confirm = true;
    assert.equal(await f.change(), true);
    cleared(f);
    assert.equal(f.app.currentLandlordId(), 'B');
    f.app.startLeaseDraft();
    f.fill('B');
    await f.app.addLeaseFromPage();
    assert.deepEqual(f.inserts.map(r => [r.landlord_id,r.unit_id,r.tenant_id]), [['B','uB','tB']]);
    assert.deepEqual(f.uploads, []);
  });
}

test('Failed IPM switch preserves the original draft and PDF for the original landlord', async () => {
  const f = fixture();
  f.db.switchError = {message:'Offline'};
  assert.equal(await f.change(), false);
  assert.deepEqual(f.switches, ['B']);
  assert.equal(f.app.currentLandlordId(), 'A');
  assert.equal(f.input.value, f.pdf.name);
  await f.app.addLeaseFromPage();
  assert.deepEqual(f.uploads, [['A',f.pdf.name]]);
});

test('A single confirmation covers both property and lease drafts', async () => {
  const f = fixture();
  f.app.startAddProperty();
  assert.equal(await f.change(), true);
  assert.equal(f.prompts.length, 1);
  const text = f.prompts[0].title + ' ' + f.prompts[0].message;
  assert.match(text, /property/i);
  assert.match(text, /lease/i);
  assert.equal(f.app.propertyUnit.showPropertyForm, false);
  cleared(f);
});

test('Cancelling Add Lease clears the browser input and the full draft', () => {
  const f = fixture();
  f.app.cancelLeaseDraft();
  cleared(f);
});

for (const [reason, mutate] of [
  ['different user', f => {f.app.profile.id = 'other';}],
  ['landlord changed outside the switcher', f => {f.app.profile.landlord_id = 'B'; f.fill('B');}],
  ['another landlord’s tenant', f => {f.state.leaseForm.tenantId = 'tB';}],
  ['a unit outside the chosen property', f => {f.state.leaseForm.unitId = 'uB';}],
  ['another landlord’s property and unit', f => {f.fill('B'); f.state.leaseForm.tenantId = 'tA';}],
  ['revoked lease creation', f => {f.app.permissions.can_create_leases = false;}],
  ['revoked upload permission', f => {f.app.permissions.can_upload_lease_documents = false;}]
]) {
  test('No lease or PDF is submitted with ' + reason, async () => {
    const f = fixture();
    mutate(f);
    await f.app.addLeaseFromPage();
    assert.equal(f.inserts.length, 0);
    assert.equal(f.uploads.length, 0);
    assert.equal(f.state.saving, false);
  });
}

test('A returned lease for another owner cannot receive the original PDF', async () => {
  const f = fixture();
  f.db.reply = {landlord_id:'B'};
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length, 1);
  assert.deepEqual(f.uploads, []);
});

test('A context change during creation blocks PDF upload', async () => {
  const f = fixture();
  f.db.beforeReply = () => {f.app.profile.landlord_id = 'B';};
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length, 1);
  assert.deepEqual(f.uploads, []);
});

for (const stage of ['beforeReply','onUpload']) {
  test('No switch or duplicate submission during ' + stage, async () => {
    const f = fixture();
    const entered = Promise.withResolvers(), finish = Promise.withResolvers();
    f.db[stage] = () => {entered.resolve(); return finish.promise;};
    const pending = f.app.addLeaseFromPage();
    await entered.promise;
    assert.equal(await f.change(), false);
    const again = f.app.addLeaseFromPage();
    finish.resolve();
    await Promise.all([pending, again]);
    assert.equal(f.inserts.length, 1);
    assert.deepEqual(f.uploads, [['A',f.pdf.name]]);
    assert.deepEqual(f.switches, []);
    assert.equal(f.state.saving, false);
  });
}

test('Rejected insertion leaves the PDF available for a same-owner retry', async () => {
  const f = fixture();
  f.db.insertError = {message:'Rejected'};
  await f.app.addLeaseFromPage();
  assert.equal(f.state.showLeaseForm, true);
  assert.equal(f.state.leaseForm.documentFile, f.pdf);
  assert.equal(f.input.value, f.pdf.name);
  assert.equal(f.uploads.length, 0);
  f.db.insertError = null;
  await f.app.addLeaseFromPage();
  assert.deepEqual(f.uploads, [['A',f.pdf.name]]);
  cleared(f);
});

test('After insertion, failed upload directs the user to Save PDF without recreating the lease', async () => {
  const f = fixture();
  f.db.uploadError = new Error('Offline');
  await f.app.addLeaseFromPage();
  assert.match(f.state.formError, /Save PDF/i);
  cleared(f);
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length, 1);
  assert.equal(f.uploads.length, 1);
});

test('An owner may still create a lease without a PDF', async () => {
  const f = fixture('landlord', false);
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length, 1);
  assert.equal(f.inserts[0].landlord_id, 'A');
  assert.equal(f.inserts[0].deposit_paid, true);
  assert.deepEqual(f.uploads, []);
  cleared(f);
});

test('A refresh keeps the draft for the same landlord and removes it after an automatic change', () => {
  const f = fixture();
  f.app.clearMismatchedLeaseDraft();
  assert.equal(f.state.leaseForm.documentFile, f.pdf);
  f.app.profile.landlord_id = 'B';
  f.app.clearMismatchedLeaseDraft();
  cleared(f);
  assert.equal(f.inserts.length, 0);
});

test('A company leader sees choices only for the active landlord', () => {
  const f = fixture('management_leader');
  assert.deepEqual([...f.app.tenantsAvailableForLease()].map(row => row.id), ['tA']);
  assert.deepEqual([...f.app.propertiesForLeaseForm()].map(row => row.id), ['pA']);
  f.state.leaseForm.propertyId = '';
  assert.deepEqual([...f.app.vacantUnitsForLeaseForm()].map(row => row.id), ['uA']);
});

test('Removing the PDF clears the input and allows a lease with no attachment', async () => {
  const f = fixture();
  f.app.removeLeaseDraftPdf();
  assert.equal(f.input.value,'');
  assert.equal(f.state.leaseForm.documentFile,null);
  await f.app.addLeaseFromPage();
  assert.deepEqual(f.uploads,[]);
  assert.equal(f.inserts.length,1);
});

test('A delayed file selection from an old control cannot replace a new draft attachment', async () => {
  const f = fixture();
  await f.change();
  f.app.startLeaseDraft();
  f.fill('B');
  const other = {name:'B-only.pdf',type:'application/pdf',size:100};
  const current = {value:other.name,files:[other]};
  f.app.$refs.leaseDocumentInput = current;
  f.app.handleLeaseDocumentSelection({target:current},'new');
  f.app.handleLeaseDocumentSelection({target:f.input},'new');
  await f.app.addLeaseFromPage();
  assert.deepEqual(f.uploads,[['B',other.name]]);
});

test('An outstanding landlord change blocks a concurrent save', async () => {
  const f = fixture();
  const done = Promise.withResolvers();
  f.db.rpc = () => done.promise;
  const pending = f.change();
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length,0);
  assert.equal(f.state.leaseForm.documentFile,f.pdf);
  done.resolve({error:null});
  assert.equal(await pending,true);
  cleared(f);
});

test('Loss of upload access after the lease insert never sends the PDF', async () => {
  const f = fixture();
  f.db.beforeReply = () => {f.app.permissions.can_upload_lease_documents=false;};
  await f.app.addLeaseFromPage();
  assert.equal(f.inserts.length,1);
  assert.deepEqual(f.uploads,[]);
  assert.match(f.state.formError,/Save PDF/);
  cleared(f);
});

test('Invalid or oversized PDFs cannot leave a previous attachment queued', () => {
  const f = fixture();
  for (const file of [{name:'old.txt',type:'text/plain',size:100},{...f.pdf,size:21000000}]) {
    f.input.value=file.name;
    f.input.files=[file];
    f.app.handleLeaseDocumentSelection({target:f.input},'new');
    assert.equal(f.input.value,'');
    assert.equal(f.state.leaseForm.documentFile,null);
    assert.match(f.state.error,/PDF/);
  }
});
