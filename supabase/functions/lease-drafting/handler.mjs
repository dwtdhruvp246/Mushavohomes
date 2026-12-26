import {isFreeModel, listModels, quota, attempt} from './openrouter.mjs';

// Direct integrations remain separate from the free OpenRouter path.
// Published standard USD per million input and output tokens. See docs/FEATURES.md.
const catalogue = [
  {id:'openai', name:'OpenAI', rates:{'gpt-5.4-mini':[0.75,4.5], 'gpt-5.4-nano':[0.2,1.25]}},
  {id:'anthropic', name:'Anthropic Claude', rates:{'claude-haiku-4-5':[1,5], 'claude-sonnet-4-6':[3,15]}},
  {id:'gemini', name:'Google Gemini', rates:{'gemini-3.1-flash-lite':[0.25,1.5], 'gemini-3.5-flash-lite':[0.3,2.5]}}
];
const providers = catalogue.map(({id,name,rates}) => ({id,name,models:Object.keys(rates)}));
const providerFor = (id,model) => catalogue.find(p => p.id === id && typeof model === 'string' && Object.hasOwn(p.rates,model));
const uuid = x => typeof x === 'string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(x);
const choices = {
  agreementType:['','fixed_term','month_to_month','commercial','custom'],
  pets:['','not_allowed','allowed_with_approval','allowed'], smoking:['','not_allowed','outdoor_only','allowed'],
  furnishing:['','unfurnished','partly_furnished','fully_furnished'], parking:['','not_included','one_space','as_agreed'],
  includeInspection:[true,false], includeDepositDeductions:[true,false], includeAccessNotice:[true,false],
  includeSubletting:[true,false], includeNoiseRules:[true,false]
};
const validChoices = v => v && Object.keys(v).length === Object.keys(choices).length &&
  Object.entries(choices).every(([k,options]) => options.includes(v[k]));
const validSave = b => typeof b.enabled === 'boolean' &&
  [b.freeLimit,b.paidLimit,b.managerLimit].every(n => Number.isInteger(n) && n >= 0 && n <= 100) &&
  Number.isFinite(b.budgetUsd) && b.budgetUsd >= 0 && b.budgetUsd <= 10000 &&
  Number(b.budgetUsd.toFixed(2)) === b.budgetUsd && (b.provider==='openrouter' ? b.budgetUsd===0 : !b.enabled || b.budgetUsd>0);
const invalid = {error:'Check the selected options and try again.'};
const unavailable = {error:'Lease drafting is unavailable. Please try again.'};
const failedTest = {error:'Could not verify this key and model. Saved settings are unchanged.'};
const maxOutput = 3000;
const price = ([input,output],a,b) => Math.ceil((input*a + output*b)*100)/100000000;
const cost = (rates,a,b) => Number.isSafeInteger(a) && a > 0 && Number.isSafeInteger(b) && b >= 0
  ? price(rates,a,b) : null;

function instructions(country,terms) {
  return [
    'Write plain English lease clauses for discussion and local professional review, up to 1000 words.',
    'Return numbered clauses only. Refer to Landlord, Tenant, Premises and the attached schedule for dates, amounts and special terms.',
    'Reflect only the selected terms. For blanks, custom terms or missing facts use [To confirm]. Never invent figures, names, laws, obligations or approvals.',
    'Cover occupation, rent, care and repairs, handover and ending the tenancy. Include optional topics only when true.',
    'Do not claim enforceability, provide legal advice, cite law, or include signatures, markup, links or references to these instructions.',
    'Property country: ' + country, 'Selected terms: ' + JSON.stringify(terms)
  ].join('\n');
}

