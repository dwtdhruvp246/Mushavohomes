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
      currency_code:'ZAR',payment_method:'cash',payment_purpose:'rent',leases:lease});
    const scope = {partner_type:kind,landlord_id:id,partner_staff_id:'manager',management_company_id:'company'};
    rows.partner_payments.push({...scope,currency_code:'ZAR',id:'fee'+i,paid_at:date,amount_paid:i ? 70 : 50,
      notes:'Fee '+i,period_start:date,period_end:date});
    rows.partner_reconciliations.push({...scope,currency_code:'ZAR',id:'statement'+i});
  }
  const downloads = [], audit = [], reads = [];
  const db = {
    writes: [],
    from(table) {
      reads.push(table);
      const data = rows[table] || [], conditions = [];
      return {
        select(fields) {
          if (['partner_payments','payments','partner_reconciliations'].includes(table)) assert.ok(fields.includes('currency_code'));
          return this;
        },
        insert(row) { db.writes.push({table,row}); return {}; },
        order(){return this;},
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
    assert.equal(app.filteredFinanceSummary().currencies[0].totalRevenue,values[0]+values[1]);
    assert.deepEqual([...app.finance.byProperty].map(p=>p.total),values.slice().reverse());
    const labels = [first,second].map(id => app.finance.groupLabels[id]);
    assert.equal(new Set(labels).size,2,'same eight-character suffix must still be distinct');
    assert.equal(new Set(app.ownerStatementLandlordOptions().map(row=>row.label)).size,2);
    for (const [i,id] of [first,second].entries()) {
      app.finance.filters.property = id;
      assert.equal(app.filteredFinanceSummary().currencies[0].totalRevenue,values[i]);
      assert.equal(app.filteredFinanceSummary().currencies[0].averagePayment,values[i]);
      assert.equal(app.financeChartSeries()[0].bars[0].total,values[i]);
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
    assert.equal(app.filteredFinanceSummary().currencies[0].totalRevenue,values[0]);
    app.finance.filters.startDate = '2026-02-01';
    assert.equal(app.filteredFinanceSummary().currencies.length,0);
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
  assert.equal(app.filteredFinanceSummary().currencies[0].totalRevenue,500);
  rows.payments.pop();
  await app.loadFinanceData();
  app.downloadFinanceCsv();
  assert.equal(app.filteredFinanceSummary().currencies.length,0);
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
  assert.equal(app.filteredFinanceSummary().currencies[0].totalRevenue,1200);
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

for (const role of ['landlord','staff','management_leader','management_staff']) {
  test(role+' separates currencies for one payer or property, with unrecorded payments count-only',async () => {
    const {app,rows,downloads} = fixture(role);
    const data = role==='landlord' ? rows.payments : rows.partner_payments;
    const now = new Date().toISOString().slice(0,10);
    const firstRow = {...data[0],payment_date:now,paid_at:now};
    data.length=0;
    for (const [i,[currency_code,amount_paid]] of [['USD',0.1],['ZAR',110],['USD',0.2],[null,999],[null,998]].entries()) {
      data.push({...firstRow,id:'payment'+i,amount_paid,currency_code});
    }
    await app.loadFinanceData();
    const report = app.filteredFinanceSummary();
    assert.equal(report.unrecorded,2);
    assert.deepEqual([...report.currencies].map(r=>[r.currency_code,r.totalRevenue,r.monthRevenue,r.yearRevenue,r.averagePayment]),
      [['USD',0.3,0.3,0.3,0.15],['ZAR',110,110,110,110]]);
    assert.equal(app.financeSummaryLabel('totalRevenue'),'USD 0.30\nZAR 110.00');
    assert.deepEqual([...app.filteredFinanceByProperty()].map(r=>[r.currency_code,r.count,r.total]),
      [['',2,null],['USD',2,0.3],['ZAR',1,110]]);
    assert.deepEqual([...app.financeChartSeries()].map(s=>[s.currency_code,s.bars.length,s.bars[0].total,s.bars[0].height]),
      [['USD',1,0.3,100],['ZAR',1,110,100]]);
    app.downloadFinanceCsv();
    const csv = await downloads[0].text();
    for (const expected of ['"Currency","Amount"','"USD","0.1"','"ZAR","110"','"Unrecorded","999"']) {
      assert.ok(csv.includes(expected));
    }
    app.finance.filters.search = 'zar';
    assert.equal(app.financeSummaryLabel('totalRevenue'),'ZAR 110.00');
    assert.equal(app.filteredFinanceSummary().unrecorded,0);
    assert.equal(app.financeChartSeries().length,1);
  });
}

for (const role of ['staff','management_leader','management_staff']) {
  test(role+' records fees and statements only in the current account currency after review',async () => {
    const {app,db} = fixture(role);
    app.permissions.can_log_payments=true;
    let current='ZAR';
    app.operatingCurrency=()=>current;
    await app.loadFinanceData();
    const fee = app.finance.partnerPaymentForm, statement = app.finance.reconciliationForm;
    assert.equal(fee.currencyCode,'ZAR');
    assert.equal(statement.currencyCode,'ZAR');
    Object.assign(fee,{landlordId:first,amount:10});
    Object.assign(statement,{landlordId:first,periodStart:date,periodEnd:date,grossCollected:500,managementFee:50});
    current='USD';
    await app.loadFinanceData();
    assert.equal(fee.currencyCode,'ZAR');
    assert.equal(statement.currencyCode,'ZAR');
    await app.savePartnerPayment();
    await app.saveOwnerStatement();
    assert.equal(db.writes.length,0);
    assert.match(app.finance.error,/currency changed/);
    app.reviewFinanceCurrency(fee);
    assert.equal(fee.currencyCode,'USD');
    assert.equal(statement.currencyCode,'ZAR');
    await app.savePartnerPayment();
    assert.equal(app.finance.partnerPaymentForm.currencyCode,'USD');
    app.reviewFinanceCurrency(statement);
    await app.saveOwnerStatement();
    assert.equal(app.finance.reconciliationForm.currencyCode,'USD');
    assert.deepEqual(db.writes.map(x=>[x.table,x.row.currency_code]),
      [['partner_payments','USD'],['partner_reconciliations','USD']]);
    assert.equal(db.writes[1].row.owner_distribution,450);
    Object.assign(app.finance.partnerPaymentForm,{...fee,currencyCode:'GBP'});
    Object.assign(app.finance.reconciliationForm,{...statement,currencyCode:'ZAR'});
    await app.savePartnerPayment();
    await app.saveOwnerStatement();
    assert.equal(db.writes.length,2);
    current='ZAR';
    app.resetSessionState();
    assert.equal(app.finance.partnerPaymentForm.currencyCode,null);
    assert.equal(app.finance.reconciliationForm.currencyCode,null);
  });
}
