// Local, disposable Postgres. Uses the existing test dependency @electric-sql/pglite.
const fs = require('node:fs'), path = require('node:path'), assert = require('node:assert/strict');
const {PGlite} = require('@electric-sql/pglite');
const read = f => fs.readFileSync(path.resolve(__dirname,'..',f),'utf8').replaceAll('\r','');
const mig = read('supabase/migrations/20261208130001_signed_inspection_revisions.sql').trim();
const comparison = read('supabase/migrations/20261215151000_inspection_comparison_scope.sql').trim();
const schema = read('rentradar_loop1_schema.sql');
const appointment = read('supabase/migrations/20261215191500_inspection_appointment.sql').trim();
assert.ok(schema.includes(appointment) && read('existing_database_patch.sql').includes(appointment),'appointment migration mirrors');
assert.ok(schema.includes(comparison) && read('existing_database_patch.sql').includes(comparison),'comparison migration mirrors');
assert.ok(schema.includes(mig) && read('existing_database_patch.sql').includes(mig),'migration mirrors');
const fn = n => schema.match(new RegExp('create or replace function public\\.'+n+'\\([\\s\\S]+?\\n\\$\\$;'))[0];
const table = n => schema.match(new RegExp('create table if not exists public\\.'+n+' \\([\\s\\S]+?\\n\\);'))[0];
const html = read('client.html');
assert.ok(html.includes("rpc('create_inspection_revision'") && html.includes("rpc('sign_inspection_version'"));
assert.ok(!html.includes("rpc('tenant_sign_inspection'") && !html.includes("rpc('register_inspection_file'"));
assert.ok(html.includes("p_status: form.evidenceFile ? 'draft' : form.status"));
const id = n => '00000000-0000-0000-0000-'+String(n).padStart(12,'0');
async function clientWorkflows() {
 const handler = (name,client) => {
   const match=html.match(new RegExp('async '+name+'\\([^\\n]*\\) \\{[\\s\\S]*?\\n        \\},'));
   assert.ok(match,name);return Function('supabaseClient','return ({'+match[0]+'}).'+name)(client);
 };
 const calls=[], draft={id:'rev',revision_number:2,updated_at:'v1'};
 const client={async rpc(name,args){calls.push({name,args});
   return {data:name==='create_inspection_revision'?draft:{id:'rev',updated_at:args.p_status==='draft'?'v2':'v4'}};
 }};
 const ctx={propertyUnit:{selectedUnit:{id:'unit'},inspectionForm:{id:'rev',expectedUpdatedAt:'v1',status:'completed',
   type:'routine',roomConditions:[{room:'Hall'}],evidenceFile:{},inspectedAt:''}},
   canManageInspections(){return true}, async loadUnitDetail(){},editInspection(row){this.edited=row},
   cleanInspectionRoomConditions(rooms){return rooms},parseInspectionMeterReadings(){return {}},
   datetimeInputToIso(){return null},defaultInspectionForm(){return {}},async uploadInspectionFile(row){
     assert.equal(row.updated_at,'v2');calls.push({name:'upload'});return {...row,updated_at:'v3'};
   },
   tenant:{inspectionSignatureName:'Tester'}, async loadTenantData(){}, inspectionDatabaseError(e){return e.message;}};
 await handler('createInspectionRevision',client).call(ctx,{id:'original',tenant_signed_at:'date'});
 assert.equal(ctx.edited,draft);assert.equal(calls[0].args.p_original_id,'original');
 await handler('saveInspection',client).call(ctx);
 assert.deepEqual(calls.slice(1).map(v=>v.name),['save_inspection_version','upload','save_inspection_version']);
 assert.equal(calls[1].args.p_status,'draft'); assert.equal(calls[1].args.p_expected_updated_at,'v1');
 assert.equal(calls[3].args.p_status,'completed');assert.equal(calls[3].args.p_expected_updated_at,'v3');
 const viewed = {id:'rev',status:'completed',updated_at:'v4'};
 Object.assign(ctx.tenant,{expandedInspectionId:viewed.id,inspections:[viewed]});
 await handler('signTenantInspection',client).call(ctx,viewed);
 assert.equal(calls[4].name,'sign_inspection_version');assert.equal(calls[4].args.p_expected_updated_at,'v4');
}
async function test(calendarType) {
 const db = new PGlite();
 const run = str => db.exec(str.replace(/#(\d+)/g,(_,n)=>"'"+id(n)+"'"));
 const get = async (sql,args=[]) => (await db.query(sql,args)).rows[0];
 const ctx = async n => db.exec("set test.actor='"+id(n)+"'");
 const version = async row => (await get('select updated_at::text v from property_inspections where id=$1',[row])).v;
 const save = (row,v,notes='Edited') => get("select (save_inspection_version($1,$2,'routine','completed',null,now(),null,'{}','[{}]',$3,0,null,$4)).id",[row,id(4),notes,v]);
 const sign = (row,v) => get("select (sign_inspection_version($1,'Test tenant',$2)).id",[row,v]);
 const original=id(12), filepath = id(1)+'/'+original+'/original.jpg';
 try {
   await run(`create role authenticated; create role anon; create role service_role; create role unrelated_reader;
    create schema auth; create schema storage; create schema mushavo_private;
    create table profiles(id uuid primary key);
    create table properties(id uuid primary key,landlord_id uuid, archived_at timestamptz);
    create table units(id uuid primary key,property_id uuid, archived_at timestamptz);
    create table tenants(id uuid primary key,profile_id uuid,landlord_id uuid,archived_at timestamptz);
    create table leases(id uuid primary key,tenant_id uuid,unit_id uuid,landlord_id uuid,status text,created_at timestamptz);
    create table maintenance_requests(id uuid primary key); create table storage.objects(bucket_id text,name text);
    create function auth.uid() returns uuid language sql as $$select current_setting('test.actor')::uuid$$;
    insert into profiles values (#1),(#2),(#3);
    insert into properties values (#5,#1,null);
    insert into units values (#4,#5,null);
    insert into tenants values (#6,#2,#1,null),(#7,#3,#1,null);
    insert into leases values (#8,#6,#4,#1,'terminated',now()),(#9,#7,#4,#1,'active',now());`);
   const inspectionTable = table('property_inspections').replace('scheduled_for date','scheduled_for '+calendarType);
   await db.exec(inspectionTable+'\n'+table('inspection_files'));
   await run(`create function can_manage_inspection(uuid) returns boolean language sql as $$select auth.uid()=#1$$;
     create function can_access_inspection(uuid) returns boolean language sql as $$
       select p.landlord_id=auth.uid() or exists (select 1 from tenants t where t.id=p.tenant_id and t.profile_id=auth.uid())
       from property_inspections p where p.id=$1 $$;
     create function can_create_inspection_for_unit(uuid) returns boolean language sql as $$select auth.uid()=#1$$;
     insert into property_inspections(id,landlord_id,property_id,unit_id,tenant_id,lease_id,status,room_conditions,summary_notes)
       values (#12,#1,#5,#4,#6,#8,'completed','[{"room":"Kitchen"}]','Recorded condition');
     grant usage on schema auth to authenticated;
     grant select on all tables in schema public to authenticated;`);
   for (const name of ['prevent_locked_inspection_changes','inspection_file_inspection_id','can_read_inspection_file','tenant_sign_inspection','save_property_inspection','register_inspection_file','get_my_property_inspections']) await db.exec(fn(name));
   await db.exec(mig); await db.exec(mig);
   // A signed move-out created before the fix can carry a comparison across tenancies.
   await run(`insert into leases values (#10,#7,#4,#1,'terminated',now());
     insert into property_inspections(id,landlord_id,property_id,unit_id,tenant_id,lease_id,status,inspection_type)
       values (#21,#1,#5,#4,#7,#9,'completed','move_in'),
              (#22,#1,#5,#4,#6,#8,'completed','move_in'),
              (#23,#1,#5,#4,#7,#10,'completed','move_in');
     insert into property_inspections(id,landlord_id,property_id,unit_id,tenant_id,lease_id,status,inspection_type,
       tenant_signed_at,tenant_signature_name,compared_to_inspection_id)
       values (#24,#1,#5,#4,#6,#8,'completed','move_out',now(),'Original tenant',#21);`);
   await db.exec(comparison); await db.exec(comparison);
   await run(`insert into property_inspections(id,landlord_id,property_id,unit_id,tenant_id,lease_id,status,
     scheduled_for,tenant_signed_at,tenant_signature_name)
     values (#31,#1,#5,#4,#7,#9,'completed','2027-01-12',now(),'Signed before appointments')`);
   const history = () => get("select scheduled_for::text,tenant_signed_at::text,updated_at::text from property_inspections where id=$1",[id(31)]);
   const signedBefore = await history();
   await run('alter default privileges grant execute on functions to anon, authenticated, service_role');
   await db.exec(appointment); await db.exec(appointment);
   // PostgREST must find a unique set of required parameter names for each client.
   const routes = (await db.query(`select pronargs,pronargdefaults,proargnames,
     has_function_privilege('unrelated_reader',oid,'execute') inherited,
     has_function_privilege('anon',oid,'execute') anon,has_function_privilege('authenticated',oid,'execute') signed,
     has_function_privilege('service_role',oid,'execute') service
     from pg_proc where pronamespace='public'::regnamespace and proname='save_inspection_version' order by pronargs`)).rows;
   assert.deepEqual(routes.map(r=>[r.pronargs,r.pronargdefaults,r.inherited,r.anon,r.signed,r.service]),
     [[13,0,false,false,true,false],[14,0,false,false,true,false]]);
   assert.deepEqual(routes[1].proargnames,[...routes[0].proargnames,'p_scheduled_date']);
   assert.equal((await get("select has_function_privilege('authenticated','mushavo_private.guard_inspection_appointment()','execute') allowed")).allowed,false);
   assert.deepEqual(await history(),signedBefore);
   assert.equal((await get('select scheduled_at from property_inspections where id=$1',[id(31)])).scheduled_at,null);
   await run('alter table storage.objects enable row level security; grant usage on schema storage to authenticated; grant select, insert, update, delete on storage.objects to authenticated');
   for (const action of ['read','insert','update','delete']) {
     const start = 'create policy "inspection files '+action+' scoped"\non storage.objects';
     const from = schema.indexOf(start); assert.ok(from>=0);
     await db.exec(schema.slice(from,schema.indexOf(';',from)+1));
   }
   await run('set role authenticated'); await ctx(1);
   // The browser sends a UTC instant plus the user's local date, which can be a different day.
   const calendar = calendarType==='date' ? 'scheduled_for::text' : "(scheduled_for at time zone 'UTC')::date::text";
   const schedule = (at,day,row=null,v=null) => get(
     "select id,scheduled_at,"+calendar+" as scheduled_for,updated_at::text from save_inspection_version($1,$2,'routine','completed',$3,now(),null,'{}','[{}]',null,0,null,$4,$5)",
     [row,id(4),at,v,day]);
   const when = '2027-01-11T22:30:00.000Z', day = '2027-01-12';
   await run("set time zone 'America/Los_Angeles'; set role anon");
   await assert.rejects(schedule(when,day),/permission denied/i);
   await run('set role authenticated');
   await ctx(3); await assert.rejects(schedule(when,day),/permission/i);
   await ctx(1); await assert.rejects(schedule(when,'2027-01-14'),/invalid inspection appointment/i);
   const timed = await schedule(when,day);
   assert.equal(timed.scheduled_at.toISOString(),when);
   assert.equal(timed.scheduled_for,day);
   await assert.rejects(get('update property_inspections set scheduled_at=null where id=$1',[timed.id]),/permission denied/i);
   await ctx(2);
   assert.equal(await get('select scheduled_at from get_my_property_inspections() where id=$1',[timed.id]),undefined);
   await ctx(3);
   assert.equal((await get('select scheduled_at from get_my_property_inspections() where id=$1',[timed.id])).scheduled_at.toISOString(),when);
   await ctx(1);
   const legacySave = (date,v) => get(
     "select scheduled_at,updated_at::text from save_inspection_version($1,$2,'routine','completed',$3,now(),null,'{}','[{}]',null,0,null,$4)",
     [timed.id,id(4),date,v]);
   const storedDay = async () => (await get("select "+calendar+" as day from property_inspections where id=$1",[timed.id])).day;
   assert.equal(await storedDay(),day);
   await run("set time zone 'Asia/Kuala_Lumpur'");
   if (calendarType==='timestamptz') {
     const read = await get('select scheduled_for from property_inspections where id=$1',[timed.id]);
     assert.equal(read.scheduled_for.toISOString(),'2027-01-12T00:00:00.000Z');
   }
   const oldEdit = await legacySave(day,timed.updated_at);
   assert.equal(await storedDay(),day);
   assert.equal(oldEdit.scheduled_at.toISOString(),when);
   await assert.rejects(legacySave(null,oldEdit.updated_at),/refresh/i);
   await assert.rejects(legacySave('2027-01-13',oldEdit.updated_at),/refresh/i);
   await assert.rejects(schedule(null,null,timed.id,timed.updated_at),/changed/i);
   await ctx(3); await assert.rejects(schedule(null,null,timed.id,oldEdit.updated_at),/permission/i);
   await sign(timed.id,oldEdit.updated_at);
   await ctx(1); await assert.rejects(schedule(null,null,timed.id,await version(timed.id)),/signed/i);
   const revision = await get('select * from create_inspection_revision($1)',[timed.id]);
   const keep = await schedule(when,'2027-01-11',revision.id,await version(revision.id));
   assert.equal(keep.scheduled_for,day,'retains the original day on another device');
   assert.equal(revision.scheduled_at.toISOString(),when);
   const changed = await schedule('2027-01-13T00:30:00Z','2027-01-13',revision.id,await version(revision.id));
   assert.equal(changed.scheduled_for,'2027-01-13');
   assert.equal(changed.scheduled_at.toISOString(),'2027-01-13T00:30:00.000Z');
   const cleared = await schedule(null,null,revision.id,changed.updated_at);
   assert.equal(cleared.scheduled_at,null);
   assert.equal(cleared.scheduled_for,null);
   assert.equal((await get('select scheduled_at from property_inspections where id=$1',[timed.id])).scheduled_at.toISOString(),when);
   await run("set time zone 'UTC'");
   const compare = (other,row=null,v=null) => get(
     "select * from save_inspection_version($1,$2,'move_out','completed',null,now(),$3,'{}','[{}]',null,0,null,$4)",
     [row,id(4),other,v]);
   await assert.rejects(compare(id(22)),/same unit, lease and tenant/i);
   await assert.rejects(compare(id(23)),/same unit, lease and tenant/i);
   assert.equal((await compare(null)).compared_to_inspection_id,null);
   const moved = await compare(id(21));
   assert.equal(moved.compared_to_inspection_id,id(21));
   assert.equal(moved.lease_id,id(9));
   const moveVersion = await version(moved.id);
   await assert.rejects(compare(id(22),moved.id,moveVersion),/same unit, lease and tenant/i);
   assert.equal(await version(moved.id),moveVersion,'failed comparison must not change the record');
   const legacy = await get('select * from create_inspection_revision($1)',[id(24)]);
   assert.equal(legacy.compared_to_inspection_id,null);
   assert.equal((await get('select compared_to_inspection_id from property_inspections where id=$1',[id(24)])).compared_to_inspection_id,id(21));
   await assert.rejects(compare(id(21),legacy.id,await version(legacy.id)),/same unit, lease and tenant/i);
   assert.equal((await compare(id(22),legacy.id,await version(legacy.id))).compared_to_inspection_id,id(22));
   await run('reset role; insert into units values (#29,#5,null)');
   for (const record of [moved.id,id(21)]) {
     for (const [column,value] of [['lease_id',id(10)],['tenant_id',id(6)],['unit_id',id(29)]]) {
       await assert.rejects(db.query('update property_inspections set '+column+'=$1 where id=$2',[value,record]),/same unit, lease and tenant/i);
     }
   }
   await run(`insert into property_inspections(id,landlord_id,property_id,unit_id,tenant_id,lease_id,compared_to_inspection_id)
     values (#26,#1,#5,#4,#7,#10,#23);
     delete from leases where id=#10;`);
   assert.deepEqual(await get('select lease_id,compared_to_inspection_id from property_inspections where id=$1',[id(26)]),
     {lease_id:null,compared_to_inspection_id:null});
   await run('set role authenticated');
   const v0 = await version(original);
   assert.equal((await get("select can_manage_inspection_file($1) b",[filepath])).b,true);
   await db.query("insert into storage.objects values ('inspection-files',$1)",[filepath]);
   await get("select (register_inspection_version_file($1,'photo',null,'original',$2,null,100,$3)).id",[original,filepath,v0]);
   const v1=await version(original);
   assert.notEqual(v1,v0);
   assert.equal((await get('select can_manage_inspection_file($1) b',[filepath])).b,false);
   assert.equal((await db.query('delete from storage.objects where name=$1 returning name',[filepath])).rows.length,0);
   await ctx(2); await assert.rejects(sign(original,v0),/changed/i);
   await assert.rejects(get("select tenant_sign_inspection($1,'stale')",[original]),/permission denied/i);
   await ctx(3); await assert.rejects(sign(original,v1),/could not be signed/i);
   await ctx(2); await sign(original,v1);
   await ctx(1); await assert.rejects(save(original,await version(original)),/signed inspection/i);
   await assert.rejects(save(original,v1),/changed/i);
   assert.equal((await get('select can_manage_inspection_file($1) b',[filepath+'2'])).b,false);
   await assert.rejects(db.query("insert into storage.objects values ('inspection-files',$1)",[filepath+'2']),/row-level/i);
   assert.equal((await db.query('update storage.objects set name=name where name=$1 returning name',[filepath])).rows.length,0);
   assert.equal((await db.query('delete from storage.objects where name=$1 returning name',[filepath])).rows.length,0);
   await db.exec('reset role');
   await assert.rejects(db.query("delete from inspection_files where object_path=$1",[filepath]),/signed or locked/i);
   await assert.rejects(db.query("delete from property_inspections where id=$1",[original]),/signed/i);
   await assert.rejects(db.query("update property_inspections set status='locked',summary_notes='different' where id=$1",[original]),/signed/i);
   await db.query("update property_inspections set status='locked' where id=$1",[original]);
   await run('set role authenticated'); await ctx(2);
   await assert.rejects(get("select create_inspection_revision($1)",[original]),/permission/i);
   await ctx(1);
   const draft = await get('select * from create_inspection_revision($1)',[original]);
   assert.equal(draft.lease_id,id(8)); assert.equal(draft.tenant_id,id(6)); assert.equal(draft.status,'draft');
   assert.equal(draft.revision_number,2); assert.equal(draft.revises_inspection_id,original);
   assert.equal(draft.tenant_signed_at,null); assert.equal(draft.summary_notes,'Recorded condition');
   assert.equal((await get("select (create_inspection_revision($1)).id",[original])).id,draft.id);
   const draftV=await version(draft.id);
   await save(draft.id,draftV,'Corrected condition');
   await assert.rejects(save(draft.id,draftV,'Stale overwrite'),/changed/i);
   await db.exec('reset role');
   await assert.rejects(db.query("update property_inspections set status='locked' where id=$1",[draft.id]),/fresh tenant signature/i);
   await run('set role authenticated'); await ctx(3);
   await assert.rejects(sign(draft.id,await version(draft.id)),/could not/i);
   await ctx(2); await sign(draft.id,await version(draft.id));
   await ctx(1); await assert.rejects(get("select create_inspection_revision($1)",[original]),/newer signed/i);
   const next = await get('select * from create_inspection_revision($1)',[draft.id]); assert.equal(next.revision_number,3);
   assert.equal((await get("select summary_notes from property_inspections where id=$1",[original])).summary_notes,'Recorded condition');
   assert.equal((await get("select count(*)::int n from inspection_files where inspection_id=$1",[original])).n,1);
   await db.exec('reset role'); await run('update tenants set archived_at=now() where id=#6; set role authenticated');
   await assert.rejects(get("select create_inspection_revision($1)",[draft.id]),/relationship/i);
   console.log('PASS: signed inspection immutability, evidence, stale clients, successor/re-sign, original lease and tenant scope, and migration parity.');
 } finally {await db.close();}
}
clientWorkflows().then(()=>test('date')).then(()=>test('timestamptz')).catch(e=>{console.error(e);process.exitCode=1;});
