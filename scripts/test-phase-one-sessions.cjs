// Disposable PostgreSQL only. The explicit claims below represent provider-signed
// events. No external Auth API, customer account or production token is used.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const id = n => '87000000-0000-4000-8000-' + String(n).padStart(12, '0');
const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replaceAll('\r', '');

test('Phase 1 session checks on the Data API, table and file boundaries', async t => {
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  await providerFixture(db);
  await db.exec('alter table storage.objects enable row level security; grant select on storage.objects to authenticated;');
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261212120000_phase_one_sessions.sql').trim();
  assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration), 'canonical session migration');
  await install(db, schema);
  await t.test('an incompatible provider fixture halts migration before any access changes', async () => {
    await db.exec('alter table auth.sessions rename column user_agent to unsupported');
    await assert.rejects(db.exec(migration), { code: '42703' });
    await db.exec('rollback; alter table auth.sessions rename column unsupported to user_agent');
  });
  await install(db, migration); // Repeatable without replacing sessions or widening grants.
  const query = (sql, args = []) => db.query(sql, args);
  const value = async (sql, args) => Object.values((await query(sql, args)).rows[0])[0];
  const fixture = sql => db.exec('reset role; ' + sql.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
  const epoch = () => Math.floor(Date.now() / 1000);
  const password = () => [{ method: 'password', timestamp: epoch() }];
  const login = async (user, sid = user, amr = password()) => {
    await db.exec('reset role');
    const claims = { role: 'authenticated', sub: id(user), iat: epoch(), amr,
      session_id: typeof sid === 'number' ? id(sid) : sid };
    await query(`select set_config('request.jwt.claim.sub',$1,false), set_config('request.jwt.claims',$2,false)`,
      [id(user), JSON.stringify(claims)]);
    await db.exec('set role authenticated');
  };
  const guard = async (url, method = 'POST') => {
    await query("select set_config('request.path',$1,false), set_config('request.method',$2,false)", [url, method]);
    await query('select public.mushavo_guard_data_request()');
  };
  const state = () => value('select public.my_account_access_state()');
  const fresh = () => value('select public.has_recent_sign_in()');
  const heartbeat = () => value('select public.record_admin_activity()');
  const devices = async () => (await query('select * from public.my_active_sessions()')).rows;
  const privateRows = () => value('select count(*)::int from public.properties');
  const storedFiles = () => value('select count(*)::int from storage.objects');
  const canDownload = () => value("select public.can_download_private_file('lease-documents',$1)", [`${id(1)}/${id(14)}/fixture.pdf`]);

  await fixture(`
    insert into auth.users(id,email) values (#1,'one@example.invalid'), (#2,'two@example.invalid'),
      (#3,'admin@example.invalid'), (#4,'team@example.invalid'), (#5,'new@example.invalid'), (#8,'tenant@example.invalid');
    insert into public.profiles(id,email,full_name,role) values
      (#1,'one@example.invalid','Owner One','landlord'), (#2,'two@example.invalid','Owner Two','landlord'),
      (#3,'admin@example.invalid','Admin','super_admin'), (#4,'team@example.invalid','Admin Staff','admin_staff'),
      (#8,'tenant@example.invalid','Tenant','tenant');
    insert into public.landlord_subscriptions(landlord_id) values (#1),(#2) on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into public.properties(id,landlord_id,name,address,city) values (#11,#1,'Home','Address','City');
    insert into public.units(id,property_id,unit_number,monthly_rent) values(#12,#11,'A',100);
    insert into public.tenants(id,profile_id,landlord_id,full_name,email,invite_accepted) values (#13,#8,#1,'Test','tenant@example.invalid',true);
    insert into public.leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent,lease_document_path)
      values(#14,#1,#12,#13,current_date-1,current_date+30,100,#1 || '/' || #14 || '/fixture.pdf');
    set storage.operation='object.get_authenticated';
    insert into storage.objects(bucket_id,name) values ('lease-documents',#1 || '/' || #14 || '/fixture.pdf');
    update auth.sessions set user_agent='Windows Chrome/1 Edg/1 private device name' where user_id=#1;
    insert into auth.sessions(id,user_id,user_agent,not_after,created_at,refreshed_at) values
      (#6,#1,'iPhone Safari/1',null,now()-interval '3 days',now()-interval '1 hour'),
      (#7,#1,'Android Chrome/1',now()-interval '1 hour',now()-interval '3 days',null);
  `);

  await t.test('caller sees only coarse device labels and live sessions for their own account', async () => {
    await login(1);
    const rows = await devices();
    assert.deepEqual(rows.map(r => [r.is_current, r.device_label]), [[true,'Edge on Windows'],[false,'Safari on iOS']]);
    for (const row of rows) {
      assert.deepEqual(Object.keys(row), ['is_current','device_label','last_active_at','created_at']);
      assert.ok(row.last_active_at >= row.created_at);
    }
    await assert.rejects(heartbeat(), { code: '42501' });
    await assert.rejects(query('select * from auth.sessions'), { code: '42501' });
    await assert.rejects(query('select mushavo_private.current_session_id()'), { code: '42501' });
    await assert.rejects(query('select * from mushavo_private.admin_session_activity'), { code: '42501' });
    await login(2);
    assert.deepEqual((await devices()).map(r => r.device_label), ['Browser']);
    await db.exec('reset role; set role anon');
    for (const rpc of [devices, fresh, heartbeat]) await assert.rejects(rpc(), { code: '42501' });
  });

  await t.test('missing, malformed, expired and mismatched session IDs fail closed', async () => {
    for (const sid of [null, 'bad-id', 7, 2, 99]) {
      await login(1, sid);
      assert.equal(await state(), 'session_expired');
      assert.equal(await fresh(), false);
      await assert.rejects(devices(), { code: 'PT401' });
      await assert.rejects(guard('/rpc/billing_my_overview'), { code: 'PT401' });
    }
  });

  await t.test('fresh sign-in is required for financial, deletion, profile and privilege changes', async () => {
    const sensitive = ['billing_accept_quote','billing_issue_quote','billing_issue_invoice','billing_record_payment',
      'billing_record_duplicate','billing_complete_setup','billing_verify_cancellation','billing_log_cancellation_notice',
      'billing_record_refund','permanently_delete_landlord_account','delete_staff_account','delete_tenant_account',
      'approve_staff_landlord_request_with_permissions','approve_management_landlord_request_with_permissions'];
    for (const amr of [null, {}, [], [{method:'otp',timestamp:epoch()}], [{method:'password',timestamp:'invalid'}],
      [{method:'password',timestamp:epoch()+600}], [{method:'password',timestamp:epoch()-601}]]) {
      await login(3, 3, amr);
      assert.equal(await fresh(), false);
      await assert.rejects(guard('/profiles','PATCH'), { code: 'PT403' });
    }
    for (const rpc of sensitive) await assert.rejects(guard('/rpc/' + rpc), { code: 'PT403' });
    for (const table of ['profiles','platform_payments','landlord_subscriptions','pricing_plans','invite_tokens',
      'admin_staff_country_assignments','management_staff_permissions','management_landlord_permissions','staff_permissions']) {
      await guard('/' + table,'GET');
      await assert.rejects(guard('/' + table + '/','DELETE'), { code: 'PT403' });
    }
    await login(3);
    assert.equal(await fresh(), true);
    for (const rpc of sensitive) await guard('/rpc/' + rpc);
    await guard('/profiles','PATCH');
    await login(1,1,[]);
    await guard('/invite_tokens');
  });

  await t.test('onboarding, paused-account support and independent service jobs remain available', async () => {
    await login(5,5,[]);
    assert.equal(await state(), 'onboarding');
    await guard('/rpc/register_free_landlord');
    await guard('/countries','GET');
    await assert.rejects(guard('/rpc/get_admin_dashboard'), { code: '42501' });
    await fixture('update public.landlord_subscriptions set access_suspended_at=now() where landlord_id=#2');
    await login(2,2,[]);
    assert.equal(await state(), 'suspended');
    for (const rpc of ['my_active_sessions','has_recent_sign_in','submit_account_request',
      'submit_cancellation_request','billing_my_overview']) await guard('/rpc/' + rpc);
    await assert.rejects(guard('/rpc/billing_accept_quote'), { code: 'PT403' });
    await login(2);
    await guard('/rpc/billing_accept_quote');
    await assert.rejects(guard('/properties','GET'), { code: '42501' });
    await db.exec('reset role; set role service_role');
    await guard('/rpc/billing_activate_due_entitlements');
  });

  await t.test('revocation blocks an otherwise fresh JWT at the app, files and RPC exceptions', async () => {
    await login(1);
    assert.equal(await privateRows(), 1);
    assert.equal(await storedFiles(), 0);
    assert.equal(await canDownload(), true);
    await fixture('delete from auth.sessions where id=#1');
    await login(1);
    await guard('/rpc/my_account_access_state');
    assert.equal(await state(), 'session_expired');
    assert.equal(await privateRows(), 0);
    assert.equal(await storedFiles(), 0);
    assert.equal(await canDownload(), false);
    for (const rpc of ['get_current_profile','submit_account_request','submit_cancellation_request',
      'billing_my_overview','billing_accept_quote','delete_push_subscription','my_active_sessions','has_recent_sign_in','can_download_private_file']) {
      await assert.rejects(guard('/rpc/' + rpc), { code: 'PT401' });
    }
    await login(1,6);
    assert.equal(await state(),'active');
    assert.equal(await privateRows(), 1);
    assert.equal(await canDownload(), true);
    assert.equal((await devices()).length, 1);
  });

  await t.test('admin inactivity survives token refresh, cannot be revived by a late heartbeat and is per device', async () => {
    for (const admin of [3,4]) {
      await login(admin);
      assert.equal(await heartbeat(), true);
      await fixture(`
        update auth.sessions set created_at=now()-interval '1 hour',refreshed_at=now() where id=#${admin};
        update mushavo_private.admin_session_activity set last_active_at=now()-interval '14 minutes' where session_id=#${admin};
      `);
      await login(admin);
      assert.equal(await heartbeat(), true);
      await fixture(`update mushavo_private.admin_session_activity set last_active_at=now()-interval '16 minutes' where session_id=#${admin}`);
      await login(admin);
      assert.equal(await state(),'session_expired');
      await assert.rejects(heartbeat(), { code: 'PT401' });
      await assert.rejects(guard('/rpc/record_admin_activity'), { code: 'PT401' });
      await fixture(`insert into auth.sessions(id,user_id) values (#${admin+50},#${admin})`);
      await login(admin,admin+50);
      assert.equal(await heartbeat(), true);
      assert.equal((await devices()).length,1);
      await login(admin);
      assert.equal(await state(),'session_expired');
    }
  });
});
