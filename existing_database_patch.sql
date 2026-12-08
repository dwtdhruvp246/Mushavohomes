-- Existing-database patch for secure Mushavo Homes inspection and public-listing workflows.
-- Run this once in the Supabase SQL editor for the existing project.
-- Safe to rerun: functions are replaced and policies are dropped idempotently.

begin;

-- Older databases may not have the automation writer. Harden it if installed.
do $notification_writer_acl$
begin
  if to_regprocedure('public.create_automation_notification(text, uuid, uuid, public.notification_type, text, uuid, text, uuid, text)') is not null then
    revoke execute on function public.create_automation_notification(text, uuid, uuid, public.notification_type, text, uuid, text, uuid, text) from public, anon, authenticated;
  end if;
end;
$notification_writer_acl$;

-- Stage 15: store one secure Web Push subscription per browser endpoint.
-- A signed-in user may own multiple endpoints, while all ownership is derived
-- from auth.uid() inside the RPCs rather than accepted from browser input.
create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  p256dh_key text not null,
  auth_key text not null,
  device_label text,
  browser_name text,
  platform text,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_used_at timestamptz,
  constraint push_subscriptions_endpoint_not_blank check (length(trim(endpoint)) > 0),
  constraint push_subscriptions_endpoint_length check (length(endpoint) <= 2048),
  constraint push_subscriptions_p256dh_not_blank check (length(trim(p256dh_key)) > 0),
  constraint push_subscriptions_p256dh_length check (length(p256dh_key) <= 512),
  constraint push_subscriptions_auth_not_blank check (length(trim(auth_key)) > 0),
  constraint push_subscriptions_auth_length check (length(auth_key) <= 256),
  constraint push_subscriptions_device_label_length check (device_label is null or length(device_label) <= 120),
  constraint push_subscriptions_browser_name_length check (browser_name is null or length(browser_name) <= 80),
  constraint push_subscriptions_platform_length check (platform is null or length(platform) <= 80),
  constraint push_subscriptions_user_agent_length check (user_agent is null or length(user_agent) <= 1024)
);

create index if not exists push_subscriptions_user_id_idx
  on public.push_subscriptions (user_id, updated_at desc);
create index if not exists push_subscriptions_last_used_idx
  on public.push_subscriptions (last_used_at desc)
  where last_used_at is not null;

create or replace function public.upsert_push_subscription(
  p_endpoint text,
  p_p256dh_key text,
  p_auth_key text,
  p_device_label text default null,
  p_browser_name text default null,
  p_platform text default null,
  p_user_agent text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  current_user_id uuid := auth.uid();
  subscription_id uuid;
  normalized_endpoint text := trim(coalesce(p_endpoint, ''));
begin
  if current_user_id is null then
    raise exception 'You must be signed in to enable push notifications.';
  end if;

  if normalized_endpoint = '' or normalized_endpoint !~ '^https://' or length(normalized_endpoint) > 2048 then
    raise exception 'The push subscription endpoint is invalid.';
  end if;

  if nullif(trim(coalesce(p_p256dh_key, '')), '') is null
     or nullif(trim(coalesce(p_auth_key, '')), '') is null then
    raise exception 'The push subscription keys are incomplete.';
  end if;

  if length(p_p256dh_key) > 512 or length(p_auth_key) > 256 then
    raise exception 'The push subscription keys are invalid.';
  end if;

  if length(coalesce(p_device_label, '')) > 120
     or length(coalesce(p_browser_name, '')) > 80
     or length(coalesce(p_platform, '')) > 80
     or length(coalesce(p_user_agent, '')) > 1024 then
    raise exception 'The push subscription device information is too long.';
  end if;

  insert into public.push_subscriptions (
    user_id,
    endpoint,
    p256dh_key,
    auth_key,
    device_label,
    browser_name,
    platform,
    user_agent,
    last_used_at
  )
  values (
    current_user_id,
    normalized_endpoint,
    trim(p_p256dh_key),
    trim(p_auth_key),
    nullif(trim(coalesce(p_device_label, '')), ''),
    nullif(trim(coalesce(p_browser_name, '')), ''),
    nullif(trim(coalesce(p_platform, '')), ''),
    nullif(trim(coalesce(p_user_agent, '')), ''),
    now()
  )
  on conflict (endpoint) do update
  set user_id = excluded.user_id,
      p256dh_key = excluded.p256dh_key,
      auth_key = excluded.auth_key,
      device_label = excluded.device_label,
      browser_name = excluded.browser_name,
      platform = excluded.platform,
      user_agent = excluded.user_agent,
      updated_at = now(),
      last_used_at = now()
  where public.push_subscriptions.user_id = current_user_id
     or (
       public.push_subscriptions.p256dh_key = excluded.p256dh_key
       and public.push_subscriptions.auth_key = excluded.auth_key
     )
  returning id into subscription_id;

  if subscription_id is null then
    raise exception 'This push subscription belongs to another account.';
  end if;

  return subscription_id;
end;
$$;

create or replace function public.delete_push_subscription(p_endpoint text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  deleted_count integer;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to disable push notifications.';
  end if;

  delete from public.push_subscriptions
  where user_id = auth.uid()
    and endpoint = trim(coalesce(p_endpoint, ''));

  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

drop trigger if exists push_subscriptions_touch_updated_at on public.push_subscriptions;
create trigger push_subscriptions_touch_updated_at
before update on public.push_subscriptions
for each row execute function public.touch_updated_at();

alter table public.push_subscriptions enable row level security;

drop policy if exists "push subscriptions owner read" on public.push_subscriptions;
create policy "push subscriptions owner read"
on public.push_subscriptions for select to authenticated
using (user_id = auth.uid());

revoke all on public.push_subscriptions from public, anon, authenticated;
grant select on public.push_subscriptions to authenticated;

revoke execute on function public.upsert_push_subscription(text, text, text, text, text, text, text) from public, anon;
revoke execute on function public.delete_push_subscription(text) from public, anon;
grant execute on function public.upsert_push_subscription(text, text, text, text, text, text, text) to authenticated;
grant execute on function public.delete_push_subscription(text) to authenticated;

create or replace function public.can_create_inspection_for_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.properties p on p.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_unit(u.id)
        or p.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(u.id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
            or public.staff_permission_flag('can_edit_units')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(u.id)
          and (
            public.current_profile_role() = 'management_leader'
            or public.management_permission_flag('can_manage_maintenance')
            or public.management_permission_flag('can_create_maintenance')
            or public.management_permission_flag('can_add_resolution_notes')
            or public.management_permission_flag('can_edit_units')
          )
        )
      )
  )
