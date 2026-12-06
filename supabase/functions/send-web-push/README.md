# Mushavo Homes push sender

This server-only function takes a **stored notification ID**, not a recipient,
endpoint, message, or destination URL. It needs the project's server-side
`SUPABASE_URL`, legacy `SUPABASE_SERVICE_ROLE_KEY`, and existing
`VAPID_SUBJECT`, `VAPID_PUBLIC_KEY`, and `VAPID_PRIVATE_KEY`. Never put the
service credential or VAPID private key in the website. Keep gateway JWT
verification enabled; the handler separately requires the service credential.

Trusted server callers POST JSON with `notification_id` and send the service
credential as a Bearer token. A successful response reports `accepted`,
`expired`, `failed`, `skipped`, and `next_after`. If the cursor is non-null,
repeat the request with the same ID and `after` set to that cursor. Failure
counts must be inspected even for HTTP 200; do not blindly replay successful
batches. Provider acceptance does not mean a phone displayed a notification.

The payload is generic on purpose. The opening route is the existing client
area, not the public homepage. No automatic events, subscription preferences,
or browser push handlers are installed by this function.

## Local checks

In this directory, with npm and Deno 2 installed:

```sh
npm ci --ignore-scripts
deno check --node-modules-dir=manual index.ts
deno test --node-modules-dir=manual --allow-env sender_test.ts
deno lint index.ts sender.ts sender_test.ts
```

The tests use temporary keys and a simulated network; no live credentials or
device registrations are required.
