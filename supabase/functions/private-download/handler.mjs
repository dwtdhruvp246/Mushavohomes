// The browser receives an attachment, never a Storage URL or a server credential.
const limits = new Map([
  ['lease-documents', 20], ['tenant-documents', 10], ['payment-proofs', 10],
  ['maintenance-photos', 10], ['inspection-files', 50]
]);
const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info, cache-control, x-region',
  'Cache-Control': 'private, no-store, max-age=0',
  'CDN-Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff'
};
const fail = status => Response.json({ error: 'File unavailable' }, { status, headers });

async function input(request) {
  if (!request.body || !/^application\/json(?:;|$)/i.test(request.headers.get('content-type') || '')) return;
  const bytes = new Uint8Array(4096);
  let n = 0;
  for await (const chunk of request.body) {
    if (n + chunk.length > bytes.length) return;
    bytes.set(chunk, n);
    n += chunk.length;
  }
  const body = JSON.parse(new TextDecoder().decode(bytes.subarray(0,n)));
  if (!body || Object.keys(body).length !== 2 || !limits.has(body.bucket) || typeof body.path !== 'string') return;
  // Match the registered keys, including legacy spaces. No URL, path traversal,
  // query, encoded separator or caller-supplied object version is accepted.
  if (!/^[0-9a-f-]+\/[0-9a-f-]+\/[a-zA-Z0-9_. -]+$/.test(body.path) ||
      /\/[.]{1,2}$/.test(body.path) || /[\r\n]/.test(body.path)) return;
  return body;
}

export function makeHandler(env, http = fetch) {
  return async request => {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers });
    if (request.method !== 'POST') return fail(405);
    const authorization = request.headers.get('authorization');
    if (!/^Bearer [^\s,]+$/i.test(authorization || '')) return fail(401);
    const file = await input(request).catch(() => null);
    if (!file) return fail(400);
    const { bucket, path } = file;
    const base = env('SUPABASE_URL');
    const apiKey = env('SUPABASE_ANON_KEY');
    const serverKey = env('SUPABASE_SERVICE_ROLE_KEY');
    if (!base || !apiKey || !serverKey) return fail(503);

    // PostgREST verifies the caller token. The RPC checks the current Auth
    // session, role, relationship and exact registered object on every POST.
    const options = { signal: request.signal, redirect: 'error', cache: 'no-store' };
    const check = async () => {
      const response = await http(new URL('/rest/v1/rpc/can_download_private_file', base), {
        ...options, method: 'POST',
        headers: { authorization, apikey: apiKey, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_bucket: bucket, p_key: path })
      });
      if (response.status === 401) return 401;
      if (response.status !== 200) return response.status === 403 ? 403 : 503;
      return (await response.json()) === true ? 200 : 403;
    };
    let object;
    try {
      const allowed = await check();
      if (allowed !== 200) return fail(allowed);
      const key = path.split('/').map(encodeURIComponent).join('/');
      const url = new URL('/storage/v1/object/authenticated/' + bucket + '/' + key, base);
      url.searchParams.set('cacheNonce', crypto.randomUUID());
      object = await http(url, {
        ...options, headers: { apikey: serverKey, authorization: 'Bearer ' + serverKey }
      });
      if (object.status !== 200 || !object.body) {
        await object.body?.cancel();
        return fail(404);
      }
      const max = limits.get(bucket) * 1024 * 1024;
      if (Number(object.headers.get('content-length')) > max) {
        await object.body.cancel();
        return fail(413);
      }
      const stillAllowed = await check();
      if (stillAllowed !== 200) {
        await object.body.cancel();
        return fail(stillAllowed);
      }
      let size = 0;
      const bounded = new TransformStream({
        transform(bytes, controller) {
          size += bytes.byteLength;
          if (size > max) return controller.error(new Error('File too large'));
          controller.enqueue(bytes);
        }
      });
      return new Response(object.body.pipeThrough(bounded), {
        headers: { ...headers, 'Content-Type': 'application/octet-stream', 'Content-Disposition': 'attachment' }
      });
    } catch {
      if (object?.body && !object.body.locked) await object.body.cancel().catch(() => {});
      return fail(503);
    }
  };
}