$$;

create or replace function public.can_access_inspection(p_inspection_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
begin
  select *
  into inspection_row
  from public.property_inspections
  where id = p_inspection_id;

  if not found then
    return false;
  end if;

  if public.is_super_admin()
     or public.admin_staff_can_access_unit(inspection_row.unit_id)
     or inspection_row.landlord_id = auth.uid()
     or public.staff_can_access_unit(inspection_row.unit_id)
     or public.management_can_access_unit(inspection_row.unit_id) then
    return true;
  end if;

  return exists (
    select 1
    from public.tenants t
    join public.leases l
      on l.id = inspection_row.lease_id
     and l.tenant_id = t.id
     and l.unit_id = inspection_row.unit_id
     and l.landlord_id = inspection_row.landlord_id
    where t.id = inspection_row.tenant_id
      and t.profile_id = auth.uid()
      and t.archived_at is null
      and inspection_row.status in ('completed', 'locked')
  );
end;
$$;

create or replace function public.can_manage_inspection(p_inspection_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
begin
  select *
  into inspection_row
  from public.property_inspections
  where id = p_inspection_id;

  if not found then
    return false;
  end if;

  return public.can_create_inspection_for_unit(inspection_row.unit_id);
end;
$$;

create or replace function public.can_read_inspection_file(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.property_inspections pi
    where pi.id = public.inspection_file_inspection_id(p_object_name)
      and split_part(p_object_name, '/', 1) = pi.landlord_id::text
      and public.can_access_inspection(pi.id)
  )
$$;

create or replace function public.can_manage_inspection_file(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.property_inspections pi
    where pi.id = public.inspection_file_inspection_id(p_object_name)
      and split_part(p_object_name, '/', 1) = pi.landlord_id::text
      and pi.status <> 'locked'
      and public.can_manage_inspection(pi.id)
  )
$$;

create or replace function public.tenant_sign_inspection(
  p_inspection_id uuid,
  p_signature_name text
)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  signed_row public.property_inspections%rowtype;
begin
  if nullif(trim(p_signature_name), '') is null then
    raise exception 'Please enter the tenant signature name.';
  end if;

  update public.property_inspections pi
  set tenant_signature_name = trim(p_signature_name),
      tenant_signed_at = now(),
      updated_at = now(),
      updated_by = auth.uid()
  where pi.id = p_inspection_id
    and pi.status = 'completed'
    and pi.tenant_signed_at is null
    and exists (
      select 1
      from public.tenants t
      join public.leases l
        on l.id = pi.lease_id
       and l.tenant_id = t.id
       and l.unit_id = pi.unit_id
       and l.landlord_id = pi.landlord_id
      where t.id = pi.tenant_id
        and t.profile_id = auth.uid()
        and t.archived_at is null
    )
  returning * into signed_row;

  if not found then
    raise exception 'Inspection could not be signed.';
  end if;

  return signed_row;
end;
$$;

create or replace function public.save_property_inspection(
  p_inspection_id uuid,
  p_unit_id uuid,
  p_inspection_type text,
  p_status text,
  p_scheduled_for date,
  p_inspected_at timestamptz,
  p_compared_to_inspection_id uuid,
  p_meter_readings jsonb,
  p_room_conditions jsonb,
  p_summary_notes text,
  p_deposit_deduction_amount numeric,
  p_deposit_deduction_notes text
)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  property_uuid uuid;
  landlord_uuid uuid;
  lease_uuid uuid;
  tenant_uuid uuid;
  saved_row public.property_inspections%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required.';
  end if;

  if p_inspection_type is null or p_inspection_type not in ('move_in', 'routine', 'move_out') then
    raise exception 'Invalid inspection type.';
  end if;

  if p_status is null or p_status not in ('draft', 'completed') then
    raise exception 'Save the inspection as draft or completed, then use Lock Record.';
  end if;

  if jsonb_typeof(coalesce(p_room_conditions, '[]'::jsonb)) <> 'array' then
    raise exception 'Add at least one room condition before saving the inspection.';
  end if;

  if jsonb_array_length(coalesce(p_room_conditions, '[]'::jsonb)) = 0 then
    raise exception 'Add at least one room condition before saving the inspection.';
  end if;

  if p_inspection_id is null then
    select u.property_id, p.landlord_id, l.id, l.tenant_id
    into property_uuid, landlord_uuid, lease_uuid, tenant_uuid
    from public.units u
    join public.properties p on p.id = u.property_id
    join public.leases l
      on l.unit_id = u.id
     and l.landlord_id = p.landlord_id
     and l.status = 'active'
    join public.tenants t
      on t.id = l.tenant_id
     and t.archived_at is null
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
    order by l.created_at desc
    limit 1;

    if not found then
      raise exception 'An active lease and linked tenant are required for this inspection.';
    end if;

    if not public.can_create_inspection_for_unit(p_unit_id) then
      raise exception 'You do not have permission to manage inspections for this unit.';
    end if;
  else
    select pi.property_id, pi.landlord_id, pi.lease_id, pi.tenant_id
    into property_uuid, landlord_uuid, lease_uuid, tenant_uuid
    from public.property_inspections pi
    where pi.id = p_inspection_id
      and pi.unit_id = p_unit_id
      and pi.status <> 'locked';

    if not found then
      raise exception 'Inspection not found or already locked.';
    end if;

    if not public.can_manage_inspection(p_inspection_id) then
      raise exception 'You do not have permission to manage this inspection.';
    end if;
  end if;

  if p_compared_to_inspection_id is not null and not exists (
    select 1
    from public.property_inspections compared
    where compared.id = p_compared_to_inspection_id
      and compared.unit_id = p_unit_id
      and compared.id is distinct from p_inspection_id
  ) then
    raise exception 'The comparison inspection must belong to the same unit.';
  end if;

  if p_inspection_id is null then
    insert into public.property_inspections (
      landlord_id,
      property_id,
      unit_id,
      lease_id,
      tenant_id,
      inspection_type,
      status,
      scheduled_for,
      inspected_at,
      inspector_profile_id,
      meter_readings,
      room_conditions,
      summary_notes,
      deposit_deduction_amount,
      deposit_deduction_notes,
      compared_to_inspection_id,
      created_by
    ) values (
      landlord_uuid,
      property_uuid,
      p_unit_id,
      lease_uuid,
      tenant_uuid,
      p_inspection_type,
      p_status,
      p_scheduled_for,
      coalesce(p_inspected_at, now()),
      auth.uid(),
      coalesce(p_meter_readings, '{}'::jsonb),
      p_room_conditions,
      nullif(trim(coalesce(p_summary_notes, '')), ''),
      case when p_inspection_type = 'move_out' then greatest(coalesce(p_deposit_deduction_amount, 0), 0) else 0 end,
      case when p_inspection_type = 'move_out' then nullif(trim(coalesce(p_deposit_deduction_notes, '')), '') else null end,
      p_compared_to_inspection_id,
      auth.uid()
    )
    returning * into saved_row;
  else
    update public.property_inspections pi
    set inspection_type = p_inspection_type,
        status = p_status,
        scheduled_for = p_scheduled_for,
        inspected_at = coalesce(p_inspected_at, pi.inspected_at, now()),
        inspector_profile_id = auth.uid(),
        meter_readings = coalesce(p_meter_readings, '{}'::jsonb),
        room_conditions = p_room_conditions,
        summary_notes = nullif(trim(coalesce(p_summary_notes, '')), ''),
        deposit_deduction_amount = case when p_inspection_type = 'move_out' then greatest(coalesce(p_deposit_deduction_amount, 0), 0) else 0 end,
        deposit_deduction_notes = case when p_inspection_type = 'move_out' then nullif(trim(coalesce(p_deposit_deduction_notes, '')), '') else null end,
        compared_to_inspection_id = p_compared_to_inspection_id,
        updated_by = auth.uid()
    where pi.id = p_inspection_id
    returning * into saved_row;
  end if;

  return saved_row;
end;
$$;

create or replace function public.lock_property_inspection(p_inspection_id uuid)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  locked_row public.property_inspections%rowtype;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then
    raise exception 'You do not have permission to lock this inspection.';
  end if;

  update public.property_inspections pi
  set status = 'locked',
      locked_at = now(),
      locked_by = auth.uid(),
      updated_by = auth.uid()
  where pi.id = p_inspection_id
    and pi.status <> 'locked'
  returning * into locked_row;

  if not found then
    raise exception 'Inspection not found or already locked.';
  end if;

  return locked_row;
end;
$$;

create or replace function public.register_inspection_file(
  p_inspection_id uuid,
  p_file_kind text,
  p_room_name text,
  p_caption text,
  p_object_path text,
  p_mime_type text,
  p_file_size bigint
)
returns public.inspection_files
language plpgsql
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
  saved_file public.inspection_files%rowtype;
  expected_prefix text;
begin
  select *
  into inspection_row
  from public.property_inspections pi
  where pi.id = p_inspection_id
    and pi.status <> 'locked';

  if not found or not public.can_manage_inspection(p_inspection_id) then
    raise exception 'You do not have permission to add evidence to this inspection.';
  end if;

  if p_file_kind is null or p_file_kind not in ('photo', 'video', 'document', 'signature', 'deduction_evidence') then
    raise exception 'Invalid inspection evidence type.';
  end if;

  if coalesce(p_file_size, 0) <= 0 then
    raise exception 'Inspection evidence file size is invalid.';
  end if;

  expected_prefix := inspection_row.landlord_id::text || '/' || inspection_row.id::text || '/';
  if p_object_path is null or left(p_object_path, length(expected_prefix)) <> expected_prefix then
    raise exception 'Inspection evidence path does not match the inspection.';
  end if;

  if not exists (
    select 1
    from storage.objects object_row
    where object_row.bucket_id = 'inspection-files'
      and object_row.name = p_object_path
  ) then
    raise exception 'Inspection evidence upload was not found.';
  end if;

  insert into public.inspection_files (
    inspection_id,
    landlord_id,
    property_id,
    unit_id,
    lease_id,
    tenant_id,
    file_kind,
    room_name,
    caption,
    object_path,
    mime_type,
    file_size,
    uploaded_by
  ) values (
    inspection_row.id,
    inspection_row.landlord_id,
    inspection_row.property_id,
    inspection_row.unit_id,
    inspection_row.lease_id,
    inspection_row.tenant_id,
    p_file_kind,
    nullif(trim(coalesce(p_room_name, '')), ''),
    nullif(trim(coalesce(p_caption, '')), ''),
    p_object_path,
    nullif(trim(coalesce(p_mime_type, '')), ''),
    p_file_size,
    auth.uid()
  )
  returning * into saved_file;

  return saved_file;
end;
$$;

create or replace function public.get_my_property_inspections()
returns setof public.property_inspections
language sql
stable
security definer
set search_path = public
as $$
  select pi.*
  from public.property_inspections pi
  join public.tenants t
    on t.id = pi.tenant_id
   and t.profile_id = auth.uid()
   and t.archived_at is null
  join public.leases l
    on l.id = pi.lease_id
   and l.tenant_id = t.id
   and l.unit_id = pi.unit_id
   and l.landlord_id = pi.landlord_id
  where pi.status in ('completed', 'locked')
  order by pi.created_at desc
$$;

drop policy if exists "property inspections insert scoped" on public.property_inspections;
drop policy if exists "property inspections update scoped" on public.property_inspections;
drop policy if exists "inspection files insert scoped" on public.inspection_files;
drop policy if exists "inspection files update scoped" on public.inspection_files;

revoke all on public.property_inspections from authenticated;
revoke all on public.inspection_files from authenticated;
grant select, delete on public.property_inspections to authenticated;
grant select, delete on public.inspection_files to authenticated;

revoke execute on function public.save_property_inspection(uuid, uuid, text, text, date, timestamptz, uuid, jsonb, jsonb, text, numeric, text) from public, anon;
revoke execute on function public.lock_property_inspection(uuid) from public, anon;
revoke execute on function public.register_inspection_file(uuid, text, text, text, text, text, bigint) from public, anon;
revoke execute on function public.get_my_property_inspections() from public, anon;

grant execute on function public.can_create_inspection_for_unit(uuid) to authenticated;
grant execute on function public.can_access_inspection(uuid) to authenticated;
grant execute on function public.can_manage_inspection(uuid) to authenticated;
grant execute on function public.can_read_inspection_file(text) to authenticated;
grant execute on function public.can_manage_inspection_file(text) to authenticated;
grant execute on function public.tenant_sign_inspection(uuid, text) to authenticated;
grant execute on function public.save_property_inspection(uuid, uuid, text, text, date, timestamptz, uuid, jsonb, jsonb, text, numeric, text) to authenticated;
grant execute on function public.lock_property_inspection(uuid) to authenticated;
grant execute on function public.register_inspection_file(uuid, text, text, text, text, text, bigint) to authenticated;
grant execute on function public.get_my_property_inspections() to authenticated;

-- Secure landlord listing photos and keep public listing data aligned with live unit details.
alter table public.unit_listings
  add column if not exists photo_paths text[] not null default '{}'::text[];

-- Listing changes must pass through the validated RPC, not direct browser writes.
drop policy if exists "unit listings crm insert" on public.unit_listings;
drop policy if exists "unit listings crm update" on public.unit_listings;
revoke insert, update on public.unit_listings from authenticated;
grant select on public.unit_listings to authenticated;

drop function if exists public.get_public_unit_listings(uuid, text, numeric, numeric, numeric, text);
create or replace function public.get_public_unit_listings(
  p_country_id uuid default null,
  p_area text default null,
  p_min_rent numeric default null,
  p_max_rent numeric default null,
  p_bedrooms numeric default null,
  p_availability text default null
)
returns table (
  id uuid,
  country_id uuid,
  country_name text,
  country_code text,
  city text,
  public_area text,
  property_name text,
  title text,
  summary text,
  unit_summary text,
  monthly_rent numeric,
  availability_status text,
  available_from date,
  bedrooms numeric,
  bathrooms numeric,
  show_rent boolean,
  photo_urls text[],
  photo_paths text[]
)
language sql
stable
security definer
set search_path = public
as $$
  select
    ul.id,
    ul.country_id,
    c.name,
    c.code,
    p.city,
    coalesce(nullif(ul.public_area, ''), p.city),
    p.name,
    ul.title,
    ul.summary,
    trim(concat('Unit ', u.unit_number, ' - ', u.bedrooms, ' bed, ', u.bathrooms, ' bath')),
    case when ul.show_rent then u.monthly_rent else null end,
    ul.availability_status,
    ul.available_from,
    u.bedrooms,
    u.bathrooms,
    ul.show_rent,
    case when ul.show_photos then ul.photo_urls else '{}'::text[] end,
    case when ul.show_photos then ul.photo_paths else '{}'::text[] end
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or u.monthly_rent >= p_min_rent)
    and (p_max_rent is null or u.monthly_rent <= p_max_rent)
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;

drop function if exists public.get_manageable_listing_units();
create or replace function public.get_manageable_listing_units()
returns table (
  unit_id uuid,
  property_id uuid,
  landlord_id uuid,
  country_id uuid,
  property_name text,
  city text,
  unit_number text,
  bedrooms numeric,
  bathrooms numeric,
  monthly_rent numeric,
  unit_status public.unit_status,
  listing_id uuid,
  listing_status text,
  listing_title text,
  listing_summary text,
  public_area text,
  availability_status text,
  available_from date,
  show_rent boolean,
  show_photos boolean,
  photo_urls text[],
  photo_paths text[]
)
language sql
stable
security definer
set search_path = public
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    pr.country_id,
    p.name,
    p.city,
    u.unit_number,
    u.bedrooms,
    u.bathrooms,
    u.monthly_rent,
    u.status,
    ul.id,
    ul.status,
    ul.title,
    ul.summary,
    ul.public_area,
    ul.availability_status,
    ul.available_from,
    ul.show_rent,
    ul.show_photos,
    coalesce(ul.photo_urls, '{}'::text[]),
    coalesce(ul.photo_paths, '{}'::text[])
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and public.crm_can_access_property(p.id)
  order by p.name, u.unit_number
$$;

drop function if exists public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[]);
drop function if exists public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]);
create or replace function public.upsert_unit_listing(
  p_unit_id uuid,
  p_status text,
  p_title text,
  p_summary text default null,
  p_public_area text default null,
  p_availability_status text default 'available',
  p_available_from date default null,
  p_show_rent boolean default true,
  p_show_photos boolean default true,
  p_photo_paths text[] default '{}'::text[],
  p_legacy_photo_urls text[] default '{}'::text[]
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  unit_record record;
  existing_id uuid;
  existing_photo_paths text[] := '{}'::text[];
  existing_photo_urls text[] := '{}'::text[];
  requested_photo_paths text[] := coalesce(p_photo_paths, '{}'::text[]);
  requested_photo_urls text[] := coalesce(p_legacy_photo_urls, '{}'::text[]);
  saved_id uuid;
  role_value public.user_role;
  object_path text;
  legacy_url text;
  expected_prefix text;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required.';
  end if;

  if p_status is null or p_status not in ('draft', 'published', 'paused') then
    raise exception 'Select a valid listing status.';
  end if;

  if p_availability_status is null or p_availability_status not in ('available', 'available_soon') then
    raise exception 'Select a valid availability status.';
  end if;

  select u.id as unit_id, u.property_id, p.landlord_id, pr.country_id,
         u.monthly_rent, u.bedrooms, u.bathrooms, u.status as unit_status
    into unit_record
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  where u.id = p_unit_id
    and u.archived_at is null
    and p.archived_at is null;

  if unit_record.unit_id is null then
    raise exception 'Unit not found.';
  end if;

  if not public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') then
    raise exception 'You do not have permission to publish listings.';
  end if;

  role_value := public.current_profile_role();

  select id, coalesce(photo_paths, '{}'::text[]), coalesce(photo_urls, '{}'::text[])
    into existing_id, existing_photo_paths, existing_photo_urls
  from public.unit_listings
  where unit_id = p_unit_id
    and archived_at is null
  limit 1;

  existing_photo_paths := coalesce(existing_photo_paths, '{}'::text[]);
  existing_photo_urls := coalesce(existing_photo_urls, '{}'::text[]);

  if cardinality(requested_photo_paths) + cardinality(requested_photo_urls) > 10 then
    raise exception 'A listing can have a maximum of 10 photos.';
  end if;

  foreach legacy_url in array requested_photo_urls loop
    if nullif(trim(legacy_url), '') is null or not (legacy_url = any(existing_photo_urls)) then
      raise exception 'New URL-based listing photos are not allowed. Upload an image file instead.';
    end if;
  end loop;

  expected_prefix := auth.uid()::text || '/' || p_unit_id::text || '/';
  foreach object_path in array requested_photo_paths loop
    if nullif(trim(object_path), '') is null then
      raise exception 'A listing photo path is invalid.';
    end if;

    if not (object_path = any(existing_photo_paths)) then
      if left(object_path, length(expected_prefix)) <> expected_prefix then
        raise exception 'A listing photo does not belong to the current user and unit.';
      end if;

      if not exists (
        select 1
        from storage.objects object_row
        where object_row.bucket_id = 'listing-photos'
          and object_row.name = object_path
      ) then
        raise exception 'A listing photo upload could not be verified.';
      end if;
    end if;
  end loop;

  foreach object_path in array existing_photo_paths loop
    if not (object_path = any(requested_photo_paths))
       and split_part(object_path, '/', 1) <> auth.uid()::text then
      raise exception 'Only the person who uploaded a listing photo can remove it.';
    end if;
  end loop;

  if p_status = 'published' then
    if nullif(trim(coalesce(p_title, '')), '') is null
       or nullif(trim(coalesce(p_summary, '')), '') is null
       or nullif(trim(coalesce(p_public_area, '')), '') is null
       or p_available_from is null then
      raise exception 'Title, summary, public area, and available-from date are required before publishing.';
    end if;

    if coalesce(unit_record.monthly_rent, 0) <= 0 then
      raise exception 'Add the unit rent before publishing this listing.';
    end if;

    if coalesce(unit_record.bathrooms, 0) <= 0 then
      raise exception 'Add the unit bathroom details before publishing this listing.';
    end if;

    if cardinality(requested_photo_paths) + cardinality(requested_photo_urls) = 0 then
      raise exception 'Upload at least one property photo before publishing.';
    end if;

    if not coalesce(p_show_rent, false) or not coalesce(p_show_photos, false) then
      raise exception 'Published listings must show the saved rent and property photos.';
    end if;

    if p_availability_status = 'available' and unit_record.unit_status <> 'vacant' then
      raise exception 'Only a vacant unit can be listed as available now. Use available soon instead.';
    end if;
  end if;

  if existing_id is null then
    insert into public.unit_listings (
      unit_id, property_id, landlord_id, country_id, published_by,
      manager_profile_id, management_company_id, manager_role,
      status, title, summary, public_area, availability_status,
      available_from, show_rent, show_photos, photo_urls, photo_paths, published_at
    )
    values (
      p_unit_id, unit_record.property_id, unit_record.landlord_id, unit_record.country_id, auth.uid(),
      auth.uid(), public.current_management_company_id(),
      case
        when role_value = 'staff' then 'landlord_staff'
        when role_value = 'management_leader' and public.current_management_company_id() is not null then 'pmc'
        when role_value = 'management_staff' then 'pmc_staff'
        when role_value = 'super_admin' then 'admin'
        when role_value = 'admin_staff' then 'admin_staff'
        else 'landlord'
      end,
      p_status, coalesce(nullif(trim(p_title), ''), 'Draft listing'), nullif(trim(coalesce(p_summary, '')), ''), nullif(trim(coalesce(p_public_area, '')), ''), p_availability_status,
      p_available_from, coalesce(p_show_rent, true), coalesce(p_show_photos, true), requested_photo_urls, requested_photo_paths,
      case when p_status = 'published' then now() else null end
    )
    returning id into saved_id;
  else
    update public.unit_listings
    set status = p_status,
        title = coalesce(nullif(trim(p_title), ''), title),
        summary = nullif(trim(coalesce(p_summary, '')), ''),
        public_area = nullif(trim(coalesce(p_public_area, '')), ''),
        availability_status = p_availability_status,
        available_from = p_available_from,
        show_rent = coalesce(p_show_rent, true),
        show_photos = coalesce(p_show_photos, true),
        photo_urls = requested_photo_urls,
        photo_paths = requested_photo_paths,
        published_by = auth.uid(),
        published_at = case when p_status = 'published' and published_at is null then now() else published_at end
    where id = existing_id
    returning id into saved_id;
  end if;

  return saved_id;
end;
$$;

create or replace function public.can_manage_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  object_unit_id uuid;
  object_property_id uuid;
begin
  if auth.uid() is null
     or split_part(coalesce(p_object_name, ''), '/', 1) <> auth.uid()::text then
    return false;
  end if;

  object_unit_id := split_part(p_object_name, '/', 2)::uuid;

  select u.property_id
    into object_property_id
  from public.units u
  join public.properties p on p.id = u.property_id
  where u.id = object_unit_id
    and u.archived_at is null
    and p.archived_at is null;

  return object_property_id is not null
    and public.crm_can_access_property(object_property_id, 'can_publish_listings');
exception
  when invalid_text_representation then
    return false;
end;
$$;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'listing-photos',
  'listing-photos',
  true,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "listing photos public read" on storage.objects;
create policy "listing photos public read"
on storage.objects for select to anon, authenticated
using (bucket_id = 'listing-photos');

drop policy if exists "listing photos insert own" on storage.objects;
create policy "listing photos insert own"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

drop policy if exists "listing photos update own" on storage.objects;
create policy "listing photos update own"
on storage.objects for update to authenticated
using (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
)
with check (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

drop policy if exists "listing photos delete own" on storage.objects;
create policy "listing photos delete own"
on storage.objects for delete to authenticated
using (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

grant execute on function public.get_public_unit_listings(uuid, text, numeric, numeric, numeric, text) to anon, authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;
revoke execute on function public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]) from public, anon;
grant execute on function public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]) to authenticated;
revoke execute on function public.can_manage_listing_photo(text) from public, anon;
grant execute on function public.can_manage_listing_photo(text) to authenticated;

