// Run with node --test scripts/test-ai-lease-edge.cjs. No network, API key or database required.
const {before, test} = require('node:test');
const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');

let makeHandler;
before(async () => {
  ({makeHandler} = await import('../supabase/functions/lease-drafting/handler.mjs'));
});

const origin = 'https://mushavohomes.dhruvp246.workers.dev';
const database = 'https://fixture.supabase.co';
const env = {
  SUPABASE_URL:database, SUPABASE_ANON_KEY:'fixture-anon', SUPABASE_SERVICE_ROLE_KEY:'fixture-private-service'
};
const actor = randomUUID();
const session = randomUUID();
const leaseId = randomUUID();
const claims = {sub:actor,role:'authenticated',session_id:session,amr:[{method:'password',timestamp:Math.floor(Date.now()/1000)}]};
const part = object => Buffer.from(JSON.stringify(object)).toString('base64url');
const bearer = data => [part({alg:'HS256',typ:'JWT'}),part(data),'c3ludGhldGlj'].join('.');
const jwt = bearer(claims);
const credential = 'synthetic-provider-credential-for-isolated-tests';
const token = 'a'.repeat(64);
const preview = {action:'preview',leaseId};
const terms = {
  agreementType:'fixed_term',pets:'allowed_with_approval',smoking:'not_allowed',furnishing:'partly_furnished',parking:'one_space',
  includeInspection:true,includeDepositDeductions:false,includeAccessNotice:true,includeSubletting:true,includeNoiseRules:false
};
const generate = {action:'generate',leaseId,token,version:1,requestId:randomUUID(),terms};
const save = {action:'save',key:credential,provider:'openai',model:'gpt-5.4-mini',version:1,
  enabled:false,freeLimit:1,paidLimit:5,managerLimit:5,budgetUsd:12.75};
const providers = {
  openai:{host:'https://api.openai.com',model:'gpt-5.4-mini',path:'/v1/responses',usd:0.00096},
  anthropic:{host:'https://api.anthropic.com',model:'claude-haiku-4-5',path:'/v1/messages',usd:0.001152},
  gemini:{host:'https://generativelanguage.googleapis.com',model:'gemini-3.1-flash-lite',path:'/v1beta/models/gemini-3.1-flash-lite:generateContent',usd:0.00032}
};
const modelText = 'Fixture draft clauses for local review. '.repeat(12).trim();
const denial = {error:'Lease drafting is unavailable for this account or lease.'};

function providerResult(provider) {
  if (provider === 'openai') return {
    status:'completed',output:[{type:'message',role:'assistant',content:[{type:'output_text',text:modelText}]}],
    usage:{input_tokens:512,output_tokens:128}
  };
  if (provider === 'anthropic') return {
    type:'message',stop_reason:'end_turn',content:[{type:'text',text:modelText}],usage:{input_tokens:512,output_tokens:128}
  };
  return {
    candidates:[{finishReason:'STOP',content:{role:'model',parts:[{text:modelText}]}}],
    usageMetadata:{promptTokenCount:512,candidatesTokenCount:128,totalTokenCount:640}
  };
}

