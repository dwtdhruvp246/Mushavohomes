-- AI1.1. Extend private lease routing only. Existing settings and Vault
-- references remain unchanged. No lease or other business record is updated.
begin;

-- Require concrete, distinct free model IDs. The Edge Function also verifies
-- their current catalogue prices, capabilities and privacy requirements.
create or replace function mushavo_private.ai_lease_free_models(p_model text,p_backups text[])
returns boolean language sql immutable set search_path = '' as $$
  select p_model is not null and cardinality(p_backups) between 0 and 3
    and (select count(distinct m) from unnest(array_prepend(p_model,p_backups)) as t(m)
         where length(m)<=160 and m ~ '^[a-z0-9][a-z0-9_-]{0,63}/[a-z0-9][a-z0-9_.-]{0,127}:free$'
           and m not like 'openrouter/%') = 1 + cardinality(p_backups)
$$;
revoke all on function mushavo_private.ai_lease_free_models(text,text[]) from public,anon,authenticated,service_role;

alter table mushavo_private.ai_lease_settings
  add column if not exists backups text[] not null default '{}',
  drop constraint if exists ai_lease_settings_provider_check,
  drop constraint if exists ai_lease_settings_check;
alter table mushavo_private.ai_lease_settings
  add constraint ai_lease_settings_provider_check check (
    (provider in ('openai','anthropic','gemini') and cardinality(backups)=0)
    or (provider='openrouter' and budget_usd=0 and mushavo_private.ai_lease_free_models(model,backups))
  ),
  add constraint ai_lease_settings_check check (
    not enabled or (secret_id is not null and (provider='openrouter' or budget_usd>0))
  );