-- Apply the official Mushavo Homes brand name to existing hosted database text.
-- Function signatures and technical identifiers are intentionally unchanged.
do $brand_rename$
declare
  function_row record;
  function_definition text;
begin
  for function_row in
    select p.oid
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind in ('f', 'p')
      and pg_get_functiondef(p.oid) like '%Mushavo%'
      and pg_get_functiondef(p.oid) not like '%Mushavo Homes%'
  loop
    function_definition := pg_get_functiondef(function_row.oid);
    function_definition := replace(function_definition, $old_brand$Mushavo's$old_brand$, $new_brand$Mushavo Homes'$new_brand$);
    function_definition := replace(function_definition, 'Mushavo', 'Mushavo Homes');
    execute function_definition;
  end loop;
end;
$brand_rename$;

update public.profiles
set full_name = 'Mushavo Homes Super Admin'
where role = 'super_admin'
  and full_name = 'Mushavo Super Admin';

update public.pricing_plans
set description = replace(description, 'Mushavo', 'Mushavo Homes'),
    updated_at = now()
where description like '%Mushavo%'
  and description not like '%Mushavo Homes%';

update public.automation_templates
set message = replace(message, 'Mushavo', 'Mushavo Homes'),
    updated_at = now()
where message like '%Mushavo%'
  and message not like '%Mushavo Homes%';

