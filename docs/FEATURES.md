# Mushavo Feature Guide

This file summarizes what Mushavo is expected to do. Use it before making changes so product logic stays consistent.

## Roles

- Admin: owns the platform, sees all countries, accounts, finance, enquiries, notes, automation, pricing, audit, landlords, tenants, IPMs, PMCs, and staff.
- Admin staff: helps admin by assigned countries only. Should not see audit. Should not delete/archive landlords, IPMs, PMCs, or edit/delete payment history.
- Landlord: manages own properties, units, tenants, leases, rent, finance, staff, maintenance, inspections, listings, and leads.
- Landlord staff: staff created by one landlord. They only serve that landlord.
- Tenant: self-owned account. Accepts/rejects landlord link requests, pays rent/proofs, sees lease/unit/contact info, and can drop a landlord after vacancy conditions are met.
- IPM: Individual Portfolio Manager. Can connect to multiple landlords by request/approval and manage assigned scope.
- PMC: Property Management Company. Has a leader account and internal PMC staff.
- PMC staff: staff created under a PMC. They only serve that PMC and assigned PMC scope.

## Tenant Relationship Flow

1. Tenant can create their own account from `tenant-signup.html` in enabled markets. Registration uses verified sign-in, name, phone and country. Signup, invitations, lists and profile changes omit national ID numbers. See [Phase 2](PHASE_TWO_REVIEW.md) for restrictions on legacy records and private files.
2. A landlord or manager searches for a tenant by email. Editing the address clears the match and requires a new search.
3. If tenant exists, send a tenant-link request.
4. The tenant accepts or rejects the request in Notifications. Pending links and references stay above the latest 80 alerts, even after Mark all as read.
5. Only accepted tenants appear in the accepted tenant list.
6. Assignment to a unit and lease creation happen after acceptance.
7. If tenant rejects, the pending request should disappear.
8. If a unit is marked vacant, the tenant may drop the landlord relationship in settings.
9. Dropping the relationship must not delete historical payments, leases, or reports.

## Occupancy and property access

- Each property has a country. The Properties page shows the location on each card and offers a country filter when the portfolio spans multiple countries. Profile registration stays separate.
- A free landlord can use only their registered country for new properties. Hover, focus or tap the locked country control for the upgrade message. An active paid landlord can choose any available country and optionally override the currency for each property. The same owner rules apply to staff and managers acting for the owner.
- The upgrade starts existing properties in their owner’s registered country when known. A paid owner can correct the location after review. Missing registrations require review before a free account can add a property.
- A property draft stays with its original landlord. A portfolio manager must finish it or confirm discarding it before switching. A failed switch keeps the draft and original landlord.
- Add Unit keeps an unfinished draft per property and account in memory. Reopen the original property to resume. Save or Cancel clears that draft. Reloading or signing out clears all drafts.
- Changing portfolios clears the previous tenant and lease details, payment history and document selection. A cancelled or failed change preserves the existing view.
- Add Lease keeps the draft and PDF with the current user and landlord. Cancelling a landlord switch or a failed switch keeps the draft. Confirming a successful switch clears it. If the lease was created but the upload failed, open that lease and use Save PDF to retry.
- A company staff invitation can cover only buildings granted by the selected landlord. Changing landlords clears the building selection. For accepted employees, the property list follows the employee’s landlord and the company’s grant. Company staff need both grants to act on properties and units.
- When inviting personal staff, select at least one active property belonging to the landlord or explicitly choose All properties. This also applies when editing a pending invitation.
- Accepted personal staff and unexpired, unused personal invitations count toward the staff limit. Editing an existing pending invite does not consume another slot.
- Edit Unit preserves the current rent when changing the unit number or room counts. Changing rent requires unit editing and financial access for that landlord. If someone else changes the rent first, refresh and review their change before retrying.
- Mark Vacant identifies any visible active lease and asks before ending it. The database checks access and applies the lease and occupancy changes in one transaction. A hidden or changed active lease blocks the action.
- Change Tenant on an occupied unit requires permission to create and terminate leases. After confirmation, the database ends only the reviewed lease and creates the replacement together. If either step fails, the current tenancy remains intact. Vacant units only need lease creation rights.
- End each active tenancy separately before archiving a unit or property. Archiving a building requires permission to archive its remaining units. If any step fails, the whole archive rolls back.

## Tenant workspace

