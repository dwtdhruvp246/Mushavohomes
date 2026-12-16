-- Keep approved listing photos visible through per-request Storage authorization.
-- Deploy the matching download-based client alongside this change.
begin;

update storage.buckets set public = false where id = 'listing-photos';

-- A replay can encounter the later projection with an extra currency column.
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

revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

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