alter table mushavo_private.ai_lease_events drop constraint if exists ai_lease_events_action_check;
alter table mushavo_private.ai_lease_events add constraint ai_lease_events_action_check
  check (action in ('Draft','Settings','Replace key','Remove key','Test','Sample'));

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
  selected_backups text[];
  winner text := p_data->>'usedModel';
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
      return jsonb_build_object('version',cfg.version,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,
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
      if coalesce((p_data->>'sample')::boolean,false) and
         (p_data->>'provider' is distinct from 'openrouter' or
          not mushavo_private.ai_lease_free_models(p_data->>'model','{}')) then
        return denied;
      end if;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,case when (p_data->>'sample')::boolean then 'Sample' else 'Test' end,
          case when (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          p_data->>'provider',p_data->>'model');
      return '{"ok":true}';
    end if;
    if (p_data->>'version')::integer is distinct from cfg.version and
       (p_command<>'check' or p_data ? 'version') then return stale; end if;
    if p_command='check' then
      if cfg.provider=p_data->>'provider' and cfg.secret_id is not null and not coalesce((p_data->>'candidate')::boolean,false) then
        execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
      end if;
      return jsonb_build_object('key',credential,'model',cfg.model,'backups',cfg.backups,'enabled',cfg.enabled);
    end if;
    if p_command='remove' then
      update mushavo_private.ai_lease_settings set enabled=false,secret_id=null,version=version+1 where singleton;
      insert into mushavo_private.ai_lease_events(actor_id,action,result,provider,model)
        values(who,'Remove key','Success',cfg.provider,cfg.model);
    else
      -- Validate the complete route before touching Vault or the saved configuration.
      if cfg.provider='openrouter' and cfg.enabled and p_data->>'provider'<>'openrouter'
          and (p_data->>'enabled')::boolean then
        return jsonb_build_object('error','Switch off free drafting before enabling a paid provider.');
      end if;
      if p_data ? 'backups' and jsonb_typeof(p_data->'backups')<>'array' then return denied; end if;
      if jsonb_array_length(p_data->'backups')>3 then return denied; end if;
      selected_backups := array(select jsonb_array_elements_text(p_data->'backups'));
      if p_data->>'provider'='openrouter' then
        if (p_data->>'budgetUsd')::numeric is distinct from 0
            or not mushavo_private.ai_lease_free_models(p_data->>'model',selected_backups) then
          return jsonb_build_object('error','Choose distinct free OpenRouter models and a zero monthly budget.');
        end if;
      elsif cardinality(selected_backups)>0 or
          ((p_data->>'enabled')::boolean and (p_data->>'budgetUsd')::numeric<=0) then
        return denied;
      end if;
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
          backups=selected_backups,enabled=(p_data->>'enabled')::boolean,free_limit=(p_data->>'freeLimit')::int,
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

  if p_command not in ('preview','reserve','recheck','finish') or p_command is null then return denied; end if;
  if cfg.enabled then ctx := mushavo_private.ai_lease_context((p_data->>'leaseId')::uuid); end if;
  -- A version tag invalidates an earlier confirmation. Access is always checked independently.
  tag := encode(sha256(convert_to(jsonb_build_array(who,p_identity->>'session_id',p_data->>'leaseId',
    cfg.version,cfg.secret_id,ctx)::text,'UTF8')),'hex');
  permitted := cfg.enabled and ctx is not null and tag is not distinct from (p_data->>'token')
    and cfg.version is not distinct from (p_data->>'version')::integer;
  -- Fallback attempts belong to a single pending request. Recheck access
  -- without reserving another draft or consuming the user's daily limit twice.
  if p_command='recheck' then
    if not permitted or cfg.provider<>'openrouter' or not exists (
      select 1 from mushavo_private.ai_lease_events
       where id=(p_data->>'requestId')::uuid and actor_id=who and action='Draft' and result='Pending'
         and provider=cfg.provider and model=cfg.model and happened_at>now()-interval '90 seconds'
    ) then return stale; end if;
    return '{"ok":true}';
  end if;
  if p_command='finish' then
    if cfg.provider='openrouter' and (coalesce(amount,0)<>0
        or (winner is not null and winner<>cfg.model and not (winner=any(cfg.backups)))) then
      permitted := false;
    elsif cfg.provider<>'openrouter' and amount<=0 then
      permitted := false;
    end if;
    update mushavo_private.ai_lease_events
      set result=case when permitted and (p_data->>'ok')::boolean then 'Success' else 'Failed' end,
          model=case when permitted and provider='openrouter' then coalesce(winner,model) else model end,
          usd=case when provider<>'openrouter' and amount>0 then amount else usd end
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
  if cfg.provider='openrouter' then
    if p_command='reserve' and amount is distinct from 0 then return stale; end if;
  else
    if p_command='reserve' and (amount is null or amount<=0) then return stale; end if;
    select coalesce(sum(usd),0) into spent from mushavo_private.ai_lease_events where happened_at>=recent_month;
    if spent>=cfg.budget_usd or spent+amount>cfg.budget_usd then
      return jsonb_build_object('error','The monthly AI drafting budget is unavailable.');
    end if;
  end if;
  if p_command='preview' then
    return jsonb_build_object('token',tag,'version',cfg.version,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,
      'country',ctx->>'country','canSeeTenant',ctx->'canSeeTenant','canSeeFinance',ctx->'canSeeFinance','currency',ctx->>'currency');
  end if;
  if p_data ? 'model' and p_data->>'model' is distinct from cfg.model then return stale; end if;
  if exists(select from mushavo_private.ai_lease_events where actor_id=who and result='Pending'
      and happened_at>now()-interval '90 seconds') then return jsonb_build_object('error','A draft is already in progress.'); end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where id=$1' into credential using cfg.secret_id;
  if nullif(credential,'') is null then return denied; end if;
  insert into mushavo_private.ai_lease_events(id,actor_id,action,result,provider,model,usd)
    values((p_data->>'requestId')::uuid,who,'Draft','Pending',cfg.provider,cfg.model,amount) on conflict do nothing;
  if not found then return stale; end if;
  return jsonb_build_object('key',credential,'provider',cfg.provider,'model',cfg.model,'backups',cfg.backups,'country',ctx->>'country');
end;
$$;
revoke all on function public.ai1_lease_bridge(jsonb,text,jsonb) from public,anon,authenticated;
grant execute on function public.ai1_lease_bridge(jsonb,text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
