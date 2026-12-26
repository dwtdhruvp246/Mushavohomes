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