update public.notifications
set message = replace(message, 'Mushavo', 'Mushavo Homes')
where message like '%Mushavo%'
  and message not like '%Mushavo Homes%';

-- Make newly created RPC signatures available to PostgREST immediately.
-- Read-only ended-lease rent report. Never generate charges from this report.
create or replace function public.get_ended_lease_rent()
returns table (
  lease_id uuid, tenant_id uuid, tenant_name text, property_name text, unit_number text,
  period_start date, charged numeric, verified_paid numeric, submitted numeric,
  amount_pending numeric, review_reason text
)
language sql stable security invoker set search_path = ''
as $$
  with ended as (
    select l.id, l.tenant_id, l.landlord_id, l.start_date, l.end_date, l.status,
           t.full_name as tenant_name, p.name as property_name, u.unit_number::text as unit_number
    from public.leases l
    left join public.tenants t on t.id=l.tenant_id
    left join public.units u on u.id=l.unit_id
    left join public.properties p on p.id=u.property_id
    where l.status in ('expired','terminated') and public.current_user_can_access_lease_finance(l.id)
  ), charges as (
    select c.* from public.lease_charges c join ended e on e.id=c.lease_id
    where c.charge_type='rent' and c.voided_at is null and c.charge_status <> 'void'
  ), paid as (
    select p.* from public.payments p join ended e on e.id=p.lease_id
    where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
  ), allocations as (
    select a.charge_id,a.payment_id,a.amount,c.lease_id as charge_lease,p.lease_id as payment_lease
    from public.payment_allocations a
    left join charges c on c.id=a.charge_id
    left join paid p on p.id=a.payment_id
    where c.id is not null or p.id is not null
  ), allocated_payment as (
    select payment_id,sum(amount) as total from allocations group by payment_id
  ), allocated_charge as (
    select charge_id,sum(amount) as total from allocations group by charge_id
  ), unallocated as (
    select p.*,p.amount_paid-coalesce(a.total,0) as remainder
    from paid p left join allocated_payment a on a.payment_id=p.id
  ), balances as (
    select c.*, coalesce(a.total,0) as allocated,
      coalesce(a.total,0) + coalesce((
        select sum(u.remainder) from unallocated u where u.lease_id=c.lease_id
          and u.remainder>0 and date_trunc('month',u.rent_period_start)=date_trunc('month',c.period_start)
      ),0) as credited
    from charges c left join allocated_charge a on a.charge_id=c.id
  ), checked as (
    select e.*,case
      when e.status='terminated' then 'Actual termination date not recorded.'
      when e.end_date>current_date then 'Lease end date is in the future.'
      when exists(select 1 from allocations a where (a.charge_lease=e.id or a.payment_lease=e.id)
        and a.charge_lease is distinct from a.payment_lease) then 'Payment allocation does not match a visible rent charge and payment.'
      when exists(select 1 from unallocated u where u.lease_id=e.id and (u.remainder<0 or
        (u.remainder>0 and (u.rent_period_start is null or date_trunc('month',u.rent_period_start) <>
          date_trunc('month',coalesce(u.rent_period_end,u.rent_period_start)) or not exists(
          select 1 from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=date_trunc('month',u.rent_period_start))))))
        then 'Verified rent needs a matching period or allocation.'
      when exists(select 1 from balances c where c.lease_id=e.id and
        (c.tenant_id<>e.tenant_id or c.landlord_id<>e.landlord_id or c.period_start is null or
         c.period_start not between e.start_date and e.end_date or c.amount_paid<>c.allocated or c.credited>c.amount))
        then 'Recorded rent charges and payments do not reconcile.'
      when exists(select 1 from generate_series(date_trunc('month',e.start_date),date_trunc('month',e.end_date),interval '1 month') m
        where (select count(*) from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=m)<>1)
        then 'Missing or ambiguous recorded rent period.'
    end as reason from ended e
  )
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,
    null::date,null::numeric,null::numeric,null::numeric,null::numeric,e.reason
    from checked e where e.reason is not null
  union all
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,c.period_start,c.amount,c.credited,
    coalesce((select sum(s.amount_claimed) from public.payment_submissions s where s.lease_id=e.id
      and s.tenant_id=e.tenant_id and s.payment_purpose='rent' and s.status='pending'
      and date_trunc('month',s.rent_period_start)=date_trunc('month',c.period_start)),0),
    c.amount-c.credited,null::text
    from checked e join balances c on c.lease_id=e.id where e.reason is null and c.amount>c.credited
