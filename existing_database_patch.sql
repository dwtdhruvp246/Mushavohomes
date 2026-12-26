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
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "listing photos public read" on storage.objects;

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
drop function if exists public.get_ended_lease_rent();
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

-- The public listings page looks up only its selected market's configured currency.
-- Anonymous rows remain restricted by the existing active-country SELECT policy.
grant select (id, currency_code, archived_at) on table public.countries to anon;

-- Platform payment currency is a receipt snapshot; historical currencies are never inferred.
alter table public.platform_payments add column if not exists currency_code text;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conrelid = 'public.platform_payments'::regclass
                   and conname = 'platform_payments_currency_code_check') then
    alter table public.platform_payments add constraint platform_payments_currency_code_check
      check (currency_code is null or currency_code ~ '^[A-Z]{3}$');
  end if;
end;
$$;

create or replace function public.enforce_platform_payment_currency()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.currency_code is null then
    raise exception 'Record the original payment currency before saving.' using errcode = '23514';
  elsif tg_op = 'UPDATE' then
    if old.currency_code is not null and new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded payment currency cannot be changed.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.enforce_platform_payment_currency() from public;
drop trigger if exists platform_payment_currency_guard on public.platform_payments;
create trigger platform_payment_currency_guard before insert or update of currency_code on public.platform_payments
for each row execute function public.enforce_platform_payment_currency();
notify pgrst, 'reload schema';

-- Deposit receipts must never turn a partially paid deposit into a paid lease flag.
-- Retain existing lease attestations (including unverifiable historical flags).
-- New verified receipts are derived at read time; pending proofs are never receipts.
drop trigger if exists payments_mark_lease_deposit_paid on public.payments;
drop function if exists public.mark_lease_deposit_paid_from_payment();

create schema if not exists mushavo_private;
grant usage on schema mushavo_private to authenticated;
create or replace function mushavo_private.verified_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_total$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(p.amount_paid), 0) from public.payments p
    where p.lease_id = p_lease_id and (p.payment_purpose = 'deposit'
      or (p.payment_purpose = 'rent' and btrim(p.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_total$;
revoke all on function mushavo_private.verified_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.verified_deposit_total(uuid) to authenticated;

-- PostgREST computed field, requested only on views that display lease finances.
create or replace function public.verified_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.verified_deposit_total($1.id) $deposit_field$;
revoke all on function public.verified_deposit_total(public.leases) from public, anon;
grant execute on function public.verified_deposit_total(public.leases) to authenticated;

-- A separately named field prevents an unverified claim from becoming a receipt.
create or replace function mushavo_private.pending_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_pending$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(s.amount_claimed), 0) from public.payment_submissions s
    join public.leases l on l.id = s.lease_id and l.tenant_id = s.tenant_id
    where s.lease_id = p_lease_id and s.status = 'pending' and (s.payment_purpose = 'deposit'
      or (s.payment_purpose = 'rent' and btrim(s.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_pending$;
revoke all on function mushavo_private.pending_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.pending_deposit_total(uuid) to authenticated;
create or replace function public.pending_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.pending_deposit_total($1.id) $deposit_field$;
revoke all on function public.pending_deposit_total(public.leases) from public, anon;
grant execute on function public.pending_deposit_total(public.leases) to authenticated;

-- Reject, rather than silently change, a financial settlement inconsistent with evidence.
-- Existing settlement rows are not backfilled. Notes-only SQL updates are unaffected.
create or replace function mushavo_private.check_deposit_settlement_funds()
returns trigger language plpgsql security invoker set search_path = ''
as $settlement$
declare
  l public.leases%rowtype;
  verified numeric;
  held numeric;
begin
  select * into l from public.leases where id = new.lease_id;
  if not found or l.landlord_id is distinct from new.landlord_id or l.tenant_id is distinct from new.tenant_id then
    raise exception 'Settlement must match the visible tenant, landlord and lease.';
  end if;
  if tg_op = 'UPDATE' and old.lease_id = new.lease_id and old.landlord_id = new.landlord_id
     and old.tenant_id = new.tenant_id and old.status = new.status
     and old.settled_at is not distinct from new.settled_at and old.deposit_amount = new.deposit_amount
     and old.deductions_amount = new.deductions_amount and old.refund_amount = new.refund_amount then
    return new;
  end if;
  verified := mushavo_private.verified_deposit_total(l.id);
  if verified is null or verified > l.deposit_amount or (l.deposit_paid and verified > 0 and verified < l.deposit_amount) then
    raise exception 'Review deposit receipts before changing settlement amounts or status.';
  end if;
  held := case when l.deposit_paid then l.deposit_amount else verified end;
  if new.deposit_amount is distinct from held or new.deductions_amount not between 0 and held
     or new.refund_amount is distinct from held - new.deductions_amount then
    raise exception 'Refund and deductions must reconcile with the deposit actually collected. Refresh the lease before saving.';
  end if;
  return new;
end;
$settlement$;
revoke all on function mushavo_private.check_deposit_settlement_funds() from public, anon, authenticated;
drop trigger if exists deposit_settlements_check_funds on public.deposit_settlements;
create trigger deposit_settlements_check_funds before insert or update on public.deposit_settlements
for each row execute function mushavo_private.check_deposit_settlement_funds();
notify pgrst, 'reload schema';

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

-- Signed inspection revisions: preserve the signed record and its evidence.
alter table public.property_inspections
  add column if not exists revises_inspection_id uuid references public.property_inspections(id) on delete restrict,
  add column if not exists revision_number integer not null default 1 check (revision_number >= 1);
create unique index if not exists inspections_one_successor
  on public.property_inspections(revises_inspection_id) where revises_inspection_id is not null;

create or replace function public.prevent_locked_inspection_changes()
returns trigger language plpgsql set search_path = public as $$
begin
  if old.status = 'locked' then
    raise exception 'Locked inspection records cannot be changed.';
  end if;
  if tg_op = 'DELETE' then
    if old.tenant_signed_at is not null then raise exception 'Signed inspection records cannot be deleted.'; end if;
    return old;
  end if;
  if old.tenant_signed_at is not null then
    -- Management may seal a signed record, but cannot change anything the tenant signed.
    if new.status <> 'locked' or
       (to_jsonb(new) - array['status','locked_by','locked_at','updated_at','updated_by']) is distinct from
       (to_jsonb(old) - array['status','locked_by','locked_at','updated_at','updated_by']) then
      raise exception 'Signed inspection records cannot be edited. Create a revision instead.';
    end if;
  end if;
  if (old.revises_inspection_id, old.revision_number) is distinct from
     (new.revises_inspection_id, new.revision_number) then
    raise exception 'Inspection revision lineage cannot change.';
  end if;
  if old.revises_inspection_id is not null and old.tenant_signed_at is null and new.status='locked' then
    raise exception 'A revised inspection requires a fresh tenant signature before locking.';
  end if;
  if new.status = 'locked' then
    new.locked_at := coalesce(new.locked_at,now()); new.locked_by := coalesce(new.locked_by,auth.uid());
  end if;
  new.updated_at := greatest(clock_timestamp(), old.updated_at + interval '1 microsecond');
  new.updated_by := coalesce(auth.uid(),new.updated_by);
  return new;
end;
$$;
drop trigger if exists property_inspections_lock_guard on public.property_inspections;
create trigger property_inspections_lock_guard before update or delete on public.property_inspections
  for each row execute function public.prevent_locked_inspection_changes();

create or replace function public.create_inspection_revision(p_original_id uuid)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare original public.property_inspections; draft public.property_inspections;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_original_id) then
    raise exception 'No permission to revise this inspection.';
  end if;
  select * into original from public.property_inspections where id=p_original_id for update;
  if not found or original.tenant_signed_at is null then raise exception 'Only a signed inspection can be revised.'; end if;
  if not exists (select 1 from public.leases l join public.tenants t on t.id=l.tenant_id
       join public.units u on u.id=l.unit_id join public.properties p on p.id=u.property_id
       where l.id=original.lease_id and l.tenant_id=original.tenant_id and l.unit_id=original.unit_id
       and l.landlord_id=original.landlord_id and p.id=original.property_id and p.landlord_id=l.landlord_id
       and t.landlord_id=l.landlord_id and t.profile_id is not null and t.archived_at is null) then
    raise exception 'Original lease and tenant relationship are not available for a new signature.';
  end if;
  select * into draft from public.property_inspections where revises_inspection_id=original.id;
  if found then
    if draft.tenant_signed_at is not null or draft.status='locked' then
      raise exception 'A newer signed inspection exists. Open the latest version.';
    end if;
    return draft;
  end if;
  insert into public.property_inspections
    (landlord_id,property_id,unit_id,lease_id,tenant_id,maintenance_request_id,inspection_type,status,scheduled_for,
     inspected_at,inspector_profile_id,meter_readings,room_conditions,summary_notes,deposit_deduction_amount,
     deposit_deduction_notes,compared_to_inspection_id,revises_inspection_id,revision_number,created_by,updated_by)
  values (original.landlord_id,original.property_id,original.unit_id,original.lease_id,original.tenant_id,
    original.maintenance_request_id,original.inspection_type,'draft',original.scheduled_for,original.inspected_at,
    auth.uid(),original.meter_readings,original.room_conditions,original.summary_notes,original.deposit_deduction_amount,
    original.deposit_deduction_notes,original.compared_to_inspection_id,original.id,original.revision_number+1,auth.uid(),auth.uid())
  returning * into draft;
  return draft;
end;
$$;

-- Delegate business validation to the existing save. A stale editor must reload, not overwrite.
create or replace function public.save_inspection_version(
  p_inspection_id uuid, p_unit_id uuid, p_inspection_type text, p_status text, p_scheduled_for date,
  p_inspected_at timestamptz, p_compared_to_inspection_id uuid,p_meter_readings jsonb,p_room_conditions jsonb,
  p_summary_notes text,p_deposit_deduction_amount numeric,p_deposit_deduction_notes text,p_expected_updated_at timestamptz
) returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare old_row public.property_inspections;
begin
  if p_inspection_id is not null then
    if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then raise exception 'No permission to edit this inspection.'; end if;
    select * into old_row from public.property_inspections where id=p_inspection_id for update;
    if not found or p_expected_updated_at is null or old_row.updated_at is distinct from p_expected_updated_at then
      raise exception 'Inspection changed. Refresh and review the latest version.';
    end if;
  end if;
  return public.save_property_inspection(p_inspection_id,p_unit_id,p_inspection_type,p_status,p_scheduled_for,p_inspected_at,
    p_compared_to_inspection_id,p_meter_readings,p_room_conditions,p_summary_notes,p_deposit_deduction_amount,p_deposit_deduction_notes);
end;
$$;

-- Leave the old signature installed, but it can only be called by the checked wrapper.
revoke execute on function public.tenant_sign_inspection(uuid,text) from public, anon, authenticated;
create or replace function public.sign_inspection_version(p_inspection_id uuid,p_signature_name text,p_expected_updated_at timestamptz)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare inspected public.property_inspections;
begin
  if auth.uid() is null or not public.can_access_inspection(p_inspection_id) then raise exception 'Inspection could not be signed.'; end if;
  select * into inspected from public.property_inspections where id=p_inspection_id for update;
  if not found or p_expected_updated_at is null or inspected.updated_at is distinct from p_expected_updated_at then
    raise exception 'Inspection changed. Refresh and review the latest version before signing.';
  end if;
  return public.tenant_sign_inspection(p_inspection_id,p_signature_name);
end;
$$;

-- File registration/deletion and signing serialize on the same parent. Advance the review timestamp for evidence changes.
create or replace function public.guard_inspection_evidence_changes()
returns trigger language plpgsql security definer set search_path = public as $$
declare target_id uuid; inspected public.property_inspections;
begin
  target_id := case when tg_op='DELETE' then old.inspection_id else new.inspection_id end;
  if tg_op='UPDATE' and (new.inspection_id,new.object_path) is distinct from (old.inspection_id,old.object_path) then
    raise exception 'Inspection evidence cannot be moved.';
  end if;
  select * into inspected from public.property_inspections where id=target_id for update;
  -- Parent delete may cascade only for an unsigned, unlocked original (the parent guard enforces it).
  if not found and tg_op='DELETE' then return old; end if;
  if not found or inspected.status='locked' or inspected.tenant_signed_at is not null then
    raise exception 'Signed or locked inspection evidence cannot change.';
  end if;
  update public.property_inspections set updated_at=clock_timestamp() where id=target_id;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
drop trigger if exists inspection_evidence_content_guard on public.inspection_files;
create trigger inspection_evidence_content_guard before insert or update or delete on public.inspection_files
  for each row execute function public.guard_inspection_evidence_changes();

create or replace function public.register_inspection_version_file(p_inspection_id uuid,p_file_kind text,
  p_room_name text,p_caption text,p_object_path text,p_mime_type text,p_file_size bigint,p_expected_updated_at timestamptz)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare inspected public.property_inspections;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then raise exception 'No permission to add evidence.'; end if;
  select * into inspected from public.property_inspections where id=p_inspection_id for update;
  if not found or p_expected_updated_at is null or inspected.updated_at is distinct from p_expected_updated_at then
    raise exception 'Inspection changed. Refresh and review the latest version.';
  end if;
  perform public.register_inspection_file(p_inspection_id,p_file_kind,p_room_name,p_caption,p_object_path,p_mime_type,p_file_size);
  select * into inspected from public.property_inspections where id=p_inspection_id;
  return inspected;
end;
$$;

-- Storage uses this helper for INSERT, UPDATE and DELETE. Registered bytes are never overwritten:
-- for unsigned evidence remove its metadata first (which advances the review timestamp).
create or replace function public.can_manage_inspection_file(p_object_name text)
returns boolean language plpgsql volatile security definer set search_path = public as $$
declare target_id uuid := public.inspection_file_inspection_id(p_object_name); inspected public.property_inspections;
begin
  if auth.uid() is null or target_id is null or not public.can_manage_inspection(target_id) then return false; end if;
  select * into inspected from public.property_inspections where id=target_id for update;
  return found and inspected.landlord_id::text=split_part(p_object_name,'/',1)
    and inspected.status<>'locked' and inspected.tenant_signed_at is null
    and not exists(select 1 from public.inspection_files where object_path=p_object_name);
end;
$$;
revoke all on function public.guard_inspection_evidence_changes() from public,anon,authenticated;
-- Stale cached clients must refresh instead of writing through unversioned RPCs. Some earlier
-- installations also have a lease-argument overload. Target only this inspection surface.
do $inspection_acl$
declare old_save regprocedure;
begin
  for old_save in select p.oid::regprocedure from pg_proc p
    where p.pronamespace='public'::regnamespace and p.proname in ('save_property_inspection','register_inspection_file')
  loop execute format('revoke execute on function %s from public, anon, authenticated',old_save); end loop;
end;
$inspection_acl$;
revoke all on function public.register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz) from public,anon;
grant execute on function public.register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz) to authenticated;
revoke all on function public.create_inspection_revision(uuid),public.sign_inspection_version(uuid,text,timestamptz),
  public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz) from public,anon;
grant execute on function public.create_inspection_revision(uuid),public.sign_inspection_version(uuid,text,timestamptz),
  public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz) to authenticated;
notify pgrst, 'reload schema';
-- End signed inspection revisions.

-- Period-aware rent: read-only accounting shared by reports, forms, and the existing admin checks.
create schema if not exists mushavo_private;

-- Invoker (never definer): browser access retains both the finance predicate and underlying RLS.
-- The existing admin-checked SECURITY DEFINER automation runner executes as its database owner.
-- Identify that server execution role from pg_proc; a client cannot opt into it via a parameter.
create or replace function mushavo_private.rent_period_balances(p_lease uuid, p_through date)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric,
              submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 with active as (
   select l.* from public.leases l where l.status='active' and l.id=p_lease and (
     current_user = (select pg_get_userbyid(f.proowner) from pg_proc f
                     where f.oid=to_regprocedure('public.run_automation_checks()'))
     or (auth.uid() is not null and public.current_user_can_access_lease_finance(l.id)
         and p_through <= (date_trunc('month',current_date) + interval '2 months - 1 day')::date)
   )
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
   select l.id,m.d::date m,coalesce(c.due_date,greatest(m.d::date,l.start_date)) due_on,
          coalesce(c.amount,l.monthly_rent) due, coalesce(cp.paid,0)+coalesce(d.paid,0) paid, coalesce(pr.claimed,0) claimed
   from active l cross join lateral generate_series(date_trunc('month',l.start_date),
     date_trunc('month',least(p_through,l.end_date)),interval '1 month') m(d)
   left join c on c.lease_id=l.id and date_trunc('month',c.period_start)=m.d
   left join cp on cp.charge_id=c.id left join direct d on d.lease_id=l.id and d.m=m.d
   left join proofs pr on pr.lease_id=l.id and pr.m=m.d
   where c.id is not null or not exists(select 1 from public.lease_charges v where v.lease_id=l.id and v.charge_type='rent' and date_trunc('month',v.period_start)=m.d)
 ), bad as (
   select l.id from active l where
     exists(select 1 from a where a.charge_lease is distinct from a.pay_lease)
     or exists(select 1 from c left join cp on cp.charge_id=c.id where
       c.tenant_id<>l.tenant_id or c.landlord_id<>l.landlord_id or c.period_start is null or c.amount_paid<>coalesce(cp.paid,0))
     or exists(select 1 from c group by date_trunc('month',c.period_start) having count(*)>1)
     or exists(select 1 from remainder r where r.rest<0 or (r.rest>0 and
       (coalesce(r.rent_period_start,r.payment_date) is null or date_trunc('month',coalesce(r.rent_period_start,r.payment_date))<>date_trunc('month',coalesce(r.rent_period_end,r.rent_period_start,r.payment_date)))))
     or exists(select 1 from direct d where d.m < date_trunc('month',l.start_date) or d.m > date_trunc('month',l.end_date)
       or (d.m <= date_trunc('month',p_through) and not exists(select 1 from periods x where x.m=d.m)))
     or exists(select 1 from periods x where x.paid>x.due)
 )
 select x.id,x.m,x.due_on,x.due,x.paid,x.claimed,null::text from periods x where x.due>x.paid and not exists(select 1 from bad)
 union all select b.id,null::date,null::date,null::numeric,null::numeric,null::numeric,'Rent records need reconciliation.' from bad b
$$;
revoke all on function mushavo_private.rent_period_balances(uuid,date) from public, anon;
grant execute on function mushavo_private.rent_period_balances(uuid,date) to authenticated;

-- Like the report this replaces, the client runs both wrappers as invoker. No new table privileges.
create or replace function mushavo_private.scoped_rent_periods(p_lease uuid, p_form boolean)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric,
              submitted numeric, review_reason text)
language plpgsql stable security invoker set search_path = '' as $$
declare
  scoped_lease uuid;
  horizon date := case when p_form then (date_trunc('month',current_date) + interval '2 months - 1 day')::date else current_date end;
begin
  if auth.uid() is null or (p_form and p_lease is null) then return; end if;
  for scoped_lease in select l.id from public.leases l where l.status='active' and (p_lease is null or l.id=p_lease)
    and public.current_user_can_access_lease_finance(l.id)
  loop
    return query select x.* from mushavo_private.rent_period_balances(scoped_lease,horizon) x
      where p_form or x.due_date <= current_date or x.review_reason is not null;
  end loop;
end;
$$;
revoke all on function mushavo_private.scoped_rent_periods(uuid,boolean) from public, anon;
grant execute on function mushavo_private.scoped_rent_periods(uuid,boolean) to authenticated;

create or replace function public.get_active_rent_periods(p_lease_id uuid default null)
returns table(lease_id uuid, period_start date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 select x.lease_id,x.period_start,x.charged,x.verified_paid,x.submitted,x.review_reason
 from mushavo_private.scoped_rent_periods(p_lease_id,false) x
$$;
revoke all on function public.get_active_rent_periods(uuid) from public,anon;
grant execute on function public.get_active_rent_periods(uuid) to authenticated;

create or replace function public.get_payment_form_rent_periods(p_lease_id uuid)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 select * from mushavo_private.scoped_rent_periods(p_lease_id,true)
$$;
revoke all on function public.get_payment_form_rent_periods(uuid) from public,anon;
grant execute on function public.get_payment_form_rent_periods(uuid) to authenticated;

-- The outer admin guard and the existing preference/dedupe writer remain authoritative.
-- No job, invocation, backfill or device delivery is installed by this migration.
create or replace function mushavo_private.notify_rent_periods(p_rule text, p_today date, p_before int, p_after int)
returns integer language plpgsql security invoker set search_path = '' as $$
declare
  item record;
  recipient record;
  msg text;
  total integer := 0;
  prefix text;
  horizon date := case when p_rule='rent_due_reminder' then p_today+greatest(p_before,0) else p_today end;
begin
  for item in
    select l.id,l.landlord_id,t.profile_id tenant_profile_id,u.unit_number,p.name property_name,
           b.period_start,b.due_date,b.charged,b.verified_paid,b.submitted,
           least((b.period_start+interval '1 month - 1 day')::date,
                 b.period_start+(extract(day from l.start_date)::int-1)) legacy_due
    from public.leases l join public.tenants t on t.id=l.tenant_id and t.landlord_id=l.landlord_id
      and t.invite_accepted and t.archived_at is null
    join public.units u on u.id=l.unit_id and u.archived_at is null
    join public.properties p on p.id=u.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
    cross join lateral mushavo_private.rent_period_balances(l.id,horizon) b
    where l.status='active' and l.end_date>=p_today and l.start_date<=horizon
      and (public.is_super_admin() or public.admin_staff_can_access_lease(l.id))
      and b.review_reason is null and b.charged>b.verified_paid+b.submitted
      and ( (p_rule='rent_due_reminder' and b.period_start>=date_trunc('month',p_today)::date
             and b.due_date between p_today and horizon)
         or (p_rule='overdue_rent_alert' and b.period_start=date_trunc('month',p_today)::date
             and p_today>b.due_date+greatest(p_after,0)) )
  loop
    msg := public.automation_template_message(p_rule,case when p_rule='rent_due_reminder'
      then 'Your rent for {property} / Unit {unit} is due on {date}.'
      else 'Rent for {property} / Unit {unit} is overdue.' end);
    msg := replace(replace(replace(msg,'{property}',coalesce(item.property_name,'Property')),
             '{unit}',coalesce(item.unit_number,'-')),'{date}',to_char(item.due_date,'Mon DD, YYYY'));
    msg := msg || ' Rent period: ' || to_char(item.period_start,'Mon YYYY') || '.';
    if item.submitted>0 then
      msg := msg || ' Proof awaiting verification: ' || round(item.submitted,2)::text
                 || '. Amount not covered by payment or pending proof: '
                 || round(item.charged-item.verified_paid-item.submitted,2)::text || ' (lease currency).';
    end if;
    for recipient in
      select item.tenant_profile_id profile_id,'tenant' kind
      union all select item.landlord_id,'landlord' where p_rule='overdue_rent_alert'
    loop
      if recipient.profile_id is null then continue; end if;
      prefix := (case when p_rule='rent_due_reminder' then 'rent_due:' else 'overdue_rent:'||recipient.kind||':' end)
                ||item.id::text||':';
      -- A previously attempted notice used a computed anniversary date; don't send it twice.
      if exists(select 1 from public.automation_runs ar where ar.dedupe_key=prefix||item.legacy_due::text)
        then continue; end if;
      if public.create_automation_notification(p_rule,recipient.profile_id,item.landlord_id,
         p_rule::public.notification_type,msg,item.id,'leases',item.id,prefix||item.period_start::text)
        then total:=total+1; end if;
    end loop;
  end loop;
  return total;
end;
$$;
revoke all on function mushavo_private.notify_rent_periods(text,date,int,int) from public,anon,authenticated;

create or replace function public.run_automation_checks()
returns table(rule_key text, notifications_created integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  rule_record record;
  item_record record;
  created_count integer;
  message_text text;
begin
  if not public.is_admin_or_admin_staff() then
    raise exception 'Only Mushavo Homes admin accounts can run automation checks.';
  end if;

  for rule_record in select * from public.automation_rules where is_enabled = true order by public.automation_rules.rule_key loop
    created_count := 0;

    if rule_record.rule_key = 'subscription_expiry_reminder' then
      for item_record in
        select ls.id, ls.landlord_id as profile_id, ls.landlord_id, ls.expires_at::date as expires_on
        from public.landlord_subscriptions ls
        join public.profiles p on p.id = ls.landlord_id
        where ls.access_suspended_at is null
          and p.archived_at is null
          and ls.status in ('trial', 'active')
          and ls.expires_at::date between current_date and (current_date + rule_record.days_before)

        union all

        select p.id, p.id as profile_id, null::uuid as landlord_id, p.staff_subscription_expires_at as expires_on
        from public.profiles p
        where p.role = 'staff'
          and p.staff_type = 'freelancer'
          and p.archived_at is null
          and p.access_suspended_at is null
          and p.staff_subscription_status in ('trial', 'active')
          and p.staff_subscription_expires_at between current_date and (current_date + rule_record.days_before)

        union all

        select mc.id, mc.leader_profile_id as profile_id, null::uuid as landlord_id, mc.subscription_expires_at as expires_on
        from public.management_companies mc
        join public.profiles p on p.id = mc.leader_profile_id
        where mc.archived_at is null
          and p.archived_at is null
          and mc.access_suspended_at is null
          and mc.subscription_status in ('trial', 'active')
          and mc.subscription_expires_at between current_date and (current_date + rule_record.days_before)
      loop
        message_text := replace(
          public.automation_template_message('subscription_expiry_reminder', 'Your Mushavo Homes subscription expires on {date}.'),
          '{date}',
          to_char(item_record.expires_on, 'Mon DD, YYYY')
        );
        if public.create_automation_notification(
          'subscription_expiry_reminder',
          item_record.profile_id,
          item_record.landlord_id,
          'subscription_expiry_reminder',
          message_text,
          item_record.id,
          'subscriptions',
          item_record.id,
          'subscription_expiry:' || item_record.id::text || ':' || item_record.expires_on::text
        ) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key = 'lease_expiry_reminder' then
      for item_record in
        select
          l.id,
          l.landlord_id,
          l.end_date,
          t.profile_id as tenant_profile_id,
          t.full_name as tenant_name,
          u.unit_number,
          p.name as property_name
        from public.leases l
        join public.tenants t on t.id = l.tenant_id
        join public.units u on u.id = l.unit_id
        join public.properties p on p.id = u.property_id
        where l.status = 'active'
          and l.end_date between current_date and (current_date + rule_record.days_before)
      loop
        message_text := public.automation_template_message('lease_expiry_reminder', 'The lease for {tenant} at {property} / Unit {unit} expires on {date}.');
        message_text := replace(message_text, '{tenant}', coalesce(item_record.tenant_name, 'Tenant'));
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{date}', to_char(item_record.end_date, 'Mon DD, YYYY'));

        if public.create_automation_notification('lease_expiry_reminder', item_record.landlord_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:landlord:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('lease_expiry_reminder', item_record.tenant_profile_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:tenant:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key in ('rent_due_reminder','overdue_rent_alert') then
      created_count := mushavo_private.notify_rent_periods(
        rule_record.rule_key,current_date,rule_record.days_before,rule_record.days_after
      );

    elsif rule_record.rule_key = 'maintenance_escalation' then
      for item_record in
        select
          mr.id,
          mr.landlord_id,
          mr.assigned_to_staff_id,
          mr.created_at,
          u.unit_number,
          p.name as property_name
        from public.maintenance_requests mr
        left join public.units u on u.id = mr.unit_id
        left join public.properties p on p.id = u.property_id
        where mr.status in ('open', 'quote_requested', 'quote_sent', 'approved', 'scheduled', 'in_progress')
          and mr.created_at::date <= (current_date - rule_record.threshold_days)
      loop
        message_text := public.automation_template_message('maintenance_escalation', 'Maintenance request for {property} / Unit {unit} has been open for {days} days and needs attention.');
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{days}', greatest(0, current_date - item_record.created_at::date)::text);
        if public.create_automation_notification('maintenance_escalation', item_record.landlord_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:landlord:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('maintenance_escalation', item_record.assigned_to_staff_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:staff:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;
    end if;

    rule_key := rule_record.rule_key;
    notifications_created := created_count;
    return next;
  end loop;
end;
$$;
notify pgrst, 'reload schema';

-- 20261208160002_private_signup.sql
-- Direct registration validates private identity details inside the authenticated transaction.

begin;

create or replace function public.clear_completed_tenant_signup_id()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  actor uuid := auth.uid();
begin
  if actor is null or not exists (
    select 1 from auth.users u join public.profiles p on p.id = u.id
    where u.id = actor and u.email_confirmed_at is not null
      and u.raw_user_meta_data ->> 'mushavo_signup' = 'tenant_direct'
      and p.role = 'tenant' and p.archived_at is null and p.access_suspended_at is null
    for update of u
  ) then
    return;
  end if;

  update auth.users u set raw_user_meta_data = u.raw_user_meta_data - 'id_number'
  where u.id = actor and exists (
    select 1 from public.tenants t where t.profile_id = actor and t.archived_at is null
      and nullif(lower(btrim(t.id_number)), '') = lower(btrim(u.raw_user_meta_data ->> 'id_number'))
  );
  update auth.identities i set identity_data = i.identity_data - 'id_number'
  where i.user_id = actor and i.provider = 'email' and exists (
    select 1 from public.tenants t where t.profile_id = actor and t.archived_at is null
      and nullif(lower(btrim(t.id_number)), '') = lower(btrim(i.identity_data ->> 'id_number'))
  );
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
set search_path = public
as $$
declare
  user_id uuid := auth.uid();
  user_email text;
  normalized_email text;
  normalized_name text := trim(coalesce(p_full_name, ''));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  raw_phone text := trim(coalesce(p_phone, ''));
  normalized_id text := lower(trim(coalesce(p_id_number, '')));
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

  if normalized_name = '' or normalized_email = '' or length(normalized_phone) < 6 or normalized_id = '' or p_country_id is null then
    raise exception 'Name, country, email, phone number, and national ID number are required.';
  end if;

  if not exists (
    select 1
    from public.countries c
    where c.id = p_country_id
      and c.archived_at is null
  ) then
    raise exception 'Select a valid country before creating the tenant account.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || normalized_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-id:' || normalized_id, 0));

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

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and lower(trim(coalesce(t.id_number, ''))) = normalized_id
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
    id_number,
    country_id,
    invite_accepted
  )
  values (
    null,
    user_id,
    normalized_name,
    raw_phone,
    normalized_email,
    p_id_number,
    p_country_id,
    true
  )
  returning id into tenant_id;

  perform public.clear_completed_tenant_signup_id();
  return tenant_id;
end;
$$;

create or replace function public.register_free_landlord(
  p_full_name text,
  p_phone text default '',
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  user_email text;
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a landlord account.';
  end if;

  select lower(trim(coalesce(u.email, ''))) into user_email from auth.users u where u.id = auth.uid() for update;

  if trim(coalesce(p_full_name, '')) = '' then
    raise exception 'Full name is required.';
  end if;

  if p_country_id is null then
    raise exception 'Country is required.';
  end if;

  if not exists (
    select 1
    from public.countries c
    where c.id = p_country_id
      and c.archived_at is null
  ) then
    raise exception 'Select a valid country before creating the landlord account.';
  end if;

  if user_email = '' then
    raise exception 'Email could not be read from the signed in user.';
  end if;

  if length(normalized_phone) < 6 then
    raise exception 'Enter a valid phone number.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || user_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));

  if exists (select 1 from public.profiles p where p.id = auth.uid()) then
    raise exception 'This login already has a Mushavo Homes profile.';
  end if;

  if exists (select 1 from public.profiles p where lower(p.email) = user_email and p.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (select 1 from public.tenants t where lower(t.email) = user_email and t.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = user_email
      and it.used = false
      and it.expires_at > now()
  ) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
      and p.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
      and t.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if exists (
    select 1 from public.invite_tokens it
    where not it.used and it.expires_at > now()
      and regexp_replace(coalesce(it.metadata ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'An account could not be registered with those details.';
  end if;

  insert into public.profiles (
    id,
    landlord_id,
    full_name,
    phone,
    email,
    role,
    country_id,
    email_verified,
    verified_at
  )
  values (
    auth.uid(),
    null,
    trim(p_full_name),
    coalesce(trim(p_phone), ''),
    user_email,
    'landlord',
    p_country_id,
    true,
    now()
  );

  update public.landlord_subscriptions
  set
    subscription_plan = 'free',
    property_limit = 1,
    unit_limit = 1,
    personal_staff_limit = 0,
    partner_connection_limit = 1,
    status = 'active',
    expires_at = '2099-12-31 23:59:59+00',
    country_id = p_country_id,
    notes = 'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.',
    updated_at = now()
  where landlord_id = auth.uid();

  if not found then
    insert into public.landlord_subscriptions (
      landlord_id,
      subscription_plan,
      property_limit,
      unit_limit,
      personal_staff_limit,
      partner_connection_limit,
      status,
      expires_at,
      country_id,
      notes
    )
    values (
      auth.uid(),
      'free',
      1,
      1,
      0,
      1,
      'active',
      '2099-12-31 23:59:59+00',
      p_country_id,
      'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.'
    );
  end if;

  return auth.uid();
end;
$$;

revoke execute on function public.signup_identity_exists(text, text) from public, anon, authenticated;
revoke execute on function public.tenant_signup_identity_exists(text, text, text) from public, anon, authenticated;
revoke execute on function public.register_tenant_account(text, text, text, uuid) from public, anon;
revoke execute on function public.register_free_landlord(text, text, uuid) from public, anon;
revoke execute on function public.clear_completed_tenant_signup_id() from public, anon;
grant execute on function public.register_tenant_account(text, text, text, uuid), public.register_free_landlord(text, text, uuid), public.clear_completed_tenant_signup_id() to authenticated;
grant select (name, code) on public.countries to anon;

commit;

-- 20261208162319_profile_and_invite_authorization.sql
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

-- 20261208163001_account_requests_and_account_lifecycle.sql
begin;

create schema if not exists mushavo_private;
revoke all on schema mushavo_private from public, anon;
-- Existing row policies call narrowly granted helper functions.
grant usage on schema mushavo_private to authenticated;

create or replace function public.is_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid()
    and p.role = 'super_admin' and p.archived_at is null and p.access_suspended_at is null
    and p.staff_subscription_status <> 'suspended')
$$;

create or replace function mushavo_private.require_active_super_admin()
returns void language plpgsql volatile security definer set search_path = '' as $$
begin
  perform 1 from public.profiles p where p.id=auth.uid() and p.role='super_admin'
    and p.archived_at is null and p.access_suspended_at is null and p.staff_subscription_status<>'suspended'
    for share;
  if not found then
    raise insufficient_privilege using message = 'An active super administrator is required.';
  end if;
end;
$$;
revoke all on function mushavo_private.require_active_super_admin() from public, anon, authenticated;

-- A private request enters the existing admin enquiry inbox. A submitted email
-- identifies a contact address only. Intake never changes an account or a plan.
create or replace function public.submit_account_request(
  p_kind text, p_email text, p_name text default '', p_country text default '', p_message text default ''
) returns void language plpgsql security definer set search_path = '' as $$
declare
  k text := lower(btrim(coalesce(p_kind, '')));
  email_address text := lower(btrim(coalesce(p_email, '')));
  contact_name text := coalesce(nullif(btrim(p_name), ''), 'Not provided');
  contact_country text := coalesce(nullif(btrim(p_country), ''), 'Not provided');
  details text := coalesce(nullif(btrim(p_message), ''), 'Review requested.');
begin
  if k not in ('privacy','deletion','cancellation') or length(email_address) > 254
    or email_address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or length(contact_name) > 200 or length(contact_country) > 150 or length(details) > 4000 then
    raise invalid_parameter_value using message = 'Check the request type, email and message.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(k || '|' || email_address, 0));
  if exists (select 1 from public.enquiries e where e.source='account_request' and e.enquiry_type=k
    and e.email=email_address and e.full_name=contact_name and e.country_name=contact_country
    and e.message=details and e.created_at >= now() - interval '5 minutes') then return; end if;
  insert into public.enquiries(enquiry_type, email, full_name, country_name, message, source)
    values(k, email_address, contact_name, contact_country, details, 'account_request');
end;
$$;
revoke all on function public.submit_account_request(text,text,text,text,text) from public, anon, authenticated;
grant execute on function public.submit_account_request(text,text,text,text,text) to anon, authenticated;

drop policy if exists "enquiries public insert" on public.enquiries;
create policy "enquiries public insert" on public.enquiries for insert to anon, authenticated with check (
  source = 'website' and lower(trim(enquiry_type)) not in ('privacy', 'deletion', 'cancellation')
  and length(trim(full_name)) > 0 and length(trim(email)) > 0
  and length(trim(country_name)) > 0 and length(trim(message)) > 0
  and status = 'new' and handled_by is null and handled_at is null
);
drop policy if exists mushavo_private_request_read on public.enquiries;
create policy mushavo_private_request_read on public.enquiries as restrictive for select to authenticated
  using (source <> 'account_request' or public.is_super_admin());
drop policy if exists mushavo_private_request_update on public.enquiries;
create policy mushavo_private_request_update on public.enquiries as restrictive for update to authenticated
  using (source <> 'account_request' or public.is_super_admin()) with check (source <> 'account_request' or public.is_super_admin());
drop policy if exists mushavo_private_request_delete on public.enquiries;
create policy mushavo_private_request_delete on public.enquiries as restrictive for delete to authenticated
  using (source <> 'account_request' or public.is_super_admin());

-- Only the lifecycle RPCs can remove these rows. They protect related accounts
-- and retained records, including FKs inherited from older installations.
revoke delete on public.profiles, public.tenants, public.management_companies from public, anon, authenticated;

-- Country-assigned staff may maintain the allowed account details in scope.
-- Changing archive status for an independent profile is a platform decision.
create or replace function mushavo_private.guard_profile_archive_role()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
     (new.archived_at,new.archived_by) is distinct from (old.archived_at,old.archived_by)
     and not public.is_super_admin() then
    raise insufficient_privilege using message = 'Platform archive permission is required.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_profile_archive_role() from public, anon, authenticated;
drop trigger if exists mushavo_guard_profile_archive_role on public.profiles;
create trigger mushavo_guard_profile_archive_role before update of archived_at, archived_by on public.profiles
for each row execute function mushavo_private.guard_profile_archive_role();
-- Included inside the account lifecycle migration after require_active_super_admin().
-- Landlord archive is reversible without rewriting tenancy, plan or suspension history.

create or replace function mushavo_private.lock_landlord_target(p_profile_id uuid, p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  invitation public.invite_tokens;
  linked_landlord uuid;
begin
  perform mushavo_private.require_active_super_admin();
  if p_profile_id is null and p_invite_id is null then
    raise exception 'Select a landlord or an invitation.' using errcode='22023';
  end if;
  if p_profile_id is not null then
    perform 1 from auth.users where id=p_profile_id for update;
    perform 1 from public.profiles where id=p_profile_id and role='landlord' for update;
    if not found then raise exception 'Landlord account not found.' using errcode='22023'; end if;
    perform 1 from public.landlord_subscriptions where landlord_id=p_profile_id for update;
  end if;
  if p_invite_id is null then return; end if;
  select * into invitation from public.invite_tokens where id=p_invite_id and role='landlord' for update;
  if not found then raise exception 'Landlord invitation not found.' using errcode='22023'; end if;
  select landlord_id into linked_landlord from public.landlord_subscriptions where invite_token_id=p_invite_id for update;
  if invitation.used and invitation.accepted_by is null and linked_landlord is null and exists(
      select 1 from public.profiles p where p.role='landlord' and lower(p.email)=lower(invitation.email)) then
    raise exception 'Review the original account link for this historical invitation.' using errcode='22023';
  end if;
  if (invitation.accepted_by is not null and invitation.accepted_by is distinct from p_profile_id)
     or (linked_landlord is not null and linked_landlord is distinct from p_profile_id)
     or (p_profile_id is not null and linked_landlord is distinct from p_profile_id
                               and invitation.accepted_by is distinct from p_profile_id) then
    raise exception 'Select the account belonging to this invitation.' using errcode='22023';
  end if;
end;
$$;
revoke all on function mushavo_private.lock_landlord_target(uuid,uuid) from public,anon,authenticated;

-- Retained business tables can refer to the same person as tenant, payer, signer,
-- reviewer, uploader or property owner. Check every ordinary single-column FK into
-- the target, including SET NULL links that would silently detach evidence.
create or replace function mushavo_private.has_lifecycle_records(p_parent regclass, p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  link record;
  present boolean;
begin
  if p_parent not in ('public.profiles'::regclass,'public.tenants'::regclass) or p_id is null then
    raise exception 'A valid lifecycle target is required.' using errcode='22023';
  end if;
  for link in
    select distinct child.relname, col.attname
    from pg_catalog.pg_constraint fk
    join pg_catalog.pg_class child on child.oid=fk.conrelid
    join pg_catalog.pg_namespace ns on ns.oid=child.relnamespace
    join pg_catalog.pg_attribute col on col.attrelid=child.oid and col.attnum=fk.conkey[1]
    where fk.contype='f' and fk.confrelid=p_parent and cardinality(fk.conkey)=1 and ns.nspname='public'
      and child.relname in ('properties','units','tenants','leases','payments','payment_submissions',
        'lease_charges','payment_allocations','lease_ledger_entries','finance_audit_events','platform_payments',
        'partner_payments','partner_reconciliations','tenant_applications','tenant_documents','lease_lifecycle_items',
        'deposit_settlements','tenant_reference_requests','property_inspections','inspection_files','maintenance_requests',
        'maintenance_quotes','maintenance_activity','unit_listings','listing_leads','viewing_requests','lead_followups','lead_activity')
  loop
    execute format('select exists(select 1 from public.%I where %I=$1)',link.relname,link.attname) into present using p_id;
    if present then return true; end if;
  end loop;
  return false;
end;
$$;
revoke all on function mushavo_private.has_lifecycle_records(regclass,uuid) from public,anon,authenticated;

create or replace function mushavo_private.has_lifecycle_files(p_record_id uuid,p_account_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  -- Unattached upload keys need not have a database FK. Avoid a check/delete race
  -- with Storage metadata writes, and let the administrator retry if Storage is busy.
  lock table storage.objects in share mode nowait;
  return exists(
    select 1 from storage.objects o
    where (p_account_id is not null and (to_jsonb(o)->>'owner_id'=p_account_id::text or to_jsonb(o)->>'owner'=p_account_id::text))
       or (o.bucket_id in ('inspection-files','lease-documents','tenant-documents','listing-photos','maintenance-photos','payment-proofs')
          and (split_part(o.name,'/',1) in (p_record_id::text,p_account_id::text)
            or split_part(o.name,'/',2)=p_record_id::text))
  );
exception when lock_not_available then
  raise exception 'File records are being updated. Retry the review.' using errcode='55P03';
end;
$$;
revoke all on function mushavo_private.has_lifecycle_files(uuid,uuid) from public,anon,authenticated;

create or replace function public.delete_landlord_account(p_profile_id uuid,p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,p_invite_id);
  update public.profiles set archived_at=now(), archived_by=auth.uid()
    where id=p_profile_id and archived_at is null;
  -- Keep the original invitation/subscription link as evidence. A restored account
  -- can issue a new invitation. Old registration credentials must remain retired.
  update public.invite_tokens set used=true, expires_at=least(expires_at,now())
    where used=false and (id=p_invite_id or (p_profile_id is not null and (
      (role='landlord' and accepted_by=p_profile_id)
      or (landlord_id=p_profile_id and (role='tenant' or
          (role='staff' and coalesce(metadata->>'staff_type','landlord')='landlord'))))));
end;
$$;

create or replace function public.unarchive_landlord_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,null);
  update public.profiles set archived_at=null,archived_by=null
    where id=p_profile_id and archived_at is not null;
end;
$$;

create or replace function public.permanently_delete_landlord_account(p_profile_id uuid,p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,p_invite_id);
  if p_profile_id is not null then
    if mushavo_private.has_lifecycle_records('public.profiles'::regclass,p_profile_id)
       or exists(select 1 from public.landlord_subscriptions where landlord_id=p_profile_id and subscription_plan<>'free')
       or exists(select 1 from public.landlord_subscription_admin_notes where landlord_id=p_profile_id and nullif(btrim(notes),'') is not null)
       or mushavo_private.has_lifecycle_files(p_profile_id,p_profile_id) then
      raise exception 'Retained rental, financial, document or file records need review. Use archive to pause this account.' using errcode='23503';
    end if;
    if exists(select 1 from public.invite_tokens where landlord_id=p_profile_id and
        (role not in ('tenant','staff','management_staff') or
         (role='management_staff' and nullif(metadata->>'management_company_id','') is null))) then
      raise exception 'Review linked invitations before removing this account.' using errcode='23503';
    end if;
    -- Old schemas cascade profiles.landlord_id when the landlord profile disappears.
    -- Release the pointer on EVERY other profile, leaving Auth, role, portfolio and
    -- suspension metadata intact, including independent tenants, IPMs and PMC staff.
    update public.profiles set landlord_id=null where landlord_id=p_profile_id and id<>p_profile_id;
    update public.invite_tokens set landlord_id=null where landlord_id=p_profile_id and
      ((role='staff' and metadata->>'staff_type'='freelancer') or role='management_staff');
    delete from auth.users where id=p_profile_id;
  end if;
  if p_invite_id is not null then
    delete from public.landlord_subscriptions where invite_token_id=p_invite_id and landlord_id is null;
    delete from public.invite_tokens where id=p_invite_id and role='landlord';
  end if;
end;
$$;

create or replace function public.permanently_delete_tenant_account(p_tenant_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  tenant public.tenants;
begin
  perform mushavo_private.require_active_super_admin();
  select * into tenant from public.tenants where id=p_tenant_id for update;
  if not found then raise exception 'Tenant record not found.' using errcode='22023'; end if;
  if tenant.landlord_id is null and tenant.profile_id is not null then
    raise exception 'This is an independent tenant account. Use the verified account request process.' using errcode='23503';
  end if;
  if mushavo_private.has_lifecycle_records('public.tenants'::regclass,p_tenant_id)
     or mushavo_private.has_lifecycle_files(p_tenant_id,tenant.profile_id) then
    raise exception 'Retained tenancy, financial, document or file records need review.' using errcode='23503';
  end if;
  -- Match the relationship itself. An email address or a shared account alone
  -- cannot identify which landlord's invitation to retire.
  update public.invite_tokens set used=true,expires_at=least(expires_at,now())
    where role='tenant' and landlord_id=tenant.landlord_id and used=false
      and (accepted_by is null or accepted_by=tenant.profile_id)
      and (metadata->>'tenant_id'=p_tenant_id::text or
        (nullif(metadata->>'tenant_id','') is null and token=tenant.invite_token));
  delete from public.tenants where id=p_tenant_id;
end;
$$;
revoke all on function public.delete_landlord_account(uuid,uuid), public.unarchive_landlord_account(uuid),
  public.permanently_delete_landlord_account(uuid,uuid), public.permanently_delete_tenant_account(uuid)
  from public,anon,authenticated;
grant execute on function public.delete_landlord_account(uuid,uuid), public.unarchive_landlord_account(uuid),
  public.permanently_delete_landlord_account(uuid,uuid), public.permanently_delete_tenant_account(uuid)
  to authenticated;

-- A public listing may reappear after restore only when the original plan and
-- publication controls still allow it. This does not modify anyone's lease.
create or replace function mushavo_private.listing_landlord_available(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from public.profiles p join public.landlord_subscriptions s on s.landlord_id=p.id
    where p.id=p_landlord_id and p.role='landlord' and p.archived_at is null and p.access_suspended_at is null
      and p.staff_subscription_status<>'suspended' and s.access_suspended_at is null and s.status in ('trial','active')
      and ((s.subscription_plan='free' and s.status='active') or
        (s.expires_at at time zone 'UTC')::date >= (now() at time zone 'UTC')::date)
  )
$$;
revoke all on function mushavo_private.listing_landlord_available(uuid) from public,anon,authenticated;

create or replace function public.submit_listing_lead(
  p_listing_id uuid,
  p_name text,
  p_email text,
  p_phone text,
  p_message text default null,
  p_preferred_viewing timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
begin
  if nullif(trim(p_name), '') is null or nullif(trim(p_email), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Please enter your name, email, and phone number.';
  end if;

  select l.* into listing_record
  from public.unit_listings l
  join public.units u on u.id=l.unit_id and u.archived_at is null
  join public.properties p on p.id=u.property_id and p.id=l.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
  join public.profiles owner on owner.id=l.landlord_id
  join public.landlord_subscriptions s on s.landlord_id=owner.id
  where l.id=p_listing_id and l.status='published' and l.archived_at is null
    and (u.status='vacant' or l.availability_status='available_soon')
  for share of owner,s,l,p,u;

  if listing_record.id is null or not mushavo_private.listing_landlord_available(listing_record.landlord_id) then
    raise exception 'This listing is no longer available.';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    listing_record.manager_profile_id, listing_record.management_company_id,
    trim(p_name), lower(trim(p_email)), trim(p_phone), nullif(trim(coalesce(p_message, '')), ''), lead_status
  )
  returning id into new_lead_id;

  if p_preferred_viewing is not null then
    insert into public.viewing_requests (
      lead_id, listing_id, unit_id, property_id, landlord_id, country_id, requested_for, status
    )
    values (
      new_lead_id, listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id, p_preferred_viewing, 'requested'
    );
  end if;

  insert into public.lead_activity (lead_id, activity_type, details)
  values (new_lead_id, 'created', case when p_preferred_viewing is null then 'Public enquiry submitted.' else 'Public viewing request submitted.' end);

  notify_message := case when p_preferred_viewing is null
    then 'A new listing enquiry is available in the property inbox.'
    else 'A new viewing request is available in the property inbox.'
  end;

  -- The saved manager may be a former publisher. Current partners read the
  -- property inbox under their present assignment. Only notify the owner here.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (listing_record.landlord_id, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;
-- The operator can archive a management company and its leader atomically.
create or replace function mushavo_private.set_company_archived(p_company_id uuid, p_archive boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company public.management_companies;
  stamp timestamptz;
begin
  perform mushavo_private.require_active_super_admin();
  select mc.* into strict company from public.management_companies mc where mc.id=p_company_id for update;
  perform 1 from public.profiles where id=company.leader_profile_id and role='management_leader' for update;
  if not found then raise exception 'Review the leader account before changing this company.'; end if;
  if p_archive then
    if company.archived_at is not null then return; end if;
    stamp := clock_timestamp();
    update public.management_companies set archived_at=stamp, archived_by=auth.uid() where id=company.id;
    update public.profiles set archived_at=stamp, archived_by=auth.uid()
      where id=company.leader_profile_id and archived_at is null;
  elsif company.archived_at is not null then
    -- Only reverse the leader change made by this same archive operation.
    update public.profiles set archived_at=null, archived_by=null where id=company.leader_profile_id
      and archived_at=company.archived_at and archived_by is not distinct from company.archived_by;
    update public.management_companies set archived_at=null, archived_by=null where id=company.id;
  end if;
end;
$$;
revoke all on function mushavo_private.set_company_archived(uuid,boolean) from public, anon, authenticated;

create or replace function public.archive_management_company(p_management_company_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.set_company_archived(p_management_company_id, true)
$$;
create or replace function public.unarchive_management_company(p_management_company_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.set_company_archived(p_management_company_id, false)
$$;

create or replace function mushavo_private.guard_company_archive()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
    (new.archived_at,new.archived_by) is distinct from (old.archived_at,old.archived_by) then
    raise insufficient_privilege using message = 'Use the company archive action.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_company_archive() from public, anon, authenticated;
drop trigger if exists mushavo_guard_company_archive on public.management_companies;
create trigger mushavo_guard_company_archive before update of archived_at, archived_by on public.management_companies
for each row execute function mushavo_private.guard_company_archive();

create or replace function public.unarchive_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.require_active_super_admin();
  update public.profiles set archived_at=null, archived_by=null where id=p_profile_id and role='staff';
  if not found then raise exception 'Staff account not found.'; end if;
end;
$$;

create or replace function public.permanently_delete_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.require_active_super_admin();
  perform 1 from public.profiles p where p.id=p_profile_id and p.role='staff' for update;
  if not found then raise exception 'Staff account not found.'; end if;
  if mushavo_private.has_lifecycle_records('public.profiles'::regclass,p_profile_id)
    or mushavo_private.has_lifecycle_files(p_profile_id,p_profile_id) then
    raise exception 'Financial or file records require a retention review.';
  end if;
  if exists (select from public.profiles where landlord_id=p_profile_id)
    or exists (select from public.tenants where profile_id=p_profile_id) then
    raise exception 'Review linked accounts before removing this login.';
  end if;
  delete from auth.users where id=p_profile_id;
end;
$$;

create or replace function public.permanently_delete_management_company(p_management_company_id uuid, p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company public.management_companies;
  invite public.invite_tokens;
begin
  perform mushavo_private.require_active_super_admin();
  if p_management_company_id is null and p_invite_id is null then raise exception 'Choose a company or invitation.'; end if;
  if p_management_company_id is not null then
    select * into strict company from public.management_companies where id=p_management_company_id for update;
    perform 1 from public.profiles where id=company.leader_profile_id and role='management_leader' for update;
    if not found then raise exception 'Review the company login before deleting this record.'; end if;
  end if;
  if p_invite_id is not null then
    select * into strict invite from public.invite_tokens where id=p_invite_id and role='management_leader' for update;
    if company.id is null and (invite.used or invite.accepted_by is not null) then
      raise exception 'An accepted invitation requires its matching company.';
    end if;
    if company.id is not null and (invite.accepted_by is not null and invite.accepted_by <> company.leader_profile_id
      or invite.accepted_by is null and lower(btrim(invite.email)) is distinct from
        (select lower(btrim(p.email)) from public.profiles p where p.id=company.leader_profile_id)) then
      raise exception 'This invitation belongs to another account.';
    end if;
  end if;
  if company.id is not null then
    if exists (select from public.platform_payments where management_company_id=company.id)
      or exists (select from public.partner_payments where management_company_id=company.id)
      or exists (select from public.partner_reconciliations where management_company_id=company.id)
      or exists (select from public.unit_listings where management_company_id=company.id)
      or exists (select from public.listing_leads where management_company_id=company.id)
      or mushavo_private.has_lifecycle_records('public.profiles'::regclass,company.leader_profile_id)
      or mushavo_private.has_lifecycle_files(company.id,company.leader_profile_id) then
      raise exception 'Company history or files require a retention review.';
    end if;
    if exists (select from public.profiles where landlord_id=company.leader_profile_id)
       or exists (select from public.tenants where profile_id=company.leader_profile_id) then
      raise exception 'Review linked accounts before removing the company login.';
    end if;
    -- Removing membership with the company leaves every staff login intact.
    delete from public.management_companies where id=company.id;
    delete from auth.users where id=company.leader_profile_id;
  end if;
  if p_invite_id is not null then delete from public.invite_tokens where id=p_invite_id; end if;
end;
$$;

create or replace function public.permanently_delete_management_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company_id uuid;
begin
  select mc.id into company_id from public.management_companies mc join public.profiles p on p.id=mc.leader_profile_id
    where p.id=auth.uid() and p.role='management_leader' and p.archived_at is null and p.access_suspended_at is null
    and p.staff_subscription_status <> 'suspended' and mc.archived_at is null and mc.access_suspended_at is null
    and mc.subscription_status <> 'suspended' and (mc.subscription_expires_at is null or
    mc.subscription_expires_at >= (now() at time zone 'UTC')::date) for update of mc;
  if company_id is null then raise insufficient_privilege using message='Company access is required.'; end if;
  delete from public.management_staff_permissions msp
  where msp.management_company_id=company_id and msp.staff_profile_id=p_profile_id and
    exists (select from public.profiles p where p.id=p_profile_id and p.role='management_staff');
  if not found then raise exception 'Staff membership not found.'; end if;
end;
$$;
revoke all on function public.archive_management_company(uuid), public.unarchive_management_company(uuid),
  public.unarchive_staff_account(uuid), public.permanently_delete_staff_account(uuid),
  public.permanently_delete_management_company(uuid,uuid), public.permanently_delete_management_staff_account(uuid)
  from public, anon, authenticated;
grant execute on function public.archive_management_company(uuid), public.unarchive_management_company(uuid),
  public.unarchive_staff_account(uuid), public.permanently_delete_staff_account(uuid),
  public.permanently_delete_management_company(uuid,uuid), public.permanently_delete_management_staff_account(uuid)
  to authenticated;
notify pgrst, 'reload schema';
commit;

-- 20261208163017_portfolio_scope.sql
-- Resolve the real property's owner before accepting a delegated property grant.
create schema if not exists mushavo_private;

create or replace function public.staff_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.staff_permissions sp on sp.landlord_id = p.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where p.id = p_property_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.archived_at is null and actor.access_suspended_at is null
      and actor.landlord_id = p.landlord_id and sp.status = 'approved'
      and (sp.all_properties or p.id = any(sp.property_ids))
  )
$$;

create or replace function public.management_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.management_landlord_permissions mlp on mlp.landlord_id = p.landlord_id
    join public.management_companies mc on mc.id = mlp.management_company_id
    join public.profiles actor on actor.id = auth.uid()
    where p.id = p_property_id and mc.archived_at is null and mlp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (mlp.all_properties or p.id = any(mlp.property_ids))
      and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = p.landlord_id and exists (
          select 1 from public.management_staff_permissions msp
          where msp.management_company_id = mc.id and msp.staff_profile_id = actor.id
            and msp.status = 'approved' and (msp.all_properties or p.id = any(msp.property_ids))
        )))
  )
$$;

-- An unassigned tenant belongs to a whole-portfolio assignment. For a limited
-- assignment, the tenant must have a lease at one of the permitted properties.
create or replace function public.staff_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.staff_permissions sp on sp.landlord_id = t.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where t.id = p_tenant_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.landlord_id = t.landlord_id and sp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (sp.all_properties or exists (
        select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
          and public.staff_can_access_unit(l.unit_id)))
  )
$$;

create or replace function public.management_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.management_landlord_permissions mlp on mlp.landlord_id = t.landlord_id and mlp.status = 'approved'
    join public.management_companies mc on mc.id = mlp.management_company_id and mc.archived_at is null
    join public.profiles actor on actor.id = auth.uid() and actor.archived_at is null and actor.access_suspended_at is null
    where t.id = p_tenant_id and (
      (mlp.all_properties and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = t.landlord_id and exists (
          select 1 from public.management_staff_permissions msp where msp.management_company_id = mc.id
            and msp.staff_profile_id = actor.id and msp.status = 'approved' and msp.all_properties))))
      or exists (select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
                 and public.management_can_access_unit(l.unit_id)))
  )
$$;

-- Private owner lookups avoid RLS recursion when two related tables have policies
-- referring to one another. They are never exposed as public RPCs.
create or replace function mushavo_private.property_owner(p_property uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.properties p where p.id = p_property
$$;
create or replace function mushavo_private.unit_owner(p_unit uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.units u join public.properties p on p.id = u.property_id where u.id = p_unit
$$;
create or replace function mushavo_private.lease_owner(p_lease uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select l.landlord_id from public.leases l where l.id = p_lease
    and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
$$;
revoke all on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) from public, anon;
grant usage on schema mushavo_private to authenticated;
grant execute on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) to authenticated;

create or replace function mushavo_private.guard_tenant_relationship()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user not in ('anon','authenticated') then return new; end if;
  if tg_op = 'INSERT' then
    if new.profile_id is null and not new.invite_accepted then return new; end if;
  elsif new.profile_id is not distinct from old.profile_id
        and new.invite_accepted is not distinct from old.invite_accepted
        and new.landlord_id is not distinct from old.landlord_id then
    return new;
  end if;
  raise exception 'Tenant relationships must be changed through the invitation or account workflow.' using errcode = '42501';
end;
$$;
revoke all on function mushavo_private.guard_tenant_relationship() from public, anon, authenticated;
drop trigger if exists tenants_guard_api_relationship on public.tenants;
create trigger tenants_guard_api_relationship before insert or update of profile_id, invite_accepted, landlord_id
on public.tenants for each row execute function mushavo_private.guard_tenant_relationship();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.landlord_id, old.tenant_id) is not distinct from
                           (new.unit_id, new.landlord_id, new.tenant_id) then return new; end if;
  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) or not exists (
    select 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
      and t.profile_id is not null and t.invite_accepted and t.archived_at is null
  ) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_lease_relationship() from public, anon, authenticated;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id, landlord_id, unit_id
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Check one landlord contract and its parent permission flags together.
create or replace function public.management_permission_flag(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  allowed boolean;
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  select bool_or((
    case flag_name
    when 'can_view_properties' then mlp.can_view_properties
    when 'can_add_properties' then mlp.can_add_properties
    when 'can_edit_properties' then mlp.can_edit_properties
    when 'can_archive_properties' then mlp.can_archive_properties
    when 'can_view_units' then mlp.can_view_units
    when 'can_add_units' then mlp.can_add_units
    when 'can_edit_units' then mlp.can_edit_units
    when 'can_archive_units' then mlp.can_archive_units
    when 'can_mark_units_vacant' then mlp.can_mark_units_vacant
    when 'can_view_tenants' then mlp.can_view_tenants
    when 'can_add_tenants' then mlp.can_add_tenants
    when 'can_edit_tenants' then mlp.can_edit_tenants
    when 'can_archive_tenants' then mlp.can_archive_tenants
    when 'can_view_leases' then mlp.can_view_leases or mlp.can_manage_leases
    when 'can_create_leases' then mlp.can_create_leases or mlp.can_manage_leases
    when 'can_edit_leases' then mlp.can_edit_leases or mlp.can_manage_leases
    when 'can_terminate_leases' then mlp.can_terminate_leases or mlp.can_manage_leases
    when 'can_view_lease_documents' then mlp.can_view_lease_documents or mlp.can_manage_leases
    when 'can_upload_lease_documents' then mlp.can_upload_lease_documents or mlp.can_manage_leases
    when 'can_log_payments' then mlp.can_log_payments
    when 'can_reject_payments' then mlp.can_reject_payments
    when 'can_view_payment_proofs' then mlp.can_view_payment_proofs
    when 'can_manage_maintenance' then mlp.can_manage_maintenance
    when 'can_create_maintenance' then mlp.can_create_maintenance
    when 'can_assign_maintenance' then mlp.can_assign_maintenance
    when 'can_add_resolution_notes' then mlp.can_add_resolution_notes
    when 'can_view_payments' then mlp.can_view_payments
    when 'can_verify_payments' then mlp.can_verify_payments
    when 'can_manage_staff' then mlp.can_manage_staff
    when 'can_view_finance' then mlp.can_view_finance
    when 'can_publish_listings' then mlp.can_publish_listings
    when 'can_manage_leads' then mlp.can_manage_leads
    when 'can_schedule_viewings' then mlp.can_schedule_viewings
    else false
    end
  )
  and (
    profile_role <> 'management_staff'
    or case flag_name
      when 'can_view_properties' then msp.can_view_properties
      when 'can_add_properties' then msp.can_add_properties
      when 'can_edit_properties' then msp.can_edit_properties
      when 'can_archive_properties' then msp.can_archive_properties
      when 'can_view_units' then msp.can_view_units
      when 'can_add_units' then msp.can_add_units
      when 'can_edit_units' then msp.can_edit_units
      when 'can_archive_units' then msp.can_archive_units
      when 'can_mark_units_vacant' then msp.can_mark_units_vacant
      when 'can_view_tenants' then msp.can_view_tenants
      when 'can_add_tenants' then msp.can_add_tenants
      when 'can_edit_tenants' then msp.can_edit_tenants
      when 'can_archive_tenants' then msp.can_archive_tenants
      when 'can_view_leases' then msp.can_view_leases or msp.can_manage_leases
      when 'can_create_leases' then msp.can_create_leases or msp.can_manage_leases
      when 'can_edit_leases' then msp.can_edit_leases or msp.can_manage_leases
      when 'can_terminate_leases' then msp.can_terminate_leases or msp.can_manage_leases
      when 'can_view_lease_documents' then msp.can_view_lease_documents or msp.can_manage_leases
      when 'can_upload_lease_documents' then msp.can_upload_lease_documents or msp.can_manage_leases
      when 'can_log_payments' then msp.can_log_payments
      when 'can_reject_payments' then msp.can_reject_payments
      when 'can_view_payment_proofs' then msp.can_view_payment_proofs
      when 'can_manage_maintenance' then msp.can_manage_maintenance
      when 'can_create_maintenance' then msp.can_create_maintenance
      when 'can_assign_maintenance' then msp.can_assign_maintenance
      when 'can_add_resolution_notes' then msp.can_add_resolution_notes
      when 'can_view_payments' then msp.can_view_payments
      when 'can_verify_payments' then msp.can_verify_payments
      when 'can_manage_staff' then msp.can_manage_staff
      when 'can_view_finance' then msp.can_view_finance
      when 'can_publish_listings' then msp.can_publish_listings
      when 'can_manage_leads' then msp.can_manage_leads
      when 'can_schedule_viewings' then msp.can_schedule_viewings
      else false
    end
  ))
  into allowed
  from public.management_landlord_permissions mlp
  left join public.management_staff_permissions msp
    on msp.management_company_id = mlp.management_company_id
    and msp.staff_profile_id = auth.uid()
    and msp.status = 'approved'
  where mlp.landlord_id = p_landlord_id
    and mlp.management_company_id = public.current_management_company_id()
    and mlp.status = 'approved'
    and (
      profile_role <> 'management_staff'
      or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
    )
  ;

  if not coalesce(allowed, false) then
    return false;
  end if;

  if flag_name in ('can_add_properties', 'can_edit_properties', 'can_archive_properties') then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name = 'can_view_units' then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name in ('can_add_units', 'can_edit_units', 'can_archive_units', 'can_mark_units_vacant') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_add_tenants', 'can_edit_tenants', 'can_archive_tenants') then
    return public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name = 'can_view_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name = 'can_create_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id) and public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name in ('can_edit_leases', 'can_terminate_leases', 'can_view_lease_documents', 'can_upload_lease_documents', 'can_manage_leases') then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_publish_listings', 'can_manage_leads', 'can_schedule_viewings') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  return true;
end;
$$;

create or replace function public.property_unit_permission_allowed(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if profile_role = 'landlord' then
    return auth.uid() = p_landlord_id;
  end if;

  if profile_role = 'staff' then
    return public.current_landlord_id() = p_landlord_id and public.staff_permission_flag(flag_name);
  end if;

  if profile_role in ('management_leader', 'management_staff') then
    return public.management_permission_flag(flag_name, p_landlord_id);
  end if;

  return false;
end;
$$;

revoke all on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) from public, anon;
grant execute on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) to authenticated;

create or replace function public.enforce_property_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.name is distinct from new.name
    or old.address is distinct from new.address
    or old.city is distinct from new.city
  ) and not public.property_unit_permission_allowed('can_edit_properties', old.landlord_id) then
    raise exception 'Missing permission: edit properties.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_properties', old.landlord_id) then
    raise exception 'Missing permission: archive properties.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_lease_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_id is distinct from new.unit_id
    or old.tenant_id is distinct from new.tenant_id
    or old.start_date is distinct from new.start_date
    or old.end_date is distinct from new.end_date
    or old.monthly_rent is distinct from new.monthly_rent
    or old.deposit_amount is distinct from new.deposit_amount
    or old.deposit_paid is distinct from new.deposit_paid
  ) and not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
    raise exception 'Missing permission: edit leases.';
  end if;

  if old.status is distinct from new.status then
    if new.status = 'terminated' then
      if not (
        public.property_unit_permission_allowed('can_terminate_leases', old.landlord_id)
        or public.property_unit_permission_allowed('can_mark_units_vacant', old.landlord_id)
      ) then
        raise exception 'Missing permission: terminate leases.';
      end if;
    elsif not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
      raise exception 'Missing permission: edit leases.';
    end if;
  end if;

  if (
    old.lease_document_url is distinct from new.lease_document_url
    or old.lease_document_path is distinct from new.lease_document_path
    or old.lease_document_name is distinct from new.lease_document_name
    or old.lease_document_size is distinct from new.lease_document_size
    or old.lease_document_uploaded_by is distinct from new.lease_document_uploaded_by
    or old.lease_document_uploaded_at is distinct from new.lease_document_uploaded_at
  ) and not public.property_unit_permission_allowed('can_upload_lease_documents', old.landlord_id) then
    raise exception 'Missing permission: upload lease PDFs.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_tenant_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if current_setting('request.mushavo_tenant_self_write', true) = 'true' then
    return new;
  end if;

  if profile_role in ('super_admin', 'landlord') then
    return new;
  end if;

  if (
    lower(old.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
    and public.tenant_link_allowed(old.id, old.landlord_id, old.email)
  ) then
    if (
      old.profile_id is distinct from new.profile_id
      or old.invite_accepted is distinct from new.invite_accepted
    )
    and old.landlord_id is not distinct from new.landlord_id
    and old.full_name is not distinct from new.full_name
    and old.phone is not distinct from new.phone
    and old.email is not distinct from new.email
    and old.id_number is not distinct from new.id_number
    and old.archived_at is not distinct from new.archived_at
    and old.archived_by is not distinct from new.archived_by then
      return new;
    end if;
  end if;

  if (
    old.full_name is distinct from new.full_name
    or old.phone is distinct from new.phone
    or old.email is distinct from new.email
    or old.id_number is distinct from new.id_number
  ) and not public.property_unit_permission_allowed('can_edit_tenants', old.landlord_id) then
    raise exception 'Missing permission: edit tenants.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_tenants', old.landlord_id) then
    raise exception 'Missing permission: archive tenants.';
  end if;

  if (
    old.landlord_id is distinct from new.landlord_id
    or old.profile_id is distinct from new.profile_id
    or old.invite_token is distinct from new.invite_token
    or old.invite_accepted is distinct from new.invite_accepted
  ) then
    raise exception 'Missing permission: update tenant system fields.';
  end if;

  return new;
end;
$$;

create or replace function public.can_read_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
        or t.profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_manage_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      join public.tenants t on t.id = l.tenant_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
$$;

create or replace function public.can_manage_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
          or (t.profile_id = auth.uid() and ps.status = 'pending')
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
        )
    )
$$;

create or replace function public.can_read_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_manage_maintenance')
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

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
            or public.management_permission_flag('can_manage_maintenance', p.landlord_id)
            or public.management_permission_flag('can_create_maintenance', p.landlord_id)
            or public.management_permission_flag('can_add_resolution_notes', p.landlord_id)
            or public.management_permission_flag('can_edit_units', p.landlord_id)
          )
        )
      )
  )
$$;

create or replace function public.current_user_can_access_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments') or public.staff_permission_flag('can_view_finance'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id) or public.management_permission_flag('can_view_finance', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.current_user_can_manage_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_log_payments') or public.staff_permission_flag('can_verify_payments'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_log_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  select p.landlord_id, pr.country_id
    into property_landlord, property_country
  from public.properties p
  left join public.profiles pr on pr.id = p.landlord_id
  where p.id = p_property_id;

  if property_landlord is null then
    return false;
  end if;

  role_value := public.current_profile_role();

  if public.is_super_admin() then
    return true;
  end if;

  if role_value = 'admin_staff' and public.is_admin_staff_for_country(property_country) then
    return true;
  end if;

  if auth.uid() = property_landlord then
    return true;
  end if;

  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;

  if role_value in ('management_leader', 'management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;

  return false;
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
set search_path = public, extensions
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
    id_number,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    nullif(trim(coalesce(p_id_number, '')), ''),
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
        'phone', coalesce(p_phone, ''),
        'id_number', coalesce(p_id_number, '')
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

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid,
  p_requester_name text,
  p_requester_email text,
  p_purpose text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_record record;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a reference request.';
  end if;

  if nullif(trim(coalesce(p_requester_name, '')), '') is null
    or nullif(trim(coalesce(p_requester_email, '')), '') is null
    or nullif(trim(coalesce(p_purpose, '')), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  select
    l.id,
    l.landlord_id,
    l.tenant_id,
    t.profile_id as tenant_profile_id
  into lease_record
  from public.leases l
  join public.tenants t on t.id = l.tenant_id
  where l.id = p_lease_id
    and l.archived_at is null
    and t.archived_at is null;

  if not found then
    raise exception 'Lease not found.';
  end if;

  if not (
    lease_record.landlord_id = auth.uid()
    or public.is_super_admin()
    or public.admin_staff_can_access_landlord(lease_record.landlord_id)
    or (public.staff_can_access_lease(lease_record.id) and public.staff_permission_flag('can_edit_leases'))
    or (public.management_can_access_lease(lease_record.id) and public.management_permission_flag('can_edit_leases', lease_record.landlord_id))
  ) then
    raise exception 'Missing permission: edit leases.';
  end if;

  insert into public.tenant_reference_requests (
    lease_id,
    landlord_id,
    tenant_id,
    requester_name,
    requester_email,
    purpose,
    consent_status
  )
  values (
    lease_record.id,
    lease_record.landlord_id,
    lease_record.tenant_id,
    trim(p_requester_name),
    lower(trim(p_requester_email)),
    trim(p_purpose),
    'pending'
  )
  returning id into request_id;

  if lease_record.tenant_profile_id is not null then
    insert into public.notifications (
      profile_id,
      landlord_id,
      type,
      title,
      message,
      related_id,
      response_status
    )
    values (
      lease_record.tenant_profile_id,
      lease_record.landlord_id,
      'tenant_reference_request',
      'Tenant reference request',
      'A rental reference request needs your consent before any details are shared.',
      request_id,
      'pending'
    );
  end if;

  return request_id;
end;
$$;

drop policy if exists "properties management read scoped" on public.properties;
create policy "properties management read scoped"
on public.properties for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_properties', properties.landlord_id)
  and public.management_can_access_property(id)
);

drop policy if exists "properties management insert scoped" on public.properties;
create policy "properties management insert scoped"
on public.properties for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_properties', properties.landlord_id)
  and public.landlord_can_add_property(landlord_id)
  and exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = public.current_management_company_id()
      and mlp.landlord_id = properties.landlord_id
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
  )
);

drop policy if exists "properties management edit scoped" on public.properties;
create policy "properties management edit scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is null
);

drop policy if exists "properties management archive scoped" on public.properties;
create policy "properties management archive scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is not null
);

drop policy if exists "units management read scoped" on public.units;
create policy "units management read scoped"
on public.units for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
);

drop policy if exists "units management insert scoped" on public.units;
create policy "units management insert scoped"
on public.units for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
);

drop policy if exists "units management edit scoped" on public.units;
create policy "units management edit scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is null
);

drop policy if exists "units management mark vacant scoped" on public.units;
create policy "units management mark vacant scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and status = 'vacant'
  and archived_at is null
);

drop policy if exists "units management archive scoped" on public.units;
create policy "units management archive scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is not null
);

drop policy if exists "tenants management read scoped" on public.tenants;
create policy "tenants management read scoped"
on public.tenants for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
);

drop policy if exists "tenants management edit scoped" on public.tenants;
create policy "tenants management edit scoped"
on public.tenants for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
);

drop policy if exists "leases management read scoped" on public.leases;
create policy "leases management read scoped"
on public.leases for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_lease(id)
  and (
    public.management_permission_flag('can_view_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_tenants', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_payments', mushavo_private.unit_owner(leases.unit_id))
  )
);

drop policy if exists "leases management insert scoped" on public.leases;
create policy "leases management insert scoped"
on public.leases for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_leases', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management update scoped" on public.leases;
create policy "leases management update scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management mark unit vacant scoped" on public.leases;
create policy "leases management mark unit vacant scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
  and status = 'terminated'
);

drop policy if exists "payment submissions management read scoped" on public.payment_submissions;
create policy "payment submissions management read scoped"
on public.payment_submissions for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payment_submissions.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payment submissions management verify scoped" on public.payment_submissions;
create policy "payment submissions management verify scoped"
on public.payment_submissions for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management read scoped" on public.payments;
create policy "payments management read scoped"
on public.payments for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payments.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management insert scoped" on public.payments;
create policy "payments management insert scoped"
on public.payments for insert to authenticated
with check (
  recorded_by = auth.uid()
  and public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "maintenance management read scoped" on public.maintenance_requests;
create policy "maintenance management read scoped"
on public.maintenance_requests for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management insert scoped" on public.maintenance_requests;
create policy "maintenance management insert scoped"
on public.maintenance_requests for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management update scoped" on public.maintenance_requests;
create policy "maintenance management update scoped"
on public.maintenance_requests for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance quotes management scoped" on public.maintenance_quotes;
create policy "maintenance quotes management scoped"
on public.maintenance_quotes for all to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
);

drop policy if exists "maintenance activity management read scoped" on public.maintenance_activity;
create policy "maintenance activity management read scoped"
on public.maintenance_activity for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and public.management_can_access_unit(mr.unit_id)
      and (
        public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
      )
  )
);

drop policy if exists "maintenance activity insert for scoped request" on public.maintenance_activity;
create policy "maintenance activity insert for scoped request"
on public.maintenance_activity for insert to authenticated
with check (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and (
        mr.landlord_id = auth.uid()
        or mr.submitted_by_profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(mr.unit_id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(mr.unit_id)
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
        )
      )
  )
);

drop policy if exists "tenant applications manage scoped" on public.tenant_applications;
create policy "tenant applications manage scoped"
on public.tenant_applications for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
);

drop policy if exists "tenant documents read scoped" on public.tenant_documents;
create policy "tenant documents read scoped"
on public.tenant_documents for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_view_leases'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_view_leases', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "tenant documents manage scoped" on public.tenant_documents;
create policy "tenant documents manage scoped"
on public.tenant_documents for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "lease lifecycle manage scoped" on public.lease_lifecycle_items;
create policy "lease lifecycle manage scoped"
on public.lease_lifecycle_items for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
);

drop policy if exists "deposit settlements manage scoped" on public.deposit_settlements;
create policy "deposit settlements manage scoped"
on public.deposit_settlements for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
);

drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
create policy "tenant reference requests manage scoped"
on public.tenant_reference_requests for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
);

-- A lookup before tenant consent confirms only whether a request can be sent.
create or replace function public.search_tenant_by_email(p_email text, p_landlord_id uuid)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  address text := lower(trim(coalesce(p_email, '')));
  actor_role public.user_role := public.current_profile_role();
begin
  if address = '' or p_landlord_id is null or not coalesce(
      (actor_role = 'landlord' and auth.uid() = p_landlord_id)
      or (actor_role = 'staff' and public.current_landlord_id() = p_landlord_id and
          (public.staff_permission_flag('can_add_tenants') or public.staff_permission_flag('can_create_leases')
           or public.staff_permission_flag('can_manage_leases')))
      or (actor_role in ('management_leader','management_staff') and
          (public.management_permission_flag('can_add_tenants',p_landlord_id)
            or public.management_permission_flag('can_create_leases',p_landlord_id)
            or public.management_permission_flag('can_manage_leases',p_landlord_id))), false) then
    raise exception 'Select an authorized landlord before searching for a tenant.' using errcode = '42501';
  end if;
  return query select null::uuid, null::text, address, null::text, exists (
    select 1 from public.profiles p where p.role = 'tenant' and p.archived_at is null and lower(p.email) = address);
end;
$$;
create or replace function public.search_tenant_by_email(p_email text)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language sql stable security invoker set search_path = '' as $$
  select * from public.search_tenant_by_email(p_email, public.current_landlord_id())
$$;
revoke all on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) from public, anon;
grant execute on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) to authenticated;

-- Validate the actual outer payment/maintenance row against its lease.
drop policy if exists "payment submissions tenant insert own" on public.payment_submissions;
create policy "payment submissions tenant insert own" on public.payment_submissions for insert to authenticated
with check (status = 'pending' and reviewed_by is null and reviewed_at is null and rejection_reason is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = payment_submissions.lease_id and l.tenant_id = payment_submissions.tenant_id
      and l.status = 'active' and t.profile_id = (select auth.uid())));

drop policy if exists "maintenance tenant insert own" on public.maintenance_requests;
create policy "maintenance tenant insert own" on public.maintenance_requests for insert to authenticated
with check (submitted_by_profile_id = (select auth.uid()) and status = 'open' and assigned_to_staff_id is null
  and completed_by is null and completed_at is null and resolved_at is null
  and final_cost is null and cancelled_at is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = maintenance_requests.lease_id and l.unit_id = maintenance_requests.unit_id
      and l.landlord_id = maintenance_requests.landlord_id and l.status = 'active' and t.profile_id = (select auth.uid())));

-- 20261208170500_account_access_boundary.sql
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

-- 20261208203000_private_listing_photos.sql
-- Keep approved listing photos visible through per-request Storage authorization.
-- Deploy the matching download-based client alongside this change.
begin;

update storage.buckets set public = false where id = 'listing-photos';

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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and mushavo_private.listing_landlord_available(p.landlord_id)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;

-- Public visitors use the projection, which applies the listing's visibility choices.
drop policy if exists "unit listings public published read" on public.unit_listings;
revoke select on public.unit_listings from public, anon;
revoke execute on function public.get_manageable_listing_units() from public, anon;
grant execute on function public.get_manageable_listing_units() to authenticated;

create or replace function public.can_read_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $listing_photo$
declare
  target_unit uuid;
begin
  target_unit := split_part(p_object_name, '/', 2)::uuid;
  return exists (
    select 1
    from public.unit_listings listing
    join public.units unit on unit.id = listing.unit_id
    join public.properties property on property.id = unit.property_id and property.id = listing.property_id
      and property.landlord_id = listing.landlord_id
    where listing.unit_id = target_unit
      and p_object_name = any(listing.photo_paths)
      and listing.archived_at is null
      and unit.archived_at is null
      and property.archived_at is null
      and (
        (listing.status = 'published' and listing.show_photos and mushavo_private.listing_landlord_available(property.landlord_id) and
          (unit.status = 'vacant' or listing.availability_status = 'available_soon'))
        or (auth.uid() is not null and public.crm_can_access_property(property.id, 'can_publish_listings'))
      )
  );
exception when invalid_text_representation then
  return false;
end;
$listing_photo$;
revoke all on function public.can_read_listing_photo(text) from public;
grant execute on function public.can_read_listing_photo(text) to anon, authenticated;

drop policy if exists "listing photos public read" on storage.objects;
drop policy if exists "listing photos read eligible" on storage.objects;
create policy "listing photos read eligible"
on storage.objects for select to anon, authenticated
using (
  bucket_id = 'listing-photos'
  and storage.allow_any_operation(array['object.get_authenticated', 'object.get_authenticated_info', 'object.head_authenticated_info'])
  and public.can_read_listing_photo(name)
);

-- Storage also checks SELECT when removing an upload or cleaning up a failed save.
drop policy if exists "listing photos own file changes" on storage.objects;
create policy "listing photos own file changes"
on storage.objects for select to authenticated
using (
  bucket_id = 'listing-photos'
  and storage.allow_any_operation(array['object.upload', 'object.upload_update', 'object.delete', 'object.delete_many'])
  and public.can_manage_listing_photo(name)
);

notify pgrst, 'reload schema';
commit;

-- 20261208205000_scoped_tenant_archive.sql
begin;

-- The management archive and platform list actions operate on one landlord's
-- relationship. An authenticated tenant account can have several such rows.
create or replace function mushavo_private.change_tenant_archive(
  p_tenant_id uuid, p_archived boolean, p_platform_list boolean
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  actor_role public.user_role;
  target public.tenants%rowtype;
  tenancy record;
  allowed boolean;
  prior_self_write text := current_setting('request.mushavo_tenant_self_write',true);
begin
  if actor is null or p_archived is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;
  actor_role := public.current_profile_role();
  select * into target from public.tenants where id = p_tenant_id for update;
  if not found or target.landlord_id is null then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;

  if p_platform_list then
    allowed := public.is_super_admin() or
      (actor_role = 'admin_staff' and public.admin_staff_can_access_landlord(target.landlord_id));
  elsif p_archived then
    allowed := case
      when actor_role = 'landlord' then target.landlord_id = actor
      when actor_role = 'staff' then public.current_landlord_id() = target.landlord_id
        and public.staff_permission_flag('can_view_tenants') and public.staff_permission_flag('can_archive_tenants')
        and public.staff_can_access_tenant(target.id)
      when actor_role in ('management_leader','management_staff') then
        public.management_permission_flag('can_view_tenants',target.landlord_id)
        and public.management_permission_flag('can_archive_tenants',target.landlord_id)
        and public.management_can_access_tenant(target.id)
      else false end;
  end if;
  if allowed is distinct from true then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;
  if p_archived = (target.archived_at is not null) then return; end if;

  if not p_archived then
    -- A platform administrator can reverse a platform list action. Restore does
    -- not undo a tenant's withdrawal or grant consent for a pending invitation.
    if not target.invite_accepted or target.profile_id is null or not exists (
      select 1 from public.profiles p where p.id = target.archived_by and p.role in ('super_admin','admin_staff')
    ) then
      raise exception 'Ask the landlord to send a fresh tenant invitation.' using errcode = '42501';
    end if;
    perform set_config('request.mushavo_tenant_self_write','true',true);
    update public.tenants set archived_at = null, archived_by = null where id = target.id;
    perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
    return;
  end if;

  -- Taking the relationship lock above serializes with the lease guard below.
  -- Check every active lease before changing any. A relationship can span units.
  for tenancy in select l.id, l.unit_id, l.landlord_id from public.leases l
      where l.tenant_id = target.id and l.status = 'active' order by l.id for update
  loop
    if p_platform_list then
      raise exception 'Close active leases before archiving the relationship from this list.' using errcode = '23514';
    end if;
    if tenancy.landlord_id is distinct from target.landlord_id or
       mushavo_private.unit_owner(tenancy.unit_id) is distinct from target.landlord_id or
       (actor_role = 'staff' and not public.staff_can_access_unit(tenancy.unit_id)) or
       (actor_role in ('management_leader','management_staff') and not public.management_can_access_unit(tenancy.unit_id)) then
      raise exception 'Every active lease must be within your assignment.' using errcode = '42501';
    end if;
    if not (public.property_unit_permission_allowed('can_terminate_leases',target.landlord_id)
            or public.property_unit_permission_allowed('can_mark_units_vacant',target.landlord_id)) then
      raise exception 'Closing active leases requires lease termination or vacancy permission.' using errcode = '42501';
    end if;
  end loop;
  if not p_platform_list then
    -- The lease trigger updates occupancy only if no other active lease remains.
    update public.leases set status = 'terminated'
      where tenant_id = target.id and landlord_id = target.landlord_id and status = 'active';
  end if;
  -- Retain the original profile link as historical evidence. Active-relationship
  -- queries and creation of new leases both exclude the archived row.
  perform set_config('request.mushavo_tenant_self_write','true',true);
  update public.tenants set archived_at = now(), archived_by = actor where id = target.id;
  perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
  update public.invite_tokens it set used = true, expires_at = least(it.expires_at,now())
    where it.role = 'tenant' and it.landlord_id = target.landlord_id and not it.used
      and (it.metadata ->> 'tenant_id' = target.id::text or it.token = target.invite_token);
end;
$$;
revoke all on function mushavo_private.change_tenant_archive(uuid,boolean,boolean) from public, anon, authenticated;

create or replace function public.delete_tenant_account(p_tenant_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,true,false)
$$;
create or replace function public.set_tenant_relationship_archived(p_tenant_id uuid, p_archived boolean)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,p_archived,true)
$$;
revoke all on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) from public, anon, authenticated;
grant execute on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) to authenticated;

-- The browser cannot bypass the scoped transaction by setting archive columns
-- in either a relationship or the tenant's independent global profile.
create or replace function mushavo_private.guard_direct_tenant_archive()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('authenticated','anon') and
     (old.archived_at,old.archived_by) is distinct from (new.archived_at,new.archived_by) then
    if tg_table_name = 'tenants' then
      raise exception 'Use the tenant relationship archive action.' using errcode = '42501';
    elsif old.role = 'tenant' or new.role = 'tenant' then
      raise exception 'A landlord relationship cannot archive the independent tenant account.' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_direct_tenant_archive() from public, anon, authenticated;
drop trigger if exists tenants_guard_direct_archive on public.tenants;
create trigger tenants_guard_direct_archive before update of archived_at,archived_by on public.tenants
for each row execute function mushavo_private.guard_direct_tenant_archive();
drop trigger if exists tenant_profiles_guard_direct_archive on public.profiles;
create trigger tenant_profiles_guard_direct_archive before update of archived_at,archived_by on public.profiles
for each row execute function mushavo_private.guard_direct_tenant_archive();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id,old.landlord_id,old.tenant_id) is not distinct from
                           (new.unit_id,new.landlord_id,new.tenant_id)
    and (new.status <> 'active' or old.status = 'active') then return new; end if;
  perform 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
    and t.profile_id is not null and t.invite_accepted and t.archived_at is null for share;
  if not found or new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id,landlord_id,unit_id,status
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Ending the final permitted lease derives vacancy through its nested trigger.
-- Direct vacancy edits still require the dedicated action permission.
create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not (
    public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id))
    or (
      pg_trigger_depth() > 1
      and public.property_unit_permission_allowed('can_terminate_leases', mushavo_private.unit_owner(old.id))
      and (public.staff_can_access_unit(old.id) or public.management_can_access_unit(old.id))
      and not exists (select 1 from public.leases l where l.unit_id = old.id and l.status = 'active')
    )
  ) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

commit;

-- 20261208211000_signup_markets.sql
-- Controls new self-service profiles only. Existing accounts and token-based invitations keep their paths.
alter table public.countries add column if not exists market_enabled_at timestamptz;

create or replace function public.signup_markets(p_country_id uuid default null)
returns table (id uuid, name text, code text, currency_code text, signup_enabled boolean)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.name, c.code, c.currency_code, coalesce(c.market_enabled_at <= now(), false)
  from public.countries c
  where c.archived_at is null and (p_country_id is null or c.id = p_country_id)
  order by c.name, c.id;
$$;

create or replace function public.signup_market_enabled(p_country_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.signup_markets(p_country_id) c
    where c.id = p_country_id and c.signup_enabled
  );
$$;

revoke all on function public.signup_markets(uuid), public.signup_market_enabled(uuid) from public;
grant execute on function public.signup_markets(uuid), public.signup_market_enabled(uuid) to anon, authenticated;

create or replace function public.register_tenant_account(
  p_full_name text,
  p_phone text,
  p_id_number text,
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  user_id uuid := auth.uid();
  user_email text;
  normalized_email text;
  normalized_name text := trim(coalesce(p_full_name, ''));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  raw_phone text := trim(coalesce(p_phone, ''));
  normalized_id text := lower(trim(coalesce(p_id_number, '')));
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

  if normalized_name = '' or normalized_email = '' or length(normalized_phone) < 6 or normalized_id = '' or p_country_id is null then
    raise exception 'Name, country, email, phone number, and national ID number are required.';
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
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-id:' || normalized_id, 0));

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

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and lower(trim(coalesce(t.id_number, ''))) = normalized_id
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
    id_number,
    country_id,
    invite_accepted
  )
  values (
    null,
    user_id,
    normalized_name,
    raw_phone,
    normalized_email,
    p_id_number,
    p_country_id,
    true
  )
  returning id into tenant_id;

  perform public.clear_completed_tenant_signup_id();
  return tenant_id;
end;
$$;

create or replace function public.register_free_landlord(
  p_full_name text,
  p_phone text default '',
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  user_email text;
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a landlord account.';
  end if;

  select lower(trim(coalesce(u.email, ''))) into user_email from auth.users u where u.id = auth.uid() for update;

  if trim(coalesce(p_full_name, '')) = '' then
    raise exception 'Full name is required.';
  end if;

  if p_country_id is null then
    raise exception 'Country is required.';
  end if;

  -- Serialize disabling this market with accepting a new direct registration.
  perform c.id from public.countries c
  where c.id = p_country_id and c.archived_at is null
    and c.market_enabled_at <= now()
  for share;
  if not found then
    raise exception 'Self-service signup is unavailable in this country.';
  end if;

  if user_email = '' then
    raise exception 'Email could not be read from the signed in user.';
  end if;

  if length(normalized_phone) < 6 then
    raise exception 'Enter a valid phone number.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || user_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));

  if exists (select 1 from public.profiles p where p.id = auth.uid()) then
    raise exception 'This login already has a Mushavo Homes profile.';
  end if;

  if exists (select 1 from public.profiles p where lower(p.email) = user_email and p.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (select 1 from public.tenants t where lower(t.email) = user_email and t.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = user_email
      and it.used = false
      and it.expires_at > now()
  ) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
      and p.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
      and t.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if exists (
    select 1 from public.invite_tokens it
    where not it.used and it.expires_at > now()
      and regexp_replace(coalesce(it.metadata ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'An account could not be registered with those details.';
  end if;

  insert into public.profiles (
    id,
    landlord_id,
    full_name,
    phone,
    email,
    role,
    country_id,
    email_verified,
    verified_at
  )
  values (
    auth.uid(),
    null,
    trim(p_full_name),
    coalesce(trim(p_phone), ''),
    user_email,
    'landlord',
    p_country_id,
    true,
    now()
  );

  update public.landlord_subscriptions
  set
    subscription_plan = 'free',
    property_limit = 1,
    unit_limit = 1,
    personal_staff_limit = 0,
    partner_connection_limit = 1,
    status = 'active',
    expires_at = '2099-12-31 23:59:59+00',
    country_id = p_country_id,
    notes = 'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.',
    updated_at = now()
  where landlord_id = auth.uid();

  if not found then
    insert into public.landlord_subscriptions (
      landlord_id,
      subscription_plan,
      property_limit,
      unit_limit,
      personal_staff_limit,
      partner_connection_limit,
      status,
      expires_at,
      country_id,
      notes
    )
    values (
      auth.uid(),
      'free',
      1,
      1,
      0,
      1,
      'active',
      '2099-12-31 23:59:59+00',
      p_country_id,
      'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.'
    );
  end if;

  return auth.uid();
end;
$$;

revoke all on function public.register_tenant_account(text,text,text,uuid),
  public.register_free_landlord(text,text,uuid) from public, anon;
grant execute on function public.register_tenant_account(text,text,text,uuid),
  public.register_free_landlord(text,text,uuid) to authenticated;

-- Monthly billing rollout: 20261211110000_cancellation_receipts.sql
-- An intake receipt records a customer's instruction for verification by support.
-- It never changes entitlements, creates a credit, or initiates a refund.
alter table public.enquiries add column if not exists cancellation_choice text;
alter table public.enquiries drop constraint if exists enquiries_cancellation_choice_check;
alter table public.enquiries add constraint enquiries_cancellation_choice_check check (
  cancellation_choice is null or
  (source = 'account_request' and enquiry_type = 'cancellation' and cancellation_choice in ('immediate', 'period_end'))
);

create table if not exists mushavo_private.cancellation_receipt_keys (
  request_key uuid primary key,
  enquiry_id uuid not null unique references public.enquiries(id) on delete cascade
);
alter table mushavo_private.cancellation_receipt_keys enable row level security;
revoke all on mushavo_private.cancellation_receipt_keys from public, anon, authenticated;

-- Once a receipt has been issued its date, identity and instruction cannot be
-- retroactively changed by a routine inbox update. Staff can still triage it.
create or replace function mushavo_private.keep_cancellation_receipt()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.cancellation_choice is not null and
    row(new.id, new.created_at, new.email, new.source, new.enquiry_type, new.cancellation_choice,
        new.full_name, new.country_name, new.message) is distinct from
    row(old.id, old.created_at, old.email, old.source, old.enquiry_type, old.cancellation_choice,
        old.full_name, old.country_name, old.message) then
    raise exception 'The original cancellation request must be preserved.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.keep_cancellation_receipt() from public, anon, authenticated;
drop trigger if exists keep_cancellation_receipt on public.enquiries;
create trigger keep_cancellation_receipt before update on public.enquiries
  for each row execute function mushavo_private.keep_cancellation_receipt();

create or replace function public.submit_cancellation_request(
  p_request_key uuid, p_choice text, p_email text, p_name text default '',
  p_country text default '', p_message text default ''
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  email_address text := lower(btrim(coalesce(p_email, '')));
  contact_name text := coalesce(nullif(btrim(p_name), ''), 'Not provided');
  contact_country text := coalesce(nullif(btrim(p_country), ''), 'Not provided');
  details text := coalesce(nullif(btrim(p_message), ''), 'Review requested.');
  enquiry public.enquiries%rowtype;
begin
  if p_request_key is null or p_choice is null or p_choice not in ('immediate','period_end')
    or length(email_address) > 254 or email_address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or length(contact_name) > 200 or length(contact_country) > 150 or length(details) > 4000 then
    raise invalid_parameter_value using message = 'Check the cancellation choice, email and message.';
  end if;

  -- Serialize a double submit or a retry after a lost network response. A new
  -- key can never be used to discover someone else's submission by their email.
  perform pg_advisory_xact_lock(hashtextextended('cancellation-receipt|' || p_request_key::text, 0));
  select e.* into enquiry from mushavo_private.cancellation_receipt_keys k
    join public.enquiries e on e.id = k.enquiry_id where k.request_key = p_request_key;
  if found then
    if row(enquiry.email, enquiry.cancellation_choice, enquiry.full_name, enquiry.country_name, enquiry.message)
      is distinct from row(email_address, p_choice, contact_name, contact_country, details) then
      raise sqlstate 'PT409' using message = 'Review the changed request and submit it using a fresh request key.';
    end if;
  else
    insert into public.enquiries(enquiry_type, email, full_name, country_name, message, source, cancellation_choice)
      values ('cancellation', email_address, contact_name, contact_country, details, 'account_request', p_choice)
      returning * into enquiry;
    insert into mushavo_private.cancellation_receipt_keys(request_key, enquiry_id) values(p_request_key, enquiry.id);
  end if;
  return jsonb_build_object('reference', enquiry.id, 'received_at', enquiry.created_at, 'choice', enquiry.cancellation_choice);
end;
$$;
revoke all on function public.submit_cancellation_request(uuid,text,text,text,text,text) from public, anon, authenticated;
grant execute on function public.submit_cancellation_request(uuid,text,text,text,text,text) to anon, authenticated;

-- Account and cancellation requests remain available during suspended access.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/submit_cancellation_request','/rpc/delete_push_subscription') then return; end if;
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

-- Monthly billing rollout: 20261211120000_manual_monthly_billing.sql
-- Manual Zimbabwe monthly platform fees. Receipting, entitlement and refund obligations
-- commit together. No routine moves money. Rental receipts and deposits are separate.
begin;

create table if not exists mushavo_private.billing_agreements (
  id uuid primary key,
  account_id uuid not null references public.profiles(id),
  accepted_at timestamptz not null,
  cancelled_at timestamptz,
  cancellation_mode text check (cancellation_mode in ('immediate','period_end')),
  effective_end date,
  cancellation_request uuid unique references public.enquiries(id),
  verified_by uuid references public.profiles(id)
);
create unique index if not exists billing_one_open_agreement
  on mushavo_private.billing_agreements(account_id) where cancelled_at is null;

create table if not exists mushavo_private.billing_quotes (
  id uuid primary key,
  account_id uuid not null references public.profiles(id),
  agreement_id uuid references mushavo_private.billing_agreements(id),
  kind text not null check (kind in ('new','invoice')),
  period_no integer not null check (period_no >= 0),
  plan text not null, plan_id uuid not null, plan_data jsonb not null,
  country_id uuid not null references public.countries(id), payer_type text not null,
  company_id uuid, currency text not null, recurring_amount numeric(12,2) not null check (recurring_amount>0),
  setup_milestones jsonb not null, completed_milestones jsonb not null default '[]',
  offer jsonb not null, terms_version text not null, period_start date not null, period_end date not null,
  issued_at timestamptz not null default now(), issued_by uuid not null references public.profiles(id),
  accepted_at timestamptz, accepted_by uuid references public.profiles(id), declined_at timestamptz, decline_reason text,
  paid_at timestamptz, check (period_end >= period_start)
);
create unique index if not exists billing_one_period on mushavo_private.billing_quotes(agreement_id,period_no)
  where agreement_id is not null and declined_at is null;
create index if not exists billing_quotes_account on mushavo_private.billing_quotes(account_id,issued_at);

-- Link actual platform receipts to offers, with independent transaction references for real duplicate transfers.
create table if not exists mushavo_private.billing_payments (
  id uuid primary key references public.platform_payments(id),
  quote_id uuid not null references mushavo_private.billing_quotes(id),
  request_id uuid not null unique,
  reference text not null, amount numeric(12,2) not null check (amount>0), currency text not null,
  verified_at timestamptz not null default now(), verified_by uuid not null references public.profiles(id),
  duplicate_of uuid references mushavo_private.billing_payments(id)
);
create unique index if not exists billing_verified_transfer_reference on mushavo_private.billing_payments(lower(reference));
create unique index if not exists billing_single_quote_payment on mushavo_private.billing_payments(quote_id) where duplicate_of is null;
create table if not exists mushavo_private.billing_refunds (
  id uuid primary key default gen_random_uuid(), payment_id uuid not null unique references mushavo_private.billing_payments(id),
  amount numeric(12,2) not null check (amount>0), currency text not null, reason text not null, due_on date not null,
  returned_at timestamptz, returned_by uuid references public.profiles(id), reference text
);
create unique index if not exists billing_return_reference on mushavo_private.billing_refunds(lower(reference)) where reference is not null;

alter table mushavo_private.billing_agreements enable row level security;
alter table mushavo_private.billing_quotes enable row level security;
alter table mushavo_private.billing_payments enable row level security;
alter table mushavo_private.billing_refunds enable row level security;
revoke all on mushavo_private.billing_agreements,mushavo_private.billing_quotes,
  mushavo_private.billing_payments,mushavo_private.billing_refunds from public,anon,authenticated;

-- Lock order is always account, then related billing records. All writes use this lock,
-- including simultaneous cancellation, duplicate receipt, setup completion and repeat clicks.
create or replace function mushavo_private.billing_lock(p_account_id uuid)
returns void language sql volatile set search_path='' as $$
  select pg_advisory_xact_lock(hashtextextended('mushavo-billing:' || p_account_id::text, 0));
$$;

create or replace function mushavo_private.billing_context(p_account_id uuid)
returns table(country_id uuid,company_id uuid,account_type text,payer_type text)
language sql stable security definer set search_path='' as $$
  select c.id, m.id,
    case p.role when 'landlord' then 'landlord' when 'staff' then 'ipm' else 'pmc' end,
    case p.role when 'landlord' then 'landlord' when 'staff' then 'staff' else 'management' end
  from public.profiles p left join public.management_companies m on p.role='management_leader' and m.leader_profile_id=p.id
  join public.countries c on c.id=case when p.role='management_leader' then m.country_id else p.country_id end
  where p.id=p_account_id and p.archived_at is null and c.archived_at is null and upper(c.code)='ZW' and
    (p.role='landlord' or (p.role='staff' and p.staff_type='freelancer') or
       (p.role='management_leader' and m.archived_at is null and m.id is not null));
$$;

create or replace function public.billing_issue_quote(
  p_account_id uuid,p_plan text,p_currency text,p_recurring_amount numeric,p_setup_milestones jsonb,
  p_terms_version text,p_request_id uuid,p_offer jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  ctx record; tier public.pricing_plans; q mushavo_private.billing_quotes; item jsonb; k text; start_day date;
  today date := (now() at time zone 'UTC')::date; setup_total numeric := 0;
begin
  perform mushavo_private.require_active_super_admin();
  if p_request_id is null or p_account_id is null then raise exception 'Choose a payer and request ID.'; end if;
  -- Save the reviewed version at the server. The caller supplies commercial specifics.
  p_offer := jsonb_set(p_offer,'{terms_text}',jsonb_build_array(
    'The agreement continues month to month. Each invoice is paid manually in advance. The agreed recurring price continues unless you accept new terms. We give advance notice of proposed changes.',
    'Cancel immediately or at the end of the paid period without a cancellation fee. The date we receive your instruction sets the effective date for an immediate stop.',
    'For either choice, a request received through the 14th UTC calendar day after acceptance of a new paid agreement receives a full refund, including setup. A regular invoice does not restart this window.',
    'After the guarantee, immediate cancellation refunds recurring fees actually paid, including recurring add-ons, for full unused UTC days after receipt. Unstarted setup is fully refundable. Only separately agreed, completed setup milestones are payable.',
    'Duplicate payments are refunded in full. We refund the verified payer in the original currency within 14 calendar days of receiving cancellation or identifying a duplicate, or sooner where required. These terms cover Mushavo platform fees. Stronger statutory rights apply.'));
  perform mushavo_private.billing_lock(p_account_id);
  select * into q from mushavo_private.billing_quotes where id=p_request_id;
  if found then
    if q.kind='new' and q.account_id=p_account_id and q.plan=p_plan and q.currency=p_currency
      and q.recurring_amount=p_recurring_amount and q.setup_milestones=p_setup_milestones
      and q.offer=p_offer and q.terms_version=p_terms_version then return q.id; end if;
    raise exception 'This request ID was already used for a different offer.';
  end if;
  select * into ctx from mushavo_private.billing_context(p_account_id);
  if not found then raise exception 'New paid offers require an eligible Zimbabwe payer.'; end if;
  select * into tier from public.pricing_plans t where t.public_active and upper(t.country_code)='ZW'
    and t.account_type=ctx.account_type and t.plan_key=p_plan and t.plan_key<>'free' and t.monthly_amount>0;
  if not found or p_currency is distinct from tier.currency_code then raise exception 'Select a published Zimbabwe monthly plan and its quoted currency.'; end if;
  if p_recurring_amount is null or p_recurring_amount::text in ('NaN','Infinity','-Infinity') or
    p_recurring_amount<=0 or p_recurring_amount>=10000000000 or p_recurring_amount<>round(p_recurring_amount,2) or
    p_terms_version is distinct from 'ZW-monthly-2026-12-11' then raise exception 'Enter a valid recurring total and terms version.'; end if;
  if jsonb_typeof(p_offer) is distinct from 'object' or length(p_offer::text)>24000 then raise exception 'Complete the written offer.'; end if;
  foreach k in array array['seller_name','seller_address','seller_email','service_description','payment_instructions','tax_summary','start_date'] loop
    if jsonb_typeof(p_offer->k) is distinct from 'string' or nullif(trim(p_offer->>k),'') is null then
      raise exception 'Missing written offer field: %',k; end if;
  end loop;
  if (p_offer->>'seller_email') !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' or
    (p_offer->>'start_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Check the seller contact and dated offer.'; end if;
  start_day := (p_offer->>'start_date')::date;
  if start_day < today then raise exception 'A new offer cannot start in the past.'; end if;
  if jsonb_typeof(p_setup_milestones) is distinct from 'array' then raise exception 'Itemise the one-off setup work.'; end if;
  if jsonb_array_length(p_setup_milestones)>50 then raise exception 'At most 50 milestones are allowed.'; end if;
  for item in select value from jsonb_array_elements(p_setup_milestones) loop
    if jsonb_typeof(item->'label') is distinct from 'string' or nullif(trim(item->>'label'),'') is null or length(item->>'label')>300
      or jsonb_typeof(item->'amount') is distinct from 'number' then raise exception 'Each setup milestone needs a description and amount.'; end if;
    if (item->>'amount')::numeric<=0 or (item->>'amount')::numeric<>round((item->>'amount')::numeric,2) then raise exception 'Check setup amounts.'; end if;
    setup_total := setup_total+(item->>'amount')::numeric;
  end loop;
  if setup_total+p_recurring_amount>=10000000000 then raise exception 'The quoted total exceeds the supported amount.'; end if;
  if exists (select from mushavo_private.billing_agreements where account_id=p_account_id and cancelled_at is null)
    or exists (select from mushavo_private.billing_quotes where account_id=p_account_id and kind='new'
      and accepted_at is null and declined_at is null and period_end>=today) then raise exception 'Resolve the current agreement or open offer first.'; end if;
  insert into mushavo_private.billing_quotes(id,account_id,kind,period_no,plan,plan_id,plan_data,country_id,payer_type,company_id,
    currency,recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
  values(p_request_id,p_account_id,'new',0,p_plan,tier.id,to_jsonb(tier),ctx.country_id,ctx.payer_type,ctx.company_id,
    p_currency,p_recurring_amount,p_setup_milestones,p_offer,p_terms_version,start_day,(start_day+interval '1 month')::date-1,auth.uid());
  return p_request_id;
end;
$$;

create or replace function public.billing_accept_quote(p_quote_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes; actor uuid := auth.uid();
begin
  if actor is null then raise insufficient_privilege; end if;
  perform mushavo_private.billing_lock(actor);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id and account_id=actor;
  if not found then raise insufficient_privilege using message='Only the quoted payer can accept.'; end if;
  if q.accepted_at is not null then return q.id; end if;
  if q.declined_at is not null or q.period_end<(now() at time zone 'UTC')::date
    or not exists (select from mushavo_private.billing_context(actor) x where x.country_id=q.country_id
      and x.company_id is not distinct from q.company_id and x.payer_type=q.payer_type) then raise exception 'This offer is no longer available.'; end if;
  if q.kind='new' then
    insert into mushavo_private.billing_agreements(id,account_id,accepted_at) values(q.id,actor,now());
    q.agreement_id := q.id;
  elsif not exists (select from mushavo_private.billing_agreements where id=q.agreement_id and cancelled_at is null) then raise exception 'Agreement closed.'; end if;
  update mushavo_private.billing_quotes set accepted_at=now(),accepted_by=actor,agreement_id=q.agreement_id where id=q.id;
  return q.id;
end;
$$;

create or replace function public.billing_decline_quote(p_quote_id uuid,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes;
begin
  perform mushavo_private.billing_lock(auth.uid());
  select * into q from mushavo_private.billing_quotes where id=p_quote_id and account_id=auth.uid();
  if not found then raise insufficient_privilege; end if;
  if q.accepted_at is not null then raise exception 'Use the cancellation route for an accepted offer.'; end if;
  if q.declined_at is null then
    update mushavo_private.billing_quotes set declined_at=now(),decline_reason=left(coalesce(p_reason,''),2000) where id=q.id;
  end if;
  return q.id;
end;
$$;

create or replace function public.billing_issue_invoice(p_agreement_id uuid,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; q mushavo_private.billing_quotes; first_q mushavo_private.billing_quotes;
  next_no integer; start_day date; end_day date;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found or p_request_id is null then raise exception 'Select the agreement and request ID.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  select * into q from mushavo_private.billing_quotes where id=p_request_id;
  if found then
    if q.kind='invoice' and q.agreement_id=a.id then return q.id; end if;
    raise exception 'Request ID already used.';
  end if;
  if a.cancelled_at is not null or not exists (select from mushavo_private.billing_context(a.account_id))
    then raise exception 'Agreement is unavailable for recurring invoices.'; end if;
  select * into first_q from mushavo_private.billing_quotes where id=a.id;
  select * into q from mushavo_private.billing_quotes where agreement_id=a.id and declined_at is null order by period_no desc limit 1;
  if q.paid_at is null and q.period_end>=(now() at time zone 'UTC')::date then
    raise exception 'An unpaid invoice is already open.'; end if;
  next_no := q.period_no+1;
  start_day := (first_q.period_start+make_interval(months=>next_no))::date;
  end_day := (first_q.period_start+make_interval(months=>next_no+1))::date-1;
  -- Missed months create no charge. Resume at the current anchored month at the
  -- originally accepted price, with an explicit new invoice/payment instruction.
  if end_day<(now() at time zone 'UTC')::date then
    next_no := (extract(year from age((now() at time zone 'UTC')::date,first_q.period_start))::int*12)
               + extract(month from age((now() at time zone 'UTC')::date,first_q.period_start))::int;
    if (first_q.period_start+make_interval(months=>next_no+1))::date <= (now() at time zone 'UTC')::date then
      next_no:=next_no+1; end if;
    start_day := (first_q.period_start+make_interval(months=>next_no))::date;
    end_day := (first_q.period_start+make_interval(months=>next_no+1))::date-1;
  end if;
  insert into mushavo_private.billing_quotes(id,account_id,agreement_id,kind,period_no,plan,plan_id,plan_data,country_id,payer_type,company_id,currency,
    recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
  values(p_request_id,a.account_id,a.id,'invoice',next_no,first_q.plan,first_q.plan_id,first_q.plan_data,first_q.country_id,first_q.payer_type,first_q.company_id,
    first_q.currency,first_q.recurring_amount,'[]',jsonb_set(first_q.offer,'{start_date}',to_jsonb(start_day::text)),first_q.terms_version,start_day,end_day,auth.uid());
  return p_request_id;
end;
$$;
-- A private receipt for the entitlement last written by monthly billing. Existing
-- independent subscriptions and subsequent manual grants retain ownership.
create table if not exists mushavo_private.billing_entitlement_owners (
  account_id uuid primary key references public.profiles(id) on delete cascade,
  agreement_id uuid not null,
  plan_id uuid not null,
  paid_through date not null,
  grant_fields jsonb not null
);
alter table mushavo_private.billing_entitlement_owners enable row level security;
revoke all on mushavo_private.billing_entitlement_owners from public, anon, authenticated;

create or replace function mushavo_private.billing_apply_entitlement(
  p_account_id uuid, p_plan_id uuid, p_plan_data jsonb,
  p_start date, p_end date, p_cancel_now boolean, p_agreement_id uuid
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  owner_row mushavo_private.billing_entitlement_owners%rowtype;
  account public.profiles%rowtype;
  plan public.pricing_plans%rowtype;
  landlord_plan public.landlord_subscriptions%rowtype;
  company public.management_companies%rowtype;
  kind text;
  today_utc date := (now() at time zone 'UTC')::date;
  through_date date;
  existing_expiry date;
  existing_status text;
  current_fields jsonb;
  grant_limits jsonb;
  previous_limits jsonb;
  entitlement_row_id uuid;
  account_country uuid;
begin
  if p_cancel_now is null or p_agreement_id is null or p_plan_id is null then
    raise exception 'Missing billing agreement or plan.';
  end if;
  select * into account from public.profiles where id = p_account_id for update;
  if not found then raise exception 'Billing account missing.'; end if;
  select * into owner_row from mushavo_private.billing_entitlement_owners where account_id = account.id for update;
  if p_cancel_now and (owner_row.agreement_id is distinct from p_agreement_id or owner_row.plan_id is distinct from p_plan_id) then
    return;
  end if;
  select * into plan from jsonb_populate_record(null::public.pricing_plans, p_plan_data);
  kind := case when account.role = 'landlord' then 'landlord'
               when account.role = 'staff' and account.staff_type = 'freelancer' then 'ipm'
               when account.role = 'management_leader' then 'pmc' end;
  if kind is null or kind is distinct from plan.account_type or plan.id is distinct from p_plan_id then
    if p_cancel_now then return; end if;
    raise exception 'Paid plan and account type do not match.';
  end if;

  account_country := account.country_id;
  case kind
    when 'landlord' then
      select * into landlord_plan from public.landlord_subscriptions where landlord_id = account.id
        order by coalesce(updated_at,created_at,expires_at) desc, created_at desc, id desc limit 1 for update;
      existing_expiry := (landlord_plan.expires_at at time zone 'UTC')::date;
      existing_status := landlord_plan.status::text;
      entitlement_row_id := landlord_plan.id;
      previous_limits := jsonb_build_array(landlord_plan.subscription_plan, landlord_plan.property_limit,
        landlord_plan.unit_limit, landlord_plan.personal_staff_limit, landlord_plan.partner_connection_limit);
      grant_limits := jsonb_build_array(plan.plan_key, plan.property_limit, plan.unit_limit, plan.personal_staff_limit, plan.partner_connection_limit);
    when 'ipm' then
      existing_expiry := account.staff_subscription_expires_at;
      existing_status := account.staff_subscription_status;
      entitlement_row_id := account.id;
      previous_limits := jsonb_build_array(account.staff_max_landlords,account.staff_max_properties_per_landlord);
      grant_limits := jsonb_build_array(plan.landlord_limit,plan.properties_per_landlord_limit);
    when 'pmc' then
      select * into company from public.management_companies where leader_profile_id = account.id for update;
      if not found then
        if p_cancel_now then return; end if;
        raise exception 'The billing account has no management company.';
      end if;
      account_country := company.country_id;
      existing_expiry := company.subscription_expires_at;
      existing_status := company.subscription_status;
      entitlement_row_id := company.id;
      previous_limits := jsonb_build_array(company.max_landlords, company.max_properties, company.max_staff);
      grant_limits := jsonb_build_array(plan.landlord_limit,plan.property_limit,plan.staff_limit);
  end case;

  current_fields := jsonb_build_array(entitlement_row_id,previous_limits,existing_expiry);
  if owner_row.account_id is not null and
     (owner_row.grant_fields <> current_fields or existing_status not in ('active','suspended')) then
    -- Someone independently changed limits, the grant row or its expiry. Do
    -- not shorten that access. A new receipt must reconcile it first.
    if p_cancel_now then return; end if;
    raise exception 'Billing entitlement was changed independently. Reconcile before recording payment.';
  end if;

  if p_cancel_now then
    through_date := least(existing_expiry,today_utc - 1);
    if through_date is distinct from existing_expiry then
      case kind
        when 'landlord' then
          update public.landlord_subscriptions
          set expires_at=((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond'
          where id=entitlement_row_id;
        when 'ipm' then
          update public.profiles set staff_subscription_expires_at=through_date where id=account.id;
        when 'pmc' then
          update public.management_companies set subscription_expires_at=through_date where id=company.id;
      end case;
      update mushavo_private.billing_entitlement_owners
      set paid_through=through_date,grant_fields=jsonb_build_array(entitlement_row_id,previous_limits,through_date)
      where account_id=account.id;
    end if;
    return;
  else
    if p_start is null or p_end is null or p_start > p_end or p_end < today_utc then
      raise exception 'The payment period must be current or continuous with current access.';
    end if;
    if plan.country_code is distinct from 'ZW' or account_country is null
      or not exists (select 1 from public.countries where id=account_country and code='ZW') then
      raise exception 'Monthly billing is available in Zimbabwe only.';
    end if;
    if plan.plan_key is null or plan.plan_key = 'free' or grant_limits @> '[null]'::jsonb then
      raise exception 'A paid plan with complete capacity limits is required.';
    end if;
    if owner_row.agreement_id is not null and owner_row.agreement_id <> p_agreement_id and owner_row.paid_through >= today_utc then
      raise exception 'A different paid agreement still owns this entitlement.';
    end if;
    if owner_row.agreement_id = p_agreement_id and owner_row.plan_id <> p_plan_id then
      raise exception 'The existing agreement uses a different plan.';
    end if;
    if p_start > today_utc and (owner_row.agreement_id is distinct from p_agreement_id
       or owner_row.paid_through < today_utc or p_start > owner_row.paid_through + 1 or previous_limits <> grant_limits) then
      raise exception 'A new entitlement cannot activate before its start.';
    end if;
    if owner_row.account_id is null and entitlement_row_id is not null and (
       (coalesce(existing_expiry,'infinity'::date) >= today_utc and (
          existing_status = 'suspended'
          or (existing_status = 'active' and (kind <> 'landlord' or landlord_plan.subscription_plan <> 'free'))
       ))
       or (existing_status = 'trial' and existing_expiry > p_end)
       or (kind='landlord' and landlord_plan.subscription_plan='free' and existing_status='active'
         and (landlord_plan.property_limit > plan.property_limit or landlord_plan.unit_limit > plan.unit_limit
              or landlord_plan.personal_staff_limit > plan.personal_staff_limit
              or landlord_plan.partner_connection_limit > plan.partner_connection_limit))
    ) then
      raise exception 'Independent subscription already grants access. Reconcile its term and limits before recording payment.';
    end if;
    through_date := case when owner_row.agreement_id = p_agreement_id then greatest(owner_row.paid_through,p_end) else p_end end;
  end if;

  case kind
    when 'landlord' then
      if landlord_plan.id is null then
        insert into public.landlord_subscriptions(landlord_id,country_id,subscription_plan,property_limit,
          unit_limit,personal_staff_limit,partner_connection_limit,status,expires_at)
        values (account.id,account_country,plan.plan_key,plan.property_limit,plan.unit_limit,plan.personal_staff_limit,
          plan.partner_connection_limit,'active',((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond')
        returning id into entitlement_row_id;
      else
        update public.landlord_subscriptions
        set subscription_plan=plan.plan_key, property_limit=plan.property_limit, unit_limit=plan.unit_limit,
          personal_staff_limit=plan.personal_staff_limit, partner_connection_limit=plan.partner_connection_limit,
          status=case when status='suspended' then status else 'active'::public.subscription_status end,
          expires_at=((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond'
        where id=landlord_plan.id;
      end if;
    when 'ipm' then
      update public.profiles set staff_max_landlords=plan.landlord_limit,
        staff_max_properties_per_landlord=plan.properties_per_landlord_limit,
        staff_subscription_status=case when staff_subscription_status='suspended' then 'suspended' else 'active' end,
        staff_subscription_expires_at=through_date where id=account.id;
    when 'pmc' then
      update public.management_companies set max_landlords=plan.landlord_limit,max_properties=plan.property_limit,
        max_staff=plan.staff_limit,
        subscription_status=case when subscription_status='suspended' then 'suspended' else 'active' end,
        subscription_expires_at=through_date where id=company.id;
  end case;
  insert into mushavo_private.billing_entitlement_owners(account_id,agreement_id,plan_id,paid_through,grant_fields)
  values (account.id,p_agreement_id,p_plan_id,through_date,jsonb_build_array(entitlement_row_id,grant_limits,through_date))
  on conflict (account_id) do update set agreement_id=excluded.agreement_id, plan_id=excluded.plan_id,
    paid_through=excluded.paid_through, grant_fields=excluded.grant_fields;
end;
$$;
revoke all on function mushavo_private.billing_apply_entitlement(uuid,uuid,jsonb,date,date,boolean,uuid)
  from public, anon, authenticated;

alter table mushavo_private.billing_quotes add column if not exists milestone_times jsonb not null default '{}';

-- A cleared future invoice is refundable immediately. Its account capacity starts
-- on its quoted UTC date, including when only delegated staff return to the app.
create table if not exists mushavo_private.billing_scheduled_access (
  quote_id uuid primary key references mushavo_private.billing_quotes(id),
  account_id uuid not null references public.profiles(id),
  start_day date not null,
  finished_at timestamptz,
  last_review_at timestamptz
);
create index if not exists billing_due_access on mushavo_private.billing_scheduled_access(account_id,start_day)
  where finished_at is null;
alter table mushavo_private.billing_scheduled_access enable row level security;
revoke all on mushavo_private.billing_scheduled_access from public,anon,authenticated;

create or replace function mushavo_private.billing_credit_entitlement(q mushavo_private.billing_quotes)
returns void language plpgsql set search_path='' as $$
declare
  today date := (now() at time zone 'UTC')::date;
  legacy_overlap boolean;
begin
  if q.period_start <= today then
    perform mushavo_private.billing_apply_entitlement(q.account_id,q.plan_id,q.plan_data,q.period_start,q.period_end,false,q.agreement_id);
    return;
  end if;
  -- Do not take payment against an independently funded overlapping subscription.
  -- Acquisition and expiry are checked again against the actual account on its start date.
  select exists(select from public.landlord_subscriptions l where l.landlord_id=q.account_id and l.status in ('active','suspended')
      and l.subscription_plan <> 'free' and (l.expires_at at time zone 'UTC')::date >= q.period_start)
    or exists(select from public.profiles p where p.id=q.account_id and p.role='staff' and p.staff_type='freelancer'
        and p.staff_subscription_status in ('active','suspended') and coalesce(p.staff_subscription_expires_at,'infinity'::date)>=q.period_start)
    or exists(select from public.management_companies c where c.leader_profile_id=q.account_id and c.subscription_status in ('active','suspended')
        and coalesce(c.subscription_expires_at,'infinity'::date)>=q.period_start) into legacy_overlap;
  if legacy_overlap and not exists (select from mushavo_private.billing_entitlement_owners o
        where o.account_id=q.account_id and o.agreement_id=q.agreement_id and o.plan_id=q.plan_id) then
    raise exception 'An independent paid entitlement overlaps the quoted start.';
  end if;
  insert into mushavo_private.billing_scheduled_access(quote_id,account_id,start_day)
    values(q.id,q.account_id,q.period_start) on conflict(quote_id) do nothing;
end;
$$;

create or replace function mushavo_private.billing_activate_due_account(p_account uuid,p_retry_review boolean)
returns integer language plpgsql set search_path='' as $$
declare
  today date := (now() at time zone 'UTC')::date;
  due record; through_day date; activated integer := 0;
begin
  if p_account is null or not exists (select from mushavo_private.billing_scheduled_access
       where account_id=p_account and start_day<=today and finished_at is null and (last_review_at is null or p_retry_review)) then return 0; end if;
  perform mushavo_private.billing_lock(p_account);
  for due in select q.*, a.cancelled_at,a.cancellation_mode,a.effective_end
    from mushavo_private.billing_scheduled_access x join mushavo_private.billing_quotes q on q.id=x.quote_id
    join mushavo_private.billing_agreements a on a.id=q.agreement_id and a.account_id=q.account_id
    where x.account_id=p_account and x.start_day<=today and x.finished_at is null and q.paid_at is not null
      and (x.last_review_at is null or p_retry_review)
    order by x.start_day,q.period_no,q.id
  loop
    through_day := least(due.period_end,due.effective_end);
    if through_day >= today and (due.cancelled_at is null or due.cancellation_mode='period_end') then
      begin
        perform mushavo_private.billing_apply_entitlement(due.account_id,due.plan_id,due.plan_data,
          due.period_start,through_day,false,due.agreement_id);
      exception when raise_exception then
        -- A concurrent legacy entitlement, changed legal payer, or manual capacity
        -- has priority. An administrator can review and retry without changing the receipt.
        update mushavo_private.billing_scheduled_access set last_review_at=now() where quote_id=due.id;
        continue;
      end;
      activated := activated + 1;
    end if;
    update mushavo_private.billing_scheduled_access set finished_at=now(),last_review_at=null where quote_id=due.id;
  end loop;
  return activated;
end;
$$;

-- Explicit write RPC, called before the stable access-state read. It can only
-- realize a verified, dated grant; members cannot choose a payer or modify a plan.
create or replace function public.billing_activate_due_access()
returns void language plpgsql security definer set search_path='' as $$
declare actor public.profiles; parent uuid;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select * into actor from public.profiles where id=auth.uid() and archived_at is null;
  if not found then return; end if;
  if actor.role in ('landlord','management_leader') or (actor.role='staff' and actor.staff_type='freelancer') then
    perform mushavo_private.billing_activate_due_account(actor.id,false);
  elsif actor.role='staff' then
    select (array_agg(sp.landlord_id))[1] into parent from public.staff_permissions sp
      where sp.staff_profile_id=actor.id and sp.status='approved' and (actor.landlord_id is null or actor.landlord_id=sp.landlord_id)
      having count(*)=1;
    perform mushavo_private.billing_activate_due_account(parent,false);
  elsif actor.role='management_staff' then
    select (array_agg(c.leader_profile_id))[1] into parent from public.management_staff_permissions msp
      join public.management_companies c on c.id=msp.management_company_id
      where msp.staff_profile_id=actor.id and msp.status='approved' having count(*)=1;
    perform mushavo_private.billing_activate_due_account(parent,false);
  end if;
end;
$$;
-- A payer-owned quote awaiting manual review also appears in the administrator's
-- account overview. Retrying a specific account only touches its own cleared receipts.
create or replace function public.billing_activate_due_entitlements(p_account_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
begin
  perform mushavo_private.require_active_super_admin();
  return mushavo_private.billing_activate_due_account(p_account_id,true);
end;
$$;

-- Reconcile period-end notice using its original notice date. Previously paid or
-- queued future invoices cannot lengthen the requested paid-through date.
create or replace function mushavo_private.billing_clip_entitlement(
  p_account_id uuid,p_agreement_id uuid,p_inclusive_end date
) returns void language plpgsql set search_path='' as $$
declare
  owner_row mushavo_private.billing_entitlement_owners;
  actor public.profiles; s public.landlord_subscriptions; c public.management_companies;
  current_end date; entitlement_id uuid; limits jsonb; status text;
begin
  if p_inclusive_end is null then raise exception 'The verified end date is required.'; end if;
  select * into actor from public.profiles where id=p_account_id for update;
  select * into owner_row from mushavo_private.billing_entitlement_owners where account_id=p_account_id for update;
  if not found or owner_row.agreement_id<>p_agreement_id or owner_row.paid_through<=p_inclusive_end then return; end if;
  if actor.role='landlord' then
    select * into s from public.landlord_subscriptions where landlord_id=actor.id
      order by coalesce(updated_at,created_at,expires_at) desc,created_at desc,id desc limit 1 for update;
    entitlement_id:=s.id; current_end:=(s.expires_at at time zone 'UTC')::date; status:=s.status::text;
    limits:=jsonb_build_array(s.subscription_plan,s.property_limit,s.unit_limit,s.personal_staff_limit,s.partner_connection_limit);
  elsif actor.role='staff' and actor.staff_type='freelancer' then
    entitlement_id:=actor.id; current_end:=actor.staff_subscription_expires_at; status:=actor.staff_subscription_status;
    limits:=jsonb_build_array(actor.staff_max_landlords,actor.staff_max_properties_per_landlord);
  elsif actor.role='management_leader' then
    select * into c from public.management_companies where leader_profile_id=actor.id for update;
    entitlement_id:=c.id; current_end:=c.subscription_expires_at; status:=c.subscription_status;
    limits:=jsonb_build_array(c.max_landlords,c.max_properties,c.max_staff);
  else return;
  end if;
  if status is null or status not in ('active','suspended') or
     owner_row.grant_fields<>jsonb_build_array(entitlement_id,limits,current_end) then return; end if;
  if actor.role='landlord' then
    update public.landlord_subscriptions set expires_at=((p_inclusive_end+1)::timestamp at time zone 'UTC')-interval '1 microsecond' where id=s.id;
  elsif actor.role='staff' then
    update public.profiles set staff_subscription_expires_at=p_inclusive_end where id=actor.id;
  else
    update public.management_companies set subscription_expires_at=p_inclusive_end where id=c.id;
  end if;
  update mushavo_private.billing_entitlement_owners set paid_through=p_inclusive_end,
    grant_fields=jsonb_build_array(entitlement_id,limits,p_inclusive_end) where account_id=actor.id;
end;
$$;
revoke all on function mushavo_private.billing_credit_entitlement(mushavo_private.billing_quotes),
  mushavo_private.billing_activate_due_account(uuid,boolean), mushavo_private.billing_clip_entitlement(uuid,uuid,date),
  public.billing_activate_due_access(), public.billing_activate_due_entitlements(uuid) from public,anon,authenticated;
grant execute on function public.billing_activate_due_access(),public.billing_activate_due_entitlements(uuid) to authenticated;


drop function if exists mushavo_private.billing_add_receipt(mushavo_private.billing_quotes,text,uuid,uuid,numeric);
create or replace function mushavo_private.billing_add_receipt(q mushavo_private.billing_quotes,p_reference text,
  p_request_id uuid,p_duplicate_of uuid,p_amount numeric,p_received_at timestamptz)
returns uuid language plpgsql set search_path='' as $$
declare receipt_id uuid;
begin
  if nullif(trim(p_reference),'') is null or length(p_reference)>200 or p_request_id is null then
    raise exception 'Enter a verified transfer or cash receipt reference and request ID.'; end if;
  insert into public.platform_payments(payer_type,landlord_id,staff_id,management_company_id,country_id,amount_paid,
    paid_at,period_start,period_end,payment_for,pricing_plan_id,plan_key,plan_name,billing_cycle,notes,recorded_by,currency_code)
  values(q.payer_type,case when q.payer_type='landlord' then q.account_id end,case when q.payer_type='staff' then q.account_id end,
    q.company_id,q.country_id,p_amount,(p_received_at at time zone 'UTC')::date,q.period_start,q.period_end,'subscription',(select id from public.pricing_plans where id=q.plan_id),
    q.plan,q.plan_data->>'plan_name','monthly',case when p_duplicate_of is null then 'Cleared monthly invoice' else 'Cleared duplicate; refund due' end,
    auth.uid(),q.currency) returning id into receipt_id;
  insert into mushavo_private.billing_payments(id,quote_id,request_id,reference,amount,currency,verified_by,duplicate_of,received_at)
    values(receipt_id,q.id,p_request_id,trim(p_reference),p_amount,q.currency,auth.uid(),p_duplicate_of,p_received_at);
  return receipt_id;
end;
$$;

alter table mushavo_private.billing_payments add column if not exists received_at timestamptz not null default now();

drop function if exists public.billing_record_payment(uuid,text,uuid);
create or replace function public.billing_record_payment(p_quote_id uuid,p_reference text,p_request_id uuid,p_received_at timestamptz default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes; receipt mushavo_private.billing_payments; total numeric; a mushavo_private.billing_agreements;
  received timestamptz := coalesce(p_received_at,now());
begin
  perform mushavo_private.require_active_super_admin();
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if not found then raise exception 'Unknown invoice.'; end if;
  perform mushavo_private.billing_lock(q.account_id);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  select * into receipt from mushavo_private.billing_payments where request_id=p_request_id or
    (quote_id=q.id and duplicate_of is null) limit 1;
  if found then
    if receipt.quote_id=q.id and receipt.duplicate_of is null and lower(receipt.reference)=lower(trim(p_reference)) and (p_received_at is null or receipt.received_at=p_received_at) then return receipt.id; end if;
    raise exception 'An invoice or transfer has already been recorded. Reconcile any separate duplicate funds.';
  end if;
  select * into a from mushavo_private.billing_agreements where id=q.agreement_id;
  if q.accepted_at is null or q.declined_at is not null or a.id is null or received<q.accepted_at or received>now() then
    raise exception 'A dated accepted invoice and verifiable payment time are required.'; end if;
  if a.cancelled_at is null and not exists (select from mushavo_private.billing_context(q.account_id) x where x.country_id=q.country_id and
      x.company_id is not distinct from q.company_id and x.payer_type=q.payer_type) then raise exception 'A current eligible payer is required.'; end if;
  -- The original dated and accepted total is paid in full. A partial or unverified remittance is not a receipt.
  select q.recurring_amount+coalesce(sum((m->>'amount')::numeric),0) into total from jsonb_array_elements(q.setup_milestones) m;
  if a.cancelled_at is null then
    perform mushavo_private.billing_credit_entitlement(q);
  end if;
  receipt.id := mushavo_private.billing_add_receipt(q,p_reference,p_request_id,null,total,received);
  if a.cancelled_at is not null then
    insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
      values(receipt.id,total,q.currency,'payment_after_cancellation',(now() at time zone 'UTC')::date+14);
  end if;
  update mushavo_private.billing_quotes set paid_at=now() where id=q.id;
  return receipt.id;
end;
$$;

create or replace function public.billing_record_duplicate(p_payment_id uuid,p_reference text,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare original mushavo_private.billing_payments; q mushavo_private.billing_quotes; duplicate mushavo_private.billing_payments;
begin
  perform mushavo_private.require_active_super_admin();
  select * into original from mushavo_private.billing_payments where id=p_payment_id and duplicate_of is null;
  if not found then raise exception 'Select the original cleared receipt.'; end if;
  select * into q from mushavo_private.billing_quotes where id=original.quote_id;
  perform mushavo_private.billing_lock(q.account_id);
  select * into duplicate from mushavo_private.billing_payments where request_id=p_request_id or lower(reference)=lower(trim(p_reference)) limit 1;
  if found then
    if duplicate.duplicate_of=original.id and lower(duplicate.reference)=lower(trim(p_reference)) then return duplicate.id; end if;
    raise exception 'A duplicate requires a distinct cleared transfer.'; end if;
  duplicate.id := mushavo_private.billing_add_receipt(q,p_reference,p_request_id,original.id,original.amount,now());
  insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
    values(duplicate.id,original.amount,original.currency,'duplicate',(now() at time zone 'UTC')::date+14);
  return duplicate.id;
end;
$$;

create or replace function public.billing_complete_setup(p_quote_id uuid,p_milestone integer)
returns void language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes;
begin
  perform mushavo_private.require_active_super_admin();
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if not found then raise exception 'Unknown quote.'; end if;
  perform mushavo_private.billing_lock(q.account_id);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if p_milestone is null or p_milestone<0 or p_milestone>=jsonb_array_length(q.setup_milestones) then raise exception 'Unknown setup milestone.'; end if;
  if q.milestone_times ? p_milestone::text then return; end if;
  if q.paid_at is null or not exists(select from mushavo_private.billing_agreements where id=q.agreement_id and cancelled_at is null)
    then raise exception 'Only paid, open work can be marked complete.'; end if;
  update mushavo_private.billing_quotes set completed_milestones=completed_milestones||to_jsonb(p_milestone),
    milestone_times=milestone_times||jsonb_build_object(p_milestone::text,now()) where id=q.id;
end;
$$;

-- Capture a verified notice arriving through the monitored support channel. Keep the
-- actual received time, transfer-independent reference and verifying administrator.
create table if not exists mushavo_private.billing_support_notices (
  request_id uuid primary key, agreement_id uuid not null references mushavo_private.billing_agreements(id),
  enquiry_id uuid not null unique references public.enquiries(id), received_at timestamptz not null, mode text not null,
  reference text not null, recorded_by uuid not null references public.profiles(id), recorded_at timestamptz not null default now()
);
create unique index if not exists billing_support_original_notice on mushavo_private.billing_support_notices(agreement_id,lower(reference));
alter table mushavo_private.billing_support_notices enable row level security;
revoke all on mushavo_private.billing_support_notices from public,anon,authenticated;

create or replace function public.billing_log_cancellation_notice(p_agreement_id uuid,p_mode text,p_received_at timestamptz,p_reference text,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; n mushavo_private.billing_support_notices; account public.profiles; enquiry_id uuid;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found then raise exception 'Select the agreement for the verified support notice.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  if p_request_id is null or p_received_at is null or p_received_at>now() or p_received_at<a.accepted_at or
    p_mode is null or p_mode not in ('immediate','period_end') or nullif(trim(p_reference),'') is null or length(p_reference)>200 then
    raise exception 'Check the original received date, reference and cancellation instruction.'; end if;
  select * into n from mushavo_private.billing_support_notices where request_id=p_request_id or
    (agreement_id=a.id and lower(reference)=lower(trim(p_reference))) limit 1;
  if found then
    if n.agreement_id=a.id and n.received_at=p_received_at and n.mode=p_mode and lower(n.reference)=lower(trim(p_reference)) then
      return n.enquiry_id; end if;
    raise exception 'The case reference or request ID was already used.'; end if;
  select * into account from public.profiles where id=a.account_id;
  insert into public.enquiries(enquiry_type,email,full_name,country_name,message,source,created_at,cancellation_choice)
    values('cancellation',lower(trim(account.email)),account.full_name,'Not provided','Verified support notice: '||trim(p_reference),
      'account_request',p_received_at,p_mode) returning id into enquiry_id;
  insert into mushavo_private.billing_support_notices(request_id,agreement_id,enquiry_id,received_at,mode,reference,recorded_by)
    values(p_request_id,a.id,enquiry_id,p_received_at,p_mode,trim(p_reference),auth.uid());
  return enquiry_id;
end;
$$;

create or replace function public.billing_verify_cancellation(p_agreement_id uuid,p_request_id uuid,p_mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; e public.enquiries; original mushavo_private.billing_quotes;
  received_day date; last_day date; paid_at_receipt date; effective date; protection boolean; paid record; setup_credit numeric; credit numeric;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found then raise exception 'Unknown agreement.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if a.cancelled_at is not null then
    if a.cancellation_request=p_request_id and a.cancellation_mode=p_mode then return a.id; end if;
    raise exception 'This agreement has already been cancelled.'; end if;
  if p_mode is null or p_mode not in ('immediate','period_end') then raise exception 'Confirm the customer’s chosen end date.'; end if;
  -- The administrator verifies the caller out-of-band. An anonymous request alone never changes access.
  select e0.* into e from public.enquiries e0 join public.profiles p on p.id=a.account_id and lower(trim(p.email))=lower(trim(e0.email))
    where e0.id=p_request_id and e0.source='account_request' and e0.enquiry_type='cancellation'
    and e0.created_at>=a.accepted_at and e0.created_at<=now()
    and (e0.cancellation_choice=p_mode or e0.cancellation_choice is null) for share of e0;
  if not found then raise exception 'Select a matching, verified cancellation request and its original instruction.'; end if;
  received_day := (e.created_at at time zone 'UTC')::date;
  protection := received_day <= (a.accepted_at at time zone 'UTC')::date+14;
  select * into original from mushavo_private.billing_quotes where id=a.id;
  select max(q.period_end),max(q.period_end) filter (where r.received_at<=e.created_at) into last_day,paid_at_receipt
    from mushavo_private.billing_quotes q join mushavo_private.billing_payments r on r.quote_id=q.id and r.duplicate_of is null
    where q.agreement_id=a.id;
  effective := case when p_mode='period_end' then greatest(received_day,paid_at_receipt) else received_day end;
  update mushavo_private.billing_agreements set cancelled_at=now(),verified_by=auth.uid(),cancellation_request=e.id,
    cancellation_mode=p_mode,effective_end=effective where id=a.id;
  -- Stop collecting on every outstanding invoice. Acceptance and prior financial records remain intact.
  if last_day is not null then
    if p_mode='immediate' then
      perform mushavo_private.billing_apply_entitlement(a.account_id,original.plan_id,original.plan_data,original.period_start,effective,true,a.id);
    elsif effective<last_day then
      perform mushavo_private.billing_clip_entitlement(a.account_id,a.id,effective);
    end if;
  end if;
  for paid in select r.id,r.amount,r.currency,q.recurring_amount,q.setup_milestones,q.milestone_times,q.period_start,q.period_end
    from mushavo_private.billing_quotes q join mushavo_private.billing_payments r on r.quote_id=q.id and r.duplicate_of is null
    where q.agreement_id=a.id loop
    if protection then credit := paid.amount;
    else
      select coalesce(sum((x.value->>'amount')::numeric),0) into setup_credit
        from jsonb_array_elements(paid.setup_milestones) with ordinality x(value,i)
        where not (paid.milestone_times ? (x.i-1)::text) or (paid.milestone_times->>((x.i-1)::text))::timestamptz>e.created_at;
      credit := setup_credit + round(paid.recurring_amount *
        greatest(0,least(paid.period_end-paid.period_start+1,paid.period_end-effective))::numeric /
        (paid.period_end-paid.period_start+1),2);
    end if;
    if credit>0 then
      insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
        values(paid.id,least(credit,paid.amount),paid.currency,case when protection then '14_day_guarantee' else 'unused_service_and_setup' end,received_day+14);
    end if;
  end loop;
  update public.enquiries set status='resolved',handled_by=auth.uid(),handled_at=now() where id=e.id;
  return a.id;
end;
$$;

alter table mushavo_private.billing_refunds add column if not exists reconciled_at timestamptz;
drop function if exists public.billing_record_refund(uuid,text);
create or replace function public.billing_record_refund(p_refund_id uuid,p_reference text,p_returned_at timestamptz default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare r mushavo_private.billing_refunds; transferred timestamptz := coalesce(p_returned_at,now());
begin
  perform mushavo_private.require_active_super_admin();
  if nullif(trim(p_reference),'') is null or length(p_reference)>200 then raise exception 'Enter the completed refund transfer reference.'; end if;
  select * into r from mushavo_private.billing_refunds where id=p_refund_id for update;
  if not found then raise exception 'Select a refund obligation.'; end if;
  if r.returned_at is not null then
    if lower(r.reference)=lower(trim(p_reference)) and (p_returned_at is null or r.returned_at=p_returned_at) then return r.id; end if;
    raise exception 'Refund already reconciled with a different transfer.'; end if;
  if transferred>now() or transferred<(select received_at from mushavo_private.billing_payments where id=r.payment_id) then
    raise exception 'Check the verified return-transfer timestamp.'; end if;
  update mushavo_private.billing_refunds set returned_at=transferred,reconciled_at=now(),returned_by=auth.uid(),reference=trim(p_reference) where id=r.id;
  return r.id;
end;
$$;

create or replace function mushavo_private.billing_overview(p_account_id uuid,p_admin boolean)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object(
    'quotes',coalesce((select jsonb_agg((to_jsonb(q)-'milestone_times'-'issued_by'||jsonb_build_object('plan_data',q.plan_data-'updated_by')) order by q.issued_at desc,q.id) from mushavo_private.billing_quotes q where q.account_id=p_account_id),'[]'::jsonb),
    'agreements',coalesce((select jsonb_agg((to_jsonb(a)-'verified_by'||jsonb_build_object('status',case when a.cancelled_at is null then 'open' else 'cancelled' end))
      order by a.accepted_at desc,a.id) from mushavo_private.billing_agreements a where a.account_id=p_account_id),'[]'::jsonb),
    'payments',coalesce((select jsonb_agg((to_jsonb(r)-'verified_by'-'request_id') order by r.verified_at desc,r.id) from mushavo_private.billing_payments r
      join mushavo_private.billing_quotes q on q.id=r.quote_id where q.account_id=p_account_id),'[]'::jsonb),
    'refunds',coalesce((select jsonb_agg((to_jsonb(f)-'returned_by') order by f.due_on desc,f.id) from mushavo_private.billing_refunds f
      join mushavo_private.billing_payments r on r.id=f.payment_id join mushavo_private.billing_quotes q on q.id=r.quote_id where q.account_id=p_account_id),'[]'::jsonb),
    'scheduled_access',coalesce((select jsonb_agg(to_jsonb(b)-'account_id' order by b.start_day,b.quote_id)
      from mushavo_private.billing_scheduled_access b where p_admin and b.account_id=p_account_id),'[]'::jsonb),
    'requests',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'created_at',e.created_at,'email',e.email,
      'cancellation_choice',e.cancellation_choice,'message',e.message) order by e.created_at desc,e.id)
      from public.enquiries e join public.profiles p on lower(trim(p.email))=lower(trim(e.email))
      where p_admin and p.id=p_account_id and e.source='account_request' and e.enquiry_type='cancellation'
        and not exists(select from mushavo_private.billing_agreements a where a.cancellation_request=e.id)),'[]'::jsonb)
  );
$$;

create or replace function public.billing_my_overview() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return mushavo_private.billing_overview(auth.uid(),false);
end;
$$;
create or replace function public.billing_admin_overview(p_account_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform mushavo_private.require_active_super_admin();
  return mushavo_private.billing_overview(p_account_id,true);
end;
$$;

-- Capture the original receipt IDs once. Direct legacy entries can reconcile only
-- a known prior commercial relationship on its existing terms. New sales use the
-- accepted-quote route. Creating a legacy receipt cannot expand this baseline.
create table if not exists mushavo_private.billing_cutover (
  singleton boolean primary key default true check (singleton), started_at timestamptz not null default now()
);
create table if not exists mushavo_private.billing_legacy_terms (
  payment_id uuid primary key,payer_type text,account_id uuid,plan_key text,currency text,
  country_id uuid,billing_cycle text,amount numeric
);
create index if not exists billing_legacy_payer on mushavo_private.billing_legacy_terms(payer_type,account_id);
alter table mushavo_private.billing_cutover enable row level security;
alter table mushavo_private.billing_legacy_terms enable row level security;
revoke all on mushavo_private.billing_cutover,mushavo_private.billing_legacy_terms from public,anon,authenticated;
with first_install as (
  insert into mushavo_private.billing_cutover(singleton) values(true) on conflict do nothing returning singleton
)
insert into mushavo_private.billing_legacy_terms(payment_id,payer_type,account_id,plan_key,currency,country_id,billing_cycle,amount)
  select id,payer_type,coalesce(landlord_id,staff_id,management_company_id),plan_key,currency_code,country_id,billing_cycle,amount_paid
  from public.platform_payments cross join first_install where currency_code is not null and plan_key is not null and billing_cycle is not null;

create or replace function mushavo_private.billing_allow_legacy(p public.platform_payments)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from mushavo_private.billing_legacy_terms h where h.account_id=coalesce(p.landlord_id,p.staff_id,p.management_company_id)
    and h.payer_type=p.payer_type and h.plan_key=p.plan_key and h.currency=p.currency_code
    and h.country_id is not distinct from p.country_id and h.billing_cycle=p.billing_cycle and h.amount=p.amount_paid)
  and not exists(select from mushavo_private.billing_quotes q where q.paid_at is not null and
    p.period_end>=q.period_start and (q.account_id=coalesce(p.landlord_id,p.staff_id) or q.company_id=p.management_company_id));
$$;

create or replace function mushavo_private.billing_protect_receipt()
returns trigger language plpgsql security definer set search_path='' as $$
begin
    if tg_op='INSERT' and not mushavo_private.billing_allow_legacy(new) then
      raise exception 'Use an accepted Zimbabwe monthly quote for a new platform payment.'; end if;
    if tg_op='UPDATE' and to_jsonb(new) is distinct from to_jsonb(old) and mushavo_private.billing_is_managed_receipt(old.id) then raise exception 'A cleared monthly receipt is immutable.'; end if;
    if tg_op='UPDATE' and row(new.payer_type,new.landlord_id,new.staff_id,new.management_company_id,
      new.country_id,new.plan_key,new.billing_cycle) is distinct from row(old.payer_type,old.landlord_id,
      old.staff_id,old.management_company_id,old.country_id,old.plan_key,old.billing_cycle)
      and not mushavo_private.billing_allow_legacy(new) then raise exception 'Use a quote to start a different commercial relationship.'; end if;
  return new;
end;
$$;
create or replace function mushavo_private.billing_is_managed_receipt(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from mushavo_private.billing_payments where id=p_id);
$$;
drop trigger if exists mushavo_billing_receipt_guard on public.platform_payments;
create trigger mushavo_billing_receipt_guard before insert or update on public.platform_payments
for each row when (current_user in ('authenticated','anon')) execute function mushavo_private.billing_protect_receipt();

-- Keep anonymous intake and private access restrictions. The exact billing paths
-- below operate solely on auth.uid() and allow a paused payer to inspect or respond.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/submit_cancellation_request','/rpc/delete_push_subscription',
    '/rpc/billing_activate_due_access','/rpc/billing_my_overview','/rpc/billing_accept_quote','/rpc/billing_decline_quote') then return; end if;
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
revoke all on function mushavo_private.billing_lock(uuid),mushavo_private.billing_context(uuid),
  mushavo_private.billing_add_receipt(mushavo_private.billing_quotes,text,uuid,uuid,numeric,timestamptz),
  mushavo_private.billing_overview(uuid,boolean),mushavo_private.billing_protect_receipt(),
  mushavo_private.billing_allow_legacy(public.platform_payments),mushavo_private.billing_is_managed_receipt(uuid)
  from public,anon,authenticated;


do $privileges$
declare signature text;
begin
  foreach signature in array array[
    'public.billing_issue_quote(uuid,text,text,numeric,jsonb,text,uuid,jsonb)','public.billing_accept_quote(uuid)',
    'public.billing_decline_quote(uuid,text)','public.billing_issue_invoice(uuid,uuid)',
    'public.billing_record_payment(uuid,text,uuid,timestamptz)','public.billing_record_duplicate(uuid,text,uuid)',
    'public.billing_complete_setup(uuid,integer)','public.billing_verify_cancellation(uuid,uuid,text)',
    'public.billing_log_cancellation_notice(uuid,text,timestamptz,text,uuid)',
    'public.billing_record_refund(uuid,text,timestamptz)','public.billing_my_overview()','public.billing_admin_overview(uuid)'
  ] loop
    execute format('revoke all on function %s from public,anon,authenticated',signature);
    execute format('grant execute on function %s to authenticated',signature);
  end loop;
end;
$privileges$;
notify pgrst,'reload schema';
commit;

-- Monthly billing rollout: 20261211130000_platform_refund_reporting.sql
-- Cash reporting is computed over the full permitted ledger, independently of
-- paginated receipt history. Money due is reported as cash only once returned.
create or replace function public.admin_platform_cash_report()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor_role public.user_role;
  month_start date := date_trunc('month', now() at time zone 'UTC')::date;
  report jsonb;
begin
  select p.role into actor_role from public.profiles p where p.id = auth.uid();
  if actor_role is null or actor_role not in ('super_admin','admin_staff')
     or public.my_account_access_state() is distinct from 'active' then
    raise insufficient_privilege using message = 'An active platform administrator is required.';
  end if;

  with receipt_scope as (
    select p.id, p.amount_paid, p.currency_code, p.paid_at,
      coalesce(p.country_id, landlord.country_id, staff.country_id, company.country_id) as market
    from public.platform_payments p
    left join public.profiles landlord on landlord.id = p.landlord_id
    left join public.profiles staff on staff.id = p.staff_id
    left join public.management_companies company on company.id = p.management_company_id
    where actor_role = 'super_admin' or (
      -- Match receipt RLS and the staff member's country selection, including
      -- a scoped landlord receipt with a missing historic country snapshot.
      (public.is_admin_staff_for_country(p.country_id) or public.admin_staff_can_access_landlord(p.landlord_id))
      and public.is_admin_staff_for_country(coalesce(p.country_id, landlord.country_id, staff.country_id, company.country_id))
    )
  ), movements as (
    select p.market, p.currency_code as currency, p.paid_at as cash_day, p.amount_paid as amount, false as returned
    from receipt_scope p
    union all
    select p.market, r.currency, (r.returned_at at time zone 'UTC')::date, r.amount, true
    from mushavo_private.billing_refunds r join receipt_scope p on p.id = r.payment_id
    where r.returned_at is not null
  ), totals as (
    select case when grouping(market) = 1 then 'all' else coalesce(market::text, 'unassigned') end as country,
      currency, period.name as period,
      count(*) filter (where not returned) as receipt_count, count(*) filter (where returned) as refund_count,
      -- A historic receipt may have no currency. Keep a count, never add such amounts.
      case when currency is not null then round(coalesce(sum(amount) filter (where not returned), 0), 2)::text end as gross,
      case when currency is not null then round(coalesce(sum(amount) filter (where returned), 0), 2)::text end as refunded,
      case when currency is not null then round(sum(case when returned then -amount else amount end), 2)::text end as net
    from movements
    cross join (values ('all'), ('month')) as period(name)
    where period.name = 'all' or (cash_day >= month_start and cash_day < month_start + interval '1 month')
    group by grouping sets ((market, currency, period.name), (currency, period.name))
  )
  select coalesce(jsonb_agg(to_jsonb(t) order by t.country, t.period, t.currency), '[]'::jsonb) into report from totals t;
  return report;
end;
$$;
revoke all on function public.admin_platform_cash_report() from public, anon, authenticated;
grant execute on function public.admin_platform_cash_report() to authenticated;
notify pgrst, 'reload schema';

-- Phase 1 access security: 20261212110000_phase_one_permissions.sql
begin;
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
commit;

-- Phase 1 access security: 20261212120000_phase_one_sessions.sql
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

-- Phase 2 customer data protection: 20261212120738_phase_two_tenant_privacy.sql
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

-- Phase 2 customer data protection: 20261212120740_phase_two_private_downloads.sql
begin;

-- Phase 2: the five private buckets require authenticated, operation-specific access.
-- Existing per-object grants and the restrictive session policy still apply.
-- A missing or unknown Storage operation must not fall back to a general SELECT.
-- https://supabase.com/docs/guides/storage/security/permissions
do $$
begin
  if to_regprocedure('storage.allow_any_operation(text[])') is null then
    raise exception 'Storage operation checks are required for private downloads.';
  end if;
  if not exists (select from pg_policy where polrelid = 'storage.objects'::regclass
                 and polname = 'mushavo_account_access' and not polpermissive) then
    raise exception 'Install the account access boundary before private downloads.';
  end if;
end;
$$;

update storage.buckets set public = false where public is distinct from false
  and id in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files');

-- Old records may store a Storage URL instead of a key. Match the bucket and
-- object only. Never return the URL, use its token or request an external file.
create or replace function mushavo_private.file_key(p_bucket text, p_saved text)
returns text language sql immutable strict security invoker set search_path = '' as $$
  select case when p_saved ~* '^https://' then
    replace(substring(p_saved from
      ('^https://[^/]+/storage/v1/object/(?:authenticated/|public/|sign/)?' || p_bucket || '/([^?#]+)')), '%20', ' ')
    else p_saved end
$$;
revoke all on function mushavo_private.file_key(text,text) from public, anon, authenticated;

-- A second metadata row must not turn an identity attachment into a routine
-- lease attachment. Keep the original row and bytes for a retention decision.
create or replace function mushavo_private.tenant_attachment_allowed(
  p_path text, p_landlord uuid, p_tenant uuid, p_lease uuid, p_write boolean
) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  key text := mushavo_private.file_key('tenant-documents',p_path);
begin
  if public.my_account_access_state() is distinct from 'active'
    or key is null or key !~ '^[0-9a-f-]+/[0-9a-f-]+/[a-zA-Z0-9_. -]+$' or key ~ '/[.]{1,2}$'
    or (p_write and key <> p_path)
    or split_part(key,'/',1) is distinct from p_tenant::text
    or split_part(key,'/',2) is distinct from p_lease::text then return false; end if;
  return exists (
    select from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease and l.landlord_id = p_landlord and l.tenant_id = p_tenant
      and l.landlord_id = t.landlord_id and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
      and (t.profile_id is distinct from auth.uid() or (t.invite_accepted and t.archived_at is null))
      and (public.current_profile_role() not in ('staff','management_leader','management_staff')
           or public.property_unit_permission_allowed('can_view_leases',l.landlord_id))
      and case when p_write then public.can_manage_tenant_document(key)
               else public.can_read_tenant_document(key) end
  ) and not exists (
    select from public.tenant_documents d where d.document_type = 'identity'
      and mushavo_private.file_key('tenant-documents',d.file_path) = key
  );
end;
$$;
revoke all on function mushavo_private.tenant_attachment_allowed(text,uuid,uuid,uuid,boolean) from public, anon, authenticated;
grant execute on function mushavo_private.tenant_attachment_allowed(text,uuid,uuid,uuid,boolean) to authenticated;

drop policy if exists mushavo_tenant_attachments on public.tenant_documents;
create policy mushavo_tenant_attachments on public.tenant_documents as restrictive for all to authenticated
using (document_type <> 'identity'
       and mushavo_private.tenant_attachment_allowed(file_path,landlord_id,tenant_id,lease_id,false))
with check (document_type <> 'identity' and uploaded_by = auth.uid()
       and mushavo_private.tenant_attachment_allowed(file_path,landlord_id,tenant_id,lease_id,true));

-- RLS alone does not apply to a parent deletion's foreign-key cascade.
create or replace function mushavo_private.keep_identity_attachment()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_setting('role',true) in ('anon','authenticated') then
    raise insufficient_privilege using message = 'This record requires a retention review.';
  end if;
  return old;
end;
$$;
revoke all on function mushavo_private.keep_identity_attachment() from public, anon, authenticated;
drop trigger if exists keep_identity_attachment on public.tenant_documents;
create trigger keep_identity_attachment before delete on public.tenant_documents
for each row when (old.document_type = 'identity')
execute function mushavo_private.keep_identity_attachment();

-- Scope a download to the registered object, not every file under the same
-- record's prefix. Uploads and failed-upload cleanup precede registration.
create or replace function mushavo_private.private_file_allowed(p_bucket text, p_key text, p_write boolean)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  actor_role public.user_role := public.current_profile_role();
  row_id uuid := public.media_object_row_id(p_key);
begin
  if actor is null or row_id is null or public.my_account_access_state() is distinct from 'active'
    or p_key !~ '^[0-9a-f-]+/[0-9a-f-]+/[a-zA-Z0-9_. -]+$' or p_key ~ '/[.]{1,2}$'
    or split_part(p_key,'/',2) <> row_id::text then return false; end if;

  case p_bucket
    when 'tenant-documents' then
      return exists (
        select from public.leases l where l.id = row_id
          and mushavo_private.tenant_attachment_allowed(p_key,l.landlord_id,l.tenant_id,l.id,p_write)
          and (p_write or exists (
            select from public.tenant_documents d where d.lease_id = l.id and d.tenant_id = l.tenant_id
              and d.landlord_id = l.landlord_id and d.document_type <> 'identity'
              and mushavo_private.file_key(p_bucket,d.file_path) = p_key
          ))
      );
    when 'lease-documents' then
      return exists (
        select from public.leases l join public.tenants t on t.id = l.tenant_id
        where l.id = row_id and l.landlord_id::text = split_part(p_key,'/',1)
          and l.landlord_id = t.landlord_id and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,coalesce(nullif(l.lease_document_path,''),l.lease_document_url)) = p_key)
          and (l.landlord_id = actor or (t.profile_id = actor and t.invite_accepted and t.archived_at is null)
               or public.property_unit_permission_allowed('can_view_leases',l.landlord_id))
      );
    when 'payment-proofs' then
      return exists (
        select from (
          select s.lease_id, s.tenant_id, coalesce(nullif(s.proof_image_path,''),s.proof_image_url) as file_path
            from public.payment_submissions s where s.id = row_id
          union all
          select p.lease_id, null::uuid, p.proof_file_path from public.payments p where p.id = row_id
        ) proof
        join public.leases l on l.id = proof.lease_id
        join public.tenants t on t.id = l.tenant_id and t.landlord_id = l.landlord_id
        where (proof.tenant_id is null or proof.tenant_id = l.tenant_id)
          and l.landlord_id::text = split_part(p_key,'/',1) and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,proof.file_path) = p_key)
          and (l.landlord_id = actor or (t.profile_id = actor and t.invite_accepted and t.archived_at is null)
            or (public.property_unit_permission_allowed('can_view_payments',l.landlord_id)
              and (p_write or public.property_unit_permission_allowed('can_view_payment_proofs',l.landlord_id))
              and (public.staff_can_access_lease(l.id) or public.management_can_access_lease(l.id))))
      );
    when 'maintenance-photos' then
      return exists (
        select from public.maintenance_requests m
        where m.id = row_id and m.landlord_id::text = split_part(p_key,'/',1)
          and m.landlord_id = mushavo_private.unit_owner(m.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,coalesce(nullif(m.photo_path,''),m.photo_url)) = p_key)
          and (m.landlord_id = actor or
            (actor_role = 'tenant' and m.submitted_by_profile_id = actor and exists (
              select from public.leases l join public.tenants t on t.id = l.tenant_id
              where l.id = m.lease_id and l.unit_id = m.unit_id and l.landlord_id = m.landlord_id
                and t.landlord_id = l.landlord_id and t.profile_id = actor and t.invite_accepted and t.archived_at is null
            )) or (public.property_unit_permission_allowed('can_manage_maintenance',m.landlord_id)
              and (public.staff_can_access_unit(m.unit_id) or public.management_can_access_unit(m.unit_id))))
      );
    when 'inspection-files' then
      return public.can_access_inspection(row_id) and (p_write or exists (
        select from public.inspection_files f join public.property_inspections i on i.id = f.inspection_id
        where i.id = row_id and f.object_path = p_key and i.landlord_id::text = split_part(p_key,'/',1)
          and (i.landlord_id,i.unit_id,i.property_id) = (f.landlord_id,f.unit_id,f.property_id)
          and i.landlord_id = mushavo_private.unit_owner(i.unit_id)
      ));
    else return false;
  end case;
end;
$$;
revoke all on function mushavo_private.private_file_allowed(text,text,boolean) from public, anon, authenticated;
grant execute on function mushavo_private.private_file_allowed(text,text,boolean) to authenticated;

-- Storage also uses SELECT when removing or replacing an object. Keep the
-- application's cleanup path, but exclude signing, listing, copying and moving.
drop policy if exists mushavo_private_operations on storage.objects;
create policy mushavo_private_operations on storage.objects as restrictive for all to authenticated
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or case
    when storage.allow_any_operation(array['object.get_authenticated'])
      then mushavo_private.private_file_allowed(bucket_id,name,false)
    when storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      then mushavo_private.private_file_allowed(bucket_id,name,true)
    else false end
)
with check (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or (storage.allow_any_operation(array['object.upload','object.upload_update'])
      and mushavo_private.private_file_allowed(bucket_id,name,true))
);

notify pgrst, 'reload schema';
commit;

-- Phase 2 customer data protection: 20261212133615_phase_two_private_download_info.sql
begin;

-- Hosted Storage may check object information before serving a private GET.
-- Both reads require the same active session and registered file. Preserve the
-- restrictive policy, its roles, the upload check and all other operations.
alter policy mushavo_private_operations on storage.objects
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or case
    when storage.allow_any_operation(array['object.get_authenticated','object.get_authenticated_info'])
      then mushavo_private.private_file_allowed(bucket_id,name,false)
    when storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      then mushavo_private.private_file_allowed(bucket_id,name,true)
    else false end
);

commit;

-- Phase 2 customer data protection: 20261212134120_phase_two_download_gateway.sql
begin;

-- The download gateway checks the caller's JWT on every request. Combine
-- the same per-bucket SELECT rules with exact registration and session checks.
create or replace function public.can_download_private_file(p_bucket text, p_key text)
returns boolean language sql stable security invoker set search_path = '' as $$
  select case
    when public.my_account_access_state() is distinct from 'active' then false
    when mushavo_private.private_file_allowed(p_bucket,p_key,false) is not true then false
    else case p_bucket
      when 'lease-documents' then public.can_read_lease_document(p_key)
      when 'tenant-documents' then public.can_read_tenant_document(p_key)
      when 'payment-proofs' then public.can_read_payment_proof(p_key)
      when 'maintenance-photos' then public.can_read_maintenance_photo(p_key)
      when 'inspection-files' then public.can_read_inspection_file(p_key)
      else false
    end is true
  end
$$;
revoke all on function public.can_download_private_file(text,text) from public, anon, authenticated, service_role;
grant execute on function public.can_download_private_file(text,text) to authenticated;

-- Block direct reads and metadata requests for these five buckets. Storage
-- still needs SELECT during writes and cleanup. Keep WITH CHECK unchanged.
alter policy mushavo_private_operations on storage.objects
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or (storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      and mushavo_private.private_file_allowed(bucket_id,name,true))
);

notify pgrst, 'reload schema';
commit;

-- 20261213110000_atomic_occupancy.sql
begin;

-- Run these checks with full visibility, including rows hidden from the caller.
-- The existing lease trigger sets occupied when a lease starts and sets vacant
-- only when its final active lease ends. It also passes through the unit guard.
create or replace function mushavo_private.guard_unit_occupancy()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and new.status = 'occupied' then
    raise exception 'An occupied unit cannot be archived. End its tenancy separately.' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and new.status = 'vacant' and exists (
    select 1 from public.leases l where l.unit_id = new.id and l.status = 'active'
  ) then
    raise exception 'An active lease prevents this change. Refresh or ask the landlord to end the lease first.' using errcode = '23514';
  end if;
  -- Serialize additions, moves and restores with property archive. A lease
  -- cannot reopen an archived building, even on a previously inconsistent row.
  if new.archived_at is null and (tg_op = 'INSERT' or old.property_id is distinct from new.property_id
      or old.archived_at is not null or new.status = 'occupied') then
    perform 1 from public.properties p where p.id = new.property_id and p.archived_at is null for share;
    if not found then
      raise exception 'Choose an active property.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_unit_occupancy() from public, anon, authenticated, service_role;
drop trigger if exists units_guard_occupancy on public.units;
create trigger units_guard_occupancy before insert or update of status,archived_at,property_id on public.units
for each row execute function mushavo_private.guard_unit_occupancy();

create or replace function mushavo_private.guard_property_archive()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and exists (
    select 1 from public.units u where u.property_id = old.id and (
      u.archived_at is null or u.status = 'occupied'
      or exists (select 1 from public.leases l where l.unit_id = u.id and l.status = 'active')
    )
  ) then
    raise exception 'Every unit must be vacant and archived. End active leases separately and check your unit archive permissions.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_property_archive() from public, anon, authenticated, service_role;
drop trigger if exists properties_guard_archive on public.properties;
create trigger properties_guard_archive before update of archived_at on public.properties
for each row execute function mushavo_private.guard_property_archive();

-- Keep the caller's RLS and action permissions. Reject a stale lease ID, a
-- missing row or a partial cascade. Any exception rolls back the whole action.
create or replace function public.change_unit_occupancy(p_action text, p_target_id uuid, p_expected_lease_id uuid default null)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  if p_action = 'archive_property' then
    perform 1 from public.properties where id = p_target_id and archived_at is null for update;
    if not found then
      raise exception 'Refresh the property list and check your archive permissions.' using errcode = '42501';
    end if;
    -- The property guard rejects any skipped, hidden or occupied unit, even
    -- when RLS made the preceding update appear successful.
    update public.units set archived_at = now(), archived_by = actor
      where property_id = p_target_id and archived_at is null and status = 'vacant';
    update public.properties set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null;
    if not found then
      raise exception 'The property could not be archived. Check your permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'archive_unit' then
    update public.units set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null and status = 'vacant';
    if not found then
      raise exception 'End any tenancy separately, then check your unit archive permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'mark_vacant' then
    select p.landlord_id into owner_id from public.units u join public.properties p on p.id = u.property_id
      where u.id = p_target_id and u.archived_at is null and p.archived_at is null and u.status = 'occupied'
      for update of u;
    if not found or (case public.current_profile_role()
      when 'landlord' then owner_id = actor
      when 'staff' then public.staff_permission_flag('can_mark_units_vacant')
      when 'management_leader' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      when 'management_staff' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      else false end) is not true then
      raise exception 'Refresh the unit and check your permission to mark it vacant.' using errcode = '42501';
    end if;
    if p_expected_lease_id is not null then
      update public.leases set status = 'terminated' where id = p_expected_lease_id
        and landlord_id = owner_id and unit_id = p_target_id and status = 'active';
      if not found then
        raise exception 'The lease changed or is unavailable. Refresh and review the tenancy first.' using errcode = '23514';
      end if;
    else
      -- The full-visibility guard refuses this if a hidden or new lease exists.
      update public.units set status = 'vacant' where id = p_target_id and status = 'occupied';
    end if;
    if not exists (select 1 from public.units where id = p_target_id and status = 'vacant' and archived_at is null) then
      raise exception 'The vacancy could not be verified. No changes were saved.' using errcode = '23514';
    end if;
  else
    raise exception 'Unknown occupancy action.' using errcode = '22023';
  end if;
  return p_target_id;
end;
$$;
revoke all on function public.change_unit_occupancy(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.change_unit_occupancy(text,uuid,uuid) to authenticated;

notify pgrst, 'reload schema';
commit;

-- 20261213120000_management_staff_invite_scope.sql
begin;

-- Check pending invitations at issue and on changes, without broadening
-- access to company grants or properties. Acceptance retains its own check.
create or replace function mushavo_private.check_management_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  grant_row public.management_landlord_permissions%rowtype;
  assign_all boolean := coalesce((new.metadata ->> 'all_properties')::boolean, false);
  selected_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  -- A company without a landlord can invite an unassigned employee.
  if new.landlord_id is null and not assign_all and selected_ids = '[]'::jsonb then
    return new;
  end if;

  select mlp.* into grant_row
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = (new.metadata ->> 'management_company_id')::uuid
      and mlp.landlord_id = new.landlord_id and mlp.status = 'approved';

  if not found or (assign_all and not grant_row.all_properties) or exists (
    select 1 from jsonb_array_elements_text(selected_ids) as requested(id)
    where not exists (
      select 1 from public.properties pr
      where pr.id = requested.id::uuid and pr.landlord_id = new.landlord_id
        and pr.archived_at is null and (grant_row.all_properties or pr.id = any(grant_row.property_ids))
    )
  ) then
    raise exception 'Choose only properties granted by the selected landlord to this company.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.check_management_staff_invite_scope() from public, anon, authenticated;

drop trigger if exists management_staff_invite_scope on public.invite_tokens;
create trigger management_staff_invite_scope
before insert or update of role, landlord_id, metadata, used, expires_at on public.invite_tokens
for each row when (new.role = 'management_staff' and not new.used)
execute function mushavo_private.check_management_staff_invite_scope();

commit;

begin;

-- Invitations and relationship requests have their own consent actions. Keep the
-- legacy dashboard RPC read-only, including for open tabs on older versions.
create or replace function public.link_current_tenant_account()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id
  from public.tenants t
  join public.profiles p on p.id = t.profile_id
  where p.id = auth.uid() and p.role = 'tenant' and p.archived_at is null
    and t.archived_at is null and t.invite_accepted is true
  order by t.created_at desc, t.id
  limit 1
$$;

revoke execute on function public.link_current_tenant_account() from public, anon;
grant execute on function public.link_current_tenant_account() to authenticated;

commit;

-- Save the selected filename with the initial payment or repair. A name
-- without an object path now marks an interrupted upload across sessions.
begin;

create or replace function mushavo_private.check_tenant_evidence()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  bucket text;
  object_key text;
  previous_key text;
begin
  if tg_table_name = 'payment_submissions' then
    bucket := 'payment-proofs';
    object_key := coalesce(nullif(new.proof_image_path,''),nullif(new.proof_image_url,''));
    if tg_op = 'UPDATE' then
      previous_key := coalesce(nullif(old.proof_image_path,''),nullif(old.proof_image_url,''));
      if new.status = 'approved' and old.status = 'pending' and nullif(old.proof_image_name,'') is not null
          and previous_key is null then
        raise exception 'Wait for the tenant to finish uploading the payment proof before approval.';
      end if;
      if object_key is distinct from previous_key and old.status <> 'pending' then
        raise exception 'This payment has already been reviewed.';
      end if;
    end if;
  else
    bucket := 'maintenance-photos';
    object_key := coalesce(nullif(new.photo_path,''),nullif(new.photo_url,''));
    if tg_op = 'UPDATE' then
      previous_key := coalesce(nullif(old.photo_path,''),nullif(old.photo_url,''));
    end if;
  end if;
  if object_key is not distinct from previous_key or public.current_profile_role() is distinct from 'tenant' then
    return new;
  end if;

  -- A stale retry must not replace the file that won the first upload.
  if previous_key is not null or tg_op = 'INSERT' then
    raise exception 'Refresh the saved record before attaching a file.';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = bucket
      and o.name = object_key and o.owner_id = auth.uid()::text)
      or mushavo_private.private_file_allowed(bucket,object_key,true) is not true then
    raise exception 'The selected file could not be confirmed. Please retry the upload.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.check_tenant_evidence() from public, anon, authenticated;

drop trigger if exists tenant_payment_evidence on public.payment_submissions;
create trigger tenant_payment_evidence before insert or update of status,proof_image_path,proof_image_url
  on public.payment_submissions for each row execute function mushavo_private.check_tenant_evidence();
drop trigger if exists tenant_repair_evidence on public.maintenance_requests;
create trigger tenant_repair_evidence before insert or update of photo_path,photo_url
  on public.maintenance_requests for each row execute function mushavo_private.check_tenant_evidence();

commit;

-- Tenant reference consent: 20261213150000_tenant_reference_consent.sql
begin;

-- Consent is a decision by the linked tenant. Keep the existing scoped
-- read policy but make the two RPCs the only browser writers.
drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
revoke insert, update, delete on public.tenant_reference_requests from public, anon, authenticated;

-- A recipient can mark an alert read. Only the consent workflow can create,
-- remove or change the decision on a reference alert.
create or replace function mushavo_private.protect_reference_alert()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated') and (
    (tg_op <> 'INSERT' and old.type = 'tenant_reference_request')
    or (tg_op <> 'DELETE' and new.type = 'tenant_reference_request')
  ) then
    if tg_op <> 'UPDATE' or (to_jsonb(new) - 'is_read') is distinct from (to_jsonb(old) - 'is_read') then
      raise exception 'Use the reference consent action to respond to this request.';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.protect_reference_alert() from public, anon, authenticated;
drop trigger if exists protect_reference_alert on public.notifications;
create trigger protect_reference_alert before insert or update or delete on public.notifications
for each row execute function mushavo_private.protect_reference_alert();

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid, p_requester_name text, p_requester_email text, p_purpose text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  target record;
  request_id uuid;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Sign in to an active account to request a reference.';
  end if;
  if nullif(btrim(p_requester_name), '') is null or nullif(btrim(p_requester_email), '') is null
     or nullif(btrim(p_purpose), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  -- Serialize retries for this lease and require a reachable, accepted tenant.
  -- A previous tenancy is eligible for a reference while its link still exists.
  select l.id, l.landlord_id, l.tenant_id, t.profile_id into target
  from public.leases l
  join public.tenants t on t.id = l.tenant_id and t.landlord_id = l.landlord_id
  where l.id = p_lease_id and t.archived_at is null and t.invite_accepted and t.profile_id is not null
    and (l.landlord_id = auth.uid()
      or public.is_super_admin()
      or public.admin_staff_can_access_landlord(l.landlord_id)
      or (public.staff_can_access_lease(l.id) and public.staff_permission_flag('can_edit_leases'))
      or (public.management_can_access_lease(l.id) and public.management_permission_flag('can_edit_leases', l.landlord_id)))
  for update of l, t;
  if not found then
    raise exception 'You need permission to edit this lease and an accepted tenant link.';
  end if;

  select r.id into request_id from public.tenant_reference_requests r
  where r.lease_id = target.id and r.landlord_id = target.landlord_id and r.tenant_id = target.tenant_id
    and r.consent_status = 'pending' and r.requester_name = btrim(p_requester_name)
    and r.requester_email = lower(btrim(p_requester_email)) and r.purpose = btrim(p_purpose)
  order by r.requested_at desc, r.id limit 1;
  if not found then
    insert into public.tenant_reference_requests
      (lease_id, landlord_id, tenant_id, requester_name, requester_email, purpose)
    values (target.id, target.landlord_id, target.tenant_id, btrim(p_requester_name),
            lower(btrim(p_requester_email)), btrim(p_purpose))
    returning id into request_id;
  end if;

  -- Keep names, contact details and purpose out of lock-screen notifications.
  insert into public.notifications(profile_id, landlord_id, type, message, related_id, response_status)
  select target.profile_id, target.landlord_id, 'tenant_reference_request',
         'Review the requester and purpose before consenting to a rental reference.', request_id, 'pending'
  where not exists (
    select from public.notifications n where n.profile_id = target.profile_id
      and n.type = 'tenant_reference_request' and n.related_id = request_id
  );
  return request_id;
end;
$$;

create or replace function public.respond_tenant_reference_request(p_request_id uuid, p_accept boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  current_status text;
  decision text := case when p_accept then 'approved' else 'rejected' end;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' or p_accept is null then
    raise exception 'Sign in to an active account and choose whether to approve or reject.';
  end if;

  select r.consent_status into current_status
  from public.tenant_reference_requests r
  join public.tenants t on t.id = r.tenant_id and t.landlord_id = r.landlord_id
  where r.id = p_request_id and t.profile_id = auth.uid() and t.invite_accepted and t.archived_at is null
    and nullif(btrim(r.requester_name), '') is not null and nullif(btrim(r.requester_email), '') is not null
    and nullif(btrim(r.purpose), '') is not null
  for update of t, r;
  if not found then raise exception 'This reference request is no longer available.'; end if;
  if current_status = decision then return p_request_id; end if;
  if current_status <> 'pending' then raise exception 'This reference request has already been answered.'; end if;

  update public.tenant_reference_requests set consent_status = decision, responded_at = now()
  where id = p_request_id;
  update public.notifications set is_read = true,
    response_status = case when p_accept then 'accepted' else 'rejected' end
  where profile_id = auth.uid() and type = 'tenant_reference_request' and related_id = p_request_id;
  if not found then raise exception 'The reference notification is unavailable. Please request a new one.'; end if;
  return p_request_id;
end;
$$;

revoke execute on function public.create_tenant_reference_request(uuid,text,text,text),
  public.respond_tenant_reference_request(uuid,boolean) from public, anon;
grant execute on function public.create_tenant_reference_request(uuid,text,text,text),
  public.respond_tenant_reference_request(uuid,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;

begin;

-- Count the same staff and pending invitations for both paths. Only an
-- UPDATE of the same pending invitation can exclude its existing slot.
create or replace function mushavo_private.personal_staff_slot_available(
  p_landlord_id uuid, p_existing_invite uuid
) returns boolean language sql stable security invoker set search_path = '' as $$
  with limit_row as (
    select coalesce(ls.personal_staff_limit, 0) as personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    (
      select count(distinct sp.staff_profile_id)
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = p_landlord_id
        and sp.status = 'approved'
        and p.role = 'staff'
        and coalesce(p.staff_type, 'landlord') = 'landlord'
        and p.archived_at is null
    ) + (
      select count(*)
      from public.invite_tokens it
      where it.landlord_id = p_landlord_id
        and it.id is distinct from p_existing_invite
        and it.role = 'staff'
        and it.used = false
        and it.expires_at > now()
        and coalesce(it.metadata ->> 'staff_type', 'landlord') = 'landlord'
        and not exists (
          select 1
          from public.staff_permissions sp
          join public.profiles p on p.id = sp.staff_profile_id
          where sp.landlord_id = p_landlord_id
            and sp.status = 'approved'
            and p.role = 'staff'
            and coalesce(p.staff_type, 'landlord') = 'landlord'
            and p.archived_at is null
            and lower(p.email) = lower(it.email)
        )
    )
  ) < coalesce((select personal_staff_limit from limit_row), 0)
$$;
revoke all on function mushavo_private.personal_staff_slot_available(uuid,uuid) from public, anon;
grant execute on function mushavo_private.personal_staff_slot_available(uuid,uuid) to authenticated;

-- The existing INSERT policy always counts every active invitation.
create or replace function public.landlord_can_invite_personal_staff(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select mushavo_private.personal_staff_slot_available(p_landlord_id, null)
$$;

-- Permissive policies combine with OR. Compare the actual locked row to its
-- replacement so no other invite can be converted, renewed or reassigned.
create or replace function mushavo_private.guard_personal_staff_invite_edit()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  flags text[];
  property_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  if old.landlord_id is distinct from auth.uid() or old.role <> 'staff'
     or coalesce(old.metadata ->> 'staff_type', 'landlord') <> 'landlord'
     or old.used or old.accepted_by is not null or old.expires_at <= now()
     or (to_jsonb(new) - 'metadata') is distinct from (to_jsonb(old) - 'metadata')
     or jsonb_typeof(new.metadata) is distinct from 'object' then
    raise exception 'Only permissions on your pending staff invitation can be changed.' using errcode = '42501';
  end if;

  -- Match the invitation acceptance routine's boolean permission columns.
  select array_agg(a.attname::text) into flags
    from pg_catalog.pg_attribute a
    where a.attrelid = 'public.staff_permissions'::regclass and a.attnum > 0
      and not a.attisdropped and a.atttypid = 'boolean'::regtype
      and left(a.attname::text,4) = 'can_';
  flags := flags || array['all_properties'];
  if (new.metadata - flags - 'property_ids') is distinct from (old.metadata - flags - 'property_ids')
     or exists (select from jsonb_each(new.metadata) e
                where e.key = any(flags) and jsonb_typeof(e.value) <> 'boolean') then
    raise exception 'Only staff permissions and property selection can be edited.' using errcode = '42501';
  end if;

  if jsonb_typeof(property_ids) <> 'array'
     or (property_ids = '[]'::jsonb and not coalesce((new.metadata ->> 'all_properties')::boolean, false))
     or exists (
       select from jsonb_array_elements_text(property_ids) requested(id)
       where not exists (
         select from public.properties p where p.id = requested.id::uuid
           and p.landlord_id = old.landlord_id and p.archived_at is null
       )
     ) then
    raise exception 'Choose active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_personal_staff_invite_edit() from public, anon, authenticated;

-- Trusted acceptance runs as the function owner. Only direct client edits
-- need this guard. Company staff and independent manager invites stay separate.
drop trigger if exists personal_staff_invite_edit on public.invite_tokens;
create trigger personal_staff_invite_edit before update on public.invite_tokens
for each row when (current_user = 'authenticated' and (
  (old.role = 'staff' and old.landlord_id is not null)
  or (new.role = 'staff' and new.landlord_id is not null)
)) execute function mushavo_private.guard_personal_staff_invite_edit();

drop policy if exists "landlord edits pending personal staff permissions" on public.invite_tokens;
create policy "landlord edits pending personal staff permissions"
on public.invite_tokens for update to authenticated
using (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
)
with check (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
  and mushavo_private.personal_staff_slot_available(landlord_id,id)
);

commit;

begin;

-- Change Tenant uses one transaction. Keep the caller's policies, including
-- property scope, and let the existing lease triggers maintain occupancy.
create or replace function public.replace_unit_tenant(
  p_unit_id uuid, p_expected_lease_id uuid, p_tenant_id uuid,
  p_start_date date, p_end_date date, p_monthly_rent numeric,
  p_deposit_amount numeric, p_deposit_paid boolean
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
  replacement_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  -- No unit edit grant is required. The conditional lease UPDATE below
  -- serializes concurrent changes to the reviewed tenancy.
  select p.landlord_id into owner_id
    from public.units u join public.properties p on p.id = u.property_id
    where u.id = p_unit_id and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null;
  if not found or (case public.current_profile_role()
    when 'landlord' then actor = owner_id
    when 'staff' then public.staff_permission_flag('can_create_leases')
                      and public.staff_permission_flag('can_terminate_leases')
    when 'management_leader' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    when 'management_staff' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    else false end) is not true then
    raise exception 'Review the occupied unit and your permissions to create and end leases.' using errcode = '42501';
  end if;

  if p_start_date is null or p_end_date is null or not isfinite(p_start_date)
     or not isfinite(p_end_date) or p_end_date < p_start_date then
    raise exception 'Choose valid lease dates. The end date cannot precede the start date.' using errcode = '23514';
  end if;
  if p_monthly_rent is null or p_monthly_rent not between 0 and 9999999999.99
     or p_monthly_rent <> round(p_monthly_rent, 2)
     or p_deposit_amount is null or p_deposit_amount not between 0 and 9999999999.99
     or p_deposit_amount <> round(p_deposit_amount, 2) or p_deposit_paid is null then
    raise exception 'Check the rent, deposit and payment status. Enter non-negative amounts with at most two decimal places.' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.tenants t where t.id = p_tenant_id and t.landlord_id = owner_id
      and t.invite_accepted and t.profile_id is not null and t.archived_at is null
  ) then
    raise exception 'Select a tenant who has accepted this landlord relationship.' using errcode = '23514';
  end if;

  -- Match only the active lease the user reviewed. A stale retry must never
  -- terminate its replacement. A denied or suppressed update can affect zero rows.
  update public.leases set status = 'terminated'
    where id = p_expected_lease_id and unit_id = p_unit_id and landlord_id = owner_id
      and status = 'active' and tenant_id <> p_tenant_id;
  if not found then
    raise exception 'The lease changed or the tenant is unchanged. Refresh and review the unit.' using errcode = '23514';
  end if;

  -- The scoped read policy looks up the lease by ID. It cannot see the
  -- new row during INSERT ... RETURNING. Verify it in the next statement.
  replacement_id := gen_random_uuid();
  insert into public.leases (
    id, unit_id, landlord_id, tenant_id, start_date, end_date,
    monthly_rent, deposit_amount, deposit_paid, status
  ) values (
    replacement_id, p_unit_id, owner_id, p_tenant_id, p_start_date, p_end_date,
    p_monthly_rent, p_deposit_amount, p_deposit_paid, 'active'
  );

  if not found or not exists (
    select 1 from public.leases l join public.units u on u.id = l.unit_id
      join public.properties p on p.id = u.property_id
    where l.id = replacement_id and l.unit_id = p_unit_id and l.tenant_id = p_tenant_id
      and l.landlord_id = owner_id and l.status = 'active' and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null and p.landlord_id = owner_id
  ) or not exists (
    select 1 from public.leases where id = p_expected_lease_id and status = 'terminated'
  ) then
    raise exception 'Could not verify the replacement. No changes were saved.' using errcode = '23514';
  end if;
  return replacement_id;
end;
$$;

revoke all on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) from public, anon, authenticated, service_role;
grant execute on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;

-- Preserve unit rent on non-financial edits. Existing unit and lease amounts stay unchanged.
begin;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner_id uuid;
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  -- Older clients can submit zero when the rent was omitted from their query.
  if old.monthly_rent is distinct from new.monthly_rent then
    owner_id := mushavo_private.unit_owner(old.id);
    if (
      public.property_unit_permission_allowed('can_view_payments', owner_id)
      or public.property_unit_permission_allowed('can_view_finance', owner_id)
      or public.property_unit_permission_allowed('can_verify_payments', owner_id)
    ) is not true then
      raise exception 'Financial access is required to change unit rent. Refresh the unit and try again.'
        using errcode = '42501';
    end if;
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not (
    public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id))
    or (
      pg_trigger_depth() > 1
      and public.property_unit_permission_allowed('can_terminate_leases', mushavo_private.unit_owner(old.id))
      and (public.staff_can_access_unit(old.id) or public.management_can_access_unit(old.id))
      and not exists (select 1 from public.leases l where l.unit_id = old.id and l.status = 'active')
    )
  ) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

revoke execute on function public.enforce_unit_update_permissions() from public, anon, authenticated;

commit;

-- 20261215150000_atomic_admin_countries.sql
begin;

-- A profile's primary country and its assignment rows both grant access.
-- Save the two together with the caller's existing row policies.
create or replace function public.save_admin_staff_countries(
  p_staff_id uuid, p_full_name text, p_email text, p_phone text,
  p_country_ids uuid[], p_expected_country_ids uuid[]
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  prior_primary uuid;
  prior_ids uuid[];
  requested_ids uuid[];
begin
  if public.is_super_admin() is not true or public.my_account_access_state() is distinct from 'active' then
    raise insufficient_privilege using message = 'An active super administrator is required.';
  end if;
  if public.has_recent_sign_in() is not true then
    raise sqlstate 'PT403' using message = 'Please sign in with your password again to continue.';
  end if;

  if nullif(btrim(p_full_name), '') is null or nullif(btrim(p_email), '') is null
     or cardinality(p_country_ids) is null or cardinality(p_country_ids) = 0
     or array_ndims(p_country_ids) <> 1 or p_country_ids[1] is null
     or p_expected_country_ids is null then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  -- Serialize edits to this member and reject an out-of-date selection.
  select country_id into prior_primary from public.profiles
    where id = p_staff_id and role = 'admin_staff' and archived_at is null for update;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;
  prior_ids := array(
    select country_id from public.admin_staff_country_assignments where staff_profile_id = p_staff_id
    union select prior_primary where prior_primary is not null
    order by 1
  );
  if prior_ids is distinct from array(select unnest(p_expected_country_ids) order by 1) then
    raise exception 'Country assignments changed. Refresh and review them before saving.' using errcode = '40001';
  end if;

  requested_ids := array(
    select id from public.countries where id = any(p_country_ids) and archived_at is null
    order by id for share
  );
  if cardinality(requested_ids) <> cardinality(p_country_ids) then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  update public.profiles
    set full_name = btrim(p_full_name), email = btrim(p_email), phone = coalesce(btrim(p_phone), ''),
        country_id = p_country_ids[1]
    where id = p_staff_id and role = 'admin_staff' and archived_at is null;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;

  -- Keep attribution and timestamps for countries that were not changed.
  delete from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id and country_id <> all(requested_ids);
  insert into public.admin_staff_country_assignments (staff_profile_id, country_id, assigned_by)
    select p_staff_id, id, auth.uid() from unnest(requested_ids) as requested(id)
    on conflict (staff_profile_id, country_id) do nothing;
  if requested_ids is distinct from array(
    select country_id from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id order by country_id
  ) then
    raise exception 'Could not verify country assignments. No changes were saved.' using errcode = '23514';
  end if;
  return p_staff_id;
end;
$$;

revoke all on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;

-- A unit may have multiple tenancies. Enforce comparison scope after the
-- inspection RPC has resolved the lease and tenant, including on revisions.
begin;

create or replace function public.guard_inspection_comparison()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.lease_id, old.tenant_id)
      is distinct from (new.unit_id, new.lease_id, new.tenant_id) then
    -- Preserve ON DELETE SET NULL for unsigned records when a tenancy is removed.
    if pg_trigger_depth() > 1 and (new.lease_id is null or new.tenant_id is null)
        and new.compared_to_inspection_id is not distinct from old.compared_to_inspection_id then
      new.compared_to_inspection_id := null;
      return new;
    end if;
    -- A move-in cannot change tenancy underneath another report that cites it.
    if exists (
      select 1 from public.property_inspections citing
      where citing.compared_to_inspection_id = old.id
        and (citing.unit_id, citing.lease_id, citing.tenant_id)
          is distinct from (new.unit_id, new.lease_id, new.tenant_id)
    ) then
      raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
    end if;
  end if;
  if new.compared_to_inspection_id is null then
    return new;
  end if;
  if exists (
    select 1 from public.property_inspections compared
    where compared.id = new.compared_to_inspection_id
      and compared.id <> new.id
      and compared.unit_id = new.unit_id
      and compared.lease_id = new.lease_id
      and compared.tenant_id = new.tenant_id
  ) then
    return new;
  end if;

  -- A revision can inherit a legacy comparison from a signed report.
  -- Keep the original immutable and start that revision with no comparison.
  if tg_op = 'INSERT' and new.revises_inspection_id is not null and exists (
    select 1 from public.property_inspections original
    where original.id = new.revises_inspection_id
      and original.tenant_signed_at is not null
      and original.compared_to_inspection_id = new.compared_to_inspection_id
  ) then
    new.compared_to_inspection_id := null;
    return new;
  end if;

  raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
end;
$$;

revoke execute on function public.guard_inspection_comparison() from public, anon, authenticated;
drop trigger if exists property_inspections_comparison_guard on public.property_inspections;
create trigger property_inspections_comparison_guard
  before insert or update of compared_to_inspection_id, unit_id, lease_id, tenant_id
  on public.property_inspections
  for each row execute function public.guard_inspection_comparison();

commit;

-- A manager can have permission for multiple landlords at once. Validate the
-- stored association independently of those permissions. Existing repairs are
-- untouched, including historical requests without a linked lease.
begin;

create or replace function mushavo_private.check_repair_owner()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- A second tab can finish uploading after the first has registered its photo.
    -- Check the locked row and keep the winner, even if both clients saw an empty path.
    if coalesce(nullif(old.photo_path, ''), nullif(old.photo_url, '')) is not null
       and (new.photo_path is distinct from old.photo_path or new.photo_url is distinct from old.photo_url) then
      raise exception 'Refresh the saved request before attaching another photo.' using errcode = '23514';
    end if;
    -- An existing repair can still be serviced after the tenancy ends.
    if new.unit_id is not distinct from old.unit_id and new.landlord_id is not distinct from old.landlord_id
       and new.lease_id is not distinct from old.lease_id then
      return new;
    end if;
  end if;

  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id)
     or (new.lease_id is not null and not exists (
       select 1 from public.leases l
       where l.id = new.lease_id and l.unit_id = new.unit_id
         and l.landlord_id = new.landlord_id and l.status = 'active'
     )) then
    raise exception 'The repair must match the unit and landlord, with a current lease if one is supplied.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_repair_owner() from public, anon, authenticated;
drop trigger if exists maintenance_owner_scope_check on public.maintenance_requests;
create trigger maintenance_owner_scope_check after insert or update of unit_id, landlord_id, lease_id, photo_path, photo_url
  on public.maintenance_requests for each row execute function mushavo_private.check_repair_owner();

commit;

-- Keep calendar-only history intact. No time or time zone was recorded on those dates.
begin;

alter table public.property_inspections add column if not exists scheduled_at timestamptz;

create or replace function mushavo_private.guard_inspection_appointment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.revises_inspection_id is not null then
      select original.scheduled_at into new.scheduled_at
        from public.property_inspections original where original.id = new.revises_inspection_id;
    end if;
  elsif old.scheduled_at is not null and new.scheduled_at is not distinct from old.scheduled_at
      and new.scheduled_for is distinct from old.scheduled_for then
    -- A date-only client cannot knowingly reschedule a timed appointment.
    raise exception 'Inspection changed. Refresh before changing the appointment.';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.guard_inspection_appointment() from public, anon, authenticated, service_role;
drop trigger if exists property_inspections_appointment_guard on public.property_inspections;
create trigger property_inspections_appointment_guard before insert or update of scheduled_for
  on public.property_inspections for each row execute function mushavo_private.guard_inspection_appointment();

-- Older installations use timestamptz for scheduled_for, while fresh installations
-- use date. Keep date coercions at UTC midnight even when called from another zone.
-- This is function-local. The original signature, grants and records do not change.
alter function public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz)
  set timezone = 'UTC';

-- The extra required argument distinguishes this call from the old PostgREST route.
-- Reuse the versioned save for authorization, tenancy, comparison and stale-write checks.
create or replace function public.save_inspection_version(
  p_inspection_id uuid, p_unit_id uuid, p_inspection_type text, p_status text, p_scheduled_for timestamptz,
  p_inspected_at timestamptz, p_compared_to_inspection_id uuid, p_meter_readings jsonb, p_room_conditions jsonb,
  p_summary_notes text, p_deposit_deduction_amount numeric, p_deposit_deduction_notes text,
  p_expected_updated_at timestamptz, p_scheduled_date date
) returns public.property_inspections language plpgsql security definer
set search_path = '' set timezone = 'UTC' as $$
declare
  saved public.property_inspections;
  prior_date date;
begin
  if p_scheduled_for is not null and (p_scheduled_date is null or not isfinite(p_scheduled_for) or
    p_scheduled_date not between (p_scheduled_for at time zone 'UTC' - interval '12 hours')::date
                             and (p_scheduled_for at time zone 'UTC' + interval '14 hours')::date) then
    raise exception 'Invalid inspection appointment.';
  end if;

  -- Preserve the calendar day until the versioned save has locked and checked the row.
  if p_inspection_id is not null then
    select scheduled_for into prior_date from public.property_inspections where id=p_inspection_id;
  end if;
  saved := public.save_inspection_version(
    p_inspection_id, p_unit_id, p_inspection_type, p_status, prior_date, p_inspected_at,
    p_compared_to_inspection_id, p_meter_readings, p_room_conditions, p_summary_notes,
    p_deposit_deduction_amount, p_deposit_deduction_notes, p_expected_updated_at);

  -- An unchanged instant retains its original calendar day even when edited in another zone.
  if saved.scheduled_at is distinct from p_scheduled_for or
      (p_scheduled_for is null and saved.scheduled_for is distinct from p_scheduled_date) then
    update public.property_inspections set scheduled_for=p_scheduled_date, scheduled_at=p_scheduled_for
      where id=saved.id returning * into saved;
  end if;
  return saved;
end;
$$;

revoke all on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  from public, anon, authenticated, service_role;
grant execute on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  to authenticated;
notify pgrst, 'reload schema';

commit;

-- New personal staff invitations need the same property choice as pending edits.
-- The existing capacity policy still applies. Leave previously issued links intact.
begin;

create or replace function mushavo_private.check_personal_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
  portfolio jsonb := coalesce(new.metadata -> 'all_properties', 'false'::jsonb);
begin
  if jsonb_typeof(portfolio) <> 'boolean' or jsonb_typeof(ids) <> 'array'
     or (portfolio = 'false'::jsonb and ids = '[]'::jsonb) then
    raise exception 'Select at least one property, or choose All properties.' using errcode = '23514';
  end if;
  if exists (
    select from jsonb_array_elements_text(ids) requested(id)
    where not exists (
      select from public.properties p where p.id = requested.id::uuid
        and p.landlord_id = new.landlord_id and p.archived_at is null
    )
  ) then
    raise exception 'Select active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_personal_staff_invite_scope() from public, anon, authenticated;
drop trigger if exists personal_staff_invite_scope on public.invite_tokens;
create trigger personal_staff_invite_scope before insert on public.invite_tokens
for each row when (current_user = 'authenticated' and new.role = 'staff' and new.landlord_id is not null)
execute function mushavo_private.check_personal_staff_invite_scope();

commit;

-- Operating currencies and USD-only platform billing.
begin;

-- A default is a suggestion for new records. It never converts or backfills amounts.
alter table public.profiles add column if not exists default_currency_code text;
alter table public.management_companies add column if not exists default_currency_code text;
alter table public.units add column if not exists currency_code text;
alter table public.leases add column if not exists currency_code text;
alter table public.payments add column if not exists currency_code text;
alter table public.payment_submissions add column if not exists currency_code text;
alter table public.maintenance_requests add column if not exists currency_code text;
alter table public.maintenance_quotes alter column currency_code drop default;
alter table public.partner_payments add column if not exists currency_code text;
alter table public.partner_reconciliations add column if not exists currency_code text;

-- The ledger supports two decimal places. Keep this list aligned with operatingCurrencyOptions.
create or replace function mushavo_private.operating_currency_allowed(code text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(code = any(string_to_array('AED AFN ALL AMD AOA ARS AUD AWG AZN BAM BBD BDT BIF BMD BND BOB BRL BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HRK HTG HUF IDR ILS INR IQD IRR ISK JMD JPY KES KGS KHR KMF KPW KRW KYD KZT LAK LBP LKR LRD LSL MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SYP SZL THB TJS TMT TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XCG XOF XPF YER ZAR ZMW ZWG',' ')),false)
$$;
revoke all on function mushavo_private.operating_currency_allowed(text) from public,anon,authenticated;

-- Admin profile editing and company status changes cannot silently change a customer's preference.
create or replace function mushavo_private.protect_currency_preference()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
    ((tg_op = 'INSERT' and new.default_currency_code is not null) or
     (tg_op = 'UPDATE' and new.default_currency_code is distinct from old.default_currency_code)) then
    raise exception 'Change your own default currency in Settings.' using errcode='42501';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.protect_currency_preference() from public,anon,authenticated;
drop trigger if exists protect_currency_preference on public.profiles;
create trigger protect_currency_preference before insert or update of default_currency_code on public.profiles
for each row execute function mushavo_private.protect_currency_preference();
drop trigger if exists protect_currency_preference on public.management_companies;
create trigger protect_currency_preference before insert or update of default_currency_code on public.management_companies
for each row execute function mushavo_private.protect_currency_preference();

-- The caller supplies no target id. A company preference belongs to the company, including its staff.
create or replace function public.set_operating_currency(p_currency_code text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  actor public.profiles%rowtype;
begin
  if not mushavo_private.operating_currency_allowed(p_currency_code) then
    raise exception 'Choose a supported currency.' using errcode='23514';
  end if;
  select * into actor from public.profiles where id=auth.uid() and archived_at is null
    and access_suspended_at is null for update;
  if not found or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Account unavailable.' using errcode='42501';
  end if;
  if public.has_recent_sign_in() is not true then
    raise exception 'Sign in again to change your currency.' using errcode='42501';
  end if;
  if actor.role='management_leader' then
    update public.management_companies set default_currency_code=p_currency_code
      where leader_profile_id=actor.id and archived_at is null
        and access_suspended_at is null and subscription_status <> 'suspended';
  elsif actor.role='landlord' or (actor.role='staff' and actor.staff_type='freelancer'
        and actor.staff_subscription_status <> 'suspended') then
    update public.profiles set default_currency_code=p_currency_code where id=actor.id;
  else
    raise exception 'Only account owners can change the default currency.' using errcode='42501';
  end if;
  if not found then raise exception 'Account unavailable.' using errcode='42501'; end if;
  return p_currency_code;
end;
$$;
revoke all on function public.set_operating_currency(text) from public,anon,authenticated;
grant execute on function public.set_operating_currency(text) to authenticated;

-- No price is converted. A new rental record gets its denomination from the original
-- agreement or property, even if submitted from a tenant's device or by delegated staff.
create or replace function mushavo_private.record_operating_currency()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  code text;
begin
  if tg_op = 'UPDATE' then
    -- A deliberately revised asking price is a new amount, independent of signed leases.
    if tg_table_name='units' then
      if new.monthly_rent is distinct from old.monthly_rent then
        select coalesce(owner.default_currency_code,'USD') into code from public.properties p
          join public.profiles owner on owner.id=p.landlord_id where p.id=new.property_id;
        if new.currency_code is distinct from code then
          raise exception 'Review the asking rent in the current landlord currency.' using errcode='23514';
        end if;
        return new;
      end if;
    end if;
    if new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded currency cannot be changed.' using errcode='23514';
    end if;
    if tg_table_name='units' then
      if old.property_id is not distinct from new.property_id then return new; end if;
    elsif tg_table_name='leases' or tg_table_name='maintenance_requests' then
      if old.unit_id is not distinct from new.unit_id then return new; end if;
    elsif tg_table_name='maintenance_quotes' then
      if old.maintenance_request_id is not distinct from new.maintenance_request_id then return new; end if;
    elsif tg_table_name in ('payments','payment_submissions') then
      if old.lease_id is not distinct from new.lease_id then return new; end if;
    else return new;
    end if;
  end if;
  if tg_table_name = 'units' then
    select coalesce(owner.default_currency_code,'USD') into code from public.properties p
      join public.profiles owner on owner.id=p.landlord_id where p.id=new.property_id;
  elsif tg_table_name in ('leases','maintenance_requests') then
    select coalesce(owner.default_currency_code,'USD') into code from public.units u
      join public.properties p on p.id=u.property_id join public.profiles owner on owner.id=p.landlord_id
      where u.id=new.unit_id;
  elsif tg_table_name='maintenance_quotes' then
    select coalesce(r.currency_code,owner.default_currency_code,'USD') into code
      from public.maintenance_requests r join public.profiles owner on owner.id=r.landlord_id
      where r.id=new.maintenance_request_id;
  elsif tg_table_name in ('payments','payment_submissions') then
    select l.currency_code into code from public.leases l where l.id=new.lease_id;
  elsif new.partner_type='ipm' then
    select coalesce(p.default_currency_code,'USD') into code
      from public.profiles p where p.id=new.partner_staff_id;
  else
    select coalesce(c.default_currency_code,'USD') into code
      from public.management_companies c where c.id=new.management_company_id;
  end if;
  if code is not null and not mushavo_private.operating_currency_allowed(code) then
    raise exception 'Choose a supported currency.' using errcode='23514';
  end if;
  if (new.currency_code is not null or tg_op='UPDATE') and code is distinct from new.currency_code then
    raise exception 'The currency must match the account or existing agreement.' using errcode='23514';
  end if;
  new.currency_code := code;
  return new;
end;
$$;
revoke all on function mushavo_private.record_operating_currency() from public,anon,authenticated;
drop trigger if exists record_operating_currency on public.maintenance_quotes;
create trigger record_operating_currency before insert or update of currency_code,maintenance_request_id on public.maintenance_quotes
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.units;
create trigger record_operating_currency before insert or update of currency_code,property_id,monthly_rent on public.units
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.leases;
create trigger record_operating_currency before insert or update of currency_code,unit_id on public.leases
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.payments;
create trigger record_operating_currency before insert or update of currency_code,lease_id on public.payments
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.payment_submissions;
create trigger record_operating_currency before insert or update of currency_code,lease_id on public.payment_submissions
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.maintenance_requests;
create trigger record_operating_currency before insert or update of currency_code,unit_id on public.maintenance_requests
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.partner_payments;
create trigger record_operating_currency before insert or update of currency_code on public.partner_payments
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.partner_reconciliations;
create trigger record_operating_currency before insert or update of currency_code on public.partner_reconciliations
for each row execute function mushavo_private.record_operating_currency();

-- This overload also verifies the denomination reviewed by the user. A stale draft
-- rolls back both the new tenancy and the termination, using the original permission checks.
create or replace function public.replace_unit_tenant(
  p_unit_id uuid, p_expected_lease_id uuid, p_tenant_id uuid,
  p_start_date date, p_end_date date, p_monthly_rent numeric,
  p_deposit_amount numeric, p_deposit_paid boolean, p_currency_code text
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  replacement uuid;
begin
  replacement := public.replace_unit_tenant(p_unit_id,p_expected_lease_id,p_tenant_id,
    p_start_date,p_end_date,p_monthly_rent,p_deposit_amount,p_deposit_paid);
  if not exists(select from public.leases where id=replacement and currency_code=p_currency_code) then
    raise exception 'The account currency changed. Review the amounts before continuing.' using errcode='23514';
  end if;
  return replacement;
end;
$$;
revoke all on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean,text) to authenticated;

-- Preserve the original visibility rules and add the currency alongside each amount.
drop function if exists public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text);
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
  photo_paths text[],
  currency_code text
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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    u.currency_code
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and mushavo_private.listing_landlord_available(p.landlord_id)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;
revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public,anon,authenticated;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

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
  photo_paths text[],
  currency_code text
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
    coalesce(ul.photo_paths, '{}'::text[]),
    u.currency_code
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and public.crm_can_access_property(p.id)
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

drop function if exists public.get_ended_lease_rent();
create or replace function public.get_ended_lease_rent()
returns table (
  lease_id uuid, tenant_id uuid, tenant_name text, property_name text, unit_number text,
  period_start date, charged numeric, verified_paid numeric, submitted numeric,
  amount_pending numeric, review_reason text, currency_code text
)
language sql stable security invoker set search_path = ''
as $$
  with ended as (
    select l.id, l.currency_code, l.tenant_id, l.landlord_id, l.start_date, l.end_date, l.status,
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
    null::date,null::numeric,null::numeric,null::numeric,null::numeric,e.reason,e.currency_code
    from checked e where e.reason is not null
  union all
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,c.period_start,c.amount,c.credited,
    coalesce((select sum(s.amount_claimed) from public.payment_submissions s where s.lease_id=e.id
      and s.tenant_id=e.tenant_id and s.payment_purpose='rent' and s.status='pending'
      and date_trunc('month',s.rent_period_start)=date_trunc('month',c.period_start)),0),
    c.amount-c.credited,null::text,e.currency_code
    from checked e join balances c on c.lease_id=e.id where e.reason is null and c.amount>c.credited
$$;
revoke all on function public.get_ended_lease_rent() from public,anon,authenticated;
grant execute on function public.get_ended_lease_rent() to authenticated;

-- USD platform billing begins. Preserve past amounts, original-currency refunds and receipt classification.
create or replace function mushavo_private.require_platform_usd()
returns trigger language plpgsql set search_path = '' as $$
declare
  code text;
begin
  if tg_table_name in ('platform_payments', 'pricing_plans') then
    code := new.currency_code;
    if tg_op = 'UPDATE' and old.currency_code is distinct from 'USD' then
      raise exception 'Legacy prices cannot be relabelled. Use a new USD plan key.' using errcode = '23514';
    end if;
  else
    code := new.currency;
    if tg_op = 'UPDATE' and old.currency is distinct from new.currency then
      raise exception 'The original billing currency cannot be changed.' using errcode = '23514';
    end if;
  end if;
  if code is distinct from 'USD' then
    raise exception 'Mushavo platform fees must be billed and paid in USD.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.require_platform_usd() from public, anon, authenticated;

-- Apply this to prices, not to country currencies, rents, repairs or partner fees.
drop trigger if exists platform_plan_usd on public.pricing_plans;
create trigger platform_plan_usd
before insert or update of currency_code, monthly_amount, yearly_amount, custom_price_label
on public.pricing_plans for each row execute function mushavo_private.require_platform_usd();

-- Includes renewals and acceptance of any outstanding offer issued before the change.
drop trigger if exists platform_quote_usd on mushavo_private.billing_quotes;
create trigger platform_quote_usd before insert or update of currency, accepted_at, paid_at
on mushavo_private.billing_quotes for each row execute function mushavo_private.require_platform_usd();

drop trigger if exists platform_billing_payment_usd on mushavo_private.billing_payments;
create trigger platform_billing_payment_usd before insert or update of currency
on mushavo_private.billing_payments for each row execute function mushavo_private.require_platform_usd();

-- The existing currency guard continues to protect receipts on edit. Apply USD on creation only.
drop trigger if exists platform_receipt_usd on public.platform_payments;
create trigger platform_receipt_usd before insert
on public.platform_payments for each row execute function mushavo_private.require_platform_usd();
-- USD platform billing ends.

notify pgrst, 'reload schema';
commit;

-- 20261216150000_property_markets.sql
-- Property locations and optional currency choices. Registration and billing stay on the account.
begin;

alter table public.properties add column if not exists country_id uuid references public.countries(id);
alter table public.properties add column if not exists currency_code text;
create index if not exists properties_country_id_idx on public.properties(country_id);
-- Use the previous market only for buildings without a location. Do not guess when registration is missing.
update public.properties p set country_id = owner.country_id
from public.profiles owner where owner.id = p.landlord_id and p.country_id is null and owner.country_id is not null;

-- An explicit choice is distinct from a stale draft that expected the old account default.
alter table public.partner_payments add column if not exists currency_override boolean not null default false;
alter table public.partner_reconciliations add column if not exists currency_override boolean not null default false;

create or replace function mushavo_private.landlord_multi_country(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.landlord_subscriptions s join public.profiles owner on owner.id = s.landlord_id
    where owner.id = p_landlord_id and owner.role = 'landlord'
      and owner.archived_at is null and owner.access_suspended_at is null
      and owner.staff_subscription_status <> 'suspended' and s.access_suspended_at is null
      and s.status = 'active' and s.subscription_plan in ('starter','growth','portfolio','standard','custom')
      and (s.expires_at at time zone 'UTC')::date >= (now() at time zone 'UTC')::date
  )
$$;
revoke all on function mushavo_private.landlord_multi_country(uuid) from public,anon,authenticated;

-- An authorized manager sees only the settings needed for this portfolio. Never infer
-- the owner's plan, registration or currency from the signed-in manager's account.
create or replace function public.property_market_settings(p_landlord_id uuid)
returns table(country_id uuid, default_currency_code text, multi_country boolean)
language sql stable security definer set search_path = '' as $$
  select owner.country_id, coalesce(owner.default_currency_code,'USD'),
         mushavo_private.landlord_multi_country(owner.id)
  from public.profiles owner
  where owner.id = p_landlord_id and owner.role = 'landlord' and owner.archived_at is null
    and public.my_account_access_state() = 'active'
    and public.property_unit_permission_allowed('can_view_properties', owner.id)
$$;
revoke all on function public.property_market_settings(uuid) from public,anon,authenticated;
grant execute on function public.property_market_settings(uuid) to authenticated;

-- The rates service calls this under the user's own JWT, never with a caller-supplied account ID.
create or replace function public.can_use_currency_rates()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.profiles actor
    where actor.id = auth.uid() and public.my_account_access_state() = 'active'
      and (
        (actor.role = 'landlord' and mushavo_private.landlord_multi_country(actor.id))
        or (actor.role = 'staff' and actor.staff_type = 'freelancer' and actor.staff_subscription_status = 'active')
        or (actor.role = 'management_leader' and exists (
          select from public.management_companies c
          where c.leader_profile_id = actor.id and c.subscription_status = 'active'
        ))
      )
  )
$$;
revoke all on function public.can_use_currency_rates() from public,anon,authenticated;
grant execute on function public.can_use_currency_rates() to authenticated;

create or replace function mushavo_private.guard_property_market()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  registered uuid;
  api_write boolean := current_setting('role',true) in ('authenticated','anon')
                       or session_user in ('authenticated','anon');
  restoring boolean := tg_op = 'UPDATE' and old.archived_at is not null and new.archived_at is null;
begin
  if tg_op = 'UPDATE' then
    if old.landlord_id is distinct from new.landlord_id then
      raise exception 'A property cannot change owners here.' using errcode = '42501';
    end if;
    -- After a downgrade, keep the original location and amounts intact on unrelated edits.
    if old.country_id is not distinct from new.country_id and old.currency_code is not distinct from new.currency_code then
      if not restoring then return new; end if;
    elsif api_write and not public.property_unit_permission_allowed('can_edit_properties',old.landlord_id) then
      raise exception 'Missing permission to edit property settings.' using errcode = '42501';
    end if;
  end if;

  select owner.country_id into registered from public.profiles owner
    where owner.id = new.landlord_id and owner.role = 'landlord' for share;
  if not found then raise exception 'Select a landlord.' using errcode = '42501'; end if;
  -- Older clients omit the country entirely. They can create only in the registered market.
  if tg_op = 'INSERT' and new.country_id is null then new.country_id := registered; end if;
  if new.country_id is null then
    if api_write or tg_op = 'UPDATE' then
      raise exception 'A registered country or property country is required.' using errcode = '42501';
    end if;
  elsif not exists(select from public.countries c where c.id = new.country_id and c.archived_at is null) then
    raise exception 'Choose an available property country.' using errcode = '23514';
  end if;

  if new.country_id is distinct from registered or new.currency_code is not null then
    perform 1 from public.landlord_subscriptions s where s.landlord_id = new.landlord_id for share;
    if not mushavo_private.landlord_multi_country(new.landlord_id) then
      raise exception 'Upgrade the landlord plan to use multiple countries or property currencies.' using errcode = '42501';
    end if;
    if new.currency_code is not null and not mushavo_private.operating_currency_allowed(new.currency_code) then
      raise exception 'Choose a supported property currency.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_property_market() from public,anon,authenticated;
drop trigger if exists guard_property_market on public.properties;
create trigger guard_property_market before insert or update of landlord_id,country_id,currency_code,archived_at
on public.properties for each row execute function mushavo_private.guard_property_market();

-- Only the building, units and their CRM follow the property market. A market assignment
-- does not grant access to a landlord's profile, subscriptions or billing in another country.
drop policy if exists "properties admin staff country read" on public.properties;
create policy "properties admin staff country read" on public.properties for select to authenticated
using (public.is_admin_staff_for_country(country_id));

create or replace function public.admin_staff_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select from public.properties p
    where p.id = p_property_id and public.is_admin_staff_for_country(p.country_id))
$$;

-- Inspections contain private tenant and lease evidence. The building's market alone
-- must never give additional operators access to those records, files or actions.
create or replace function public.can_access_inspection(p_inspection_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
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
     or (public.admin_staff_can_access_unit(inspection_row.unit_id)
         and public.admin_staff_can_access_landlord(inspection_row.landlord_id))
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

create or replace function public.can_create_inspection_for_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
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
        or (public.admin_staff_can_access_unit(u.id) and public.admin_staff_can_access_landlord(p.landlord_id))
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
            or public.management_permission_flag('can_manage_maintenance', p.landlord_id)
            or public.management_permission_flag('can_create_maintenance', p.landlord_id)
            or public.management_permission_flag('can_add_resolution_notes', p.landlord_id)
            or public.management_permission_flag('can_edit_units', p.landlord_id)
          )
        )
      )
  )
$$;

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  select p.landlord_id, p.country_id into property_landlord, property_country
    from public.properties p where p.id = p_property_id;
  if property_landlord is null then return false; end if;
  role_value := public.current_profile_role();
  if public.is_super_admin() or auth.uid() = property_landlord then return true; end if;
  if role_value = 'admin_staff' then return public.is_admin_staff_for_country(property_country); end if;
  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;
  if role_value in ('management_leader','management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;
  return false;
end;
$$;

-- Preserve only what a legacy listing displayed. Do not reinterpret a missing
-- currency as the new country's currency, or write an inferred code into the ledger.
create table if not exists mushavo_private.legacy_listing_currencies (
  unit_id uuid primary key references public.units(id) on delete cascade,
  currency_code text
);
alter table mushavo_private.legacy_listing_currencies enable row level security;
revoke all on table mushavo_private.legacy_listing_currencies from public,anon,authenticated;
insert into mushavo_private.legacy_listing_currencies(unit_id,currency_code)
select u.id,c.currency_code from public.units u
join public.properties p on p.id = u.property_id
left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null and ul.property_id = p.id
left join public.countries c on c.id = coalesce(ul.country_id,p.country_id) and c.archived_at is null
where u.currency_code is null
on conflict (unit_id) do nothing;

-- Existing listing and lead writers include a country snapshot. Always derive it from
-- the building, even on an older client. Serialize new snapshots with a location edit.
create or replace function mushavo_private.capture_property_market()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  select p.country_id into new.country_id from public.properties p
    where p.id = new.property_id and p.landlord_id = new.landlord_id for share;
  if not found then raise exception 'The property and landlord must match.' using errcode = '23514'; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.capture_property_market() from public,anon,authenticated;

create or replace function mushavo_private.sync_property_market()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.unit_listings set country_id = new.country_id
    where property_id = new.id and landlord_id = new.landlord_id and country_id is distinct from new.country_id;
  update public.listing_leads set country_id = new.country_id
    where property_id = new.id and landlord_id = new.landlord_id and country_id is distinct from new.country_id;
  update public.viewing_requests set country_id = new.country_id
    where property_id = new.id and landlord_id = new.landlord_id and country_id is distinct from new.country_id;
  return new;
end;
$$;
revoke all on function mushavo_private.sync_property_market() from public,anon,authenticated;
drop trigger if exists sync_property_market on public.properties;
create trigger sync_property_market after update of country_id on public.properties
for each row when (old.country_id is distinct from new.country_id)
execute function mushavo_private.sync_property_market();

do $$
declare t text;
begin
  foreach t in array array['unit_listings','listing_leads','viewing_requests'] loop
    execute format('drop trigger if exists capture_property_market on public.%I',t);
    execute format('create trigger capture_property_market before insert or update of property_id,landlord_id,country_id
      on public.%I for each row execute function mushavo_private.capture_property_market()',t);
    execute format('update public.%I row_data set country_id = p.country_id from public.properties p
      where row_data.property_id = p.id and row_data.landlord_id = p.landlord_id
        and p.country_id is not null and row_data.country_id is distinct from p.country_id',t);
  end loop;
end;
$$;

-- Public searches and the listing manager both read the property's country directly.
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
  photo_paths text[],
  currency_code text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ul.id,
    p.country_id,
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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    coalesce(u.currency_code, legacy.currency_code, 'XXX')
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.countries c on c.id = p.country_id
  where ul.status = 'published'
    and mushavo_private.listing_landlord_available(p.landlord_id)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or p.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;
revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public,anon,authenticated;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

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
  photo_paths text[],
  currency_code text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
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
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX')
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and public.crm_can_access_property(p.id)
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

-- New monetary records use an eligible property's override. Existing leases,
-- requests, payments and historical asking prices never change denomination.
create or replace function mushavo_private.property_currency(p_property_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(case when p.currency_code is not null and mushavo_private.landlord_multi_country(p.landlord_id)
                  then p.currency_code end, owner.default_currency_code, 'USD')
  from public.properties p join public.profiles owner on owner.id = p.landlord_id
  where p.id = p_property_id
$$;
revoke all on function mushavo_private.property_currency(uuid) from public,anon,authenticated;

-- Computed field for PostgREST. Re-read the property by ID, including access checks,
-- so a forged composite value cannot reveal another landlord's default.
create or replace function public.effective_currency_code(public.properties)
returns text language sql stable security definer set search_path = '' as $$
  select mushavo_private.property_currency(p.id)
  from public.properties p
  where p.id = ($1).id and p.archived_at is null and public.my_account_access_state() = 'active'
    and (public.crm_can_access_property(p.id,'can_view_properties') or public.tenant_can_access_property(p.id))
$$;
revoke all on function public.effective_currency_code(public.properties) from public,anon,authenticated;
grant execute on function public.effective_currency_code(public.properties) to authenticated;

create or replace function mushavo_private.record_operating_currency()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  code text;
begin
  if tg_op = 'UPDATE' then
    -- A deliberately revised asking price is a new amount, independent of signed leases.
    if tg_table_name='units' then
      if new.monthly_rent is distinct from old.monthly_rent then
        code := mushavo_private.property_currency(new.property_id);
        if new.currency_code is distinct from code then
          raise exception 'Review the asking rent in the current property currency.' using errcode='23514';
        end if;
        return new;
      end if;
    end if;
    if new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded currency cannot be changed.' using errcode='23514';
    end if;
    if tg_table_name='units' then
      if old.property_id is not distinct from new.property_id then return new; end if;
    elsif tg_table_name='leases' or tg_table_name='maintenance_requests' then
      if old.unit_id is not distinct from new.unit_id then return new; end if;
    elsif tg_table_name='maintenance_quotes' then
      if old.maintenance_request_id is not distinct from new.maintenance_request_id then return new; end if;
    elsif tg_table_name in ('payments','payment_submissions') then
      if old.lease_id is not distinct from new.lease_id then return new; end if;
    else
      if new.currency_override is distinct from old.currency_override
        or new.partner_type is distinct from old.partner_type
        or new.partner_staff_id is distinct from old.partner_staff_id
        or new.management_company_id is distinct from old.management_company_id then
        raise exception 'The original partner and currency choice cannot be changed.' using errcode='23514';
      end if;
      return new;
    end if;
  end if;
  if tg_table_name = 'units' then
    code := mushavo_private.property_currency(new.property_id);
  elsif tg_table_name in ('leases','maintenance_requests') then
    select mushavo_private.property_currency(u.property_id) into code from public.units u where u.id=new.unit_id;
  elsif tg_table_name='maintenance_quotes' then
    select coalesce(r.currency_code,mushavo_private.property_currency(u.property_id)) into code
      from public.maintenance_requests r join public.units u on u.id=r.unit_id
      where r.id=new.maintenance_request_id;
  elsif tg_table_name in ('payments','payment_submissions') then
    select l.currency_code into code from public.leases l where l.id=new.lease_id;
  elsif new.currency_override then
    -- Partner fees belong to the manager. Existing RLS still checks the contract and entry permission.
    if public.my_account_access_state() is distinct from 'active'
       or not (
         (new.partner_type='ipm' and new.partner_staff_id=auth.uid() and public.can_use_currency_rates())
         or (new.partner_type='pmc' and exists (
           select from public.management_companies c
           where c.id=new.management_company_id and c.subscription_status='active'
             and c.archived_at is null and c.access_suspended_at is null
             and (c.subscription_expires_at is null or c.subscription_expires_at >= (now() at time zone 'UTC')::date)
             and (c.leader_profile_id=auth.uid() or public.is_management_staff_for_company(c.id))
         ))
       ) then
      raise exception 'An active partner plan is required for a currency override.' using errcode='42501';
    end if;
    if not mushavo_private.operating_currency_allowed(new.currency_code) then
      raise exception 'Choose a supported currency.' using errcode='23514';
    end if;
    code := new.currency_code;
  elsif new.partner_type='ipm' then
    select coalesce(p.default_currency_code,'USD') into code
      from public.profiles p where p.id=new.partner_staff_id;
  else
    select coalesce(c.default_currency_code,'USD') into code
      from public.management_companies c where c.id=new.management_company_id;
  end if;
  if code is not null and not mushavo_private.operating_currency_allowed(code) then
    raise exception 'Choose a supported currency.' using errcode='23514';
  end if;
  if (new.currency_code is not null or tg_op='UPDATE') and code is distinct from new.currency_code then
    raise exception 'The currency must match the account or existing agreement.' using errcode='23514';
  end if;
  new.currency_code := code;
  return new;
end;
$$;
revoke all on function mushavo_private.record_operating_currency() from public,anon,authenticated;
drop trigger if exists record_operating_currency on public.partner_payments;
create trigger record_operating_currency before insert or update of currency_code,currency_override,partner_type,partner_staff_id,management_company_id
on public.partner_payments
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.partner_reconciliations;
create trigger record_operating_currency before insert or update of currency_code,currency_override,partner_type,partner_staff_id,management_company_id
on public.partner_reconciliations
for each row execute function mushavo_private.record_operating_currency();

notify pgrst, 'reload schema';
commit;

-- Share one provider attempt across all accounts, workers, restarts and regions.
begin;

create table if not exists mushavo_private.daily_currency_rates (
  singleton boolean primary key default true check (singleton),
  next_attempt_at timestamptz not null default '-infinity',
  claim_id uuid,
  snapshot jsonb
);
alter table mushavo_private.daily_currency_rates enable row level security;
revoke all on table mushavo_private.daily_currency_rates from public, anon, authenticated, service_role;
-- Reapplying the migration must never reset a reservation or discard a quote.
insert into mushavo_private.daily_currency_rates(singleton) values (true)
  on conflict (singleton) do nothing;

create or replace function public.claim_daily_currency_rates()
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  state mushavo_private.daily_currency_rates%rowtype;
  token uuid;
begin
  -- Read the wall clock after locking. Waiting callers see the committed reservation.
  select * into strict state from mushavo_private.daily_currency_rates where singleton for update;
  if state.next_attempt_at <= clock_timestamp() then
    token := gen_random_uuid();
    -- Reserve before any outbound request. A failed attempt also consumes the window.
    -- The worker discards a delayed claim before this one-minute allowance expires.
    update mushavo_private.daily_currency_rates
       set claim_id = token, next_attempt_at = clock_timestamp() + interval '24 hours 60 seconds'
     where singleton;
  end if;
  return jsonb_build_object('claim_id',token,'snapshot',state.snapshot);
end;
$$;
revoke all on function public.claim_daily_currency_rates() from public, anon, authenticated, service_role;
grant execute on function public.claim_daily_currency_rates() to service_role;

create or replace function public.save_daily_currency_rates(p_claim_id uuid, p_snapshot jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  state mushavo_private.daily_currency_rates%rowtype;
  quoted_at timestamptz;
  rates jsonb;
begin
  select * into strict state from mushavo_private.daily_currency_rates where singleton for update;
  if p_claim_id is null or state.claim_id is distinct from p_claim_id
     or state.next_attempt_at <= clock_timestamp() then
    return 'false'::jsonb;
  end if;

  -- The service may store a single provider snapshot, never a caller-specific payload.
  if jsonb_typeof(p_snapshot) is distinct from 'object' then return 'false'::jsonb; end if;
  rates := p_snapshot->'rates';
  if (p_snapshot - 'asOf' - 'rates') <> '{}'::jsonb
     or jsonb_typeof(p_snapshot->'asOf') is distinct from 'string'
     or (p_snapshot->>'asOf') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{1,6})?Z$'
     or jsonb_typeof(rates) is distinct from 'object' then
    return 'false'::jsonb;
  end if;
  begin
    quoted_at := (p_snapshot->>'asOf')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then
    return 'false'::jsonb;
  end;
  if quoted_at <= clock_timestamp() - interval '48 hours'
     or quoted_at > clock_timestamp() + interval '5 minutes'
     or quoted_at < (state.snapshot->>'asOf')::timestamptz
     or rates->'USD' is distinct from '1'::jsonb
     or (select count(*) from jsonb_object_keys(rates)) not between 2 and 256
     or exists (
       select from jsonb_each(rates) as r
       where r.key !~ '^[A-Z]{3}$'
          or case when jsonb_typeof(r.value) = 'number'
                  then r.value::numeric not between 1e-20 and 1e20 else true end
     ) then
    return 'false'::jsonb;
  end if;

  -- Consume the token once. A slow successful refresh may extend the deadline,
  -- while a failed refresh leaves both the previous quote and the reservation intact.
  update mushavo_private.daily_currency_rates
     set snapshot = p_snapshot, claim_id = null,
         next_attempt_at = greatest(next_attempt_at,clock_timestamp() + interval '24 hours')
   where singleton;
  return 'true'::jsonb;
end;
$$;
revoke all on function public.save_daily_currency_rates(uuid,jsonb) from public, anon, authenticated, service_role;
grant execute on function public.save_daily_currency_rates(uuid,jsonb) to service_role;

notify pgrst, 'reload schema';
commit;

-- One USD catalog uses the existing ZW plan keys. Keep receipt links and original prices.
begin;
lock table public.pricing_plans in share row exclusive mode;

-- Only retire the Malaysian MYR catalog. Replaying this migration leaves retired rows untouched.
update public.pricing_plans set public_active = false
where country_code = 'MY' and currency_code = 'MYR' and public_active;

-- The existing platform_plan_usd trigger enforces USD. This separate guard keeps old
-- clients from creating country-specific catalogs or changing historical plans into current ones.
create or replace function mushavo_private.guard_single_usd_pricing()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if old.country_code = 'MY' and old.currency_code = 'MYR' then
      raise exception 'Retired Malaysian prices are retained for historical receipts.' using errcode = '23514';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' and (old.country_code is distinct from 'ZW' or old.currency_code is distinct from 'USD') then
    raise exception 'Legacy plans cannot be relabelled or published in the USD catalog.' using errcode = '23514';
  end if;
  if new.country_code is distinct from 'ZW' then
    raise exception 'Use the existing USD pricing catalog.' using errcode = '23514';
  end if;

  -- The code is the stable key. Resolve the display name from its country record,
  -- accepting older clients that omit the optional FK, but never a conflicting FK.
  select c.name into new.country_name from public.countries c
  where c.code = 'ZW' and (new.country_id is null or c.id = new.country_id);
  if not found then
    raise exception 'Pricing country does not match the USD catalog.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_single_usd_pricing() from public, anon, authenticated, service_role;
drop trigger if exists guard_single_usd_pricing on public.pricing_plans;
create trigger guard_single_usd_pricing before insert or update or delete on public.pricing_plans
for each row execute function mushavo_private.guard_single_usd_pricing();

notify pgrst, 'reload schema';
commit;

-- 20261224120000_listing_publishing_authority.sql
-- AU1 + AU2. Derive publishing rights from the unit's property. No listing or
-- assignment is rewritten. The private actor parameter also lets public reads
-- recheck the recorded publisher without using the visitor's permissions.
begin;

create or replace function mushavo_private.listing_authority(p_property_id uuid, p_actor_id uuid)
returns table (publishing_scope text, can_publish boolean)
language sql stable security definer set search_path = '' as $$
  with target as (
    select p.id, p.landlord_id, s.subscription_plan,
      (s.status = 'active' and mushavo_private.listing_landlord_available(p.landlord_id)) as available,
      (now() at time zone 'UTC')::date as today
    from public.properties p
    left join public.landlord_subscriptions s on s.landlord_id = p.landlord_id
    where p.id = p_property_id and p.archived_at is null
  ), assignments as (
    -- Count approved assignments even if publishing is disabled or a contract
    -- or subscription has lapsed. None of those events delegates to the owner.
    select 'ipm' as kind,
      p_actor_id = sp.staff_profile_id and actor.role = 'staff'
      and actor.staff_subscription_status = 'active'
      and (actor.staff_subscription_expires_at is null or actor.staff_subscription_expires_at >= t.today)
      and sp.can_publish_listings and sp.can_view_properties and sp.can_view_units
      and (sp.contract_start_date is null or sp.contract_start_date <= t.today)
      and (sp.contract_end_date is null or sp.contract_end_date >= t.today) as allowed
    from target t
    join public.staff_permissions sp on sp.landlord_id = t.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id and actor.staff_type = 'freelancer'
    where sp.status = 'approved' and (sp.all_properties or t.id = any(sp.property_ids))
    union all
    select 'pmc',
      c.archived_at is null and c.access_suspended_at is null and c.subscription_status = 'active'
      and (c.subscription_expires_at is null or c.subscription_expires_at >= t.today)
      and leader.id = mp.leader_profile_id and leader.role = 'management_leader'
      and leader.archived_at is null and leader.access_suspended_at is null
      and leader.staff_subscription_status <> 'suspended'
      and mp.can_publish_listings and mp.can_view_properties and mp.can_view_units
      and (mp.contract_start_date is null or mp.contract_start_date <= t.today)
      and (mp.contract_end_date is null or mp.contract_end_date >= t.today)
      and (p_actor_id = leader.id or exists (
        select from public.management_staff_permissions employee
        join public.profiles staff on staff.id = employee.staff_profile_id and staff.role = 'management_staff'
        where employee.management_company_id = mp.management_company_id and staff.landlord_id = t.landlord_id
          and employee.staff_profile_id = p_actor_id and employee.status = 'approved'
          and (employee.all_properties or t.id = any(employee.property_ids))
          and employee.can_publish_listings and employee.can_view_properties and employee.can_view_units
      ))
    from target t
    join public.management_landlord_permissions mp on mp.landlord_id = t.landlord_id
    join public.management_companies c on c.id = mp.management_company_id
    join public.profiles leader on leader.id = c.leader_profile_id
    where mp.status = 'approved' and (mp.all_properties or t.id = any(mp.property_ids))
  ), scope as (
    select count(*) as managers, max(kind) as kind, bool_or(allowed) as allowed from assignments
  )
  select case scope.managers when 0 then 'self' when 1 then scope.kind else 'unavailable' end,
    coalesce(t.available and actor.archived_at is null and actor.access_suspended_at is null
      and actor.staff_subscription_status <> 'suspended'
      and case scope.managers
        when 1 then scope.allowed
        when 0 then t.subscription_plan in ('starter','growth','portfolio','standard','custom')
          and ((actor.role = 'landlord' and actor.id = t.landlord_id)
            or (actor.role = 'staff' and actor.staff_type = 'landlord' and actor.landlord_id = t.landlord_id
              and exists (
                select from public.staff_permissions sp
                where sp.landlord_id = t.landlord_id and sp.staff_profile_id = actor.id and sp.status = 'approved'
                  and (sp.all_properties or t.id = any(sp.property_ids))
                  and sp.can_publish_listings and sp.can_view_properties and sp.can_view_units
                  and (sp.contract_start_date is null or sp.contract_start_date <= t.today)
                  and (sp.contract_end_date is null or sp.contract_end_date >= t.today)
              )))
        else false
      end, false)
  from target t cross join scope
  left join public.profiles actor on actor.id = p_actor_id
$$;
revoke all on function mushavo_private.listing_authority(uuid,uuid) from public, anon, authenticated, service_role;

-- A saved publication may cease to qualify. Apply the same read filter to the
-- catalogue, photos and new enquiries without changing the stored status.
create or replace function mushavo_private.listing_publisher_eligible(p_property_id uuid, p_actor_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select from mushavo_private.listing_authority(p_property_id,p_actor_id) a where a.can_publish)
$$;
revoke all on function mushavo_private.listing_publisher_eligible(uuid,uuid) from public, anon, authenticated, service_role;

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  -- Evaluate this action before the ordinary owner and administration shortcuts.
  -- The view check also enforces the caller's selected staff workspace.
  if p_action = 'can_publish_listings' then
    return public.my_account_access_state() = 'active'
      and public.crm_can_access_property(p_property_id, 'can_view_units')
      and mushavo_private.listing_publisher_eligible(p_property_id, auth.uid());
  end if;
  select p.landlord_id, p.country_id into property_landlord, property_country
    from public.properties p where p.id = p_property_id;
  if property_landlord is null then return false; end if;
  role_value := public.current_profile_role();
  if public.is_super_admin() or auth.uid() = property_landlord then return true; end if;
  if role_value = 'admin_staff' then return public.is_admin_staff_for_country(property_country); end if;
  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;
  if role_value in ('management_leader','management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;
  return false;
end;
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
  photo_paths text[],
  currency_code text,
  can_publish boolean,
  publishing_scope text,
  public_visible boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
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
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    rights.can_publish,
    rights.publishing_scope,
    coalesce(ul.status = 'published' and (u.status = 'vacant' or ul.availability_status = 'available_soon')
      and mushavo_private.listing_publisher_eligible(p.id,ul.published_by),false)
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  cross join lateral mushavo_private.listing_authority(p.id, auth.uid()) rights
  left join public.unit_listings ul on ul.unit_id = u.id and ul.property_id = p.id
    and ul.landlord_id = p.landlord_id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and (select public.my_account_access_state()) = 'active'
    and public.crm_can_access_property(p.id,'can_view_units')
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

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
set search_path = ''
as $$
declare
  unit_record record;
  existing_id uuid;
  existing_photo_paths text[] := '{}'::text[];
  existing_photo_urls text[] := '{}'::text[];
  requested_photo_paths text[] := coalesce(p_photo_paths, '{}'::text[]);
  requested_photo_urls text[] := coalesce(p_legacy_photo_urls, '{}'::text[]);
  saved_id uuid;
  publisher_role text;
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

  select u.id as unit_id, u.property_id, p.landlord_id, p.country_id,
         u.monthly_rent, u.bedrooms, u.bathrooms, u.status as unit_status
    into unit_record
  from public.units u
  join public.properties p on p.id = u.property_id
  where u.id = p_unit_id
    and u.archived_at is null
    and p.archived_at is null;

  if unit_record.unit_id is null then
    raise exception 'Unit not found.';
  end if;

  if public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') is not true then
    raise exception 'Listing publishing permission required for this property.' using errcode = '42501';
  end if;

  select case
    when actor.role = 'staff' and actor.staff_type = 'freelancer' then 'ipm'
    when actor.role = 'staff' then 'landlord_staff'
    when actor.role = 'management_leader' then 'pmc'
    when actor.role = 'management_staff' then 'pmc_staff'
    when actor.role = 'landlord' then 'landlord'
  end into strict publisher_role from public.profiles actor where actor.id = auth.uid();

  select id, coalesce(photo_paths, '{}'::text[]), coalesce(photo_urls, '{}'::text[])
    into existing_id, existing_photo_paths, existing_photo_urls
  from public.unit_listings
  where unit_id = p_unit_id and property_id = unit_record.property_id
    and landlord_id = unit_record.landlord_id and archived_at is null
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
      publisher_role,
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
        manager_profile_id = auth.uid(),
        manager_role = publisher_role,
        management_company_id = public.current_management_company_id(),
        published_at = case when p_status = 'published' and published_at is null then now() else published_at end
    where id = existing_id
    returning id into saved_id;
  end if;

  return saved_id;
end;
$$;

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
  photo_paths text[],
  currency_code text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ul.id,
    p.country_id,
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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    coalesce(u.currency_code, legacy.currency_code, 'XXX')
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.countries c on c.id = p.country_id
  where ul.status = 'published'
    and mushavo_private.listing_publisher_eligible(p.id,ul.published_by)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or p.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;
revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public,anon,authenticated;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

create or replace function public.can_read_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $listing_photo$
declare
  target_unit uuid;
begin
  target_unit := split_part(p_object_name, '/', 2)::uuid;
  return exists (
    select 1
    from public.unit_listings listing
    join public.units unit on unit.id = listing.unit_id
    join public.properties property on property.id = unit.property_id and property.id = listing.property_id
      and property.landlord_id = listing.landlord_id
    where listing.unit_id = target_unit
      and p_object_name = any(listing.photo_paths)
      and listing.archived_at is null
      and unit.archived_at is null
      and property.archived_at is null
      and (
        (listing.status = 'published' and listing.show_photos and mushavo_private.listing_publisher_eligible(property.id,listing.published_by) and
          (unit.status = 'vacant' or listing.availability_status = 'available_soon'))
        or (auth.uid() = property.landlord_id and public.my_account_access_state() = 'active')
        or (auth.uid() is not null and public.crm_can_access_property(property.id, 'can_publish_listings'))
      )
  );
exception when invalid_text_representation then
  return false;
end;
$listing_photo$;
revoke all on function public.can_read_listing_photo(text) from public;
grant execute on function public.can_read_listing_photo(text) to anon, authenticated;

create or replace function public.submit_listing_lead(
  p_listing_id uuid,
  p_name text,
  p_email text,
  p_phone text,
  p_message text default null,
  p_preferred_viewing timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
begin
  if nullif(trim(p_name), '') is null or nullif(trim(p_email), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Please enter your name, email, and phone number.';
  end if;

  select l.* into listing_record
  from public.unit_listings l
  join public.units u on u.id=l.unit_id and u.archived_at is null
  join public.properties p on p.id=u.property_id and p.id=l.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
  join public.profiles owner on owner.id=l.landlord_id
  join public.landlord_subscriptions s on s.landlord_id=owner.id
  where l.id=p_listing_id and l.status='published' and l.archived_at is null
    and (u.status='vacant' or l.availability_status='available_soon')
  for share of owner,s,l,p,u;

  if listing_record.id is null or not mushavo_private.listing_publisher_eligible(listing_record.property_id,listing_record.published_by) then
    raise exception 'This listing is no longer available.';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    listing_record.manager_profile_id, listing_record.management_company_id,
    trim(p_name), lower(trim(p_email)), trim(p_phone), nullif(trim(coalesce(p_message, '')), ''), lead_status
  )
  returning id into new_lead_id;

  if p_preferred_viewing is not null then
    insert into public.viewing_requests (
      lead_id, listing_id, unit_id, property_id, landlord_id, country_id, requested_for, status
    )
    values (
      new_lead_id, listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id, p_preferred_viewing, 'requested'
    );
  end if;

  insert into public.lead_activity (lead_id, activity_type, details)
  values (new_lead_id, 'created', case when p_preferred_viewing is null then 'Public enquiry submitted.' else 'Public viewing request submitted.' end);

  notify_message := case when p_preferred_viewing is null
    then 'A new listing enquiry is available in the property inbox.'
    else 'A new viewing request is available in the property inbox.'
  end;

  -- The saved manager may be a former publisher. Current partners read the
  -- property inbox under their present assignment. Only notify the owner here.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (listing_record.landlord_id, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;

-- The two request approval RPCs enumerate permission columns explicitly.
-- Persist the owner's Publish listings choice on initial approval and on
-- reconnection. Require explicit JSON true, clearing any stale grant otherwise.

create or replace function public.approve_staff_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.staff_landlord_requests%rowtype;
  staff_record public.profiles%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.staff_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Staff request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  select *
  into staff_record
  from public.profiles
  where id = request_record.staff_profile_id
    and role = 'staff'
    and archived_at is null;

  if not found then
    raise exception 'Staff profile not found.';
  end if;

  if staff_record.staff_type = 'freelancer' and not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  if staff_record.staff_type <> 'freelancer' and (
    select count(*)
    from public.staff_permissions sp
    join public.profiles p on p.id = sp.staff_profile_id
    where sp.landlord_id = request_record.landlord_id
      and sp.status = 'approved'
      and p.role = 'staff'
      and coalesce(p.staff_type, 'landlord') <> 'freelancer'
      and p.archived_at is null
  ) >= coalesce((
    select ls.personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = request_record.landlord_id
    order by ls.created_at desc
    limit 1
  ), 1) then
    raise exception 'This landlord has reached the personal staff limit for their subscription.';
  end if;

  if (
    select count(*)
    from public.staff_permissions sp
    where sp.staff_profile_id = request_record.staff_profile_id
      and sp.status = 'approved'
  ) >= coalesce((select p.staff_max_landlords from public.profiles p where p.id = request_record.staff_profile_id), 2) then
    raise exception 'This staff member has reached their landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.staff_permissions (
    landlord_id,
    staff_profile_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.landlord_id,
    request_record.staff_profile_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, false),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (landlord_id, staff_profile_id)
  do update set
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.staff_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  update public.profiles p
  set landlord_id = coalesce(p.landlord_id, request_record.landlord_id)
  where p.id = request_record.staff_profile_id
    and p.role = 'staff';

  return permission_id;
end;
$$;

create or replace function public.approve_management_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.management_landlord_requests%rowtype;
  company_record public.management_companies%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.management_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Management request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  if not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  select *
  into company_record
  from public.management_companies
  where id = request_record.management_company_id
    and archived_at is null;

  if not found then
    raise exception 'Management company record not found.';
  end if;

  if (
    select count(*)
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = company_record.id
      and mlp.status = 'approved'
      and mlp.landlord_id <> request_record.landlord_id
  ) >= company_record.max_landlords then
    raise exception 'This management company has reached its landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.management_landlord_permissions (
    management_company_id,
    leader_profile_id,
    landlord_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.management_company_id,
    request_record.leader_profile_id,
    request_record.landlord_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, true),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (management_company_id, landlord_id)
  do update set
    leader_profile_id = excluded.leader_profile_id,
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.management_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  return permission_id;
end;
$$;

notify pgrst, 'reload schema';
commit;

-- 20261224140000_enquiry_routing.sql
-- AU4. Derive the enquiry recipient from the current property assignment.
-- Keep the listing publisher independent of the person who receives enquiries.
begin;

create or replace function mushavo_private.enquiry_route(p_property_id uuid)
returns table (kind text, recipient uuid, company_id uuid, may_schedule boolean)
language sql stable security definer set search_path = '' as $$
  with target as (
    select p.id, p.landlord_id, plan.subscription_plan, rights.publishing_scope,
           (now() at time zone 'UTC')::date as today
    from public.properties p
    join public.landlord_subscriptions plan on plan.landlord_id=p.landlord_id and plan.status='active'
    -- This returns the management scope even if no one may currently publish.
    cross join lateral mushavo_private.listing_authority(p.id,null) rights
    where p.id=p_property_id and p.archived_at is null
      and mushavo_private.listing_landlord_available(p.landlord_id)
  )
  select 'self'::text, t.landlord_id, null::uuid, true
  from target t where t.publishing_scope='self'
    and t.subscription_plan in ('starter','growth','portfolio','standard','custom')
  union all
  select 'ipm', manager.id, null::uuid, sp.can_schedule_viewings
  from target t
  join public.staff_permissions sp on sp.landlord_id=t.landlord_id
  join public.profiles manager on manager.id=sp.staff_profile_id
  where t.publishing_scope='ipm' and manager.role='staff' and manager.staff_type='freelancer'
    and manager.archived_at is null and manager.access_suspended_at is null
    and manager.staff_subscription_status='active'
    and (manager.staff_subscription_expires_at is null or manager.staff_subscription_expires_at>=t.today)
    and sp.status='approved' and (sp.all_properties or t.id=any(sp.property_ids))
    and sp.can_view_properties and sp.can_view_units and sp.can_manage_leads
    and (sp.contract_start_date is null or sp.contract_start_date<=t.today)
    and (sp.contract_end_date is null or sp.contract_end_date>=t.today)
  union all
  select 'pmc', leader.id, company.id, mp.can_schedule_viewings
  from target t
  join public.management_landlord_permissions mp on mp.landlord_id=t.landlord_id
  join public.management_companies company on company.id=mp.management_company_id
  join public.profiles leader on leader.id=company.leader_profile_id and leader.id=mp.leader_profile_id
  where t.publishing_scope='pmc' and leader.role='management_leader'
    and leader.archived_at is null and leader.access_suspended_at is null
    and leader.staff_subscription_status<>'suspended'
    and company.archived_at is null and company.access_suspended_at is null
    and company.subscription_status='active'
    and (company.subscription_expires_at is null or company.subscription_expires_at>=t.today)
    and mp.status='approved' and (mp.all_properties or t.id=any(mp.property_ids))
    and mp.can_view_properties and mp.can_view_units and mp.can_manage_leads
    and (mp.contract_start_date is null or mp.contract_start_date<=t.today)
    and (mp.contract_end_date is null or mp.contract_end_date>=t.today)
$$;
revoke all on function mushavo_private.enquiry_route(uuid) from public,anon,authenticated,service_role;

-- Check the requester against the current grant AND, when supplied, the
-- original lead recipient. Reassigning a unit cannot transfer contact details.
create or replace function mushavo_private.may_handle_enquiry(p_property_id uuid, p_lead_id uuid, p_schedule boolean)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  owner_id uuid;
  country uuid;
  actor public.profiles;
  route record;
  lead public.listing_leads;
  today date := (now() at time zone 'UTC')::date;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' then return false; end if;
  select p.landlord_id,p.country_id into owner_id,country from public.properties p
    where p.id=p_property_id and p.archived_at is null;
  if not found then return false; end if;
  if p_lead_id is not null then
    select ll.* into lead from public.listing_leads ll
    join public.unit_listings ul on ul.id=ll.listing_id and ul.unit_id=ll.unit_id
      and ul.property_id=ll.property_id and ul.landlord_id=ll.landlord_id
    join public.units u on u.id=ll.unit_id and u.property_id=ll.property_id
    where ll.id=p_lead_id and ll.property_id=p_property_id and ll.landlord_id=owner_id;
    if not found then return false; end if;
  end if;
  select * into actor from public.profiles where id=auth.uid();
  if public.is_super_admin() then return true; end if;
  if actor.role='admin_staff' then return coalesce(public.is_admin_staff_for_country(country),false); end if;
  if public.crm_can_access_property(p_property_id,'can_view_units') is not true then return false; end if;
  select * into route from mushavo_private.enquiry_route(p_property_id);
  if not found or (p_schedule and not route.may_schedule) then return false; end if;
  if p_lead_id is not null and (lead.management_company_id is distinct from route.company_id
       or (route.kind<>'pmc' and lead.manager_profile_id is distinct from route.recipient)) then
    return false;
  end if;
  if actor.id=route.recipient then return true; end if;
  if actor.landlord_id is distinct from owner_id then return false; end if;
  if route.kind='self' and actor.role='staff' and actor.staff_type='landlord' then
    return exists (
      select from public.staff_permissions sp
      where sp.landlord_id=owner_id and sp.staff_profile_id=actor.id and sp.status='approved'
        and (sp.all_properties or p_property_id=any(sp.property_ids))
        and sp.can_view_properties and sp.can_view_units and sp.can_manage_leads
        and (not p_schedule or sp.can_schedule_viewings)
        and (sp.contract_start_date is null or sp.contract_start_date<=today)
        and (sp.contract_end_date is null or sp.contract_end_date>=today)
    );
  end if;
  if route.kind='pmc' and actor.role='management_staff' then
    return exists (
      select from public.management_staff_permissions emp
      where emp.management_company_id=route.company_id and emp.staff_profile_id=actor.id
        and emp.status='approved' and (emp.all_properties or p_property_id=any(emp.property_ids))
        and emp.can_view_properties and emp.can_view_units and emp.can_manage_leads
        and (not p_schedule or emp.can_schedule_viewings)
    );
  end if;
  return false;
end;
$$;
revoke all on function mushavo_private.may_handle_enquiry(uuid,uuid,boolean) from public,anon,authenticated,service_role;

create or replace function public.crm_can_access_lead(p_lead_id uuid,p_action text default null)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.listing_leads ll
    where ll.id=p_lead_id and (p_action is null or p_action in ('can_manage_leads','can_schedule_viewings'))
      and mushavo_private.may_handle_enquiry(ll.property_id,ll.id,coalesce(p_action='can_schedule_viewings',false))
  )
$$;

-- All mutations go through the checked RPCs, including status, assignment,
-- scheduling and conversion. Keep SELECT for scoped readers and realtime.
revoke insert,update,delete on public.listing_leads,public.viewing_requests,public.lead_followups,public.lead_activity
  from public,anon,authenticated;
alter policy "listing leads crm read" on public.listing_leads
  using (public.crm_can_access_lead(id));
alter policy "viewing requests crm read" on public.viewing_requests
  using (public.crm_can_access_lead(lead_id));

create index if not exists listing_leads_listing_id_idx on public.listing_leads(listing_id);

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  -- Evaluate this action before the ordinary owner and administration shortcuts.
  -- The view check also enforces the caller's selected staff workspace.
  if p_action in ('can_manage_leads','can_schedule_viewings') then
    return mushavo_private.may_handle_enquiry(p_property_id,null,p_action='can_schedule_viewings');
  end if;
  if p_action = 'can_publish_listings' then
    return public.my_account_access_state() = 'active'
      and public.crm_can_access_property(p_property_id, 'can_view_units')
      and mushavo_private.listing_publisher_eligible(p_property_id, auth.uid());
  end if;
  select p.landlord_id, p.country_id into property_landlord, property_country
    from public.properties p where p.id = p_property_id;
  if property_landlord is null then return false; end if;
  role_value := public.current_profile_role();
  if public.is_super_admin() or auth.uid() = property_landlord then return true; end if;
  if role_value = 'admin_staff' then return public.is_admin_staff_for_country(property_country); end if;
  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;
  if role_value in ('management_leader','management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;
  return false;
end;
$$;

drop function if exists public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text);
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
  photo_paths text[],
  currency_code text,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ul.id,
    p.country_id,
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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.countries c on c.id = p.country_id
  where ul.status = 'published'
    and mushavo_private.listing_publisher_eligible(p.id,ul.published_by)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or p.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;
revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public,anon,authenticated;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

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
  photo_paths text[],
  currency_code text,
  can_publish boolean,
  publishing_scope text,
  public_visible boolean,
  enquiry_count bigint,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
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
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    rights.can_publish,
    rights.publishing_scope,
    coalesce(ul.status = 'published' and (u.status = 'vacant' or ul.availability_status = 'available_soon')
      and mushavo_private.listing_publisher_eligible(p.id,ul.published_by),false),
    case when p.landlord_id=auth.uid() then
      (select count(*) from public.listing_leads ll where ll.listing_id=ul.id
        and ll.property_id=p.id and ll.unit_id=u.id and ll.landlord_id=p.landlord_id)
    end,
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  cross join lateral mushavo_private.listing_authority(p.id, auth.uid()) rights
  left join public.unit_listings ul on ul.unit_id = u.id and ul.property_id = p.id
    and ul.landlord_id = p.landlord_id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and (select public.my_account_access_state()) = 'active'
    and public.crm_can_access_property(p.id,'can_view_units')
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

drop function if exists public.get_listing_leads(text);
create or replace function public.get_listing_leads(p_status text default null)
returns table (
  lead_id uuid,
  listing_id uuid,
  unit_id uuid,
  property_id uuid,
  landlord_id uuid,
  country_id uuid,
  country_name text,
  property_name text,
  city text,
  unit_number text,
  listing_title text,
  lead_name text,
  lead_email text,
  lead_phone text,
  message text,
  status text,
  saved boolean,
  requested_for timestamptz,
  scheduled_for timestamptz,
  followup_due_at timestamptz,
  created_at timestamptz,
  can_schedule boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ll.id,
    ll.listing_id,
    ll.unit_id,
    ll.property_id,
    ll.landlord_id,
    ll.country_id,
    c.name,
    p.name,
    p.city,
    u.unit_number,
    ul.title,
    ll.lead_name,
    ll.lead_email,
    ll.lead_phone,
    ll.message,
    ll.status,
    ll.saved,
    vr.requested_for,
    vr.scheduled_for,
    lf.due_at,
    ll.created_at,
    public.crm_can_access_lead(ll.id,'can_schedule_viewings')
  from public.listing_leads ll
  join public.unit_listings ul on ul.id = ll.listing_id
  join public.properties p on p.id = ll.property_id
  join public.units u on u.id = ll.unit_id
  left join public.countries c on c.id = ll.country_id
  left join lateral (
    select requested_for, scheduled_for
    from public.viewing_requests
    where lead_id = ll.id
    order by created_at desc
    limit 1
  ) vr on true
  left join lateral (
    select due_at
    from public.lead_followups
    where lead_id = ll.id and status = 'open'
    order by due_at asc
    limit 1
  ) lf on true
  where public.crm_can_access_lead(ll.id,'can_manage_leads')
    and (p_status is null or p_status = '' or ll.status = p_status)
  order by ll.created_at desc
$$;
revoke all on function public.get_listing_leads(text) from public,anon,authenticated;
grant execute on function public.get_listing_leads(text) to authenticated;

create or replace function public.submit_listing_lead(
  p_listing_id uuid,
  p_name text,
  p_email text,
  p_phone text,
  p_message text default null,
  p_preferred_viewing timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
  route record;
begin
  if nullif(trim(p_name), '') is null or nullif(trim(p_email), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Please enter your name, email, and phone number.';
  end if;

  select l.* into listing_record
  from public.unit_listings l
  join public.units u on u.id=l.unit_id and u.archived_at is null
  join public.properties p on p.id=u.property_id and p.id=l.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
  join public.profiles owner on owner.id=l.landlord_id
  join public.landlord_subscriptions s on s.landlord_id=owner.id
  where l.id=p_listing_id and l.status='published' and l.archived_at is null
    and (u.status='vacant' or l.availability_status='available_soon')
  for share of owner,s,l,p,u;

  if listing_record.id is null or not mushavo_private.listing_publisher_eligible(listing_record.property_id,listing_record.published_by) then
    raise exception 'This listing is no longer available.';
  end if;

  -- Re-evaluate on submit. A previously opened form cannot use a revoked grant.
  select * into route from mushavo_private.enquiry_route(listing_record.property_id);
  if not found then
    raise exception 'Enquiries are currently unavailable for this listing.';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    route.recipient, route.company_id,
    trim(p_name), lower(trim(p_email)), trim(p_phone), nullif(trim(coalesce(p_message, '')), ''), lead_status
  )
  returning id into new_lead_id;

  if p_preferred_viewing is not null then
    insert into public.viewing_requests (
      lead_id, listing_id, unit_id, property_id, landlord_id, country_id, requested_for, status
    )
    values (
      new_lead_id, listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id, p_preferred_viewing, 'requested'
    );
  end if;

  insert into public.lead_activity (lead_id, activity_type, details)
  values (new_lead_id, 'created', case when p_preferred_viewing is null then 'Public enquiry submitted.' else 'Public viewing request submitted.' end);

  notify_message := case when p_preferred_viewing is null
    then 'A new listing enquiry is available in the property inbox.'
    else 'A new viewing request is available in the property inbox.'
  end;

  -- One in-app notification for the responsible owner, IPM or company leader.
  -- Keep the applicant's contact details and message in the protected inbox.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (route.recipient, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;

create or replace function public.set_listing_lead_status(p_lead_id uuid, p_status text, p_lost_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status='viewing_scheduled' then
    raise exception 'Use Schedule a viewing to record the appointment.' using errcode='42501';
  end if;

  if p_status is null or p_status not in ('new', 'viewing_requested', 'follow_up', 'lost') then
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

create or replace function public.add_listing_lead_followup(p_lead_id uuid, p_due_at timestamptz, p_note text, p_assigned_to uuid default null)
returns uuid
language plpgsql
security definer
set search_path = ''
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

  -- The client creates reminders for the current handler. Never send a
  -- follow-up notification to an arbitrary profile supplied by a client.
  if p_assigned_to is not null and p_assigned_to is distinct from auth.uid() then
    raise exception 'You may only assign your own follow-up reminders.' using errcode='42501';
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

-- Save explicit enquiry and viewing permissions on approval, clearing prior grants on reconnect.

create or replace function public.approve_staff_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.staff_landlord_requests%rowtype;
  staff_record public.profiles%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.staff_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Staff request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  select *
  into staff_record
  from public.profiles
  where id = request_record.staff_profile_id
    and role = 'staff'
    and archived_at is null;

  if not found then
    raise exception 'Staff profile not found.';
  end if;

  if staff_record.staff_type = 'freelancer' and not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  if staff_record.staff_type <> 'freelancer' and (
    select count(*)
    from public.staff_permissions sp
    join public.profiles p on p.id = sp.staff_profile_id
    where sp.landlord_id = request_record.landlord_id
      and sp.status = 'approved'
      and p.role = 'staff'
      and coalesce(p.staff_type, 'landlord') <> 'freelancer'
      and p.archived_at is null
  ) >= coalesce((
    select ls.personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = request_record.landlord_id
    order by ls.created_at desc
    limit 1
  ), 1) then
    raise exception 'This landlord has reached the personal staff limit for their subscription.';
  end if;

  if (
    select count(*)
    from public.staff_permissions sp
    where sp.staff_profile_id = request_record.staff_profile_id
      and sp.status = 'approved'
  ) >= coalesce((select p.staff_max_landlords from public.profiles p where p.id = request_record.staff_profile_id), 2) then
    raise exception 'This staff member has reached their landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.staff_permissions (
    landlord_id,
    staff_profile_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_manage_leads,
    can_schedule_viewings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.landlord_id,
    request_record.staff_profile_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, false),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb
      and p_permissions -> 'can_schedule_viewings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (landlord_id, staff_profile_id)
  do update set
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_manage_leads = excluded.can_manage_leads,
    can_schedule_viewings = excluded.can_schedule_viewings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.staff_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  update public.profiles p
  set landlord_id = coalesce(p.landlord_id, request_record.landlord_id)
  where p.id = request_record.staff_profile_id
    and p.role = 'staff';

  return permission_id;
end;
$$;

create or replace function public.approve_management_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.management_landlord_requests%rowtype;
  company_record public.management_companies%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.management_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Management request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  if not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  select *
  into company_record
  from public.management_companies
  where id = request_record.management_company_id
    and archived_at is null;

  if not found then
    raise exception 'Management company record not found.';
  end if;

  if (
    select count(*)
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = company_record.id
      and mlp.status = 'approved'
      and mlp.landlord_id <> request_record.landlord_id
  ) >= company_record.max_landlords then
    raise exception 'This management company has reached its landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.management_landlord_permissions (
    management_company_id,
    leader_profile_id,
    landlord_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_manage_leads,
    can_schedule_viewings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.management_company_id,
    request_record.leader_profile_id,
    request_record.landlord_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, true),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb
      and p_permissions -> 'can_schedule_viewings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (management_company_id, landlord_id)
  do update set
    leader_profile_id = excluded.leader_profile_id,
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_manage_leads = excluded.can_manage_leads,
    can_schedule_viewings = excluded.can_schedule_viewings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.management_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  return permission_id;
end;
$$;

notify pgrst, 'reload schema';
commit;

-- 20261224160000_listing_handover.sql
-- AU5. An authority change can take a listing off the market. Only an explicit
-- publication by the current authorized publisher can put it back on the market.
-- Install without backfilling any property, listing or applicant records.
begin;

-- Use the same transaction lock in the publishing RPC and in handover triggers.
-- This covers a first publication as well as an existing row being edited.
create or replace function mushavo_private.lock_listing_property(p_property_id uuid)
returns void language sql volatile security definer set search_path = '' as $$
  select pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mushavo-listing:' || p_property_id::text,0))
$$;
revoke all on function mushavo_private.lock_listing_property(uuid) from public,anon,authenticated,service_role;

-- Both sides matter. BEFORE catches a contract or plan that expired while idle,
-- even if the current change renews it. AFTER sees a new manager, revocation,
-- change in unit availability or other loss of publishing rights. While idle the
-- public catalogue, photo and enquiry checks continue to enforce UTC expiry.
create or replace function mushavo_private.pause_ineligible_listings()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  affected uuid[];
  target uuid;
  only_unit uuid;
  employees uuid[];
  actor uuid;
begin
  if tg_table_name = 'units' then
    affected := array[old.property_id,new.property_id];
    only_unit := old.id;
  elsif tg_table_name = 'properties' then
    affected := array[old.id];
  elsif tg_table_name = 'landlord_subscriptions' then
    affected := array(select p.id from public.properties p where p.landlord_id in (old.landlord_id,new.landlord_id));
  elsif tg_table_name in ('staff_permissions','management_landlord_permissions') then
    -- A new assignment can invalidate a different publisher on the same property.
    affected := array(
      select p.id from public.properties p
      where (p.landlord_id=old.landlord_id and (old.all_properties or p.id=any(old.property_ids)))
         or (p.landlord_id=new.landlord_id and (new.all_properties or p.id=any(new.property_ids)))
    );
  elsif tg_table_name = 'management_staff_permissions' then
    employees := array[old.staff_profile_id,new.staff_profile_id];
    affected := array(
      select p.id from public.management_landlord_permissions mp
      join public.properties p on p.landlord_id=mp.landlord_id and (mp.all_properties or p.id=any(mp.property_ids))
      where (mp.management_company_id=old.management_company_id and (old.all_properties or p.id=any(old.property_ids)))
         or (mp.management_company_id=new.management_company_id and (new.all_properties or p.id=any(new.property_ids)))
    );
  elsif tg_table_name = 'management_companies' then
    affected := array(
      select p.id from public.management_landlord_permissions mp
      join public.properties p on p.landlord_id=mp.landlord_id and (mp.all_properties or p.id=any(mp.property_ids))
      where mp.management_company_id=old.id
    );
  elsif tg_table_name = 'profiles' then
    actor := old.id;
    -- Include the whole grant when a staff member changes type. It can change
    -- the property's assignment even when someone else published the listing.
    affected := array(
      select p.id from public.properties p where p.landlord_id=actor
      union all
      select p.id from public.staff_permissions sp
      join public.properties p on p.landlord_id=sp.landlord_id and (sp.all_properties or p.id=any(sp.property_ids))
      where sp.staff_profile_id=actor
      union all
      select p.id from public.management_landlord_permissions mp
      join public.properties p on p.landlord_id=mp.landlord_id and (mp.all_properties or p.id=any(mp.property_ids))
      where mp.leader_profile_id=actor or exists (
        select from public.management_staff_permissions emp
        where emp.staff_profile_id=actor and emp.management_company_id=mp.management_company_id
          and (emp.all_properties or p.id=any(emp.property_ids))
      )
      union all
      select l.property_id from public.unit_listings l where l.published_by=actor and l.status='published'
    );
  end if;

  for target in select distinct id from unnest(affected) as affected_ids(id) where id is not null order by id loop
    perform mushavo_private.lock_listing_property(target);
    update public.unit_listings l set status='paused'
    where l.property_id=target and l.archived_at is null and l.status='published'
      and (only_unit is null or l.unit_id=only_unit)
      and (employees is null or l.published_by=any(employees))
      and not exists (
        select from public.units u
        join public.properties p on p.id=u.property_id
        cross join lateral mushavo_private.listing_authority(p.id,l.published_by) rights
        where u.id=l.unit_id and p.id=l.property_id and p.landlord_id=l.landlord_id
          and p.archived_at is null and u.archived_at is null
          and (u.status='vacant' or l.availability_status='available_soon')
          and rights.can_publish and (
            (rights.publishing_scope='self' and l.manager_role in ('landlord','landlord_staff'))
            or (rights.publishing_scope='ipm' and l.manager_role='ipm')
            or (rights.publishing_scope='pmc' and l.manager_role in ('pmc','pmc_staff') and exists (
              select from public.management_landlord_permissions mp
              where mp.landlord_id=l.landlord_id and mp.management_company_id=l.management_company_id
                and mp.status='approved' and (mp.all_properties or p.id=any(mp.property_ids))
            ))
          )
      );
  end loop;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.pause_ineligible_listings() from public,anon,authenticated,service_role;

-- Watch only fields used by the existing publishing policy. Manage leads and
-- Schedule viewings are deliberately independent of publishing.
do $$
declare
  watched record;
  timing text;
  trigger_name text;
begin
  for watched in select * from (values
    ('properties','update of archived_at,landlord_id'),
    ('units','update of status,archived_at,property_id'),
    ('landlord_subscriptions','insert or delete or update of landlord_id,status,subscription_plan,expires_at,access_suspended_at'),
    ('profiles','delete or update of role,staff_type,landlord_id,staff_subscription_status,staff_subscription_expires_at,archived_at,access_suspended_at'),
    ('management_companies','delete or update of leader_profile_id,subscription_status,subscription_expires_at,archived_at,access_suspended_at'),
    ('staff_permissions','insert or delete or update of landlord_id,staff_profile_id,status,all_properties,property_ids,can_view_properties,can_view_units,can_publish_listings,contract_start_date,contract_end_date'),
    ('management_landlord_permissions','insert or delete or update of landlord_id,leader_profile_id,management_company_id,status,all_properties,property_ids,can_view_properties,can_view_units,can_publish_listings,contract_start_date,contract_end_date'),
    ('management_staff_permissions','insert or delete or update of staff_profile_id,management_company_id,status,all_properties,property_ids,can_view_properties,can_view_units,can_publish_listings')
  ) as changes(table_name,events) loop
    foreach timing in array array['before','after'] loop
      trigger_name := 'listing_eligibility_' || timing;
      execute format('drop trigger if exists %I on public.%I',trigger_name,watched.table_name);
      execute format('create trigger %I %s %s on public.%I for each row execute function mushavo_private.pause_ineligible_listings()',
        trigger_name,timing,watched.events,watched.table_name);
    end loop;
  end loop;
end;
$$;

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
set search_path = ''
as $$
declare
  unit_record record;
  existing_id uuid;
  existing_status text;
  existing_photo_paths text[] := '{}'::text[];
  existing_photo_urls text[] := '{}'::text[];
  requested_photo_paths text[] := coalesce(p_photo_paths, '{}'::text[]);
  requested_photo_urls text[] := coalesce(p_legacy_photo_urls, '{}'::text[]);
  saved_id uuid;
  publisher_role text;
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

  select u.id as unit_id, u.property_id, p.landlord_id, p.country_id,
         u.monthly_rent, u.bedrooms, u.bathrooms, u.status as unit_status
    into unit_record
  from public.units u
  join public.properties p on p.id = u.property_id
  where u.id = p_unit_id
    and u.archived_at is null
    and p.archived_at is null
  for share of u,p;

  if unit_record.unit_id is null then
    raise exception 'Unit not found.';
  end if;

  if public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') is not true then
    raise exception 'Listing publishing permission required for this property.' using errcode = '42501';
  end if;

  -- Recheck under the same lock as the assignment and subscription triggers.
  perform mushavo_private.lock_listing_property(unit_record.property_id);
  if public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') is not true then
    raise exception 'Listing publishing permission required for this property.' using errcode = '42501';
  end if;

  select case
    when actor.role = 'staff' and actor.staff_type = 'freelancer' then 'ipm'
    when actor.role = 'staff' then 'landlord_staff'
    when actor.role = 'management_leader' then 'pmc'
    when actor.role = 'management_staff' then 'pmc_staff'
    when actor.role = 'landlord' then 'landlord'
  end into strict publisher_role from public.profiles actor where actor.id = auth.uid();

  select id, status, coalesce(photo_paths, '{}'::text[]), coalesce(photo_urls, '{}'::text[])
    into existing_id, existing_status, existing_photo_paths, existing_photo_urls
  from public.unit_listings
  where unit_id = p_unit_id and property_id = unit_record.property_id
    and landlord_id = unit_record.landlord_id and archived_at is null
  limit 1 for update;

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

  -- During review of a paused listing a current publisher may detach an
  -- outdated photo. The uploaded object and all Storage permissions stay intact.
  foreach object_path in array existing_photo_paths loop
    if existing_status is distinct from 'paused'
       and not (object_path = any(requested_photo_paths))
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
      publisher_role,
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
        manager_profile_id = auth.uid(),
        manager_role = publisher_role,
        management_company_id = public.current_management_company_id(),
        published_at = case when p_status = 'published' and published_at is null then now() else published_at end
    where id = existing_id
    returning id into saved_id;
  end if;

  return saved_id;
end;
$$;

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
  photo_paths text[],
  currency_code text,
  can_publish boolean,
  publishing_scope text,
  public_visible boolean,
  enquiry_count bigint,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
    p.name,
    p.city,
    u.unit_number,
    u.bedrooms,
    u.bathrooms,
    u.monthly_rent,
    u.status,
    ul.id,
    case when ul.status='published' and not display.public_visible then 'paused' else ul.status end,
    ul.title,
    ul.summary,
    ul.public_area,
    ul.availability_status,
    ul.available_from,
    ul.show_rent,
    ul.show_photos,
    coalesce(ul.photo_urls, '{}'::text[]),
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    rights.can_publish,
    rights.publishing_scope,
    display.public_visible,
    case when p.landlord_id=auth.uid() then
      (select count(*) from public.listing_leads ll where ll.listing_id=ul.id
        and ll.property_id=p.id and ll.unit_id=u.id and ll.landlord_id=p.landlord_id)
    end,
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  cross join lateral mushavo_private.listing_authority(p.id, auth.uid()) rights
  left join public.unit_listings ul on ul.unit_id = u.id and ul.property_id = p.id
    and ul.landlord_id = p.landlord_id and ul.archived_at is null
  -- Resolve date-based pauses on read without requiring a scheduler or
  -- writing records from an anonymous or dashboard query.
  cross join lateral (
    select coalesce(ul.status = 'published' and (u.status = 'vacant' or ul.availability_status = 'available_soon')
      and mushavo_private.listing_publisher_eligible(p.id,ul.published_by),false) as public_visible
    offset 0
  ) display
  where p.archived_at is null
    and u.archived_at is null
    and (select public.my_account_access_state()) = 'active'
    and public.crm_can_access_property(p.id,'can_view_units')
  order by p.name, u.unit_number
$$;

notify pgrst, 'reload schema';
commit;

-- 20261224180000_listing_lease_and_enquiry_controls.sql
begin;

-- AU7. A confirmation records the intended end of one tenancy. It never
-- amends a lease, changes occupancy or publishes a listing.
create table if not exists mushavo_private.listing_non_renewals (
  unit_id uuid primary key references public.units(id) on delete cascade,
  lease_id uuid not null unique references public.leases(id) on delete cascade,
  lease_end_date date not null,
  confirmed_by uuid not null,
  confirmed_at timestamptz not null default now()
);
alter table mushavo_private.listing_non_renewals enable row level security;
revoke all on table mushavo_private.listing_non_renewals from public,anon,authenticated,service_role;

-- One active lease per unit is enforced by leases_one_active_per_unit_idx.
-- Active future assignments reserve the unit too. A past end date is not
-- proof of vacancy. UTC calendar dates match the existing contract checks.
create or replace function mushavo_private.listing_lease_state(p_unit_id uuid)
returns table (lease_id uuid, lease_end_date date, confirmed boolean, in_window boolean, reason text)
language sql stable security definer set search_path = '' as $$
  select l.id, l.end_date, n.unit_id is not null,
    coalesce(u.status='occupied' and l.landlord_id=p.landlord_id and l.start_date<=clock.today
      and l.end_date between clock.today and clock.today+30,false),
    case
      when u.status='vacant' and l.id is null then null
      when u.status='vacant' then 'An active lease prevents advertising this unit.'
      when l.id is null or l.landlord_id<>p.landlord_id then 'This unit is occupied. Check the active lease or mark the unit vacant.'
      when l.start_date>clock.today then 'A new lease is already scheduled for this unit.'
      when l.end_date<clock.today then 'The lease has ended. Confirm vacancy before advertising this unit.'
      when l.end_date>clock.today+30 then 'Available Soon opens 30 days before the lease ends.'
      when n.unit_id is null then 'The landlord or authorised manager must confirm non-renewal before publishing.'
    end
  from public.units u
  join public.properties p on p.id=u.property_id and p.archived_at is null
  cross join (select (now() at time zone 'UTC')::date today) clock
  left join public.leases l on l.unit_id=u.id and l.status='active'
  left join mushavo_private.listing_non_renewals n on n.unit_id=u.id
    and n.lease_id=l.id and n.lease_end_date=l.end_date
  where u.id=p_unit_id and u.archived_at is null
$$;
revoke all on function mushavo_private.listing_lease_state(uuid) from public,anon,authenticated,service_role;

-- Used by publication, catalogue, public photos and enquiry submission.
create or replace function mushavo_private.listing_availability_ok(
  p_unit_id uuid, p_availability_status text, p_available_from date
)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from mushavo_private.listing_lease_state(p_unit_id) s
    where s.reason is null and (s.lease_id is null or
      (s.in_window and s.confirmed and p_availability_status='available_soon' and p_available_from=s.lease_end_date+1))
  )
$$;
revoke all on function mushavo_private.listing_availability_ok(uuid,text,date) from public,anon,authenticated,service_role;

-- Owners retain this tenancy decision on managed units. Publishing alone
-- cannot make a staff member a decision maker for the lease.
create or replace function mushavo_private.may_confirm_listing_non_renewal(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.properties p
    join public.profiles caller on caller.id=auth.uid()
    where p.id=p_property_id and p.archived_at is null and public.my_account_access_state()='active'
      and (
        (caller.role='landlord' and caller.id=p.landlord_id)
        or (
          ((caller.role='staff' and caller.staff_type='freelancer') or caller.role='management_leader')
          and public.crm_can_access_property(p.id,'can_publish_listings')
          and public.crm_can_access_property(p.id,'can_view_leases')
          and public.crm_can_access_property(p.id,'can_edit_leases')
        )
      )
  )
$$;
revoke all on function mushavo_private.may_confirm_listing_non_renewal(uuid) from public,anon,authenticated,service_role;

create or replace function public.set_listing_non_renewal(
  p_unit_id uuid, p_lease_id uuid, p_end_date date, p_confirmed boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  target_property uuid;
  current_lease record;
begin
  select property_id into target_property from public.units where id=p_unit_id and archived_at is null;
  if target_property is null or not mushavo_private.may_confirm_listing_non_renewal(target_property) then
    raise exception 'You do not have permission to confirm non-renewal for this unit.' using errcode='42501';
  end if;

  -- Use the lease, unit, property lock order of tenant replacement. Recheck
  -- the exact tenancy, end date and management grant after acquiring locks.
  perform 1 from public.leases where id=p_lease_id and unit_id=p_unit_id
    and status='active' and end_date=p_end_date for share;
  if not found or p_confirmed is null then
    raise exception 'Refresh the unit and check the current lease before confirming.' using errcode='22023';
  end if;
  perform 1 from public.units where id=p_unit_id and property_id=target_property and archived_at is null for share;
  if not found then
    raise exception 'Refresh the unit and check the current lease before confirming.' using errcode='22023';
  end if;
  perform mushavo_private.lock_listing_property(target_property);
  if not mushavo_private.may_confirm_listing_non_renewal(target_property) then
    raise exception 'You do not have permission to confirm non-renewal for this unit.' using errcode='42501';
  end if;
  select * into current_lease from mushavo_private.listing_lease_state(p_unit_id);
  if not found or not current_lease.in_window or current_lease.lease_id is distinct from p_lease_id
    or current_lease.lease_end_date is distinct from p_end_date then
    raise exception 'Refresh the unit and check the current lease before confirming.' using errcode='22023';
  end if;
  if current_lease.confirmed=p_confirmed then return; end if;

  -- A previously hidden legacy listing must not become public as a side
  -- effect of confirmation, even if it already carries exactly this date.
  update public.unit_listings set status='paused'
    where unit_id=p_unit_id and status='published' and archived_at is null;
  if p_confirmed then
    insert into mushavo_private.listing_non_renewals(unit_id,lease_id,lease_end_date,confirmed_by)
      values(p_unit_id,p_lease_id,p_end_date,auth.uid());
  else
    delete from mushavo_private.listing_non_renewals where unit_id=p_unit_id and lease_id=p_lease_id;
  end if;
end;
$$;
revoke all on function public.set_listing_non_renewal(uuid,uuid,date,boolean) from public,anon,authenticated,service_role;
grant execute on function public.set_listing_non_renewal(uuid,uuid,date,boolean) to authenticated;

-- Run only for actual moves, vacancies, replacements and changes to the
-- active term. An edit to old history or to rent cannot affect a live advert.
create or replace function mushavo_private.reset_listing_non_renewal()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  affected uuid[];
  target record;
begin
  if tg_table_name='leases' then
    if tg_op='UPDATE' and
       (old.id,old.unit_id,old.landlord_id,old.tenant_id,old.status,old.start_date,old.end_date)
         is not distinct from
       (new.id,new.unit_id,new.landlord_id,new.tenant_id,new.status,new.start_date,new.end_date)
      then return null;
    end if;
    affected := array[case when old.status='active' then old.unit_id end,
                      case when new.status='active' then new.unit_id end];
  else
    affected := array[new.id];
  end if;

  for target in select u.id,u.property_id from public.units u
    where u.id=any(affected) order by u.property_id,u.id loop
    perform mushavo_private.lock_listing_property(target.property_id);
    delete from mushavo_private.listing_non_renewals where unit_id=target.id;
    update public.unit_listings set status='paused'
      where unit_id=target.id and status='published' and archived_at is null;
  end loop;
  return null;
end;
$$;
revoke all on function mushavo_private.reset_listing_non_renewal() from public,anon,authenticated,service_role;
drop trigger if exists listing_active_term_changed on public.leases;
create trigger listing_active_term_changed
  after insert or delete or update of id,unit_id,landlord_id,tenant_id,status,start_date,end_date on public.leases
  for each row execute function mushavo_private.reset_listing_non_renewal();
drop trigger if exists listing_occupancy_changed on public.units;
create trigger listing_occupancy_changed
  after update of status,property_id,archived_at on public.units
  for each row when (old.status is distinct from new.status or old.property_id is distinct from new.property_id
    or old.archived_at is distinct from new.archived_at)
  execute function mushavo_private.reset_listing_non_renewal();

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
set search_path = ''
as $$
declare
  unit_record record;
  existing_id uuid;
  existing_status text;
  existing_photo_paths text[] := '{}'::text[];
  existing_photo_urls text[] := '{}'::text[];
  requested_photo_paths text[] := coalesce(p_photo_paths, '{}'::text[]);
  requested_photo_urls text[] := coalesce(p_legacy_photo_urls, '{}'::text[]);
  saved_id uuid;
  publisher_role text;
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

  select u.id as unit_id, u.property_id, p.landlord_id, p.country_id,
         u.monthly_rent, u.bedrooms, u.bathrooms, u.status as unit_status
    into unit_record
  from public.units u
  join public.properties p on p.id = u.property_id
  where u.id = p_unit_id
    and u.archived_at is null
    and p.archived_at is null
  for share of u,p;

  if unit_record.unit_id is null then
    raise exception 'Unit not found.';
  end if;

  if public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') is not true then
    raise exception 'Listing publishing permission required for this property.' using errcode = '42501';
  end if;

  -- Recheck under the same lock as the assignment and subscription triggers.
  perform mushavo_private.lock_listing_property(unit_record.property_id);
  if public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') is not true then
    raise exception 'Listing publishing permission required for this property.' using errcode = '42501';
  end if;

  select case
    when actor.role = 'staff' and actor.staff_type = 'freelancer' then 'ipm'
    when actor.role = 'staff' then 'landlord_staff'
    when actor.role = 'management_leader' then 'pmc'
    when actor.role = 'management_staff' then 'pmc_staff'
    when actor.role = 'landlord' then 'landlord'
  end into strict publisher_role from public.profiles actor where actor.id = auth.uid();

  select id, status, coalesce(photo_paths, '{}'::text[]), coalesce(photo_urls, '{}'::text[])
    into existing_id, existing_status, existing_photo_paths, existing_photo_urls
  from public.unit_listings
  where unit_id = p_unit_id and property_id = unit_record.property_id
    and landlord_id = unit_record.landlord_id and archived_at is null
  limit 1 for update;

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

  -- During review of a paused listing a current publisher may detach an
  -- outdated photo. The uploaded object and all Storage permissions stay intact.
  foreach object_path in array existing_photo_paths loop
    if existing_status is distinct from 'paused'
       and not (object_path = any(requested_photo_paths))
       and split_part(object_path, '/', 1) <> auth.uid()::text then
      raise exception 'Only the person who uploaded a listing photo can remove it.';
    end if;
  end loop;

  if p_status = 'published' then
    if p_availability_status = 'available' and unit_record.unit_status <> 'vacant' then
      raise exception 'Only a vacant unit can be listed as available now.' using errcode='22023';
    end if;
    if not mushavo_private.listing_availability_ok(p_unit_id,p_availability_status,p_available_from) then
      raise exception '%',coalesce(
        (select reason from mushavo_private.listing_lease_state(p_unit_id)),
        'Available Soon must start the day after the confirmed lease ends.'
      ) using errcode='22023';
    end if;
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
      publisher_role,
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
        manager_profile_id = auth.uid(),
        manager_role = publisher_role,
        management_company_id = public.current_management_company_id(),
        published_at = case when p_status = 'published' and published_at is null then now() else published_at end
    where id = existing_id
    returning id into saved_id;
  end if;

  return saved_id;
end;
$$;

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
  photo_paths text[],
  currency_code text,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ul.id,
    p.country_id,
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
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.countries c on c.id = p.country_id
  where ul.status = 'published'
    and mushavo_private.listing_publisher_eligible(p.id,ul.published_by)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and mushavo_private.listing_availability_ok(u.id,ul.availability_status,ul.available_from)
    and (p_country_id is null or p.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;

create or replace function public.can_read_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $listing_photo$
declare
  target_unit uuid;
begin
  target_unit := split_part(p_object_name, '/', 2)::uuid;
  return exists (
    select 1
    from public.unit_listings listing
    join public.units unit on unit.id = listing.unit_id
    join public.properties property on property.id = unit.property_id and property.id = listing.property_id
      and property.landlord_id = listing.landlord_id
    where listing.unit_id = target_unit
      and p_object_name = any(listing.photo_paths)
      and listing.archived_at is null
      and unit.archived_at is null
      and property.archived_at is null
      and (
        (listing.status = 'published' and listing.show_photos and mushavo_private.listing_publisher_eligible(property.id,listing.published_by) and
          mushavo_private.listing_availability_ok(unit.id,listing.availability_status,listing.available_from))
        or (auth.uid() = property.landlord_id and public.my_account_access_state() = 'active')
        or (auth.uid() is not null and public.crm_can_access_property(property.id, 'can_publish_listings'))
      )
  );
exception when invalid_text_representation then
  return false;
end;
$listing_photo$;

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
  photo_paths text[],
  currency_code text,
  can_publish boolean,
  publishing_scope text,
  public_visible boolean,
  enquiry_count bigint,
  enquiries_enabled boolean,
  listing_eligible boolean,
  listing_block_reason text,
  lease_end_date date,
  non_renewal_confirmed boolean,
  can_confirm_non_renewal boolean,
  confirmation_lease_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
    p.name,
    p.city,
    u.unit_number,
    u.bedrooms,
    u.bathrooms,
    u.monthly_rent,
    u.status,
    ul.id,
    case when ul.status='published' and not display.public_visible then 'paused' else ul.status end,
    ul.title,
    ul.summary,
    ul.public_area,
    ul.availability_status,
    ul.available_from,
    ul.show_rent,
    ul.show_photos,
    coalesce(ul.photo_urls, '{}'::text[]),
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    rights.can_publish,
    rights.publishing_scope,
    display.public_visible,
    case when p.landlord_id=auth.uid() then
      (select count(*) from public.listing_leads ll where ll.listing_id=ul.id
        and ll.property_id=p.id and ll.unit_id=u.id and ll.landlord_id=p.landlord_id)
    end,
    state.reason is null and exists (select from mushavo_private.enquiry_route(p.id)),
    state.reason is null,
    state.reason,
    case when state.lease_id is not null and (
      p.landlord_id=auth.uid() or public.crm_can_access_property(p.id,'can_view_leases')
      or (rights.can_publish and state.confirmed and state.in_window)
    ) then state.lease_end_date end,
    state.confirmed and state.in_window,
    decision.may_confirm,
    case when decision.may_confirm then state.lease_id end
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  cross join lateral mushavo_private.listing_authority(p.id, auth.uid()) rights
  left join public.unit_listings ul on ul.unit_id = u.id and ul.property_id = p.id
    and ul.landlord_id = p.landlord_id and ul.archived_at is null
  cross join lateral mushavo_private.listing_lease_state(u.id) state
  cross join lateral (
    select state.in_window and mushavo_private.may_confirm_listing_non_renewal(p.id) as may_confirm
    offset 0
  ) decision
  -- Resolve date-based pauses on read without requiring a scheduler or
  -- writing records from an anonymous or dashboard query.
  cross join lateral (
    select coalesce(ul.status = 'published' and
      mushavo_private.listing_availability_ok(u.id,ul.availability_status,ul.available_from)
      and mushavo_private.listing_publisher_eligible(p.id,ul.published_by),false) as public_visible
    offset 0
  ) display
  where p.archived_at is null
    and u.archived_at is null
    and (select public.my_account_access_state()) = 'active'
    and public.crm_can_access_property(p.id,'can_view_units')
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

-- AU8. Reuse the existing enquiry records. No contact log or IP tracking.
create index if not exists listing_leads_recent_idx on public.listing_leads(created_at desc);
create or replace function public.submit_listing_lead(
  p_listing_id uuid,
  p_name text,
  p_email text,
  p_phone text,
  p_message text default null,
  p_preferred_viewing timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
  route record;
  contact_email text;
  phone_digits text;
  checked_at timestamptz;
begin
  -- Bound work before normalising, taking any locks or writing any records.
  if coalesce(length(p_name),0) not between 1 and 100
    or p_name !~ '[^[:space:]]' or p_name ~ '[[:cntrl:]]'
    or coalesce(length(p_email),0) not between 3 and 254
    or trim(p_email) !~ '^[^@[:space:][:cntrl:]]+@[^@.[:space:][:cntrl:]]+([.][^@.[:space:][:cntrl:]]+)+$'
    or coalesce(length(p_phone),0) not between 7 and 32 or trim(p_phone) !~ '^[+]?[0-9 ().-]+$'
    or length(coalesce(p_message,''))>2000
    or (p_preferred_viewing is not null and not isfinite(p_preferred_viewing)) then
    raise exception 'Check your contact details and message length.' using errcode='MU801';
  end if;
  contact_email := lower(trim(p_email));
  phone_digits := regexp_replace(regexp_replace(p_phone,'[^0-9]','','g'),'^00','');
  if length(phone_digits) not between 7 and 15 then
    raise exception 'Check your phone number.' using errcode='MU801';
  end if;

  -- Serialise concurrent retries, including requests on different listings.
  -- The three key spaces and the lock order are fixed. Do not collect IPs.
  perform pg_catalog.pg_advisory_xact_lock(7811,pg_catalog.hashtext(contact_email));
  perform pg_catalog.pg_advisory_xact_lock(7812,pg_catalog.hashtext(phone_digits));
  perform pg_catalog.pg_advisory_xact_lock(7813,pg_catalog.hashtext(p_listing_id::text));

  select l.* into listing_record
  from public.unit_listings l
  join public.units u on u.id=l.unit_id and u.archived_at is null
  join public.properties p on p.id=u.property_id and p.id=l.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
  join public.profiles owner on owner.id=l.landlord_id
  join public.landlord_subscriptions s on s.landlord_id=owner.id
  where l.id=p_listing_id and l.status='published' and l.archived_at is null
    and mushavo_private.listing_availability_ok(u.id,l.availability_status,l.available_from)
  for share of owner,s,l,p,u;

  if listing_record.id is null
     or not mushavo_private.listing_availability_ok(listing_record.unit_id,listing_record.availability_status,listing_record.available_from)
     or not mushavo_private.listing_publisher_eligible(listing_record.property_id,listing_record.published_by) then
    raise exception 'This listing is no longer available.';
  end if;

  -- Re-evaluate on submit. A previously opened form cannot use a revoked grant.
  select * into route from mushavo_private.enquiry_route(listing_record.property_id);
  if not found then
    raise exception 'Enquiries are currently unavailable for this listing.';
  end if;

  -- A handover must not disclose that someone contacted a previous manager.
  checked_at := clock_timestamp();
  if exists (
    select from public.listing_leads ll
    where ll.listing_id=p_listing_id and ll.created_at>checked_at-interval '24 hours'
      and ll.management_company_id is not distinct from route.company_id
      and (route.company_id is not null or ll.manager_profile_id=route.recipient)
      and lower(trim(ll.lead_email))=contact_email
      and regexp_replace(regexp_replace(ll.lead_phone,'[^0-9]','','g'),'^00','')=phone_digits
  ) then
    raise exception 'An enquiry with these contact details was already received for this listing in the last 24 hours.' using errcode='MU802';
  end if;
  if exists (
    select from public.listing_leads ll where ll.created_at>checked_at-interval '10 minutes'
      and lower(trim(ll.lead_email))=contact_email offset 4
  ) or exists (
    select from public.listing_leads ll where ll.created_at>checked_at-interval '10 minutes'
      and regexp_replace(regexp_replace(ll.lead_phone,'[^0-9]','','g'),'^00','')=phone_digits offset 4
  ) or exists (
    select from public.listing_leads ll where ll.listing_id=p_listing_id
      and ll.created_at>checked_at-interval '1 minute' offset 19
  ) then
    raise exception 'Too many enquiries. Please wait 10 minutes before trying again.' using errcode='MU803';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    route.recipient, route.company_id,
    trim(p_name), contact_email, trim(p_phone), nullif(trim(coalesce(p_message, '')), ''), lead_status
  )
  returning id into new_lead_id;

  if p_preferred_viewing is not null then
    insert into public.viewing_requests (
      lead_id, listing_id, unit_id, property_id, landlord_id, country_id, requested_for, status
    )
    values (
      new_lead_id, listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id, p_preferred_viewing, 'requested'
    );
  end if;

  insert into public.lead_activity (lead_id, activity_type, details)
  values (new_lead_id, 'created', case when p_preferred_viewing is null then 'Public enquiry submitted.' else 'Public viewing request submitted.' end);

  notify_message := case when p_preferred_viewing is null
    then 'A new listing enquiry is available in the property inbox.'
    else 'A new viewing request is available in the property inbox.'
  end;

  -- One in-app notification for the responsible owner, IPM or company leader.
  -- Keep the applicant's contact details and message in the protected inbox.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (route.recipient, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;

notify pgrst, 'reload schema';
commit;

-- AI1. Optional assisted lease drafts. No existing lease or profile is modified.
begin;

create table if not exists mushavo_private.ai_lease_settings (
  singleton boolean primary key default true check (singleton),
  version integer not null default 1,
  provider text not null default 'openai' check (provider in ('openai','anthropic','gemini')),
  model text not null default 'gpt-5.4-mini',
  secret_id uuid,
  enabled boolean not null default false,
  free_limit integer not null default 1 check (free_limit between 0 and 100),
  paid_limit integer not null default 5 check (paid_limit between 0 and 100),
  manager_limit integer not null default 5 check (manager_limit between 0 and 100),
  budget_usd numeric(9,2) not null default 0 check (budget_usd between 0 and 10000),
  check (not enabled or (secret_id is not null and budget_usd > 0))
);
insert into mushavo_private.ai_lease_settings(singleton) values (true) on conflict do nothing;

-- Only operational metadata. Never persist a prompt, response, lease ID or key here.
create table if not exists mushavo_private.ai_lease_events (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid not null,
  happened_at timestamptz not null default now(),
  action text not null check (action in ('Draft','Settings','Replace key','Remove key','Test')),
  result text not null check (result in ('Pending','Success','Failed')),
  provider text not null,
  model text not null,
  usd numeric(12,8) not null default 0 check (usd >= 0)
);
create index if not exists ai_lease_recent on mushavo_private.ai_lease_events(happened_at desc);
create index if not exists ai_lease_actor on mushavo_private.ai_lease_events(actor_id,happened_at desc);
alter table mushavo_private.ai_lease_settings enable row level security;
alter table mushavo_private.ai_lease_events enable row level security;
revoke all on mushavo_private.ai_lease_settings,mushavo_private.ai_lease_events from public,anon,authenticated,service_role;

-- AI1. Both the draft request and its result must use the caller's current
-- session and this saved lease. The client supplies no role, grant or amounts.
create or replace function mushavo_private.ai_lease_context(p_lease uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor_id uuid := auth.uid();
  today_utc date := (now() at time zone 'UTC')::date;
  target record;
  tier text;
  see_tenant boolean := false;
  see_finance boolean := false;
begin
  if actor_id is null or p_lease is null or public.my_account_access_state() is distinct from 'active' then
    return null;
  end if;

  select l.landlord_id, l.unit_id, l.tenant_id, l.start_date, l.end_date, l.monthly_rent,
    l.deposit_amount, l.currency_code, p.id as property_id, c.name as country, s.subscription_plan,
    a.role, a.staff_type, a.staff_subscription_status
  into target
  from public.leases l
  join public.units u on u.id = l.unit_id and u.archived_at is null
  join public.properties p on p.id = u.property_id and p.landlord_id = l.landlord_id and p.archived_at is null
  join public.countries c on c.id = p.country_id
  join public.tenants t on t.id = l.tenant_id and t.landlord_id = l.landlord_id
    and t.archived_at is null and t.invite_accepted and t.profile_id is not null
  join public.landlord_subscriptions s on s.landlord_id = p.landlord_id and s.status = 'active'
  join public.profiles a on a.id = actor_id
  where l.id = p_lease and mushavo_private.listing_landlord_available(p.landlord_id);
  if not found then return null; end if;

  if target.role = 'landlord' and target.landlord_id = actor_id then
    tier := case when target.subscription_plan = 'free' then 'free' else 'paid' end;
    see_tenant := true;
    see_finance := true;
  elsif target.role = 'staff' and target.staff_type = 'freelancer'
      and target.staff_subscription_status = 'active'
      and public.staff_can_access_lease(p_lease)
      and (public.staff_permission_flag('can_create_leases') or public.staff_permission_flag('can_edit_leases')) then
    tier := 'manager';
    select sp.can_view_tenants and public.staff_can_access_tenant(target.tenant_id),
      (sp.can_view_finance or sp.can_view_payments or sp.can_verify_payments)
        and public.current_user_can_access_lease_finance(p_lease)
    into see_tenant, see_finance
    from public.staff_permissions sp
    where sp.landlord_id = target.landlord_id and sp.staff_profile_id = actor_id and sp.status = 'approved'
      and (sp.all_properties or target.property_id = any(sp.property_ids))
      and (sp.contract_start_date is null or sp.contract_start_date <= today_utc)
      and (sp.contract_end_date is null or sp.contract_end_date >= today_utc);
    if not found then return null; end if;
  elsif target.role = 'management_leader'
      and public.management_can_access_lease(p_lease)
      and (public.management_permission_flag('can_create_leases', target.landlord_id)
        or public.management_permission_flag('can_edit_leases', target.landlord_id)) then
    tier := 'manager';
    select mp.can_view_tenants and public.management_can_access_tenant(target.tenant_id),
      (mp.can_view_finance or mp.can_view_payments or mp.can_verify_payments)
        and public.current_user_can_access_lease_finance(p_lease)
    into see_tenant, see_finance
    from public.management_landlord_permissions mp
    join public.management_companies mc on mc.id = mp.management_company_id and mc.leader_profile_id = actor_id
    where mp.leader_profile_id = actor_id and mp.landlord_id = target.landlord_id and mp.status = 'approved'
      and mc.subscription_status = 'active' and mc.access_suspended_at is null and mc.archived_at is null
      and (mp.all_properties or target.property_id = any(mp.property_ids))
      and (mp.contract_start_date is null or mp.contract_start_date <= today_utc)
      and (mp.contract_end_date is null or mp.contract_end_date >= today_utc);
    if not found then return null; end if;
  else
    return null;
  end if;

  return jsonb_build_object(
    'tier', tier, 'ownerId', target.landlord_id, 'country', target.country,
    'propertyId', target.property_id, 'unitId', target.unit_id,
    'canSeeTenant', see_tenant, 'tenantId', case when see_tenant then target.tenant_id end,
    'canSeeFinance', see_finance, 'rent', case when see_finance then target.monthly_rent end,
    'deposit', case when see_finance then target.deposit_amount end, 'currency', target.currency_code,
    'startDate', target.start_date, 'endDate', target.end_date
  );
end;
$$;
revoke all on function mushavo_private.ai_lease_context(uuid) from public, anon, authenticated, service_role;

-- The Edge Function verifies the access token with Auth and supplies only its
-- verified session claims. This RPC must never be executable by a user role.
create or replace function public.ai1_lease_bridge(p_identity jsonb,p_command text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  who uuid := (p_identity->>'sub')::uuid;
  cfg mushavo_private.ai_lease_settings;
  ctx jsonb;
  tag text;
  new_id uuid;
  credential text;
  daily integer;
  spent numeric;
  amount numeric := (p_data->>'usd')::numeric;
  recent_month timestamptz := date_trunc('month',now() at time zone 'UTC') at time zone 'UTC';
  recent_day timestamptz := date_trunc('day',now() at time zone 'UTC') at time zone 'UTC';
  permitted boolean;
  denied constant jsonb := '{"error":"Lease drafting is unavailable for this account or lease."}';
  stale constant jsonb := '{"error":"Settings or lease details have changed. Refresh and try again."}';
begin
  perform set_config('request.jwt.claim.sub',who::text,true);
  perform set_config('request.jwt.claims',p_identity::text,true);
  if who is null then return denied; end if;

  -- Serialize changes and cost reservations, never the provider network call.
  select * into strict cfg from mushavo_private.ai_lease_settings where singleton for update;
  if p_command <> 'finish' and public.my_account_access_state() is distinct from 'active' then
    return denied;
  end if;
  if p_command in ('admin','check','record','save','remove') then
    if public.is_super_admin() is not true then return denied; end if;
    if p_command='admin' then
      return jsonb_build_object('version',cfg.version,'provider',cfg.provider,'model',cfg.model,
        'configured',cfg.secret_id is not null,'enabled',cfg.enabled,
        'freeLimit',cfg.free_limit,'paidLimit',cfg.paid_limit,'managerLimit',cfg.manager_limit,
        'budgetUsd',cfg.budget_usd,'usedUsd',coalesce(sum(usd),0),'requests',count(*),
        'failures',count(*) filter (where result='Failed' or (result='Pending' and happened_at < now()-interval '90 seconds')),
        'history',coalesce((select jsonb_agg(jsonb_build_object('time',h.happened_at,'action',h.action,
          'provider',h.provider,'model',h.model,'result',case when h.result='Pending' and h.happened_at < now()-interval '90 seconds'
            then 'Failed' else h.result end) order by h.happened_at desc)
          from (select * from mushavo_private.ai_lease_events order by happened_at desc limit 20) h),'[]'::jsonb))
      from mushavo_private.ai_lease_events where happened_at>=recent_month and action='Draft';
    end if;
    if public.has_recent_sign_in() is not true then
      return jsonb_build_object('error','Sign in again to manage AI lease drafting.');
    end if;
    if p_command='record' then
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,'Test',case when (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          p_data->>'provider',p_data->>'model');
      return '{"ok":true}';
    end if;
    if (p_data->>'version')::integer is distinct from cfg.version and
       (p_command<>'check' or p_data ? 'version') then return stale; end if;
    if p_command='check' then
      if cfg.provider=p_data->>'provider' and cfg.secret_id is not null and not coalesce((p_data->>'candidate')::boolean,false) then
        execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
      end if;
      return jsonb_build_object('key',credential,'model',cfg.model,'enabled',cfg.enabled);
    end if;
    if p_command='remove' then
      update mushavo_private.ai_lease_settings set enabled=false,secret_id=null,version=version+1 where singleton;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,'Remove key','Success',cfg.provider,cfg.model);
    else
      credential := nullif(p_data->>'key','');
      if credential is null and (cfg.provider is distinct from p_data->>'provider' or cfg.secret_id is null) then
        return jsonb_build_object('error','Enter a key for the selected provider.');
      end if;
      if credential is not null then
        execute 'select vault.create_secret($1)' into strict new_id using credential;
        if new_id is null then raise exception 'Key could not be saved'; end if;
      end if;
      update mushavo_private.ai_lease_settings
        set secret_id=coalesce(new_id,cfg.secret_id),provider=p_data->>'provider',model=p_data->>'model',
          enabled=(p_data->>'enabled')::boolean,free_limit=(p_data->>'freeLimit')::int,
          paid_limit=(p_data->>'paidLimit')::int,manager_limit=(p_data->>'managerLimit')::int,
          budget_usd=(p_data->>'budgetUsd')::numeric,version=version+1 where singleton;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,case when new_id is null then 'Settings' else 'Replace key' end,'Success',
          p_data->>'provider',p_data->>'model');
    end if;
    if cfg.secret_id is not null and (new_id is not null or p_command='remove') then
      execute 'delete from vault.secrets where id=$1' using cfg.secret_id;
    end if;
    return '{"ok":true}';
  end if;

  if p_command not in ('preview','reserve','finish') or p_command is null then return denied; end if;
  if cfg.enabled then ctx := mushavo_private.ai_lease_context((p_data->>'leaseId')::uuid); end if;
  -- A version tag invalidates an earlier confirmation. Access is always checked independently.
  tag := encode(sha256(convert_to(jsonb_build_array(who,p_identity->>'session_id',p_data->>'leaseId',
    cfg.version,cfg.secret_id,ctx)::text,'UTF8')),'hex');
  permitted := cfg.enabled and ctx is not null and tag is not distinct from (p_data->>'token')
    and cfg.version is not distinct from (p_data->>'version')::integer;
  if p_command='finish' then
    update mushavo_private.ai_lease_events
      set result=case when permitted and (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          usd=case when amount >= 0 then amount else usd end
      where id=(p_data->>'requestId')::uuid and actor_id=who and action='Draft' and result='Pending';
    if not found or not permitted then return stale; end if;
    return '{"ok":true}';
  end if;
  if not cfg.enabled then return jsonb_build_object('error','AI lease drafting is switched off. You can still prepare the worksheet.'); end if;
  if ctx is null then return denied; end if;
  if p_command='reserve' and not permitted then return stale; end if;
  daily := case ctx->>'tier' when 'free' then cfg.free_limit when 'paid' then cfg.paid_limit
    when 'manager' then cfg.manager_limit else 0 end;
  if (select count(*) from mushavo_private.ai_lease_events where actor_id=who and happened_at>=recent_day and action='Draft')>=daily then
    return jsonb_build_object('error','The daily AI drafting limit has been reached.');
  end if;
  select coalesce(sum(usd),0) into spent from mushavo_private.ai_lease_events where happened_at>=recent_month;
  if spent>=cfg.budget_usd or spent+amount>cfg.budget_usd then
    return jsonb_build_object('error','The monthly AI drafting budget is unavailable.');
  end if;
  if p_command='preview' then
    return jsonb_build_object('token',tag,'version',cfg.version,'provider',cfg.provider,'model',cfg.model,
      'country',ctx->>'country','canSeeTenant',ctx->'canSeeTenant','canSeeFinance',ctx->'canSeeFinance','currency',ctx->>'currency');
  end if;
  if amount is null or amount<=0 or p_data->>'model' is distinct from cfg.model and p_data ? 'model' then return stale; end if;
  if exists(select from mushavo_private.ai_lease_events where actor_id=who and result='Pending'
      and happened_at>now()-interval '90 seconds') then return jsonb_build_object('error','A draft is already in progress.'); end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
  if nullif(credential,'') is null then return denied; end if;
  insert into mushavo_private.ai_lease_events(id,actor_id,action,result,provider,model,usd)
    values((p_data->>'requestId')::uuid,who,'Draft','Pending',cfg.provider,cfg.model,amount) on conflict do nothing;
  if not found then return stale; end if;
  return jsonb_build_object('key',credential,'provider',cfg.provider,'model',cfg.model,'country',ctx->>'country');
end;
$$;
revoke all on function public.ai1_lease_bridge(jsonb,text,jsonb) from public,anon,authenticated;
grant execute on function public.ai1_lease_bridge(jsonb,text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;

-- AI1.1. Extend private lease routing only. Existing settings and Vault
-- references remain unchanged. No lease or other business record is updated.
begin;

-- Require concrete, distinct free model IDs. The Edge Function also verifies
-- their current catalogue prices, capabilities and privacy requirements.
create or replace function mushavo_private.ai_lease_free_models(p_model text,p_backups text[])
returns boolean language sql immutable set search_path = '' as $$
  select p_model is not null and cardinality(p_backups) between 0 and 3
    and (select count(distinct m) from unnest(array_prepend(p_model,p_backups)) as t(m)
         where length(m)<=160 and m ~ '^[a-z0-9][a-z0-9_-]{0,63}/[a-z0-9][a-z0-9_.-]{0,127}:free$'
           and m not like 'openrouter/%') = 1 + cardinality(p_backups)
$$;
revoke all on function mushavo_private.ai_lease_free_models(text,text[]) from public,anon,authenticated,service_role;

alter table mushavo_private.ai_lease_settings
  add column if not exists backups text[] not null default '{}',
  drop constraint if exists ai_lease_settings_provider_check,
  drop constraint if exists ai_lease_settings_check;
alter table mushavo_private.ai_lease_settings
  add constraint ai_lease_settings_provider_check check (
    (provider in ('openai','anthropic','gemini') and cardinality(backups)=0)
    or (provider='openrouter' and budget_usd=0 and mushavo_private.ai_lease_free_models(model,backups))
  ),
  add constraint ai_lease_settings_check check (
    not enabled or (secret_id is not null and (provider='openrouter' or budget_usd>0))
  );

alter table mushavo_private.ai_lease_events drop constraint if exists ai_lease_events_action_check;
alter table mushavo_private.ai_lease_events add constraint ai_lease_events_action_check
  check (action in ('Draft','Settings','Replace key','Remove key','Test','Sample'));

-- The Edge Function verifies the access token with Auth and supplies only its
-- verified session claims. This RPC must never be executable by a user role.
create or replace function public.ai1_lease_bridge(p_identity jsonb,p_command text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  who uuid := (p_identity->>'sub')::uuid;
  cfg mushavo_private.ai_lease_settings;
  ctx jsonb;
  tag text;
  new_id uuid;
  credential text;
  selected_backups text[];
  winner text := p_data->>'usedModel';
  daily integer;
  spent numeric;
  amount numeric := (p_data->>'usd')::numeric;
  recent_month timestamptz := date_trunc('month',now() at time zone 'UTC') at time zone 'UTC';
  recent_day timestamptz := date_trunc('day',now() at time zone 'UTC') at time zone 'UTC';
  permitted boolean;
  denied constant jsonb := '{"error":"Lease drafting is unavailable for this account or lease."}';
  stale constant jsonb := '{"error":"Settings or lease details have changed. Refresh and try again."}';
begin
  perform set_config('request.jwt.claim.sub',who::text,true);
  perform set_config('request.jwt.claims',p_identity::text,true);
  if who is null then return denied; end if;

  -- Serialize changes and cost reservations, never the provider network call.
  select * into strict cfg from mushavo_private.ai_lease_settings where singleton for update;
  if p_command <> 'finish' and public.my_account_access_state() is distinct from 'active' then
    return denied;
  end if;
  if p_command in ('admin','check','record','save','remove') then
    if public.is_super_admin() is not true then return denied; end if;
    if p_command='admin' then
      return jsonb_build_object('version',cfg.version,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,
        'configured',cfg.secret_id is not null,'enabled',cfg.enabled,
        'freeLimit',cfg.free_limit,'paidLimit',cfg.paid_limit,'managerLimit',cfg.manager_limit,
        'budgetUsd',cfg.budget_usd,'usedUsd',coalesce(sum(usd),0),'requests',count(*),
        'failures',count(*) filter (where result='Failed' or (result='Pending' and happened_at < now()-interval '90 seconds')),
        'history',coalesce((select jsonb_agg(jsonb_build_object('time',h.happened_at,'action',h.action,
          'provider',h.provider,'model',h.model,'result',case when h.result='Pending' and h.happened_at < now()-interval '90 seconds'
            then 'Failed' else h.result end) order by h.happened_at desc)
          from (select * from mushavo_private.ai_lease_events order by happened_at desc limit 20) h),'[]'::jsonb))
      from mushavo_private.ai_lease_events where happened_at>=recent_month and action='Draft';
    end if;
    if public.has_recent_sign_in() is not true then
      return jsonb_build_object('error','Sign in again to manage AI lease drafting.');
    end if;
    if p_command='record' then
      if coalesce((p_data->>'sample')::boolean,false) and
         (p_data->>'provider' is distinct from 'openrouter' or
          not mushavo_private.ai_lease_free_models(p_data->>'model','{}')) then
        return denied;
      end if;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,case when (p_data->>'sample')::boolean then 'Sample' else 'Test' end,
          case when (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          p_data->>'provider',p_data->>'model');
      return '{"ok":true}';
    end if;
    if (p_data->>'version')::integer is distinct from cfg.version and
       (p_command<>'check' or p_data ? 'version') then return stale; end if;
    if p_command='check' then
      if cfg.provider=p_data->>'provider' and cfg.secret_id is not null and not coalesce((p_data->>'candidate')::boolean,false) then
        execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
      end if;
      return jsonb_build_object('key',credential,'model',cfg.model,'backups',cfg.backups,'enabled',cfg.enabled);
    end if;
    if p_command='remove' then
      update mushavo_private.ai_lease_settings set enabled=false,secret_id=null,version=version+1 where singleton;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,'Remove key','Success',cfg.provider,cfg.model);
    else
      -- Validate the complete route before touching Vault or the saved configuration.
      if cfg.provider='openrouter' and cfg.enabled and p_data->>'provider'<>'openrouter'
          and (p_data->>'enabled')::boolean then
        return jsonb_build_object('error','Switch off free drafting before enabling a paid provider.');
      end if;
      if p_data ? 'backups' and jsonb_typeof(p_data->'backups')<>'array' then return denied; end if;
      if jsonb_array_length(p_data->'backups')>3 then return denied; end if;
      selected_backups := array(select jsonb_array_elements_text(p_data->'backups'));
      if p_data->>'provider'='openrouter' then
        if (p_data->>'budgetUsd')::numeric is distinct from 0
            or not mushavo_private.ai_lease_free_models(p_data->>'model',selected_backups) then
          return jsonb_build_object('error','Choose distinct free OpenRouter models and a zero monthly budget.');
        end if;
      elsif cardinality(selected_backups)>0 or
          ((p_data->>'enabled')::boolean and (p_data->>'budgetUsd')::numeric<=0) then
        return denied;
      end if;
      credential := nullif(p_data->>'key','');
      if credential is null and (cfg.provider is distinct from p_data->>'provider' or cfg.secret_id is null) then
        return jsonb_build_object('error','Enter a key for the selected provider.');
      end if;
      if credential is not null then
        execute 'select vault.create_secret($1)' into strict new_id using credential;
        if new_id is null then raise exception 'Key could not be saved'; end if;
      end if;
      update mushavo_private.ai_lease_settings
        set secret_id=coalesce(new_id,cfg.secret_id),provider=p_data->>'provider',model=p_data->>'model',
          backups=selected_backups,enabled=(p_data->>'enabled')::boolean,free_limit=(p_data->>'freeLimit')::int,
          paid_limit=(p_data->>'paidLimit')::int,manager_limit=(p_data->>'managerLimit')::int,
          budget_usd=(p_data->>'budgetUsd')::numeric,version=version+1 where singleton;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,case when new_id is null then 'Settings' else 'Replace key' end,'Success',
          p_data->>'provider',p_data->>'model');
    end if;
    if cfg.secret_id is not null and (new_id is not null or p_command='remove') then
      execute 'delete from vault.secrets where id=$1' using cfg.secret_id;
    end if;
    return '{"ok":true}';
  end if;

  if p_command not in ('preview','reserve','recheck','finish') or p_command is null then return denied; end if;
  if cfg.enabled then ctx := mushavo_private.ai_lease_context((p_data->>'leaseId')::uuid); end if;
  -- A version tag invalidates an earlier confirmation. Access is always checked independently.
  tag := encode(sha256(convert_to(jsonb_build_array(who,p_identity->>'session_id',p_data->>'leaseId',
    cfg.version,cfg.secret_id,ctx)::text,'UTF8')),'hex');
  permitted := cfg.enabled and ctx is not null and tag is not distinct from (p_data->>'token')
    and cfg.version is not distinct from (p_data->>'version')::integer;
  -- Fallback attempts belong to a single pending request. Recheck access
  -- without reserving another draft or consuming the user's daily limit twice.
  if p_command='recheck' then
    if not permitted or cfg.provider<>'openrouter' or not exists (
      select 1 from mushavo_private.ai_lease_events
       where id=(p_data->>'requestId')::uuid and actor_id=who and action='Draft' and result='Pending'
         and provider=cfg.provider and model=cfg.model and happened_at>now()-interval '90 seconds'
    ) then return stale; end if;
    return '{"ok":true}';
  end if;
  if p_command='finish' then
    if cfg.provider='openrouter' and (coalesce(amount,0)<>0
        or (winner is not null and winner<>cfg.model and not (winner=any(cfg.backups)))) then
      permitted := false;
    elsif cfg.provider<>'openrouter' and amount<=0 then
      permitted := false;
    end if;
    update mushavo_private.ai_lease_events
      set result=case when permitted and (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          model=case when permitted and provider='openrouter' then coalesce(winner,model) else model end,
          usd=case when provider<>'openrouter' and amount>0 then amount else usd end
      where id=(p_data->>'requestId')::uuid and actor_id=who and action='Draft' and result='Pending';
    if not found or not permitted then return stale; end if;
    return '{"ok":true}';
  end if;
  if not cfg.enabled then return jsonb_build_object('error','AI lease drafting is switched off. You can still prepare the worksheet.'); end if;
  if ctx is null then return denied; end if;
  if p_command='reserve' and not permitted then return stale; end if;
  daily := case ctx->>'tier' when 'free' then cfg.free_limit when 'paid' then cfg.paid_limit
    when 'manager' then cfg.manager_limit else 0 end;
  if (select count(*) from mushavo_private.ai_lease_events where actor_id=who and happened_at>=recent_day and action='Draft')>=daily then
    return jsonb_build_object('error','The daily AI drafting limit has been reached.');
  end if;
  if cfg.provider='openrouter' then
    if p_command='reserve' and amount is distinct from 0 then return stale; end if;
  else
    if p_command='reserve' and (amount is null or amount<=0) then return stale; end if;
    select coalesce(sum(usd),0) into spent from mushavo_private.ai_lease_events where happened_at>=recent_month;
    if spent>=cfg.budget_usd or spent+amount>cfg.budget_usd then
      return jsonb_build_object('error','The monthly AI drafting budget is unavailable.');
    end if;
  end if;
  if p_command='preview' then
    return jsonb_build_object('token',tag,'version',cfg.version,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,
      'country',ctx->>'country','canSeeTenant',ctx->'canSeeTenant','canSeeFinance',ctx->'canSeeFinance','currency',ctx->>'currency');
  end if;
  if p_data ? 'model' and p_data->>'model' is distinct from cfg.model then return stale; end if;
  if exists(select from mushavo_private.ai_lease_events where actor_id=who and result='Pending'
      and happened_at>now()-interval '90 seconds') then return jsonb_build_object('error','A draft is already in progress.'); end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
  if nullif(credential,'') is null then return denied; end if;
  insert into mushavo_private.ai_lease_events(id,actor_id,action,result,provider,model,usd)
    values((p_data->>'requestId')::uuid,who,'Draft','Pending',cfg.provider,cfg.model,amount) on conflict do nothing;
  if not found then return stale; end if;
  return jsonb_build_object('key',credential,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,'country',ctx->>'country');
end;
$$;
revoke all on function public.ai1_lease_bridge(jsonb,text,jsonb) from public,anon,authenticated;
grant execute on function public.ai1_lease_bridge(jsonb,text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
