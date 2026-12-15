// Intercept the application's requests and exercise the real repair form and retry logic.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const vm = require('node:vm');
const {webcrypto} = require('node:crypto');

const html = readFileSync(join(__dirname,'..','client.html'),'utf8');
const source = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
  .map(m => m[1]).find(s => s.includes('function mushavoApp()'));
const program = new vm.Script(source+'\nmushavoApp()');
const file = {name:'tap.png',type:'image/png',size:128};
const photoInput = {elements:{evidence:{files:[file]}}};

async function fixture(role='landlord') {
  const profile = {id:role==='landlord'?'A':'manager',role};
  const properties = ['A','B'].map(owner=>({id:'property-'+owner,landlord_id:owner}));
  const units = properties.map(p=>({id:'unit-'+p.landlord_id,property_id:p.id,properties:p}));
  const leases = units.map(u=>({id:'lease-'+u.properties.landlord_id,unit_id:u.id,
    landlord_id:u.properties.landlord_id,status:'active'}));
  const rows = [], uploads = [], registrations = [], writes = [];
  const options = {};
  const db = {
    from(table) {
      const query = {
        is() {return this;}, eq(key,value) {this[key]=value;return this;}, order() {return this;},
        select(columns) {this.columns=columns;return this;}, insert(row) {this.row={...row};return this;},
        async single() {
          writes.push(this.row);
          if (rows.some(r=>r.id===this.row.id)) return {error:{code:'23505'}};
          rows.push(this.row);
          if (options.pauseInsert) await options.pauseInsert;
          if (options.lostInsert) throw new Error('Connection interrupted');
          return {data:{...this.row}};
        },
        async maybeSingle() {return {data:rows.find(r=>r.id===this.id)};},
        then(resolve) {
          if (table==='units') assert.match(this.columns,/properties\([^)]*landlord_id/);
          const data=({maintenance_requests:rows,properties,units,leases})[table] || [];
          resolve({data:structuredClone(data)});
        }
      };
      return query;
    },
    async rpc(name,args) {
      if (name!=='attach_maintenance_photo') return {data:[]};
      registrations.push(args);
      const row = rows.find(r=>r.id===args.p_request_id);
      row.photo_path=args.p_path;
      if (options.lostRegistration) return {status:504,error:{message:'No acknowledgement'}};
      return {};
    }
  };
  const connect = async () => {
    const app = program.runInNewContext({window:{crypto:webcrypto,supabase:{createClient:()=>db}}});
    Object.assign(app,{user:{id:profile.id},profile:{...profile},$refs:{}});
    app.managementContext.activeLandlordId='A';
    app.managementContext.relationships=properties.map(p=>({landlord_id:p.landlord_id,status:'approved',
      can_create_maintenance:true,can_manage_maintenance:true,all_properties:false,property_ids:[p.id]}));
    app.permissions.can_create_maintenance=true;
    app.uploadPrivateFile=async (bucket,owner,id,selected)=>{
      uploads.push([bucket,owner,id,selected.name]);
      if (options.failUpload) throw new Error('Interrupted');
      return owner+'/'+id+'/private.png';
    };
    await app.loadMaintenanceData();
    return app;
  };
  const app=await connect();
  app.openMaintenanceLogModal();
  const state=app.maintenance;
  Object.assign(state.logForm,{unitId:'unit-A',description:'Leaking tap',photoFile:file});
  return {app,state,options,connect,rows,uploads,registrations,writes};
}

test('photo failure closes creation, preserves the warning and retries only the photo after reload',async()=>{
  const {app,state,options,connect,rows,uploads,registrations,writes}=await fixture();
  options.failUpload=true;
  await app.logMaintenanceRequest();
  assert.equal(state.modal,'');
  assert.match(state.error,/saved.*retry.*photo/i);
  assert.equal(state.saving,false);
  await app.logMaintenanceRequest();
  assert.equal(writes.length,1);
  assert.equal(rows[0].photo_name,file.name);
  const fresh=await connect();
  const [saved]=fresh.maintenance.requests;
  assert.ok(fresh.canRetryMaintenancePhoto(saved));
  options.failUpload=false;
  await Promise.all([fresh.retryMaintenancePhoto(saved,photoInput),fresh.retryMaintenancePhoto(saved,photoInput)]);
  assert.equal(rows.length,1);
  assert.equal(writes.length,1);
  assert.equal(uploads.length,2);
  assert.deepEqual(uploads[0],uploads[1]);
  assert.equal(registrations.length,1);
  assert.equal(registrations[0].p_request_id,rows[0].id);
  assert.equal(fresh.canRetryMaintenancePhoto(fresh.maintenance.requests[0]),false);
  assert.ok(fresh.maintenance.requests[0].photo_path);
  assert.equal(fresh.maintenance.error,'');
});

test('a lost photo registration acknowledgement is reconciled before offering another upload',async()=>{
  const {app,state,options,rows}=await fixture();
  options.lostRegistration=true;
  await app.logMaintenanceRequest();
  assert.equal(rows.length,1);
  assert.equal(state.error,'');
  assert.equal(app.canRetryMaintenancePhoto(state.requests[0]),false);
});