- Select a lease to see its landlord, unit, balance, payment periods and repairs. This tab remembers the selected lease and checks access again on reload. Unsubmitted text and files stay in memory per lease through background refreshes and switches. Reloading or signing out clears these drafts.
- If a chosen payment proof or repair photo fails to upload, select the file again on the saved entry. Approval waits for an outstanding payment proof. Repairs remain open while a missing photo is flagged.
- A tenant can review the requester, email and purpose before approving or rejecting a reference. The linked request and alert update together. A repeated response cannot reverse a decision.

## Admin account changes

- Expired account invitations cannot be copied or shared by QR. Use the replacement form to review the account and country before issuing a new invitation.
- Only the super admin can manage pricing. The list, Add Plan and Edit Plan share one USD catalog for landlords, IPMs and PMCs. Admin staff can use published options in authorised workflows. Account and property locations stay separate from pricing.
- Save country assignments and the admin staff profile together. Refresh and review the countries if another administrator changed them first.
- Changing a partner’s status within a custom plan preserves its negotiated limits. A reduction requires confirmation. Check the trial end date before saving a new trial.

## Landlord Signup And Free Plan

Editing an internal note leaves negotiated limits unchanged. Selecting a different plan loads its defaults. A reduction requires confirmation.

New landlords created directly or invited by IPM/PMC should default to:

- Plan/status: `Active - Free`
- 1 property
- 1 unit
- Finance page access
- 0 personal staff
- 1 IPM or PMC connection
- No visible expiry; show `Unlimited` or `-`

## Payments

- Rent payments affect tenant current rent balance.
- In Unit Detail, Log Payment locks the form while saving. Retry payment checks the same payment ID before resending an unconfirmed request. The tab remembers only the pending ID for that account and lease. A new payment after confirmation gets its own ID, even for the same amount.
- Other payments do not affect rent balance.
- Maintenance payments do not affect rent balance.
- Deposits are refundable/non-revenue and should not count as rent revenue.
- A pending deposit proof is not a verified receipt. Show verified amounts against the lease deposit; preserve historical paid declarations and flag contradictions for review. Refunds and deductions must reconcile to money actually held.
- Payment receipts show the recorded amount and identify an unknown currency. A single receipt does not establish a rent balance.
- Partner receipts use the fee record, paying landlord and receiving individual or company. Rental receipts identify the owner through the payment's lease. Export events identify the relevant payment table and record.
- Log Payment Manually starts a new draft on a lease change. The date and method return to their defaults and the note, proof and payment purpose are cleared. Only the selected active lease can receive the saved payment and its proof.

## Finance

- Settings → Operating currency sets one default across the landlord account, IPM or PMC. USD is the initial value. Only the account owner or company leader may change it. Staff inherit the relevant account setting.
- Free landlords choose a single default in Settings. New asking rents, leases and repair requests use the property currency when an active paid plan permits an override. Otherwise they use the owner’s default. An existing lease fixes the currency of its rent, proofs and deposits. Quotes follow the recorded repair currency.
- On downgrade the original property locations and saved preferences remain intact. New properties are restricted to the account country, overrides stop applying to new amounts and the converter becomes unavailable. Existing agreements and financial history keep their original currencies.
- Active IPMs and PMCs can choose a currency per fee or statement. A deliberate switch clears amounts so they can be entered in the selected currency. Company employees still need the relevant payment or statement permission.
- Finance offers active paid landlords, IPMs and PMC leaders a currency converter. Select a target for filtered revenue or choose a source currency to enter a separate amount. The estimate uses one dated snapshot, excludes deposits and never writes to the ledger. An unknown currency or unavailable rate blocks a combined estimate. Reports and exports retain recorded amounts.
- All accounts share one exchange-rate update. The first eligible conversion requests rates at most once per 24 hours, even after a failed attempt. Finance shows the provider's quote time and stops using quotes after 48 hours.
- Changing the default never converts or relabels historical amounts. Finance and pending rent separate totals by recorded currency. Records with no currency remain visible outside those totals.
- New Mushavo subscription pricing, offers, renewals and receipts require USD regardless of the operating currency. Historical receipts and associated refunds retain the original currency.

- Landlord finance belongs only to that landlord.
- IPM/PMC should not view a landlord's private rental finance page.
- IPM/PMC personal finance tracks payments they receive from landlords.
- Admin finance tracks platform payments from landlords, IPMs, and PMCs.
- Use the short reference beside matching building or landlord names to filter a financial report. CSV exports follow the selected record.
- Dashboard cash and recent receipts cover all markets assigned to the signed-in administrator. Changing the Finance country selection leaves the dashboard scope unchanged.
- Admin Finance reports gross platform receipts, completed refunds and net cash by original currency, for all time and the current UTC month. Each cash movement uses its receipt or return date. Legacy receipts with an unrecorded currency are shown as counts. Admin staff see only their assigned markets.
- Admin staff can view/record according to scope but must not edit/delete payment history.

