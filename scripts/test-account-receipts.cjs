// Exercise the real client and PDF writer with synthetic payments only.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { jsPDF } = require('jspdf');
const html = fs.readFileSync(require.resolve('../client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(x => x[1]).find(s => s.includes('function mushavoApp()'));

function fixture(role) {
  const fees = [{
    id:'ae197791-ad62-4432-93b7-cc9fdef591ec', landlord_id:'a',
    amount_paid:'75.25', paid_at:'2026-12-31', period_start:'2026-12-01', period_end:'2026-12-31',
    ...(role === 'staff' ? {partner_type:'ipm', partner_staff_id:'user'} : {partner_type:'pmc', management_company_id:'company'})
  }];
  const rental = {
    id:'rent', lease_id:'lease', payment_date:'2027-01-01', receipt_number:'RR-100',
    amount_paid:310.25, payment_method:'cash', payment_purpose:'rent',
    leases:{ id:'lease', landlord_id:'a', tenants:{full_name:'Example Tenant'},
      units:{unit_number:'12', properties:{name:'Rose House'}} }
  };
  const tables = {payments:[rental], partner_payments:fees, partner_reconciliations:[],
    profiles:[{id:'a',full_name:'Example Landlord'}], management_companies:[]};
  const audit = [], files = [], queries = [];
  const db = {
    from(table) {
      queries.push(table);
      return {data:tables[table], select(){return this;}, order(){return this;}, in(){return this;},
        eq(k,v){ this.data=this.data.filter(row => row[k]===v); return this; },
        maybeSingle(){return {data:this.data[0] || null};}};
    },
    async rpc(name, args) { assert.equal(name,'record_audit_event'); audit.push(args); return {}; }
  };
  function PDF() {
    const doc = new jsPDF();
    doc.save = () => files.push(Buffer.from(doc.output('arraybuffer')).toString('latin1'));
    return doc;
  }
  const app = vm.runInNewContext(source+'\nmushavoApp()', {
    window:{supabase:{createClient:()=>db},jspdf:{jsPDF:PDF}}
  });
  app.profile = {role, id:'user', full_name:'Example Manager', staff_type:'freelancer'};
  app.managementContext.company = {id:'company', company_name:'Example Management Ltd'};
  app.permissions.can_view_finance = true;
  app.currentPage = 'finance';
  return {app,files,queries,audit,rental,fees};
}

test('partner receipts use the fee, the paying landlord and the correct individual or company', async () => {
  for (const role of ['staff','management_leader','management_staff']) {
    const {app,files,queries,audit,fees} = fixture(role);
    await app.loadFinanceData();
    const fee = app.finance.payments[0];
    await app.downloadReceipt(fee);
    assert.equal(app.finance.error,'');
    assert.equal(files.length,1);
    assert.equal(queries.at(-1),'partner_payments');
    assert.ok(!queries.includes('payments'));
    const text = files[0];
    for (const value of ['75.25','currency unrecorded','Example Landlord',fees[0].id,
      'Date: '+app.formatDate(new Date(2026,11,31)),app.formatDate(new Date(2026,11,1)),
      role === 'staff' ? 'Example Manager' : 'Example Management Ltd']) assert.ok(text.includes(value),value);
    assert.equal(audit.length,1);
    assert.equal(audit[0].p_action,'export');
    assert.equal(audit[0].p_target_table,'partner_payments');
    assert.equal(audit[0].p_target_id,fees[0].id);
    assert.equal(audit[0].p_landlord_id,'a');
    assert.equal(audit[0].p_details.source,'payment_receipt_pdf');

    // An outdated card may no longer have an accessible source record.
    fees.length = 0;
    await app.downloadReceipt(fee);
    assert.match(app.finance.error,/unavailable/);
    assert.equal(files.length,1);
    assert.equal(audit.length,1);
  }
});

test('rental receipts resolve the landlord by lease even if another owner is selected', async () => {
  for (const role of ['tenant','landlord']) {
    const {app,files,audit,rental} = fixture(role);
    if (role === 'tenant') {
      app.tenant.landlord = {id:'b',full_name:'Different Owner'};
      app.tenant.landlords = [app.tenant.landlord,{id:'a',full_name:'Example Landlord'}];
      await app.downloadReceipt(app.normalizePayment(rental));
    } else {
      app.profile = {role,id:'a',full_name:'Example Landlord'};
      await app.loadFinanceData();
      await app.downloadReceipt(app.finance.payments[0]);
    }
    assert.equal(files.length,1);
    for (const value of ['Example Landlord','Example Tenant','310.25','RR-100','Rose House',
        'Date: '+app.formatDate(new Date(2027,0,1))]) assert.ok(files[0].includes(value),value);
    assert.doesNotMatch(files[0],/Different Owner/);
    assert.equal(audit[0].p_target_table,'payments');
    assert.equal(audit[0].p_target_id,'rent');
    assert.equal(audit[0].p_landlord_id,'a');
  }
});
