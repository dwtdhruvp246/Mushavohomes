# Mushavo Homes • Incident alerts and recovery

The operations lead reviews warnings. The database and storage leads verify recovery together. Only the owner can authorize changes to live records, actual exports, contacts outside the project or a paid service. Keep real alerts and backup locations out of this repository, the public build and CI logs.

## Read-only checks

Run the [access query](../scripts/operations/access-alerts.clickhouse.sql) against the project's Supabase unified logs in ClickHouse with a full day available. Run the [business query](../scripts/operations/business-alerts.sql) in the same project's PostgreSQL database as a trusted operator. These are read-only operational queries. Do not add grants, put them in migrations or run them from a customer browser. Publishing a query does not schedule it. Recheck the separately configured monitor after any query change.

Use an hourly review with a 70-minute lookback to allow for overlap. The log query includes another ten minutes for peaks spanning the start of the window. The business query checks outstanding refund exceptions regardless of age. Deduplicate repeated references when possible. A recurring or extended incident can generate another reference. Missing access to a source, errors, truncated responses or a result at the 100-row cap need review. Periodically confirm source activity and log field names with invented events. Silence alone cannot prove a source is working.

| Warning | Initial review threshold | What the responder checks |
| --- | --- | --- |
| Password rejection | 5 rejected password token requests from one network address in ten minutes | Check for a user mistake or a shared network. Refresh requests are excluded. |
| Recovery throttling | 3 rate-limited recovery responses from one address in ten minutes | Check for repeated customer requests and provider delivery problems. |
| Sign-in burst | 5 successful sign-ins on one account in ten minutes | Confirm known devices and testing activity through an approved channel. |
| Private files | 10 successful private download responses to one account in ten minutes | Check whether the file activity was expected. Permission checks, failed requests and preflights do not count. A response does not prove a user saved the file. |
| Privileged access | Creation of a current administrator, specified profile access changes or recorded permission-table changes | Match the audit event to a documented approval. An actor can differ from the affected user. |
| Refund | Outstanding past its UTC due date, currency mismatch or amount above the original recorded payment | Ask the authorized finance lead to reconcile the receipt, transfer and refund record. Never initiate a payment from an alert. |

Only send the category, time or due date, count and short case reference to the designated responder. Investigate in the restricted source system. Reference hashes use the signal and the audit or refund row ID for business events, or the signal, grouping key and first qualifying timestamp for access events. Keep the same query window when correlating. The source may lack a target, user identifier or successful delivery evidence. Never infer identity from a network address. Keep file paths, direct links, tokens, names, payment details, document numbers and raw logs out of notifications.

If an event is unexpected, preserve a minimal timeline, record the scope and escalate to the owner. Obtain authorization before restricting access, changing records or contacting anyone. Check that unrelated accounts still work after any approved containment. Record resolution and retest. For a failed check, repair visibility and review the missed window before closing it.

## Rehearsal and release checks

Use the locked dependencies and a local disposable database. The release workflow runs the recovery drill and includes the business alert tests in the normal test suite.

```sh
npm ci --ignore-scripts
node --test scripts/test-operations.cjs
node scripts/rehearse-recovery.cjs
```

To test the log query without reading live events, replace only `FROM logs` with `FROM (<fixture>) AS simulated` using the full SELECT in the [synthetic event fixture](../scripts/test-support/alert-events.clickhouse.sql). Expected peaks are 5 password rejections, 3 recovery throttles, 5 logins and 10 file responses. Remove event indices 0, 5, 8 and 13 from the inner SELECT to verify all four stay quiet just below their thresholds.

The recovery drill closes the source, restores an isolated PGlite snapshot and checks separately copied PDF bytes against SHA-256 hashes. It verifies ownership, rent, deposits and file access for four fictional roles. It rejects both a missing object and an altered object. Its time applies only to the small local fixture. It does not back up any hosted project.

## Backup and restore procedure

The test-site targets allow at most 24 hours of lost changes and four hours to recover service. Start the recovery clock when disruption is detected. Measure data loss from the last common verified database and file recovery point. An incomplete or untested copy does not satisfy either target.

1. Obtain approval for the destination, access list, encryption, recovery keys, retention and deletion policy. Store recovery keys separately. Keep the copy independent of the source project. Never store a backup in Git, a public preview, a CI artifact or chat.
2. Plan backups frequently enough to retry a missed run before the 24-hour limit. Use a consistent cutoff and record the release commit, schema and migration versions, roles, grants, app data, Auth dependencies, Storage policies and required configuration. Check the export scope against Supabase's [backup and restore guide](https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore). Restrict any retained legacy data to the authorized recovery operators.
3. Independently capture the actual object bytes in every bucket and an encrypted inventory of keys, owners, sizes and hashes. [Database backups](https://supabase.com/docs/guides/platform/backups) include Storage metadata only. Reconcile counts and hashes against the common cutoff. Alert the owner on a missing copy, mismatch, expired credentials or a recovery point approaching the agreed limit.
4. Restore into a clean isolated target with outbound mail, payment actions, push delivery and public access disabled. Recreate configuration securely, restore the database and objects, and verify row counts, ownership, file bytes and access through normal application roles. Verify leases, rent balances, deposits, refunds, restricted legacy data and revoked sessions. Never make restored historic sessions usable.
5. Record elapsed recovery time, recovery point, test owner, exceptions and verification results without any customer data. Stop on mismatch, keep the original environment intact and obtain owner approval for any switch or rollback. Repeat after material changes and on a regular schedule.
