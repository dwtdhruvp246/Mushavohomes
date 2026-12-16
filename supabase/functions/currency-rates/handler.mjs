// Rates are for display estimates only. No amounts, account details or user
// credentials leave Mushavo for the exchange-rate provider.
const provider = 'https://api.currencyapi.com/v3/latest?base_currency=USD&type=fiat';
const hour = 3600000;
const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info, cache-control, x-region',
  'Cache-Control': 'private, no-store, max-age=0',
  'CDN-Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff'
};
const fail = status => Response.json({error:'Rates unavailable'}, {status, headers});
const currencyCode = code => typeof code === 'string' && /^[A-Z]{3}$/.test(code);

async function requestedCodes(request) {
  if (!request.body || !/^application\/json(?:;|$)/i.test(request.headers.get('content-type') || '')) return;
  const bytes = new Uint8Array(2048);
  let size = 0;
  for await (const chunk of request.body) {
    if (size + chunk.length > bytes.length) return;
    bytes.set(chunk, size);
    size += chunk.length;
  }
  const body = JSON.parse(new TextDecoder().decode(bytes.subarray(0, size)));
  if (!Array.isArray(body?.currencies) || Object.keys(body).length !== 1) return;
  const { currencies } = body;
  if (currencies.length && currencies.length <= 200 && currencies.every(currencyCode)) return currencies;
}

async function latest(http, key, now) {
  const result = await http(provider, {
    headers: {apikey:key}, redirect:'error', cache:'no-store', signal:AbortSignal.timeout(8000)
  });
  if (result.status !== 200) throw new Error('Rate service unavailable');
  const { meta, data } = await result.json();
  const timestamp = meta?.last_updated_at;
  const updated = Date.parse(timestamp);
  const time = now();
  // Allow daily feeds and a small clock difference. Never extend the maximum
  // age of a quote just because a new request returned an old snapshot.
  // The standard response can omit base_currency. The request explicitly fixes USD.
  if ((meta?.base_currency !== undefined && meta.base_currency !== 'USD') || typeof timestamp !== 'string' ||
      !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z$/.test(timestamp) ||
      !Number.isFinite(updated) || updated <= time - 48 * hour || updated > time + 300000 ||
      (data?.USD !== undefined && (data.USD?.code !== 'USD' || data.USD?.value !== 1))) {
    throw new Error('Invalid rate snapshot');
  }
  const rates = new Map();
  for (const [code, row] of Object.entries(data)) {
    if (currencyCode(code) && row?.code === code && Number.isFinite(row.value) && row.value > 0) {
      rates.set(code, row.value);
    }
  }
  rates.delete('USD');
  if (!rates.size) throw new Error('No rates');
  return { rates, asOf:new Date(updated).toISOString(), expires:Math.min(time + hour, updated + 48 * hour) };
}

export function makeHandler(env, http = fetch, now = Date.now) {
  // Only provider data is shared within this worker. Every caller, including
  // callers joining a pending refresh, must pass the current entitlement check.
  let cached, pending;
  return async request => {
    if (request.method === 'OPTIONS') return new Response(null, {status:204, headers});
    if (request.method !== 'POST') return fail(405);
    const authorization = request.headers.get('authorization');
    if (!/^Bearer [^\s,]+$/i.test(authorization || '')) return fail(401);
    const codes = await requestedCodes(request).catch(() => null);
    if (!codes) return fail(400);

    try {
      const base = env('SUPABASE_URL');
      const apikey = env('SUPABASE_ANON_KEY') || JSON.parse(env('SUPABASE_PUBLISHABLE_KEYS') || '{}').default;
      if (!base || !apikey) return fail(503);
      const access = await http(new URL('/rest/v1/rpc/can_use_currency_rates', base), {
        method:'POST', body:'{}', redirect:'error', cache:'no-store',
        headers:{authorization, apikey, 'Content-Type':'application/json'},
        signal:AbortSignal.timeout(5000)
      });
      if (access.status === 401 || access.status === 403) return fail(access.status);
      if (access.status !== 200) return fail(503);
      if (await access.json() !== true) return fail(403);

      const key = env('CURRENCYAPI_KEY');
      if (!key) return fail(503);
      if (!cached || cached.expires <= now()) {
        pending ??= latest(http, key, now).finally(() => { pending = null; });
        cached = await pending;
      }
      const rates = {USD:1};
      for (const code of codes) {
        if (cached.rates.has(code)) rates[code] = cached.rates.get(code);
      }
      return Response.json({base:'USD', asOf:cached.asOf, rates}, {headers});
    } catch {
      return fail(503);
    }
  };
}
