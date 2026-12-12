import { strict as assert } from "node:assert";
import { createECDH, randomBytes } from "node:crypto";
// @ts-types="web-push-types"
import webpush from "web-push";
import { makeHandler } from "./sender.ts";

const id = crypto.randomUUID(), owner = crypto.randomUUID();
const vapid = webpush.generateVAPIDKeys();
const deviceKey = createECDH("prime256v1");
const device = {
  id: crypto.randomUUID(),
  user_id: owner,
  updated_at: new Date().toISOString(),
  endpoint: "https://fcm.googleapis.com/fcm/send/test",
  p256dh_key: deviceKey.generateKeys().toString("base64url"),
  auth_key: randomBytes(16).toString("base64url"),
};
const env: Record<string, string> = {
  SUPABASE_SERVICE_ROLE_KEY: "test-only",
  SUPABASE_URL: "https://db.example.invalid",
  VAPID_SUBJECT: "mailto:test@example.invalid",
  VAPID_PUBLIC_KEY: vapid.publicKey,
  VAPID_PRIVATE_KEY: vapid.privateKey,
};
function fixture(status = 201, rows = [device], exists = true) {
  const calls: { url: URL; init?: RequestInit }[] = [];
  const handle = makeHandler((k) => env[k], (url, init) => {
    const target = new URL(String(url));
    calls.push({ url: target, init });
    if (target.hostname !== "db.example.invalid") {
      return Promise.resolve(new Response(null, { status }));
    }
    assert.equal(new Headers(init?.headers).get("apikey"), "test-only");
    if (init?.method === "DELETE") {
      return Promise.resolve(new Response(null, { status: 204 }));
    }
    if (target.pathname.endsWith("/notifications")) {
      assert.equal(target.searchParams.get("id"), "eq." + id);
      return Promise.resolve(
        Response.json(exists ? [{ profile_id: owner }] : []),
      );
    }
    assert.equal(target.searchParams.get("user_id"), "eq." + owner);
    return Promise.resolve(Response.json(rows));
  });
  const call = (data: unknown = { notification_id: id }, token = "test-only") =>
    handle(
      new Request("https://example.invalid/send", {
        method: "POST",
        headers: { Authorization: "Bearer " + token },
        body: JSON.stringify(data),
      }),
    );
  return { calls, call };
}
Deno.test("rejects untrusted callers and caller-supplied recipients before database access", async () => {
  const f = fixture();
  assert.equal((await f.call(undefined, "anon")).status, 401);
  assert.equal(
    (await f.call({ notification_id: id, user_id: owner })).status,
    400,
  );
  assert.equal(
    (await f.call({ notification_id: id, url: "https://example.invalid" }))
      .status,
    400,
  );
  assert.equal(f.calls.length, 0);
});
Deno.test("missing notification and empty device list make no provider requests", async () => {
  const missing = fixture(201, [], false);
  assert.equal((await missing.call()).status, 404);
  assert.equal(missing.calls.length, 1);
  const empty = fixture(201, []);
  assert.deepEqual(await (await empty.call()).json(), {
    accepted: 0,
    expired: 0,
    failed: 0,
    skipped: 0,
    next_after: null,
  });
});
Deno.test("builds an encrypted and signed request without forwarding database credentials", async () => {
  const f = fixture();
  assert.equal((await (await f.call()).json()).accepted, 1);
  const options = f.calls[2].init!;
  const h = new Headers(options.headers);
  assert.equal(h.get("content-encoding"), "aes128gcm");
  assert.match(h.get("authorization")!, /^vapid /i);
  assert.equal(h.has("apikey"), false);
  assert.equal(options.redirect, "error");
  assert.ok(options.body instanceof Uint8Array && options.body.length > 100);
  assert.ok(
    !new TextDecoder().decode(options.body as Uint8Array<ArrayBuffer>).includes(
      "Mushavo Homes",
    ),
  );
});
Deno.test("removes expired registrations, retains subscriptions on transient failures", async () => {
  for (const status of [404, 410, 403, 429, 503]) {
    const f = fixture(status), counts = await (await f.call()).json();
    if (status === 404 || status === 410) {
      assert.equal(counts.expired, 1);
      const cleanup = f.calls[3];
      assert.equal(cleanup.init?.method, "DELETE");
      for (const field of ["id", "user_id", "updated_at"] as const) {
        assert.equal(
          cleanup.url.searchParams.get(field),
          "eq." + device[field],
        );
      }
    } else {
      assert.equal(counts.failed, 1);
      assert.equal(f.calls.length, 3);
    }
  }
});
Deno.test("ignores unknown providers and nonmatching owners", async () => {
  const f = fixture(201, [{
    ...device,
    endpoint: "https://example.invalid/test",
  }, { ...device, user_id: crypto.randomUUID() }]);
  assert.equal((await (await f.call()).json()).skipped, 2);
  assert.equal(f.calls.length, 2);
});
Deno.test("limits each invocation and returns continuation cursor", async () => {
  const devices = Array.from(
    { length: 11 },
    () => ({ ...device, id: crypto.randomUUID() }),
  );
  const f = fixture(201, devices);
  const counts = await (await f.call({ notification_id: id, after: id }))
    .json();
  assert.equal(counts.accepted, 10);
  assert.equal(counts.next_after, devices[9].id);
  assert.equal(f.calls[1].url.searchParams.get("id"), "gt." + id);
});

Deno.test("Intentional release gate verification", () => {
  throw new Error("Deliberate failure for release protection verification only");
});
