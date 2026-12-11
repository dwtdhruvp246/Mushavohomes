-- Authorize profile edits and derive invite grants from the server's stored invitation.
create schema if not exists mushavo_private;

create or replace function mushavo_private.guard_profile_fields()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  -- Internal onboarding/management functions run under their owner and check the actor themselves.
  if current_user not in ('anon', 'authenticated') or public.is_super_admin() then
    return new;
  end if;
  if old.id = auth.uid() then
    if old.archived_at is not null or old.access_suspended_at is not null
       or old.staff_subscription_status = 'suspended'
       or (to_jsonb(new) - array['full_name','phone'])
            is distinct from (to_jsonb(old) - array['full_name','phone']) then
      raise exception 'Only your name and phone number can be edited here.' using errcode = '42501';
    end if;
  elsif new.id is distinct from old.id or new.role is distinct from old.role
        or new.landlord_id is distinct from old.landlord_id
        or new.staff_type is distinct from old.staff_type
        or new.email_verified is distinct from old.email_verified
        or new.verified_at is distinct from old.verified_at then
    raise exception 'This account identity or assignment is managed by the platform.' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_profile_fields() from public, anon, authenticated;
drop trigger if exists profiles_guard_api_fields on public.profiles;
create trigger profiles_guard_api_fields before update on public.profiles
for each row execute function mushavo_private.guard_profile_fields();

drop policy if exists "profiles landlord manages owned users" on public.profiles;
drop policy if exists "profiles landlord reads owned users" on public.profiles;
create policy "profiles landlord reads owned users" on public.profiles for select to authenticated
using (landlord_id = (select auth.uid()) and public.is_landlord());

-- The browser presents the token. It may not assign an operational role, staff grants or country.
drop policy if exists "profiles invited users insert own profile" on public.profiles;
drop policy if exists "staff permissions invited staff insert own" on public.staff_permissions;
drop policy if exists "management staff permissions invited staff insert own" on public.management_staff_permissions;
drop policy if exists "invite tokens invited user mark used" on public.invite_tokens;
drop policy if exists "tenants invited tenant link own row" on public.tenants;
alter table public.invite_tokens add column if not exists accepted_by uuid references auth.users(id) on delete set null;

