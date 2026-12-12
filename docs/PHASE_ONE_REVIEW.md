# Mushavo Homes · Phase 1 review

**12 December 2026 · Owner-approved test-site rollout.** The original branch was `security/phase-one-20261212`, based on `c88a2ac`. Pull request #22 merged at `5450336`. The owner then selected 8 characters for new and changed passwords on `security/password-minimum-eight-20261212`. Scope covers password controls, database permissions and sessions. The owner deferred two-factor authentication. Markets, billing terms and subscription eligibility are unchanged. The review website can point to the existing Supabase project. Use the preview to inspect public pages only. Use a separate, approved staging project with invented records to exercise changes.

## What changed and how to check it

| Area | Risk and change | Verification |
| --- | --- | --- |
| New and changed passwords | Short passwords and accidental account creation during invitation sign-in. Require 8 characters on new credentials and distinguish returning invitees. Accept existing passwords at login. Require the current password to change it. | Local Supabase Auth rejected 7 characters, accepted 8, rejected missing and wrong current passwords, accepted a valid change and sent one message to a local SMTP receiver. Confirm the [hosted settings and notification](PHASE_ONE_AUTH.md) separately. |
| Sign-in retries | Repeat submissions could reach the provider without delay. Pause for one minute after five invalid attempts within five minutes in one browser, or a provider rate-limit response. Persist only timestamps for the delay. | Time-controlled tests covered duplicates, retry expiry, network errors and blocked storage. Browser checks are bypassable. Verify provider limits separately, allowing for shared networks and token refresh. |
| Database permissions | Too many public routines ran with the owner's rights. Explicit function signatures preserve public signup, listings, pricing, intake, invoker dependencies, protected operations and trusted jobs. Permissions for unrelated providers and extensions are outside the inventory. | Disposable PostgreSQL checked routine privileges, row policies, anonymous and signed-in reads, trigger behavior, role separation and repeat upgrades. |
| Devices and logout | A previously issued token could outlive logout. Require a matching current Auth session and show only the owner's coarse browser labels and estimated times. Users can end all other sessions. Local logout clears private screens and warns when server confirmation fails. | Native Auth and Data API checks covered two sessions, remote revocation and revoked-session denial. Browser tests covered loss of access while billing was open. Foreground checks run every 30 seconds and on return. Offline clients may miss an update. |
| Sensitive changes | A session alone could authorize changes long after login. Check the signed password event within 10 minutes for profile, admin, staff permission, account removal, quote acceptance and specified billing changes. | Database tests reject missing or stale proof. Browser tests preserve the quote through failed and successful password confirmation. Viewing records and submitting a cancellation request remain accessible under existing account rules. |
| Administrator inactivity | Unattended admin sessions retained access. Both admin roles expire after 15 minutes without recorded activity. Browser interactions send at most one heartbeat per minute. | A token refresh alone does not extend the deadline. Test idle and active sessions, focus return and multiple tabs. A lost or delayed heartbeat may end a session early. |

### Public schema inventory

Only app-owned, non-extension routines in the local canonical schema are counted. Elevated means the routine runs with its owner's privileges. Function access alone does not confer access to every record.

| Capability | Before | Combined candidate |
| --- | ---: | ---: |
| Total app routines | 228 | 231 |
| Callable anonymously | 142 | 10 |
| Elevated and callable anonymously | 126 | 9 |
| Callable when signed in | 212 | 146 |
| Elevated and callable when signed in | 189 | 138 |
| Mutable function search paths | 13 | 0 |

The three additions are `my_active_sessions`, `record_admin_activity` and `has_recent_sign_in`. The explicit [permission inventory](../supabase/migrations/20261212110000_phase_one_permissions.sql) lists public calls, signed-in dependencies and internal routines. The [session migration](../supabase/migrations/20261212120000_phase_one_sessions.sql) contains the exact write rules. The [privacy draft](../privacy.html) describes the extra timing information in English and Malay.

## Hosted checks on 12 December 2026

The two approved migrations were applied and recorded as `20261212095235` and `20261212095259`. All 228 original signatures matched the approved grants. The three new functions are restricted to signed-in accounts with the appropriate session and role. The pre-request hook and 53 account policies were present. The hosted counts for elevated functions are 9 for anonymous visitors and 138 for signed-in users.

