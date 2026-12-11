const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { before, after, test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const db = new PGlite({ extensions: { pgcrypto } });
const ids = [1, 2, 3, 4].map(n => '00000000-0000-0000-0000-00000000000' + n);
const [admin, regional, leader, staff] = ids;
let company;
const root = path.join(__dirname, '..');
let country;

async function asUser(id) {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [id || '']);
  await db.exec(id ? 'set role authenticated' : 'set role anon');
}

before(async () => {
  await providerFixture(db);
  await install(db, readFileSync(path.join(root, 'rentradar_loop1_schema.sql'), 'utf8').replaceAll('\r',''));
  country = (await db.query("select id, name from countries where code='ZW' limit 1")).rows[0];
  for (const [i, role] of ['super_admin','admin_staff','management_leader','management_staff'].entries()) {
    const email = 'fixture' + i + '@example.invalid';
    await db.query('insert into auth.users(id,email,email_confirmed_at) values ($1,$2,now())', [ids[i],email]);
    await db.query('insert into public.profiles(id, full_name, email, role, country_id) values($1,$2,$3,$4,$5)',
      [ids[i], 'Fixture ' + i, email,role,country.id]);
  }
  company = (await db.query('select id from management_companies where leader_profile_id=$1',[leader])).rows[0].id;
  await db.query("insert into management_staff_permissions(management_company_id,staff_profile_id,status) values($1,$2,'approved')",
    [company,staff]);
});
after(() => db.close());

test('a signed-out private request accepts optional fields and a retry once', async () => {
  await asUser(null);
  const sql = 'select public.submit_account_request($1,$2,$3,$4,$5)';
  const values = ['deletion',' PERSON@example.invalid ', '',country.name,''];
  await db.query(sql, values);
  await db.query(sql, values);
  await assert.rejects(db.query(sql,['unknown','bad','','','']));
  await assert.rejects(db.query(sql,['privacy','a@example.invalid','','','x'.repeat(4001)]));
  await db.exec('reset role');
  const rows = (await db.query("select email, source, enquiry_type from enquiries where source='account_request'")).rows;
  assert.deepEqual(rows,[{email:'person@example.invalid',source:'account_request',enquiry_type:'deletion'}]);
  assert.equal((await db.query('select count(*)::int n from auth.users')).rows[0].n,4);
});

test('only the active super administrator can triage privacy requests', async () => {
  await asUser(regional);
  assert.equal((await db.query("select id from enquiries where source='account_request'")).rows.length,0);
  assert.equal((await db.query("update enquiries set status='resolved' where source='account_request' returning id")).rows.length,0);
  await asUser(admin);
  assert.equal((await db.query("update enquiries set status='in_progress' where source='account_request' returning id")).rows.length,1);
  await db.exec('reset role');
  await db.query('update profiles set access_suspended_at=now() where id=$1',[admin]);
  await asUser(admin);
  assert.equal((await db.query("select id from enquiries where source='account_request'")).rows.length,0);
  await assert.rejects(db.query('select public.archive_management_company($1)',[company]),/administrator/i);
  await db.exec('reset role');
  await db.query('update profiles set access_suspended_at=null where id=$1',[admin]);
});

test('the company and leader archive together and staff logins survive membership removal', async () => {
  await asUser(regional);
  await assert.rejects(db.query('select public.archive_management_company($1)',[company]),/administrator/i);
  await asUser(admin);
  await db.query('select public.archive_management_company($1)',[company]);
  await db.exec('reset role');
  const q = 'select c.archived_at is not null as company, p.archived_at is not null as leader from management_companies c join profiles p on p.id=c.leader_profile_id where c.id=$1';
  assert.deepEqual((await db.query(q,[company])).rows[0],{company:true,leader:true});
  await asUser(admin);
  await db.query('select public.unarchive_management_company($1)',[company]);
  await db.exec('reset role');
  assert.deepEqual((await db.query(q,[company])).rows[0],{company:false,leader:false});
  await db.query("update profiles set archived_at='2010-01-02' where id=$1",[leader]);
  await asUser(admin);
  await db.query('select public.archive_management_company($1)',[company]);
  await db.query('select public.unarchive_management_company($1)',[company]);
  await db.exec('reset role');
  assert.deepEqual((await db.query(q,[company])).rows[0],{company:false,leader:true});
  await db.query('update profiles set archived_at=null where id=$1',[leader]);
  await asUser(leader);
  await db.query('select public.permanently_delete_management_staff_account($1)',[staff]);
  await db.exec('reset role');
  assert.equal((await db.query('select id from auth.users where id=$1',[staff])).rows.length,1);
  assert.equal((await db.query('select id from management_staff_permissions where staff_profile_id=$1',[staff])).rows.length,0);
});
