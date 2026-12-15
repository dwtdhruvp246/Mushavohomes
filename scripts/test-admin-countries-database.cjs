// Exercise the real RPC, policies and auth helpers against invented records only.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture,install} = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname,'..',file),'utf8').replaceAll('\r','');
const id = n => '71000000-0000-4000-8000-'+String(n).padStart(12,'0');

test('admin staff profiles and their country access commit together', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261215150000_atomic_admin_countries.sql').trim();
  assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await providerFixture(db);
  await install(db,schema);
  await install(db,migration);
  const fixture = sql => db.exec('reset role; '+sql.replace(/#(\d+)/g, (_,n) => "'"+id(n)+"'"));
  const login = async (actor,claims='') => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false), set_config('request.jwt.claims',$2,false)",[id(actor),claims]);
    await db.exec('set role authenticated');
  };
  const save = async (ids=[13,11], expected=[11,12], target=2) => (await db.query(
    "select public.save_admin_staff_countries($1,'Updated name','new@example.invalid','222',$2,$3) as saved",
    [id(target),ids?.map(id),expected?.map(id)]
  )).rows[0].saved;
  const state = async () => (await db.query(`select p.country_id as primary_id,p.full_name,p.email,p.phone,
    a.country_id,a.assigned_by,a.created_at from public.profiles p
    join public.admin_staff_country_assignments a on a.staff_profile_id=p.id
    where p.id=$1 order by a.country_id`,[id(2)])).rows;
  await fixture(`
    insert into public.countries(id,name) values (#11,'Market one'), (#12,'Market two'), (#13,'Market three'), (#14,'Old market');
    update public.countries set archived_at=now() where id=#14;
    insert into auth.users(id,email) values (#1,'admin@example.invalid'),(#2,'team@example.invalid'),
      (#3,'peer@example.invalid'),(#4,'suspended@example.invalid'),(#5,'archived@example.invalid');
    insert into public.profiles(id,email,full_name,role,country_id,phone) values
      (#1,'admin@example.invalid','Admin','super_admin',null,''),
      (#2,'team@example.invalid','Staff','admin_staff',#11,'111'),
      (#3,'peer@example.invalid','Colleague','admin_staff',#11,''),
      (#4,'suspended@example.invalid','Suspended','super_admin',null,''),
      (#5,'archived@example.invalid','Archived','admin_staff',#11,'');
    update public.profiles set access_suspended_at=now() where id=#4;
    update public.profiles set archived_at=now() where id=#5;
    insert into public.admin_staff_country_assignments(staff_profile_id,country_id,assigned_by) values (#2,#12,#1);
  `);
  await login(1);
  const before = await state();
  assert.deepEqual(before.map(r=>r.country_id),[id(11),id(12)]);

  await t.test('admin staff can read plan options but cannot post a price change', async () => {
    const change = 'update public.pricing_plans set monthly_amount=monthly_amount where id=$1 returning id';
    const {id:planId} = (await db.query('select id from public.pricing_plans limit 1')).rows[0];
    assert.equal((await db.query(change,[planId])).rows.length,1);
    await login(2);
    assert.equal((await db.query('select id from public.pricing_plans where id=$1',[planId])).rows.length,1);
    assert.equal((await db.query(change,[planId])).rows.length,0);
    assert.equal((await db.query('delete from public.pricing_plans where id=$1 returning id',[planId])).rows.length,0);
    await login(1);
  });

  await t.test('requires an active super administrator and recent password sign-in', async () => {
    await db.exec('reset role; set role anon');
    await assert.rejects(save(), {code:'42501'});
    for (const actor of [2,3,4]) {
      await login(actor);
      await assert.rejects(save(), {code:'42501'});
    }
    await login(1, JSON.stringify({session_id:id(1),amr:[{method:'password',timestamp:1}]}));
    await assert.rejects(save(), {code:'PT403'});
    await login(1);
    for (const target of [1,5,99]) await assert.rejects(save(undefined,undefined,target),{code:'42501'});
    assert.deepEqual(await state(),before);
  });

  await t.test('rejects stale, missing, archived and duplicate countries without writing', async () => {
    for (const ids of [[],[11,14],[11,99],[11,11]]) await assert.rejects(save(ids), {code:'22023'});
    await assert.rejects(save([11],[11]), {code:'40001'});
    assert.deepEqual(await state(),before);
  });

  await t.test('a failed final insertion rolls back both the profile and the removed country', async () => {
    await fixture(`
      create function public.block_test_country() returns trigger language plpgsql as $$
      begin
        if new.country_id = #13 and exists(select from public.profiles where id=#2 and country_id=#13)
            and not exists(select from public.admin_staff_country_assignments where staff_profile_id=#2 and country_id=#12) then
          raise exception 'Simulated assignment interruption';
        end if;
        return new;
      end;
      $$;
      create trigger fail_test_country before insert on public.admin_staff_country_assignments
        for each row execute function public.block_test_country();
    `);
    await login(1);
    await assert.rejects(save(),/Simulated assignment interruption/);
    assert.deepEqual(await state(),before);
    await fixture('drop trigger fail_test_country on public.admin_staff_country_assignments');
    await login(1);
  });

  await t.test('replacement changes only the selected staff member and preserves retained grants', async () => {
    assert.equal(await save([13,11],[12,11]),id(2));
    const after = await state();
    assert.deepEqual(after.map(r=>r.country_id),[id(11),id(13)]);
    assert.deepEqual(after[0],{...before[0],primary_id:id(13),full_name:'Updated name',email:'new@example.invalid',phone:'222'});
    assert.equal(after[1].assigned_by,id(1));
    await assert.rejects(save([11,12]),{code:'40001'});
    assert.deepEqual(await state(),after);
    for (const [actor,allowed] of [[2,[true,false,true]],[3,[true,false,false]]]) {
      await login(actor);
      const rows = await Promise.all([11,12,13].map(n => db.query('select public.is_admin_staff_for_country($1) as allowed',[id(n)])));
      assert.deepEqual(rows.map(row=>row.rows[0].allowed),allowed);
    }
  });
});
