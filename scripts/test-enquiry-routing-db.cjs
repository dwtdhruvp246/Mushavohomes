// AU4. This fixture uses disposable PGlite roles and locally simulated logins only.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '75000000-0000-4000-8000-' + String(n).padStart(12, '0');
const sql = text => text.replace(/#(\d+)/g, (_, n) => "'" + id(n) + "'");
const permissionError = e => e.code === '42501' || (e.code === 'P0001' &&
  /permission|not allowed|not authorized|cannot|access|assign|scheduling|schedule a viewing/i.test(e.message));

test('Available Units routes enquiries by property and independently checks every inbox action', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261224140000_enquiry_routing.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await providerFixture(db);
  await install(db, schema);

  const exec = query => db.exec(sql(query));
  const rows = async (query, args = []) => (await db.query(sql(query), args)).rows;
  const value = async (query, args) => Object.values((await rows(query, args))[0])[0];
  const login = async actor => {
    await exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)", [actor && actor !== 'anon' ? id(actor) : '']);
    if (actor) await exec(actor === 'anon' ? 'set role anon' : 'set role authenticated');
  };
  const authenticated = async (actor, query) => { await login(actor); await exec(query); };
  const listings = {}, leads = {};
  const catalogue = n => rows('select enquiries_enabled from get_public_unit_listings() where id=$1',[listings[n]]);
  const summary = async n => (await rows(`select enquiry_count::int as total, enquiries_enabled, public_visible
    from get_manageable_listing_units() where listing_id=$1`,[listings[n]]))[0];
  const receive = (n, viewing) => value(`select submit_listing_lead(
    $1,'Applicant',$3,$4,'Private question',
    case when $2::boolean then now()+interval '1 day' end)`,[listings[n],viewing,
      n===1?'applicant@example.invalid':'applicant'+n+'@example.invalid','5551234'+n]);
  const schedule = n => value("select schedule_listing_viewing($1, now()+interval '3 days','Visit')",[leads[n]]);
  const follow = (n,actor) => value("select add_listing_lead_followup($1,now()+interval '2 days','Private note',$2)",
    [leads[n],actor ? id(actor) : null]);
  const inbox = async n => rows(`select lead_email,can_schedule from get_listing_leads() where lead_id=$1`,[leads[n]]);
  const expectInbox = async (actor, expected) => {
    await login(actor);
    const ids = expected.map(n => leads[n]).sort();
    const message = 'inbox for actor ' + actor;
    assert.deepEqual((await rows('select lead_id from get_listing_leads()')).map(r=>r.lead_id).sort(),ids,message);
    assert.deepEqual((await rows('select id from listing_leads')).map(r=>r.id).sort(),ids,message);
  };
  const noDirectWrite = async (query, n) => {
    const result = await rows(query,[leads[n]]).catch(error => { assert.equal(error.code,'42501'); return []; });
    assert.deepEqual(result,[]);
  };
  const blocked = async (actor,n) => {
    await login(actor);
    assert.deepEqual(await inbox(n),[]);
    for (const table of ['listing_leads','viewing_requests','lead_followups','lead_activity']) {
      assert.deepEqual(await rows('select * from '+table+' where '+(table==='listing_leads'?'id':'lead_id')+'=$1',
        [leads[n]]),[],table+' for actor '+actor);
    }
    for (const rpc of ["set_listing_lead_status($1,'lost')",'toggle_listing_lead_saved($1,true)','convert_listing_lead($1)']) {
      await assert.rejects(rows('select '+rpc,[leads[n]]),permissionError);
    }
    await assert.rejects(schedule(n),permissionError);
    await assert.rejects(follow(n),permissionError);
    await noDirectWrite('update listing_leads set saved=true where id=$1 returning id',n);
  };

  // Owner 1 has self-managed, IPM and PMC properties. Owner 6 uses a PMC on Free.
  // The two employees initially publish without having any contact access.
  await exec(`
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),
      (#3,'leader@example.invalid',now()),(#4,'personal@example.invalid',now()),
      (#5,'employee@example.invalid',now()),(#6,'free@example.invalid',now()),
      (#7,'outside@example.invalid',now()),(#8,'zw@example.invalid',now()),
      (#9,'za@example.invalid',now()),(#10,'tenant@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#2,#4) then 'staff' when id=#3 then 'management_leader'
        when id=#5 then 'management_staff' when id in (#8,#9) then 'admin_staff' when id=#10 then 'tenant'
        else 'landlord' end)::user_role,case when id in (#2,#4,#5) then #1::uuid end,
        case when id=#2 then 'freelancer' else 'landlord' end,
        (select id from countries where code=case when auth.users.id=#9 then 'ZA' else 'ZW' end)
        from auth.users;
    insert into landlord_subscriptions(landlord_id,subscription_plan,property_limit,unit_limit,
      personal_staff_limit,partner_connection_limit) values (#1,'growth',5,10,2,2);
    insert into landlord_subscriptions(landlord_id) values (#6),(#7);
    update profiles set staff_subscription_status='active' where id=#2;
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address,country_id) values
      (#11,#1,'Self','City','Street',null),(#12,#1,'IPM','City','Street',(select id from countries where code='ZA')),
      (#13,#1,'PMC','City','Street',null),(#14,#1,'Leader only','City','Street',null),
      (#15,#6,'Free PMC','City','Street',null),(#16,#1,'Owner only','City','Street',null);
    insert into units(id,property_id,unit_number,bathrooms,monthly_rent) values
      (#21,#11,'A',1,300),(#22,#12,'A',1,300),(#23,#13,'A',1,300),
      (#24,#14,'A',1,300),(#25,#15,'A',1,300),(#26,#16,'A',1,300);
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_publish_listings,
        status,accepted_at) values (#1,#4,array[#11::uuid,#12::uuid,#13::uuid],true,true,'approved',now());
    insert into staff_landlord_requests(id,staff_profile_id,landlord_id,landlord_code)
      select #31,#2,id,landlord_code from profiles where id=#1;
    insert into management_landlord_requests(id,management_company_id,leader_profile_id,landlord_id,landlord_code)
      select case when p.id=#1 then #32::uuid else #33::uuid end,c.id,#3,p.id,p.landlord_code
      from management_companies c join profiles p on p.id in (#1,#6) where c.leader_profile_id=#3;
  `);
  const company = await value('select id from management_companies where leader_profile_id=#3');
  const approve = (kind,request,scope,grants) => value(`select approve_${kind}_landlord_request_with_permissions($1,$2::jsonb)`,
    [id(request),JSON.stringify({all_properties:!scope,property_ids:scope?.map(id)||[],can_view_units:true,
      can_publish_listings:true,...grants})]);
  const full = {can_manage_leads:true,can_schedule_viewings:true};
  await login(1);
  await approve('staff',31,[12],full);
  await approve('management',32,[13,14],full);
  await login(6);
  await approve('management',33,null,{can_manage_leads:true});
  await login();
  await exec(`insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,
        can_view_units,can_publish_listings,status,accepted_at)
      select id,#5,array[#13::uuid],true,true,'approved',now() from management_companies where leader_profile_id=#3`);
  for (const [n,publisher] of [[1,4],[2,2],[3,5],[4,3],[5,3],[6,1]]) {
    const path = id(publisher)+'/'+id(n+20)+'/fixture.jpg';
    await login();
    await rows("insert into storage.objects(bucket_id,name) values ('listing-photos',$1)",[path]);
    await login(publisher);
    listings[n] = await value(`select upsert_unit_listing($1,'published','Vacancy','Summary','City',
      'available',current_date,true,true,array[$2::text])`,[id(n+20),path]);
  }

  await t.test('anonymous requests use the property country and notify the current principal, never a publisher by default', async () => {
    for (const [n,manager] of [[1,1],[2,2],[3,3],[4,3],[5,3],[6,1]]) {
      await login('anon');
      assert.deepEqual(await catalogue(n),[{enquiries_enabled:true}]);
      const viewing = n !== 6;
      const lead = leads[n] = await receive(n,viewing);
      await login();
      assert.deepEqual(await rows(`select ll.manager_profile_id, ll.management_company_id,
        ll.landlord_id, c.code, ll.status from listing_leads ll join countries c on c.id=ll.country_id where ll.id=$1`,
        [lead]),[{manager_profile_id:id(manager),management_company_id:manager===3?company:null,
          landlord_id:id(n===5?6:1),code:n===2?'ZA':'ZW',status:viewing?'viewing_requested':'new'}]);
      const notifications = await rows('select profile_id,type,message from notifications where related_id=$1',[lead]);
      assert.equal(notifications.length,1);
      assert.equal(notifications[0].profile_id,id(manager));
      assert.equal(notifications[0].type,viewing?'viewing_requested':'listing_lead_created');
      assert.doesNotMatch(notifications[0].message,/applicant|5551234|private question/i);
      assert.equal(await value(`select count(*)::int from viewing_requests v join listing_leads l on l.id=v.lead_id
        where l.id=$1 and v.country_id=l.country_id and v.requested_for is not null and v.status='requested'`,[lead]),
        Number(viewing));
    }
    await login('anon');
    await assert.rejects(rows('select * from get_listing_leads()'),{code:'42501'});
  });

  await t.test('owners see counts on managed properties while contacts and notes follow the assigned inbox', async () => {
    await expectInbox(1,[1,6]);
    for (const n of [1,2,3,4,6]) {
      assert.deepEqual(await summary(n),{total:1,enquiries_enabled:true,public_visible:true});
    }
    await expectInbox(6,[]);
    assert.deepEqual(await summary(5),{total:1,enquiries_enabled:true,public_visible:true});
    await expectInbox(2,[2]);
    assert.equal((await summary(2)).total,null);
    await follow(2);
    await expectInbox(3,[3,4,5]);
    assert.equal((await summary(3)).total,null);
    await follow(3);
    for (const actor of [4,5,7,10]) await expectInbox(actor,[]);
    await expectInbox(8,[1,3,4,5,6]);
    await expectInbox(9,[2]);
    for (const [actor,n] of [[1,2],[1,3],[6,5],[4,1],[5,3],[2,3],[3,2],[7,2],[10,3],[8,2]]) {
      await blocked(actor,n);
    }
  });

  await t.test('personal staff require separate grants for handling leads and scheduling, limited to self-managed assignments', async () => {
    await authenticated(1,'update staff_permissions set can_manage_leads=true where staff_profile_id=#4');
    await expectInbox(4,[1]);
    assert.deepEqual(await inbox(1),[{lead_email:'applicant@example.invalid',can_schedule:false}]);
    await value('select toggle_listing_lead_saved($1,true)',[leads[1]]);
    await value("select set_listing_lead_status($1,'follow_up')",[leads[1]]);
    assert.equal(await value("select saved from get_listing_leads('follow_up') where lead_id=$1",[leads[1]]),true);
    await follow(1);
    await assert.rejects(follow(1,7),permissionError);
    await assert.rejects(schedule(1),permissionError);
    await assert.rejects(rows("select set_listing_lead_status($1,'viewing_scheduled')",[leads[1]]),permissionError);
    await authenticated(1,'update staff_permissions set can_schedule_viewings=true where staff_profile_id=#4');
    await login(4);
    assert.equal((await inbox(1))[0].can_schedule,true);
    await schedule(1);
    assert.equal(await value("select status from listing_leads where id=$1",[leads[1]]),'viewing_scheduled');
    await blocked(4,2);
    await blocked(4,6);
    await authenticated(1,'update staff_permissions set can_manage_leads=false where staff_profile_id=#4');
    await blocked(4,1);
  });

  await t.test('the company and employee must both allow the action on that property', async () => {
    await login(3);
    assert.equal((await inbox(5))[0].can_schedule,false);
    await assert.rejects(schedule(5),permissionError);
    await exec('update management_staff_permissions set can_manage_leads=true where staff_profile_id=#5');
    await expectInbox(5,[3]);
    await assert.rejects(schedule(3),permissionError);
    await authenticated(3,'update management_staff_permissions set can_schedule_viewings=true where staff_profile_id=#5');
    await login(5);
    assert.equal((await inbox(3))[0].can_schedule,true);
    await schedule(3);
    await blocked(5,4);
    await blocked(5,5);
    await authenticated(1,'update management_landlord_permissions set can_schedule_viewings=false where landlord_id=#1');
    for (const actor of [3,5]) {
      await login(actor);
      assert.equal((await inbox(3))[0].can_schedule,false);
      await assert.rejects(schedule(3),permissionError);
    }
    await authenticated(3,'update management_staff_permissions set can_manage_leads=false where staff_profile_id=#5');
    await blocked(5,3);
    await expectInbox(3,[3,4,5]);
    await authenticated(3,`update management_staff_permissions set can_manage_leads=true,can_schedule_viewings=true
      where staff_profile_id=#5`);
  });

  await t.test('direct writes cannot change routing, add notes or bypass the scheduler', async () => {
    await login(1);
    await noDirectWrite('update listing_leads set manager_profile_id=#7 where id=$1 returning id',1);
    await noDirectWrite("update viewing_requests set status='scheduled' where lead_id=$1 returning id",1);
    await noDirectWrite('update lead_followups set assigned_to=#7 where lead_id=$1 returning id',1);
    await noDirectWrite("insert into lead_activity(lead_id,activity_type) values($1,'created') returning id",1);
    await noDirectWrite("insert into lead_followups(lead_id,due_at) values($1,now()) returning id",1);
    await noDirectWrite(`insert into viewing_requests(lead_id,listing_id,unit_id,property_id,landlord_id)
      select id,listing_id,unit_id,property_id,landlord_id from listing_leads where id=$1 returning id`,1);
  });

  await t.test('a withdrawn manager grant leaves a visible listing closed to both forms of enquiry', async () => {
    await authenticated(1,`update management_landlord_permissions set can_manage_leads=false where landlord_id=#1;
      update staff_permissions set can_manage_leads=false where staff_profile_id=#2`);
    for (const n of [2,3]) {
      assert.deepEqual(await summary(n),{total:1,enquiries_enabled:false,public_visible:true});
    }
    for (const [actor,n] of [[1,2],[1,3],[2,2],[3,3],[5,3]]) await blocked(actor,n);
    await expectInbox(3,[5]);
    await login('anon');
    for (const n of [2,3]) {
      assert.deepEqual(await catalogue(n),[{enquiries_enabled:false}]);
      for (const viewing of [false,true]) {
        await assert.rejects(receive(n,viewing),/enquiries are currently unavailable/i);
      }
    }
    assert.deepEqual(await catalogue(5),[{enquiries_enabled:true}]);
    await login();
    assert.equal(await value('select count(*)::int from listing_leads'),6);
    assert.equal(await value("select count(*)::int from viewing_requests where status='requested'"),5);
    assert.equal(await value(`select count(*)::int from notifications
      where type in ('listing_lead_created','viewing_requested')`),6);
  });

  await t.test('reconnection requires a fresh grant and replacing an IPM never transfers old contacts', async () => {
    await login();
    await exec(`update staff_permissions set status='suspended',can_manage_leads=true,can_schedule_viewings=true
        where staff_profile_id=#2;
      update staff_landlord_requests set status='pending',reviewed_by=null,reviewed_at=null where id=#31;
      update management_landlord_permissions set status='suspended' where landlord_id=#6;
      update management_landlord_requests set status='pending',reviewed_by=null,reviewed_at=null where id=#33`);
    await login(6);
    await approve('management',33,null,{});
    assert.deepEqual(await summary(5),{total:1,enquiries_enabled:false,public_visible:false});
    await blocked(1,2);
    await login(1);
    await approve('staff',31,[12],{});
    assert.deepEqual(await summary(2),{total:1,enquiries_enabled:false,public_visible:false});
    await login();
    await exec(`update staff_permissions set status='suspended' where staff_profile_id=#2;
      insert into auth.users(id,email,email_confirmed_at) values (#40,'replacement@example.invalid',now());
      insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id,staff_subscription_status)
        select id,email,email,'staff',#1,'freelancer',(select id from countries where code='ZW'),'active'
        from auth.users where id=#40;
      insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_publish_listings,
        can_manage_leads,can_schedule_viewings,status,accepted_at)
      values (#1,#40,array[#12::uuid],true,true,true,true,'approved',now())`);
    await blocked(2,2);
    await blocked(40,2);
    await login(40);
    const reused = await value(`select upsert_unit_listing(#22,'published','Current vacancy','Summary','City',
      'available',current_date,true,true,$1::text[])`,[[id(2)+'/'+id(22)+'/fixture.jpg']]);
    assert.equal(reused,listings[2]);
    await login('anon');
    const next = await receive(2,false);
    await login(40);
    assert.deepEqual(await rows('select lead_id from get_listing_leads()'),[{lead_id:next}]);
    await blocked(2,2);
    await login();
    await install(db,migration);
    await install(db,read('supabase/migrations/20261224160000_listing_handover.sql'));
    await install(db, read('supabase/migrations/20261224180000_listing_lease_and_enquiry_controls.sql'));
    await login(1);
    assert.equal((await summary(2)).total,2);
    await blocked(40,2);
  });
});
