// Public form methods and Postgres roles. All people, email addresses and identity values are synthetic.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture,install} = require('./rehearse-ledger-upgrade.cjs');
const root = path.join(__dirname,'..');
const read = file => fs.readFileSync(path.join(root,file),'utf8').replaceAll('\r','');
const id = n => '01000000-0000-4000-8000-' + String(n).padStart(12,'0');

function signup(mode) {
  const signups = [], calls = [];
  const provider = {
    auth: {
      getSession: async () => ({data:{session:null}}),
      signUp: async payload => {
        signups.push(payload);
        return {data:{user:{id:'new'}, session:mode==='immediate' ? {user:{id:'new'}} : null}};
      },
      signOut: async () => ({error:null})
    },
    rpc: async (name,args) => {
      calls.push({name,args});
      return name==='signup_market_enabled' ? {data:true} : {data:'profile',error:null};
    }
  };
  const window = {supabase:{createClient: () => provider}, setTimeout() {}};
  const source = [...read('tenant-signup.html').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(m=>m[1]).find(s=>s.includes('function tenantSignupPage()'));
  const page = vm.runInNewContext(read('password-security.js')+'\n'+read('signup-markets.js')+'\n'+source+'\ntenantSignupPage()', {window,URLSearchParams,TextEncoder});
  Object.assign(page.form,{fullName:'Sample Tenant',phone:'+00 123456',countryId:'market',email:'tenant@example.invalid',password:'synthetic-password',confirmPassword:'synthetic-password'});
  page.publicCountries = [{id:'market',signup_enabled:true}];
  return {page,signups,calls};
}

test('signup with email confirmation sends only the tenant contact and market metadata to Auth', async () => {
  const {page,signups,calls} = signup('confirm');
  await page.signUp();
  assert.equal(signups.length,1);
  assert.deepEqual(Object.keys(signups[0].options.data).sort(),['country_id','full_name','mushavo_signup','phone']);
  assert.match(page.successMessage,/Check your email/);
  assert.deepEqual(calls.map(r=>r.name),['signup_market_enabled']);
  for (const file of ['tenant-signup.html','landlord-signup.html']) assert.doesNotMatch(read(file),/signup_identity_exists/);
  for (const file of ['tenant-signup.html','client.html']) {
    assert.doesNotMatch(read(file),/\b(?:p_)?(?:applicant_)?id_number\b|\bidNumber\b|\bawaitingId\b/i);
  }
});

test('an immediate session finishes signup without requesting or transmitting identity numbers', async () => {
  const {page,signups,calls} = signup('immediate');
  await page.signUp();
  assert.equal(page.form.password,'');
  assert.equal(page.form.confirmPassword,'');
  assert.equal(signups.length,1);
  assert.deepEqual(Object.keys(signups[0].options.data).sort(),['country_id','full_name','mushavo_signup','phone']);
  assert.deepEqual(calls.map(r=>r.name),['signup_market_enabled','signup_market_enabled','register_tenant_account']);
  assert.deepEqual({...calls.at(-1).args},{p_full_name:'Sample Tenant',p_phone:'+00 123456',p_country_id:'market'});
  assert.match(page.successMessage,/account created/i);
});

test('pre-Phase 2 migration preserves relationships on retry and erases only proven own Auth copies', async () => {
  const db = new PGlite({extensions:{pgcrypto}});
  try {
    await providerFixture(db);
    // Historical fixture. Phase 2 registration and upgrades are covered in test-phase-two-privacy.cjs.
    await install(db,read('rentradar_loop1_schema.sql').split('-- Phase 2 customer data protection:')[0]);
    const migrations = fs.readdirSync(path.join(root,'supabase/migrations')).filter(name=>name.startsWith('20261208160002')||name.startsWith('20261208211000')).sort();
    for (const name of migrations) await install(db,read('supabase/migrations/'+name));
    const as = async n => {
      await db.exec('reset role');
      await db.query("select set_config('request.jwt.claim.sub',$1,false)",[id(n)]);
      await db.exec('set role authenticated');
    };
    const sql = query => db.exec(query.replace(/#(\d+)/g,(_,n)=>"'"+id(n)+"'"));
    const row = async (query,args=[]) => (await db.query(query,args)).rows[0];
    const reg = (subject,phone='00123456',national='TEST-ID') => db.query('select register_tenant_account($1,$2,$3,$4) as tenant',['Tenant '+subject,phone,national,id(20)]);
    await sql(`insert into countries(id,name,code,market_enabled_at) values(#20,'Fixture country','ZZ',now());
      insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
      (#1,'legacy@example.invalid',now(),'{"mushavo_signup":"tenant_direct","id_number":"TEST-ID","owner-note":"preserve"}'),
      (#2,'other@example.invalid',now(),'{"mushavo_signup":"tenant_direct","id_number":"someone-else"}'),
      (#3,'unverified@example.invalid',null,'{"mushavo_signup":"tenant_direct","id_number":"NOT-VERIFIED"}'),
      (#4,'landlord@example.invalid',now(),'{}'),(#5,'fresh@example.invalid',now(),'{"mushavo_signup":"tenant_direct"}');
      insert into auth.identities(id,user_id,provider,provider_id,identity_data) values
      (#41,#1,'email',#1,'{"id_number":"TEST-ID","preserve":"identity claim"}'),
      (#42,#1,'google','fixture-1','{"id_number":"unrelated-provider"}'),
      (#43,#2,'email',#2,'{"id_number":"not-a-match"}');
      insert into public.profiles(id,email,full_name,role) values (#4,'landlord@example.invalid','Landlord','landlord');`);
    for (const role of ['anon','authenticated']) for (const func of ['signup_identity_exists(text,text)','tenant_signup_identity_exists(text,text,text)']) {
      assert.equal((await row("select has_function_privilege($1,$2,'execute') as permitted",[role,func])).permitted,false);
    }
    await as(1);
    const t = (await reg(1)).rows[0].tenant;
    await db.exec('reset role');
    assert.deepEqual((await row('select raw_user_meta_data data from auth.users where id=$1',[id(1)])).data, {mushavo_signup:'tenant_direct','owner-note':'preserve'});
    assert.deepEqual((await row('select identity_data data from auth.identities where id=$1',[id(41)])).data, {preserve:'identity claim'});
    assert.equal((await row("select identity_data->>'id_number' value from auth.identities where id=$1",[id(42)])).value,'unrelated-provider');
    await sql('set request.jwt.claim.sub = #4');
    await db.query('update public.tenants set landlord_id=$1 where id=$2',[id(4),t]);
    await as(1);
    assert.equal((await reg(1,'99887766','REPLACEMENT')).rows[0].tenant,t);
    await db.exec('reset role');
    assert.deepEqual(await row('select landlord_id,id_number,phone from tenants where id=$1',[t]),{landlord_id:id(4),id_number:'TEST-ID',phone:'00123456'});
    await as(2);
    await assert.rejects(reg(2,'00333333','test-id'),/exists|details|duplicate/i);
    await assert.rejects(reg(2,'00 123456','NEW-ID'),/exists|details|duplicate/i);
    await reg(2,'00777777','NEW-ID');
    await as(3);
    await reg(3,'00333333','NOT-VERIFIED');
    await as(4);
    await assert.rejects(reg(4),/eligible|login|profile/i);
    await as(5);
    await reg(5,'00555555','CLEAN-ID');
    await db.exec('reset role');
    assert.equal((await row("select raw_user_meta_data->>'id_number' value from auth.users where id=$1",[id(3)])).value,'NOT-VERIFIED');
    assert.equal((await row("select raw_user_meta_data->>'id_number' value from auth.users where id=$1",[id(2)])).value,'someone-else');
    assert.equal((await row("select identity_data->>'id_number' value from auth.identities where id=$1",[id(43)])).value,'not-a-match');
    await db.query('update public.profiles set access_suspended_at=now() where id=$1',[id(1)]);
    await as(1);
    await assert.rejects(reg(1),/eligible|suspended/i);
    await db.exec('reset role');
    await db.query('update public.profiles set access_suspended_at=null,archived_at=now() where id=$1',[id(1)]);
    await as(1);
    await assert.rejects(reg(1),/eligible|archived/i);
  } finally { await db.close(); }
});
