# Architecture Notes

## Current Shape

Mushavo Homes is a static frontend with Supabase as the backend.

- Public marketing pages are standalone HTML files.
- The authenticated app is mostly `client.html`.
- `client.html` uses Alpine-style state and methods for all account shells.
- Supabase JS is used directly from the browser with anon key plus RLS/RPC protection.
- Heavy backend rules live in Postgres functions and RLS policies.
- The lease-preparation worksheet is composed in the browser from the selected rental record.

## Client State

The client app keeps role, current page, current account data, lists, form state, filters, modal state, and messages in one large state object.

Important state rules:

- Do not trigger global reloads for local changes.
- Refresh the smallest affected collection or component.
- Preserve current page, selected filters, selected landlord/property/unit, and open panels where possible.
- Clear page-specific success/error messages on navigation.
- Keep loading containers stable to prevent page jumping.

## Navigation

There are multiple shells:

- Public website pages.
- Admin/admin staff shell.
- Landlord shell.
- Landlord staff shell.
- Tenant shell.
- IPM shell.
- PMC leader shell.
- PMC staff shell.

All account menus should be mobile-safe. On small screens use hamburger menus and keep the notification bell visible where relevant.

## Supabase Access Model

The browser can see the Supabase URL and anon key. This is normal for Supabase client apps. Security must come from:

- RLS policies.
- RPC functions with permission checks.
- Storage policies.
- Not exposing service role keys.
- Not exposing third-party AI API keys.

## Realtime

Realtime should update affected data without resetting the whole app.

Expected pattern:

1. Subscribe to relevant tables.
2. Detect which feature changed.
3. Refresh only the affected data set.
4. Avoid changing unrelated shell/page state.

## Lease preparation worksheet

An authorised owner or manager opens the lease details and adds proposals for local review. The worksheet uses the selected lease and its recorded landlord. Copy and download are explicit browser actions. Changing the selected lease, closing the worksheet or signing out clears its contents.

The older `ai-lease-worker.js` endpoint returns HTTP 503 without reading the request body or contacting an AI provider. A separately hosted copy needs its own release or retirement.
