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
