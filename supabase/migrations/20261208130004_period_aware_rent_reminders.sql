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
