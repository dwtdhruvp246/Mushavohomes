// Offline drill only. Restore a disposable PGlite snapshot and an independent
// set of invented object bytes. No connection options, files or secrets as input.
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pgcrypto } = require('@electric-sql/pglite/contrib/pgcrypto');
const { jsPDF } = require('jspdf');
const { providerFixture, install } = require('./rehearse-ledger-upgrade.cjs');

const id = n => '64000000-0000-4000-8000-' + String(n).padStart(12, '0');
// Landlord, linked tenant, unrelated tenant, authorised management leader.
const access = new Map([[1,true],[2,true],[3,false],[4,true]]);
const files = [
  {bucket:'lease-documents', name:id(1)+'/'+id(8)+'/lease.pdf'},
  {bucket:'payment-proofs', name:id(1)+'/'+id(9)+'/proof.pdf'}
];
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const key = f => f.bucket + '/' + f.name;

async function seed(db) {
  await providerFixture(db);
  await db.exec('alter table storage.objects enable row level security; grant select on storage.objects to authenticated;');
  await install(db, readFileSync(join(__dirname,'..','rentradar_loop1_schema.sql'),'utf8').replaceAll('\r',''));
  await db.exec(`
    insert into auth.users(id,email,email_confirmed_at) values
      (#1,'owner@example.invalid',now()),(#2,'tenant@example.invalid',now()),
      (#3,'unrelated@example.invalid',now()),(#4,'manager@example.invalid',now());
    insert into profiles(id,email,role,full_name) values
      (#1,'owner@example.invalid','landlord','Owner'),(#2,'tenant@example.invalid','tenant','Tenant'),
      (#3,'unrelated@example.invalid','tenant','Unrelated'),(#4,'manager@example.invalid','management_leader','Manager');
    insert into landlord_subscriptions(landlord_id,status,subscription_plan) values (#1,'active','free') on conflict do nothing;
    set request.jwt.claim.sub = #1;
    insert into properties(id,landlord_id,name,address,city) values (#5,#1,'Home','Address','City');
    insert into units(id,property_id,unit_number,monthly_rent) values (#6,#5,'A',500);
    insert into tenants(id,profile_id,landlord_id,full_name,email,invite_accepted)
      values (#7,#2,#1,'Tenant','tenant@example.invalid',true);
    insert into leases(id,landlord_id,unit_id,tenant_id,start_date,end_date,monthly_rent,deposit_amount,lease_document_path)
      values (#8,#1,#6,#7,current_date,current_date+60,500,500,'${files[0].name}');
    insert into payments(id,lease_id,amount_paid,payment_date,payment_method,payment_purpose,recorded_by,receipt_number,proof_file_path)
      values (#9,#8,125,current_date,'cash','rent',#1,'TEST-RENT','${files[1].name}'),
             (#10,#8,500,current_date,'cash','deposit',#1,'TEST-DEPOSIT',null);
    insert into management_landlord_permissions(management_company_id,leader_profile_id,landlord_id,all_properties,
      can_view_units,can_view_lease_documents,can_manage_maintenance,can_view_payment_proofs)
      select id,#4,#1,true,true,true,true,true from management_companies where leader_profile_id=#4;
    reset request.jwt.claim.sub;
  `.replace(/#(\d+)/g, (_,n) => "'" + id(n) + "'"));

  const objects = new Map();
  for (const file of files) {
    const pdf = new jsPDF().text('Synthetic recovery drill ' + file.bucket, 15, 20);
    const bytes = Buffer.from(pdf.output('arraybuffer'));
    objects.set(key(file),bytes);
    await db.query('insert into storage.objects(bucket_id,name,owner_id,metadata) values($1,$2,$3,$4)',
      [file.bucket,file.name,id(1),{mimetype:'application/pdf',size:bytes.length}]);
  }
  return objects;
}

async function checkRecords(db,objects) {
  const rows = async (q,args) => (await db.query(q,args)).rows;
  assert.deepEqual(await rows(`select o.bucket_id as bucket,o.name,o.owner_id as owner,o.metadata,b.public
    from storage.objects o left join storage.buckets b on b.id=o.bucket_id order by 1`),
    files.map(f => ({...f,owner:id(1),public:false,metadata:{mimetype:'application/pdf',size:objects.get(key(f)).length}})));
  for (const [actor,expected] of access) {
    await db.exec(`set request.jwt.claim.sub = '${id(actor)}'; set role authenticated;`);
    try {
      // Direct Storage access stays closed. The gateway checks each exact object.
      assert.deepEqual(await rows('select name from storage.objects'),[]);
      for (const f of files) {
        const [{allowed}] = await rows('select can_download_private_file($1,$2) as allowed',[f.bucket,f.name]);
        assert.equal(allowed,expected,'private file permission');
      }
      if (actor===3) {
        assert.deepEqual(await rows('select id from leases'),[]);
        assert.deepEqual(await rows('select id from payments'),[]);
      }
      if (actor===1) {
        assert.deepEqual(await rows(`select l.id,l.landlord_id,t.profile_id,
          verified_deposit_total(l)=500 and l.deposit_amount=500 as deposit_held
          from leases l join tenants t on l.tenant_id=t.id join units u on u.id=l.unit_id
          join properties p on u.property_id=p.id and p.landlord_id=l.landlord_id`),
          [{id:id(8),landlord_id:id(1),profile_id:id(2),deposit_held:true}]);
        assert.deepEqual(await rows(`select id,payment_purpose,amount_paid=case when payment_purpose='rent'
          then 125 else 500 end as amount_matches from payments
          where lease_id=$1 order by id`,[id(8)]),[
          {id:id(9),payment_purpose:'rent',amount_matches:true},{id:id(10),payment_purpose:'deposit',amount_matches:true}]);
        assert.deepEqual(await rows(`select charged=500 and charged-verified_paid=375 as rent_matches,review_reason
          from get_active_rent_periods($1) where period_start=(select date_trunc('month',start_date) from leases where id=$1)`,
          [id(8)]),[{rent_matches:true,review_reason:null}]);
      }
    } finally {
      await db.exec('reset role; reset request.jwt.claim.sub;');
    }
  }
}

// No partially restored set is returned when a copy is missing or changed.
function restoreObjects(archive,manifest) {
  const restored = new Map();
  for (const [name,hash] of manifest) {
    if (!archive.has(name)) throw new Error('Missing object');
    const bytes = Buffer.from(archive.get(name));
    if (digest(bytes)!==hash) throw new Error('Incorrect object hash');
    restored.set(name,bytes);
  }
  assert.equal(archive.size,manifest.size,'Unexpected object');
  return restored;
}

async function main() {
  const source = new PGlite({extensions:{pgcrypto}});
  let snapshot,manifest,archive,backupMs;
  try {
    const objects = await seed(source);
    await checkRecords(source,objects);
    const started = performance.now();
    manifest = new Map([...objects].map(([name,data]) => [name,digest(data)]));
    archive = new Map([...objects].map(([name,data]) => [name,Buffer.from(data)]));
    snapshot = await source.dumpDataDir('gzip',true);
    backupMs = Math.round(performance.now()-started);
    objects.clear();
  } finally { await source.close(); }

  const damaged = new Map(archive);
  const last = key(files.at(-1));
  damaged.delete(last);
  assert.throws(() => restoreObjects(damaged,manifest),/Missing object/);
  damaged.set(last, Buffer.from(archive.get(last)));
  damaged.get(last)[0] ^= 1;
  assert.throws(() => restoreObjects(damaged,manifest),/Incorrect object hash/);

  const started = performance.now();
  const target = new PGlite({extensions:{pgcrypto},loadDataDir:snapshot});
  try {
    const restored = restoreObjects(archive,manifest);
    await checkRecords(target,restored);
    console.log(JSON.stringify({scope:'local synthetic',backup_ms:backupMs,restore_and_check_ms:Math.round(performance.now()-started),
      leases:1,payments:2,verified_files:restored.size,actors:access.size,access_checks:access.size*files.length,rejected_damaged_sets:2}));
  } finally { await target.close(); }
}

main().catch(error => {console.error(error.message);process.exitCode=1;});