// Testing requests model metadata only. Never forward a credential across a redirect.
async function upstream(send,provider,model,key,prompt) {
  const headers = {'content-type':'application/json'};
  let url, body;
  if (provider === 'openai') {
    headers.authorization = 'Bearer ' + key;
    url = 'https://api.openai.com/v1/' + (prompt ? 'responses' : 'models/'+model);
    body = {model,store:false,input:prompt,max_output_tokens:maxOutput};
  } else if (provider === 'anthropic') {
    headers['x-api-key'] = key;
    headers['anthropic-version'] = '2023-06-01';
    url = 'https://api.anthropic.com/v1/' + (prompt ? 'messages' : 'models/'+model);
    body = {model,messages:[{role:'user',content:prompt}],max_tokens:maxOutput};
  } else if (provider === 'gemini') {
    headers['x-goog-api-key'] = key;
    url = 'https://generativelanguage.googleapis.com/v1beta/models/'+model+(prompt ? ':generateContent' : '');
    body = {contents:[{role:'user',parts:[{text:prompt}]}],generationConfig:{maxOutputTokens:maxOutput}};
  } else throw new Error();
  const res = await send(url,{headers,method:prompt?'POST':'GET',body:prompt?JSON.stringify(body):undefined,
    signal:AbortSignal.timeout(prompt?45000:9000),redirect:'error'});
  if (!res.ok) throw new Error();
  const data = await res.json();
  if (!prompt) return provider === 'gemini' ? data.name === 'models/'+model : Boolean(data.id);
  const rates = providerFor(provider,model).rates[model];
  let parts, usd;
  if (provider === 'openai') {
    usd = cost(rates,data.usage?.input_tokens,data.usage?.output_tokens);
    if (data.status==='completed') parts = data.output?.flatMap(m => m.content || []).filter(p => p.type==='output_text');
  } else if (provider === 'anthropic') {
    usd = cost(rates,data.usage?.input_tokens,data.usage?.output_tokens);
    if (data.stop_reason==='end_turn') parts = data.content?.filter(p => p.type==='text');
  } else {
    const usage = data.usageMetadata;
    usd = cost(rates,usage?.promptTokenCount,usage?.totalTokenCount-usage?.promptTokenCount);
    const answer = data.candidates?.[0];
    if (answer?.finishReason==='STOP') parts = answer.content?.parts?.filter(p => !p.thought);
  }
  const text = parts?.map(part => part.text).join('\n').trim();
  return {usd,draft:text && text.length<=20000 && !text.includes(key) ? text : null};
}

const noModels = {error:'No eligible free model is available. Refresh models and try again.'};
const noQuota = {error:'OpenRouter has no free requests left today.'};
const routerUnavailable = {error:'OpenRouter is unavailable. Refresh models and try again.'};
const freeRoute = (model,backups) => Array.isArray(backups) && backups.length<=3 &&
  [model,...backups].every(isFreeModel) && new Set([model,...backups]).size===1+backups.length;
const sameList = (a,b) => Array.isArray(a) && Array.isArray(b) && a.length===b.length && a.every((m,i)=>m===b[i]);

async function discover(send,key) {
  // Model names and numeric free quota only. Never expose account/key metadata.
  const [routerModels,usage] = await Promise.all([listModels(send,key),key?quota(send,key):null]);
  return {routerModels,quota:usage};
}

async function sampleModel(call,send,model,key) {
  let sample, problem = routerUnavailable;
  try {
    const details = await discover(send,key);
    if (!details.routerModels.some(m=>m.id===model)) problem = noModels;
    else if (details.quota?.remaining===0) problem = noQuota;
    else {
      // Fixed synthetic example. Do not accept prompt text or any lease identifiers.
      const example = instructions('Zimbabwe',{
        agreementType:'fixed_term',pets:'allowed_with_approval',smoking:'not_allowed',parking:'one_space',
        furnishing:'unfurnished',includeInspection:true,includeDepositDeductions:true,
        includeAccessNotice:true,includeSubletting:false,includeNoiseRules:false
      })+'\nFictional training example only. Return two short clauses in under 150 words.';
      sample = (await attempt(send,key,model,example,AbortSignal.timeout(35000))).draft;
    }
  } catch { /* Do not echo provider errors, prompts or key details. */ }
  await call('record',{provider:'openrouter',model,sample:true,ok:Boolean(sample)});
  return sample ? {sample,quota:await quota(send,key).catch(()=>null)} : problem;
}