$$;
revoke all on function public.get_ended_lease_rent() from public, anon;
grant execute on function public.get_ended_lease_rent() to authenticated;

notify pgrst, 'reload schema';

commit;

-- The result should list all five inspection RPCs and the three listing RPCs.
select routine_name
from information_schema.routines
where routine_schema = 'public'
  and routine_name in (
    'get_manageable_listing_units',
    'get_my_property_inspections',
    'get_public_unit_listings',
    'lock_property_inspection',
    'register_inspection_file',
    'save_property_inspection',
    'tenant_sign_inspection',
    'upsert_unit_listing'
  )
order by routine_name;

-- The result should show listing-photos as public with a 10 MB limit.
select id, public, file_size_limit, allowed_mime_types
from storage.buckets
where id = 'listing-photos';

-- Lead conversion integrity: definitions only; does not change prior leads or send invitations.
create or replace function public.set_listing_lead_status(p_lead_id uuid, p_status text, p_lost_reason text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_status is null or p_status not in ('new', 'viewing_requested', 'viewing_scheduled', 'follow_up', 'lost') then
    raise exception 'Use the Convert action to convert a lead; otherwise select a valid status.';
  end if;

  if auth.uid() is null or not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  update public.listing_leads
  set status = p_status,
      lost_reason = case when p_status = 'lost' then nullif(trim(coalesce(p_lost_reason, '')), '') else lost_reason end
  where id = p_lead_id and status <> 'converted';
  if not found then
    raise exception 'This lead is missing or already converted. Refresh to see its current status.';
  end if;

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'status_changed', 'Lead marked as ' || replace(p_status, '_', ' ') || '.');
end;
$$;

