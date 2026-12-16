# Database And Supabase Guide

`rentradar_loop1_schema.sql` must be runnable on a fresh empty Supabase project. Do not assume old tables, policies, functions, or auth users exist.

## What Lives In The SQL File

- Extensions.
- Types/enums.
- Tables.
- Indexes.
- Triggers.
- Helper functions.
- RPC functions.
- RLS policies.
- Storage buckets.
- Storage policies.
- Realtime publication setup.
- Admin bootstrap function.

## Fresh Database Rules

- Create helper functions before any RLS policy that references them.
- Create tables before functions/triggers that reference them.
- Drop policies before dropping functions they depend on.
- If a function signature changes, include `drop function if exists function_name(args);`.
- If return type changes, the old function must be dropped first.
- Do not use enum values in constraints/policies in the same transaction before the enum value is safely committed, unless the file is structured to avoid Postgres unsafe enum use.

## Permission Enforcement

UI checks are not enough. Any sensitive action also needs database protection.

Protect:

- Create/edit/delete/archive.
- Approve/reject.
- Staff assignments.
- Lease/payment/finance records.
- Tenant relationship actions.
- File uploads and downloads.
- Public listing publish/unpublish.
- Audit visibility.

## Storage

Storage policies should match feature rules:

- Lease documents: only allowed users.
- Payment proofs: tenant submit, allowed managers review.
- Maintenance photos: scoped to the request/unit/property.
- Inspection files: scoped to inspection/property/unit/lease.

## Common Errors And Fixes

- `cannot change return type of existing function`: drop the function with its exact old signature before recreating it.
- `cannot drop function because policies depend on it`: drop dependent policies first, then function, then recreate policies.
- `relation does not exist`: table/function order is wrong for fresh database.
- `function does not exist`: helper function is referenced before it is created or signature changed.
- `new row violates row-level security`: either policy is missing/too strict or the UI is trying the wrong action/role.
- `check constraint`: allowed enum/status values are missing from constraints.

## SQL Change Protocol

Platform subscription payments retain their original `platform_payments.currency_code`. New entries require a currency; legacy entries stay unclassified unless a super admin verifies the original receipt. Reports show subtotals by recorded currency and a count of unclassified entries. Never infer historical currency from a current country or pricing plan.

When the user asks for SQL changes:

1. Update the full `rentradar_loop1_schema.sql`.
2. Keep it fresh-run safe.
3. Mention any new tables, columns, policies, functions, or storage changes.
4. Avoid partial snippets unless explicitly requested.

## Free signup and monthly billing rollout

Free registration uses the existing per-country signup setting. On 11 December 2026 the Mushavo test site opened the 195 remaining nonarchived countries at `2026-12-11 17:25:14.100784+00`. Zimbabwe and Malaysia had earlier activation dates. The public `signup_markets` RPC returned 197 enabled countries. To identify this batch for an authorised rollback, select country rows with that exact activation timestamp. Later administrative changes have a different value.

For a release of the billing branch, apply `20261211110000_cancellation_receipts.sql`, `20261211120000_manual_monthly_billing.sql` and `20261211130000_platform_refund_reporting.sql` in order before deploying the website. The existing Data API hook must still point to `public.mushavo_guard_data_request`. The first migration preserves a receipt for an unverified request. The second gives the payer access to their own quotes and lets a super admin record verified transfers, cancellations and repayments. The final migration reports gross receipts, completed refunds and net cash by currency. Billing uses the existing profile and subscription records. The reviewed workflows require the seller's details in each offer.

Finance must match funds received to their transfer reference and verify the requester through an established account channel before acting on a cancellation. Refunds due and refunds actually returned are separate records. Enter the outgoing transfer reference after the bank repayment. An uploaded proof or duplicate request alone is insufficient. Existing agreements retain their historical records. Rehearse new and existing agreements with synthetic data before any paid activation.

## Property countries and currency conversion

Apply `supabase/migrations/20261216150000_property_markets.sql` after the operating currencies migration and before updating the website. Rehearse on an isolated database first. The migration updates missing property country IDs from the registered owner, keeps legacy listing denominations separate and aligns listing, lead and viewing locations. Review properties with missing countries and verify existing locations with owners. The registration country alone cannot establish the physical location.

The browser reads `property_market_settings` for the selected owner and the computed property field `effective_currency_code`. The database checks country and currency changes independently of the browser. A null property currency inherits the account default. The rates function checks `can_use_currency_rates` under the signed-in caller on every request.

Apply `supabase/migrations/20261216173000_daily_currency_rates.sql` after the property migration. Deploy `supabase/functions/currency-rates` with JWT verification enabled before adding a newly issued commercial CurrencyAPI key to Supabase Edge Function secrets as `CURRENCYAPI_KEY`. Every request checks the caller's permission using their own token and the public project key. Only the server can reserve a refresh or save a snapshot through the two service-role RPCs. The provider receives a fixed USD fiat request with its own key in a header. No customer amounts, names or property records go to the provider.

The first eligible conversion requiring rates reserves the only provider attempt across all accounts and servers for 24 hours plus a one-minute safety margin. The reservation commits before contacting CurrencyAPI. A timeout, invalid response, restart or failed save still consumes the attempt. An idle day uses no requests. Keep this key exclusive to this deployment and use simulated provider responses in tests. Never clear the reservation to force a retry.

The private database row holds the previous quote and the next permitted attempt time. Reapplying the migration preserves both. Only the requested rates and the original timestamp are returned to eligible callers. During a refresh or provider outage the last quote can be used until it reaches 48 hours old. Without a valid quote, the converter shows an unavailable message. Original amounts and subscription billing stay unchanged.

## Shared subscription pricing

Apply `supabase/migrations/20261216193000_single_usd_pricing.sql` after the daily rates migration. The USD catalog retains the existing ZW keys to keep quote and receipt references intact. All account types use these plans regardless of property location. The existing Zimbabwe eligibility check for monthly quotes remains in force. The migration unpublishes the former MY/MYR plans and protects them from reuse or deletion. Receipts retain the original amounts, currency and plan IDs.
