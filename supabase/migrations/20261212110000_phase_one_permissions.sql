-- Mushavo Phase 1.3. Apply as the app's migration owner, in one transaction.
-- A schema-specific REVOKE cannot cancel PostgreSQL's global PUBLIC default.
-- For this creator only, future functions in *any* schema must now grant access
-- explicitly. Also remove additive API-role defaults on the two app schemas.
-- Existing provider functions, other owners and service_role defaults are untouched.
alter default privileges revoke execute on functions from public, anon, authenticated;
alter default privileges in schema public, mushavo_private
  revoke execute on functions from public, anon, authenticated;

-- Anonymous pricing reads need no account or admin helpers. Authenticated users
-- keep published plans and staff visibility. The existing super-admin ALL policy
-- and restrictive account access policy continue to apply independently.
alter policy "pricing plans public read" on public.pricing_plans
  to anon, authenticated using (public_active);
drop policy if exists "pricing plans admin staff read" on public.pricing_plans;
create policy "pricing plans admin staff read" on public.pricing_plans
  for select to authenticated using (public.current_profile_role() = 'admin_staff');

-- These invoker routines use built-ins and explicitly qualified app relations.
-- Avoid inheriting an API caller's or job's search_path.
alter function public.external_assignment_scopes_overlap(boolean,uuid[],boolean,uuid[]) set search_path = '';
alter function public.generate_invite_token(integer) set search_path = '';
alter function public.generate_six_digit_code() set search_path = '';
alter function public.inspection_file_inspection_id(text) set search_path = '';
alter function public.lease_document_lease_id(text) set search_path = '';
alter function public.media_object_row_id(text) set search_path = '';
alter function public.normalize_permission_dependencies() set search_path = '';
alter function public.sorted_uuid_array(uuid[]) set search_path = '';
alter function public.staff_property_assignment_count(uuid,boolean,uuid[]) set search_path = '';
alter function public.tenant_document_lease_id(text) set search_path = '';
alter function public.tenant_document_tenant_id(text) set search_path = '';
alter function public.touch_updated_at() set search_path = '';
alter function public.uuid_array_from_jsonb(jsonb) set search_path = '';

