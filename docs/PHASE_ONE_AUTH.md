# Mushavo Homes · Phase 1 password and sign-in controls

**Release gate.** The website can check a password and submit the current password. Only Supabase Auth can enforce these rules on direct requests and send notifications about successful changes. The development changes do not configure hosted Auth or send email. The 12 December 2026 review recorded leaked-password protection as disabled. Recheck the selected project before release.

## What changes in the app

Landlord, tenant, staff, new invitation and both settings forms accept passphrases with spaces and password managers. New passwords need 8 Unicode code points, with a 72-byte UTF-8 maximum imposed by [Supabase Auth](https://github.com/supabase/auth/blob/master/internal/api/password.go). The app neither trims nor truncates them. The owner selected a minimum of 8 characters. This is below the 15-character minimum for password-only sign-in in [NIST SP 800-63B-4](https://pages.nist.gov/800-63-4/sp800-63b.html#passwordver). This does not establish compliance with the full standard.

Existing passwords still work at sign-in. Returning invitees select **I already have a Mushavo Homes account**, including after verifying their email. Failed sign-ins never create accounts. Changing a password sends the current and new passwords together to Supabase Auth. This form is for signed-in users. Recovery is a separate provider flow and must be verified separately.

## Hosted release checklist

| Owner | Required check | Evidence to retain |
| --- | --- | --- |
| Engineering | In the project's [password settings](https://supabase.com/docs/guides/auth/password-security), set the minimum to 8. Enable **Require current password when changing password**. Preserve existing protections. A separate nonce-based option for older sessions may require signing in again. | Dated settings confirmation and staged results for missing, wrong and correct current password. |
| Owner and privacy lead | Confirm the plan and approve Supabase's leaked-password protection, which uses the Have I Been Pwned service and requires Pro or higher. Review existing vendor disclosures first. If unavailable, record an unresolved decision on screening and budget. | Verified setting and plan. No direct checks from browser code and no customer credentials in test evidence. |
| Engineering | Review [rate limits](https://supabase.com/docs/guides/auth/rate-limits) on the correct project. The published defaults per IP per five minutes are 150 token requests, 30 sign-up and user requests, and 30 verification requests in separate buckets. Password grants and token refreshes share the token budget. Keep stricter limits in place and account for shared office networks. | Record the actual settings. Browser backoff and simulated 429 responses demonstrate user feedback only. |
| Owner and operations | Approve the [password-changed security notification](https://supabase.com/blog/introducing-seven-new-email-templates-for-auth) under Auth emails and review the [email draft](../supabase/templates/password_changed_notification.html). Confirm a monitored support route and an approved delivery setup. The [default mailer](https://supabase.com/docs/guides/auth/auth-smtp) restricts recipients to the project team and allows two messages per hour. | Verify sender, recipient, subject, timing and support instructions with an approved test mailbox. Never attach an unredacted message or an Auth configuration export. |

Get explicit owner approval before any hosted configuration change, purchase, deployment, vendor activation or real email. Stage the client and Auth settings together. Existing clients that omit the current password will fail changes once enforcement is enabled. If rollout stops, hold the feature until compatible clients and enforcement are verified together.

## Local settings example

In a disposable local project, merge these keys into existing sections of `supabase/config.toml`. Use the [CLI configuration reference](https://supabase.com/docs/guides/local-development/cli/config) and [local template guide](https://supabase.com/docs/guides/local-development/customizing-email-templates). Keep mail confined to the local capture inbox and leave external SMTP, hooks and live project credentials out of the rehearsal.

```toml
[auth]
minimum_password_length = 8

[auth.email]
require_current_password = true

[auth.email.notification.password_changed]
enabled = true
subject = "Your Mushavo Homes password changed"
content_path = "./supabase/templates/password_changed_notification.html"

[auth.rate_limit]
token_refresh = 150
sign_in_sign_ups = 30
token_verifications = 30
```

## Verification

1. Run `node --test scripts/test-password-security.cjs scripts/test-private-signup.cjs scripts/test-ipm-landlord-limit.cjs` for offline form, registration and invitation checks with synthetic credentials. Confirm rejects for short and oversized passwords, correct treatment of Unicode and spaces, unchanged existing logins, safe provider errors and no duplicate update.
2. Run `node scripts/check-phase-one-auth.cjs < sanitized-auth.json` with only the fields below, transcribed from verified settings. The last field represents the dashboard check. This example describes the target and supplies no evidence of a real project. Keep the input outside the repository. Never provide an API token, secret, SMTP configuration or full export.

```json
{
  "password_min_length": 8,
  "security_update_password_require_current_password": true,
  "rate_limit_token_refresh": 150,
  "password_hibp_enabled": true,
  "password_changed_notification_enabled": true
}
```

3. With a disposable local Auth instance, confirm direct provider rejection of 7 characters and acceptance of 8, including Unicode. Use only synthetic accounts. Check that an ordinary session with a missing or wrong current password leaves the credential unchanged and produces no notification. A successful change must produce exactly one captured notice for that account. Check that the old password fails, the new one succeeds, and the notice contains no credentials, login link or token.
4. In an approved test environment, verify the actual provider settings, delivery and account recovery before release. Inspect throttling configuration without flooding sign-in endpoints. Record pass, failure or unverified for each check. A local pass does not prove delivery or hosted enforcement.