async function manage(b,call,send) {
  const {action,provider,model,version,backups=[]} = b;
  const router = provider==='openrouter';
  let details = {routerModels:[],quota:null};
  if (['save','remove'].includes(action) && !Number.isSafeInteger(version)) return invalid;
  if (action==='remove') {
    await call('remove',{version});
  } else if (action!=='admin') {
    if ((action==='refresh'||action==='sample') && !router) return invalid;
    if (action!=='refresh' && !(router ? freeRoute(model,backups) :
        providerFor(provider,model) && sameList(backups,[]))) return invalid;
    if (action==='save' && !validSave(b)) return invalid;
    const candidate = b.key ?? '';
    if (typeof candidate!=='string' || (candidate && !/^[!-~]{8,1024}$/.test(candidate))) return invalid;
    // Refuse a pasted OpenRouter credential at a direct endpoint and vice versa.
    if (candidate && candidate.startsWith('sk-or-')!==router) return failedTest;
    const current = await call('check',{provider,model,candidate:Boolean(candidate),version:action==='save'?version:undefined});
    const key = candidate || current.key;
    if (action==='refresh') {
      try { return await discover(send,key); } catch { return routerUnavailable; }
    }
    if (!key) return {error:'Enter a key for the selected provider.'};
    if (action==='sample') return sampleModel(call,send,model,key);
    // Keep deactivation independent of any model, catalogue or provider outage.
    if (action==='test' || candidate || current.model!==model || (b.enabled && !current.enabled)
        || (router && !sameList(backups,current.backups))) {
      let ok = false;
      try {
        if (router) {
          details = await discover(send,key);
          const eligible = new Set(details.routerModels.map(item=>item.id));
          ok = [model,...backups].every(id=>eligible.has(id));
        } else ok = await upstream(send,provider,model,key);
      } catch { /* fail closed */ }
      await call('record',{provider,model,ok});
      if (!ok) return failedTest;
    }
    if (action==='save') {
      const {freeLimit,paidLimit,managerLimit,budgetUsd,enabled} = b;
      await call('save',{provider,model,version,freeLimit,paidLimit,managerLimit,budgetUsd,enabled,key:candidate,backups});
    }
  }
  const {version:v,provider:p,model:m,enabled,configured,freeLimit,paidLimit,managerLimit,budgetUsd,
    usedUsd,requests,failures,history,backups:saved=[]} = await call('admin',{});
  // Initial discovery is public metadata only, after the Super Admin gate.
  if (action==='admin' && (!configured || p==='openrouter')) {
    try { details = await discover(send); } catch { /* always retain access to Off / Remove */ }
  }
  const routerOption = {id:'openrouter',name:'OpenRouter',models:details.routerModels.map(item=>item.id)};
  return {providers:[routerOption,...providers],version:v,enabled,configured,freeLimit,paidLimit,managerLimit,
    usedUsd,requests,failures,history,...details,...(configured
      ? {provider:p,model:m,backups:saved,budgetUsd}
      : {provider:'openrouter',model:'',backups:[],budgetUsd:0})};
}

// The reviewed route is read exclusively from the database. A fallback may
// consume another provider request but cannot reserve another user draft.
async function routeDraft(call,send,request,reservation,prompt) {
  const {model,backups,key} = reservation;
  const {routerModels,quota:usage} = await discover(send,key);
  if (usage?.remaining===0) return noQuota;
  const eligible = new Set(routerModels.map(m=>m.id));
  const available = [model,...backups].filter(m=>eligible.has(m));
  if (!available.length) return noModels;
  const deadline = Date.now()+52000;
  for (let i=0; i<available.length; i++) {
    if (usage && i>=usage.remaining) return noQuota;
    await call('recheck',request);
    const left = deadline-Date.now();
    if (left<1500) break;
    const timeout = Math.min(left,i===available.length-1 ? 45000 : 22000);
    const usedModel = available[i];
    const result = await attempt(send,key,usedModel,prompt,AbortSignal.timeout(timeout));
    if (result.draft) return {usedModel,draft:result.draft};
    if (!result.retryable) break;
  }
  return routerUnavailable;
}

