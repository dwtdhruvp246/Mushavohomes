'use strict';
// Use the actual client, invented accounts and in-memory CSV downloads.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(require.resolve('../client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(match => match[1]).find(script => script.includes('function mushavoApp()'));
const program = new vm.Script(source+'\nmushavoApp()');
const [first,second] = ['1','2'].map(n => n+'0000000-0000-4000-8000-000000001234');
const date = '2026-01-12';

function fixture(role = 'landlord') {
  const partner = role !== 'landlord';
  const kind = role === 'staff' ? 'ipm' : 'pmc';
  const actor = partner ? 'manager' : 'owner';
  const profiles = [first,second].map(id => ({id,full_name:'Same name',email:id+'@example.invalid'}));
  const rows = {payments:[],partner_payments:[],profiles,partner_reconciliations:[]};
  for (const [i,id] of [first,second].entries()) {
    const property = {id,name:'Terrace',address:'Private address'};
    const lease = {id:'lease'+i,landlord_id:actor,tenants:{full_name:'Resident '+i},
      units:{unit_number:'12',properties:property}};
    rows.payments.push({id:'rent'+i,receipt_number:'receipt'+i,payment_date:date,amount_paid:i ? 700 : 500,
      payment_method:'cash',payment_purpose:'rent',leases:lease});
    const scope = {partner_type:kind,landlord_id:id,partner_staff_id:'manager',management_company_id:'company'};
    rows.partner_payments.push({...scope,id:'fee'+i,paid_at:date,amount_paid:i ? 70 : 50,
      notes:'Fee '+i,period_start:date,period_end:date});
    rows.partner_reconciliations.push({...scope,id:'statement'+i});
  }
  const downloads = [], audit = [], reads = [];
  const db = {
    from(table) {
      reads.push(table);
      const data = rows[table] || [], conditions = [];
      return {
        select(){return this;},order(){return this;},
        eq(key,value){conditions.push(row=>row[key]===value);return this;},
        in(key,values){conditions.push(row=>values.includes(row[key]));return this;},
        async then(resolve) {
          const filtered = data.filter(row=>conditions.every(check=>check(row)));
          await db.hold?.(table);
          resolve({data:filtered});
        }
      };
    },
    rpc(name,args) { assert.equal(name,'record_audit_event'); audit.push(args); return {}; }
  };
  const app = program.runInNewContext({
    window:{supabase:{createClient:()=>db}},Blob,
    URL:{createObjectURL(blob){downloads.push(blob);return 'blob:test';},revokeObjectURL(){}},
    document:{createElement:()=>({click(){},remove(){}}),body:{appendChild(){}}}
  });
  const relationships = profiles.map(landlord=>({landlord_id:landlord.id,landlord,status:'approved'}));
  Object.assign(app,{profile:{id:actor,role,staff_type:'freelancer'},user:{id:actor},currentPage:'finance'});
  app.managementContext.company = {id:'company'};
  app.staffContext.relationships = app.managementContext.relationships = relationships;
  app.permissions.can_view_finance = true;
  return {app,db,rows,downloads,audit,reads};
}

