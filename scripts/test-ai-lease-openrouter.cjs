// AI1.1. No outbound network, real credentials, lease text or user accounts.
const { test, before } = require('node:test');
const assert = require('node:assert/strict');
let isFreeModel, listModels, quota, attempt;
before(async () => {
  ({isFreeModel,listModels,quota,attempt} = await import('../supabase/functions/lease-drafting/openrouter.mjs'));
});
const key = 'fictional-test-credential';
const prompt = 'Fictional country and predefined choices only';
const endpoint = 'https://openrouter.ai/api/v1';
const id = 'example/model-1.2:free';
const model = {
  id,name:'Example One',architecture:{input_modalities:['text','image'],output_modalities:['text']},
  pricing:{prompt:'0',completion:'0.00',request:'0',internal_reasoning:'0'},
  endpoints:['/api/v1/chat/completions','/api/v1/responses']
};
const account = {label:key,usage_daily:219,is_management_key:false,creator_user_id:'Internal test ID',
  free_model_daily_requests:{used:12,remaining:38,limit:50,unwanted:key}};
const answer = {finish_reason:'stop',message:{role:'assistant',content:'  Fictional clause.  ',reasoning:key}};
const completion = {model:id,usage:{cost:0,is_byok:false},choices:[answer]};
const stop = {draft:null,retryable:false};
const mock = (data,status=200,headers={}) => async ()=>Response.json(data,{status,headers});

test('AI1.1 catalogue accepts pinned free text models and returns only labels and IDs',async ()=>{
  const calls=[];
  const send=async (url,init)=>{
    calls.push({url,...init});
    return Response.json({data:[
      {...model,id:'sample/second:free',name:'<svg onload=alert(0)>'},
      {...model,id:'sample/first:free',name:key},
      {...model,description:key,pricing:{prompt:0,completion:0}},
      {...model,untrusted:key}
    ]});
  };
  const models=await listModels(send,key);
  assert.deepEqual(models,[{id,name:model.name},
    {id:'sample/first:free',name:'sample/first:free'},
    {id:'sample/second:free',name:'sample/second:free'}]);
  await listModels(send);
  assert.deepEqual(calls.map(c=>c.url),[endpoint+'/models/user',endpoint+'/models']);
  assert.equal(calls[0].headers.authorization,'Bearer '+key);
  assert.equal(calls[1].headers.authorization,undefined);
  for (const call of calls) {
    assert.equal(call.method,'GET');
    assert.equal(call.redirect,'error');
    assert.ok(call.signal instanceof AbortSignal);
    assert.equal(call.body,undefined);
  }
});

test('AI1.1 rejects dynamic routers, paid suffixes, aliases and malformed names before any generation',async ()=>{
  const bad=['openrouter/free','openrouter/auto:free','openrouter/fusion:free','~example/gpt:free',
    'example/model:free:online','example/model:online:free','example/model','example/model:FREE',
    'example/model:free\n','example/model:free?user=alice','example/../model:free',
    'x'.repeat(55)+'/'+'y'.repeat(110)+':free',null,{},[id]];
  assert.equal(isFreeModel(id),true);
  let calls=0;
  const send=async ()=>{calls++;return Response.json(completion);};
  for (const name of bad) {
    assert.equal(isFreeModel(name),false);
    assert.deepEqual(await attempt(send,key,name,prompt),stop);
  }
  assert.deepEqual(await attempt(send,'',id,prompt),stop);
  assert.deepEqual(await attempt(send,key,id,prompt+key),stop);
  assert.deepEqual(await attempt(send,key,id,prompt,AbortSignal.abort()),stop);
  assert.equal(calls,0);
});

test('AI1.1 catalogue excludes non-chat, non-text, missing, conditional, dynamic and nonzero rates',async ()=>{
  const records=[
    {endpoints:['/api/v1/embeddings']},{architecture:{input_modalities:['image'],output_modalities:['text']}},
    {architecture:{input_modalities:['text'],output_modalities:['audio']}},{architecture:null},
    {id:'example/paid'},{id:'openrouter/auto:free'},{pricing:{prompt:0}},{pricing:null},
    ...[{prompt:'-1'},{completion:'.00005'},{request:'0.01'},{prompt:'1e-999'},{request:false},
      {internal_reasoning:'1'},{input_cache_read:'1'},{unknown_charge:'1'},
      {overrides:[{completion:'1'}]}].map(extra=>({pricing:{...model.pricing,...extra}}))
  ];
  assert.deepEqual(await listModels(mock({data:records.map(r=>({...model,...r}))})),[]);
});