async function draft(b,call,send) {
  const {action,leaseId,requestId,token,version,terms} = b;
  if (!uuid(leaseId) || (action==='generate' && (!uuid(requestId) || !validChoices(terms) ||
      !Number.isSafeInteger(version) || typeof token!=='string' || !/^[0-9a-f]{64}$/.test(token)))) return invalid;
  const info = await call('preview',{leaseId});
  const {provider,model,country,canSeeFinance,canSeeTenant,currency} = info;
  const router = provider==='openrouter';
  const source = router && freeRoute(model,info.backups) ? {name:'OpenRouter'} : providerFor(provider,model);
  if (!source || typeof country!=='string' || !/^[\p{L}\p{M} .,’'()&-]{1,90}$/u.test(country)) return unavailable;
  if (action==='preview') return {provider:source.name,model,country,canSeeFinance,canSeeTenant,currency,...(router?{backups:info.backups}:{}),version:info.version,token:info.token};
  if (version!==info.version || token!==info.token) return {error:'Settings or lease details have changed. Refresh and try again.'};
  const prompt = instructions(country,terms);
  if (new TextEncoder().encode(prompt).length>2400) return invalid;
  const request = {leaseId,requestId,token,version};
  const reservation = await call('reserve',{...request,model,usd:router ? 0 : price(source.rates[model],4000,maxOutput)});
  let result;
  try {
    if (reservation.provider===provider && reservation.model===model && reservation.country===country && reservation.key) {
      if (!router) result = await upstream(send,provider,model,reservation.key,prompt);
      else if (sameList(reservation.backups,info.backups)) result = await routeDraft(call,send,request,reservation,prompt);
    }
  } catch { /* Keep the reservation when delivery or actual usage is uncertain. */ }
  if (router) {
    await call('finish',{...request,ok:Boolean(result?.draft),usedModel:result?.usedModel,usd:0});
    return result ?? routerUnavailable;
  }
  await call('finish',{...request,ok:Boolean(result?.draft),usd:result?.usd ?? null});
  return result?.draft ? {draft:result.draft} : unavailable;
}

const headers = {'access-control-allow-origin':'*','access-control-allow-methods':'POST, OPTIONS',
  'access-control-allow-headers':'authorization, apikey, content-type, x-client-info, cache-control, x-region',
  'cache-control':'no-store','content-type':'application/json'};
const reply = (data,status=200) => new Response(JSON.stringify(data),{headers,status});
class Rejected extends Error {}
export function makeHandler(env,send=fetch) {
  return async req => {
    if (req.method==='OPTIONS') return new Response(null,{headers,status:204});
    if (req.method!=='POST') return reply(invalid,405);
    try {
      const base = env('SUPABASE_URL');
      const apikey = env('SUPABASE_ANON_KEY') || JSON.parse(env('SUPABASE_PUBLISHABLE_KEYS') || '{}').default;
      const service = env('SUPABASE_SERVICE_ROLE_KEY');
      if (!base || !apikey || !service) return reply(unavailable,503);
      const authorization = req.headers.get('authorization');
      if (!/^Bearer [^\s,]+$/i.test(authorization || '')) return reply(invalid,401);
      const user = await send(base+'/auth/v1/user',{method:'GET',headers:{authorization,apikey},
        redirect:'error',signal:AbortSignal.timeout(8000)});
      if (!user.ok) return reply(invalid,401);
      // Decode only the exact bearer just verified by Auth. Never trust body claims.
      const payload = authorization.split('.')[1]?.replaceAll('-','+').replaceAll('_','/');
      const {sub,session_id,amr,role} = JSON.parse(atob(payload));
      if (role!=='authenticated' || !uuid(sub) || !uuid(session_id) || (await user.json()).id!==sub) return reply(invalid,401);
      if (Number(req.headers.get('content-length'))>8192) return reply(invalid,413);
      const raw = await req.text();
      if (raw.length>8192) return reply(invalid,413);
      const b = JSON.parse(raw);
      const call = async (p_command,p_data) => {
        const res = await send(base+'/rest/v1/rpc/ai1_lease_bridge',{method:'POST',headers:{
          authorization:'Bearer '+service,apikey:service,'content-type':'application/json'},
          body:JSON.stringify({p_command,p_data,p_identity:{sub,session_id,amr}}),redirect:'error',signal:AbortSignal.timeout(10000)});
        if (!res.ok) throw new Error();
        const data = await res.json();
        if (data.error) throw new Rejected(data.error);
        return data;
      };
      if (['admin','test','save','remove','refresh','sample'].includes(b.action)) return reply(await manage(b,call,send));
      if (['preview','generate'].includes(b.action)) return reply(await draft(b,call,send));
      return reply(invalid,400);
    } catch (err) {
      return reply(err instanceof Rejected ? {error:err.message} : unavailable);
    }
  };
}