## Permissions

Pages should generally remain visible. Missing permission should hide or block sensitive actions.

Parent-child examples:

- Cannot edit property without view property.
- Cannot archive property without view property.
- Cannot view/edit/add/archive units without the relevant unit permissions.
- Cannot assign tenant unless tenant relationship and unit scope are valid.
- Cannot assign maintenance to staff outside the account/scope.

## Maintenance

Maintenance should separate:

- Viewing requests.
- Creating/logging requests.
- Assigning staff.
- Updating status.
- Adding resolution notes.
- Quotes/activity/history.

Staff assignment must only show staff who belong to the relevant landlord, PMC, or allowed IPM/PMC scope.

Internal repairs use the owner of the selected unit. Any linked lease must be current and belong to that unit and owner. If the photo fails, reopen Maintenance, choose the file on the saved request and use Retry photo upload. The request stays open and its original ID is reused.

## Inspections

Inspections include move-in, routine, and move-out records, photos/videos, meter readings, room conditions, signatures, locking records, comparisons, and deposit deduction evidence.

Inspection actions should require the correct property/unit/tenant/lease context. Do not allow inspection workflows to create implicit leases.

- A move-out comparison must use the same unit, lease and tenant. If there is no matching move-in inspection, leave the comparison blank.
- Tenants type their name separately for each report or revision. Changing reports clears the name.
- A tenant signature seals the reviewed content and its evidence immediately, even before management uses Lock Record.
- To correct a signed inspection, management uses **Create revision** on the latest signed version. This opens one unsigned draft for the original tenant and lease; it never assigns the replacement occupant. An ended lease is eligible while the original relationship remains available. The previous signed record and files remain viewable.
- Save the revised record as completed for a fresh tenant review and signature. A stale review or edit must be refreshed. Evidence is uploaded while the record is a draft, before it is submitted for signing.

## CRM And Public Listings

Public listing flow is enquiry/viewing first, not full document application.

- On the landlord dashboard, **Available Units** counts saved listings that are live, draft, paused or hidden. A published listing counts as live only while the public catalogue can display it. **View listings** opens the owner's listing cards, which show the management type, viewing or editing access, rent and availability. Expand the details for the public area, description and uploaded photos. The summary reads no enquiry details.
- A paid, active landlord can publish for self-managed properties. Personal staff need the owner's explicit **Publish listings** permission and an approved assignment covering that property. Free owners can view their listings.
- On an externally managed property, only its assigned active IPM or PMC can publish, including for Free owners. An approved PMC employee needs both the landlord's grant to the company and the company's grant to the employee for that property. The landlord retains read-only access. A lapsed plan or missing grant on an approved assignment does not transfer publishing rights back to the owner.
- The same rules cover drafts, edits, pauses and photo changes. Only the uploader can delete an uploaded image. When reviewing a paused listing, an authorised publisher may remove another publisher's photo from the listing without deleting the original file. Viewing a listing grants no additional access to leads.
- Public results, photos and new enquiries check the recorded publisher's current authority. Loss of publishing authority, a management handover or loss of eligibility pauses the listing. A plan or contract that expires between edits takes it out of the catalogue immediately. It appears paused in the dashboard and the next relevant change records the pause before any renewal can make it visible. The authorised publisher must check the details and explicitly republish. Existing drafts and paused listings stay private. Listings have no fixed lifetime. Available Now requires a vacant unit with no active lease. A tenancy change or extension pauses the listing and clears any previous non-renewal decision.
- An occupied unit may be advertised as Available Soon only in the final 30 days of the active lease, including the end date, after explicit confirmation that it will not be renewed. The landlord or an assigned IPM or PMC leader with publishing and lease viewing and editing rights can confirm or withdraw. Staff cannot make this decision. It never changes the lease or publishes the listing. The available date must be the day after the lease ends. If the lease has ended, confirm vacancy before relisting. Dates use the UTC calendar.
- Public asking rents display the recorded unit currency. Older listings without a recorded code keep the original market fallback. Missing currencies are labelled explicitly. Listings, enquiries and viewings follow the property country. Select a rent currency to apply a price range when a market contains several currencies.
- Exact address stays hidden.
- Listing leads are separate from general contact enquiries. Each new enquiry or viewing request notifies the self-managing paid owner, assigned IPM or assigned PMC leader. The listing publisher does not decide who receives enquiries.
- A managed owner sees the listing status and total enquiry count without applicant names, contact information, messages or lead actions. An eligible listing remains visible if the manager lacks **Manage leads**. The contact button stays disabled until the owner restores the grant for that property.
- Approved personal staff on self-managed properties need **Manage leads**. PMC staff need both the company grant and their own grant for the property. **Schedule viewings** is additional. Changing the listing manager does not automatically disclose earlier applicants to a replacement manager. Existing country-scoped administration and tenant invitation checks still apply.
- Duplicate protection allows one enquiry or viewing request per listing and responsible inbox for the same email and phone in 24 hours. Formatting differences in phone numbers and email case do not create new contacts. Limits are five accepted requests per email or phone over ten minutes and twenty per listing in a minute. Rejections create no lead, appointment or alert. These controls use existing enquiries without collecting visitor IP addresses.
- Converted leads create tenant-link requests first, not automatic leases.