test('AI1.1 checks a standard key and returns only the real free request counter',async ()=>{
  const calls=[];
  const usage=await quota(async (url,init)=>{
    calls.push({url,...init});
    return Response.json({data:account});
  },key);
  assert.deepEqual(usage,{used:12,remaining:38,limit:50});
  assert.equal(calls[0].url,endpoint+'/key');
  assert.equal(calls[0].headers.authorization,'Bearer '+key);
  assert.equal(calls[0].redirect,'error');
  const counter=free_model_daily_requests=>quota(mock({data:{...account,free_model_daily_requests}}),key);
  assert.equal(await counter(undefined),null);
  assert.equal(await counter({used:'3',remaining:47,limit:50}),null);
  assert.deepEqual(await counter({used:51,limit:50,remaining:0}),{limit:50,used:51,remaining:0});
  for (const extra of [{is_management_key:true},{is_provisioning_key:true},{disabled:true},{expires_at:'2020-01-01'}]) {
    await assert.rejects(quota(mock({data:{...account,...extra}}),key));
  }
});

test('AI1.1 failed key and model checks never echo private details',async ()=>{
  for (const response of [mock({error:{message:key}},401),mock({data:null}),mock({error:{message:key}}),
    async ()=>{throw new Error(key);},async ()=>new Response('Malformed '+key)]) {
    for (const fn of [quota,listModels]) {
      await assert.rejects(fn(response,key),err=>!err.message.includes(key));
    }
  }
});

test('AI1.1 each draft sends one pinned free model with price caps and privacy restrictions',async ()=>{
  const calls=[];
  const signal=AbortSignal.timeout(1000);
  const result=await attempt(async (url,init)=>{
    calls.push({url,...init});
    return Response.json(completion);
  },key,id,prompt,signal);
  assert.deepEqual(result,{draft:'Fictional clause.',retryable:false});
  assert.equal(calls.length,1);
  const request=calls[0];
  assert.equal(request.url,endpoint+'/chat/completions');
  assert.equal(request.method,'POST');
  assert.equal(request.signal,signal);
  assert.equal(request.redirect,'error');
  assert.equal(request.headers.authorization,'Bearer '+key);
  assert.ok(!request.body.includes(key));
  const b=JSON.parse(request.body);
  assert.equal(b.model,id);
  assert.equal(b.stream,false);
  assert.equal(b.max_tokens,3000);
  assert.deepEqual(b.messages,[{role:'user',content:prompt}]);
  assert.deepEqual(b.provider,{allow_fallbacks:false,data_collection:'deny',max_price:{prompt:0,completion:0,request:0}});
  assert.ok(b.plugins.every(p=>p.enabled===false));
  for (const plugin of ['web','fusion']) assert.ok(b.plugins.some(p=>p.id===plugin));
  for (const option of ['models','tools','route','user','session_id']) assert.equal(b[option],undefined);
});

test('AI1.1 discards substitutions, billing surprises, incomplete or untrusted model output',async ()=>{
  const text=content=>({choices:[{...answer,message:{role:'assistant',content}}]});
  for (const overrides of [
    {model:'example/another:free'},{model:'example/paid'},{usage:{cost:0.01}},{usage:{cost:0,is_byok:true}},
    {usage:{}},{choices:[]},{choices:[answer,answer]},{choices:[{...answer,finish_reason:'length'}]},
    {choices:[{...answer,finish_reason:'content_filter'}]},{choices:[{...answer,error:{message:key}}]},
    {choices:[{...answer,message:{...answer.message,tool_calls:[{}]}}]},
    text(' '),text('a'.repeat(20001)),text(key),text({content:'ambiguous'})
  ]) assert.deepEqual(await attempt(mock({...completion,...overrides}),key,id,prompt),stop);
  assert.deepEqual(await attempt(async ()=>new Response('Bad '+key),key,id,prompt),stop);
});

test('AI1.1 distinguishes service capacity from account limits, safety and credit errors',async ()=>{
  const unavailable={draft:null,retryable:true};
  for (const status of [404,408,502,503,504]) {
    assert.deepEqual(await attempt(mock({error:{message:key}},status),key,id,prompt),unavailable);
  }
  for (const status of [302,400,401,402,403,429]) {
    assert.deepEqual(await attempt(mock({error:{message:key}},status),key,id,prompt),stop);
  }
  const rate=(metadata,headers)=>attempt(mock({error:{code:429,metadata}},429,headers),key,id,prompt);
  assert.deepEqual(await rate({provider_name:'Sample'}),unavailable);
  assert.deepEqual(await rate({provider_code:429}),unavailable);
  assert.deepEqual(await rate({provider_name:'Sample',limit_source:'openrouter_guardrail_rate_limit'}),stop);
  assert.deepEqual(await rate({provider_code:429},{'X-RateLimit-Limit':'50'}),stop);
  assert.deepEqual(await rate({provider_code:429},{'Retry-After':'90'}),stop);
  assert.deepEqual(await attempt(async ()=>{throw new DOMException(key,'TimeoutError');},key,id,prompt),unavailable);
});
