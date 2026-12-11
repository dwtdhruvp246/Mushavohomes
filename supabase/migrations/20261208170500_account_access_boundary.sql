begin;

-- Own account only. Reading entitlements as the table owner avoids recursive profile RLS.
create or replace function public.my_account_access_state()
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  actor public.profiles;
  owner_profile public.profiles;
  plan public.landlord_subscriptions;
  company public.management_companies;
  parent_id uuid;
  parent_ids uuid[];
  today_utc date := (now() at time zone 'UTC')::date;
begin
  select * into actor from public.profiles where id = auth.uid();
  if not found then return 'onboarding'; end if;
  if actor.archived_at is not null then return 'archived'; end if;
  if actor.access_suspended_at is not null or actor.staff_subscription_status = 'suspended' then return 'suspended'; end if;

  if actor.role = 'staff' and actor.staff_type = 'freelancer' then
    if actor.staff_subscription_expires_at < today_utc then return 'expired'; end if;
  elsif actor.role in ('landlord', 'staff') then
    if actor.role = 'landlord' then
      parent_id := actor.id;
    else
      -- Legacy personal staff can have a single approved parent before the profile pointer is populated.
      select array_agg(sp.landlord_id) into parent_ids from public.staff_permissions sp
      where sp.staff_profile_id = actor.id and sp.status = 'approved'
        and (actor.landlord_id is null or sp.landlord_id = actor.landlord_id);
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      parent_id := parent_ids[1];
      select * into owner_profile from public.profiles where id = parent_id and role = 'landlord';
      if not found or owner_profile.archived_at is not null or owner_profile.access_suspended_at is not null
         or owner_profile.staff_subscription_status = 'suspended' then return 'suspended'; end if;
    end if;
    select * into plan from public.landlord_subscriptions where landlord_id = parent_id
      order by coalesce(updated_at, created_at, expires_at) desc, created_at desc, id desc limit 1;
    if not found then return 'pending'; end if;
    if plan.access_suspended_at is not null or plan.status = 'suspended' then return 'suspended'; end if;
    if not (plan.status = 'active' and plan.subscription_plan = 'free')
       and (plan.expires_at at time zone 'UTC')::date < today_utc then return 'expired'; end if;
  elsif actor.role in ('management_leader', 'management_staff') then
    if actor.role = 'management_leader' then
      select * into company from public.management_companies where leader_profile_id = actor.id;
    else
      select array_agg(msp.management_company_id) into parent_ids from public.management_staff_permissions msp
        where msp.staff_profile_id = actor.id and msp.status = 'approved';
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      select * into company from public.management_companies where id = parent_ids[1];
    end if;
    if company.id is null then return 'pending'; end if;
    if company.archived_at is not null or company.access_suspended_at is not null or company.subscription_status = 'suspended'
       then return 'suspended'; end if;
    if actor.role = 'management_staff' and exists (select from public.profiles where id = company.leader_profile_id
       and (archived_at is not null or access_suspended_at is not null or staff_subscription_status = 'suspended')) then return 'suspended'; end if;
    if company.subscription_expires_at < today_utc then return 'expired'; end if;
  end if;
  return 'active';
end;
$$;
revoke all on function public.my_account_access_state() from public, anon, authenticated;
grant execute on function public.my_account_access_state() to authenticated;

-- A restrictive policy is ANDed with existing per-record permissions. The named table list
-- intentionally excludes other applications' tables and provider-managed schemas.
do $$
declare
  relation_name text;
  predicate text;
begin
  foreach relation_name in array array[
    'countries','pricing_plans','profiles','enquiries','invite_tokens','landlord_subscriptions',
    'landlord_subscription_admin_notes','admin_notes','admin_staff_country_assignments','platform_payments',
    'properties','units','staff_permissions','staff_landlord_requests','management_companies',
    'management_landlord_requests','management_landlord_permissions','partner_payments','partner_reconciliations',
    'management_staff_permissions','tenants','leases','payment_submissions','payments','lease_charges',
    'payment_allocations','lease_ledger_entries','finance_audit_events','receipt_counters','maintenance_requests',
    'maintenance_quotes','maintenance_activity','property_inspections','inspection_files','notifications',
    'push_subscriptions','tenant_applications','tenant_documents','lease_lifecycle_items','deposit_settlements',
    'tenant_reference_requests','telegram_link_tokens','unit_listings','listing_leads','viewing_requests',
    'lead_followups','lead_activity','audit_logs','automation_templates','automation_rules','automation_runs',
    'notification_preferences'
  ] loop
    predicate := '(select public.my_account_access_state()) = ''active''';
    if relation_name = 'countries' then
      predicate := '(select public.my_account_access_state()) in (''active'', ''onboarding'')';
    end if;
    execute format('drop policy if exists mushavo_account_access on public.%I', relation_name);
    execute format('create policy mushavo_account_access on public.%I as restrictive for all to authenticated using (%s) with check ((select public.my_account_access_state()) = ''active'')', relation_name, predicate);
  end loop;
end;
$$;

drop policy if exists mushavo_account_access on storage.objects;
create policy mushavo_account_access on storage.objects as restrictive for all to authenticated
using (bucket_id not in ('inspection-files','lease-documents','listing-photos','maintenance-photos','payment-proofs','tenant-documents')
       or (select public.my_account_access_state()) = 'active')
with check (bucket_id not in ('inspection-files','lease-documents','listing-photos','maintenance-photos','payment-proofs','tenant-documents')
       or (select public.my_account_access_state()) = 'active');

-- Run at the Data API boundary, including SECURITY DEFINER RPCs which can bypass RLS.
-- Preserve the deployment's existing pre-request hook. See docs/ACCOUNT_ACCESS.md for activation.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/delete_push_subscription') then return; end if;
  state := public.my_account_access_state();
  if state = 'active' then return; end if;
  if state = 'onboarding' and (
    request_path in ('/rpc/get_current_profile','/rpc/register_tenant_account','/rpc/register_free_landlord',
                     '/rpc/register_staff_with_landlord_code','/rpc/accept_profile_invitation',
                     '/rpc/validate_invite_token','/rpc/validate_landlord_code',
                     '/rpc/signup_markets','/rpc/signup_market_enabled')
    or (request_method in ('GET','HEAD') and request_path in ('/countries','/profiles'))
  ) then return; end if;
  raise insufficient_privilege using message = 'Account access is paused. Contact Mushavo Homes for support.';
end;
$$;
revoke all on function public.mushavo_guard_data_request() from public;
grant execute on function public.mushavo_guard_data_request() to anon, authenticated, service_role;
notify pgrst, 'reload schema';
commit;
