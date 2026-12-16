-- Share one provider attempt across all accounts, workers, restarts and regions.
begin;

create table if not exists mushavo_private.daily_currency_rates (
  singleton boolean primary key default true check (singleton),
  next_attempt_at timestamptz not null default '-infinity',
  claim_id uuid,
  snapshot jsonb
);
alter table mushavo_private.daily_currency_rates enable row level security;
revoke all on table mushavo_private.daily_currency_rates from public, anon, authenticated, service_role;
-- Reapplying the migration must never reset a reservation or discard a quote.
insert into mushavo_private.daily_currency_rates(singleton) values (true)
  on conflict (singleton) do nothing;

create or replace function public.claim_daily_currency_rates()
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  state mushavo_private.daily_currency_rates%rowtype;
  token uuid;
begin
  -- Read the wall clock after locking. Waiting callers see the committed reservation.
  select * into strict state from mushavo_private.daily_currency_rates where singleton for update;
  if state.next_attempt_at <= clock_timestamp() then
    token := gen_random_uuid();
    -- Reserve before any outbound request. A failed attempt also consumes the window.
    -- The worker discards a delayed claim before this one-minute allowance expires.
    update mushavo_private.daily_currency_rates
       set claim_id = token, next_attempt_at = clock_timestamp() + interval '24 hours 60 seconds'
     where singleton;
  end if;
  return jsonb_build_object('claim_id',token,'snapshot',state.snapshot);
end;
$$;
revoke all on function public.claim_daily_currency_rates() from public, anon, authenticated, service_role;
grant execute on function public.claim_daily_currency_rates() to service_role;

create or replace function public.save_daily_currency_rates(p_claim_id uuid, p_snapshot jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  state mushavo_private.daily_currency_rates%rowtype;
  quoted_at timestamptz;
  rates jsonb;
begin
  select * into strict state from mushavo_private.daily_currency_rates where singleton for update;
  if p_claim_id is null or state.claim_id is distinct from p_claim_id
     or state.next_attempt_at <= clock_timestamp() then
    return 'false'::jsonb;
  end if;

  -- The service may store a single provider snapshot, never a caller-specific payload.
  if jsonb_typeof(p_snapshot) is distinct from 'object' then return 'false'::jsonb; end if;
  rates := p_snapshot->'rates';
  if (p_snapshot - 'asOf' - 'rates') <> '{}'::jsonb
     or jsonb_typeof(p_snapshot->'asOf') is distinct from 'string'
     or (p_snapshot->>'asOf') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{1,6})?Z$'
     or jsonb_typeof(rates) is distinct from 'object' then
    return 'false'::jsonb;
  end if;
  begin
    quoted_at := (p_snapshot->>'asOf')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then
    return 'false'::jsonb;
  end;
  if quoted_at <= clock_timestamp() - interval '48 hours'
     or quoted_at > clock_timestamp() + interval '5 minutes'
     or quoted_at < (state.snapshot->>'asOf')::timestamptz
     or rates->'USD' is distinct from '1'::jsonb
     or (select count(*) from jsonb_object_keys(rates)) not between 2 and 256
     or exists (
       select from jsonb_each(rates) as r
       where r.key !~ '^[A-Z]{3}$'
          or case when jsonb_typeof(r.value) = 'number'
                  then r.value::numeric not between 1e-20 and 1e20 else true end
     ) then
    return 'false'::jsonb;
  end if;

  -- Consume the token once. A slow successful refresh may extend the deadline,
  -- while a failed refresh leaves both the previous quote and the reservation intact.
  update mushavo_private.daily_currency_rates
     set snapshot = p_snapshot, claim_id = null,
         next_attempt_at = greatest(next_attempt_at,clock_timestamp() + interval '24 hours')
   where singleton;
  return 'true'::jsonb;
end;
$$;
revoke all on function public.save_daily_currency_rates(uuid,jsonb) from public, anon, authenticated, service_role;
grant execute on function public.save_daily_currency_rates(uuid,jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