// Only this injected transport can service requests. Retain the complete trace for assertions,
// including unexpected attempts even if the handler catches and masks a provider error.
function fixture(options = {}) {
  const provider = options.provider || 'openai';
  const model = options.model || providers[provider].model;
  const backups = options.backups || [];
  const account = {version:1,provider,model,configured:true,enabled:true,freeLimit:1,paidLimit:5,managerLimit:5,
    budgetUsd:20,usedUsd:0,requests:0,failures:0,history:[],backups,...options.settings};
  const calls = [], commands = [], upstream = [];
  const transport = async (input, init) => {
    const req = new Request(input,init);
    const url = new URL(req.url);
    const call = {url:req.url,method:req.method,headers:Object.fromEntries(req.headers),redirect:req.redirect,
      body:req.body ? JSON.parse(await req.text()) : null};
    calls.push(call);
    if (url.origin === database && url.pathname === '/auth/v1/user') {
      return options.authFailure ? Response.json({error:'Untrusted failure'},{status:401})
        : Response.json({id:options.user || actor,role:'authenticated',email:'private@example.invalid'});
    }
    if (url.origin === database && url.pathname === '/rest/v1/rpc/ai1_lease_bridge') {
      const {p_command:command,p_data:data,p_identity:identity} = call.body;
      commands.push({command,data,identity});
      if (options.deny === command || options.deny === '*' || options.block?.(command,commands)) return Response.json(denial);
      switch (command) {
        case 'admin': return Response.json(account);
        case 'check': return Response.json({key:data.candidate || !account.configured || data.provider!==provider ? null : credential,model,backups,enabled:account.enabled});
        case 'recheck':
        case 'record': return Response.json({ok:true});
        case 'save':
          Object.assign(account,{provider:data.provider,model:data.model,backups:data.backups,budgetUsd:data.budgetUsd,enabled:data.enabled,configured:true,version:account.version+1});
          return Response.json({ok:true});
        case 'remove':
          Object.assign(account,{enabled:false,configured:false,version:account.version+1});
          return Response.json({ok:true});
        case 'preview': return Response.json({provider,model,backups,token,version:1,country:'Malaysia',currency:'MYR',canSeeTenant:true,canSeeFinance:true});
        case 'reserve': return Response.json({provider,model,backups,country:'Malaysia',key:credential,...options.reservation});
        case 'finish': return Response.json({ok:true});
        default: return Response.json({error:'Unexpected command'},{status:400});
      }
    }
    upstream.push(call);
    if (options.upstream) return options.upstream(call);
    if (req.method === 'GET') return Response.json({
      id:options.probeModel || model,name:'models/'+(options.probeModel || model),supportedGenerationMethods:['generateContent']
    });
    return Response.json(providerResult(provider));
  };
  const handle = makeHandler(name=>env[name],transport);
  async function send(body, options = {}) {
    const headers = {origin:options.origin || origin,'content-type':'application/json'};
    if (options.auth !== false) headers.authorization = 'Bearer '+(options.auth || jwt);
    const request = new Request(database+'/functions/v1/lease-drafting',{
      method:'POST',headers,body:JSON.stringify(body)
    });
    const response = await handle(request);
    assert.equal(response.headers.get('cache-control'),'no-store');
    const text = await response.text();
    for (const secret of [credential,env.SUPABASE_SERVICE_ROLE_KEY,jwt,'Untrusted failure','private@example.invalid']) {
      assert.equal(text.includes(secret),false,'No credentials or upstream errors in response');
    }
    return JSON.parse(text);
  }
  return {send,calls,commands,upstream};
}

test('AI1 Edge authenticates the user and session before private RPCs', async ()=>{
  for (const [options,request] of [
    [{},{auth:false}], [{authFailure:true},{}], [{user:randomUUID()},{}],
    [{},{auth:bearer({...claims,session_id:null})}], [{},{auth:bearer({...claims,role:'anon'})}]
  ]) {
    const {send,commands,upstream} = fixture(options);
    assert.ok((await send(generate,request)).error);
    assert.equal(commands.length,0);
    assert.equal(upstream.length,0);
  }
});

test('AI1 Edge preview contacts only Auth and the scoped lease RPC', async ()=>{
  const {send,calls,commands,upstream} = fixture();
  const result = await send({...preview,sub:randomUUID(),p_identity:{sub:randomUUID(),amr:[]}});
  assert.equal(result.country,'Malaysia');
  assert.equal(result.token,token);
  assert.equal(calls[0].method,'GET');
  assert.equal(calls[0].headers.authorization,'Bearer '+jwt);
  assert.equal(calls[1].method,'POST');
  assert.equal(calls[1].headers.apikey,env.SUPABASE_SERVICE_ROLE_KEY);
  assert.deepEqual(commands.map(c=>c.command),['preview']);
  assert.equal(commands[0].identity.sub,actor);
  assert.equal(commands[0].identity.session_id,session);
  assert.equal(commands[0].data.leaseId,leaseId);
  assert.equal(upstream.length,0);
});

test('AI1 Edge does not contact a provider for denied lease or admin actions', async ()=>{
  for (const [body,deny] of [[generate,'preview'],[generate,'reserve'],[{action:'admin'},'*'],[save,'*'],
    [{action:'test',provider:save.provider,model:save.model,key:credential},'*'],[{action:'remove',version:1},'*']]) {
    const {send,upstream,commands} = fixture({deny});
    assert.ok((await send(body)).error);
    assert.ok(commands.length);
    assert.equal(upstream.length,0);
  }
});

