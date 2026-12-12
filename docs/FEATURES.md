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
2. Landlord/IPM/PMC searches tenant by email.
3. If tenant exists, send a tenant-link request.
4. Tenant accepts or rejects from notifications.
5. Only accepted tenants appear in the accepted tenant list.
6. Assignment to a unit and lease creation happen after acceptance.
7. If tenant rejects, the pending request should disappear.
8. If a unit is marked vacant, the tenant may drop the landlord relationship in settings.
9. Dropping the relationship must not delete historical payments, leases, or reports.

## Landlord Signup And Free Plan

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
- Other payments do not affect rent balance.
- Maintenance payments do not affect rent balance.
- Deposits are refundable/non-revenue and should not count as rent revenue.
- A pending deposit proof is not a verified receipt. Show verified amounts against the lease deposit; preserve historical paid declarations and flag contradictions for review. Refunds and deductions must reconcile to money actually held.
- Payment receipts show the recorded amount and identify an unknown currency. A single receipt does not establish a rent balance.
- Manual rent logging should require a lease where rent is involved.

## Finance

- Landlord finance belongs only to that landlord.
- IPM/PMC should not view a landlord's private rental finance page.
- IPM/PMC personal finance tracks payments they receive from landlords.
- Admin finance tracks platform payments from landlords, IPMs, and PMCs.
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

## Inspections

Inspections include move-in, routine, and move-out records, photos/videos, meter readings, room conditions, signatures, locking records, comparisons, and deposit deduction evidence.

Inspection actions should require the correct property/unit/tenant/lease context. Do not allow inspection workflows to create implicit leases.

- A tenant signature seals the reviewed content and its evidence immediately, even before management uses Lock Record.
- To correct a signed inspection, management uses **Create revision** on the latest signed version. This opens one unsigned draft for the original tenant and lease; it never assigns the replacement occupant. An ended lease is eligible while the original relationship remains available. The previous signed record and files remain viewable.
- Save the revised record as completed for a fresh tenant review and signature. A stale review or edit must be refreshed. Evidence is uploaded while the record is a draft, before it is submitted for signing.

## CRM And Public Listings

Public listing flow is enquiry/viewing first, not full document application.

- Public users see only published listings.
- Public asking rents use the selected country's configured currency. If no currency is available, label it explicitly rather than assuming USD.
- Exact address stays hidden.
- Listing leads are separate from general contact enquiries.
- Converted leads create tenant-link requests first, not automatic leases.

## Automation

Automation covers rent due reminders, lease expiry reminders, subscription expiry reminders, maintenance escalation, payment received notifications, overdue rent alerts, and message templates.

Automation status messages must clear when the user navigates to another page.

Rent reminders and suggested rent payments use the same lease-period charges and verified allocations as the outstanding-rent view. Pending proof is separate from cash received. A void or ambiguous period must not result in a guessed amount or a demand for payment. This does not turn on any automation schedule.