create or replace function public.accept_profile_invitation(
  p_token text, p_full_name text, p_phone text default null, p_id_number text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  account_email text;
  invite public.invite_tokens%rowtype;
  profile public.profiles%rowtype;
  is_ipm boolean;
  grant_table regclass;
  scope_column text;
  scope_id uuid;
  flag_columns text;
  flag_values text;
begin
  -- Lock the identity as well as the invitation so two invitations cannot create competing profiles.
  select lower(u.email) into account_email from auth.users u where u.id = actor for update;
  if account_email is null or nullif(trim(p_token), '') is null then
    raise exception 'Sign in with the email on this invitation.' using errcode = '42501';
  end if;
  select * into invite from public.invite_tokens
    where token = p_token and lower(email) = account_email for update;
  if not found then
    raise exception 'This invitation is unavailable for this account.' using errcode = '42501';
  end if;
  if invite.used and invite.accepted_by = actor then return; end if;
  if invite.used or invite.expires_at <= now() then
    raise exception 'This invitation is no longer active.' using errcode = '42501';
  end if;
  select * into profile from public.profiles where id = actor for update;
  if found and (invite.role <> 'tenant' or profile.role <> 'tenant'
      or profile.archived_at is not null or profile.access_suspended_at is not null) then
    raise exception 'This invitation cannot change an existing account.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null then raise exception 'Enter your name.'; end if;
  if invite.role = 'tenant' and (nullif(trim(p_phone), '') is null or nullif(trim(p_id_number), '') is null) then
    raise exception 'A phone number and national ID are required for this tenant invitation.';
  end if;
  is_ipm := invite.role = 'staff' and invite.metadata ->> 'staff_type' = 'freelancer';
  if profile.id is null then
    -- Account/subscription triggers must select the very invitation verified here.
    perform set_config('request.mushavo_accepted_invite_id', invite.id::text, true);
    insert into public.profiles
      (id, email, full_name, phone, role, landlord_id, country_id, staff_type, staff_max_landlords,
       staff_max_properties_per_landlord, staff_subscription_status, staff_subscription_expires_at)
    values
      (actor, account_email, trim(p_full_name),
       case when invite.role = 'tenant' then nullif(trim(p_phone),'') else nullif(invite.metadata ->> 'phone','') end,
       invite.role, case when invite.role in ('staff','management_staff') then invite.landlord_id end,
       case when invite.role in ('landlord','management_leader','admin_staff') or is_ipm
         then coalesce(invite.country_id, nullif(invite.metadata ->> 'country_id','')::uuid) end,
       case when is_ipm then 'freelancer' else 'landlord' end,
       case when invite.role <> 'staff' then 2 else coalesce((invite.metadata ->> 'staff_max_landlords')::int, case when is_ipm then 2 else 1 end) end,
       case when invite.role <> 'staff' then 0 else coalesce((invite.metadata ->> 'staff_max_properties_per_landlord')::int, case when is_ipm then 5 else 0 end) end,
       case when invite.role = 'staff' then coalesce(invite.metadata ->> 'staff_subscription_status', case when is_ipm then 'free' else 'active' end) else 'free' end,
       case when invite.role = 'staff' then nullif(invite.metadata ->> 'staff_subscription_expires_at','')::date end);
  end if;

  if invite.role = 'tenant' then
    perform public.accept_tenant_invite(invite.id, p_full_name, p_phone, p_id_number);
  elsif invite.role = 'management_staff' or (invite.role = 'staff' and invite.landlord_id is not null) then
    if invite.role = 'management_staff' then
      grant_table := 'public.management_staff_permissions'::regclass;
      scope_column := 'management_company_id';
      scope_id := (invite.metadata ->> 'management_company_id')::uuid;
    else
      grant_table := 'public.staff_permissions'::regclass;
      scope_column := 'landlord_id';
      scope_id := invite.landlord_id;
    end if;
    -- Only existing boolean can_* columns may come from the invite. All omitted
    -- flags use the table defaults. Scope and the assignee are supplied separately.
    select string_agg(format(', %I', a.attname), '' order by a.attnum),
           string_agg(format(', ($5 ->> %L)::boolean', a.attname), '' order by a.attnum)
      into flag_columns, flag_values
      from pg_catalog.pg_attribute a where a.attrelid = grant_table and a.attnum > 0
        and not a.attisdropped and a.atttypid = 'boolean'::regtype
        and left(a.attname::text,4) = 'can_' and invite.metadata ? a.attname::text;
    execute format('insert into %s (%I, staff_profile_id, all_properties, property_ids, accepted_at%s)
                    values ($1, $2, $3, $4, now()%s)', grant_table, scope_column,
                    coalesce(flag_columns,''), coalesce(flag_values,''))
      using scope_id, actor, coalesce((invite.metadata ->> 'all_properties')::boolean, false),
            public.uuid_array_from_jsonb(invite.metadata -> 'property_ids'), invite.metadata;
  end if;
  update public.invite_tokens set used = true, accepted_by = actor where id = invite.id;
end;
$$;
revoke all on function public.accept_profile_invitation(text,text,text,text) from public, anon, authenticated;
grant execute on function public.accept_profile_invitation(text,text,text,text) to authenticated;
-- Internal callers retain their function-owner privileges. These routines expose
-- unrestricted ledger rows or global notification work if called directly.
revoke execute on function public.recalculate_charge_paid(uuid), public.check_lease_expiries(),
  public.accept_tenant_invite(uuid), public.accept_tenant_invite(uuid,text,text,text)
  from public, anon, authenticated;
grant execute on function public.check_lease_expiries() to service_role;

create or replace function public.handle_landlord_subscription_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  requester_type text;
  staff_request_id uuid;
begin
  if new.role <> 'landlord' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'landlord';

  if matching_invite.id is not null then
    update public.profiles p
    set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
    where p.id = new.id
      and p.country_id is null;

    if exists (select 1 from public.landlord_subscriptions ls where ls.invite_token_id = matching_invite.id) then
      update public.landlord_subscriptions ls
      set landlord_id = new.id,
          country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          updated_at = now()
      where ls.invite_token_id = matching_invite.id
        and ls.landlord_id is null;
    else
      update public.landlord_subscriptions ls
      set country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          invite_token_id = coalesce(ls.invite_token_id, matching_invite.id),
          updated_at = now()
      where ls.landlord_id = new.id;

      if not found then
        insert into public.landlord_subscriptions (
          landlord_id,
          country_id,
          subscription_plan,
          property_limit,
          unit_limit,
          personal_staff_limit,
          partner_connection_limit,
          status,
          expires_at,
          invite_token_id,
          notes
        )
        values (
          new.id,
          coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), 'free'),
          coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, 0),
          coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, 'active'),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, '2099-12-31 23:59:59+00'),
          matching_invite.id,
          'Free landlord plan created from partner invitation.'
        );
      end if;
    end if;

    requester_type := matching_invite.metadata ->> 'requested_by_type';

    if requester_type = 'ipm' and nullif(matching_invite.metadata ->> 'staff_profile_id', '') is not null then
      update public.staff_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code
      where staff_profile_id = (matching_invite.metadata ->> 'staff_profile_id')::uuid
        and landlord_id = new.id
        and status = 'pending'
      returning id into staff_request_id;

      if staff_request_id is null then
        insert into public.staff_landlord_requests (staff_profile_id, landlord_id, landlord_code, status)
        values ((matching_invite.metadata ->> 'staff_profile_id')::uuid, new.id, new.landlord_code, 'pending')
        returning id into staff_request_id;
      end if;
    elsif requester_type = 'management' and nullif(matching_invite.metadata ->> 'management_company_id', '') is not null then
      update public.management_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code,
          reviewed_at = null,
          reviewed_by = null
      where management_company_id = (matching_invite.metadata ->> 'management_company_id')::uuid
        and landlord_id = new.id
        and status = 'pending';

      if not found then
        insert into public.management_landlord_requests (
          management_company_id,
          leader_profile_id,
          landlord_id,
          landlord_code,
          status
        )
        values (
          (matching_invite.metadata ->> 'management_company_id')::uuid,
          (matching_invite.metadata ->> 'leader_profile_id')::uuid,
          new.id,
          new.landlord_code,
          'pending'
        );
      end if;
    end if;

    update public.invite_tokens
    set used = true
    where id = matching_invite.id;
  end if;

  return new;
