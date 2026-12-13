// A failed upload must survive a fresh session and resume on the original row.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '71000000-0000-4000-8000-' + String(n).padStart(12,'0');

test('tenant evidence is accessible only after registration and missing proof cannot be approved', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const sql = s => db.exec(s.replace(/#(\d+)/g, (_,n)=>"'" + id(n) + "'"));
  const as = n => sql(`reset role; set request.jwt.claim.sub = #${n}; set role authenticated;`);
  await providerFixture(db);
  await db.exec('alter table storage.objects enable row level security; grant select,insert on storage.objects to authenticated');
  const migration = read('supabase/migrations/20261213140000_tenant_evidence.sql');
  const schema = read('rentradar_loop1_schema.sql');
  assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db, schema);
  await install(db, migration);
  await sql(`
    insert into auth.users(id,email) values (#1,'a@example.invalid'),(#2,'b@example.invalid'),(#3,'c@example.invalid');
    insert into profiles(id,email,role,full_name) values (#1,'a@example.invalid','landlord','Owner'),
      (#2,'b@example.invalid','tenant','Tenant'),(#3,'c@example.invalid','tenant','Other tenant');
    insert into landlord_subscriptions(landlord_id) values (#1) on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,address,city) values (#11,#1,'Home','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values (#12,#11,'A',100);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      values (#13,#2,#1,'Tenant','b@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent)
      values (#14,#1,#12,#13,current_date-1,current_date+30,100);
  `);
  await as(2);
  await sql(`
    insert into payment_submissions(id,lease_id,tenant_id,amount_claimed,payment_date,payment_method,payment_purpose,proof_image_name)
      values (#15,#14,#13,25,current_date,'cash','other','proof.pdf');
    insert into maintenance_requests(id,unit_id,lease_id,landlord_id,submitted_by_profile_id,description,photo_name)
      values (#16,#12,#14,#1,#2,'Leaking tap','tap.png');
  `);
  await as(1);
  await assert.rejects(sql('select accept_payment_submission(#15)'),/finish uploading/);
  assert.equal((await db.query('select * from payments')).rows.length,0);

  for (const [row,bucket,attach,name] of [[15,'payment-proofs','attach_payment_proof','proof.pdf'],
    [16,'maintenance-photos','attach_maintenance_photo','tap.png']]) {
    const key = `${id(1)}/${id(row)}/${name}`;
    const register = path => db.query(`select ${attach}($1,$2,$3,100)`, [id(row),path,name]);
    const download = async () => (await db.query('select can_download_private_file($1,$2) as ok',[bucket,key])).rows[0].ok;
    await as(2);
    await assert.rejects(register(key),/could not be confirmed/);
    await sql("set storage.operation='object.upload'");
    await db.query('insert into storage.objects(bucket_id,name,owner_id) values ($1,$2,$3)',[bucket,key,id(2)]);
    assert.equal(await download(),false);
    await as(3);
    await assert.rejects(register(key),/not allowed/);
    await as(2);
    await register(key);
    await assert.rejects(register(key + '2'),/Refresh/);
    assert.equal(await download(),true);
    await as(3);
    assert.equal(await download(),false);
    await as(1);
    assert.equal(await download(),true);
  }
  await sql('select accept_payment_submission(#15)');
  for (const table of ['payment_submissions','payments','maintenance_requests']) {
    assert.equal((await db.query('select id from ' + table)).rows.length,1);
  }
});

const source = [...read('client.html').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
for (const kind of ['payment','maintenance']) {
  test(kind + ' upload retries after reload use the existing row, never a new submission', async () => {
    const payment = kind === 'payment';
    const file = {name: payment ? 'proof.pdf' : 'tap.png', type: payment ? 'application/pdf' : 'image/png', size:100};
    const list = payment ? 'paymentSubmissions' : 'maintenanceRequests';
    const rows = [], registered = [], removed = [];
    let uploads = 0;
    const client = {
      from() {
        return {
          insert(row) { rows.push(row); return this; },
          select() { return this; },
          single() { return {data:rows[0]}; }
        };
      },
      storage: {from: () => ({
        upload() { return ++uploads === 1 ? {error: new Error('Interrupted')} : {}; },
        remove(paths) { removed.push(...paths); }
      })},
      rpc(name, args) {
        registered.push(args);
        rows[0][payment ? 'proof_image_path' : 'photo_path'] = args.p_path;
        // The upload succeeded but the client never received its acknowledgement.
        return {error: new Error('Network interrupted'), status:0};
      }
    };
    const session = () => {
      const window = {crypto: require('node:crypto').webcrypto, supabase:{createClient:() => client},
        MushavoPrivateDownloads: {fileType:async () => ({extension:payment ? 'pdf':'png',contentType:file.type})}};
      const app = vm.runInNewContext(source + '\nmushavoApp()', {window, sessionStorage:{setItem(){}}});
      app.profile = {id:id(2),role:'tenant'};
      app.tenant.tenantRow = {id:id(13)};
      app.tenant.activeLease = {id:id(14),tenant_id:id(13),unit_id:id(12),landlord_id:id(1),status:'active'};
      app.selectedPaymentPeriod = () => ({});
      app.paymentPeriodPayload = () => ({purpose:'other'});
      app.loadTenantData = async () => { app.tenant[list] = structuredClone(rows); app.tenant.error = ''; };
      app.resetTenantForms = target => { assert.equal(target,kind); app.tenant[kind+'Form'] = {}; };
      return app;
    };
    const app = session();
    app.tenant.paymentForm = {proofFile:file, amount:145};
    app.tenant.maintenanceForm = {photoFile:file, description:'Leaking tap'};
    const submit = () => payment ? app.submitTenantPayment() : app.submitTenantMaintenance();
    await Promise.all([submit(),submit()]);
    assert.equal(rows.length,1);
    assert.match(app.tenant.error,/upload failed/);
    const fresh = session();
    await fresh.loadTenantData();
    const row = fresh.tenant[list][0];
    assert.equal(row[payment ? 'proof_image_name' : 'photo_name'], file.name);
    assert.equal(fresh.tenantEvidenceMissing(kind,row),true);
    const retry = record => fresh.retryTenantEvidence(kind, record, {elements:{evidence:{files:[file]}}});
    await retry({...row, lease_id:id(99)});
    await retry({...row, tenant_id:id(99), submitted_by_profile_id:id(99)});
    assert.equal(uploads,1);
    await Promise.all([retry(row),retry(row)]);
    assert.equal(uploads,2);
    assert.equal(registered.length,1);
    assert.equal(registered[0][payment ? 'p_submission_id':'p_request_id'],row.id);
    assert.ok(registered[0].p_path.startsWith(id(1) + '/' + row.id + '/'));
    assert.equal(rows.length,1);
    assert.equal(removed.length,0);
    assert.equal(fresh.tenant.error,'');
    assert.equal(fresh.tenantEvidenceMissing(kind,fresh.tenant[list][0]),false);
  });
}
