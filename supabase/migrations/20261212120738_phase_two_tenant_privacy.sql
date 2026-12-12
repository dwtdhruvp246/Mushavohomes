begin;

-- Phase 2. Retire structured national ID collection in every market. No public
-- lookup, matching index or disclosure function. Existing values are held apart
-- pending the owner's retention decision, including those of archived accounts.
create table if not exists mushavo_private.legacy_identity_data (
  source_table text not null,
  source_id uuid not null,
  auth_user_id uuid references auth.users(id) on delete no action,
  payload jsonb not null,
  quarantined_at timestamptz not null default transaction_timestamp(),
  check ((source_table in ('auth.users','auth.identities')) = (auth_user_id is not null)),
  primary key (source_table, source_id)
);
alter table mushavo_private.legacy_identity_data enable row level security;
revoke all on mushavo_private.legacy_identity_data from public, anon, authenticated, service_role;
create index if not exists legacy_identity_data_account_idx
  on mushavo_private.legacy_identity_data(auth_user_id) where auth_user_id is not null;

-- Run in a maintenance window with signups and writes paused. Never stream
-- old row images containing ID values or publish the private holding table.
do $$
begin
  if exists (
    select from pg_catalog.pg_publication_tables p
    join pg_catalog.pg_namespace n on n.nspname = p.schemaname
    join pg_catalog.pg_class c on c.relnamespace = n.oid and c.relname = p.tablename
    where p.pubname = 'supabase_realtime' and (
      c.oid = 'mushavo_private.legacy_identity_data'::regclass
      or (c.relreplident = 'f' and c.oid in (
        'public.tenants'::regclass, 'public.tenant_applications'::regclass,
        'public.invite_tokens'::regclass, 'public.audit_logs'::regclass,
        'auth.users'::regclass, 'auth.identities'::regclass
      ))
    )
  ) then
    raise exception 'Review Realtime membership and replica identity before moving private values.';
  end if;
end;
$$;

-- Exclusive writes during the copy prevent a later edit replacing the captured
-- value. If a source key was already quarantined and reappears, abort the whole
-- transaction for review instead of losing either copy.
lock table public.tenants, public.tenant_applications, public.invite_tokens, public.audit_logs
  in share row exclusive mode;

insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.tenants', id, jsonb_build_object('id_number', id_number)
from public.tenants where nullif(btrim(id_number), '') is not null;

-- Use the registration workflow's transaction-local write context. Keep the
-- audit trigger enabled. It records names of changed fields, never their values.
do $$
declare
  prior text := current_setting('request.mushavo_tenant_self_write', true);
begin
  perform set_config('request.mushavo_tenant_self_write', 'true', true);
  update public.tenants set id_number = null where id_number is not null;
  perform set_config('request.mushavo_tenant_self_write', coalesce(prior,''), true);
end;
$$;

insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.tenant_applications', id, jsonb_build_object('applicant_id_number', applicant_id_number)
from public.tenant_applications where nullif(btrim(applicant_id_number), '') is not null;
update public.tenant_applications set applicant_id_number = null where applicant_id_number is not null;

-- Old invitation code wrote an empty string for a missing ID. Do not put
-- ordinary invitations on hold when there is no actual value to protect.
insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.invite_tokens', id, jsonb_build_object('id_number', metadata->'id_number')
from public.invite_tokens where nullif(btrim(metadata->>'id_number'), '') is not null;
update public.invite_tokens set metadata = metadata - 'id_number' where metadata ? 'id_number';