end;
$$;

create or replace function public.handle_management_company_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
begin
  if new.role <> 'management_leader' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'management_leader';

  insert into public.management_companies (
    leader_profile_id,
    country_id,
    company_name,
    phone,
    max_landlords,
    max_properties,
    max_staff,
    subscription_status,
    subscription_expires_at,
    notes
  )
  values (
    new.id,
    coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
    coalesce(nullif(matching_invite.metadata ->> 'company_name', ''), new.full_name),
    coalesce(new.phone, matching_invite.metadata ->> 'phone'),
    coalesce((matching_invite.metadata ->> 'max_landlords')::integer, 2),
    coalesce((matching_invite.metadata ->> 'max_properties')::integer, 10),
    coalesce((matching_invite.metadata ->> 'max_staff')::integer, 3),
    coalesce(nullif(matching_invite.metadata ->> 'subscription_status', ''), 'trial'),
    nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::date,
    coalesce(matching_invite.metadata ->> 'notes', '')
  )
  on conflict (leader_profile_id)
  do update set
    country_id = coalesce(excluded.country_id, public.management_companies.country_id),
    company_name = excluded.company_name,
    phone = excluded.phone,
    max_landlords = excluded.max_landlords,
    max_properties = excluded.max_properties,
    max_staff = excluded.max_staff,
    subscription_status = excluded.subscription_status,
    subscription_expires_at = excluded.subscription_expires_at,
    notes = excluded.notes;

  update public.profiles p
  set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
  where p.id = new.id
    and p.country_id is null;

  return new;
end;
$$;

create or replace function public.handle_admin_staff_country_assignments()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  country_text text;
  country_uuid uuid;
begin
  if new.role <> 'admin_staff' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'admin_staff';

  if new.country_id is not null then
    insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
    values (new.id, new.country_id)
    on conflict do nothing;
  end if;

  if matching_invite.id is not null and jsonb_typeof(matching_invite.metadata -> 'country_ids') = 'array' then
    for country_text in
      select jsonb_array_elements_text(matching_invite.metadata -> 'country_ids')
    loop
      begin
        country_uuid := nullif(country_text, '')::uuid;
        insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
        values (new.id, country_uuid)
        on conflict do nothing;
      exception when invalid_text_representation then
        country_uuid := null;
      end;
    end loop;
  end if;

  return new;
end;
$$;

-- Keep the mutation trail without retaining another copy of IDs, enquiries and other field values.
create or replace function public.audit_table_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  actor_row public.profiles%rowtype;
  row_data jsonb;
  old_data jsonb;
  new_data jsonb;
  action_name text;
  target_uuid uuid;
  landlord_uuid uuid;
  country_uuid uuid;
