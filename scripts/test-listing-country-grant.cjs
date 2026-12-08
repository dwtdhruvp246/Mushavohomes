// Isolated PostgreSQL role test (no network, no real countries or credentials).
const {PGlite}=require('@electric-sql/pglite');
const assert=require('node:assert/strict');
const fs=require('node:fs'), path=require('node:path');
const source=file=>fs.readFileSync(path.join(__dirname,'..',file),'utf8').replaceAll('\r','');
const migration=source('supabase/migrations/20261208130005_public_listing_currency.sql').trim();
const schema=source('rentradar_loop1_schema.sql');
const policy=schema.match(/create policy "countries public signup read"[^;]+;/)[0];
assert.ok(schema.includes(migration));
assert.ok(source('existing_database_patch.sql').includes(migration));
async function run() {
  const db=new PGlite();
  try {
    await db.exec(`create role anon;create role authenticated;
      create table countries(id uuid, currency_code text, archived_at timestamptz, market_enabled_by uuid);
      alter table countries enable row level security;
      insert into countries values
        ('00000000-0000-0000-0000-000000000001','MYR',null,null),
        ('00000000-0000-0000-0000-000000000002','USD',now(),null);`);
    await db.exec(policy);
    await db.exec(migration); await db.exec(migration);
    await db.exec('set role anon');
    const visible=await db.query("select currency_code from countries where id='00000000-0000-0000-0000-000000000001' and archived_at is null");
    assert.deepEqual(visible.rows,[{currency_code:'MYR'}]);
    assert.deepEqual((await db.query("select id from countries where id='00000000-0000-0000-0000-000000000002'")).rows,[]);
    await assert.rejects(db.query('select market_enabled_by from countries'),/permission denied/);
    await assert.rejects(db.query('select * from countries'),/permission denied/);
    await assert.rejects(db.query("update countries set currency_code='GBP'"),/permission denied/);
    console.log('PASS: idempotent column grant, canonical migration parity, active-only lookup under real RLS, no table-wide read or write granted.');
  } finally { await db.close(); }
}
run().catch(e=>{console.error(e);process.exitCode=1;});
