# Roles And Permissions

## Platform Roles

| Role | Purpose | Scope |
| --- | --- | --- |
| Admin | Platform owner | All countries and all account types |
| Admin staff | Country operator | Assigned countries only |
| Landlord | Property owner | Own account and delegated staff/partners |
| Landlord staff | Landlord employee | One landlord only |
| Tenant | Renter | Own tenant account and accepted landlord relationships |
| IPM | Individual Portfolio Manager | Approved landlord/property scope |
| PMC leader | Property Management Company leader | Own company and approved landlord/property scope |
| PMC staff | Staff under PMC | One PMC only, assigned by PMC leader |

## Property locations and currencies

Account registration determines the scope of profiles, leases and subscription billing. The property country controls visibility of buildings, units, listings and leads for country operators. Access to private inspection records and evidence requires both countries for admin staff. Super admin access and the owner, tenant and delegated permission checks are unchanged.

Only active paid landlord plans allow new foreign property locations and individual property currencies. Delegating entry to an IPM or PMC never extends the owner's plan. Managers can use multiple currencies in their own paid business accounts. Eligible owners, individual managers and company leaders may request rates. Employees cannot request rates or change account defaults.

## Profile and invitation controls

People can edit their own name and phone number in Settings. The signed-in invitation handler verifies the invitation token and account email, then applies the role, market, staff limits and property permissions stored by the inviter. Repeating an accepted invitation with the same account preserves the original assignment.

A whole-portfolio grant covers one landlord. A PMC employee needs both the company's grant and their own property assignment. The database checks the action against the contract for the property's owner. A landlord must have an accepted tenant relationship before assigning a lease. Tenant lookup returns the supplied email and whether a link request can be sent.

Platform administrators can archive a landlord relationship once its leases are closed. They can restore an accepted relationship that a platform administrator archived. A tenant's withdrawal requires a new invitation. A portfolio manager's archive action checks the landlord, properties and termination permissions for every active lease. An archive retains the tenant login, lease history, receipts and evidence files.

## Customer data and private files

Tenant signup and invitations use contact details. No app role, including super admin, can read the retained national ID archive. An identity-labelled tenant attachment stays restricted. Delegated payment proof downloads require both payment visibility and proof access within the approved property scope. Revoking a grant or archiving a tenant relationship blocks new downloads for the former recipient. See [Phase 2](PHASE_TWO_REVIEW.md) for deployment and retention limits.

## Admin Staff Limits

Admin staff may help manage assigned countries but should not:

- Open the Pricing editor or see audit logs.
- Delete landlords, IPMs, or PMCs.
- Archive landlords, IPMs, or PMCs.
- Edit or delete payment history.
- See countries not assigned to them in operational workflows.

## Permission Matrix Rules

Permissions must be parent-child aware.

Examples:

- `edit_property` requires `view_property`.
- `archive_property` requires `view_property`.
- `view_unit` requires `view_property`.
- `add_unit`, `edit_unit`, `archive_unit`, and `mark_unit_vacant` require `view_unit`.
- `edit_tenant` and `archive_tenant` require `view_tenant`.
- `create_lease`, `edit_lease`, `terminate_lease`, and `view_lease_documents` require `view_lease`.
- `verify_payment`, `reject_payment`, and `view_proof_files` require `view_payments`.
- `assign_maintenance` requires maintenance visibility and valid staff scope.

## UI And Backend Must Match

If a button is hidden because permission is missing, the backend must also reject the same action. If the backend rejects an action, show a friendly message instead of raw Supabase text.

Only landlords manage their personal staff directory. Only PMC leaders manage their company directory. A delegated Manage staff flag does not transfer these powers. A personal staff member with View finance can see the access explanation. Private rental income reports remain with the landlord.

Manual rent entries credit the lease immediately. Delegated staff need View payments and Verify payments for that property to record them. Log payments alone does not permit direct credits. Partner fee records use their own permissions.

Payment review: the owning landlord may approve or reject a pending submission. Delegated reviewers need view-payments access plus the specific Verify (approve) or Reject permission for that lease's landlord and property. For PMC staff, both company and staff grants must allow the action. A submitted decision cannot replace an earlier decision.

## Tenant Consent

Landlords, IPMs, and PMCs do not automatically own a tenant account.

Tenant relationship flow:

1. Search tenant by email.
2. If found, send request.
3. Tenant accepts or rejects.
4. Only after acceptance can the tenant be assigned to a unit/lease.
5. Rejection removes pending request.
6. Landlord history remains intact after relationship drop.

## Suspension And Expiry

Suspended:

- Admin/admin staff intentionally paused account.
- User sees account suspended page.
- Plan/status remains intact.
- Unsuspend restores access if subscription is otherwise valid.

Expired:

- Subscription date passed.
- User sees subscription expired page.
- Different message from suspension.

Free active:

- No meaningful expiry.
- Display `Unlimited` or `-`.