test('AI1 Edge rejects private fields, malformed selections, unknown providers and stale confirmation', async ()=>{
  for (const body of [
    {...generate,terms:{...terms,tenant:'Personal details'}},
    {...generate,terms:{...terms,pets:'Custom proposal'}},
    {...generate,terms:{...terms,includeInspection:'yes'}},
    {...generate,leaseId:'missing'},
    {...generate,token:'b'.repeat(64)},
    {...generate,version:2},
    {...save,provider:'https://example.invalid'},
    {...save,model:'unsupported-model'},
    {...save,freeLimit:-1},
    {...save,budgetUsd:12000}
  ]) {
    const {send,upstream} = fixture();
    assert.ok((await send(body)).error,'Reject invalid request');
    assert.equal(upstream.length,0);
  }
});

for (const [provider,{host,model,path,usd}] of Object.entries(providers)) {
  test('AI1 Edge '+provider+' validates credentials with a model lookup and never writes them on test', async ()=>{
    const {send,upstream,commands} = fixture({provider});
    const result = await send({action:'test',provider,model,key:credential});
    assert.equal(result.error,undefined);
    assert.equal(upstream.length,1);
    assert.equal(upstream[0].url,host+(provider==='gemini'?'/v1beta':'/v1')+'/models/'+model);
    assert.equal(upstream[0].method,'GET');
    assert.ok(commands.some(c=>c.command==='record' && c.data.ok));
    assert.ok(!commands.some(c=>c.command==='save'));
    assert.ok(!JSON.stringify(commands).includes(credential));
  });

  test('AI1 Edge '+provider+' sends structured choices and property country, then finalizes usage', async ()=>{
    const {send,upstream,commands} = fixture({provider});
    const result = await send(generate);
    assert.equal(result.draft,modelText);
    assert.equal(upstream.length,1);
    const request = upstream[0];
    assert.equal(request.url,host+path);
    assert.equal(request.method,'POST');
    assert.ok(JSON.stringify(request.headers).includes(credential));
    assert.ok(['manual','error'].includes(request.redirect));
    if (provider==='openai') assert.equal(request.body.store,false);
    const payload = JSON.stringify(request.body);
    assert.match(payload,/Malaysia/);
    assert.match(payload,/fixed[_ -]term/i);
    for (const privateValue of [actor,session,jwt,leaseId,generate.requestId,token,credential,'MYR',env.SUPABASE_SERVICE_ROLE_KEY,'private@example.invalid']) {
      assert.equal(payload.includes(privateValue),false);
    }
    assert.deepEqual(commands.map(c=>c.command),['preview','reserve','finish']);
    assert.equal(commands[1].data.requestId,generate.requestId);
    assert.ok(commands[1].data.usd>usd);
    assert.equal(commands[2].data.requestId,generate.requestId);
    assert.equal(commands[2].data.ok,true);
    assert.equal(commands[2].data.usd,usd);
    assert.equal(JSON.stringify(commands).includes(modelText),false);
  });
}

test('AI1 Edge requires a new credential on provider change and returns safe settings after save or removal', async ()=>{
  const {send,upstream,commands} = fixture({probeModel:providers.anthropic.model});
  const change = {...save,provider:'anthropic',model:providers.anthropic.model};
  assert.ok((await send({...change,key:''})).error);
  assert.equal(upstream.length,0);
  const saved = await send(change);
  assert.equal(saved.provider,'anthropic');
  assert.equal(saved.configured,true);
  assert.equal(upstream.length,1);
  assert.ok(commands.some(c=>c.command==='save' && c.data.key===credential));
  const removed = await send({action:'remove',version:saved.version});
  assert.equal(removed.configured,false);
  assert.equal(removed.enabled,false);
  assert.equal(upstream.length,1);
  assert.ok(commands.some(c=>c.command==='remove'));
});

test('AI1 Edge rejects a failed credential replacement but can still switch off during an outage', async ()=>{
  const {send,upstream,commands} = fixture({upstream:()=>Response.json({error:'Untrusted failure'},{status:503})});
  assert.ok((await send(save)).error);
  assert.equal(commands.some(c=>c.command==='save'),false);
  assert.ok(commands.some(c=>c.command==='record' && c.data.ok===false));
  const off = await send({...save,key:'',enabled:false});
  assert.equal(off.enabled,false);
  assert.equal(upstream.length,1);
});

