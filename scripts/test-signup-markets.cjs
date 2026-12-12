// Synthetic local database only. Exercises both direct registration RPCs and real country RLS.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const read = file => fs.readFileSync(path.join(__dirname,'..',file),'utf8').replaceAll('\r','');
const id = n => '40000000-0000-4000-8000-' + String(n).padStart(12,'0');

test('market settings protect new direct registrations, survive migrations, and preserve existing accounts', async () => {
  const db = new PGlite({extensions:{pgcrypto}});
  try {
    await db.exec(read('scripts/test-support/account-platform.sql'));
    await db.exec(read('scripts/test-support/session-fixture.sql'));
    const schema = read('rentradar_loop1_schema.sql');
    for (const part of schema.split(/^commit;[ \t]*$/mi)) {
      if (part.trim()) await db.exec(part + (/^begin;[ \t]*$/mi.test(part) ? '\ncommit;' : ''));
    }
    const migration = read('supabase/migrations/20261208211000_signup_markets.sql');
    const cumulative = read('existing_database_patch.sql');
    assert.ok(schema.includes(migration.trim()) && cumulative.includes(migration.trim()),'market migration matches both canonical SQL files');
    await db.exec(migration);
    await db.exec(migration);
    // Restore the current registration contract after replaying the original market migration.
    await db.exec(read('supabase/migrations/20261212120738_phase_two_tenant_privacy.sql'));

    const market = id(30);
    const asUser = async n => {
      await db.exec('reset role');
      await db.query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
      await db.exec('set role authenticated');
    };
    const enabled = async () => (await db.query('select signup_market_enabled($1) as open',[market])).rows[0].open;
    const landlord = () => db.query('select register_free_landlord($1,$2,$3) as id',['Fixture Owner','0840000006',market]);
    const tenant = () => db.query('select register_tenant_account($1,$2,p_country_id => $3) as id',['Fixture Tenant','0840000007',market]);
    await db.query("insert into countries(id,name,code,currency_code) values ($1,'Fixture Market','XF','XXX')",[market]);
    for (const n of [6,7,8,15]) {
      await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())',[id(n),'fixture'+n+'@example.invalid']);
    }
    await db.query("insert into profiles(id,email,full_name,role) values ($1,'fixture15@example.invalid','QA Admin','super_admin')",[id(15)]);
    await db.exec('set role anon');
    const listed = (await db.query('select * from signup_markets($1)',[market])).rows[0];
    assert.deepEqual(Object.keys(listed).sort(),['id','name','code','currency_code','signup_enabled'].sort());
    assert.equal(listed.signup_enabled,false);
    assert.equal(await enabled(),false);
    await asUser(6);
    await assert.rejects(landlord(),/signup is unavailable/);
    await asUser(7);
    await assert.rejects(tenant(),/signup is unavailable/);
    await db.exec('reset role');
    assert.equal((await db.query('select count(*)::int n from profiles where id in ($1,$2)',[id(6),id(7)])).rows[0].n,0);
    await db.query("update countries set market_enabled_at=now()+interval '1 day' where id=$1",[market]);
    assert.equal(await enabled(),false);
    await asUser(15);
    assert.equal((await db.query('update countries set market_enabled_at=now() where id=$1 returning id',[market])).rows.length,1);
    assert.equal(await enabled(),true);
    await asUser(6);
    await landlord();
    await asUser(7);
    const saved = (await tenant()).rows[0].id;
    await asUser(15);
    await db.query('update countries set market_enabled_at=null where id=$1',[market]);
    await asUser(7);
    assert.equal((await tenant()).rows[0].id,saved);
    assert.equal((await db.query('select my_account_access_state() as state')).rows[0].state,'active');
    const edit = await db.query('update countries set market_enabled_at=now() where id=$1 returning id',[market]);
    assert.equal(edit.rows.length,0);
    assert.equal(await enabled(),false);
    await asUser(6);
    assert.equal((await db.query('select my_account_access_state() as state')).rows[0].state,'active');
    await asUser(8);
    await assert.rejects(landlord(),/signup is unavailable/);
    await db.exec('reset role');
    await db.query('update countries set archived_at=now(),market_enabled_at=now() where id=$1',[market]);
    assert.equal(await enabled(),false);
    assert.deepEqual((await db.query('select * from signup_markets($1)',[market])).rows,[]);
  } finally {
    await db.close();
  }
});