-- Keep the event, actor, timestamp and unrelated history intact. Earlier
-- versions saved whole tenant rows under old/new, before field-name auditing.
with snapshots as (
  select id, jsonb_strip_nulls(jsonb_build_object(
    'id_number', details->'id_number',
    'applicant_id_number', details->'applicant_id_number',
    'old', nullif(jsonb_strip_nulls(jsonb_build_object(
      'id_number', details#>'{old,id_number}', 'applicant_id_number', details#>'{old,applicant_id_number}'
    )), '{}'::jsonb),
    'new', nullif(jsonb_strip_nulls(jsonb_build_object(
      'id_number', details#>'{new,id_number}', 'applicant_id_number', details#>'{new,applicant_id_number}'
    )), '{}'::jsonb)
  )) as payload
  from public.audit_logs
  where details ?| array['id_number','applicant_id_number']
     or (details->'old') ?| array['id_number','applicant_id_number']
     or (details->'new') ?| array['id_number','applicant_id_number']
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
  select 'public.audit_logs', id, payload from snapshots where payload <> '{}'::jsonb
  returning source_id
)
update public.audit_logs a set details = details - 'id_number' - 'applicant_id_number'
  #- '{old,id_number}' #- '{new,id_number}' #- '{old,applicant_id_number}' #- '{new,applicant_id_number}'
from archived where a.id = archived.source_id;

-- Only the app's tenant_direct marker and that account's email identity.
-- No new triggers, schema changes or writes to unrelated login providers.
with originals as (
  select id, raw_user_meta_data->'id_number' as number
  from auth.users
  where raw_user_meta_data->>'mushavo_signup' = 'tenant_direct'
    and nullif(btrim(raw_user_meta_data->>'id_number'), '') is not null
  for update
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, auth_user_id, payload)
  select 'auth.users', id, id, jsonb_build_object('id_number', number) from originals
  returning source_id
)
update auth.users u set raw_user_meta_data = raw_user_meta_data - 'id_number'
from archived where u.id = archived.source_id;

with originals as (
  select i.id, i.user_id, i.identity_data->'id_number' as number
  from auth.identities i join auth.users u on u.id = i.user_id
  where u.raw_user_meta_data->>'mushavo_signup' = 'tenant_direct'
    and i.provider = 'email' and nullif(btrim(i.identity_data->>'id_number'), '') is not null
  for update of i
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, auth_user_id, payload)
  select 'auth.identities', id, user_id, jsonb_build_object('id_number', number) from originals
  returning source_id
)
update auth.identities i set identity_data = identity_data - 'id_number'
from archived where i.id = archived.source_id;

-- Leave only NULL placeholders so older clients and historical migrations can
-- still address the same columns. Block direct writes even by table owners.
alter table public.tenants drop constraint if exists tenants_no_id_number,
  add constraint tenants_no_id_number check (id_number is null);
alter table public.tenant_applications drop constraint if exists tenant_applications_no_id_number,
  add constraint tenant_applications_no_id_number check (applicant_id_number is null);
alter table public.invite_tokens drop constraint if exists invite_tokens_no_id_number,
  add constraint invite_tokens_no_id_number check (not (metadata ? 'id_number'));

-- A permanent deletion or primary key change must not orphan a retained
-- value. Soft archive, restore, invitation acceptance and ordinary edits are
-- unchanged. Once the privacy owner disposes of an entry, the hold ends.
-- Auth copies use the account FK above, even after unlinking a provider.
create or replace function mushavo_private.guard_retained_identity_source()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and new.id is not distinct from old.id then return new; end if;
  if exists (
    select from mushavo_private.legacy_identity_data
    where source_table = tg_table_schema || '.' || tg_table_name and source_id = old.id
  ) then
    raise exception 'Retained records need a privacy review before permanent removal.'
      using errcode = '23503';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_retained_identity_source()
  from public, anon, authenticated, service_role;
do $$
declare
  source text;
