begin;

-- Check the provider schema and read privilege before replacing any policy
-- dependency. Do not read account records or modify the managed Auth schema.
do $$
begin
  perform s.id, s.user_id, s.created_at, s.updated_at, s.refreshed_at, s.not_after, s.user_agent
    from auth.sessions s limit 0;
end;
$$;

-- Auth owns session creation and revocation. This app only reads provider session
-- metadata. Never store a password, token, user agent or IP address here.
create table if not exists mushavo_private.admin_session_activity (
  session_id uuid primary key,
  last_active_at timestamptz not null
);
alter table mushavo_private.admin_session_activity enable row level security;
revoke all on mushavo_private.admin_session_activity from public, anon, authenticated, service_role;

-- A refreshed JWT alone cannot extend the administrator's activity window.
-- Missing, mismatched, expired and signed-out sessions all fail closed.
create or replace function mushavo_private.current_session_id()
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare
  claimed text := auth.jwt()->>'session_id';
  result uuid;
begin
  if claimed is null or claimed !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return null;
  end if;
  select s.id into result
    from auth.sessions s
    left join public.profiles p on p.id = s.user_id
    left join mushavo_private.admin_session_activity a on a.session_id = s.id
   where s.id = claimed::uuid and s.user_id = auth.uid()
     and (s.not_after is null or s.not_after > statement_timestamp())
     and (p.role is null or p.role not in ('super_admin','admin_staff')
       or coalesce(a.last_active_at, s.created_at) > statement_timestamp() - interval '15 minutes');
  return result;
end;
$$;
revoke all on function mushavo_private.current_session_id() from public, anon, authenticated, service_role;

-- Use the provider's signed password event, not token issuance, token refresh,
-- user-editable profile metadata or a caller-supplied timestamp.
create or replace function public.has_recent_sign_in()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  methods jsonb := auth.jwt()->'amr';
  current_epoch numeric := extract(epoch from statement_timestamp());
begin
  if mushavo_private.current_session_id() is null or jsonb_typeof(methods) is distinct from 'array' then
    return false;
  end if;
  return exists (
    select from jsonb_array_elements(methods) as m
    where m->>'method' = 'password'
      and case when jsonb_typeof(m->'timestamp') = 'number'
        then (m->>'timestamp')::numeric between current_epoch - 600 and current_epoch + 5
        else false end
  );
end;
$$;

create or replace function public.record_admin_activity()
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare
  current_id uuid := mushavo_private.current_session_id();
begin
  if current_id is null then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;
  if not exists(select from public.profiles where id = auth.uid() and role in ('super_admin','admin_staff')) then
    raise insufficient_privilege using message = 'Administrator sign-in required.';
  end if;
  insert into mushavo_private.admin_session_activity as a(session_id,last_active_at)
    values(current_id,statement_timestamp())
    on conflict(session_id) do update set last_active_at = greatest(a.last_active_at,excluded.last_active_at);
  -- Discard old timestamps without attaching triggers or keys to Auth tables.
  delete from mushavo_private.admin_session_activity
    where last_active_at <= statement_timestamp() - interval '15 minutes';
  return true;
end;
$$;

-- Only return coarse labels. Last activity is an estimate from the provider
-- refresh, session update or an administrator interaction.
create or replace function public.my_active_sessions()
returns table(is_current boolean, device_label text, last_active_at timestamptz, created_at timestamptz)
language plpgsql stable security definer set search_path = '' set timezone = 'UTC' as $$
declare
  current_id uuid := mushavo_private.current_session_id();
  is_admin boolean;
