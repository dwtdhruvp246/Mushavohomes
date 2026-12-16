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
