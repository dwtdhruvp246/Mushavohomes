// Disposable PostgreSQL. The fixture contains invented identities and financial records.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');

const root = path.join(__dirname, '..');
const [argument, schemaPath] = process.argv.slice(2);
const mode = argument?.startsWith('--') ? argument : argument ? '--ledger-base' : '--fresh';
const legacy = mode === '--ledger-base';
const phaseOne = mode === '--phase-one-base';
const upgradingIdentity = !legacy && mode !== '--fresh';
const read = name => fs.readFileSync(path.resolve(root, name), 'utf8').replaceAll('\r', '');
const id = n => '00000000-0000-0000-0000-' + String(n).padStart(12, '0');

async function install(db, source) {
  for (const block of source.split(/^commit;[ \t]*$/mi)) {
    if (block.trim()) await db.exec(block + (/^begin;[ \t]*$/mi.test(block) ? '\ncommit;' : ''));
  }
}

async function providerFixture(db) {
  await db.exec(`
    create role anon; create role authenticated; create role service_role bypassrls;
    create schema auth; create schema storage; create schema extensions;
    create function storage.allow_any_operation(text[]) returns boolean language sql stable as
      $$select coalesce(current_setting('storage.operation',true) = any($1),false)$$;
    create table auth.users(id uuid primary key,email text,phone text,email_confirmed_at timestamptz,
      raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
    create table auth.identities(id uuid primary key,user_id uuid references auth.users(id) on delete cascade,
      provider text,provider_id text,identity_data jsonb default '{}',updated_at timestamptz);
    create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
    create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text,name text,owner uuid,owner_id text,metadata jsonb);
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
    ${read('scripts/test-support/session-fixture.sql')}
    grant usage on schema auth,storage,public to anon,authenticated,service_role;
    create publication supabase_realtime;`);
}

function getBase() {
  if (mode === '--fresh') return read('rentradar_loop1_schema.sql');
  if (legacy) return read(schemaPath || argument);
  const pinned = phaseOne ? 'd184143df26662096e68f346d54ac87524785caf' : '3c107b107e4436c04289ccce396b108ac345739c';
  const schemaBlob = phaseOne ? '3f8b9353a17e81a6a13ae5c484e94734aebb5ce7' : 'aa3e4a7dc18de5417f6d10daec787271d2b0cb25';
  const bytes = schemaPath ? fs.readFileSync(schemaPath) : execFileSync('git', ['show', pinned + ':rentradar_loop1_schema.sql'], { cwd: root, maxBuffer: 4_000_000 });
  const blob = crypto.createHash('sha1').update('blob ' + bytes.length + '\0').update(bytes).digest('hex');
  assert.equal(blob, schemaBlob, 'Exact original schema required');
  return bytes.toString().replaceAll('\r', '');
}

