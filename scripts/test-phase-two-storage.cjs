// Disposable provider fixture only. Test real SQL policies with synthetic JWT
// subjects, simulated Storage operations and invented object metadata.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { test } = require('node:test');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const read = file => readFileSync(resolve(__dirname, '..', file), 'utf8').replaceAll('\r', '');
const id = n => '62000000-0000-4000-8000-' + String(n).padStart(12, '0');
const key = (owner,row,file) => [id(owner), id(row), file].join('/');
const get = 'object.get_authenticated';
const info = 'object.get_authenticated_info';

test('private Storage authorization and tenant attachment retention', async t => {
  const db = new PGlite({extensions:{pgcrypto}});
  t.after(() => db.close());
  const query = (sql,values) => db.query(sql,values);
  const seed = sql => db.exec('reset role; ' + sql.replace(/#(\d+)/g, (_,n) => "'" + id(n) + "'"));
  const op = operation => query("select set_config('storage.operation',$1,false)", [operation]);
  const as = async (n,operation = get) => {
    await seed("set request.jwt.claim.sub = " + (n ? '#' + n : "''"));
    await op(operation);
    await db.exec(n ? 'set role authenticated' : 'set role anon');
  };
  const names = async () => (await query('select name from storage.objects order by name')).rows.map(r => r.name);
  const allowed = async (bucket,name) => (await query('select public.can_download_private_file($1,$2) as ok',[bucket,name])).rows[0].ok;
  const documents = async () => (await query('select document_type from tenant_documents order by 1')).rows.map(r => r.document_type);
  const put = (bucket,name) => query('insert into storage.objects(bucket_id,name) values($1,$2)',[bucket,name]);
  const remove = async name => (await query('delete from storage.objects where name=$1 returning name',[name])).rows;
  const attach = (type,name,landlord=1) => query(`insert into tenant_documents
    (landlord_id,tenant_id,lease_id,document_type,title,file_name,file_path,uploaded_by)
    values ($1,$2,$3,$4,'Example','test.pdf',$5,auth.uid())`,[id(landlord),id(13),id(14),type,name]);

  await providerFixture(db);
  await db.exec(`alter table storage.objects enable row level security;
    grant select on storage.objects to anon;
    grant select,insert,update,delete on storage.objects to authenticated;`);
  const migration = read('supabase/migrations/20261212120740_phase_two_private_downloads.sql').trim();
  const infoMigration = read('supabase/migrations/20261212133615_phase_two_private_download_info.sql').trim();
  const gatewayMigration = read('supabase/migrations/20261212134120_phase_two_download_gateway.sql').trim();
  const schema = read('rentradar_loop1_schema.sql');
  assert.ok(gatewayMigration && schema.includes(gatewayMigration) && read('existing_database_patch.sql').includes(gatewayMigration));
  assert.ok(infoMigration && schema.includes(infoMigration) && read('existing_database_patch.sql').includes(infoMigration));
  assert.ok(schema.includes(migration) && read('existing_database_patch.sql').includes(migration),
    'canonical and cumulative installations include the same Storage boundary');
  await install(db,schema);
  const lease = key(1,14,'lease.pdf'), support = key(13,14,'support.pdf');
  const identity = key(13,14,'old.pdf'), proof = key(1,15,'proof.png'), receipt = key(1,16,'receipt.pdf');
  const photo = key(1,17,'photo.webp'), evidence = key(1,18,'inspection.png');
  const all = [lease,support,proof,receipt,photo,evidence].sort();
  await seed(`
    insert into auth.users(id,email) select id,email from (values
      (#1::uuid,'owner@example.invalid'),(#2::uuid,'other@example.invalid'),(#3::uuid,'tenant@example.invalid'),
      (#4::uuid,'employee@example.invalid'),(#5::uuid,'company@example.invalid'),(#6::uuid,'manager@example.invalid'),
      (#7::uuid,'admin@example.invalid'),(#8::uuid,'independent@example.invalid')) person(id,email);
    insert into profiles(id,email,role,full_name,landlord_id) values
      (#1,'owner@example.invalid','landlord','Landlord',null),(#2,'other@example.invalid','landlord','Other',null),
      (#3,'tenant@example.invalid','tenant','Tenant',null),(#4,'employee@example.invalid','staff','Employee',#1),
      (#5,'company@example.invalid','management_leader','Company',null),
      (#6,'manager@example.invalid','management_staff','Manager',#1),
      (#7,'admin@example.invalid','super_admin','Admin',null),(#8,'independent@example.invalid','tenant','Other tenant',null);
    insert into landlord_subscriptions(landlord_id) values (#1),(#2) on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,address,city) values (#11,#1,'Home','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values(#12,#11,'A',100);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      values (#13,#3,#1,'Tenant','tenant@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent,lease_document_url)
      values(#14,#1,#12,#13,current_date-1,current_date+30,100,'https://project.invalid/storage/v1/object/sign/lease-documents/${lease}?token=synthetic');
    insert into tenant_documents(landlord_id,tenant_id,lease_id,document_type,title,file_path,file_name,uploaded_by) values
      (#1,#13,#14,'lease_support','Support','${support}','support.pdf',#1),
      (#1,#13,#14,'identity','Test ID','${identity}','old.pdf',#1);
    insert into payment_submissions(id,lease_id,tenant_id,amount_claimed,payment_date,payment_method,proof_image_path)
      values (#15,#14,#13,25,current_date,'cash','${proof}');
    insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,proof_file_path)
      values (#16,#14,10,current_date,'cash','other',#1,'${receipt}');
    insert into maintenance_requests(id,unit_id,lease_id,landlord_id,submitted_by_profile_id,description,photo_path)
      values (#17,#12,#14,#1,#3,'Test maintenance','${photo}');
    insert into property_inspections(id,landlord_id,property_id,unit_id,lease_id,tenant_id,status)
      values (#18,#1,#11,#12,#14,#13,'completed');
    insert into inspection_files(inspection_id,landlord_id,property_id,unit_id,lease_id,tenant_id,file_kind,object_path,uploaded_by)
      values (#18,#1,#11,#12,#14,#13,'photo','${evidence}',#1);
    insert into storage.objects(bucket_id,name) values ('lease-documents','${lease}'),('lease-documents','${lease}.old'),
      ('tenant-documents','${support}'),('tenant-documents','${identity}'),('tenant-documents','${identity}.old'),
      ('payment-proofs','${proof}'),('payment-proofs','${receipt}'),('payment-proofs','${receipt}.old'),
      ('maintenance-photos','${photo}'),('maintenance-photos','${photo}.old'),
      ('inspection-files','${evidence}'),('inspection-files','${evidence}.old');
    insert into staff_permissions(staff_profile_id,landlord_id,all_properties,can_view_units,can_view_lease_documents,
      can_manage_maintenance,can_view_payments,can_verify_payments,can_view_payment_proofs)
      values (#4,#1,true,true,true,true,true,true,true);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,
      can_view_units,can_view_lease_documents,can_manage_maintenance,can_view_payment_proofs)
      select id,#5,#1,true,true,true,true,true from management_companies where leader_profile_id=#5;
    insert into management_staff_permissions(management_company_id,staff_profile_id,all_properties,
      can_view_units,can_view_lease_documents,can_manage_maintenance,can_view_payment_proofs)
      select id,#6,true,true,true,true,true from management_companies where leader_profile_id=#5;
  `);
  await install(db,migration);
  await install(db,migration);
  // Pass the invented object paths to the RPC independently of Storage RLS.
  // The candidate list includes superseded and identity-labelled objects.
  const candidates = (await query('select bucket_id,name from storage.objects')).rows;
  const downloadable = async () => (await query(`
    select name from jsonb_to_recordset($1::jsonb) as f(bucket_id text,name text)
    where public.can_download_private_file(bucket_id,name) order by name`,
    [JSON.stringify(candidates)])).rows.map(r => r.name);

  await t.test('hosted information checks use the same registered private files as downloads', async () => {
    await as(1,info);
    assert.deepEqual(await names(),[], 'original read policy blocked the hosted information check');
    await seed('');
    await install(db,infoMigration);
    await install(db,infoMigration);
    for (const n of [1,3,4,5,6]) {
      await as(n,info);
      assert.deepEqual(await names(),all);
    }
    for (const n of [0,2,8]) {
      await as(n,info);
      assert.deepEqual(await names(),[]);
    }
  });

  await t.test('the gateway denies direct GET and information reads, including to the owner', async () => {
    await seed('');
    await install(db,gatewayMigration);
    await install(db,gatewayMigration);
    for (const n of [0,1,2,3,4,5,6,7,8]) {
      await as(n,get);
      assert.deepEqual(await names(),[]);
      await op(info);
      assert.deepEqual(await names(),[]);
    }
    await as(0);
    await assert.rejects(allowed('lease-documents',lease),{code:'42501'});
    await as(1,'');
    for (const [bucket,name] of [['listing-photos',lease],['tenant-documents',lease],['lease-documents',lease+'.old'],
      ['tenant-documents',identity],['tenant-documents',support+'/extra'],['lease-documents',null],[null,lease]]) {
      assert.equal(await allowed(bucket,name),false);
    }
  });
  await t.test('the download RPC limits registered objects to the same eligible roles', async () => {
    for (const n of [1,3,4,5,6]) {
      await as(n,'');
      assert.deepEqual(await downloadable(),all,'account '+n);
      assert.deepEqual(await documents(),['lease_support']);
    }
    for (const n of [2,8]) {
      await as(n);
      assert.deepEqual(await downloadable(),[]);
      assert.deepEqual(await documents(),[]);
    }
    await as(7);
    assert.deepEqual(await downloadable(),[evidence,support].sort());
    assert.deepEqual(await documents(),['lease_support']);
  });
  await t.test('signing, listing, copying, missing operations and signed upload requests fail closed', async () => {
    await as(1);
    for (const operation of ['', 'object.head_authenticated_info','object.sign','object.sign_many','object.get_public','object.list',
      'object.list_v2','object.copy','object.move','object.sign_upload_url','render.image_authenticated']) {
      await op(operation);
      assert.deepEqual(await names(),[],operation);
    }
    await assert.rejects(put('lease-documents',lease+'2'),{code:'42501'});
  });
  await t.test('identity attachments remain intact and cannot be recovered through a second metadata record', async () => {
    await as(1);
    await assert.rejects(attach('identity',identity+'2'),{code:'42501'});
    await assert.rejects(attach('other',identity),{code:'42501'});
    await assert.rejects(attach('other',support,2),{code:'42501'});
    assert.deepEqual((await query("update tenant_documents set document_type='other' where document_type='identity' returning id")).rows,[]);
    assert.deepEqual((await query("delete from tenant_documents where document_type='identity' returning id")).rows,[]);
    await assert.rejects(query('delete from leases where id=$1',[id(14)]), /retention review/);
    await op('object.delete_many');
    assert.deepEqual(await remove(identity),[]);
    await op('object.upload');
    await assert.rejects(put('tenant-documents',identity),{code:'42501'});
    await seed('');
    assert.equal((await query("select id from tenant_documents where document_type='identity'")).rows.length,1);
    assert.equal((await query('select name from storage.objects where name=$1',[identity])).rows.length,1);
  });
  await t.test('uploads, registration and failed-upload cleanup use their existing permissions', async () => {
    const newDoc = key(13,14,'new.pdf');
    await as(1,'object.upload');
    await put('tenant-documents',newDoc);
    await assert.rejects(put('tenant-documents',key(1,14,'wrong.pdf')),{code:'42501'});
    await op('object.upload_update');
    assert.equal((await query('update storage.objects set metadata=$1 where name=$2 returning name',[{},newDoc])).rows.length,1);
    await op(get);
    assert.equal(await allowed('tenant-documents',newDoc),false);
    await attach('lease_support',newDoc);
    candidates.push({bucket_id:'tenant-documents',name:newDoc});
    assert.equal(await allowed('tenant-documents',newDoc),true);
    assert.deepEqual(await names(),[]);
    await as(3,'object.upload');
    await put('payment-proofs',proof+'2');
    await op('object.delete_many');
    assert.equal((await remove(proof+'2')).length,1);
    await op('object.upload');
    await put('payment-proofs',proof+'3');
    await op('object.delete');
    assert.equal((await remove(proof+'3')).length,1);
    await as(4,'object.upload');
    await put('payment-proofs',receipt+'2');
    await query("select attach_payment_record_proof($1,$2,'review.pdf',200)",[id(16),receipt+'2']);
    await op(get);
    candidates.push({bucket_id:'payment-proofs',name:receipt+'2'});
    const visible = await downloadable();
    assert.ok(visible.includes(receipt+'2') && !visible.includes(receipt));
    const newProof = key(1,19,'new.pdf');
    await query(`insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by)
      values ($1,$2,5,current_date,'cash','other',auth.uid())`, [id(19),id(14)]);
    await op('object.upload');
    await put('payment-proofs',newProof);
    await query("select attach_payment_record_proof($1,$2,'new.pdf',300)",[id(19),newProof]);
    await op(get);
    candidates.push({bucket_id:'payment-proofs',name:newProof});
    assert.equal(await allowed('payment-proofs',newProof),true);
    await as(2,'object.upload');
    await assert.rejects(put('lease-documents',lease+'3'),{code:'42501'});
  });
  await t.test('revoked proof, property and company grants take effect independently of file ownership', async () => {
    await seed(`update staff_permissions set can_view_payment_proofs=false,can_view_lease_documents=false where staff_profile_id=#4;
      update management_landlord_permissions set can_view_payment_proofs=false where leader_profile_id=#5;`);
    for (const n of [4,5,6]) {
      await as(n);
      const visible = await downloadable();
      await op(info);
      assert.deepEqual(await names(),[]);
      assert.ok(visible.includes(photo));
      assert.ok(!candidates.some(f => f.bucket_id === 'payment-proofs' && visible.includes(f.name)));
      if (n===4) {
        assert.ok(!visible.includes(lease));
        assert.deepEqual(await documents(),[]);
      }
    }
    await seed(`update staff_permissions set all_properties=false,property_ids='{}' where staff_profile_id=#4;
      update management_staff_permissions set all_properties=false,property_ids='{}' where staff_profile_id=#6;`);
    for (const n of [4,6]) {
      await as(n);
      assert.deepEqual(await downloadable(),[]);
    }
    await as(5);
    assert.ok((await downloadable()).includes(photo));
  });
  await t.test('suspension, tenant withdrawal and revoked sessions stop downloads without deleting history', async () => {
    await seed("update profiles set access_suspended_at=now() where id=#3");
    await as(3);
    assert.deepEqual(await downloadable(),[]);
    await seed(`set request.jwt.claim.sub = #1;
      update profiles set access_suspended_at=null where id=#3;
      update tenants set archived_at=now() where id=#13;`);
    await as(3);
    assert.deepEqual(await downloadable(),[]);
    assert.deepEqual(await documents(),[]);
    await as(1);
    assert.ok((await downloadable()).includes(evidence));
    await seed('delete from auth.sessions where user_id=#1');
    await as(1);
    assert.deepEqual(await downloadable(),[]);
    assert.deepEqual(await names(),[]);
    await op(info);
    assert.deepEqual(await names(),[]);
    await as(1,'object.upload');
    await assert.rejects(put('lease-documents',lease+'4'),{code:'42501'});
  });
});