create or replace function public.schedule_listing_viewing(p_lead_id uuid, p_scheduled_for timestamptz, p_notes text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  lead_record public.listing_leads%rowtype;
begin
  if p_scheduled_for is null then
    raise exception 'Choose a viewing date and time.';
  end if;

  if not public.crm_can_access_lead(p_lead_id, 'can_schedule_viewings') then
    raise exception 'You do not have permission to schedule viewings.';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id;

  insert into public.viewing_requests (
    lead_id, listing_id, unit_id, property_id, landlord_id, country_id, scheduled_for, status, notes, created_by
  )
  values (
    lead_record.id, lead_record.listing_id, lead_record.unit_id, lead_record.property_id, lead_record.landlord_id, lead_record.country_id, p_scheduled_for, 'scheduled', nullif(trim(coalesce(p_notes, '')), ''), auth.uid()
  );

  update public.listing_leads set status = 'viewing_scheduled' where id = p_lead_id and status <> 'converted';

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'viewing_scheduled', 'Viewing scheduled.');
end;
$$;

create or replace function public.add_listing_lead_followup(p_lead_id uuid, p_due_at timestamptz, p_note text, p_assigned_to uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  followup_id uuid;
  lead_record public.listing_leads%rowtype;
begin
  if p_due_at is null or nullif(trim(coalesce(p_note, '')), '') is null then
    raise exception 'Enter a follow-up date and note.';
  end if;

  if not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id;

  insert into public.lead_followups (lead_id, due_at, assigned_to, note, created_by)
  values (p_lead_id, p_due_at, coalesce(p_assigned_to, auth.uid()), trim(p_note), auth.uid())
  returning id into followup_id;

  update public.listing_leads set status = 'follow_up' where id = p_lead_id and status <> 'converted';

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'followup_added', 'Follow-up reminder added.');

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (coalesce(p_assigned_to, auth.uid()), lead_record.landlord_id, 'lead_followup_due'::public.notification_type, 'Lead follow-up reminder created.', followup_id);

  return followup_id;