test('AI1 Edge masks provider failures and redirects and records unsuccessful reservations', async ()=>{
  for (const upstream of [
    ()=>Response.json({error:{message:'Untrusted failure '+credential}},{status:429}),
    ()=>Response.redirect('https://example.invalid',307),
    ()=>{throw new Error('Untrusted failure '+credential);},
    ()=>Response.json({status:'incomplete',output:[]}),
    ()=>Response.json({status:'completed',output:[{content:[{type:'output_text',text:credential}]}]})
  ]) {
    const mock = fixture({upstream});
    const result = await mock.send(generate);
    assert.ok(result.error);
    assert.equal(result.draft,undefined);
    assert.equal(mock.upstream.length,1);
    assert.equal(mock.commands.at(-1).command,'finish');
    assert.equal(mock.commands.at(-1).data.ok,false);
  }
});

test('AI1 Edge withholds a successful draft when access is revoked before completion', async ()=>{
  const {send,upstream,commands} = fixture({deny:'finish'});
  const result = await send(generate);
  assert.ok(result.error);
  assert.equal(result.draft,undefined);
  assert.equal(upstream.length,1);
  assert.equal(commands.at(-1).command,'finish');
});

const routeIds = ['atlas/a:free','oak/b:free','atlas/c:free','oak/d:free'];
const [primary,...alternates] = routeIds;
const key = 'sk-or-v1-'+randomUUID().replaceAll('-','').repeat(2);
const router = {provider:'openrouter',model:primary,backups:alternates};
const free = {...save,...router,budgetUsd:0,key};
const successful = (model,content=modelText) => Response.json({
  model,usage:{cost:0},choices:[{finish_reason:'stop',message:{role:'assistant',content}}]
});
function gateway(opts={}) {
  return fixture({...router,...opts,upstream:call=>{
    const url = new URL(call.url);
    if (url.origin!=='https://openrouter.ai') throw Error('Unexpected host');
    if (url.pathname==='/api/v1/key') {
      const remaining = opts.remaining ?? 8;
      return Response.json({data:{label:'private label',is_management_key:false,
        free_model_daily_requests:{limit:50,used:50-remaining,remaining}}});
    }
    if (url.pathname==='/api/v1/models' || url.pathname==='/api/v1/models/user') {
      if (opts.outage) throw Error(credential);
      return Response.json({data:(opts.ids || routeIds).map(id=>({id,name:'Test '+id,
        architecture:{input_modalities:['text'],output_modalities:['text']},
        pricing:{prompt:opts.paid===id?'1':'0',completion:'0'}}))});
    }
    if (url.pathname!=='/api/v1/chat/completions') throw Error('Unexpected endpoint');
    return opts.respond ? opts.respond(call.body.model) : successful(call.body.model);
  }});
}
const attempts = f => f.upstream.filter(c=>c.method==='POST');
test('AI1.1 loads the public free catalogue only after the admin gate and refreshes private quota on demand',async()=>{
  const first = gateway({settings:{configured:false,enabled:false}});
  const initial = await first.send({action:'admin'});
  assert.equal(initial.provider,'openrouter');
  assert.equal(initial.model,'');
  assert.equal(initial.budgetUsd,0);
  assert.equal(initial.routerModels.length,4);
  assert.equal(first.upstream.length,1);
  assert.equal(first.upstream[0].headers.authorization,undefined);
  const refresh = {action:'refresh',provider:'openrouter',key:''};
  const sample = {...refresh,action:'sample',model:primary};
  for (const action of [refresh,sample,free]) {
    const denied = gateway({deny:'check'});
    assert.ok((await denied.send(action)).error);
    assert.equal(denied.upstream.length,0);
  }
  const rt = gateway();
  const response = await rt.send(refresh);
  assert.deepEqual(response.quota,{limit:50,remaining:8,used:42});
  assert.equal(JSON.stringify(response).includes('private label'),false);
  assert.equal(attempts(rt).length,0);
  const example = await rt.send({...sample,prompt:'Secret Tenant',leaseId,terms:{notes:'personal text'}});
  assert.equal(example.sample,modelText);
  assert.equal(attempts(rt).length,1);
  const text = JSON.stringify(attempts(rt)[0].body);
  assert.match(text,/Fictional/);
  assert.doesNotMatch(text,/Secret Tenant|personal text/);
  assert.ok(!text.includes(leaseId));
  assert.ok(rt.commands.find(c=>c.command==='record' && c.data.sample && c.data.ok));
  assert.ok(rt.commands.every(c=>!['reserve','save'].includes(c.command)));
});

