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