test('a lost insert response retains the original request ID and recovers the saved request',async()=>{
  const {app,state,options,writes,rows}=await fixture();
  options.lostInsert=true;
  await app.logMaintenanceRequest();
  assert.equal(state.modal,'log');
  assert.ok(state.error);
  await app.logMaintenanceRequest();
  assert.equal(writes[0].id,writes[1].id);
  assert.equal(rows.length,1);
  assert.match(state.error,/already saved/i);
  assert.equal(state.modal,'');
  assert.equal(app.canRetryMaintenancePhoto(state.requests[0]),true);
});

test('a save ignores repeated submits and keeps the captured owner and file',async()=>{
  const {app,state,options,uploads,rows,writes}=await fixture();
  const gate=Promise.withResolvers();
  options.pauseInsert=gate.promise;
  const save=app.logMaintenanceRequest();
  app.closeMaintenanceModal();
  app.openMaintenanceLogModal();
  assert.equal(state.saving,true);
  state.logForm.photoFile={...file,name:'different.png'};
  await app.logMaintenanceRequest();
  gate.resolve();
  await save;
  assert.equal(writes.length,1);
  assert.deepEqual(uploads,[['maintenance-photos','A',rows[0].id,file.name]]);
});

test('a portfolio reset invalidates a pending repair upload',async()=>{
  const {app,options,uploads,state}=await fixture();
  const gate=Promise.withResolvers();
  options.pauseInsert=gate.promise;
  const save=app.logMaintenanceRequest();
  app.resetUnitContext();
  gate.resolve();
  await save;
  assert.equal(state.modal,'');
  assert.equal(state.requests.length,0);
  assert.equal(uploads.length,0);
});

test('retry requires an outstanding photo on the original account and a current creation grant',async()=>{
  const {app,state,options,rows,uploads}=await fixture('management_leader');
  options.failUpload=true;
  await app.logMaintenanceRequest();
  const [saved]=state.requests;
  assert.ok(app.canRetryMaintenancePhoto(saved));
  assert.equal(app.canRetryMaintenancePhoto({...saved,submitted_by_profile_id:'other'}),false);
  app.permissions.can_create_maintenance=false;
  await app.retryMaintenancePhoto(saved,photoInput);
  app.permissions.can_create_maintenance=true;
  rows[0].photo_path='already/attached/photo.png';
  await app.retryMaintenancePhoto(saved,photoInput);
  assert.equal(uploads.length,1);
  assert.equal(state.requests[0].photo_path,rows[0].photo_path);
});

for (const vacant of [false,true]) {
  test('a company leader viewing A logs a repair with B as owner on '+(vacant?'a vacant':'an occupied')+' unit',async()=>{
    const {app,state,rows,uploads}=await fixture('management_leader');
    state.logForm.unitId='unit-B';
    if (vacant) state.leases=[];
    await app.logMaintenanceRequest();
    assert.equal(app.currentLandlordId(),'A');
    assert.equal(rows.length,1);
    assert.equal(rows[0].unit_id,'unit-B');
    assert.equal(rows[0].landlord_id,'B');
    assert.equal(rows[0].lease_id,vacant?null:'lease-B');
    assert.equal(uploads[0][1],'B');
    assert.equal(uploads[0][2],rows[0].id);
  });
}

for (const [reason,alter] of [
  ['inconsistent lease',(state)=>state.leases[1].landlord_id='A'],
  ['missing property',(state)=>state.units[1].property=state.units[1].properties=null],
  ['wrong property',(state)=>state.units[1].property=state.units[0].property],
  ['missing grant',(state,grant)=>grant.can_create_maintenance=false],
  ['restricted property',(state,grant)=>grant.property_ids=['property-A']]
]) {
  test('a company repair blocks '+reason,async()=>{
    const {app,state,writes}=await fixture('management_leader');
    state.logForm.unitId='unit-B';
    alter(state,app.managementContext.relationships[1]);
    await app.logMaintenanceRequest();
    assert.equal(writes.length,0);
    assert.ok(state.error);
    assert.equal(state.saving,false);
  });
}

test('a view-only active portfolio cannot block or authorise retry for a different owner',async()=>{
  const {app,state,options,rows,uploads}=await fixture('management_leader');
  options.failUpload=true;
  state.logForm.unitId='unit-B';
  await app.logMaintenanceRequest();
  const [saved]=state.requests;
  const [grantA,grantB]=app.managementContext.relationships;
  grantA.can_create_maintenance=app.permissions.can_create_maintenance=false;
  app.permissions.can_manage_maintenance=true;
  assert.equal(app.currentLandlordId(),'A');
  assert.equal(app.canRetryMaintenancePhoto(saved),true);
  grantB.can_manage_maintenance=false;
  assert.equal(app.canRetryMaintenancePhoto(saved),false);
  grantB.can_manage_maintenance=true;
  grantB.can_create_maintenance=false;
  grantA.can_create_maintenance=app.permissions.can_create_maintenance=true;
  assert.equal(app.canRetryMaintenancePhoto(saved),false);
  await app.retryMaintenancePhoto(saved,photoInput);
  assert.equal(uploads.length,1);
  grantA.can_create_maintenance=app.permissions.can_create_maintenance=false;
  grantB.can_create_maintenance=true;
  options.failUpload=false;
  await app.retryMaintenancePhoto(saved,photoInput);
  assert.equal(rows.length,1);
  assert.equal(uploads.length,2);
  assert.equal(uploads[1][1],'B');
  assert.equal(uploads[1][2],saved.id);
  assert.ok(rows[0].photo_path);
});
