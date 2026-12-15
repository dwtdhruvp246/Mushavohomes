// The existing RLS policies govern direct credits. Exercise them on a disposable database.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pgcrypto} = require('@electric-sql/pglite/contrib/pgcrypto');
const {providerFixture,install} = require('./rehearse-ledger-upgrade.cjs');

test('direct payments require scoped verification rights from staff and their company', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  await providerFixture(db);
  await install(db,readFileSync(join(__dirname,'..','rentradar_loop1_schema.sql'),'utf8').replaceAll('\r',''));
  const id = n => '29000000-0000-4000-8000-'+String(n).padStart(12,'0');
  const sql = text => text.replace(/#(\d+)/g,(_,n) => "'"+id(n)+"'");
  const setup = text => db.exec(sql('reset role; reset request.jwt.claim.sub; '+text));
  const actor = n => db.exec(sql(`reset role; set request.jwt.claim.sub = #${n}; set role authenticated;`));
  const post = () => db.query(sql(`insert into payments(lease_id,amount_paid,payment_date,payment_method,
    payment_purpose,recorded_by) values (#14,10,current_date,'cash','rent',auth.uid()) returning recorded_by`));
  const denied = async n => {
    await actor(n);
    await assert.rejects(post(),{code:'42501'});
    await assert.rejects(db.query(sql('select accept_payment_submission(#15)')), /not allowed to approve/);
  };
  const verified = async n => {
    await actor(n);
    assert.deepEqual((await post()).rows,[{recorded_by:id(n)}]);
  };
  await setup(`
    insert into auth.users(id,email) values (#1,'owner@example.invalid'),(#2,'tenant@example.invalid'),
      (#3,'staff@example.invalid'),(#4,'leader@example.invalid'),(#5,'delegate@example.invalid');
    insert into profiles(id,email,role,full_name,landlord_id) values
      (#1,'owner@example.invalid','landlord','Owner',null),(#2,'tenant@example.invalid','tenant','Tenant',null),
      (#3,'staff@example.invalid','staff','Employee',#1),(#4,'leader@example.invalid','management_leader','Leader',null),
      (#5,'delegate@example.invalid','management_staff','Delegate',#1);
    insert into landlord_subscriptions(landlord_id) values (#1) on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,address,city) values (#11,#1,'Property','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values (#12,#11,'Unit',500);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      values (#13,#2,#1,'Tenant','tenant@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent)
      values (#14,#1,#12,#13,current_date-1,current_date+90,500);
    insert into payment_submissions(id,lease_id,tenant_id,amount_claimed,payment_date,payment_method)
      values (#15,#14,#13,25,current_date,'cash');
    insert into staff_permissions(staff_profile_id,landlord_id,all_properties,property_ids,can_view_payments)
      values (#3,#1,false,array[#11::uuid],true);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,
      all_properties,property_ids,can_view_payments,can_log_payments)
      select id,#4,#1,false,array[#11::uuid],true,true from management_companies where leader_profile_id=#4;
    insert into management_staff_permissions(management_company_id,staff_profile_id,
      all_properties,property_ids,can_view_payments,can_verify_payments)
      select id,#5,false,array[#11::uuid],true,true from management_companies where leader_profile_id=#4;
  `);
  await denied(3); // View only.
  await setup('update staff_permissions set can_log_payments=true');
  await denied(3);
  await setup('update staff_permissions set can_log_payments=false, can_verify_payments=true');
  await verified(3);
  await setup("update staff_permissions set property_ids='{}'");
  await denied(3);
  await denied(4);
  await denied(5); // The employee can verify but the company cannot.
  await setup('update management_landlord_permissions set can_log_payments=false, can_verify_payments=true');
  await verified(4);
  await verified(5);
  await setup('update management_staff_permissions set can_verify_payments=false, can_log_payments=true');
  await denied(5);
  await setup("update management_staff_permissions set can_verify_payments=true, property_ids='{}'");
  await denied(5);
  await setup("update management_staff_permissions set property_ids=array[#11::uuid]; update management_landlord_permissions set property_ids='{}'");
  await denied(5);
  // The role can read the scoped lease for payments without permission to read units.
  await setup(`
    insert into auth.users(id,email) values (#6,'other@example.invalid');
    insert into profiles(id,email,role,full_name) values (#6,'other@example.invalid','tenant','Other tenant');
    update landlord_subscriptions set property_limit=2,unit_limit=2 where landlord_id=#1;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,address,city) values (#21,#1,'Other','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values (#22,#21,'Other unit',500);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      values (#23,#6,#1,'Other tenant','other@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent)
      values (#24,#1,#22,#23,current_date-1,current_date+90,500);
    update staff_permissions set property_ids=array[#11::uuid];
    update management_landlord_permissions set property_ids=array[#11::uuid,#21::uuid];
    update management_staff_permissions set property_ids=array[#11::uuid,#21::uuid];
    update management_landlord_permissions set property_ids=array[#11::uuid];
  `);
  async function verifyLeaseScope(n) {
    await actor(n);
    const leases = (await db.query(sql(`
      select l.id,l.unit_id,u.property_id
      from leases l left join units u on u.id=l.unit_id
      where l.landlord_id=#1 and l.status='active'
    `))).rows;
    assert.deepEqual(leases,[{id:id(14),unit_id:id(12),property_id:null}]);
    await assert.rejects(db.query(sql(`insert into payments(lease_id,amount_paid,payment_date,
      payment_method,payment_purpose,recorded_by) values (#24,10,current_date,'cash','rent',auth.uid())`)),
      {code:'42501'});
    await db.exec('begin');
    try { assert.deepEqual((await post()).rows,[{recorded_by:id(n)}]); }
    finally { await db.exec('rollback'); }
  }
  await verifyLeaseScope(3); // Landlord's employee.
  await verifyLeaseScope(4); // Company leader.
  await verifyLeaseScope(5); // Company scope narrower than employee.
  await setup(`
    update management_landlord_permissions set property_ids=array[#11::uuid,#21::uuid];
    update management_staff_permissions set property_ids=array[#11::uuid];
  `);
  await verifyLeaseScope(5); // Employee scope narrower than company.
  await setup('');
  assert.deepEqual((await db.query('select recorded_by from payments order by recorded_by')).rows,
    [3,4,5].map(n => ({recorded_by:id(n)})));
  assert.deepEqual((await db.query('select status,reviewed_by from payment_submissions')).rows,[{status:'pending',reviewed_by:null}]);
});
