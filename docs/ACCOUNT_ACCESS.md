# Account access at launch

See the [12 December Phase 1 review](PHASE_ONE_REVIEW.md) for session revocation, sensitive actions, local verification and rollout dependencies.

The candidate checks the signed-in account before loading the private client. The API evaluates current database entitlements on each protected request, so an existing login token cannot extend an entitlement once the server controls below are active. The foreground client refreshes its access state every 30 seconds while it is showing a signed-in workspace. A user can still open the public support and account-request forms.

## Entitlements

| Account | Server decision |
| --- | --- |
| All roles | An archived profile loses access. A current profile-level suspension takes precedence over a plan date. A new identity can finish onboarding through the signup and invitation routes. |
| Landlord | Use the latest subscription row. An active Free plan has no expiry. A paid or trial plan includes the expiry date through the end of that UTC day. An absent plan pauses private access for setup. |
| Personal landlord staff | Require the approved parent relationship and an eligible landlord profile and subscription. Legacy accounts with one approved relationship can recover an empty parent pointer. |
| IPM | The independent staff profile carries its own suspension and expiry. Its existing per-landlord permissions continue to determine which portfolio records it can access. |
| PMC and its staff | Use the company’s status and expiry. A staff member needs one approved PMC membership, an eligible company and an eligible leader. |
| Tenant | The personal account has its own status. Archiving a landlord or a tenancy leaves an independent tenant’s other eligible relationships available. |

The release uses UTC as the server calendar for subscription expiry. Confirm that convention against paid terms before activation. Existing private row and action permissions still apply to active users.

## Configure and verify the staging Data API

The migration installs the `public.my_account_access_state()` RPC, restrictive policies on the app’s tables and Storage object buckets, and the `public.mushavo_guard_data_request()` function. The guard must run as the PostgREST pre-request hook for every Data API request, including RPCs implemented as `SECURITY DEFINER`. The migration leaves hook selection to the environment owner, so custom checks in a hosted project are preserved. Installation of the SQL alone leaves the privileged RPC gate incomplete.

1. In a disposable Supabase staging project, inspect the active PostgREST `db-pre-request` setting, including environment/config-file values and `pgrst.db_pre_request` settings at database/role level. If there is an existing hook, have its owner add `perform public.mushavo_guard_data_request();` unconditionally to its function body and retain each existing check. Verify the effective configuration after reload.
2. For a staging deployment verified to have no existing hook, set `db-pre-request` to `public.mushavo_guard_data_request`. For a Supabase deployment using in-database configuration, the equivalent is `ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.mushavo_guard_data_request';` followed by `NOTIFY pgrst, 'reload config';`. Reload the schema cache following the migration. Use a database-specific setting when an authenticator serves multiple databases.
3. Use disposable active owner, staff, tenant and administrator fixtures and record an initial private data/API/file read. Pause the fixture owner and keep the same session. Check its own-state RPC, an ordinary read, a private RPC, requesting a new private file URL, and an INSERT/UPDATE Realtime subscription. Verify the tenant’s independently entitled record, ordinary anonymous forms, and a successful rights or cancellation request. Reactivate the owner and repeat. Record HTTP statuses, counts and timestamps without tokens or tenant documents. Repeat for expiry, archive, delegated parent suspension and fresh setup.
4. Check the product settings for other exposed schemas, GraphQL or alternative custom endpoints, direct database logins, and service-role callers. The named hook governs the Data API. Trusted service-role jobs bypass row policies and need their own purpose-specific checks; the push sender uses a generic notification. Realtime applies row visibility to INSERT/UPDATE deliveries. With RLS enabled a DELETE can still reveal the former row’s primary key to subscribers. An already issued signed Storage URL can remain usable until its expiry; the app’s private-document links last 300 seconds. Previously downloaded files cannot be withdrawn.

Source documentation for the [Supabase Data API guard](https://supabase.com/docs/guides/api/securing-your-api?pre-request=use-additional-api-key&queryGroups=pre-request), [PostgREST request settings](https://docs.postgrest.org/en/stable/references/transactions.html), [Realtime deletion behavior](https://supabase.com/docs/guides/realtime/postgres-changes) and [Storage access controls](https://supabase.com/docs/guides/storage/security/access-control).

## Local verification on 8 December 2026

The native HTTP rehearsal used PostgreSQL 17.12 and PostgREST 16.7, the full candidate schema and one synthetic owner token. The property read and private profile RPC initially returned HTTP 200. After suspension both returned HTTP 403 with database code `42501`; the own-state RPC returned `suspended` and privacy intake returned HTTP 204. Reactivation restored the property read. The fixture's pre-existing security-definer hook continued to run alongside the new guard. The SQL tests separately verified existing private rows and file metadata, inherited account states and the UTC expiry boundary. Hosted Auth, Storage delivery, Realtime and the deployed hook still require the staging checks above.

To reproduce the HTTP check locally, install the locked npm dependencies, PostgreSQL with `pgcrypto`, and PostgREST. Run `node scripts/rehearse-account-http.cjs` as a non-root OS user. Set `MUSHAVO_TEST_PG_BIN` to the directory containing `initdb` and `postgres`, and `MUSHAVO_TEST_POSTGREST` to the PostgREST executable if they are outside `PATH`. The test initializes an isolated, password-protected local cluster, creates synthetic fixtures and removes its temporary data at completion. `node scripts/test-account-access.cjs` runs the SQL-only tests using the project’s locked in-process PostgreSQL dependency.
