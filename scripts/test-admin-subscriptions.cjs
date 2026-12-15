// Exercise Manage Subscription against the real row policies using fictional accounts.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { randomUUID } = require('node:crypto');
const vm = require('node:vm');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const source = [...read('client.html').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(body => body.includes('function mushavoApp()'));
const client = new vm.Script(source + '\nmushavoApp()');

test('both admin roles preserve Custom subscription limits and review reductions before one save', async t => {
  const db = new PGlite({ extensions: { pgcrypto } });
  t.after(() => db.close());
  await providerFixture(db);
  await install(db, read('rentradar_loop1_schema.sql'));
  const one = async (sql, args = []) => (await db.query(sql, args)).rows[0];
  const country = await one("select id, code, name from countries where code='ZW'");
  const user = async role => {
    const id = randomUUID(), email = role + '@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())',[id,email]);
    await db.query('insert into profiles(id,email,full_name,role,country_id) values ($1,$2,$3,$4,$5)',
      [id,email,'Test '+role,role,country.id]);
    return { id, role, country_id: country.id };
  };
  const owner = await user('landlord');
  const ipm = await user('staff');
  const leader = await user('management_leader');
  await db.query('insert into landlord_subscriptions(landlord_id,country_id) values ($1,$2) on conflict do nothing',
    [owner.id,country.id]);
  const reload = async () => (await one(`select to_jsonb(s) || jsonb_build_object('admin_notes',n.notes) as record
    from landlord_subscriptions s left join landlord_subscription_admin_notes n using (landlord_id)
    where s.landlord_id=$1`, [owner.id])).record;

  for (const role of ['super_admin', 'admin_staff']) await t.test(role, async () => {
    await db.exec('reset role');
    const actor = await user(role);
    await db.query(`update profiles set staff_type='freelancer', staff_max_landlords=51,
      staff_max_properties_per_landlord=43, staff_subscription_status='trial' where id=$1`,[ipm.id]);
    await db.query(`update management_companies set max_landlords=45, max_properties=410,
      max_staff=70, subscription_status='trial' where leader_profile_id=$1`,[leader.id]);
    await db.query(`update landlord_subscriptions set subscription_plan='custom', status='active', notes=null, property_limit=7, unit_limit=51,
      personal_staff_limit=4, partner_connection_limit=3, expires_at='2027-02-28 21:30:00+00'
      where landlord_id=$1`, [owner.id]);
    await db.query("select set_config('request.jwt.claim.sub',$1,false)",[actor.id]);
    await db.exec('set role authenticated');
    const writes = [], decisions = [];
    let confirm = false, failNote = false;
    const database = {
      from(table) {
        const filters = {};
        let payload;
        return {
          update(fields) { payload = fields; return this; },
          eq(key, value) { filters[key] = value; return this; },
          select() { return this; },
          is(key, value) { filters[key] = value; return this; },
          async single() {
            assert.ok(['management_companies','profiles'].includes(table));
            await db.exec(`set request.path='/${table}'; set request.method='PATCH'; select mushavo_guard_data_request()`);
            const fields = Object.keys(payload).map((key,i)=>key+'=$'+(i+1));
            const where = Object.keys(filters).map((key,i)=>key+' is not distinct from $'+(i+1+fields.length));
            const data = await one(`update ${table} set ${fields.join(',')} where ${where.join(' and ')} returning id`,
              [...Object.values(payload),...Object.values(filters)]);
            return {data};
          },
          async maybeSingle() {
            writes.push([table,Object.keys(payload).sort()]);
            await db.exec("set request.path='/landlord_subscriptions'; set request.method='PATCH'; select mushavo_guard_data_request()");
            const fields = Object.keys(payload).map((key, i) => key + '=$' + (i+4));
            const data = await one('update landlord_subscriptions set ' + fields.join(',') +
              ' where id=$1 and landlord_id=$2 and updated_at=$3 returning id, updated_at::text',
              [filters.id, filters.landlord_id, filters.updated_at, ...Object.values(payload)]);
            return { data };
          },
          async upsert(note) {
            writes.push([table]);
            if (failNote) return { error: new Error('Interrupted') };
            await db.query(`insert into landlord_subscription_admin_notes(landlord_id,notes,updated_by) values ($1,$2,$3)
              on conflict (landlord_id) do update set notes=excluded.notes, updated_by=excluded.updated_by`,
              [note.landlord_id, note.notes, note.updated_by]);
            return {};
          }
        };
      }
    };
    const app = client.runInNewContext({ window: { supabase: { createClient: () => database } } });
    Object.assign(app, { profile: actor, confirmRecentSignIn: async () => true, loadSuperAdminData() {},
      requestConfirm: async ({message}) => { decisions.push(message); return confirm; } });
    app.admin.countries = [country];
    const reopen = async () => {
      app.openSubscriptionModal({profile_id:owner.id, country_id:country.id, email:'owner@example.invalid', subscription:await reload()});
      return app.admin.subscriptionForm;
    };
    const limits = () => {
      const f = app.admin.subscriptionForm;
      return [f.propertyLimit,f.unitLimit,f.personalStaffLimit,f.partnerConnectionLimit];
    };
    const select = value => {
      app.admin.subscriptionForm.planStatus = value;
      app.applySubscriptionPlanStatusSelection();
    };

    const original = await reload();
    (await reopen()).adminNotes = 'Reviewed by ' + role;
    await Promise.all([app.saveSubscription(),app.saveSubscription()]);
    assert.deepEqual(writes,[['landlord_subscription_admin_notes']]);
    assert.deepEqual(await reload(),{...original,admin_notes:'Reviewed by ' + role});
    const form = await reopen();
    assert.deepEqual(limits(),[7,51,4,3]);
    select('custom:trial');
    assert.deepEqual(limits(),[7,51,4,3]);
    select('starter:active');
    assert.deepEqual(limits(),[2,8,1,1]);
    select('custom:active');
    assert.deepEqual(limits(),[7,51,4,3]);
    form.unitLimit = 49;
    await app.saveSubscription();
    assert.match(decisions[0],/units from 51 to 49/);
    assert.equal(writes.length,1);
    assert.equal((await reload()).unit_limit,51);

    confirm = true;
    await Promise.all([app.saveSubscription(),app.saveSubscription()]);
    assert.equal(app.admin.formError,'');
    assert.deepEqual(writes.slice(1),[['landlord_subscriptions',['unit_limit','updated_by']]]);
    assert.equal((await reload()).unit_limit,49);
    const mixed = await reopen();
    mixed.notes = 'For the owner';
    mixed.adminNotes = 'Private ' + role;
    failNote = true;
    await app.saveSubscription();
    assert.match(app.admin.formError, /retry the note/);
    failNote = false;
    await app.saveSubscription();
    assert.deepEqual(writes.slice(2),[
      ['landlord_subscriptions',['notes','updated_by']],
      ['landlord_subscription_admin_notes'],['landlord_subscription_admin_notes']
    ]);
    const saved = await reload();
    assert.equal(saved.notes,'For the owner');
    assert.equal(saved.admin_notes,'Private ' + role);
    assert.equal(saved.unit_limit,49);
    assert.equal(saved.expires_at,original.expires_at);

    (await reopen()).unitLimit = 48;
    await db.query('update landlord_subscriptions set unit_limit=53 where landlord_id=$1',[owner.id]);
    await app.saveSubscription();
    assert.match(app.admin.formError,/Refresh and review/);
    assert.equal((await reload()).unit_limit,53);
    await db.query(`update landlord_subscriptions set subscription_plan='free', status='active', property_limit=1,
      unit_limit=1, personal_staff_limit=0, partner_connection_limit=1, expires_at='2099-12-31 23:59:59+00'
      where landlord_id=$1`, [owner.id]);
    writes.length = decisions.length = 0;
    const trial = await reopen();
    assert.equal(trial.planStatus,'free:active');
    select('starter:trial');
    assert.equal(trial.expiresAt,'');
    for (const date of ['', '2099-12-31', '2032-02-30', '2001-01-01']) {
      trial.expiresAt = date;
      await app.saveSubscription();
      assert.ok(app.admin.formError);
    }
    assert.equal(writes.length,0);
    assert.equal(decisions.length,0);
    const end = app.toDateInputValue(app.addDaysIso(18));
    trial.expiresAt = end;
    select('free:active');
    assert.equal(trial.expiresAt,'2099-12-31');
    select('starter:trial');
    assert.equal(trial.expiresAt,end);
    confirm = false;
    await app.saveSubscription();
    assert.ok(decisions[0].includes(end));
    assert.equal(writes.length,0);
    assert.equal((await reload()).subscription_plan,'free');
    confirm = true;
    await app.saveSubscription();
    assert.equal(writes.length,1);
    assert.equal((await reopen()).planStatus,'starter:trial');
    assert.equal(app.admin.subscriptionForm.expiresAt,end);
    assert.equal(new Date((await reload()).expires_at).toISOString(),end+'T23:59:59.000Z');

    await db.query("update landlord_subscriptions set status='suspended' where landlord_id=$1",[owner.id]);
    const suspended = await reopen();
    const promptCount = decisions.length, writeCount = writes.length;
    select('starter:trial');
    suspended.expiresAt = end;
    await app.saveSubscription();
    assert.match(app.admin.formError,/suspension/);
    assert.equal(decisions.length,promptCount);
    assert.equal(writes.length,writeCount);
    assert.equal((await reload()).status,'suspended');

    const staff = () => one('select * from profiles where id=$1',[ipm.id]);
    const company = () => one('select * from management_companies where leader_profile_id=$1',[leader.id]);
    app.openAdminStaffLimit(await staff());
    app.admin.staffLimitForm.planStatus = 'custom:active';
    app.applyStaffPlanStatusSelection();
    await app.saveAdminStaffLimit();
    assert.equal(app.admin.formError,'');
    const updated = await staff();
    assert.deepEqual([updated.staff_subscription_status,updated.staff_max_landlords,
      updated.staff_max_properties_per_landlord],['active',51,43]);

    app.openManagementLimit(await company());
    app.admin.managementLimitForm.planStatus = 'custom:active';
    app.applyManagementPlanStatusSelection();
    await app.saveManagementLimit();
    assert.equal(app.admin.formError,'');
    const managed = await company();
    assert.deepEqual([managed.subscription_status,managed.max_landlords,
      managed.max_properties,managed.max_staff],['active',45,410,70]);
  });
});
