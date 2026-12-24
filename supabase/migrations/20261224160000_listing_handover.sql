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
