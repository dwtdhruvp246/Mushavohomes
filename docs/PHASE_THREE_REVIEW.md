# Mushavo Homes · Phase 3 release safeguards

**12 December 2026 · Review candidate**
Branch `security/phase-three-20261212` starts at `f805a020919064af5fe82dbbca87e3a0660725a6`. Scope covers release checks, a proposed GitHub rule for main and browser response headers. This change does not modify Supabase, customer records, billing terms, sign-in settings or preview routing.

## Before merging

1. **Release lead** — Check the latest pull request commit and its [Release checks workflow](../.github/workflows/release-checks.yml). The job has read-only contents access, no deployment steps and no hosted data credentials. It runs for pull requests, merge groups and pushes to main. A push check runs after the merge. Cloudflare can deploy main immediately, so the pull request check must pass before merging.
2. **Repository administrator** — The [proposed GitHub ruleset](phase-three-main-ruleset.json) is disabled. Committing it does not activate protection. After a successful GitHub run, obtain approval to import and activate it. Verify the target is only `main`, the source of `Release checks` is GitHub Actions, the branch must be up to date, review threads must be resolved and force pushes, deletion and bypasses are blocked. Verify that these settings persist after saving.
3. **Owner** — The initial setting requires a pull request and zero independent approvals. The owner still approves each merge. Check changes to workflows, checks and deployment settings directly. A person with write access could weaken checks in a pull request. Once a second trusted reviewer is available, require one independent approval and dismiss stale approvals when the code changes.
4. **QA** — With separate approval, verify the rule on a disposable pull request containing a deliberately failing test. Confirm that the latest required check fails and merging is blocked. Record the unchanged main commit and deployed version, then close the test request without merging. Verify that the intended release passes on its final commit.
5. **Release lead** — After owner approval, check the merged tree matches the reviewed one. Confirm the Cloudflare build SHA, active version and traffic, then compare public file bytes and headers with the approved build. Record the service worker build stamp separately. Stop the rollout on any mismatch. If a release breaks a customer flow, obtain approval to restore the previously verified version and submit a corrective pull request.

## Local verification

Run the commands in the workflow with full Git history and an isolated test environment. Use Node 24, Chromium from the locked Playwright package, Deno 2.9.9 and synthetic records. The workflow rejects missing, skipped or unfinished test suites and fails on moderate or higher npm advisories. The release check looks for selected private credential patterns in the working copies of tracked files and the build. It allows the existing public anonymous key by digest. Review new key types manually and keep secrets out of source and build logs.

| Check | Result for the candidate |
| --- | --- |
| Root and sender locked installs | 126 and 20 packages installed. Both npm audits reported zero known vulnerabilities. |
| Application and database | 129 passed. Fresh and upgrade runs each completed twice and preserved fixture history. Catalogs matched across 314 routines, 285 policies and 2,247 column grants. |
| Browser | 47 passed with the broader trial policy enforced locally. Coverage includes signup, sign-in, private downloads, PDF generation, language changes, billing, offline use and blocking an unapproved inline script. |
| Server functions | Both entry points passed type checks. Six simulated notification tests passed. |
| Static build | Local Wrangler served all 43 files including 12 HTML pages with the expected bytes and all five headers. The header configuration itself returned 404. |
| Failure controls | The local checks rejected an extra SQL file, a synthetic credential, a changed header and an altered page. Hosted merge enforcement requires separate verification. |

## Browser and preview checks

The [asset list](../scripts/public-files.json) explicitly names the files published by the build. The [header template](../_headers) denies framing and MIME sniffing and omits referrers. The build calculates script hashes from the published pages. The current Alpine runtime still needs dynamic expression evaluation. The offline retry button has a narrowly scoped hash. Additional resource restrictions run in report-only mode on the website. No report collection service receives user data. Check browser diagnostics with fictional data before enforcing the remaining policy. Confirm public pricing, both signup pages, downloads, billing and offline retry remain usable.

Leave preview URLs unchanged for this review. A preview can use the same backend as the test site. Only inspect public pages there. Use isolated fixtures for submissions. Before wider access, confirm provider account protection and decide whether to restrict previews to named testers with a separate staging backend.

References include GitHub's [branch rules](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets) and [review constraints](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/approving-a-pull-request-with-required-reviews), and Cloudflare's [static response headers](https://developers.cloudflare.com/workers/static-assets/headers/) and [version URLs](https://developers.cloudflare.com/workers/versions-and-deployments/version-urls/).