begin
  foreach source in array array['tenants','tenant_applications','invite_tokens','audit_logs'] loop
    execute format('drop trigger if exists guard_retained_identity_source on public.%I', source);
    execute format('create trigger guard_retained_identity_source before delete or update of id on public.%I
      for each row execute function mushavo_private.guard_retained_identity_source()', source);
  end loop;
end;
$$;

-- A stale client might still send signup metadata to Auth. Once the actor
-- has completed a verified tenant registration, remove only this obsolete
-- app key from their own metadata and email identity. No new ID is retained.
create or replace function public.clear_completed_tenant_signup_id()
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
begin
  if actor is null or not exists (
    select 1 from auth.users u join public.profiles p on p.id = u.id
    where u.id = actor and u.email_confirmed_at is not null
      and u.raw_user_meta_data ->> 'mushavo_signup' = 'tenant_direct'
      and p.role = 'tenant' and p.archived_at is null and p.access_suspended_at is null
      and exists (select from public.tenants t where t.profile_id = actor and t.archived_at is null)
    for update of u
  ) then
    return;
  end if;
  update auth.users set raw_user_meta_data = raw_user_meta_data - 'id_number'
    where id = actor and raw_user_meta_data ? 'id_number';
  update auth.identities set identity_data = identity_data - 'id_number'
    where user_id = actor and provider = 'email' and identity_data ? 'id_number';
end;
$$;

-- Preserve the contract of older clients and internal callers, ignoring the
-- obsolete argument. Only email and phone comparisons remain.
create or replace function public.tenant_signup_identity_exists(
  p_email text default '',
  p_phone text default '',
  p_id_number text default ''
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if normalized_email <> '' and exists (
    select 1
    from auth.users u
    where lower(coalesce(u.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.profiles p
    where lower(coalesce(p.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from auth.users u
    where regexp_replace(coalesce(u.raw_user_meta_data ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  return false;
end;
$$;

create or replace function public.register_tenant_account(
  p_full_name text,
  p_phone text,
  p_id_number text,
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  user_id uuid := auth.uid();
  user_email text;
  normalized_email text;
  normalized_name text := trim(coalesce(p_full_name, ''));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  raw_phone text := trim(coalesce(p_phone, ''));
  tenant_id uuid;
  existing_profile public.profiles%rowtype;
begin
  if user_id is null then
    raise exception 'You must be signed in to create a tenant account.';
  end if;

  select lower(coalesce(u.email, '')) into user_email
  from auth.users u where u.id = user_id for update;

  select p.* into existing_profile from public.profiles p where p.id = user_id for update;
  if found then
    if existing_profile.role <> 'tenant' or existing_profile.archived_at is not null
       or existing_profile.access_suspended_at is not null then
      raise exception 'This account is not eligible for tenant signup.';
    end if;
    select t.id into tenant_id from public.tenants t
    where t.profile_id = user_id and t.archived_at is null
    order by (t.landlord_id is null) desc, t.created_at, t.id limit 1;
    if found then
      perform public.clear_completed_tenant_signup_id();
      return tenant_id;
    end if;
    if exists (select 1 from public.tenants t where t.profile_id = user_id) then
      raise exception 'Contact support to review the existing tenant record.';
    end if;
  end if;

  normalized_email := lower(trim(coalesce(user_email, '')));

  if normalized_name = '' or normalized_email = '' or length(normalized_phone) < 6 or p_country_id is null then
    raise exception 'Name, country, email and phone number are required.';
  end if;

  -- Serialize disabling this market with accepting a new direct registration.
  perform c.id from public.countries c
  where c.id = p_country_id and c.archived_at is null
    and (existing_profile.id is not null or c.market_enabled_at <= now())
  for share;
  if not found then
    raise exception 'Self-service signup is unavailable in this country.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || normalized_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));

  if exists (
    select 1
    from public.profiles p
    where p.id <> user_id
      and lower(coalesce(p.email, '')) = normalized_email
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.profiles p
    where p.id <> user_id
      and regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and lower(coalesce(t.email, '')) = normalized_email
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  insert into public.profiles (
    id,
    landlord_id,
    full_name,
    phone,
    email,
    role,
    country_id
  )
  values (
    user_id,
    null,
    normalized_name,
    raw_phone,
    normalized_email,
    'tenant',
    p_country_id
  ) on conflict (id) do nothing;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    country_id,
    invite_accepted
  )
  values (
    null,
    user_id,
    normalized_name,
    raw_phone,
    normalized_email,
    p_country_id,
    true
  )
  returning id into tenant_id;

  perform public.clear_completed_tenant_signup_id();
  return tenant_id;
end;
$$;

create or replace function public.create_tenant_invite(
  p_landlord_id uuid,
  p_full_name text,
  p_phone text,
  p_email text,
  p_id_number text
)
returns table (
  tenant_id uuid,
  invite_token text,
  tenant_email text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_name text := trim(coalesce(p_full_name, ''));
  new_token text := public.generate_invite_token(24);
  caller_role public.user_role;
  existing_tenant_profile_id uuid;
  landlord_name text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to invite tenants.';
  end if;

  if p_landlord_id is null then
    raise exception 'Landlord is required before inviting a tenant.';
  end if;

  caller_role := public.current_profile_role();

  if caller_role is null or not (
    (caller_role = 'landlord' and p_landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and p_landlord_id = public.current_landlord_id()
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and (
        public.management_permission_flag('can_add_tenants', p_landlord_id)
        or public.management_permission_flag('can_create_leases', p_landlord_id)
        or public.management_permission_flag('can_manage_leases', p_landlord_id)
      )
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = p_landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or p_landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to invite tenants for this landlord.';
  end if;

  if normalized_name = '' or normalized_email = '' then
    raise exception 'Tenant name and email are required.';
  end if;

  select p.id
  into existing_tenant_profile_id
  from public.profiles p
  where p.role = 'tenant'
    and p.archived_at is null
    and lower(p.email) = normalized_email
  limit 1;


  if exists (
    select 1
    from public.tenants t
    where t.landlord_id = p_landlord_id
      and lower(t.email) = normalized_email
      and t.archived_at is null
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    case when existing_tenant_profile_id is null then new_token else null end,
    false
  )
  returning id into tenant_id;

  if existing_tenant_profile_id is null then
    insert into public.invite_tokens (
      token,
      email,
      role,
      landlord_id,
      metadata,
      expires_at
    )
    values (
      new_token,
      normalized_email,
      'tenant',
      p_landlord_id,
      jsonb_build_object(
        'tenant_id', tenant_id,
        'full_name', normalized_name,
        'phone', coalesce(p_phone, '')
      ),
      now() + interval '48 hours'
    );
  end if;

  if existing_tenant_profile_id is not null then
    select coalesce(nullif(trim(full_name), ''), email)
    into landlord_name
    from public.profiles
    where id = p_landlord_id;

    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      existing_tenant_profile_id,
      p_landlord_id,
      'tenant_link_request',
      coalesce(landlord_name, 'A landlord') || ' requested to link your tenant account to their property. Accept or reject this request from Notifications.',
      tenant_id,
      'pending'
    );
  end if;

  invite_token := case when existing_tenant_profile_id is null then new_token else null end;
  tenant_email := normalized_email;
  return next;
end;
$$;

create or replace function public.accept_tenant_invite(
  p_invite_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_id_number text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  token_record public.invite_tokens%rowtype;
  profile_record public.profiles%rowtype;
  metadata_tenant_id uuid;
  linked_tenant_id uuid;
  normalized_name text := nullif(trim(coalesce(p_full_name, '')), '');
  normalized_phone text := nullif(trim(coalesce(p_phone, '')), '');
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'tenant' then
    raise exception 'Tenant profile not found for this account.';
  end if;

  select *
  into token_record
  from public.invite_tokens
  where id = p_invite_id
  for update;

  if not found then
    raise exception 'Invite token not found.';
  end if;

  if token_record.role <> 'tenant'
    or token_record.used = true
    or token_record.expires_at <= now()
    or lower(token_record.email) <> lower(profile_record.email) then
    raise exception 'This tenant invite is invalid, expired, or already used.';
  end if;

  if token_record.metadata ? 'tenant_id' then
    metadata_tenant_id := nullif(token_record.metadata ->> 'tenant_id', '')::uuid;
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  with tenant_to_link as (
    select t.id
    from public.tenants t
    where t.landlord_id = token_record.landlord_id
      and lower(t.email) = lower(token_record.email)
      and (t.profile_id is null or t.profile_id = profile_record.id)
      and (metadata_tenant_id is null or t.id = metadata_tenant_id)
      and t.archived_at is null
    order by case when t.id = metadata_tenant_id then 0 else 1 end, t.created_at desc
    limit 1
  )
  update public.tenants t
  set full_name = coalesce(normalized_name, t.full_name),
      phone = coalesce(normalized_phone, t.phone),
      profile_id = profile_record.id,
      invite_accepted = true,
      invite_token = token_record.token
  from tenant_to_link
  where t.id = tenant_to_link.id
  returning t.id into linked_tenant_id;

  if linked_tenant_id is null then
    insert into public.tenants (
      landlord_id,
      profile_id,
      full_name,
      phone,
      email,
      invite_token,
      invite_accepted
    )
    values (
      token_record.landlord_id,
      profile_record.id,
      coalesce(normalized_name, nullif(trim(profile_record.full_name), ''), token_record.metadata ->> 'full_name', token_record.email),
      coalesce(normalized_phone, nullif(trim(profile_record.phone), ''), nullif(trim(coalesce(token_record.metadata ->> 'phone', '')), '')),
      token_record.email,
      token_record.token,
      true
    )
    returning id into linked_tenant_id;
  end if;

  update public.profiles
  set full_name = coalesce(normalized_name, full_name),
      phone = coalesce(normalized_phone, phone),
      landlord_id = null,
      archived_at = null,
      archived_by = null
  where id = profile_record.id;

  update public.invite_tokens
  set used = true
  where id = token_record.id;

  return linked_tenant_id;
end;
$$;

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
  if invite.role = 'tenant' and nullif(trim(p_phone), '') is null then
    raise exception 'A phone number is required for this tenant invitation.';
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
    perform public.accept_tenant_invite(invite.id, p_full_name, p_phone, null);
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

-- ID-free RPCs for current clients. Use distinct required argument lists so
-- older migrations can still replay without removing function defaults.
create or replace function public.register_tenant_account(
  p_full_name text, p_phone text, p_country_id uuid
) returns uuid language sql security invoker set search_path = '' as $$
  select public.register_tenant_account(p_full_name, p_phone, null::text, p_country_id)
$$;
create or replace function public.create_tenant_invite(
  p_landlord_id uuid, p_full_name text, p_phone text, p_email text
) returns table(tenant_id uuid, invite_token text, tenant_email text)
language sql security invoker set search_path = '' as $$
  select * from public.create_tenant_invite(p_landlord_id, p_full_name, p_phone, p_email, null::text)
$$;

revoke all on function public.tenant_signup_identity_exists(text,text,text),
  public.accept_tenant_invite(uuid,text,text,text) from public, anon, authenticated;
revoke all on function public.register_tenant_account(text,text,uuid),
  public.register_tenant_account(text,text,text,uuid), public.create_tenant_invite(uuid,text,text,text),
  public.create_tenant_invite(uuid,text,text,text,text), public.accept_profile_invitation(text,text,text,text),
  public.clear_completed_tenant_signup_id() from public, anon;
grant execute on function public.register_tenant_account(text,text,uuid),
  public.register_tenant_account(text,text,text,uuid), public.create_tenant_invite(uuid,text,text,text),
  public.create_tenant_invite(uuid,text,text,text,text), public.accept_profile_invitation(text,text,text,text),
  public.clear_completed_tenant_signup_id() to authenticated;

-- Both new and already registered tenants can have a pending link. List only
-- the flag needed for the generic signup link, without requesting the token.
create or replace function public.has_signup_invitation(tenant public.tenants)
returns boolean language sql immutable security invoker set search_path = '' as $$
  select $1.archived_at is null and $1.profile_id is null and not $1.invite_accepted
    and nullif($1.invite_token, '') is not null
$$;
revoke all on function public.has_signup_invitation(public.tenants) from public, anon, service_role;
grant execute on function public.has_signup_invitation(public.tenants) to authenticated;

notify pgrst, 'reload schema';
commit;
