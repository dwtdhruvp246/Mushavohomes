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