end;
$$;

create or replace function public.convert_listing_lead(p_lead_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lead_record public.listing_leads%rowtype;
  tenant_request_id uuid;
begin
  if auth.uid() is null or not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to convert leads.';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id for update;
  if not found then
    raise exception 'Lead not found.';
  end if;

  if lead_record.status = 'converted' or lead_record.converted_at is not null
     or lead_record.converted_by is not null or lead_record.converted_tenant_request_id is not null then
    if lead_record.status = 'converted' and exists (
      select 1 from public.tenants t
      where t.id = lead_record.converted_tenant_request_id and t.landlord_id = lead_record.landlord_id
        and lower(btrim(t.email)) = lower(btrim(lead_record.lead_email))
    ) then
      return lead_record.converted_tenant_request_id;
    end if;
    raise exception 'This lead has an earlier conversion that needs manual review. No new invitation was sent.';
  end if;

  -- The invite RPC enforces the separate tenant-invitation permission and consent flow.
  select i.tenant_id into strict tenant_request_id
  from public.create_tenant_invite(
    lead_record.landlord_id, lead_record.lead_name, lead_record.lead_phone, lead_record.lead_email, ''
  ) as i;
  if tenant_request_id is null then
    raise exception 'No tenant request was created.';
  end if;

  update public.listing_leads
  set status = 'converted', converted_by = auth.uid(), converted_at = now(),
      converted_tenant_request_id = tenant_request_id
  where id = p_lead_id;
  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'converted', 'Lead converted to tenant-link request.');

  return tenant_request_id;
end;
$$;

-- Direct client writes must not forge conversion fields; normal saves and RPCs keep their existing grants.
create or replace function public.guard_listing_lead_conversion()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      if new.status = 'converted' or new.converted_tenant_request_id is not null
         or new.converted_at is not null or new.converted_by is not null then
        raise exception 'Use the Convert action to convert a lead.';
      end if;
    elsif (old.status is distinct from new.status and 'converted' in (old.status, new.status))
       or old.converted_tenant_request_id is distinct from new.converted_tenant_request_id
       or old.converted_at is distinct from new.converted_at or old.converted_by is distinct from new.converted_by then
      raise exception 'Use the Convert action; existing conversions cannot be reopened here.';
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists listing_lead_conversion_guard on public.listing_leads;
create trigger listing_lead_conversion_guard before insert or update on public.listing_leads
for each row execute function public.guard_listing_lead_conversion();