for (const role of ['landlord','staff','management_leader','management_staff']) {
  test(role+' separates matching labels in filters, row counts, totals, chart and CSV',async () => {
    const {app,rows,reads,downloads,audit} = fixture(role);
    const partner = role!=='landlord', values = partner ? [50,70] : [500,700];
    if (partner) rows.partner_payments.push({...rows.partner_payments[0],id:'foreign',partner_staff_id:'other',management_company_id:'other'});
    await app.loadFinanceData();
    assert.ok(!reads.includes(partner?'payments':'partner_payments'));
    assert.deepEqual([...app.financePropertyOptions()].sort(),[first,second]);
    assert.equal(app.filteredFinanceSummary().totalRevenue,values[0]+values[1]);
    assert.deepEqual([...app.finance.byProperty].map(p=>p.total),values.slice().reverse());
    const labels = [first,second].map(id => app.finance.groupLabels[id]);
    assert.equal(new Set(labels).size,2,'same eight-character suffix must still be distinct');
    assert.equal(new Set(app.ownerStatementLandlordOptions().map(row=>row.label)).size,2);
    for (const [i,id] of [first,second].entries()) {
      app.finance.filters.property = id;
      assert.equal(app.filteredFinanceSummary().totalRevenue,values[i]);
      assert.equal(app.filteredFinanceSummary().averagePayment,values[i]);
      assert.equal(app.financeChartBars()[0].total,values[i]);
      const groups = app.filteredFinanceByProperty();
      assert.equal(groups.length,1);
      assert.deepEqual([groups[0].count,groups[0].groupId,groups[0].total],[1,id,values[i]]);
      if (partner) assert.deepEqual([...app.filteredFinanceStatements()].map(row=>row.id),['statement'+i]);
      app.downloadFinanceCsv();
      const csv = await downloads[i].text();
      assert.equal(csv.split('\n').length,2);
      assert.ok(csv.includes('"'+labels[i]+'"'));
      assert.ok(csv.includes((partner?'Fee ':'receipt')+i));
      assert.ok(!csv.includes((partner?'Fee ':'receipt')+(1-i)));
      assert.doesNotMatch(csv,/example\.invalid|Private address|0000-4000-8000/);
      assert.equal(audit[i].p_target_table,partner?'partner_payments':'payments');
      assert.equal(audit[i].p_details.rows_exported,1);
    }
    app.finance.filters.property = '';
    app.finance.filters.search = partner?'Fee 0':'receipt0';
    assert.equal(app.filteredFinanceSummary().totalRevenue,values[0]);
    app.finance.filters.startDate = '2026-02-01';
    assert.equal(app.filteredFinanceSummary().totalRevenue,0);
  });
}

test('IDs survive a rename and an absent ID cannot silently broaden an export',async () => {
  const {app,rows,downloads} = fixture();
  await app.loadFinanceData();
  app.finance.filters.property = first;
  rows.payments[0].leases.units.properties.name = 'New title';
  rows.payments.reverse();
  await app.loadFinanceData();
  assert.equal(app.filteredFinanceByProperty()[0].property,'New title');
  assert.equal(app.filteredFinanceSummary().totalRevenue,500);
  rows.payments.pop();
  await app.loadFinanceData();
  app.downloadFinanceCsv();
  assert.equal(app.filteredFinanceSummary().totalRevenue,0);
  assert.equal(downloads.length,0);
});

test('several units in one property share the subtotal, with deposits kept out of revenue',async () => {
  const {app,rows} = fixture();
  rows.payments[1].leases.units = {property_id:first,unit_number:'13'};
  rows.payments.unshift({...rows.payments[0],id:'deposit',amount_paid:250,payment_purpose:'deposit'});
  await app.loadFinanceData();
  assert.deepEqual([...app.financePropertyOptions()],[first]);
  const group = app.filteredFinanceByProperty()[0];
  assert.deepEqual([group.property,group.count,group.total],['Terrace',2,1200]);
  assert.equal(app.filteredFinancePayments().length,3);
  assert.equal(app.filteredFinanceSummary().totalRevenue,1200);
});

for (const role of ['landlord','staff']) {
  test(role+' keeps unidentified payers or buildings in separate payment groups',async () => {
    const {app,rows} = fixture(role);
    for (const payment of rows.payments) payment.leases = null;
    for (const fee of rows.partner_payments) fee.landlord_id = null;
    rows.partner_reconciliations = [];
    await app.loadFinanceData();
    const ids = app.financePropertyOptions();
    assert.equal(ids.length,2);
    assert.equal(new Set(ids.map(id=>app.finance.groupLabels[id])).size,2);
    assert.equal(app.filteredFinanceByProperty().length,2);
    for (const id of ids) {
      app.finance.filters.property = id;
      assert.equal(app.filteredFinancePayments().length,1);
    }
  });
}

test('an older response cannot replace another account’s groups or export rows',async () => {
  const {app,db} = fixture();
  const started = Promise.withResolvers(), release = Promise.withResolvers();
  db.hold = async table => {
    if (table==='payments') { started.resolve(); await release.promise; }
  };
  const pending = app.loadFinanceData();
  await started.promise;
  app.resetSessionState();
  release.resolve();
  await pending;
  assert.equal(app.filteredFinancePayments().length,0);
  assert.equal(app.financePropertyOptions().length,0);
  assert.equal(app.finance.filters.property,'');
});
