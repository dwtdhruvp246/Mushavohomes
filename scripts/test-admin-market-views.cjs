// Exercise the client with synthetic, read-only admin responses.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const html = readFileSync(join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(body => body.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');

function fixture(role) {
  const tables = {};
  const db = {
    async rpc(name) { return {data:tables[name] || []}; },
    from(table) {
      const query = {
        data:tables[table] || [],
        select() { return this; },
        order() { return this; },
        eq(key, value) { this.data = this.data.filter(row => row[key] === value); return this; },
        is(key, value) { this.data = this.data.filter(row => (row[key] ?? null) === value); return this; }
      };
      return query;
    }
  };
  const app = client.runInNewContext({window:{supabase:{createClient:() => db}}});
  app.profile = {role,id:'viewer',country_ids:['zw','my']};
  return {app,admin:app.admin,tables};
}

for (const role of ['super_admin','admin_staff']) {
  test(role + ' dashboard covers every permitted market even when Finance selects one', async () => {
    const {app,admin,tables} = fixture(role);
    tables.platform_payments = [
      {country_id:'zw',currency_code:'USD',amount_paid:40},
      {country_id:'my',currency_code:'USD',amount_paid:60}
    ];
    // The report's 'all' group already applies the viewer's market assignments.
    tables.admin_platform_cash_report = [
      {country:'zw',period:'all',currency:'USD',net:'40.00',receipt_count:1,refund_count:0},
      {country:'my',period:'all',currency:'USD',net:'51.00',receipt_count:1,refund_count:1},
      {country:'all',period:'all',currency:'USD',net:'91.00',receipt_count:2,refund_count:1},
      {country:'all',period:'month',currency:'USD',net:'-9.00',receipt_count:0,refund_count:1}
    ];
    await app.loadSuperAdminData();
    app.selectAdminCountry('zw');
    const cash = () => app.adminDashboardCards().find(c => c.label === 'Net platform cash receipts');
    assert.equal(cash().value,'USD 91.00');
    assert.equal(cash().caption,'USD -9.00 this month (UTC)');
    assert.equal(app.adminCashTotal('net'),'USD 40.00');
    assert.equal(app.adminCashTotal('net','month'),'No cash movements');
    assert.equal(admin.selectedCountryId,'zw');
    assert.deepEqual(Array.from(app.selectedAdminFinancePayments(),p => p.country_id),['zw']);
    if (role === 'admin_staff') admin.financePayments.push({country_id:'za',amount_paid:300});
    assert.deepEqual(Array.from(app.adminRecentPayments(),p => p.amount_paid),[40,60]);
    admin.cashReport.rows.push({country:'all',period:'all',currency:'MYR',net:'8.00',receipt_count:1,refund_count:0});
    assert.equal(cash().value,'USD 91.00 · MYR 8.00');
    admin.cashReport.viewer = 'previous user';
    assert.equal(cash().value,'Cash totals unavailable');
  });

  test(role + ' legacy payment choices respect market assignments without consuming partner search filters', () => {
    const {app,admin} = fixture(role);
    const partners = [
      {id:'current',country_id:'zw'}, {id:'other',country_id:'my'}, {id:'elsewhere',country_id:'za'},
      {id:'unassigned'}, {id:'archived',country_id:'zw',archived_at:'2026-01-10'},
      {id:'pending',country_id:'zw',accepted:false}, {id:null,country_id:'zw'}
    ].map(row => ({accepted:true,...row}));
    admin.managementCompanies = partners;
    admin.staffProfiles = partners.map(({country_id,...row}) => ({...row,primary_country_id:country_id}));
    Object.assign(admin.filters,{
      staffSearch:'No match',staffStatus:'archived',managementSearch:'No match',managementStatus:'pending'
    });
    const ids = rows => Array.from(rows,r => r.id);
    const both = expected => {
      assert.deepEqual(ids(app.selectedAdminAcceptedStaffProfiles()),expected);
      assert.deepEqual(ids(app.selectedAdminAcceptedManagementCompanies()),expected);
    };
    app.selectAdminCountry('zw');
    both(['current']);
    assert.equal(app.selectedAdminStaffProfiles().length,0);
    assert.equal(app.selectedAdminManagementCompanies().length,0);
    Object.assign(admin.financeForm,{payerType:'staff',accountId:'current'});
    app.selectAdminCountry('my');
    both(['other']);
    assert.equal(admin.financeForm.accountId,'');
    app.selectAdminCountry('all');
    both(role === 'admin_staff' ? ['current','other'] : ['current','other','elsewhere','unassigned']);
    if (role === 'admin_staff') {
      admin.selectedCountryId = 'za';
      both([]);
      app.profile.country_ids = [];
      admin.selectedCountryId = 'all';
      both([]);
    } else {
      app.selectAdminCountry('unassigned');
      both(['unassigned']);
      app.selectAdminCountry('zw');
      Object.assign(admin.financeForm,{id:'receipt',originalAccountId:'archived',originalPayerType:'staff'});
      assert.deepEqual(ids(app.selectedAdminAcceptedStaffProfiles()),['current','archived']);
      assert.deepEqual(ids(app.selectedAdminAcceptedManagementCompanies()),['current']);
    }
  });

  test(role + ' PMC counts unique non-archived tenants across all covered active leases in either order', async () => {
    const {app,admin,tables} = fixture(role);
    tables.management_companies = [{id:'limited'},{id:'whole'}];
    const permission = {management_company_id:'limited',landlord_id:'owner',status:'approved',all_properties:false};
    tables.management_landlord_permissions = [
      {...permission,property_ids:['a']},
      {...permission,property_ids:['c']},
      {...permission,property_ids:['b'],status:'pending'},
      {...permission,management_company_id:'whole',all_properties:true}
    ];
    tables.properties = ['a','b','c'].map(id => ({id,landlord_id:'owner'}));
    tables.tenants = ['shared','second','outside','unassigned','archived'].map(id => ({
      id,landlord_id:'owner',archived_at:id === 'archived' ? '2026-01-10' : null
    }));
    const lease = (tenant_id,property_id,status = 'active',landlord_id = 'owner') =>
      ({tenant_id,landlord_id,status,units:{property_id}});
    tables.leases = [
      lease('shared','a'),lease('shared','b'),lease('shared','c'),lease('shared','a'),
      lease('second','c'),lease('second','b'),lease('outside','b'),lease('outside','a','expired'),
      lease('outside','c','active','different-owner'),lease('archived','a')
    ];
    for (const order of [tables.leases,tables.leases.slice().reverse()]) {
      tables.leases = order;
      await app.loadSuperAdminData();
      const count = id => admin.managementCompanies.find(row => row.id === id).tenant_count;
      assert.equal(count('limited'),2);
      assert.equal(count('whole'),4);
    }
  });
}

