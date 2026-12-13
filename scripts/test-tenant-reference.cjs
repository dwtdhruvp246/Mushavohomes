// Real client methods and disposable PostgreSQL. Every identity below is fictional.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = name => readFileSync(resolve(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const id = n => '40000000-0000-4000-9000-' + String(n).padStart(12, '0');

test('A linked tenant alone can decide on a named rental reference and the alert agrees after reload', async t => {
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261213150000_tenant_reference_consent.sql');
  assert.ok(schema.includes(migration.trim()) && read('existing_database_patch.sql').includes(migration.trim()));
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  const query = (sql, args) => db.query(sql, args);
  const rows = async (sql, args) => (await query(sql, args)).rows;
  const actor = async n => {
    await db.exec('reset role');
    await query("select set_config('request.jwt.claim.sub',$1,false)", [id(n)]);
    await db.exec('set role authenticated');
  };
  await providerFixture(db);
  await install(db, schema);
  await install(db, migration);
  await install(db, migration);
  await db.exec(`
    insert into auth.users(id,email) values (#1,'owner@example.invalid'),(#2,'tenant@example.invalid'),
      (#3,'someone@example.invalid'),(#4,'other@example.invalid');
    insert into profiles(id,email,full_name,role) values
      (#1,'owner@example.invalid','Owner','landlord'),(#2,'tenant@example.invalid','Tenant','tenant'),
      (#3,'someone@example.invalid','Another tenant','tenant'),(#4,'other@example.invalid','Another owner','landlord');
    insert into landlord_subscriptions(landlord_id,status,subscription_plan) values (#1,'active','free'),(#4,'active','free');
    insert into properties(id,landlord_id,name,city,address) values (#5,#1,'Property','City','Address');
    insert into units(id,property_id,unit_number,monthly_rent) values (#6,#5,'A',500);
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted)
      values (#7,#2,#1,'tenant@example.invalid','Tenant',true);
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent)
      values (#8,#6,#1,#7,current_date,current_date+180,500);
  `.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));

  const html = read('client.html');
  const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
  const appFor = client => vm.runInNewContext(source + '\nmushavoApp()', {window:{supabase:{createClient:()=>client}}});
  const request = async purpose => (await rows(
    "select create_tenant_reference_request($1,'New agent','AGENT@example.invalid',$2) as id", [id(8),purpose]))[0].id;
  const decide = (ref, approval) => query('select respond_tenant_reference_request($1,$2)', [ref,approval]);
  const forge = ref => query("update tenant_reference_requests set consent_status='approved' where id=$1",[ref]);
  await actor(4);
  await assert.rejects(request('Rental application'), /permission/);
  await actor(1);
  await assert.rejects(request('  '), /purpose/);
  const owner = appFor({
    async rpc(name, args) {
      assert.equal(name, 'create_tenant_reference_request');
      const params = [args.p_lease_id, args.p_requester_name, args.p_requester_email, args.p_purpose];
      return {data:(await rows('select create_tenant_reference_request($1,$2,$3,$4) as id', params))[0].id};
    }
  });
  owner.canEditLeases = () => true;
  owner.tenantLease.selectedLease = {id:id(8)};
  owner.tenantLease.referenceRequestForm = {
    requesterName:'New agent', requesterEmail:'AGENT@example.invalid', purpose:'Rental application'
  };
  owner.loadSelectedLeaseLifecycleData = async () => {
    owner.tenantLease.selectedLeaseReferenceRequests = await rows('select id from tenant_reference_requests');
  };
  await owner.createTenantReferenceRequest();
  assert.equal(owner.tenantLease.error, '');
  assert.equal(owner.tenantLease.referenceRequestForm.purpose, '');
  const a = owner.tenantLease.selectedLeaseReferenceRequests[0].id;
  assert.equal(await request('Rental application'), a);
  const b = await request('Lease renewal');
  await assert.rejects(forge(a), /permission denied/);
  await assert.rejects(decide(a,true), /no longer available/);
  await actor(3);
  assert.equal((await rows('select id from tenant_reference_requests')).length, 0);
  await assert.rejects(decide(a,true), /no longer available/);
  await actor(2);
  await assert.rejects(forge(a), /permission denied/);
  await assert.rejects(decide(a,null), /choose/);
  await assert.rejects(query("update notifications set response_status='accepted' where related_id=$1",[a]), /consent action/);
  await assert.rejects(query('delete from notifications where related_id=$1',[a]), /consent action/);

  // Use the actual client for loading, deciding, then reloading both requests.
  for (const key of ['requester_name','requester_email','purpose']) {
    assert.ok(html.includes('x-text="notification.reference.' + key + '"'));
  }
  let calls = 0, unavailable = true;
  const client = {
    from(table) {
      if (table === 'notifications') return {
        select(){return this}, eq(){return this}, order(){return this},
        async limit(){return {data:await rows("select * from notifications where type='tenant_reference_request'")}}
      };
      assert.equal(table,'tenant_reference_requests');
      return { select(){return this}, async in(key,ids) {
        return unavailable ? {error:{}} : {data:await rows('select * from tenant_reference_requests where id=any($1::uuid[])',[ids])};
      }};
    },
    async rpc(name,args) {
      assert.equal(name,'respond_tenant_reference_request');
      calls++;
      const result = await decide(args.p_request_id,args.p_accept);
      return {data:result.rows[0][name]};
    }
  };
  const app = appFor(client);
  app.profile = {id:id(2),role:'tenant'};
  app.loadUnreadCount = async () => {};
  const alert = ref => app.notifications.items.find(item => item.related_id === ref);
  await app.loadNotifications();
  assert.equal(app.notifications.items.length,2);
  assert.equal(app.tenantReferenceStatus(alert(a)), 'unavailable');
  await app.respondTenantReferenceRequest(alert(a),true);
  assert.equal(calls,0);
  unavailable = false;
  await app.loadNotifications();
  assert.equal(alert(a).reference.requester_name, 'New agent');
  assert.equal(alert(a).reference.requester_email, 'agent@example.invalid');
  assert.equal(alert(a).reference.purpose, 'Rental application');
  assert.equal(alert(b).reference.purpose, 'Lease renewal');
  assert.equal(app.tenantReferenceStatus(alert(a)), 'pending');
  await query('update notifications set is_read=true where profile_id=$1',[id(2)]);
  await app.respondTenantReferenceRequest(alert(a),true);
  await app.respondTenantReferenceRequest(alert(b),false);
  assert.equal(calls,2);
  await app.loadNotifications();
  assert.equal(app.notifications.error,'');
  assert.equal(app.tenantReferenceStatus(alert(a)), 'approved');
  assert.equal(app.tenantReferenceStatus(alert(b)), 'rejected');
  assert.equal(alert(a).response_status,'accepted');
  assert.equal(alert(b).response_status,'rejected');
  assert.ok(alert(a).is_read && alert(b).is_read);
  await decide(a,true);
  await assert.rejects(decide(a,false), /already been answered/);
  await actor(1);
  assert.deepEqual(await rows("select id,consent_status from tenant_reference_requests where responded_at is not null order by purpose desc"),
    [{id:a,consent_status:'approved'},{id:b,consent_status:'rejected'}]);

  // A partial write must roll back if the matching notification cannot be changed.
  const missing = await request('Missing notification');
  await db.exec('reset role');
  await query('delete from notifications where related_id=$1',[missing]);
  await actor(2);
  await assert.rejects(decide(missing,true), /notification is unavailable/);
  assert.deepEqual(await rows('select consent_status, responded_at from tenant_reference_requests where id=$1',[missing]),
    [{consent_status:'pending',responded_at:null}]);
  await actor(1);
  assert.equal(await request('Missing notification'),missing);
  await actor(2);
  await decide(missing,true);
});
