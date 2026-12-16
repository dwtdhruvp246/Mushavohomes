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
const validRate = value => Number.isFinite(value) && value >= 1e-20 && value <= 1e20;
const claimId = /^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i;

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

function validSnapshot(snapshot) {
  const { asOf, rates } = snapshot || {};
  if (typeof asOf !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z$/.test(asOf) ||
      !Number.isFinite(Date.parse(asOf)) || new Date(asOf).toISOString().slice(0,19) !== asOf.slice(0,19) ||
      rates?.USD !== 1 || Object.keys(snapshot).length !== 2) return false;
  const entries = Object.entries(rates);
  return entries.length >= 2 && entries.length <= 256 &&
    entries.every(([code, value]) => currencyCode(code) && validRate(value));
}

function fresh(snapshot, time) {
  const updated = Date.parse(snapshot?.asOf);
  return updated > time - 48 * hour && updated <= time + 300000;
}

async function latest(http, key) {
  const result = await http(provider, {
    headers: {apikey:key}, redirect:'error', cache:'no-store', signal:AbortSignal.timeout(8000)
  });
  if (result.status !== 200) throw new Error('Rate service unavailable');
  const { meta, data } = await result.json();
  // The standard response can omit base_currency. The request explicitly fixes USD.
  if ((meta?.base_currency !== undefined && meta.base_currency !== 'USD') ||
      (data?.USD !== undefined && (data.USD?.code !== 'USD' || data.USD?.value !== 1))) {
    throw new Error('Invalid rate snapshot');
  }
  const rates = {USD:1};
  for (const [code, row] of Object.entries(data)) {
    if (currencyCode(code) && row?.code === code && validRate(row.value)) {
      rates[code] = row.value;
    }
  }
  return { rates, asOf:meta?.last_updated_at };
}

async function dailyRates(http, base, serviceKey, key, now) {
  // The database retains the reservation for a full day even if the provider
  // fails, this worker exits or saving the new snapshot fails.
  const rpc = async (name, body) => {
    const result = await http(new URL('/rest/v1/rpc/' + name, base), {
      method:'POST', redirect:'error', cache:'no-store', signal:AbortSignal.timeout(5000),
      headers:{authorization:'Bearer ' + serviceKey, apikey:serviceKey, 'Content-Type':'application/json'},
      body:JSON.stringify(body)
    });
    if (result.status !== 200) throw new Error('Rate cache unavailable');
    return result.json();
  };
  const started = now();
  const claim = await rpc('claim_daily_currency_rates', {});
  const {claim_id, snapshot} = claim || {};
  if (!claim || Object.keys(claim).length !== 2 || (snapshot !== null && !validSnapshot(snapshot))) return;
  if (claim_id === null) return snapshot;
  // Allow less than half of the database's 60-second safety margin. Never
  // use a late reply to begin a request near the next reservation period.
  const elapsed = now() - started;
  if (typeof claim_id !== 'string' || !claimId.test(claim_id) || !(elapsed >= 0 && elapsed < 30000)) return snapshot;
  try {
    const next = await latest(http, key);
    if (validSnapshot(next) && fresh(next, now()) &&
        await rpc('save_daily_currency_rates', {p_claim_id:claim_id, p_snapshot:next}) === true) return next;
  } catch {
    // The next refresh must wait until the database grants another claim.
  }
  return snapshot;
}

export function makeHandler(env, http = fetch, now = Date.now) {
  // Coalesce concurrent work in this isolate. The database is authoritative
  // across isolates, cold starts and accounts. Never cache the user's access.
  let pending;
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
      const serviceKey = env('SUPABASE_SERVICE_ROLE_KEY');
      if (!key?.trim() || !serviceKey?.trim()) return fail(503);
      pending ??= dailyRates(http, base, serviceKey, key, now).finally(() => { pending = null; });
      const cached = await pending;
      if (!fresh(cached, now())) return fail(503);
      const rates = {USD:1};
      for (const code of codes) {
        if (Object.hasOwn(cached.rates, code)) rates[code] = cached.rates[code];
      }
      return Response.json({base:'USD', asOf:cached.asOf, rates}, {headers});
    } catch {
      return fail(503);
    }
  };
}
