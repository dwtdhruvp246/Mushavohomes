// AI1.1. Only the Edge Function calls these fixed OpenRouter endpoints.
// The caller validates the account, confirmed lease options and fallback order.
const base = 'https://openrouter.ai/api/v1';
const chat = '/chat/completions';
const keyIsValid = key => typeof key === 'string' && /^[!-~]{8,1024}$/.test(key);

export function isFreeModel(id) {
  return typeof id === 'string' && id.length <= 160 && !id.startsWith('openrouter/') &&
    /^[a-z0-9][a-z0-9_-]{0,63}\/[a-z0-9][a-z0-9_.-]{0,127}:free$/.test(id);
}

// Don't round tiny fees down or coerce missing, negative or dynamic rates to zero.
const zero = n => n === 0 || (typeof n === 'string' && /^0(?:\.0+)?$/.test(n));
function eligible({id,pricing,architecture,endpoints}) {
  if (!isFreeModel(id) || !zero(pricing?.prompt) || !zero(pricing?.completion)) return false;
  if (endpoints !== undefined && !(Array.isArray(endpoints) && endpoints.includes('/api/v1'+chat))) return false;
  const {input_modalities:inputs,output_modalities:outputs} = architecture || {};
  if (!Array.isArray(inputs) || !inputs.includes('text') || !Array.isArray(outputs) || !outputs.includes('text')) return false;
  return Object.entries(pricing).every(([k,v]) => {
    if (k==='overrides') return Array.isArray(v) && !v.length;
    if (k==='discount') return Number.isFinite(v) && v>=0 && v<=1;
    return zero(v);
  });
}

async function metadata(send,path,key) {
  try {
    if (path!=='/models' && !keyIsValid(key)) throw new Error();
    const res = await send(base+path,{method:'GET',redirect:'error',signal:AbortSignal.timeout(9000),
      headers:key ? {authorization:'Bearer '+key} : {}});
    if (!res.ok || res.redirected) throw new Error();
    const response = await res.json();
    if (response.error || !response.data || typeof response.data!=='object') throw new Error();
    return response.data;
  } catch {
    throw new Error('Could not verify OpenRouter details.');
  }
}

export async function listModels(send,key) {
  const records = await metadata(send,key?'/models/user':'/models',key);
  if (!Array.isArray(records)) throw new Error('Could not read OpenRouter models.');
  const models = new Map();
  for (const record of records) {
    if (!record || !eligible(record)) continue;
    const {id,name} = record;
    if (key && id.includes(key)) continue;
    const label = typeof name==='string' && name.trim() && name.length<=160 &&
      !/[<>\p{Cc}\p{Cf}]/u.test(name) && !(key && name.includes(key)) ? name.trim() : id;
    models.set(id,{id,name:label});
  }
  return [...models.values()].sort((a,b) => a.id.localeCompare(b.id));
}

export async function quota(send,key) {
  const data = await metadata(send,'/key',key);
  if (Array.isArray(data) || data.is_management_key || data.is_provisioning_key || data.disabled ||
      (data.expires_at != null && !(Date.parse(data.expires_at)>Date.now()))) {
    throw new Error('Use an active OpenRouter inference key.');
  }
  // Never expose the label, owner, spending or other metadata alongside the counter.
  const {limit,used,remaining} = data.free_model_daily_requests || {};
  if (![limit,used,remaining].every(n => Number.isSafeInteger(n) && n>=0)) return null;
  return {limit,used,remaining:Math.min(remaining,Math.max(0,limit-used))};
}

function retryable(status,detail,headers) {
  if (detail?.limit_source || headers?.has('retry-after') || headers?.get('x-should-retry')==='false') return false;
  if (status===429) {
    // Account and guardrail limits apply across models. Only a named upstream
    // capacity problem can justify moving to another approved free model.
    return Boolean(detail?.provider_code || detail?.provider_name) &&
      !['x-ratelimit-limit','x-ratelimit-limit-requests','x-ratelimit-limit-tokens'].some(k=>headers?.has(k));
  }
  return status===404 || status===408 || (status>=500 && status<600);
}

// Exactly one named model per request. OpenRouter cannot silently choose our backup.
export async function attempt(send,key,model,prompt,signal) {
  const stop = {draft:null,retryable:false};
  if (!keyIsValid(key) || !isFreeModel(model) || typeof prompt!=='string' || !prompt.trim() ||
      prompt.includes(key) || signal?.aborted) return stop;
  const body = {
    model,stream:false,max_tokens:3000,messages:[{role:'user',content:prompt}],
    provider:{allow_fallbacks:false,data_collection:'deny',max_price:{prompt:0,completion:0,request:0}},
    // Disable optional defaults. Use a workspace without enforced plug-ins.
    plugins:['web','fusion','response-healing','file-parser','context-compression'].map(id=>({id,enabled:false}))
  };
  let res;
  try {
    res = await send(base+chat,{method:'POST',headers:{authorization:'Bearer '+key,'content-type':'application/json'},
      body:JSON.stringify(body),signal:signal || AbortSignal.timeout(45000),redirect:'error'});
  } catch (err) {
    return {draft:null,retryable:err?.name!=='AbortError'};
  }
  if (res.redirected) return stop;
  const data = await res.json().catch(()=>null);
  if (!res.ok || data?.error) {
    return {draft:null,retryable:retryable(res.ok ? data.error.code : res.status,data?.error?.metadata,res.headers)};
  }
  const answer = data?.choices?.[0];
  const text = answer?.message?.content;
  if (data?.model!==model || !zero(data.usage?.cost) || data.usage.is_byok || data.choices?.length!==1 ||
      answer?.error || answer?.finish_reason!=='stop' || answer.message?.role!=='assistant' ||
      answer.message.refusal || answer.message.tool_calls?.length || typeof text!=='string' ||
      text.length>20000 || !text.trim() || text.includes(key)) return stop;
  return {draft:text.trim(),retryable:false};
}
