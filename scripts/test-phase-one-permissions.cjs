// Isolated PostgreSQL, synthetic API roles, no hosted project or network access.
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { resolve } = require('node:path');
const { test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const root = resolve(__dirname, '..');
const read = file => readFileSync(resolve(root, file), 'utf8').replaceAll('\r', '');
const migration = read('supabase/migrations/20261212110000_phase_one_permissions.sql');
const publicFunctions = [
  'can_read_listing_photo(text)',
  'get_public_unit_listings(uuid,text,numeric,numeric,numeric,text)',
  'mushavo_guard_data_request()',
  'signup_market_enabled(uuid)',
  'signup_markets(uuid)',
  'submit_account_request(text,text,text,text,text)',
  'submit_cancellation_request(uuid,text,text,text,text,text)',
  'submit_listing_lead(uuid,text,text,text,text,timestamp with time zone)',
  'validate_invite_token(text)',
  'validate_landlord_code(text)'
];

// Independently derive the signed-in contract from browser calls and pg_depend.
// The rent picker uses a dynamic RPC name. Deposit columns are PostgREST
// computed fields. The push API and invite defaults have no direct .rpc() site.
// Phase 1 called the signup cleanup directly. Phase 2 handles it on the server.
function browserCalls() {
  // Older clients also used the single-landlord and tenant link RPCs at this snapshot.
  const names = new Set(['current_tenant_landlord','link_current_tenant_account',
    'get_active_rent_periods','get_payment_form_rent_periods',
    'get_ended_lease_rent','pending_deposit_total','verified_deposit_total',
    'upsert_push_subscription','delete_push_subscription','generate_invite_token','clear_completed_tenant_signup_id']);
  for (const file of readdirSync(root).filter(name => /\.(html|js)$/.test(name))) {
    for (const [, name] of read(file).matchAll(/(?:\.rpc\(|mutate\(state,\s*)['"](\w+)['"]/g)) {
      names.add(name);
    }
  }
  return names;
}

test('Phase 1 function grants are explicit, scoped, replayable and preserve approved journeys', async t => {
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  await providerFixture(db);
  // Stop at this migration so grants added in subsequent migrations have their
  // own tests and cannot mask a regression in the original role transition.
  const base = read('rentradar_loop1_schema.sql').split('-- Mushavo Phase 1.3.')[0];
  await install(db, base);
  const rows = async sql => (await db.query(sql)).rows;
  const first = async sql => Object.values((await rows(sql))[0])[0];
  const apply = () => db.exec(`begin;\n${migration}\ncommit;`);
  await db.exec(`
    create role unrelated_reader;
    alter default privileges in schema public, mushavo_private
      grant execute on functions to anon, authenticated;
    alter default privileges in schema public grant execute on functions to service_role;
    -- An unrelated overload and explicit provider grants must be preserved.
    create function public.touch_updated_at(integer) returns integer language sql as $$select $1$$;
    grant execute on function public.is_super_admin() to service_role;
    grant execute on function public.create_super_admin(text,text) to anon, authenticated;
  `);
  const catalog = () => rows(`
    select p.oid::regprocedure::text signature, p.proname name, p.proacl::text acl,
      p.prosecdef elevated, p.prorettype = 'trigger'::regtype attached,
      has_function_privilege('unrelated_reader',p.oid,'execute') inherited,
      has_function_privilege('anon',p.oid,'execute') anon,
      has_function_privilege('authenticated',p.oid,'execute') signed,
      exists (select from unnest(p.proconfig) cfg where cfg like 'search_path=%') pinned,
      exists (select from pg_depend d join pg_policy pol on pol.oid=d.objid
        where d.refclassid='pg_proc'::regclass and d.classid='pg_policy'::regclass
        and d.refobjid=p.oid and 'authenticated'::regrole=any(pol.polroles)) policy
    from pg_proc p where p.pronamespace='public'::regnamespace and p.prokind='f'
      and p.oid <> 'public.touch_updated_at(integer)'::regprocedure
      and not exists (select from pg_depend d where d.classid='pg_proc'::regclass
        and d.objid=p.oid and d.deptype='e')
    order by signature`);
  const unrelated = () => rows(`select p.oid, p.proacl::text, p.proconfig from pg_proc p
    where p.oid='public.touch_updated_at(integer)'::regprocedure
      or exists (select from pg_depend d where d.classid='pg_proc'::regclass
        and d.objid=p.oid and d.deptype='e') order by p.oid`);
  const before = await unrelated();
  await apply();
  const after = await catalog();
  await apply();
  assert.deepEqual(await catalog(), after);
  assert.deepEqual(await unrelated(), before);
  assert.equal(after.length, 228, 'review changed app routine inventory');
  assert.deepEqual(after.filter(f => f.anon).map(f => f.signature).sort(), publicFunctions);
  assert.equal(after.filter(f => f.elevated && f.anon).length, 9);
  const calls = browserCalls();
  for (const f of after) {
    assert.equal(f.inherited, false, f.signature);
    assert.equal(f.pinned, true, f.signature);
    const required = f.anon || f.policy || (calls.has(f.name) && f.signature !== 'search_tenant_by_email(text)');
    assert.equal(f.signed, required, f.signature);
    if (f.attached) assert.equal(f.signed, false, f.signature);
  }
  assert.equal(after.filter(f => f.signed).length, 143);
  assert.equal(after.filter(f => f.elevated && f.signed).length, 135);
  for (const name of ['is_super_admin','mushavo_guard_data_request','check_lease_expiries']) {
    assert.equal(await first(`select has_function_privilege('service_role','public.${name}()','execute')`), true);
  }

  // Simulate future public and private functions created by the migration owner.
  for (const schema of ['public','mushavo_private']) {
    await db.exec(`create function ${schema}.new_job() returns boolean language sql security definer
      set search_path='' as $$select true$$`);
    for (const role of ['anon','authenticated','unrelated_reader']) {
      assert.equal(await first(`select has_function_privilege('${role}','${schema}.new_job()','execute')`), false);
    }
  }
  assert.equal(await first("select has_function_privilege('service_role','public.new_job()','execute')"), true);

  // A single unpublished price makes the anonymous and staff results distinct.
  await db.exec(`
    update public.pricing_plans set public_active=(id <> (select id from public.pricing_plans order by id limit 1));
    insert into auth.users(id,email) values ('10000000-0000-0000-0000-000000000001','staff@example.invalid');
    insert into public.profiles(id,email,role,full_name)
      values ('10000000-0000-0000-0000-000000000001','staff@example.invalid','admin_staff','Fixture staff');
    insert into public.invite_tokens(token,email,role,metadata)
      values ('fixture','invite@example.invalid','landlord','{}');
  `);
  const plans = await first('select count(*)::int from public.pricing_plans');
  assert.ok(plans > 1);
  await db.exec('set role anon');
  assert.equal(await first('select count(*)::int from public.pricing_plans'), plans - 1);
  assert.ok(await first('select count(*)::int from public.signup_markets()') > 0);
  await db.exec(`
    select public.mushavo_guard_data_request();
    select * from public.get_public_unit_listings();
    select public.can_read_listing_photo('fixture');
    select public.validate_landlord_code('fixture');
    select public.submit_account_request('privacy','visitor@example.invalid');
  `);
  assert.equal(await first("select email from public.validate_invite_token('fixture')"), 'invite@example.invalid');
  await assert.rejects(db.query('select public.is_super_admin()'), { code: '42501' });
  await db.exec("reset role; set request.jwt.claim.sub = '10000000-0000-0000-0000-000000000001'; set role authenticated");
  assert.equal(await first('select count(*)::int from public.pricing_plans'), plans);
  assert.equal(await first('select public.my_account_access_state()'), 'active');
  assert.ok(await first('select length(public.generate_invite_token())') >= 16);
  await assert.rejects(db.query('select public.check_lease_expiries()'), { code: '42501' });
  await db.exec('reset role; set role service_role; select public.mushavo_guard_data_request()');
  assert.equal(await first('select public.check_lease_expiries()'), 0);
});