async function seedRecords(db) {
  const seed = sql => db.exec(sql.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'"));
  const fresh = mode === '--fresh';
  const signup = {mushavo_signup:'tenant_direct', full_name:'Fixture tenant'};
  const provider = {keep:'provider claim'};
  if (!fresh) {
    signup.id_number = 'TEST-USER';
    provider.id_number = 'TEST-PROVIDER';
  }
  await seed(`insert into auth.users(id,email,email_confirmed_at) values (#1,'owner@example.invalid',now()),(#2,'tenant@example.invalid',now()),(#90,'second-owner@example.invalid',now());
    update auth.users set raw_user_meta_data='${JSON.stringify(signup)}' where id=#2;
    insert into auth.identities(id,user_id,provider,provider_id,identity_data) values (#14,#2,'email',#2,'${JSON.stringify(provider)}');
    insert into public.profiles(id,email,full_name,role) values (#1,'owner@example.invalid','Fixture owner','landlord'),(#2,'tenant@example.invalid','Fixture tenant','tenant'),(#90,'second-owner@example.invalid','Another owner','landlord');
    insert into public.landlord_subscriptions(landlord_id,status,subscription_plan) values (#1,'active','free'),(#90,'active','free') on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,city,address) values(#3,#1,'Property','City','Address');
    insert into units(id,property_id,unit_number,monthly_rent) values(#4,#3,'A',500);
    insert into tenants(id,profile_id,landlord_id,email,full_name,id_number,invite_accepted) values(#5,#2,#1,'tenant@example.invalid','Tenant',${fresh ? 'null' : "'TEST-ID'"},true);
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount,deposit_paid) values(#6,#4,#1,#5,(current_date-interval '1 year')::date,(current_date+interval '1 year')::date,500,500,true);
    insert into property_inspections(id,property_id,landlord_id,unit_id,lease_id,tenant_id,status,tenant_signed_at,tenant_signature_name,summary_notes) values(#7,#3,#1,#4,#6,#5,'completed',now(),'Fixture tenant','Original contents');
    insert into platform_payments(id,payer_type,landlord_id,amount_paid,period_start,period_end${legacy?'':',currency_code'}) values(#8,'landlord',#1,19,'2020-01-01','2020-01-31'${legacy?'':fresh?", 'USD'":", 'MYR'"});
    insert into invite_tokens(id,landlord_id,email,role) values(#9,#1,'invited@example.invalid','tenant');`);
  // Historical five-ledger upgrade is supported even for pre-currency/pre-settlement data.
  if (!legacy) await seed(`insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,receipt_number,proof_file_path)
      values (#10,#6,125,current_date,'cash','rent',#1,'TEST-RENT','private/test/rent.pdf'),(#11,#6,500,current_date,'cash','deposit',#1,'TEST-DEPOSIT',null);
    insert into payment_submissions(id,lease_id,tenant_id,amount_claimed,payment_date,payment_method,payment_purpose,proof_image_path)
      values(#12,#6,#5,25,current_date,'bank_transfer','deposit','private/test/proof.jpg');
    insert into deposit_settlements(id,lease_id,landlord_id,tenant_id,deposit_amount,deductions_amount,refund_amount,status)
      values(#13,#6,#1,#5,500,25,475,'paid');
    insert into storage.objects(id,bucket_id,name,owner_id,metadata)
      values(#15,'payment-proofs','private/test/proof.jpg',#2,'{"mimetype":"image/jpeg"}');`);
}

// Explicitly account for the only permitted history changes. Different synthetic
// values catch lost copies or accidental overwrites across the three sources.
function expectedHistory(before) {
  if (!upgradingIdentity) return before;
  const expected = structuredClone(before);
  delete expected.identities.find(row => row[0] === id(2))[2].id_number;
  delete expected.providers.find(row => row.id === id(14)).identity_data.id_number;
  expected.tenants.find(row => row[0] === id(5))[3] = null;
  return expected;
}

async function checkIdentityArchive(db) {
  const rows = (await db.query(`select source_table, source_id, payload
    from mushavo_private.legacy_identity_data
    where source_table in ('auth.users', 'auth.identities', 'public.tenants')
    order by source_table, source_id`)).rows;
  assert.deepEqual(rows, upgradingIdentity ? [
    { source_table: 'auth.identities', source_id: id(14), payload: {id_number:'TEST-PROVIDER'} },
    { source_table: 'auth.users', source_id: id(2), payload: {id_number:'TEST-USER'} },
    { source_table: 'public.tenants', source_id: id(5), payload: {id_number:'TEST-ID'} }
  ] : [], 'Identity data must stay private and survive a second upgrade');
  assert.deepEqual((await db.query(`select relrowsecurity as rls, exists (
    select from pg_publication_tables where pubname='supabase_realtime'
      and schemaname='mushavo_private' and tablename='legacy_identity_data'
  ) as published from pg_class where oid='mushavo_private.legacy_identity_data'::regclass`)).rows,
    [{rls:true,published:false}]);
  for (const role of ['anon', 'authenticated']) {
    assert.equal((await db.query(`select has_any_column_privilege($1,
      'mushavo_private.legacy_identity_data','select,insert,update') allowed`, [role])).rows[0].allowed, false);
  }
}

async function history(db) {
  return (await db.query(`select
    (select jsonb_agg(jsonb_build_array(id,email,raw_user_meta_data,email_confirmed_at) order by id) from auth.users) identities,
    (select jsonb_agg(to_jsonb(i) order by id) from auth.identities i) providers,
    (select jsonb_agg(jsonb_build_array(id,role,full_name,landlord_id,archived_at,access_suspended_at) order by id) from profiles) profiles,
    (select jsonb_agg(jsonb_build_array(id,profile_id,landlord_id,id_number) order by id) from tenants) tenants,
    (select jsonb_agg(jsonb_build_array(id,landlord_id,tenant_id,unit_id,deposit_paid,deposit_amount)) from leases) leases,
    (select jsonb_agg(jsonb_build_array(id,lease_id,tenant_id,tenant_signature_name,tenant_signed_at,summary_notes)) from property_inspections) inspections,
    (select jsonb_agg(jsonb_build_array(id,landlord_id,amount_paid,period_start,period_end)) from platform_payments) receipts,
    (select jsonb_agg(jsonb_build_array(id,amount_paid,receipt_number,payment_purpose,proof_file_path) order by id) from payments) payments,
    (select jsonb_agg(jsonb_build_array(id,tenant_id,amount_claimed,status,proof_image_path) order by id) from payment_submissions) submissions,
    (select jsonb_agg(jsonb_build_array(id,deposit_amount,deductions_amount,refund_amount,status) order by id) from deposit_settlements) settlements,
    (select jsonb_agg(jsonb_build_array(id,bucket_id,name,metadata) order by id) from storage.objects) storage,
    (select jsonb_agg(jsonb_build_array(id,role,landlord_id,used,token) order by id) from invite_tokens) invites,
    (select count(*)::int from notifications) notifications, (select count(*)::int from automation_runs) reminders`)).rows[0];
}

async function catalog(db) {
  const queries = {
    routines: `select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) as args,
      pg_get_functiondef(p.oid) definition, p.proacl::text acl from pg_proc p join pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','mushavo_private') and p.prokind='f'
      order by 1,2,3`,
    policies: `select schemaname,tablename,policyname,permissive,roles,cmd,qual,with_check from pg_policies
      where schemaname in ('public','storage') order by 1,2,3`,
    columns: `select table_schema,table_name,column_name,grantee,privilege_type,is_grantable from information_schema.column_privileges
      where table_schema in ('public','storage') and grantee in ('anon','authenticated','service_role','PUBLIC') order by 1,2,3,4,5,6`
  };
  const result = {};
  for (const [key, sql] of Object.entries(queries)) {
    const rows = (await db.query(sql)).rows;
    result[key] = { count: rows.length, sha256: crypto.createHash('sha256').update(JSON.stringify(rows)).digest('hex') };
  }
  return result;
}

async function roles(db) {
  const asUser = async n => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id(n)]);
    await db.exec('set role authenticated');
  };
  await asUser(1);
  const deposits = (await db.query('select verified_deposit_total(l)::numeric verified, pending_deposit_total(l)::numeric pending, l.deposit_paid from public.leases l')).rows;
  assert.equal(deposits.length, 1);
  assert.deepEqual([Number(deposits[0].verified), Number(deposits[0].pending), deposits[0].deposit_paid], [legacy ? 0 : 500, legacy ? 0 : 25, true]);
  const mismatches = await db.query(`select r.period_start,r.charged,r.verified_paid from public.leases l
    cross join lateral public.get_active_rent_periods(l.id) r except select f.period_start,f.charged,f.verified_paid from public.leases l
    cross join lateral public.get_payment_form_rent_periods(l.id) f`);
  assert.equal(mismatches.rows.length, 0);
  assert.ok((await db.query('select count(*)::int n from public.get_active_rent_periods()')).rows[0].n > 0);
  await asUser(2);
  assert.ok((await db.query('select count(*)::int n from public.get_payment_form_rent_periods($1)', [id(6)])).rows[0].n > 0);
  await asUser(90);
  assert.equal((await db.query('select count(*)::int n from public.get_payment_form_rent_periods($1)', [id(6)])).rows[0].n, 0);
  assert.equal((await db.query('select id from leases where id=$1', [id(6)])).rows.length, 0);
  await db.exec('reset role');
  if (!legacy) {
    for (const role of ['anon','authenticated']) {
      for (const routine of ['signup_identity_exists(text,text)','tenant_signup_identity_exists(text,text,text)','create_super_admin(text,text)']) {
        assert.equal((await db.query("select has_function_privilege($1,$2,'execute') allowed", [role,'public.'+routine])).rows[0].allowed, false);
      }
      for (const [table, column] of [['auth.users','raw_user_meta_data'],['auth.identities','identity_data']]) {
        assert.equal((await db.query("select has_column_privilege($1,$2,$3,'select') allowed", [role,table,column])).rows[0].allowed, false);
      }
    }
    assert.equal((await db.query("select has_table_privilege('anon','public.profiles','select') allowed")).rows[0].allowed, false);
  }
}