begin
  select * into actor_row from public.profiles where id = auth.uid();

  if tg_op = 'DELETE' then
    row_data := to_jsonb(old);
    old_data := to_jsonb(old);
    new_data := null;
    action_name := 'delete';
  elsif tg_op = 'INSERT' then
    row_data := to_jsonb(new);
    old_data := null;
    new_data := to_jsonb(new);
    action_name := 'insert';
  else
    row_data := to_jsonb(new);
    old_data := to_jsonb(old);
    new_data := to_jsonb(new);

    if coalesce(old_data->>'archived_at','') is distinct from coalesce(new_data->>'archived_at','') and coalesce(new_data->>'archived_at','') <> '' then
      action_name := 'archive';
    elsif coalesce(old_data->>'status','') is distinct from coalesce(new_data->>'status','')
      and lower(coalesce(new_data->>'status','')) in ('accepted','approved','active','verified') then
      action_name := 'approve';
    else
      action_name := 'update';
    end if;
  end if;

  begin target_uuid := nullif(row_data->>'id','')::uuid; exception when others then target_uuid := null; end;
  begin landlord_uuid := nullif(row_data->>'landlord_id','')::uuid; exception when others then landlord_uuid := null; end;

  if landlord_uuid is null and tg_table_name = 'profiles' and row_data->>'role' = 'landlord' then
    landlord_uuid := target_uuid;
  end if;

  begin country_uuid := nullif(row_data->>'country_id','')::uuid; exception when others then country_uuid := null; end;

  if country_uuid is null and landlord_uuid is not null then
    select country_id into country_uuid from public.profiles where id = landlord_uuid;
  end if;

  insert into public.audit_logs (
    actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details
  ) values (
    actor_row.id,
    actor_row.role::text,
    action_name,
    tg_table_name,
    target_uuid,
    landlord_uuid,
    country_uuid,
    jsonb_build_object('changed_fields', coalesce((
      select jsonb_agg(field order by field)
      from jsonb_object_keys(coalesce(old_data, '{}'::jsonb) || coalesce(new_data, '{}'::jsonb)) as keys(field)
      where old_data -> field is distinct from new_data -> field
    ), '[]'::jsonb))
  );

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

-- The pre-login invite preview only needs a display name.
create or replace function public.validate_invite_token(p_token text)
returns table (
  id uuid,
  token text,
  email text,
  role public.user_role,
  landlord_id uuid,
  metadata jsonb,
  used boolean,
  expires_at timestamptz,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  return query
  select it.id, it.token, it.email, it.role, it.landlord_id,
         jsonb_strip_nulls(jsonb_build_object('full_name', coalesce(it.metadata ->> 'full_name', it.metadata ->> 'fullName'))),
         it.used, it.expires_at, it.created_at
  from public.invite_tokens it
  where it.token = p_token
    and it.used = false
    and it.expires_at > now();

  if not found then
    if not exists (select 1 from public.invite_tokens it where it.token = p_token) then
      raise exception 'Invite token not found.';
    elsif exists (select 1 from public.invite_tokens it where it.token = p_token and it.used = true) then
      raise exception 'Invite token has already been used.';
    else
      raise exception 'Invite token has expired.';
    end if;
  end if;
end;
$$;

-- Browser-reported views and exports are distinct from mutations recorded by database triggers.
create or replace function public.record_audit_event(
  p_action text, p_target_table text, p_target_id uuid default null,
  p_landlord_id uuid default null, p_country_id uuid default null, p_details jsonb default '{}'::jsonb
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor public.profiles%rowtype;
  event_source text := p_details ->> 'source';
begin
  select * into actor from public.profiles where id = auth.uid() and archived_at is null;
  if not found or p_action is null or p_action not in ('export','view_financial_record')
     or p_target_table is null or p_target_table not in ('payments','platform_payments','partner_payments','payment_submissions') then
    raise exception 'This audit event is unavailable.' using errcode = '42501';
  end if;
  if event_source is null or event_source not in
      ('dashboard_recent_payments','finance_csv','payment_receipt_pdf','platform_receipt_pdf','payment_proof') then
    event_source := null;
  end if;
  insert into public.audit_logs(actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details)
  values (actor.id, actor.role::text, p_action, p_target_table, p_target_id, p_landlord_id, p_country_id,
          jsonb_strip_nulls(jsonb_build_object('reported_by','client','source',event_source)));
end;
$$;
revoke execute on function public.record_audit_event(text,text,uuid,uuid,uuid,jsonb) from public, anon;
grant execute on function public.record_audit_event(text,text,uuid,uuid,uuid,jsonb) to authenticated;

revoke execute on function public.profile_insert_allowed(text,public.user_role,uuid),
  public.staff_permission_insert_allowed(uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean),
  public.management_staff_permission_insert_allowed(uuid,uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)
  from public, anon, authenticated;
