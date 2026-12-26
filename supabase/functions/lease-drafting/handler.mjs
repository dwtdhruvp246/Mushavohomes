// One trusted catalogue. No client-provided endpoints, prices or upstream headers.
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
  Number(b.budgetUsd.toFixed(2)) === b.budgetUsd && (!b.enabled || b.budgetUsd > 0);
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

async function manage(b,call,send) {
  const {action,provider,model,version} = b;
  if (['save','remove'].includes(action) && !Number.isSafeInteger(version)) return invalid;
  if (action === 'remove') {
    await call('remove',{version});
  } else if (action !== 'admin') {
    if (!providerFor(provider,model) || (action==='save' && !validSave(b))) return invalid;
    const candidate = b.key ?? '';
    if (typeof candidate!=='string' || (candidate && !/^[!-~]{8,1024}$/.test(candidate))) return invalid;
    const current = await call('check',{provider,model,candidate:Boolean(candidate),version:action==='save'?version:undefined});
    const key = candidate || current.key;
    if (!key) return {error:'Enter a key for the selected provider.'};
    // An outage must never prevent switching off the current configuration.
    if (action==='test' || candidate || current.model!==model || (b.enabled && !current.enabled)) {
      let ok = false;
      try { ok = await upstream(send,provider,model,key); } catch { /* fail closed */ }
      await call('record',{provider,model,ok});
      if (!ok) return failedTest;
    }
    if (action==='save') {
      const {freeLimit,paidLimit,managerLimit,budgetUsd,enabled} = b;
      await call('save',{provider,model,version,freeLimit,paidLimit,managerLimit,budgetUsd,enabled,key:candidate});
    }
  }
  const {version:v,provider:p,model:m,enabled,configured,freeLimit,paidLimit,managerLimit,budgetUsd,usedUsd,requests,failures,history} =
    await call('admin',{});
  return {providers,version:v,provider:p,model:m,enabled,configured,freeLimit,paidLimit,managerLimit,budgetUsd,usedUsd,requests,failures,history};
}

async function draft(b,call,send) {
  const {action,leaseId,requestId,token,version,terms} = b;
  if (!uuid(leaseId) || (action==='generate' && (!uuid(requestId) || !validChoices(terms) ||
      !Number.isSafeInteger(version) || typeof token!=='string' || !/^[0-9a-f]{64}$/.test(token)))) return invalid;
  const info = await call('preview',{leaseId});
  const {provider,model,country,canSeeFinance,canSeeTenant,currency} = info;
  const source = providerFor(provider,model);
  if (!source || typeof country!=='string' || !/^[\p{L}\p{M} .,’'()&-]{1,90}$/u.test(country)) return unavailable;
  if (action==='preview') return {provider:source.name,model,country,canSeeFinance,canSeeTenant,currency,version:info.version,token:info.token};
  if (version!==info.version || token!==info.token) return {error:'Settings or lease details have changed. Refresh and try again.'};
  const prompt = instructions(country,terms);
  if (new TextEncoder().encode(prompt).length>2400) return invalid;
  const request = {leaseId,requestId,token,version};
  const reservation = await call('reserve',{...request,model,usd:price(source.rates[model],4000,maxOutput)});
  let result;
  try {
    if (reservation.provider===provider && reservation.model===model && reservation.country===country && reservation.key) {
      result = await upstream(send,provider,model,reservation.key,prompt);
    }
  } catch { /* Keep the reservation when delivery or actual usage is uncertain. */ }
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
      if (['admin','test','save','remove'].includes(b.action)) return reply(await manage(b,call,send));
      if (['preview','generate'].includes(b.action)) return reply(await draft(b,call,send));
      return reply(invalid,400);
    } catch (err) {
      return reply(err instanceof Rejected ? {error:err.message} : unavailable);
    }
  };
}
