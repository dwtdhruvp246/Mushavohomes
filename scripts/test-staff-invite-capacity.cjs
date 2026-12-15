const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { install, providerFixture } = require('./rehearse-ledger-upgrade.cjs');

const read = name => readFileSync(resolve(__dirname, '..', name), 'utf8').replaceAll('\r', '');
const id = n => '11111111-1111-4111-8111-' + String(n).padStart(12, '0');
const sql = statement => statement.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");

test('a full personal staff plan allows only permission edits to its existing pending invitation', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261214170632_edit_staff_invitation_at_capacity.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db, schema);
  await install(db, migration);
  const scope = read('supabase/migrations/20261215192000_personal_staff_invitation_scope.sql').trim();
  assert.ok(scope && schema.includes(scope) && read('existing_database_patch.sql').includes(scope));
  await install(db, scope);

  const rows = async (statement, args) => (await db.query(sql(statement), args)).rows;
  const as = async n => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id(n)]);
    await db.exec('set role authenticated');
  };
  // An RLS filter can hide the row entirely. A write check can instead reject the statement.
  const denied = async operation => {
    try {
      assert.deepEqual(await operation, []);
    } catch (error) {
      if (!['42501', '23514', '22023'].includes(error.code)) throw error;
    }
  };
  await db.exec(sql(`
    insert into auth.users(id,email) values (#1,'a@example.invalid'),(#2,'b@example.invalid'),(#3,'staff@example.invalid');
    insert into profiles(id,email,full_name,role) values
      (#1,'a@example.invalid','Owner A','landlord'), (#2,'b@example.invalid','Owner B','landlord');
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,personal_staff_limit)
      values (#1,'starter',5,5,1),(#2,'growth',5,5,2);
    insert into properties(id,landlord_id,name,city,address) values
      (#21,#1,'Building A','City','Street 1'),(#22,#1,'Building B','City','Street 2'),(#23,#2,'Other','City','Street 3');
    insert into properties(id,landlord_id,name,city,address,archived_at)
      values (#24,#1,'Archived','City','Street 4',now());
    insert into invite_tokens(id,token,email,role,landlord_id,metadata,expires_at)
      values (#30,'expired','old@example.invalid','staff',#1,'{"staff_type":"landlord"}',now()-interval '1 day');
  `));

  const original = {
    full_name:'Employee', phone:'555000', staff_type:'landlord', all_properties:false, property_ids:[id(21)],
    can_view_properties:true, can_view_units:true, can_view_payments:true, can_view_payment_proofs:true,
    can_verify_payments:false, can_view_finance:false, can_manage_staff:false, extra:{keep:true}
  };
  const edited = {...original, property_ids:[id(22)], can_view_payment_proofs:false, can_view_finance:true};
  const invite = (n, email, metadata) => rows(`insert into invite_tokens(id,token,email,role,landlord_id,metadata)
    values ($1,$2,$3,'staff',auth.uid(),$4) returning id`, [id(n), 'token-' + n, email, JSON.stringify(metadata)]);
  const edit = (n, metadata) => rows(`update invite_tokens set metadata=$1
    where id=$2 and landlord_id=auth.uid() and role='staff' and not used and expires_at>now()
    returning id,metadata`, [JSON.stringify(metadata), id(n)]);
  const change = (n, clause) => rows(`update invite_tokens set ${clause} where id=$1 returning id`, [id(n)]);
  const canInvite = async () => (await rows('select landlord_can_invite_personal_staff(auth.uid()) as allowed'))[0].allowed;

  await as(1);
  assert.equal(await canInvite(), true);
  for (const selection of [{}, {all_properties:false, property_ids:[]},
    {all_properties:'true'}, {property_ids:null}, {property_ids:[null]}, {property_ids:id(21)},
    {property_ids:[id(21),id(23)]}, {property_ids:[id(24)]}]) {
    await assert.rejects(invite(39, 'invalid@example.invalid', {staff_type:'landlord',...selection}), {code:'23514'});
  }
  assert.equal(await canInvite(), true, 'invalid invitations do not occupy a slot');
  assert.deepEqual(await invite(39, 'all@example.invalid', {...original,all_properties:true,property_ids:[]}), [{id:id(39)}]);
  assert.deepEqual(await rows('delete from invite_tokens where id=#39 returning id'), [{id:id(39)}]);
  assert.deepEqual(await invite(31, 'staff@example.invalid', original), [{id:id(31)}]);
  assert.equal(await canInvite(), false);
  assert.deepEqual(await edit(31, edited), [{id:id(31), metadata:edited}]);
  await denied(invite(32, 'second@example.invalid', original));
  await denied(edit(31, {...edited, property_ids:[id(22), id(23)]}));
  await denied(edit(31, {...edited, extra:{keep:false}}));
  await denied(edit(31, {...edited, can_manage_staff:'true'}));
  for (const clause of ["email='new@example.invalid'", "token='replaced'", "expires_at=now()+interval '7 days'",
    "role='tenant'", "landlord_id=#2", "metadata=metadata || '{\"staff_type\":\"freelancer\"}'::jsonb"]) {
    await denied(change(31, clause));
  }
  await denied(change(30, "expires_at=now()+interval '1 day'"));
  await as(2);
  await denied(change(31, "metadata=metadata || '{\"can_manage_staff\":true}'::jsonb"));
  await as(1);
  assert.deepEqual(await rows('select metadata from invite_tokens where id=#31'), [{metadata:edited}]);
  await rows("insert into invite_tokens(id,email,role,landlord_id) values (#33,'tenant@example.invalid','tenant',#1)");
  assert.deepEqual(await change(33, "metadata='{\"phone\":\"555001\"}'"), [{id:id(33)}]);
  await denied(change(33, "role='staff', metadata='{\"all_properties\":true}'"));

  await as(3);
  const accept = () => rows("select accept_profile_invitation('token-31','Employee')");
  const grants = () => rows(`select id,landlord_id,all_properties,property_ids,can_view_payments,
    can_view_payment_proofs,can_view_finance,can_verify_payments,can_manage_staff from staff_permissions where staff_profile_id=#3`);
  await accept();
  const first = await grants();
  assert.equal(first.length, 1);
  assert.deepEqual(first[0], {id:first[0].id, landlord_id:id(1), all_properties:false, property_ids:[id(22)],
    can_view_payments:true, can_view_payment_proofs:false, can_view_finance:true, can_verify_payments:false, can_manage_staff:false});
  await accept();
  assert.deepEqual(await grants(), first);
  assert.deepEqual(await rows('select id,landlord_id from properties'), [{id:id(22), landlord_id:id(1)}]);
  await as(1);
  await denied(change(31, 'used=false, accepted_by=null'));
  assert.deepEqual(await edit(31, original), []);
  assert.equal(await canInvite(), false);
  await denied(invite(32, 'second@example.invalid', original));

  // One active employee plus one pending invite occupy both slots.
  await db.exec('reset role');
  await rows('update landlord_subscriptions set personal_staff_limit=2 where landlord_id=#1');
  await as(1);
  await invite(32, 'second@example.invalid', original);
  assert.equal(await canInvite(), false);
  const portfolio = {...edited, all_properties:true, property_ids:[]};
  assert.deepEqual(await edit(32, portfolio), [{id:id(32), metadata:portfolio}]);
  await denied(invite(37, 'third@example.invalid', original));

  // A lower allowance must still block edits while over capacity. Removing invitations remains possible.
  await as(2);
  const other = {...original, property_ids:[id(23)]};
  await invite(34, 'one@example.invalid', other);
  await invite(35, 'two@example.invalid', other);
  for (const [limit, remove] of [[1, 35], [0, 34]]) {
    await db.exec('reset role');
    await rows('update landlord_subscriptions set personal_staff_limit=$1 where landlord_id=#2', [limit]);
    await as(2);
    await denied(edit(34, {...other, can_view_finance:true}));
    assert.deepEqual(await rows('delete from invite_tokens where id=$1 returning id', [id(remove)]), [{id:id(remove)}]);
  }
  assert.equal(await canInvite(), false);
  await denied(invite(36, 'third@example.invalid', other));
});
