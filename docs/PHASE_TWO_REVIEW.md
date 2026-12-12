# Mushavo Homes · Phase 2 customer data protection

**12 December 2026 · Release candidate for owner review**
Branch `security/phase-two-20261212` starts at `d184143df26662096e68f346d54ac87524785caf`. The scope follows page 4 of the 12 December security review and the existing Phase 2 work on tenant privacy and private downloads.

## Decision for the owner

Keep national ID collection off across all enabled markets. No approved reason to request an ID for a particular market was recorded. The candidate deliberately provides no in-app ID lookup, including for administrators. Any future exception needs an approved market and purpose, an issuing jurisdiction for matching, a named role, an audit trail for access and a disposal rule.

The owner and privacy lead still need to decide which existing records must be kept, the reason, who can authorise disposal and when backups age out. The candidate isolates previous values pending that review. It sets no automatic deletion date. Keep using fictional people, files and payment evidence while these decisions and staging checks are open.

## What changes

| Area | Effect |
| --- | --- |
| Tenant accounts | Signup, authenticated profile completion, invitations, tenant editing, searches and five direct tenant queries omit national IDs. Contact checks remain. A tenant still has to accept a landlord relationship. A pending list requests a yes/no signup indicator instead of the invitation token. |
| Existing numbers | The migration moves populated structured fields from tenant and application records, invitation metadata, recognised audit snapshots and marked direct-signup Auth and email identity records into `mushavo_private.legacy_identity_data`. The original app columns can contain only null. Old registration arguments are ignored. No app role has a read or recovery function for these values. |
| Identity files | The tenant document form no longer offers identity uploads. The database restricts files marked as identity documents, including duplicate references to the same object. The files stay in place. A source with a retained ID cannot be permanently removed through ordinary deletion. Ordinary archiving and restoration stay available. |
| Private downloads | Lease PDFs, supporting tenant documents, payment proofs, maintenance photos and inspection evidence use the signed-in Storage client. Database checks require a valid session, the permitted operation and the registered file in the permitted scope. Delegates need both payments and proof access for proof files. Public listing photos keep their separate rules. |
| Browser | The browser checks file size, declared type and leading bytes, then checks account status after transfer. It offers the local file for up to 30 seconds and clears the temporary URL on close, hiding the page, losing connectivity or leaving the session. Downloads open as attachments. New object keys use a random name and the detected extension. Tenant attachments use tenant ID and lease ID in their path. |
| Privacy information | The English and Bahasa Melayu privacy drafts explain the data change, the review of old records and the limits of signing out. The download interface includes Malay and Chinese text. The operator, contact, transfers and retention details remain open. |

## Local verification

- The build produced 43 public files. All 122 automated application and database checks and 44 Chromium journeys passed, with no skips. Browser tests used a simulated Storage service. The policy tests used a disposable database with a Storage operation fixture.
- Four installation routes each ran twice. The fresh installation, upgrade from Phase 1, earlier launch upgrade and cumulative patch preserved fixture history apart from the planned movement of identity fields. Catalog comparisons matched across 313 routines, 285 policies and 2,247 column grants.
- Local PostgreSQL, PostgREST and Supabase Auth checks covered the new signup and invitation payloads, the pending invitation indicator, account separation, session revocation and a local email receiver. File checks covered allowed and denied downloads, format rejection, expiry, suspension during transfer, revoked permissions, tenant withdrawal and blocked identity attachments.
- A read-only configuration check on the hosted test project found the account and Storage guards, the Storage operation helper, all five private buckets, the required Auth column privileges for the database owner and zero affected tables using full old-row images in the Realtime publication. The private holding table was absent. No customer rows, Auth accounts or file contents were read in this check. No hosted changes were made.

## Before any rollout

1. **Owner and privacy lead** — Approve the market and retention decisions. Assign a reviewer for access, correction and deletion requests. For each older ID, record its source reference, reason, reviewer, decision and review date in a restricted register. Keep the ID itself out of tickets, email and logs. Review the existing privacy draft before publishing.
2. **Database lead** — In isolated staging with invented records, verify a restorable database and separate object backup. Verify the execution role, Auth schema permissions, Realtime publication and the Data API pre-request hook. Confirm the private schema is excluded from exposed schemas. Keep writes and signup paused during the transition. Run the migrations in order, each in its own transaction. The full schema and cumulative patch are alternative installation routes. Do not run all routes against one project.
3. **Release lead** — Coordinate deployment of the built client immediately after the database changes. Old clients can request the retired ID or attempt signed links. Require a refresh and replace old sessions before opening access. Do not use a public preview against a live backend for test submissions.
4. **QA lead** — Test on two staging devices. Create and invite a tenant with no ID, accept the relationship, and inspect list responses and exports for the synthetic ID. Repeat with a scoped staff account, an unrelated tenant, a manager and an administrator. Upload and download all five permitted file types. Check a blocked identity document, an out-of-scope property, permission removal and an archived link. Suspend an account during a transfer and sign out the other device. Verify new reads stop, the open view clears and private updates stop. Check already issued links at expiry. Repeat the approved disposal procedure with synthetic records and check the backup restore process.
5. **Owner** — Approve the release separately after reviewing staging evidence. If a check fails, keep intake paused. Roll back a failed transaction. If a migration has committed, retain the privacy restrictions, reconcile intervening writes and correct the problem in staging before resuming. Restoring the previous database could expose IDs again.

### Migration order

1. [Tenant privacy](../supabase/migrations/20261212120738_phase_two_tenant_privacy.sql)
2. [Private downloads](../supabase/migrations/20261212120740_phase_two_private_downloads.sql)
3. [Authenticated file information](../supabase/migrations/20261212133615_phase_two_private_download_info.sql)

On hosted Storage, the information check and the download use the same session and registered-file permissions. Test both operations against every private file category.

### Limits to verify

- Previously saved files cannot be recalled. Links from the previous app were issued for five minutes. Existing browser tokens, backups, logs and exports may retain historical data. Offline devices can miss changes. The normal foreground access check runs every 30 seconds and on return.
- This change covers known structured fields and identity-labelled attachments. It does not read the contents of every attachment or free-text note. File signature checks cannot certify that a document is safe. Review older mislabelled files, unsupported formats, unmatched paths and unregistered uploads separately.
- The holding table uses database access controls. Privileged database operators remain capable of reading it. There is no new application-level encryption key or general customer data retention policy. Review privileged access and backup handling before accepting real records.
- Hosted Storage, Realtime, multi-device timing, backups and restoration have not been exercised end to end. Supabase documents the [Storage operations](https://supabase.com/docs/guides/storage/security/permissions) and [private downloads](https://supabase.com/docs/guides/storage/serving/downloads).

## Reproduce the checks

Use locked dependencies and Chromium. For native services, use the local binary variables in [Phase 1](PHASE_ONE_REVIEW.md). The historical baselines must exist in local Git. Keep services on loopback.

```sh
npm ci
npm run build
npm test
npm run test:browser
node scripts/rehearse-ledger-upgrade.cjs --fresh
node scripts/rehearse-ledger-upgrade.cjs --phase-one-base
node scripts/rehearse-ledger-upgrade.cjs --launch-base
node scripts/rehearse-ledger-upgrade.cjs --cumulative-base
node scripts/rehearse-account-http.cjs
node scripts/rehearse-account-http.cjs --auth
```