revoke execute on function public.convert_listing_lead(uuid), public.set_listing_lead_status(uuid, text, text) from public, anon;
grant execute on function public.convert_listing_lead(uuid), public.set_listing_lead_status(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
-- End lead conversion integrity.

-- Audit fixes: read-only active rent and atomic, lease-scoped payment review.
create or replace function public.get_active_rent_periods(p_lease_id uuid default null)
returns table(lease_id uuid, period_start date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = ''
as $$
 with active as (
   select l.* from public.leases l where l.status='active' and (p_lease_id is null or l.id=p_lease_id)
     and public.current_user_can_access_lease_finance(l.id)
 ), c as (
   select c.* from public.lease_charges c join active l on l.id=c.lease_id
   where c.charge_type='rent' and c.voided_at is null and c.charge_status<>'void'
 ), p as (
   select p.* from public.payments p join active l on l.id=p.lease_id
   where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
 ), a as (
   select a.*, c.lease_id charge_lease,p.lease_id pay_lease from public.payment_allocations a
   left join c on c.id=a.charge_id left join p on p.id=a.payment_id
   where p.id is not null or c.id is not null
 ), cp as (
   select charge_id,sum(amount) paid from a group by charge_id
 ), remainder as (
   select p.*,p.amount_paid-coalesce(ap.total,0) rest from p left join
     (select payment_id,sum(amount) total from a group by payment_id) ap on ap.payment_id=p.id
 ), direct as (
   select lease_id,date_trunc('month',coalesce(rent_period_start,payment_date))::date m,sum(rest) paid
   from remainder where rest>0 group by 1,2
 ), proofs as (
   select s.lease_id,date_trunc('month',coalesce(s.rent_period_start,s.payment_date))::date m,sum(s.amount_claimed) claimed
   from public.payment_submissions s join active l on l.id=s.lease_id and l.tenant_id=s.tenant_id
   where s.status='pending' and s.payment_purpose='rent' and coalesce(s.rent_period_label,'') !~* '^(deposit\y|other(:|$))' group by 1,2
 ), periods as (
   select l.id,m.d::date m,coalesce(c.amount,l.monthly_rent) due,coalesce(cp.paid,0)+coalesce(d.paid,0) paid,
          coalesce(pr.claimed,0) claimed, coalesce(c.due_date,l.start_date)<=current_date is_due
   from active l cross join lateral generate_series(date_trunc('month',l.start_date),date_trunc('month',least(current_date,l.end_date)),interval '1 month') m(d)
   left join c on c.lease_id=l.id and date_trunc('month',c.period_start)=m.d
   left join cp on cp.charge_id=c.id left join direct d on d.lease_id=l.id and d.m=m.d
   left join proofs pr on pr.lease_id=l.id and pr.m=m.d
   where c.id is not null or not exists(select 1 from public.lease_charges v where v.lease_id=l.id and v.charge_type='rent' and date_trunc('month',v.period_start)=m.d)
 ), bad as (
   select l.id from active l where
     exists(select 1 from a where (a.charge_lease=l.id or a.pay_lease=l.id) and a.charge_lease is distinct from a.pay_lease)
     or exists(select 1 from c left join cp on cp.charge_id=c.id where c.lease_id=l.id and
       (c.tenant_id<>l.tenant_id or c.landlord_id<>l.landlord_id or c.period_start is null or c.amount_paid<>coalesce(cp.paid,0)))
     or exists(select 1 from c where c.lease_id=l.id group by date_trunc('month',c.period_start) having count(*)>1)
     or exists(select 1 from remainder r where r.lease_id=l.id and (r.rest<0 or (r.rest>0 and
       (coalesce(r.rent_period_start,r.payment_date) is null or date_trunc('month',coalesce(r.rent_period_start,r.payment_date))<>date_trunc('month',coalesce(r.rent_period_end,r.rent_period_start,r.payment_date))))))
     or exists(select 1 from direct d where d.lease_id=l.id and
       (d.m < date_trunc('month',l.start_date) or d.m > date_trunc('month',l.end_date)
        or (d.m <= date_trunc('month',current_date) and not exists(select 1 from periods x where x.id=l.id and x.m=d.m))))
     or exists(select 1 from periods x where x.id=l.id and x.paid>x.due)
 )
 select x.id,x.m,x.due,x.paid,x.claimed,null::text from periods x where x.is_due and x.due>x.paid and not exists(select 1 from bad b where b.id=x.id)
 union all select b.id,null::date,null::numeric,null::numeric,null::numeric,'Rent records need reconciliation.' from bad b
$$;
revoke all on function public.get_active_rent_periods(uuid) from public,anon;
grant execute on function public.get_active_rent_periods(uuid) to authenticated;

create schema if not exists mushavo_private;
grant usage on schema mushavo_private to authenticated;
create or replace function mushavo_private.can_review_rent(p_lease uuid, p_reject boolean)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(select 1 from public.leases l join public.units u on u.id=l.unit_id
   join public.profiles actor on actor.id=auth.uid()
   where l.id=p_lease and (
     (actor.role='landlord' and actor.id=l.landlord_id) or
     (actor.role='staff' and actor.landlord_id=l.landlord_id and exists(
       select 1 from public.staff_permissions s where s.landlord_id=l.landlord_id and s.staff_profile_id=actor.id and s.status='approved'
       and (s.all_properties or u.property_id=any(s.property_ids)) and s.can_view_payments and
       case when p_reject then s.can_reject_payments else s.can_verify_payments end)) or
     (actor.role in ('management_leader','management_staff') and exists(
       select 1 from public.management_landlord_permissions m where m.management_company_id=public.current_management_company_id()
       and m.landlord_id=l.landlord_id and m.status='approved' and (m.all_properties or u.property_id=any(m.property_ids))
       and m.can_view_payments and case when p_reject then m.can_reject_payments else m.can_verify_payments end
       and (actor.role='management_leader' or (actor.landlord_id=l.landlord_id and exists(
         select 1 from public.management_staff_permissions s where s.management_company_id=m.management_company_id
         and s.staff_profile_id=actor.id and s.status='approved' and (s.all_properties or u.property_id=any(s.property_ids))
         and s.can_view_payments and case when p_reject then s.can_reject_payments else s.can_verify_payments end)))))
   ))
$$;
revoke all on function mushavo_private.can_review_rent(uuid,boolean) from public,anon,authenticated;

create or replace function mushavo_private.reject_rent(p_submission_id uuid,p_reason text)
returns void language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null or nullif(btrim(p_reason),'') is null then raise exception 'A reviewer and rejection reason are required.'; end if;
 update public.payment_submissions s set status='rejected',reviewed_by=auth.uid(),reviewed_at=now(),rejection_reason=btrim(p_reason)
 where s.id=p_submission_id and s.status='pending' and mushavo_private.can_review_rent(s.lease_id,true);
 if not found then raise exception 'Submission already reviewed or not available to this reviewer. Refresh the list.'; end if;
end;
$$;
revoke all on function mushavo_private.reject_rent(uuid,text) from public,anon;
grant execute on function mushavo_private.reject_rent(uuid,text) to authenticated;
create or replace function public.reject_payment_submission(p_submission_id uuid,p_reason text)
returns void language sql security invoker set search_path=''
as $$ select mushavo_private.reject_rent(p_submission_id,p_reason) $$;
revoke all on function public.reject_payment_submission(uuid,text) from public,anon;
grant execute on function public.reject_payment_submission(uuid,text) to authenticated;
-- Review and proof attachment use checked RPCs. Deny direct client updates, including older clients.
revoke update on public.payment_submissions from public,anon,authenticated;

create or replace function public.accept_payment_submission(p_submission_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  submission_record public.payment_submissions%rowtype;
  new_payment_id uuid;
begin
  select * into submission_record
  from public.payment_submissions
  where id = p_submission_id
  for update;

  if not found then
    raise exception 'Payment submission not found.';
  end if;

  if submission_record.status <> 'pending' then
    raise exception 'Only pending payment submissions can be approved.';
  end if;

  if not mushavo_private.can_review_rent(submission_record.lease_id,false) then
    raise exception 'You are not allowed to approve this payment submission.';
  end if;

  insert into public.payments (
    lease_id,
    submission_id,
    amount_paid,
    payment_date,
    payment_method,
    rent_period_start,
    rent_period_end,
    rent_period_label,
    payment_purpose,
    purpose_description,
    is_historical,
    notes,
    recorded_by
  )
  values (
    submission_record.lease_id,
    submission_record.id,
    submission_record.amount_claimed,
    submission_record.payment_date,
    submission_record.payment_method,
    submission_record.rent_period_start,
    submission_record.rent_period_end,
    submission_record.rent_period_label,
    submission_record.payment_purpose,
    submission_record.purpose_description,
    submission_record.is_historical,
    submission_record.reference_note,
    auth.uid()
  )
  returning id into new_payment_id;

  update public.payment_submissions
  set status = 'approved',
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      rejection_reason = null
  where id = submission_record.id;

  return new_payment_id;
end;
$$;
revoke all on function public.accept_payment_submission(uuid) from public,anon;
grant execute on function public.accept_payment_submission(uuid) to authenticated;
notify pgrst, 'reload schema';