begin
  if current_id is null then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;
  select exists(select from public.profiles where id = auth.uid() and role in ('super_admin','admin_staff')) into is_admin;
  return query
    select s.id = current_id,
      case when s.user_agent ~* '(Edg|EdgA|EdgiOS|Edge)/' then 'Edge'
           when s.user_agent ~* '(Firefox|FxiOS)/' then 'Firefox'
           when s.user_agent ~* '(Chrome|CriOS)/' then 'Chrome'
           when s.user_agent ~* 'Safari/' then 'Safari'
           else 'Browser' end ||
      case when s.user_agent ~* '(iPhone|iPad|iPod)' then ' on iOS'
           when s.user_agent ~* 'Android' then ' on Android'
           when s.user_agent ~* 'Windows' then ' on Windows'
           when s.user_agent ~* 'Macintosh' then ' on macOS'
           when s.user_agent ~* 'Linux' then ' on Linux'
           else '' end,
      greatest(s.created_at,s.updated_at,s.refreshed_at::timestamptz,a.last_active_at),s.created_at
    from auth.sessions s
    left join mushavo_private.admin_session_activity a on a.session_id = s.id
    where s.user_id = auth.uid()
      and (s.not_after is null or s.not_after > statement_timestamp())
      and (not is_admin or coalesce(a.last_active_at,s.created_at) > statement_timestamp() - interval '15 minutes')
    order by 1 desc, 3 desc nulls last;
end;
$$;

revoke all on function public.my_active_sessions(), public.record_admin_activity(), public.has_recent_sign_in()
  from public, anon, authenticated, service_role;
grant execute on function public.my_active_sessions(), public.record_admin_activity(), public.has_recent_sign_in()
  to authenticated;

-- Retain the established entitlement checks and the existing function binding
-- used by restrictive row and Storage policies, including outside the Data API.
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
  if mushavo_private.current_session_id() is null then return 'session_expired'; end if;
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

-- Preserve existing account exceptions, but only after validating the session.
-- The Data API must run this hook before EVERY request, including definer RPCs.
-- Keep the existing deployment hook composition described in docs/ACCOUNT_ACCESS.md.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := rtrim(current_setting('request.path', true), '/');
  request_method text := current_setting('request.method', true);
  state text;
begin
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path = '/rpc/my_account_access_state' then return; end if;
  state := public.my_account_access_state();
  if state = 'session_expired' then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;

  if request_path in (
    '/rpc/billing_accept_quote','/rpc/billing_issue_quote','/rpc/billing_issue_invoice',
    '/rpc/billing_record_payment','/rpc/billing_record_duplicate','/rpc/billing_complete_setup',
    '/rpc/billing_verify_cancellation','/rpc/billing_log_cancellation_notice','/rpc/billing_record_refund',
    '/rpc/archive_management_company','/rpc/unarchive_management_company','/rpc/delete_landlord_account',
    '/rpc/unarchive_landlord_account','/rpc/unarchive_staff_account','/rpc/delete_staff_account',
    '/rpc/delete_tenant_account','/rpc/set_tenant_relationship_archived',
    '/rpc/permanently_delete_landlord_account','/rpc/permanently_delete_management_staff_account',
    '/rpc/permanently_delete_staff_account','/rpc/permanently_delete_tenant_account',
    '/rpc/permanently_delete_management_company',
    '/rpc/approve_staff_landlord_request','/rpc/approve_staff_landlord_request_with_permissions',
    '/rpc/approve_management_landlord_request','/rpc/approve_management_landlord_request_with_permissions',
    '/rpc/unassign_management_landlord_permission'
  ) or (request_method in ('POST','PATCH','PUT','DELETE') and (
    request_path in ('/profiles','/admin_staff_country_assignments','/platform_payments',
      '/landlord_subscriptions','/pricing_plans','/countries','/management_companies',
      '/management_landlord_permissions','/management_staff_permissions','/staff_permissions')
    or (request_path = '/invite_tokens' and public.current_profile_role() in ('super_admin','admin_staff'))
  )) then
    if not public.has_recent_sign_in() then
      raise sqlstate 'PT403' using message = 'Please sign in with your password again to continue.';
    end if;
  end if;

  if state = 'active' or request_path in (
    '/rpc/my_active_sessions','/rpc/has_recent_sign_in','/rpc/submit_account_request',
    '/rpc/submit_cancellation_request','/rpc/delete_push_subscription','/rpc/billing_activate_due_access',
    '/rpc/billing_my_overview','/rpc/billing_accept_quote','/rpc/billing_decline_quote'
  ) then return; end if;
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
revoke all on function public.mushavo_guard_data_request() from public, anon, authenticated;
grant execute on function public.mushavo_guard_data_request() to anon, authenticated, service_role;
notify pgrst, 'reload schema';
commit;