The hosted database also has three pre-existing routines outside the local inventory. This deployment preserved them. The database lead should review the permissions and mutable search paths of the two hosted-only utilities before general launch.

The dashboard confirmed a minimum of 8, current-password verification, and the default password-change notification. Sign-in limits matched the planned settings. The free project has no custom SMTP or mail hook. Customer alert delivery and recovery remain unverified. Leaked-password screening is off. The owner must approve a mail provider and any plan upgrade separately. No customer accounts or messages were used for testing.

## Rollout checklist and owners

1. **Database lead** — Compare the hosted routine list, owner, explicit service grants, exposed schemas and default privileges against this inventory. Review a restorable backup and capture current settings. The new default revokes general function execution for future functions created by that migration owner across all schemas. Future migrations must grant intended access explicitly. Stop if a provider or unrelated application depends on those defaults.
2. **Release lead** — After owner approval, use isolated staging first. Apply the two dated migrations in order, each in a transaction. Use the existing migration system. The complete schema and cumulative patch are alternative installation paths. Avoid reapplying all three routes to one project. Confirm the [composed Data API pre-request guard](ACCOUNT_ACCESS.md) actually runs. Check the Auth session columns, JWT password event and identity match. The SQL leaves hook selection to the environment owner.
3. **Owner and authentication lead** — Verify the minimum, current-password enforcement, actual provider request limits, account recovery and password-change notification template and delivery. Review leaked-password screening, vendor disclosure and plan eligibility before activation. No live setting, external mail delivery or paid service is included in these test results.
4. **QA lead** — Use synthetic tenant, landlord, manager, staff and administrator accounts. Check signup, returning invitations, changing a password, device sign-out, a paused customer's support and cancellation requests, admin timeout, and sensitive edits after ten minutes. Confirm a second account cannot read the first account's records or devices. Verify Storage and Realtime separately. Already downloaded files cannot be withdrawn and existing signed file links may work until they expire.
5. **Owner** — Approve a separate release only after the checks pass. Coordinate client rollout with the database and Auth settings. Otherwise sensitive saves may fail, and an older client may omit the required current password. Existing administrator sessions over 15 minutes old may require a new login. If verification fails, stop the rollout. Preserve the previously verified version and captured grants and configuration. Review any rollback for restored privileges or data loss before executing it.

## Local evidence

The build prepared 42 public files. All 108 automated checks and 34 Chromium journeys passed, with no skips. Browsers used synthetic provider responses and a disposable billing database. The three migration paths each ran twice and matched across 305 catalogued routines, 283 policies and 2,247 column grants, with fixture history preserved. These counts cover a wider range of database objects than the public routine inventory above.

Run from a clean checkout with locked dependencies and Chromium installed. Rehearsals use isolated, invented data. The historical baseline must be available in local Git.

```sh
npm ci
npm run build
npm test
npm run test:browser
node scripts/rehearse-ledger-upgrade.cjs --fresh
node scripts/rehearse-ledger-upgrade.cjs --launch-base
node scripts/rehearse-ledger-upgrade.cjs --cumulative-base
node scripts/rehearse-account-http.cjs
node scripts/rehearse-account-http.cjs --auth
```

Native tests used PostgreSQL 17.12 with pgcrypto, PostgREST 16.7 and Supabase Auth 2.199.0. Run as a non-root OS user. Set `MUSHAVO_TEST_PG_BIN` to the PostgreSQL binary directory, `MUSHAVO_TEST_POSTGREST` to the local PostgREST executable and `MUSHAVO_TEST_AUTH_BIN` to a clean local Auth executable beside its bundled migrations. The Auth run uses a temporary local database and local mail sink with leaked-password lookups off. It verifies the notification event using provider defaults. Hosted template rendering and inbox delivery remain separate checks.

## Review on the owner's Windows computer

Run only after the remote review branch is available. Stop if there are unsaved changes.

```powershell
Set-Location -LiteralPath 'C:\Users\HP\Desktop\Mushavo Homes'
if (git status --porcelain) { throw 'Protect your local changes first.' }
git fetch origin
git switch security/password-minimum-eight-20261212
git status --short --branch
git log -1 --oneline
```