test('AI1.1 validates the whole route before saving and can switch off through an outage',async()=>{
  for (const change of [{model:'acme/paid'}, {model:'openrouter/free'}, {backups:[primary]},
      {backups:[...alternates,'acme/extra:free']},{backups:[alternates[0],alternates[0]]},
      {budgetUsd:1},{provider:'openai',model:save.model,backups:[],budgetUsd:1},{key:credential}]) {
    const wrong = gateway();
    assert.ok((await wrong.send({...free,...change})).error);
    assert.equal(wrong.upstream.length,0);
  }
  const changed = gateway({paid:alternates[1]});
  assert.ok((await changed.send(free)).error);
  assert.ok(changed.commands.every(c=>c.command!=='save'));
  const rt = gateway();
  const result = await rt.send({...free,enabled:true});
  assert.equal(result.enabled,true);
  assert.deepEqual(result.backups,alternates);
  assert.equal(result.budgetUsd,0);
  assert.ok(!JSON.stringify(result).includes(key));
  assert.equal(attempts(rt).length,0);
  const offline = gateway({outage:true});
  assert.equal((await offline.send({...free,key:''})).enabled,false);
  assert.equal(offline.upstream.length,0);
});

test('AI1.1 confirms ordered free backups, one reservation and the actual model, with no identity or financial fields',async()=>{
  const rt = gateway({respond:id=>id===alternates[2] ? successful(id) : Response.json({}, {status:503})});
  assert.deepEqual((await rt.send(preview)).backups,alternates);
  assert.equal(rt.upstream.length,0);
  const result = await rt.send({...generate,model:'paid/x',backups:['rogue/y'],prompt:'Secret Tenant',provider:'openai'});
  assert.deepEqual(result,{draft:modelText,usedModel:alternates[2]});
  assert.deepEqual(attempts(rt).map(c=>c.body.model),routeIds);
  for (const call of attempts(rt)) {
    const body = JSON.stringify(call.body);
    assert.match(body,/Malaysia/);
    assert.doesNotMatch(body,/MYR|Secret Tenant|rogue/);
    for (const value of [actor,session,leaseId,token,generate.requestId,credential]) assert.ok(!body.includes(value));
    assert.equal(call.body.provider.data_collection,'deny');
    assert.equal(call.body.provider.max_price.prompt,0);
    assert.equal(call.body.provider.max_price.completion,0);
    assert.equal(call.body.provider.max_price.request,0);
  }
  assert.equal(rt.commands.filter(c=>c.command==='reserve' && c.data.usd===0).length,1);
  assert.equal(rt.commands.filter(c=>c.command==='recheck').length,4);
  assert.equal(rt.commands.at(-1).data.usedModel,alternates[2]);
  assert.equal(rt.commands.at(-1).data.usd,0);
  assert.equal(rt.commands.at(-1).data.ok,true);
});

test('AI1.1 skips withdrawn models, enforces shared quota and never switches to paid or a random model',async()=>{
  for (const opts of [{ids:routeIds.slice(1)},{paid:primary}]) {
    const rt = gateway(opts);
    assert.equal((await rt.send(generate)).usedModel,alternates[0]);
    assert.equal(attempts(rt).length,1);
  }
  for (const opts of [{remaining:0},{ids:['unlisted/example:free']},{reservation:{backups:[]}},{outage:true}]) {
    const rt = gateway(opts);
    assert.ok((await rt.send(generate)).error);
    assert.equal(attempts(rt).length,0);
    assert.equal(rt.commands.at(-1).data.ok,false);
  }
  for (const opts of [{remaining:1},{block:(name,cmds)=>name==='recheck'&&cmds.filter(c=>c.command===name).length>1}]) {
    const rt = gateway({...opts,respond:()=>Response.json({},{status:503})});
    assert.ok((await rt.send(generate)).error);
    assert.equal(attempts(rt).length,1);
    assert.equal(rt.commands.at(-1).command,'finish');
    assert.equal(rt.commands.at(-1).data.ok,false);
  }
  const revoked = gateway({deny:'finish'});
  assert.ok((await revoked.send(generate)).error);
  assert.equal(attempts(revoked).length,1);
});