async function main() {
  assert.ok(['--fresh','--ledger-base','--launch-base','--cumulative-base','--phase-one-base'].includes(mode), 'Unknown rehearsal mode');
  const db = new PGlite({ extensions: { pgcrypto } });
  try {
    await providerFixture(db);
    const base = getBase();
    if (legacy) await db.exec(base.match(/create or replace function public\.touch_updated_at\(\)[\s\S]*?\n\$\$;/i)[0]);
    await install(db, base);
    await seedRecords(db);
    const expected = expectedHistory(await history(db));
    const list = fs.readdirSync(path.join(root,'supabase/migrations')).filter(f => /^\d{14}_.*\.sql$/.test(f)).sort();
    const files = mode === '--cumulative-base' ? ['existing_database_patch.sql'] : list.filter(f => {
      // Replay every migration after the pinned snapshot, including account workflow fixes.
      if (phaseOne) return f >= '20261212120738_';
      if (legacy) return f.startsWith('202612081300');
      return mode !== '--launch-base' || !f.startsWith('202612081300');
    }).map(f => 'supabase/migrations/'+f);
    assert.ok(files.length);
    if (phaseOne) assert.equal(files.filter(f => f.includes('_phase_two_')).length, 4);
    let first;
    for (let pass = 1; pass <= 2; pass++) {
      for (const file of files) {
        try { await install(db, read(file)); } catch (error) { throw new Error(file + ': ' + error.message, {cause: error}); }
      }
      assert.deepEqual(await history(db), expected, 'Unexpected change to historical rows or counts');
      if (!legacy) await checkIdentityArchive(db);
      assert.equal((await db.query('select currency_code from platform_payments')).rows[0].currency_code, legacy ? null : mode === '--fresh' ? 'USD' : 'MYR');
      const state = await catalog(db);
      if (first) assert.deepEqual(state, first, 'Rerun changed security catalog');
      first = state;
    }
    await assert.rejects(db.exec("update public.property_inspections set summary_notes='Changed'"), /signed/i);
    await roles(db);
    console.log(JSON.stringify({ mode, applied: files.length, passes: 2, history: 'preserved', roles: 'passed', catalog: first }));
  } finally { await db.close(); }
}

if (require.main === module) main().catch(err => { console.error(err.message); process.exitCode = 1; });
module.exports = { providerFixture, install };
