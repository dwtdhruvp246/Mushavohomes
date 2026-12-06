import { timingSafeEqual } from "node:crypto";
// @ts-types="web-push-types"
import webpush from "web-push";

type Device = {
  id: string;
  user_id: string;
  updated_at: string;
  endpoint: string;
  p256dh_key: string;
  auth_key: string;
};
type Env = (key: string) => string | undefined;
type Transport = typeof fetch;
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const PAGE = 10;
const reply = (status: number, value: unknown) =>
  Response.json(value, { status, headers: { "Cache-Control": "no-store" } });
const encoder = new TextEncoder();

function providerEndpoint(raw: string) {
  const url = new URL(raw);
  const host = url.hostname;
  return url.protocol === "https:" && !url.username && !url.password &&
    !url.port && !url.hash && url.pathname !== "/" &&
    (host === "fcm.googleapis.com" ||
      host === "updates.push.services.mozilla.com" ||
      host === "web.push.apple.com" || host.endsWith(".push.apple.com") ||
      host.endsWith(".notify.windows.com"));
}

// The service-role credential is supplied only by trusted server callers.
// Never accept arbitrary recipients, message text, endpoints or links from requests.
export function makeHandler(env: Env, http: Transport = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") {
      return reply(405, { error: "POST required" });
    }
    const key = env("SUPABASE_SERVICE_ROLE_KEY");
    if (!key) return reply(503, { error: "Sender not configured" });
    const expected = encoder.encode("Bearer " + key);
    const received = encoder.encode(request.headers.get("Authorization") || "");
    if (
      received.length !== expected.length ||
      !timingSafeEqual(received, expected)
    ) {
      return reply(401, { error: "Server authorization required" });
    }
    let input;
    try {
      input = await request.json();
    } catch {
      return reply(400, { error: "Invalid JSON" });
    }
    if (
      !input || typeof input.notification_id !== "string" ||
      !uuid.test(input.notification_id) ||
      (input.after !== undefined &&
        (typeof input.after !== "string" || !uuid.test(input.after))) ||
      Object.keys(input).some((k) => k !== "notification_id" && k !== "after")
    ) {
      return reply(400, {
        error: "Expected a notification_id and optional device cursor",
      });
    }
    const base = env("SUPABASE_URL");
    const subject = env("VAPID_SUBJECT"),
      publicKey = env("VAPID_PUBLIC_KEY"),
      privateKey = env("VAPID_PRIVATE_KEY");
    if (!base || !subject || !publicKey || !privateKey) {
      return reply(503, { error: "Sender not configured" });
    }
    async function db(
      table: string,
      query: Record<string, string>,
      method = "GET",
    ) {
      const url = new URL("/rest/v1/" + table, base);
      url.search = new URLSearchParams(query).toString();
      const res = await http(url, {
        method,
        redirect: "error",
        signal: AbortSignal.timeout(8000),
        headers: { apikey: key!, Authorization: "Bearer " + key },
      });
      if (!res.ok) throw new Error("Database request failed");
      return res;
    }
    try {
      const [notice] = await (await db("notifications", {
        select: "profile_id",
        id: "eq." + input.notification_id,
        limit: "1",
      })).json();
      if (!notice) return reply(404, { error: "Notification not found" });
      const owner = notice.profile_id;
      if (!uuid.test(owner)) throw new Error("Invalid stored recipient");
      const rows: Device[] = await (await db("push_subscriptions", {
        select: "id,user_id,updated_at,endpoint,p256dh_key,auth_key",
        user_id: "eq." + owner,
        order: "id.asc",
        limit: String(PAGE + 1),
        ...(input.after ? { id: "gt." + input.after } : {}),
      })).json();
      const payload = JSON.stringify({
        title: "Mushavo Homes",
        body: "You have a new notification.",
        notification_id: input.notification_id,
        url: "/client?source=pwa",
      });
      const devices = rows.slice(0, PAGE);
      const results = await Promise.all(devices.map(async (device) => {
        try {
          if (device.user_id !== owner || !providerEndpoint(device.endpoint)) {
            return "skipped";
          }
          const details = webpush.generateRequestDetails(
            {
              endpoint: device.endpoint,
              keys: { p256dh: device.p256dh_key, auth: device.auth_key },
            },
            payload,
            {
              TTL: 300,
              contentEncoding: "aes128gcm",
              topic: input.notification_id.replaceAll("-", ""),
              vapidDetails: { subject, publicKey, privateKey },
            },
          );
          const sent = await http(device.endpoint, {
            method: "POST",
            headers: details.headers,
            body: new Uint8Array(details.body),
            redirect: "error",
            signal: AbortSignal.timeout(8000),
          });
          await sent.body?.cancel();
          if (sent.status === 404 || sent.status === 410) {
            // A re-registered device must survive a late expired-endpoint response.
            await db("push_subscriptions", {
              id: "eq." + device.id,
              user_id: "eq." + owner,
              updated_at: "eq." + device.updated_at,
            }, "DELETE");
            return "expired";
          }
          return sent.ok ? "accepted" : "failed";
        } catch {
          return "failed";
        }
      }));
      const counts = { accepted: 0, expired: 0, skipped: 0, failed: 0 };
      for (const result of results) counts[result]++;
      return reply(200, {
        ...counts,
        next_after: rows.length > PAGE ? devices[PAGE - 1].id : null,
      });
    } catch {
      // Provider and database errors may contain credentials or capability URLs.
      return reply(502, { error: "Unable to process push delivery" });
    }
  };
}