## Automation

Automation covers rent due reminders, lease expiry reminders, subscription expiry reminders, maintenance escalation, payment received notifications, overdue rent alerts, and message templates.

Automation status messages must clear when the user navigates to another page.

Rent reminders and suggested rent payments use the same lease-period charges and verified allocations as the outstanding-rent view. Pending proof is separate from cash received. A void or ambiguous period must not result in a guessed amount or a demand for payment. This does not turn on any automation schedule.

## AI1 · Optional AI lease drafting

Super Admin → AI Lease Drafting controls one provider across all markets. New installs start off, with no key and a zero monthly budget. For a pre-AI1 installation, apply `20261226080000_ai_lease_drafting.sql` first on a project with Vault. Apply `20261226090000_ai_lease_openrouter.sql` for AI1.1, then deploy all three files in `lease-drafting`. The original worker stays closed. Sign in again when prompted. Test connection checks access and model metadata without generating a draft. Saving a new key tests it again before replacing the Vault entry. Enter a fresh key after changing providers. Removing the key disables drafting. Prior settings survive a failed check. Keep the provider's own spending controls in place.

Leases → Prepare lease details keeps the existing worksheet local. Free and paid owners can request drafts for their own saved leases. An active IPM or PMC leader needs a matching assignment and permission to create or edit leases. Personal staff, company employees, tenants and administrators cannot generate. The service checks the live session, selection and grants again before returning text. Only the property country and preset terms enter the prompt. Review and edit the English clauses locally. Copying or downloading never starts another API request.

Daily defaults are 1 request for free owners, 5 for paid owners and 5 for managers per account. Zero blocks a tier. UTC calendar limits include unsuccessful generation attempts. For direct providers the service reserves an estimate for 4,000 input and 3,000 output tokens before sending, then uses reported usage when available. Ambiguous timeouts retain their reservation. The budget covers estimated model charges. Taxes, price changes and provider billing rules can affect actual invoices.

The server catalogue restricts provider hosts and model IDs. Check [OpenAI](https://openai.com/api/pricing/), [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing) and [Gemini](https://ai.google.dev/gemini-api/docs/pricing) prices before activation and update the server catalogue when pricing changes. Adding another API requires a reviewed adapter and isolated tests. Never commit keys or log request bodies.

### AI1.1 · OpenRouter

With no saved key, the panel suggests OpenRouter. Discovery reads its public catalogue. **Refresh models** with a dedicated inference key checks eligible models and the shared daily quota for that account. It clears the field after use. Type the model name or provider, select a primary and up to three distinct ordered backups. **Test and save** verifies the selection before changing Vault. **Test model** requires separate confirmation, sends a fixed fictional example to the primary only, and can use a free request even while drafting is off.

OpenRouter always uses a zero budget and named `:free` chat models. The service checks the current [model catalogue](https://openrouter.ai/docs/api_reference/models) and sets zero prompt, completion and request price ceilings, disables automatic upstream fallbacks and requests [no provider data collection](https://openrouter.ai/docs/guides/routing/provider-selection). Use a dedicated workspace with no forced plugins, paid tools, outside provider keys or auto top-ups. Keep prompt logging off. Restrictive privacy settings can reduce availability. A [quota](https://openrouter.ai/docs/api_reference/limits) check reads the provider's shared counter. Use Refresh models to update it. Never put the credential in a repository, ticket or chat.

The confirmation screen lists possible backups. Each request checks the current catalogue again. A removed model can be skipped. The next selected model is tried only if eligible, within the remaining allowance and after checking that the pending draft and permissions are still valid. Provider attempts share one Mushavo draft reservation. The successful model is recorded in activity and shown with the draft. No paid or random model is substituted. The manual worksheet remains available when the provider cannot draft. Switch off the free configuration before enabling a paid provider.
