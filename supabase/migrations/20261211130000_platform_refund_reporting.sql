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