-- Match only checked-in app signatures. New overloads, extensions and unrelated
-- routines are never selected by schema-wide wildcards. A missing signature
-- stops the migration so drift can be reviewed before granting access.
do $permissions$
declare
  -- Public website, pre-login checks, listing object reads and PostgREST hook.
  shared constant text[] := array[
    'can_read_listing_photo(text)',
    'get_public_unit_listings(uuid,text,numeric,numeric,numeric,text)',
    'mushavo_guard_data_request()',
    'signup_market_enabled(uuid)',
    'signup_markets(uuid)',
    'submit_account_request(text,text,text,text,text)',
    'submit_cancellation_request(uuid,text,text,text,text,text)',
    'submit_listing_lead(uuid,text,text,text,text,timestamptz)',
    'validate_invite_token(text)',
    'validate_landlord_code(text)'
  ];
  -- Browser RPCs. Actor, account status, relationship and permission checks
  -- remain mandatory inside the existing functions and request hook.
  signed_in constant text[] := array[
    'accept_payment_submission(uuid)',
    'accept_profile_invitation(text,text,text,text)',
    'add_listing_lead_followup(uuid,timestamptz,text,uuid)',
    'admin_note_assignees()',
    'admin_platform_cash_report()',
    'approve_management_landlord_request_with_permissions(uuid,jsonb)',
    'approve_staff_landlord_request_with_permissions(uuid,jsonb)',
    'archive_management_company(uuid)',
    'attach_maintenance_photo(uuid,text,text,integer)',
    'attach_payment_proof(uuid,text,text,integer)',
    'attach_payment_record_proof(uuid,text,text,integer)',
    'billing_accept_quote(uuid)',
    'billing_activate_due_access()',
    'billing_activate_due_entitlements(uuid)',
    'billing_admin_overview(uuid)',
    'billing_complete_setup(uuid,integer)',
    'billing_decline_quote(uuid,text)',
    'billing_issue_invoice(uuid,uuid)',
    'billing_issue_quote(uuid,text,text,numeric,jsonb,text,uuid,jsonb)',
    'billing_log_cancellation_notice(uuid,text,timestamptz,text,uuid)',
    'billing_my_overview()',
    'billing_record_duplicate(uuid,text,uuid)',
    'billing_record_payment(uuid,text,uuid,timestamptz)',
    'billing_record_refund(uuid,text,timestamptz)',
    'billing_verify_cancellation(uuid,uuid,text)',
    'clear_completed_tenant_signup_id()',
    'convert_listing_lead(uuid)',
    'create_inspection_revision(uuid)',
    'create_tenant_invite(uuid,text,text,text,text)',
    'create_tenant_reference_request(uuid,text,text,text)',
    'current_tenant_landlord()',
    'delete_landlord_account(uuid,uuid)',
    'delete_staff_account(uuid)',
    'delete_tenant_account(uuid)',
    'drop_tenant_landlord(uuid)',
    'get_active_rent_periods(uuid)',
    'get_current_profile()',
    'get_ended_lease_rent()',
    'get_listing_leads(text)',
    'get_manageable_listing_units()',
    'get_my_property_inspections()',
    'get_payment_form_rent_periods(uuid)',
    'link_current_tenant_account()',
    'lock_property_inspection(uuid)',
    'maintenance_assignable_staff(uuid)',
    'maintenance_assignable_units()',
    'my_account_access_state()',
    'permanently_delete_landlord_account(uuid,uuid)',
    'permanently_delete_management_company(uuid,uuid)',
    'permanently_delete_management_staff_account(uuid)',
    'permanently_delete_staff_account(uuid)',
    'permanently_delete_tenant_account(uuid)',
    'record_audit_event(text,text,uuid,uuid,uuid,jsonb)',
    'regenerate_landlord_code()',
    'register_free_landlord(text,text,uuid)',
    'register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz)',
    'register_staff_with_landlord_code(text,text,text)',
    'register_tenant_account(text,text,text,uuid)',
    'reject_management_landlord_request(uuid)',
    'reject_payment_submission(uuid,text)',
    'reject_staff_landlord_request(uuid)',
    'request_management_landlord_access(text)',
    'request_management_landlord_access_by_email(text)',
    'request_staff_landlord_access(text)',
    'request_staff_landlord_access_by_email(text)',
    'respond_tenant_link_request(uuid,boolean)',
    'respond_tenant_reference_request(uuid,boolean)',
    'run_automation_checks()',
    'save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz)',
    'schedule_listing_viewing(uuid,timestamptz,text)',
    'search_landlord_by_email(text)',
    'search_tenant_by_email(text,uuid)',
    'set_listing_lead_status(uuid,text,text)',
    'set_tenant_relationship_archived(uuid,boolean)',
    'sign_inspection_version(uuid,text,timestamptz)',
    'switch_staff_landlord(uuid)',
    'tenant_landlord_relationships()',
    'tenant_unit_contacts(uuid)',
    'toggle_listing_lead_saved(uuid,boolean)',
    'unarchive_landlord_account(uuid)',
    'unarchive_management_company(uuid)',
    'unarchive_staff_account(uuid)',
    'unassign_management_landlord_permission(uuid)',
    'unit_assigned_staff(uuid)',
    'upsert_unit_listing(uuid,text,text,text,text,text,date,boolean,boolean,text[],text[])',
    -- Computed lease columns, invite defaults and the signed-in push API.
    'delete_push_subscription(text)',
    'generate_invite_token(integer)',
    'pending_deposit_total(public.leases)',
    'upsert_push_subscription(text,text,text,text,text,text,text)',
    'verified_deposit_total(public.leases)',
    -- Direct dependencies of authenticated table and Storage policies.
    'admin_staff_can_access_landlord(uuid)',
    'admin_staff_can_access_unit(uuid)',
    'can_access_enquiry(uuid,text)',
    'can_access_inspection(uuid)',
    'can_manage_inspection(uuid)',
    'can_manage_inspection_file(text)',
    'can_manage_lease_document(text)',
    'can_manage_listing_photo(text)',
    'can_manage_maintenance_photo(text)',
    'can_manage_payment_proof(text)',
    'can_manage_tenant_document(text)',
    'can_read_inspection_file(text)',
    'can_read_lease_document(text)',
    'can_read_maintenance_photo(text)',
    'can_read_payment_proof(text)',
    'can_read_tenant_document(text)',
    'crm_can_access_lead(uuid,text)',
    'crm_can_access_property(uuid,text)',
    'current_landlord_id()',
    'current_management_company_id()',
    'current_profile_role()',
    'current_user_can_access_lease_finance(uuid)',
    'current_user_can_manage_lease_finance(uuid)',
    'is_admin_or_admin_staff()',
    'is_admin_staff_for_country(uuid)',
    'is_landlord()',
    'is_management_leader_for_company(uuid)',
    'is_management_staff_for_company(uuid)',
    'is_super_admin()',
    'is_super_admin_profile(uuid)',
    'landlord_can_add_property(uuid)',
    'landlord_can_invite_personal_staff(uuid)',
    'management_can_access_lease(uuid)',
    'management_can_access_property(uuid)',
    'management_can_access_tenant(uuid)',
    'management_can_access_unit(uuid)',
    'management_permission_flag(text,uuid)',
    'staff_can_access_lease(uuid)',
    'staff_can_access_property(uuid)',
    'staff_can_access_tenant(uuid)',
    'staff_can_access_unit(uuid)',
    'staff_permission_flag(text)',
    'tenant_can_access_property(uuid)'
  ];
  -- No browser entry point. Includes nested definer calls, superseded APIs,
  -- provisioning and service jobs. Existing explicit service grants are kept.
  internal_only constant text[] := array[
    'accept_tenant_invite(uuid)',
    'accept_tenant_invite(uuid,text,text,text)',
    'admin_staff_can_access_lease(uuid)',
    'admin_staff_can_access_property(uuid)',
    'admin_staff_can_access_tenant(uuid)',
    'allocate_payment_to_charge(uuid,uuid,numeric)',
    'approve_management_landlord_request(uuid)',
    'approve_staff_landlord_request(uuid)',
    'automation_preference_enabled(uuid,text)',
    'automation_template_message(text,text)',
    'can_create_inspection_for_unit(uuid)',
    'check_lease_expiries()',
    'complete_listing_followup(uuid)',
    'create_automation_notification(text,uuid,uuid,public.notification_type,text,uuid,text,uuid,text)',
    'create_super_admin(text,text)',
    'current_admin_staff_country_id()',
    'current_user_can_assign_maintenance_unit(uuid)',
    'drop_partner_landlord(text,uuid)',
    'ensure_deposit_charge_for_lease(uuid)',
    'ensure_rent_charges_for_lease(uuid,date)',
    'external_assignment_scopes_overlap(boolean,uuid[],boolean,uuid[])',
    'generate_six_digit_code()',
    'inspection_file_inspection_id(text)',
    'invite_landlord_from_ipm(text)',
    'invite_landlord_from_management(text)',
    'landlord_can_accept_partner_connection(uuid)',
    'landlord_can_add_unit(uuid)',
    'lease_document_lease_id(text)',
    'maintenance_assignee_allowed(uuid,uuid,uuid)',
    'management_permission_flag(text)',
    'management_staff_permission_insert_allowed(uuid,uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)',
    'media_object_row_id(text)',
    'profile_insert_allowed(text,public.user_role,uuid)',
    'property_unit_permission_allowed(text)',
    'property_unit_permission_allowed(text,uuid)',
    'recalculate_charge_paid(uuid)',
    'register_inspection_file(uuid,text,text,text,text,text,bigint)',
    'save_property_inspection(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text)',
    'search_tenant_by_email(text)',
    'signup_identity_exists(text,text)',
    'sorted_uuid_array(uuid[])',
    'staff_permission_insert_allowed(uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)',
    'staff_property_assignment_count(uuid,boolean,uuid[])',
    'tenant_document_lease_id(text)',
    'tenant_document_tenant_id(text)',
    'tenant_link_allowed(uuid,uuid,text)',
    'tenant_sign_inspection(uuid,text)',
    'tenant_signup_identity_exists(text,text,text)',
    'update_partner_landlord_contract(text,uuid,date,date)',
    'uuid_array_from_jsonb(jsonb)',
    -- PostgreSQL invokes attached triggers independently of caller EXECUTE.
    'assign_enquiry_country_id()',
    'assign_landlord_code()',
    'audit_finance_change()',
    'audit_table_change()',
    'enforce_active_tenant_relationship_unique()',
    'enforce_ipm_property_assignment_limit()',
    'enforce_lease_update_permissions()',
    'enforce_maintenance_assignment_scope()',
    'enforce_platform_payment_currency()',
    'enforce_property_update_permissions()',
    'enforce_tenant_update_permissions()',
    'enforce_unit_subscription_limit()',
    'enforce_unit_update_permissions()',
    'generate_receipt_number()',
    'guard_inspection_evidence_changes()',
    'guard_listing_lead_conversion()',
    'handle_admin_staff_country_assignments()',
    'handle_landlord_subscription_link()',
    'handle_management_company_link()',
    'handle_unit_status_from_lease()',
    'normalize_permission_dependencies()',
    'notify_maintenance_created()',
    'notify_maintenance_status_updated()',
    'notify_management_landlord_request_pending()',
    'notify_payment_recorded()',
    'notify_payment_submission_created()',
    'notify_payment_submission_reviewed()',
    'notify_staff_landlord_request_pending()',
    'prevent_external_assignment_overlap()',
    'prevent_locked_inspection_changes()',
    'prevent_management_staff_permission_overreach()',
    'record_maintenance_request_activity()',
    'sync_maintenance_quote_workflow()',
    'sync_payment_finance_entries()',
    'touch_updated_at()'
  ];
  signature text;
begin
  foreach signature in array shared || signed_in || internal_only loop
    -- Signatures are fixed constants above, with app-specific types qualified.
    execute format('revoke execute on function public.%s from public, anon, authenticated', signature);
    if signature = any(shared) then
      execute format('grant execute on function public.%s to anon, authenticated', signature);
    elsif signature = any(signed_in) then
      execute format('grant execute on function public.%s to authenticated', signature);
    end if;
  end loop;
end;
$permissions$;

notify pgrst, 'reload schema';