for (const role of ['super_admin','admin_staff']) {
  test(role + ' groups properties by location independently of the landlord and Finance market', async () => {
    const {app,admin,tables} = fixture(role);
    tables.countries = [{id:'zw',name:'Zimbabwe'},{id:'my',name:'Malaysia'},{id:'za',name:'South Africa'}];
    tables.profiles = [{id:'owner',role:'landlord',country_id:'zw',email:'owner@example.invalid'}];
    tables.properties = [
      {id:'a',landlord_id:'owner',country_id:'my'},
      {id:'b',landlord_id:'owner',country_id:'my'},
      {id:'c',landlord_id:'owner',country_id:'za'},
      {id:'archived',landlord_id:'owner',country_id:'zw',archived_at:'2026-01-10'}
    ];
    tables.tenants = [{id:'tenant',landlord_id:'owner'}];
    tables.leases = [{tenant_id:'tenant',landlord_id:'owner',status:'active',
      units:{unit_number:'12',properties:{name:'Willow',country_id:'my'}}}];
    await app.loadSuperAdminData();
    app.selectAdminCountry('zw');
    assert.equal(app.selectedAdminLandlords()[0].country_id,'zw');
    assert.equal(app.selectedAdminTenants()[0].country_name,'Zimbabwe');
    assert.equal(app.selectedAdminTenants()[0].property_country,'Malaysia');
    const markets = () => Array.from(app.adminPropertyMarkets(), row => [row.name,row.count]);
    const expected = role === 'admin_staff' ? [['Malaysia',2]] : [['Malaysia',2],['South Africa',1]];
    assert.deepEqual(markets(),expected);
    app.selectAdminCountry('my');
    assert.equal(app.selectedAdminLandlords().length,0);
    assert.deepEqual(markets(),expected);
    if (role === 'admin_staff') {
      app.profile.country_ids = ['zw'];
      assert.deepEqual(markets(),[]);
      await app.loadSuperAdminData();
      assert.equal(admin.tenants[0].property_name,'-');
      assert.equal(admin.tenants[0].unit_number,'');
    }
    app.profile.id = 'different-viewer';
    assert.deepEqual(markets(),[]);
  });
}
