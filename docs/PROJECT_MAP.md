# Mushavo Project Map

This map helps future agents find the right file quickly without scanning the whole project.

## Architecture At A Glance

Mushavo is currently a static multi-page HTML application backed by Supabase.

- Public website pages are separate HTML files.
- The authenticated client area is mainly in `client.html`.
- State management is mostly inside the Alpine app function in `client.html`.
- Supabase handles Auth, Postgres, RLS, RPC functions, Storage, and Realtime.
- SQL schema, policies, functions, storage, and realtime setup live in `rentradar_loop1_schema.sql`.
- Lease preparation uses a local worksheet in `client.html`. Older clients may still address the retired external worker.

## File Map

| Area | File | Notes |
| --- | --- | --- |
| Home page | `index.html` | Public marketing homepage |
| About page | `about.html` | Company story, vision, mission |
| Pricing page | `pricing.html` | Worldwide free signup links and published Zimbabwe monthly prices for quote enquiries |
| Contact page | `contact.html` | Public enquiries, privacy requests and cancellation choices with dated receipts |
| Available units | `available-units.html` | Public CRM/listings page |
| Client area | `client.html` | Main authenticated app for admin, admin staff, landlords, tenants, IPM, PMC, and staff |
| Monthly platform billing | `monthly-billing.js`, `client.html` | Super admin issues quotes and records transfers. The named payer accepts the quote in My Account. |
| Landlord signup | `landlord-signup.html` | Free landlord self-signup |
| Tenant signup | `tenant-signup.html` | Tenant self-signup |
| PWA runtime | `manifest.webmanifest`, `pwa-register.js`, `sw.js`, `offline.html` | Installation, service worker, and offline shell |
| Website updates | `scripts/build-static.cjs`, `update-notice.js`, `update-notice.css`, `sw.js`, `client.html` | The build stamps each page and worker, then emits `version.json`. Visible online tabs poll every 15 seconds. Only a user request can reload a tab. The client guards submissions and restores permitted dashboard pages. |
| PWA diagnostics | `pwa-diagnostics.html` | Developer status and safe PWA cache/update controls; available by direct URL |
| PWA push sender | `supabase/functions/send-web-push/` | Server-only delivery for existing notification IDs; excluded from the public website build |
| Translations | `i18n.js` | English, Bahasa Melayu, Chinese translation dictionary/helpers |
| Database | `rentradar_loop1_schema.sql` | Supabase schema, RLS, RPC, storage, realtime |
| Former lease drafting endpoint | `ai-lease-worker.js` | Returns a closed response to older clients |
| Prompt context | `rentradar_next_chat_prompt.md` | Long-running project prompt/context |
| User rules | `rules.md` | Extra user-specific rules |

## Feature Map

| Feature | Primary Files | Database Areas | Notes |
| --- | --- | --- | --- |
| Auth and profiles | `client.html`, signup pages | `profiles`, auth triggers/functions | Login messages must be user-friendly |
| Admin dashboard | `client.html` | finance, enquiries, notes, audit, automation tables | Admin sees global data |
| Admin staff | `client.html` | admin staff tables, country assignments | Country-scoped; no delete/archive for landlord/IPM/PMC |
| Countries | `client.html`, signup pages | `countries` | Admin country cards show active/added markets, signup can show all countries |
| Landlords | `client.html`, `landlord-signup.html` | profiles, landlord subscriptions, properties | Free-active defaults for self/invited landlords |
| Tenants | `client.html`, `tenant-signup.html` | tenants, tenant link requests, notifications | Tenant must accept relationship before assignment |
| IPM | `client.html` | IPM profile/subscription/access tables | Individual Portfolio Manager; not staff |
| PMC | `client.html` | management companies, PMC staff, permissions | Property Management Company with internal staff |
| Properties and units | `client.html` | properties, units | Units open directly under selected property |
| Leases | `client.html` | leases, lease documents, lifecycle/checklists | Lease actions require tenant/unit/permission context |
| Payments and rent | `client.html` | payments, submissions, allocations, receipts | Rent balance only includes rent-related payments |
| Deposits | `client.html` | lease/payment fields | Track as refundable/non-revenue |
| Finance | `client.html` | platform payments, partner payments, finance audit | Landlord finance is private to landlord |
| Maintenance | `client.html` | maintenance requests, quotes, activity | Staff assignment must be scope-safe |
| Inspections | `client.html` | property inspections, inspection files | Should require tenant/lease context where appropriate |
| Notifications | `client.html` | notifications | Used for tenant link, reminders, requests |
| Enquiries | `contact.html`, `client.html` | enquiries | General contact enquiries separate from listing leads |
| CRM/listings/leads | `available-units.html`, `client.html` | unit listings, listing leads, viewing requests, followups | Public sees safe listing data only |
| Notes | `client.html` | admin notes | Admin staff can assign notes to admin/staff; add form should be collapsible |
| Audit | `client.html` | audit events | Admin only |
| Automation | `client.html` | automation rules/templates/logs | Loading state should not flash zero/no data |
| Private files | `client.html`, `private-downloads.js`, `supabase/functions/private-download/` | The server checks the caller and exact file through `can_download_private_file`. The browser rechecks before saving. |
| Lease preparation worksheet | `client.html` | Selected lease and locally entered proposals | Copy or download an editable worksheet |

## When To Touch SQL

Touch `rentradar_loop1_schema.sql` only when the change requires tables, columns, policies, functions, storage buckets, storage policies, realtime publication, or backend permission checks.

For ordinary UI text, layout, button placement, list rendering, or client-side validation, start in `client.html` or the public page involved.
