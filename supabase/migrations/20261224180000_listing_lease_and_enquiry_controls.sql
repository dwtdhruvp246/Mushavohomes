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
