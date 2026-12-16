// Exercise real account policies and currency triggers on disposable PostgreSQL.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture, install} = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(join(__dirname, '..', file), 'utf8').replaceAll('\r','');
const id = n => '72000000-0000-4000-8000-' + String(n).padStart(12, '0');
const sql = text => text.replace(/#(\d+)/g, (_,n) => "'" + id(n) + "'");

test('operating currencies are scoped to the owner and preserved on each transaction', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const schema = read('rentradar_loop1_schema.sql');
  const migration = read('supabase/migrations/20261216095000_operating_currencies.sql').trim();
  assert.ok(migration && schema.includes(migration) && read('existing_database_patch.sql').includes(migration));
  const rows = async (query,args=[]) => (await db.query(sql(query),args)).rows;
  const value = async (query,args) => Object.values((await rows(query,args))[0])[0];
  const login = async actor => {
    await db.exec('reset role');
    await value("select set_config('request.jwt.claim.sub',$1,false)",[actor ? id(actor) : '']);
    if (actor) await db.exec('set role authenticated; select public.mushavo_guard_data_request()');
  };
  const set = code => value('select public.set_operating_currency($1)',[code]);
  const denied = {code:'42501'}, mismatch = {code:'23514'};

  await providerFixture(db);
  await install(db,schema.slice(0,schema.indexOf(migration)));
  await db.exec(sql(`
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'ipm@example.invalid',now()),(#3,'leader@example.invalid',now()),
      (#4,'personal@example.invalid',now()),(#5,'company@example.invalid',now()),(#6,'tenant@example.invalid',now()),
      (#7,'admin@example.invalid',now()),(#8,'adminstaff@example.invalid',now()),(#9,'next@example.invalid',now());
    insert into profiles(id,email,full_name,role,landlord_id,staff_type,country_id)
      select id,email,email,(case id when #1 then 'landlord' when #2 then 'staff' when #3 then 'management_leader'
        when #4 then 'staff' when #5 then 'management_staff' when #7 then 'super_admin'
        when #8 then 'admin_staff' else 'tenant' end)::user_role,
        case when id in (#2,#4,#5) then #1::uuid end,
        case when id=#2 then 'freelancer' else 'landlord' end,
        (select id from countries where code='ZW') from auth.users;
    insert into landlord_subscriptions(landlord_id,unit_limit,property_limit,personal_staff_limit,partner_connection_limit)
      values (#1,10,3,2,2);
    insert into properties(id,landlord_id,name,city,address) values
      (#11,#1,'North','City','Street'),(#12,#1,'South','City','Road');
    insert into staff_permissions(landlord_id,staff_profile_id,property_ids,can_view_units,can_add_units)
      values (#1,#2,array[#11::uuid],true,true),(#1,#4,array[#12::uuid],true,true);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,property_ids)
      select id,#3,#1,array[#12::uuid] from management_companies where leader_profile_id=#3;
    insert into management_staff_permissions(management_company_id,staff_profile_id,property_ids,can_view_finance,status)
      select id,#5,array[#12::uuid],true,'approved' from management_companies where leader_profile_id=#3;
    insert into tenants(id,profile_id,landlord_id,email,full_name,invite_accepted)
      values (#16,#6,#1,'tenant@example.invalid','Tenant',true),(#19,#9,#1,'next@example.invalid','Next',true);
    insert into units(id,property_id,unit_number,monthly_rent) values (#20,#11,'Legacy',350);
    insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,status)
      values (#30,#20,#1,#16,current_date-400,current_date-100,350,'expired');
    insert into payments(id,lease_id,amount_paid,payment_date,payment_method,recorded_by)
      values (#40,#30,101.25,current_date-200,'cash',#1);
  `));
  await install(db,migration);
  const company = await value('select id from management_companies where leader_profile_id=#3');

  await t.test('active owners only, no arbitrary codes or direct changes even by admins', async () => {
    await db.exec('set role anon');
    await assert.rejects(set('ZAR'),denied);
    for (const actor of [4,5,6,7,8]) {
      await login(actor);
      assert.equal(await value('select my_account_access_state()'),'active');
      await assert.rejects(set('ZAR'),denied);
    }
    await login(7);
    await assert.rejects(rows("update profiles set default_currency_code='GBP' where id=#1"),denied);
    await assert.rejects(rows("update management_companies set default_currency_code='GBP' where leader_profile_id=#3"),denied);
    await login(1);
    for (const invalid of ['XYZ','zar','',null]) await assert.rejects(set(invalid),mismatch);
    await assert.rejects(rows("update profiles set default_currency_code='GBP' where id=#1"),denied);
    assert.equal(await value('select default_currency_code from profiles where id=#1'),null);
    await login();
    await rows('update profiles set access_suspended_at=now() where id=#2');
    await db.exec(sql('set request.jwt.claim.sub=#2; set role authenticated'));
    await assert.rejects(set('EUR'),denied);
    await login();
    await rows('update profiles set access_suspended_at=null where id=#2');
  });

  await t.test('rent uses the landlord setting even under delegated entry, partner finance stays independent', async () => {
    await login(1);
    assert.equal(await value("insert into units(id,property_id,unit_number,monthly_rent) values (#21,#11,'A',500) returning currency_code"),'USD');
    assert.equal(await set('ZAR'),'ZAR');
    for (const [actor,type,code] of [[2,'ipm','EUR'],[3,'pmc','GBP']]) {
      await login(actor);
      assert.equal(await set(code),code);
      const partner = type==='ipm' ? 'partner_staff_id' : 'management_company_id';
      const target = type==='ipm' ? id(actor) : company;
      for (const [table,fields] of [['partner_payments','amount_paid,recorded_by'],['partner_reconciliations','management_fee,submitted_by']]) {
        const insert = `insert into ${table}(partner_type,${partner},landlord_id,period_start,period_end,${fields},currency_code)
          values ($1,$2,#1,current_date,current_date+30,50,auth.uid(),$3) returning currency_code`;
        await assert.rejects(rows(insert,[type,target,'ZAR']),mismatch);
        assert.equal(await value(insert,[type,target,null]),code);
        await assert.rejects(rows(`update ${table} set currency_code='ZAR' where ${partner}=$1`,[target]),mismatch);
      }
      if (actor===2) {
        await rows("insert into units(id,property_id,unit_number,monthly_rent) values (#22,#11,'B',725)");
        assert.equal(await value('select currency_code from units where id=#22'),'ZAR');
      }
      await set('USD');
    }
    await login();
    assert.equal(await value('select default_currency_code from profiles where id=#3'),null);
    assert.equal(await value('select default_currency_code from management_companies where leader_profile_id=#3'),'USD');
    assert.equal(await value('select default_currency_code from profiles where id=#1'),'ZAR');
    for (const table of ['partner_payments','partner_reconciliations']) {
      assert.deepEqual(await rows(`select partner_type,currency_code from ${table} order by partner_type`),
        [{partner_type:'ipm',currency_code:'EUR'},{partner_type:'pmc',currency_code:'GBP'}]);
    }
  });

  await t.test('lease, payment, tenant submission and repair quote retain their original currency', async () => {
    await login(1);
    await assert.rejects(rows("insert into units(property_id,unit_number,currency_code) values (#11,'Wrong','USD')"),mismatch);
    const lease = `insert into leases(id,unit_id,landlord_id,tenant_id,start_date,end_date,monthly_rent,currency_code)
      values (#31,#21,#1,#16,current_date-10,current_date+300,600.25,$1) returning currency_code`;
    await assert.rejects(rows(lease,['USD']),mismatch);
    assert.equal(await value(lease,[null]),'ZAR');
    await set('EUR');
    await login(6);
    const request = `insert into maintenance_requests(id,unit_id,lease_id,landlord_id,submitted_by_profile_id,description,currency_code)
      values (#51,#21,#31,#1,#6,'Tap',$1) returning currency_code`;
    await assert.rejects(rows(request,['ZAR']),mismatch);
    assert.equal(await value(request,[null]),'EUR');
    const submission = `insert into payment_submissions(lease_id,tenant_id,amount_claimed,payment_date,payment_method,currency_code)
      values (#31,#16,60,current_date,'bank_transfer',$1) returning currency_code`;
    await assert.rejects(rows(submission,['EUR']),mismatch);
    assert.equal(await value(submission,[null]),'ZAR');
    await login(1);
    const payment = `insert into payments(lease_id,amount_paid,payment_date,payment_method,recorded_by,currency_code)
      values (#31,50,current_date,'cash',#1,$1) returning currency_code`;
    await assert.rejects(rows(payment,['EUR']),mismatch);
    assert.equal(await value(payment,[null]),'ZAR');
    await set('GBP');
    const quote = `insert into maintenance_quotes(maintenance_request_id,landlord_id,unit_id,vendor_name,amount,currency_code)
      values (#51,#1,#21,'Vendor',25,$1) returning currency_code`;
    await assert.rejects(rows(quote,['GBP']),mismatch);
    assert.equal(await value(quote.replace('$1','default')),'EUR');
    for (const table of ['leases','units','payments','maintenance_requests','maintenance_quotes']) {
      await assert.rejects(rows(`update ${table} set currency_code='GBP'`),mismatch);
    }
  });

  await t.test('a stale replacement lease rolls back and the migration can safely be replayed', async () => {
    await login(1);
    const replace = code => value('select replace_unit_tenant(#21,#31,#19,current_date,current_date+300,700,20,false,$1)',[code]);
    await assert.rejects(replace('ZAR'),{...mismatch,message:/currency/});
    assert.equal(await value("select id from leases where unit_id=#21 and status='active'"),id(31));
    const next = await replace('GBP');
    assert.equal(await value('select currency_code from leases where id=$1',[next]),'GBP');
    await login();
    await install(db,migration);
    assert.deepEqual(await rows('select currency_code,monthly_rent::float8 rent from leases where id in (#30,#31) order by id'),
      [{currency_code:null,rent:350},{currency_code:'ZAR',rent:600.25}]);
    assert.deepEqual(await rows('select currency_code,amount_paid::float8 amount from payments order by amount_paid'),
      [{currency_code:'ZAR',amount:50},{currency_code:null,amount:101.25}]);
    assert.deepEqual(await rows('select currency_code from units order by id'),
      [{currency_code:null},{currency_code:'USD'},{currency_code:'ZAR'}]);
    await login(1);
    await assert.rejects(rows("update units set monthly_rent=3500,currency_code='ZAR' where id=#21"),mismatch);
    assert.equal(await value("update units set monthly_rent=1100,currency_code='GBP' where id=#21 returning currency_code"),'GBP');
    assert.equal(await value("select currency_code from leases where id=#31"),'ZAR');
  });
});
