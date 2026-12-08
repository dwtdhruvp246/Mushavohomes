// Isolated PostgreSQL fixture; no connection string, credentials or outbound push.
// Run with @electric-sql/pglite available to Node, as for test-payment-review.cjs.
const { PGlite } = require('@electric-sql/pglite');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const assert = require('node:assert/strict');

const load = name => readFileSync(join(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const schema = load('rentradar_loop1_schema.sql');
const patch = load('existing_database_patch.sql');
const signature = 'public.create_automation_notification(text, uuid, uuid, public.notification_type, text, uuid, text, uuid, text)';
const revoke = `revoke execute on function ${signature} from public, anon, authenticated;`;
const guard = patch.match(/do \$notification_writer_acl\$[\s\S]*?\$notification_writer_acl\$;/)?.[0];
assert.ok(guard, 'missing installed-database upgrade block');
assert.ok(schema.includes(revoke) && patch.includes(revoke), 'fresh schema and patch must both restrict the writer');
assert.doesNotMatch(schema + patch, /grant\s+(?:execute|all)\s+on\s+function\s+public\.create_automation_notification/i);

function definition(name) {
  const start = schema.indexOf(`create or replace function public.${name}(`);
  const end = schema.indexOf('\n$$;', start);
  assert.ok(start >= 0 && end > start, `missing ${name}`);
  return schema.slice(start, end + 4);
}

async function main() {
  const db = new PGlite();
  try {
    // Only the new upgrade block is under test; the cumulative patch has separate prerequisites.
    await db.exec(guard); // older baseline without the enum or helper
    await db.exec(`
      create role anon; create role authenticated;
      create type notification_type as enum ('payment_received','maintenance_escalation');
      create table notifications(id uuid default gen_random_uuid(), profile_id uuid, landlord_id uuid,
        type notification_type, message text, related_id uuid);
      create table automation_runs(rule_key text, target_table text, target_id uuid, recipient_profile_id uuid,
        landlord_id uuid, dedupe_key text unique, notification_id uuid, status text, message text);
      create table automation_rules(id uuid default gen_random_uuid(), rule_key text, is_enabled boolean, threshold_days int);
      create table tenants(id uuid, profile_id uuid, full_name text);
      create table leases(id uuid, tenant_id uuid, landlord_id uuid);
      create table payments(id uuid default gen_random_uuid(), lease_id uuid, amount_paid numeric, payment_purpose text);
      create table units(id uuid, property_id uuid, unit_number text);
      create table properties(id uuid, name text);
      create table maintenance_requests(id uuid default gen_random_uuid(), landlord_id uuid,
        assigned_to_staff_id uuid, created_at date, unit_id uuid, status text);
      -- Test-only dependencies; the writer, both callers and the payment trigger come from the actual schema.
      create function automation_preference_enabled(uuid,text) returns boolean language sql as 'select true';
      create function automation_template_message(text,text) returns text language sql as 'select $2';
      create function is_admin_or_admin_staff() returns boolean language sql as 'select true';
    `);
    await db.exec(guard); // baseline with notification type but not the automation writer
    for (const name of ['create_automation_notification', 'notify_payment_recorded', 'run_automation_checks']) {
      await db.exec(definition(name));
    }
    const trigger = schema.match(/create trigger payments_notify_payment_recorded\b[^;]+;/i);
    assert.ok(trigger);
    await db.exec(trigger[0]);
    // Recreate historical explicit grants as well as PostgreSQL's default PUBLIC access.
    await db.exec(`grant execute on function ${signature} to anon, authenticated;`);
    await db.exec(guard);
    await db.exec(guard);
    const { rows: [acl] } = await db.query(`select
      has_function_privilege('anon', $1, 'execute') as anonymous,
      has_function_privilege('authenticated', $1, 'execute') as signed_in,
      has_function_privilege(current_user, $1, 'execute') as owner_ok,
      has_function_privilege('authenticated', 'public.run_automation_checks()', 'execute') as runner_ok`, [signature]);
    assert.deepEqual(acl, {anonymous:false, signed_in:false, owner_ok:true, runner_ok:true});
    const { rows: [callers] } = await db.query(`select count(*)::int as trusted from pg_proc c
      join pg_proc h on h.oid = $1::regprocedure
      where c.oid in ('public.run_automation_checks()'::regprocedure, 'public.notify_payment_recorded()'::regprocedure)
        and c.prosecdef and c.proowner=h.proowner`, [signature]);
    assert.equal(callers.trusted, 2);
    const landlord = '00000000-0000-0000-0000-000000000001';
    const tenant = '00000000-0000-0000-0000-000000000002';
    const lease = '00000000-0000-0000-0000-000000000003';
    await db.query('insert into tenants values ($1,$1,\'Fixture\')', [tenant]);
    await db.query('insert into leases values ($1,$2,$3)', [lease, tenant, landlord]);
    await db.query("insert into payments (lease_id, amount_paid, payment_purpose) values ($1,100,'rent')", [lease]);
    await db.exec("insert into automation_rules(rule_key,is_enabled,threshold_days) values('maintenance_escalation',true,2)");
    await db.query("insert into maintenance_requests(landlord_id,created_at,status) values ($1,current_date - 3,'open')", [landlord]);
    const {rows} = await db.query('select * from public.run_automation_checks()');
    assert.equal(rows[0].notifications_created, 1);
    const records = await db.query('select type,profile_id from notifications order by type,profile_id');
    assert.deepEqual(records.rows, [
      {type:'payment_received',profile_id:landlord},
      {type:'payment_received',profile_id:tenant},
      {type:'maintenance_escalation',profile_id:landlord}
    ]);
    console.log('PASS: client EXECUTE denied; real payment trigger and admin automation runner still write synthetic notifications.');
  } finally {
    await db.close();
  }
}
main().catch(err => { console.error(err); process.exitCode = 1; });
