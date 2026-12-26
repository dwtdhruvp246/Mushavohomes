// AI1. Directly exercise the private context as its database owner, with the
// session and grants of invented application users. There is no network client.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const id = n => 'a1100000-0000-4000-8000-' + String(n).padStart(12, '0');
const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");

test('AI lease drafting checks active sessions, owner scope and individual grants', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  // The real extension does not ship with PGlite. Only exercise its SQL
  // contract, never an external credential, provider or persistence layer.
  await db.exec(`
    create schema vault;
    create table vault.secrets (id uuid primary key default gen_random_uuid(), secret text not null);
    create view vault.decrypted_secrets as select id, secret as decrypted_secret from vault.secrets;
    create function vault.create_secret(text) returns uuid language sql as $$
      insert into vault.secrets(secret) values ($1) returning id
    $$;
    revoke all on function vault.create_secret(text) from public;
  `);
  await install(db, readFileSync(join(__dirname,'..','rentradar_loop1_schema.sql'),'utf8').replaceAll('\r',''));
  const exec = q => db.exec(sql(q));
  const value = async (q,args=[]) => Object.values((await db.query(sql(q),args)).rows[0])[0];
  const login = async (actor,claims) => {
    await value("select set_config('request.jwt.claim.sub',$1,false),set_config('request.jwt.claims',$2,false)",
      [actor ? id(actor) : '', claims ? JSON.stringify(claims) : '']);
  };
  const context = async (actor,lease,claims) => {
    await login(actor,claims);
    return value('select mushavo_private.ai_lease_context($1)',[lease ? id(lease) : null]);
  };
  const denyAfter = async (actor,lease,change,fixtureActor) => {
    await login(fixtureActor);
    await exec('begin');
    try {
      await exec(change);
      assert.equal(await context(actor,lease),null,change);
    } finally { await exec('rollback'); }
  };
  await exec(`
    set timezone='UTC';
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),(#3,'leader@example.invalid',now()),
      (#4,'personal@example.invalid',now()),(#5,'employee@example.invalid',now()),(#6,'free@example.invalid',now()),
      (#7,'admin@example.invalid',now()),(#8,'staff@example.invalid',now()),
      (#41,'a@example.invalid',now()),(#42,'b@example.invalid',now()),(#43,'c@example.invalid',now()),
      (#46,'f@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#2,#4) then 'staff' when id=#3 then 'management_leader'
        when id=#5 then 'management_staff' when id in (#1,#6) then 'landlord' when id=#7 then 'super_admin'
        when id=#8 then 'admin_staff' else 'tenant' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,case when id=#2 then 'freelancer' else 'landlord' end,
        (select id from countries where code='ZW') from auth.users;
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,
      personal_staff_limit,partner_connection_limit) values (#1,'growth',5,10,2,2);
    insert into landlord_subscriptions(landlord_id) values (#6);
    update profiles set staff_subscription_status='active' where id=#2;
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address,country_id) values
      (#11,#1,'Owner homes','City','Street',null),
      (#12,#1,'IPM','City','Street',(select id from countries where code='ZA')),
      (#13,#1,'PMC','City','Street',null),(#16,#6,'Free','City','Street',null);
    insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values
      (#21,#11,'A',1,300),(#22,#12,'A',1,300),(#23,#13,'A',1,300),(#26,#16,'A',1,300);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      select v.tenant,p.id,v.owner,p.full_name,p.email,true from profiles p
      join (values (#51::uuid,#41::uuid,#1::uuid),(#52,#42,#1),(#53,#43,#1),(#56,#46,#6)) v(tenant,person,owner)
        on v.person=p.id;
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_view_leases,
        can_edit_leases,status,accepted_at) values
      (#1,#4,array[#11::uuid],true,true,true,'approved',now()),
      (#1,#2,array[#12::uuid],true,true,true,'approved',now());
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,
        property_ids,can_view_units,can_view_leases,can_create_leases,can_view_tenants)
      select id,#3,#1,array[#13::uuid],true,true,true,true from management_companies where leader_profile_id=#3;
    insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,can_view_units,
        can_view_leases,can_edit_leases,status,accepted_at)
      select id,#5,array[#13::uuid],true,true,true,'approved',now() from management_companies where leader_profile_id=#3;
    insert into leases(id,unit_id,tenant_id,landlord_id,start_date,end_date,monthly_rent,deposit_amount) values
      (#31,#21,#51,#1,current_date-60,current_date+120,301,401),
      (#32,#22,#52,#1,current_date-60,current_date+120,302,402),
      (#33,#23,#53,#1,current_date-60,current_date+120,303,403),
      (#36,#26,#56,#6,current_date-60,current_date+120,306,406);
  `);

  for (const role of ['anon','authenticated','service_role']) {
    assert.equal(await value("select has_function_privilege($1::name,'mushavo_private.ai_lease_context(uuid)','EXECUTE')",
      [role]),false,role);
  }
  for (const [actor,lease] of [[null,31],[1,null],[1,99],[1,36],[6,31],[2,31],[3,32],
    [2,36],[3,36],[4,31],[5,33],[7,31],[8,31],[41,31]]) {
    assert.equal(await context(actor,lease),null,'actor '+actor+', lease '+lease);
  }
  for (const claims of [{},{session_id:'invalid'},{session_id:id(6)},{session_id:id(99)}]) {
    assert.equal(await context(1,31,claims),null,'unusable session');
  }
  const saved = await value(`select jsonb_build_object('startDate',start_date,'endDate',end_date,'currency',currency_code)
    from leases where id=#32`);
  assert.ok(saved.currency);
  assert.deepEqual(await context(1,32),{...saved,tier:'paid',ownerId:id(1),country:'South Africa',
    propertyId:id(12),unitId:id(22),canSeeTenant:true,tenantId:id(52),canSeeFinance:true,rent:302,deposit:402});
  const free = await context(6,36);
  assert.equal(free.tier,'free');
  assert.equal(free.country,'Zimbabwe');
  assert.deepEqual(await context(2,32),{...saved,tier:'manager',ownerId:id(1),country:'South Africa',
    propertyId:id(12),unitId:id(22),canSeeTenant:false,tenantId:null,canSeeFinance:false,rent:null,deposit:null});
  const pmc = await context(3,33);
  assert.equal(pmc.tier,'manager');
  assert.equal(pmc.tenantId,id(53));
  assert.equal(pmc.canSeeTenant,true);
  assert.equal(pmc.canSeeFinance,false);
  assert.equal(pmc.rent,null);
  assert.equal(pmc.deposit,null);

  await denyAfter(1,31,"delete from auth.sessions where id=#1");
  await denyAfter(1,31,"update auth.sessions set not_after=now()-interval '1 hour' where id=#1");
  await denyAfter(1,31,"update landlord_subscriptions set expires_at=now()-interval '2 days' where landlord_id=#1");
  await denyAfter(2,32,"update landlord_subscriptions set access_suspended_at=now() where landlord_id=#1");
  await denyAfter(3,33,"update profiles set access_suspended_at=now() where id=#3");
  await denyAfter(2,32,"update profiles set staff_subscription_status='free' where id=#2");
  await denyAfter(2,32,"update profiles set staff_subscription_expires_at=current_date-1 where id=#2");
  await denyAfter(3,33,"update management_companies set subscription_expires_at=current_date-1 where leader_profile_id=#3");
  await denyAfter(2,32,"update staff_permissions set can_edit_leases=false where staff_profile_id=#2");
  await denyAfter(2,32,"update staff_permissions set can_view_properties=false where staff_profile_id=#2");
  await denyAfter(2,32,"update staff_permissions set contract_start_date=current_date+1 where staff_profile_id=#2");
  await denyAfter(3,33,"update management_landlord_permissions set can_view_units=false where leader_profile_id=#3");
  await denyAfter(3,33,"update management_landlord_permissions set can_view_tenants=false where leader_profile_id=#3");
  await denyAfter(3,33,"update management_landlord_permissions set contract_end_date=current_date-1 where leader_profile_id=#3");
  await denyAfter(3,33,"update management_landlord_permissions set status='suspended' where leader_profile_id=#3");
  // End the invented tenancy before each archive. Each case rolls back.
  const vacate = "select public.change_unit_occupancy('mark_vacant',#21,#31); ";
  await denyAfter(1,31,vacate+"select public.change_unit_occupancy('archive_property',#11)",1);
  await denyAfter(1,31,vacate+"select public.change_unit_occupancy('archive_unit',#21)",1);

  await login();
  await exec(`update staff_permissions set can_view_finance=true where staff_profile_id=#2;
    update management_landlord_permissions set can_view_payments=true where leader_profile_id=#3;`);
  const ipmFinance = await context(2,32);
  assert.equal(ipmFinance.tenantId,null);
  assert.equal(ipmFinance.canSeeFinance,true);
  assert.equal(ipmFinance.rent,302);
  assert.equal(ipmFinance.deposit,402);
  assert.equal((await context(3,33)).rent,303);

  // The service must supply the verified session even when calling as a
  // privileged database role. Every failure must also omit credentials.
  await login();
  for (const role of ['anon','authenticated','service_role']) {
    assert.equal(await value("select has_function_privilege($1::name,'public.ai1_lease_bridge(jsonb,text,jsonb)','EXECUTE')",
      [role]),role==='service_role',role);
    assert.equal(await value("select has_function_privilege($1::name,'mushavo_private.ai_lease_free_models(text,text[])','EXECUTE')",
      [role]),false,role);
    for (const table of ['mushavo_private.ai_lease_settings','mushavo_private.ai_lease_events']) {
      assert.equal(await value("select has_table_privilege($1::name,$2::text,'SELECT,INSERT,UPDATE,DELETE')",
        [role,table]),false,role+' direct '+table);
    }
  }
  const credential = 'fake1234567890', replacement = 'fake9876543210';
  const withoutSecrets = result => {
    assert.doesNotMatch(JSON.stringify(result),/fake1234567890|fake9876543210/);
    return result;
  };
  const bridge = (actor,command,data={},overrides={}) => {
    const identity = {sub:id(actor),session_id:id(actor),
      amr:[{method:'password',timestamp:Math.floor(Date.now()/1000)}],...overrides};
    return value('select public.ai1_lease_bridge($1::jsonb,$2,$3::jsonb)',
      [JSON.stringify(identity),command,JSON.stringify(data)]);
  };
  const denied = async (...args) => {
    const result = withoutSecrets(await bridge(...args));
    assert.equal(typeof result?.error,'string','denied '+args[1]+' for '+args[0]);
    return result.error;
  };
  const settings = async () => withoutSecrets(await bridge(7,'admin'));
  const preview = async (actor,lease) => {
    const result = withoutSecrets(await bridge(actor,'preview',{leaseId:id(lease)}));
    assert.ok(result.token && result.version, 'review request for '+actor);
    return result;
  };
  const reservation = async (actor,lease,request) => {
    const {version,token} = await preview(actor,lease);
    return {leaseId:id(lease),requestId:id(request),version,token,usd:0.03};
  };
  const initial = await settings();
  assert.equal(initial.enabled,false);
  assert.equal(initial.configured,false);
  assert.equal(initial.version,1);
  const model = {provider:'openai',model:'gpt-5.4-mini'};
  const config = {...model,key:credential,freeLimit:1,paidLimit:5,managerLimit:5,budgetUsd:5,enabled:true,version:1};
  await denied(1,'preview',{leaseId:id(31)});
  await denied(8,'admin');
  await denied(8,'save',config);
  await denied(1,'save',config);
  await denied(7,'save',config,{session_id:id(8)});
  await denied(7,'save',config,{amr:[{method:'password',timestamp:1}]});
  assert.equal((await settings()).version,1);
  assert.deepEqual(await bridge(7,'save',config),{ok:true});
  await denied(7,'save',config);
  const active = await settings();
  assert.equal(active.enabled,true);
  assert.equal(active.configured,true);
  assert.equal(active.version,2);
  await denied(8,'check',{...model,version:2});
  await denied(7,'check',{...model,version:2},{amr:[]});
  assert.equal((await bridge(7,'check',{...model,version:2})).key,credential);
  assert.equal((await bridge(7,'check',{...model,version:2,candidate:true})).key,null);
  assert.equal((await bridge(7,'check',{provider:'anthropic',version:2})).key,null);
  await denied(7,'save',{...config,provider:'anthropic',key:'',version:2});
  await denied(6,'preview',{leaseId:id(31)});
  await denied(41,'preview',{leaseId:id(31)});
  await denied(4,'preview',{leaseId:id(31)});
  await denied(5,'preview',{leaseId:id(33)});
  assert.equal((await preview(2,32)).country,'South Africa');

  const freeRequest = await reservation(6,36,101);
  await denied(6,'reserve',{...freeRequest,token:'invalid'});
  await denied(6,'reserve',{...freeRequest,usd:0});
  const freeResult = await bridge(6,'reserve',freeRequest);
  assert.equal(freeResult.key,credential);
  assert.equal(freeResult.country,'Zimbabwe');
  assert.equal(freeResult.provider,model.provider);
  assert.equal(freeResult.model,model.model);
  await denied(6,'reserve',freeRequest);
  assert.deepEqual(await bridge(6,'finish',{...freeRequest,ok:true,usd:0.005}),{ok:true});
  assert.match(await denied(6,'reserve',{...freeRequest,requestId:id(102)}),/daily/i);
  assert.match(await denied(6,'preview',{leaseId:id(36)}),/daily/i);
  const paidRequest = await reservation(1,31,103);
  assert.equal((await bridge(1,'reserve',paidRequest)).key,credential);
  await denied(1,'reserve',{...paidRequest,requestId:id(104)});
  assert.deepEqual(await bridge(1,'finish',{...paidRequest,ok:true,usd:0.001}),{ok:true});
  // A replay must also fail after the pending lock is gone with quota left.
  await denied(1,'reserve',paidRequest);
  assert.equal((await settings()).requests,2);
  const managerRequest = await reservation(2,32,105);
  assert.equal((await bridge(2,'reserve',managerRequest)).key,credential);
  await exec('update staff_permissions set can_edit_leases=false where staff_profile_id=#2');
  await denied(2,'finish',{...managerRequest,ok:true,usd:0.001});
  const usage = await settings();
  assert.equal(usage.failures,1);
  assert.equal(usage.usedUsd,0.007);
  const prior = await reservation(1,31,106);
  assert.deepEqual(await bridge(7,'save',{...config,key:replacement,budgetUsd:0.01,version:2}),{ok:true});
  assert.equal((await bridge(7,'check',{...model,version:3})).key,replacement);
  assert.equal(await value('select count(*)::int from vault.secrets where secret=$1',[credential]),0);
  assert.match(await denied(1,'reserve',prior),/changed/i);
  assert.match(await denied(1,'reserve',await reservation(1,31,107)),/budget/i);
  await denied(7,'remove',{version:2});
  await denied(8,'remove',{version:3});
  assert.deepEqual(await bridge(7,'remove',{version:3}),{ok:true});
  const removed = await settings();
  assert.equal(removed.enabled,false);
  assert.equal(removed.configured,false);
  assert.equal(await value('select count(*)::int from vault.secrets'),0);
  await denied(1,'preview',{leaseId:id(31)});

  // AI1.1. The free route can run with zero budget even with prior paid usage.
  // Probe and sample records must not grant access, rotate keys or count as drafts.
  const primary = 'fixture/first:free';
  const backups = ['test-two/text-v2.1:free','test-three/lease:free','test-four/clauses:free'];
  const router = {...config,version:removed.version,provider:'openrouter',model:primary,
    backups,budgetUsd:0,freeLimit:2};
  const sample = {provider:router.provider,model:primary,ok:true,sample:true};
  await denied(8,'record',sample);
  await denied(7,'record',sample,{amr:[]});
  await denied(7,'record',{...sample,model:'fixture/not-free'});
  await denied(7,'record',{...sample,provider:'openai'});
  assert.deepEqual(await bridge(7,'record',sample),{ok:true});
  const sampled = await settings();
  assert.ok(sampled.history.some(h=>h.action==='Sample' && h.model===primary && h.result==='Success'));
  assert.equal(sampled.requests,removed.requests);
  assert.equal(sampled.configured,false);
  await denied(8,'save',router);
  await denied(7,'save',router,{amr:[]});
  for (const invalid of [
    {key:''},{model:'fixture/paid'},{model:'openrouter/free'},{model:'openrouter/route:free'},
    {model:'a'.repeat(50)+'/'+'z'.repeat(115)+':free'}, {budgetUsd:1},{backups:'other/b:free'},
    {backups:[null]},{backups:[primary]},{backups:['fixture/paid']},
    {backups:[backups[0],backups[0]]},{backups:[...backups,'test-five/extra:free']}
  ]) await denied(7,'save',{...router,...invalid});
  await denied(7,'save',{...config,version:removed.version,budgetUsd:0});
  await denied(7,'save',{...config,version:removed.version,backups});
  assert.equal(await value('select count(*)::int from vault.secrets'),0);
  assert.deepEqual(await bridge(7,'save',router),{ok:true});

  // Replaying the deployment preserves a live selection and the original key.
  await install(db,readFileSync(join(__dirname,'..','supabase','migrations',
    '20261226090000_ai_lease_openrouter.sql'),'utf8'));
  const live = await settings();
  assert.equal(live.enabled,true);
  assert.equal(live.version,removed.version+1);
  assert.equal(live.model,primary);
  assert.deepEqual(live.backups,backups);
  assert.equal(live.budgetUsd,0);
  const checked = await bridge(7,'check',{provider:router.provider,candidate:false});
  assert.equal(checked.key,credential);
  assert.deepEqual(checked.backups,backups);
  assert.equal((await bridge(7,'check',{provider:'openai'})).key,null);
  await denied(8,'check',{provider:router.provider});
  await denied(41,'preview',{leaseId:id(31)});
  await denied(5,'preview',{leaseId:id(33)});
  await denied(2,'preview',{leaseId:id(32)});
  assert.deepEqual((await preview(6,36)).backups,backups);

  const attempt = {...await reservation(6,36,110),model:primary,usd:0};
  await denied(6,'recheck',attempt);
  await denied(6,'reserve',{...attempt,usd:0.01});
  await denied(6,'reserve',{...attempt,usd:null});
  const reserved = await bridge(6,'reserve',attempt);
  assert.equal(reserved.key,credential);
  assert.deepEqual(reserved.backups,backups);
  // The account has now used its last daily draft. Approved fallbacks still work.
  await denied(6,'preview',{leaseId:id(36)});
  await denied(6,'recheck',{...attempt,requestId:id(112)});
  await denied(6,'recheck',{...attempt,token:'stale'});
  await denied(1,'recheck',attempt);
  assert.deepEqual(await bridge(6,'recheck',attempt),{ok:true});
  assert.deepEqual(await bridge(6,'finish',{...attempt,ok:true,usedModel:backups[1]}),{ok:true});
  await denied(6,'recheck',attempt);
  const finished = await settings();
  assert.equal(finished.usedUsd,usage.usedUsd);
  assert.equal(finished.requests,live.requests+1);
  assert.ok(finished.history.some(h=>h.action==='Draft' && h.model===backups[1] && h.result==='Success'));

  const revoked = {...await reservation(3,33,113),usd:0};
  assert.equal((await bridge(3,'reserve',revoked)).key,credential);
  await exec('update management_landlord_permissions set can_view_tenants=false where leader_profile_id=#3');
  await denied(3,'recheck',revoked);
  await denied(3,'finish',{...revoked,ok:true,usedModel:primary});

  const wrong = {...await reservation(1,31,114),usd:0};
  assert.equal((await bridge(1,'reserve',wrong)).key,credential);
  await denied(1,'finish',{...wrong,ok:true,usedModel:'other/unapproved:free'});
  const charged = {...await reservation(1,31,115),usd:0};
  assert.equal((await bridge(1,'reserve',charged)).key,credential);
  await denied(1,'finish',{...charged,ok:true,usd:1,usedModel:primary});
  assert.equal((await settings()).usedUsd,usage.usedUsd);

  const pending = {...await reservation(1,31,116),usd:0};
  assert.equal((await bridge(1,'reserve',pending)).key,credential);
  assert.match(await denied(7,'save',{...config,key:replacement,version:live.version}),/Switch off free drafting/);
  assert.deepEqual(await bridge(7,'save',{...router,version:live.version,enabled:false,key:''}),{ok:true});
  await denied(1,'recheck',pending);
  await denied(1,'finish',{...pending,ok:true,usedModel:primary});
  const paused = await settings();
  assert.equal(paused.enabled,false);
  assert.deepEqual(paused.backups,backups);
  await denied(7,'save',{...config,key:'',version:paused.version});
  assert.deepEqual(await bridge(7,'save',{...config,key:replacement,version:paused.version}),{ok:true});
  const direct = await settings();
  assert.deepEqual(direct.backups,[]);
  assert.equal((await bridge(7,'check',{provider:router.provider})).key,null);
  assert.deepEqual(await bridge(7,'remove',{version:direct.version}),{ok:true});
  assert.equal(await value('select count(*)::int from vault.secrets'),0);
});
