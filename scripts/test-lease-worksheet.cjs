// Exercise the actual Alpine methods without opening the hosted product.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '..', 'client.html'), 'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const fetchForbidden = () => { throw new Error('Unexpected external request'); };

function fixture() {
  const copied = [], files = [], printed = [];
  const link = { click() { files.push(this.download); }, remove() {} };
  const pdf = new Proxy({ text(s) { printed.push(String(s)); } }, { get: (target, key) => target[key] || (() => {}) });
  const window = { supabase: { createClient: () => ({}) }, jspdf: { jsPDF: class { constructor() { return pdf; } } } };
  const app = vm.runInNewContext(source + '\nmushavoApp()', {
    window, fetch: fetchForbidden, setTimeout() {}, navigator: { clipboard: { writeText: text => copied.push(text) } },
    URL: { createObjectURL: () => 'blob:fixture', revokeObjectURL() {} }, Blob,
    document: { createElement: () => link, body: { appendChild() {} } }
  });
  app.profile = { role: 'landlord', id: 'A', full_name: 'Example owner' };
  app.tenantLease.leases = [
    {id:'L1', landlord_id:'A', tenant:{full_name:'First tenant'}, unit:{property_id:'PA',unit_number:'1',properties:{name:'First property',city:'First city'}}, monthly_rent:125,deposit_amount:50},
    {id:'L2', landlord_id:'A', tenant:{full_name:'Second tenant'}, unit:{property_id:'PB',unit_number:'2',properties:{name:'Second property',city:'Second city'}}, monthly_rent:220,deposit_amount:70},
    {id:'L3', landlord_id:'B', tenant:{full_name:'Other owner tenant'}, unit:{property_id:'PC'}}
  ];
  app.canCreateLeases = app.canViewFinancials = () => true;
  app.canEditLeases = () => false;
  return { app, copied, files, printed };
}

test('a local worksheet contains the selected rental record and adds only entered proposals', async () => {
  const {app, copied, files} = fixture();
  app.openAiLeaseAssistant();
  assert.match(app.aiLease.draft, /First tenant/);
  assert.match(app.aiLease.draft, /Example owner/);
  assert.match(app.aiLease.draft, /125.00 \(currency unrecorded\)/);
  assert.doesNotMatch(app.aiLease.draft, /Other owner tenant|signature:|DRAFT LEASE AGREEMENT|tenant pays utilities/i);
  app.aiLease.form.customAddons = 'Discuss the bicycle parking space';
  app.generateAiLeaseDraft();
  await app.copyAiLeaseDraft();
  await app.downloadAiLeaseDraft();
  assert.match(copied[0], /Discuss the bicycle parking space/);
  assert.equal(files[0], 'mushavo-lease-worksheet-first-tenant.txt');
});

test('changing leases clears personal notes, and delegated users keep the recorded owner identity', async () => {
  const {app, copied} = fixture();
  app.profile = {role:'staff',id:'worker',landlord_id:'A',full_name:'Delegated manager'};
  app.permissions = { all_properties: true };
  app.staffContext.relationships = [{landlord_id:'A',landlord:{id:'A',full_name:'Recorded principal'}}];
  app.openAiLeaseAssistant();
  app.aiLease.form.customAddons = 'First private note';
  app.generateAiLeaseDraft();
  app.aiLease.form.leaseId = 'L2';
  app.syncAiLeaseFromSelectedLease();
  assert.equal(app.aiLease.draft, '');
  await app.copyAiLeaseDraft();
  assert.match(copied[0], /Second tenant/);
  assert.match(copied[0], /Recorded principal/);
  assert.doesNotMatch(copied[0], /First private note|First city|Delegated manager/);
  app.permissions = { all_properties:false, property_ids:['PA'] };
  await app.copyAiLeaseDraft();
  assert.equal(copied.length, 1);
  assert.equal(app.aiLease.draft, '');
  app.closeAiLeaseAssistant();
  assert.equal(app.aiLease.form.leaseId, '');
});

test('rental receipts identify unknown currency and avoid calculating debt from a single part-payment', async () => {
  const {app, printed} = fixture();
  assert.equal(app.formatCurrency(4.75,'myr'),'MYR 4.75');
  app.publicCountries = [{id:'market', currency_code:'MYR'}];
  assert.equal(app.listingAskingRent({monthly_rent:20, country_id:'market'}),'MYR 20.00');
  assert.match(app.formatCurrency(4.75), /currency unrecorded/);
  const lease = app.tenantLease.leases[0];
  const payment = { id:'p', receipt_number:'R1', lease, amount_paid:40, rent_period_start:'2026-01-01', payment_date:'2026-01-02',payment_purpose:'rent', payment_method:'cash' };
  await app.downloadReceipt(payment,lease);
  assert.equal(app.payments.error, '');
  assert.ok(printed.includes('Example owner'));
  assert.ok(printed.includes('40.00 (currency unrecorded)'));
  assert.doesNotMatch(printed.join('|'), /Remaining Rent Balance|USD/);
});

test('the separate Worker fails closed without consuming the request or contacting an AI service', async () => {
  const code = fs.readFileSync(path.join(__dirname,'..','ai-lease-worker.js'),'utf8');
  const worker = vm.runInNewContext(code.replace('export default','globalThis.worker =') + '\nworker', {Response, fetch:fetchForbidden});
  const req = new Proxy({}, {get(){throw new Error('Request body must stay unread');}});
  const res = await worker.fetch(req);
  assert.equal(res.status,503);
  assert.equal(res.headers.get('cache-control'),'no-store');
  assert.equal(html.includes('AI_LEASE_ENDPOINT'),false);
});
