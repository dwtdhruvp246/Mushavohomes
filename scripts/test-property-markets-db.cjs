// Real row policies, RPCs and currency triggers in a disposable PostgreSQL database.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');
const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const id = n => '73000000-0000-4000-8000-' + String(n).padStart(12,'0');
const sql = text => text.replace(/#(\d+)/g, (_,n) => "'" + id(n) + "'");
const denied = { code:'42501' }, mismatch = { code:'23514' };

test('property country, denominations and conversion access use the correct account', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const previous = read('supabase/migrations/20261216095000_operating_currencies.sql').trim();
  const migration = read('supabase/migrations/20261216150000_property_markets.sql').trim();
  const rows = async (query,args=[]) => (await db.query(sql(query),args)).rows;
  const value = async (query,args) => Object.values((await rows(query,args))[0])[0];
  const exec = query => db.exec(sql(query));
  const login = async actor => {
    await exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)",[actor ? id(actor) : '']);
    if (actor) await exec('set role authenticated');
  };
  const rates = () => value('select public.can_use_currency_rates()');
  const settings = () => rows('select * from public.property_market_settings(#1)');
  const market = code => value('select id from countries where code=$1',[code]);
  const add = (location,currency) => rows(`insert into properties(landlord_id,name,city,address,country_id,currency_code)
    values (#1,'House','City','Street',$1,$2)`,[location,currency]);
  const effective = () => value('select effective_currency_code(p) from properties p where id=#11');
  await providerFixture(db);
  assert.ok(schema.includes(previous));
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  await install(db,schema.slice(0,schema.indexOf(previous)));
  const zw = await market('ZW'), za = await market('ZA'), my = await market('MY');
  await exec(`
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),(#3,'leader@example.invalid',now()),
      (#4,'personal@example.invalid',now()),(#5,'company@example.invalid',now()),(#6,'tenant@example.invalid',now()),
      (#7,'unrelated@example.invalid',now()),(#8,'adminzw@example.invalid',now()),(#9,'adminza@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case when id in (#1,#7) then 'landlord' when id in (#2,#4) then 'staff'
        when id=#3 then 'management_leader' when id=#5 then 'management_staff'
        when id in (#8,#9) then 'admin_staff' else 'tenant' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,
        case when id=#2 then 'freelancer' else 'landlord' end,
        case when id=#7 then null when id in (#2,#3,#9) then '${za}'::uuid else '${zw}'::uuid end
        from auth.users;
    insert into landlord_subscriptions(landlord_id,unit_limit,property_limit,personal_staff_limit,partner_connection_limit)
      values (#1,20,10,3,2),(#7,2,1,0,1);
    update profiles set staff_subscription_status='active' where id=#2;
    update management_companies set subscription_status='active' where leader_profile_id=#3;
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'North','City','Street'),(#12,#1,'South','City','Road');
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_add_units,
        can_add_properties,can_edit_properties,can_archive_properties)
      values (#1,#2,array[#11::uuid],true,true,true,true,false),(#1,#4,array[#11::uuid],true,false,false,false,true);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,property_ids,
        can_add_properties,can_edit_properties)
      select id,#3,#1,array[#12::uuid],true,true from management_companies where leader_profile_id=#3;
    insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,can_view_finance,status)
      select id,#5,array[#12::uuid],true,'approved' from management_companies where leader_profile_id=#3;
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted)
      values (#16,#6,#1,'tenant@example.invalid','Tenant',true);
    insert into units(id,property_id,unit_number,monthly_rent) values (#20,#11,'Legacy',350);
    insert into unit_listings(id,landlord_id,property_id,unit_id,status,title,country_id)
      values (#21,#1,#11,#20,'published','Old vacancy','${zw}');
  `);
  await install(db,previous);
  await install(db,migration);
  const company = await value('select id from management_companies where leader_profile_id=#3');

  await t.test('free accounts retain one chosen currency, regardless of who enters the property', async () => {
    await exec('set role anon');
    await assert.rejects(rates(),denied);
    await assert.rejects(settings(),denied);
    await login(1);
    assert.equal(await value('select country_id from properties where id=#11'),zw);
    assert.equal(await value("select set_operating_currency('EUR')"),'EUR');
    await assert.rejects(rows('update profiles set country_id=$1 where id=#1',[za]),denied);
    await exec("insert into properties(id,landlord_id,name,city,address) values (#13,#1,'Old client','City','Street')");
    assert.equal(await value('select country_id from properties where id=#13'),zw);
    assert.equal(await effective(),'EUR');
    for (const actor of [1,2,3]) {
      await login(actor);
      assert.deepEqual(await settings(),[{country_id:zw,default_currency_code:'EUR',multi_country:false}]);
      assert.equal(await rates(),actor!==1);
      await assert.rejects(add(za,null),denied);
      await assert.rejects(add(zw,'EUR'),denied);
      await assert.rejects(rows('update properties set country_id=$1 where id=$2',[za,id(actor===3?12:11)]),denied);
    }
    for (const actor of [4,5,6,7,8,9]) {
      await login(actor);
      assert.equal(await rates(),false);
    }
    await login(7);
    assert.deepEqual(await settings(),[]);
    assert.equal(await value("select effective_currency_code(jsonb_populate_record(null::properties,jsonb_build_object('id',#11,'landlord_id',#7)))"),null);
    await assert.rejects(rows("insert into properties(landlord_id,name,city,address) values (#7,'Missing','City','Street')"),denied);
    await assert.rejects(rows('select * from mushavo_private.legacy_listing_currencies'),denied);
  });

  await t.test('paid plans allow choices without changing registration or relaxing assignment checks', async () => {
    await login();
    await exec("update landlord_subscriptions set subscription_plan='growth' where landlord_id=#1");
    await login(1);
    assert.equal(await rates(),true);
    await assert.rejects(add(za,'ZZZ'),mismatch);
    await assert.rejects(add(id(99),null),mismatch);
    await add(za,'ZAR');
    await login(4);
    await assert.rejects(rows("update properties set archived_at=now(),currency_code='GBP' where id=#11"),denied);
    await login(2);
    assert.equal((await settings())[0].multi_country,true);
    assert.equal((await rows("update properties set country_id=$1,currency_code='ZAR' where id=#11 returning id",[za])).length,1);
    assert.equal(await effective(),'ZAR');
    assert.equal((await rows("update properties set currency_code='GBP' where id=#12 returning id")).length,0);
    await login(3);
    assert.equal((await rows("update properties set country_id=$1,currency_code='MYR' where id=#12 returning id",[my])).length,1);
    await login(1);
    assert.equal(await value('select country_id from profiles where id=#1'),zw);
    assert.equal(await value('select default_currency_code from profiles where id=#1'),'EUR');
    assert.equal(await value('select country_id from get_manageable_listing_units() where unit_id=#20'),za);
    await login();
    await exec('set role anon');
    assert.equal((await rows('select * from get_public_unit_listings($1)',[zw])).length,0);
    assert.deepEqual(await rows('select country_id,currency_code from get_public_unit_listings($1)',[za]),
      [{country_id:za,currency_code:'USD'}]);
    await value("select submit_listing_lead(#21,'Test','test@example.invalid','555','Viewing',now()+interval '1 day')");
    for (const actor of [8,9]) {
      await login(actor);
      for (const table of ['properties where id=#11','units where id=#20','unit_listings','listing_leads','viewing_requests']) {
        assert.equal(await value('select count(*)::int from '+table),actor===9?1:0,table);
      }
      assert.equal(await value('select count(*)::int from profiles where id=#1'),actor===8?1:0);
    }
  });

  await t.test('new rent, repairs and receipts stay tied to their original business records', async () => {
    await login(2);
    await exec("insert into units(id,property_id,unit_number,monthly_rent) values (#22,#11,'New',450)");
    assert.equal(await value("select currency_code from units where id=#22"),'ZAR');
    await login(1);
    const lease = `insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,currency_code)
      values (#31,#22,#1,#16,current_date-10,current_date+300,450,$1) returning currency_code`;
    await assert.rejects(rows(lease,['EUR']),mismatch);
    assert.equal(await value(lease,[null]),'ZAR');
    await login(6);
    assert.equal(await effective(),'ZAR');
    assert.equal(await value(`insert into maintenance_requests(id,unit_id,lease_id,landlord_id,submitted_by_profile_id,description)
      values (#51,#22,#31,#1,#6,'Tap') returning currency_code`),'ZAR');
    await login(1);
    await rows("update properties set country_id=$1,currency_code='GBP' where id=#11",[my]);
    assert.equal(await effective(),'GBP');
    assert.equal(await value("select currency_code from units where id=#22"),'ZAR');
    assert.equal(await value("select currency_code from units where id=#20"),null);
    for (const table of ['unit_listings','listing_leads','viewing_requests']) {
      assert.equal(await value('select country_id from '+table+' where property_id=#11'),my);
    }
    assert.equal(await value(`insert into maintenance_quotes(maintenance_request_id,landlord_id,unit_id,vendor_name,amount)
      values (#51,#1,#22,'Vendor',25) returning currency_code`),'ZAR');
    assert.equal(await value(`insert into payments(lease_id,amount_paid,payment_date,payment_method,recorded_by)
      values (#31,50,current_date,'cash',#1) returning currency_code`),'ZAR');
    await assert.rejects(rows("update units set monthly_rent=380,currency_code='ZAR' where id=#20"),mismatch);
    assert.equal(await value("update units set monthly_rent=380,currency_code='GBP' where id=#20 returning currency_code"),'GBP');
    assert.equal(await value("select currency_code from get_public_unit_listings($1) where id=#21",[my]),'GBP');
    await login();
    await install(db,migration);
    assert.equal(await value("select country_id from properties where id=#11"),my);
    assert.equal(await value("select currency_code from leases where id=#31"),'ZAR');
  });

  await t.test('inspection evidence and inspection writes require both admin markets', async () => {
    await login();
    const key = id(1)+'/'+id(52)+'/photo.jpg';
    await exec(`
      insert into auth.users(id,email,email_confirmed_at) values
        (#15,'adminmy@example.invalid',now()),(#17,'both@example.invalid',now());
      insert into profiles(id,email,full_name,role,country_id)
        select id,email,email,'admin_staff','${my}' from auth.users where id in (#15,#17);
      insert into admin_staff_country_assignments(staff_profile_id,country_id) values (#17,'${zw}');
      insert into property_inspections(id,landlord_id,property_id,unit_id,lease_id,tenant_id,status)
        values (#52,#1,#11,#22,#31,#16,'completed');
      insert into inspection_files(inspection_id,landlord_id,property_id,unit_id,lease_id,tenant_id,file_kind,object_path,uploaded_by)
        values (#52,#1,#11,#22,#31,#16,'photo','${key}',#1);
      insert into storage.objects(bucket_id,name) values ('inspection-files','${key}');
    `);
    const save = () => value(`select id from save_inspection_version(null,#22,'routine','draft',null,
      now(),null,'{}','[{}]',null,0,null,null,null)`);
    // Registration only, neither, location only, both. Only the tenant can sign.
    for (const actor of [8,9,15,17]) {
      await login(actor);
      const both = actor===17;
      assert.equal(await value("select exists(select from property_inspections where id=#52)"),both);
      assert.equal(await value("select can_download_private_file('inspection-files',$1)",[key]),both);
      assert.equal(await value("select can_manage_inspection(#52)"),both);
      if (both) {
        assert.ok(await save());
        await assert.rejects(rows("select sign_inspection_version(#52,'Invalid signer',updated_at) from property_inspections where id=#52"));
      } else {
        await assert.rejects(save(),/permission to manage inspections/);
      }
    }
    await login(6);
    assert.equal(await value("select can_download_private_file('inspection-files',$1)",[key]),true);
  });

  await t.test('partner fees take explicit currencies only with an active account, preserving stale draft checks', async () => {
    for (const actor of [2,3,5]) {
      await login(actor);
      const partner = actor===2 ? 'partner_staff_id' : 'management_company_id';
      const target = actor===2 ? id(2) : company;
      const kind = actor===2 ? 'ipm' : 'pmc';
      for (const [table,fields] of [['partner_payments','amount_paid,recorded_by'],['partner_reconciliations','management_fee,submitted_by']]) {
        const query = `insert into ${table}(partner_type,${partner},landlord_id,period_start,period_end,${fields},currency_code,currency_override)
          values ($1,$2,#1,current_date,current_date+30,50,auth.uid(),$3,$4) returning currency_code`;
        await assert.rejects(rows(query,[kind,target,'GBP',false]),mismatch);
        await assert.rejects(rows(query,[kind,target,'ZZZ',true]),mismatch);
        assert.equal(await value(query,[kind,target,'GBP',true]),'GBP');
        await assert.rejects(rows(`update ${table} set currency_override=false where ${partner}=$1`,[target]),mismatch);
      }
    }
    await login();
    await exec(`update profiles set staff_subscription_status='trial' where id=#2;
      update management_companies set subscription_status='trial' where leader_profile_id=#3`);
    for (const actor of [2,3,5]) {
      await login(actor);
      assert.equal(await rates(),false);
      await assert.rejects(rows(`insert into partner_payments(partner_type,partner_staff_id,management_company_id,landlord_id,
        period_start,period_end,amount_paid,recorded_by,currency_code,currency_override)
        values ($1,$2,$3,#1,current_date,current_date+30,50,auth.uid(),'GBP',true)`,
        actor===2 ? ['ipm',id(2),null] : ['pmc',null,company]),denied);
    }
  });

  await t.test('eligibility follows the inclusive UTC end date of each account', async () => {
    await login();
    await assert.rejects(rows('insert into landlord_subscriptions(landlord_id) values (#1)'),{code:'23505'});
    await exec("set time zone 'Pacific/Kiritimati'");
    for (const days of [0,-1]) {
      await login();
      const end = "(now() at time zone 'UTC')::date+"+days;
      await exec(`
        update landlord_subscriptions set expires_at=(${end})::timestamp at time zone 'UTC' where landlord_id=#1;
        update profiles set staff_subscription_status='active',staff_subscription_expires_at=${end} where id=#2;
        update management_companies set subscription_status='active',subscription_expires_at=${end} where leader_profile_id=#3;
      `);
      for (const actor of [1,2,3]) {
        await login(actor);
        assert.equal(await rates(),days===0);
      }
    }
    await login();
    await exec(`
      reset time zone;
      update landlord_subscriptions set expires_at=now()+interval '2 days' where landlord_id=#1;
      update profiles set staff_subscription_expires_at=null,access_suspended_at=now() where id=#2;
      update management_companies set subscription_expires_at=null,access_suspended_at=now() where leader_profile_id=#3;
    `);
    for (const actor of [2,3]) {
      await login(actor);
      assert.equal(await rates(),false);
    }
  });

  await t.test('trial, expired, suspended and downgraded plans cannot grant new overrides or conversion', async () => {
    for (const change of ["status='trial'","status='active',expires_at=now()-interval '2 days'",
        "expires_at=now()+interval '2 days',access_suspended_at=now()","access_suspended_at=null,subscription_plan='free'"]) {
      await login();
      await exec('update landlord_subscriptions set '+change+' where landlord_id=#1');
      await login(1);
      assert.equal(await rates(),false);
      await assert.rejects(add(za,'ZAR'),denied);
    }
    assert.equal(await effective(),'EUR');
    await exec("update properties set name='Renamed' where id=#11");
    assert.equal(await value('select country_id from properties where id=#11'),my);
    assert.equal(await value('select currency_code from leases where id=#31'),'ZAR');
    await assert.rejects(rows("update properties set currency_code='ZAR' where id=#11"),denied);
    assert.equal(await value("insert into units(property_id,unit_number,monthly_rent) values (#11,'Later',450) returning currency_code"),'EUR');
    await exec("set request.jwt.claims='{}'");
    assert.deepEqual(await settings(),[]);
  });
});
