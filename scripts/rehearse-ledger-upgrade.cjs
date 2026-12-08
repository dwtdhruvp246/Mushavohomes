// In-memory PostgreSQL only. No network, database credentials or live notifications.
// With no argument: install the new schema and reapply its migrations twice.
// Optional argument: path to the pre-upgrade schema SQL to test a populated upgrade.
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const legacy = process.argv[2];

async function main() {
  const db = new PGlite({extensions:{pgcrypto}});
  try {
    await db.exec(`
      create role anon; create role authenticated; create role service_role bypassrls;
      create schema auth; create schema storage; create schema extensions;
      create table auth.users(id uuid primary key,email text,phone text,raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
      create table auth.identities(id uuid primary key,user_id uuid references auth.users(id));
      create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
      create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text,name text,owner uuid,owner_id text,metadata jsonb);
      create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
      create function auth.jwt() returns jsonb language sql stable as $$select '{}'::jsonb$$;
      grant usage on schema auth,storage,public to anon,authenticated,service_role;
      create publication supabase_realtime;`);
    const schema = fs.readFileSync(legacy || path.join(root,'rentradar_loop1_schema.sql'),'utf8').replaceAll('\r','');
    // The historical baseline referenced this helper before defining it. It already
    // exists on deployed installations. Do not provide a shim on the fresh-install path.
    if (legacy) await db.exec(schema.match(/create or replace function public\.touch_updated_at\(\)[\s\S]*?\n\$\$;/i)[0]);
    for (const part of schema.split(/^commit;[ \t]*$/mi)) {
      if (part.trim()) await db.exec(part + (/^begin;[ \t]*$/mi.test(part) ? '\ncommit;' : ''));
    }
    const seed = s => db.exec(s.replace(/#(\d+)/g,(_,n)=>"'00000000-0000-0000-0000-"+n.padStart(12,'0')+"'"));
    await seed(`insert into auth.users(id,email) values (#1,'owner@example.invalid'),(#2,'tenant@example.invalid');
      insert into public.profiles(id,email,full_name,role) values (#1,'owner@example.invalid','Fixture owner','landlord'),(#2,'tenant@example.invalid','Fixture tenant','tenant');
      set request.jwt.claim.sub = #1;
      insert into properties(id,landlord_id,name,city,address) values(#3,#1,'Property','City','Address');
      insert into units(id,property_id,unit_number,monthly_rent) values(#4,#3,'A',500);
      insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted) values(#5,#2,#1,'tenant@example.invalid','Tenant',true);
      insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount,deposit_paid) values(#6,#4,#1,#5,(current_date-interval '1 year')::date,(current_date+interval '1 year')::date,500,500,true);
      insert into property_inspections(id,property_id,landlord_id,unit_id,lease_id,tenant_id,status,tenant_signed_at,tenant_signature_name,summary_notes) values(#7,#3,#1,#4,#6,#5,'completed',now(),'Fixture tenant','Original contents');
      insert into platform_payments(id,payer_type,landlord_id,amount_paid,period_start,period_end${legacy?'':',currency_code'}) values(#8,'landlord',#1,19,'2020-01-01','2020-01-31'${legacy?'':", 'MYR'"});`);
    const snapshot = async () => (await db.query(`select
      (select jsonb_agg(jsonb_build_array(id,landlord_id,tenant_id,unit_id,deposit_paid,deposit_amount)) from leases) leases,
      (select jsonb_agg(jsonb_build_array(id,lease_id,tenant_id,tenant_signature_name,tenant_signed_at,summary_notes)) from property_inspections) inspections,
      (select jsonb_agg(jsonb_build_array(id,landlord_id,amount_paid,period_start,period_end)) from platform_payments) receipts,
      (select count(*)::int from notifications) notifications,
      (select count(*)::int from automation_runs) reminder_runs`)).rows;
    const before = await snapshot();
    const folder = path.join(root,'supabase/migrations');
    const files = fs.readdirSync(folder).filter(name=>/^202612081300\d\d_.*\.sql$/.test(name)).sort();
    assert.ok(files.length > 0);
    for (let pass=1;pass<=2;pass++) {
      for (const name of files) await db.exec(fs.readFileSync(path.join(folder,name),'utf8'));
      assert.deepEqual(await snapshot(),before,'Lease relationships, a signature, receipt amounts and notification counts must be unchanged');
      const {rows} = await db.query('select currency_code from platform_payments');
      assert.deepEqual(rows,[{currency_code:legacy?null:'MYR'}]);
    }
    await assert.rejects(db.exec("update public.property_inspections set summary_notes='Replaced'"), /signed/i);
    // The property owner reads via the same authenticated role the API uses.
    await db.exec('set role authenticated');
    const {rows:deposits}=await db.query('select verified_deposit_total(l)::text verified,l.deposit_paid from public.leases l');
    assert.deepEqual(deposits,[{verified:'0',deposit_paid:true}]);
    const {rows:periods}=await db.query(`select r.period_start, r.charged, r.verified_paid from public.leases l
      cross join lateral public.get_active_rent_periods(l.id) r
      except select f.period_start,f.charged,f.verified_paid from public.leases l
      cross join lateral public.get_payment_form_rent_periods(l.id) f`);
    assert.deepEqual(periods,[],'every outstanding period has the same charge and paid amount in the form');
    assert.ok((await db.query('select count(*)::int n from public.get_active_rent_periods()')).rows[0].n>0);
    await seed('set request.jwt.claim.sub = #2');
    assert.ok((await db.query('select count(*)::int n from public.get_payment_form_rent_periods(\'00000000-0000-0000-0000-000000000006\')')).rows[0].n>0);
    await seed('set request.jwt.claim.sub = #99');
    assert.equal((await db.query('select count(*)::int n from public.get_payment_form_rent_periods(\'00000000-0000-0000-0000-000000000006\')')).rows[0].n,0);
    await db.exec('reset role');
    console.log('PASS: '+(legacy?'populated pre-upgrade schema':'fresh schema')+', '+files.length+' migrations applied twice; sample relationships, signature, receipt and automation counts preserved.');
  } finally { await db.close(); }
}
main().catch(err=>{ console.error(err.message); process.exitCode=1; });
