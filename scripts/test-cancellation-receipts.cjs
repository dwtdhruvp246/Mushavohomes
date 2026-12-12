const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { before, after, test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const db = new PGlite({ extensions: { pgcrypto } });
const root = path.join(__dirname, '..');
const adminId = randomUUID();
const landlordId = randomUUID();
const buyerEmail = 'owner@example.invalid';

async function asUser(id) {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [id || '']);
  await db.exec(id ? 'set role authenticated' : 'set role anon');
}

async function submit(key, choice = 'immediate', email = buyerEmail) {
  const result = await db.query('select public.submit_cancellation_request($1,$2,$3) as receipt', [key, choice, email]);
  return result.rows[0].receipt;
}

before(async () => {
  await providerFixture(db);
  await install(db, readFileSync(path.join(root, 'rentradar_loop1_schema.sql'), 'utf8').replaceAll('\r', ''));
  // Reapplying the isolated change also covers installation onto an existing DB.
  await db.exec(readFileSync(path.join(root, 'supabase/migrations/20261211110000_cancellation_receipts.sql'), 'utf8'));
  for (const [id, role, email] of [[adminId, 'super_admin', 'admin@example.invalid'], [landlordId, 'landlord', buyerEmail]]) {
    await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())', [id, email]);
    await db.query(`insert into public.profiles(id, full_name, email, role, country_id)
      values ($1, 'Fixture', $2, $3, (select id from public.countries where code='ZW'))`, [id, email, role]);
  }
});
after(() => db.close());

test('the same cancellation retry returns one private server-stamped receipt without changing a subscription', async () => {
  const key = randomUUID();
  await db.exec('reset role');
  const plans = (await db.query('select to_jsonb(p) as plan from landlord_subscriptions p where landlord_id=$1', [landlordId])).rows;
  await asUser(null);
  const receipt = await submit(key, 'immediate', ' OWNER@example.invalid ');
  assert.deepEqual(Object.keys(receipt).sort(), ['choice', 'received_at', 'reference']);
  assert.equal(receipt.choice, 'immediate');
  assert.ok(Number.isFinite(Date.parse(receipt.received_at)));
  assert.notEqual(receipt.reference, key);
  assert.deepEqual(await submit(key), receipt);
  await assert.rejects(submit(key, 'period_end'), { code: 'PT409' });
  await assert.rejects(submit(key, 'immediate', 'other@example.invalid'), { code: 'PT409' });
  await assert.rejects(submit(randomUUID(), 'invalid'), { code: '22023' });
  await assert.rejects(submit(randomUUID(), 'immediate', 'invalid'), { code: '22023' });
  await db.exec('reset role');
  assert.equal((await db.query('select count(*)::int n from enquiries where email=$1', [buyerEmail])).rows[0].n, 1);
  assert.deepEqual((await db.query('select to_jsonb(p) as plan from landlord_subscriptions p where landlord_id=$1', [landlordId])).rows, plans);
  const stored = (await db.query(`select id, email, source, created_at, cancellation_choice from enquiries where id=$1`, [receipt.reference])).rows[0];
  assert.equal(stored.source, 'account_request');
  assert.equal(stored.cancellation_choice, 'immediate');
  assert.equal(stored.email, buyerEmail);
  assert.equal(stored.created_at.getTime(), Date.parse(receipt.received_at));
});

test('receipt details stay private, and the retained original survives normal staff handling', async () => {
  await asUser(null);
  const receipt = await submit(randomUUID(), 'period_end', 'unregistered@example.invalid');
  assert.equal(receipt.choice, 'period_end');
  await asUser(landlordId);
  assert.equal((await db.query('select id from enquiries where id=$1', [receipt.reference])).rows.length, 0);
  assert.equal((await db.query('select has_table_privilege(current_user, $1, $2) as access',
    ['mushavo_private.cancellation_receipt_keys', 'select'])).rows[0].access, false);
  await asUser(adminId);
  assert.equal((await db.query("update enquiries set status='in_progress' where id=$1 returning id", [receipt.reference])).rows.length, 1);
  await assert.rejects(db.query("update enquiries set cancellation_choice='immediate' where id=$1", [receipt.reference]), /original cancellation/);
  await assert.rejects(db.query("update enquiries set created_at=now() - interval '1 day' where id=$1", [receipt.reference]), /original cancellation/);
});

test('account holders can reach cancellation intake during suspension, and the older intake RPC still accepts requests', async () => {
  await db.exec('reset role');
  await db.query('update profiles set access_suspended_at=now() where id=$1', [landlordId]);
  await asUser(landlordId);
  await db.exec("select set_config('request.path','/rpc/submit_cancellation_request',false)");
  await db.exec("select public.mushavo_guard_data_request()");
  assert.equal((await submit(randomUUID())).choice, 'immediate');
  const legacyEmail = 'legacy@example.invalid';
  await db.query("select public.submit_account_request('cancellation',$1)", [legacyEmail]);
  await db.exec('reset role');
  const legacy = await db.query("select id from enquiries where email=$1 and enquiry_type='cancellation' and cancellation_choice is null", [legacyEmail]);
  assert.equal(legacy.rows.length, 1);
});
