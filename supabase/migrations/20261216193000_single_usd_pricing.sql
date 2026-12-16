-- One USD catalog uses the existing ZW plan keys. Keep receipt links and original prices.
begin;
lock table public.pricing_plans in share row exclusive mode;

-- Only retire the Malaysian MYR catalog. Replaying this migration leaves retired rows untouched.
update public.pricing_plans set public_active = false
where country_code = 'MY' and currency_code = 'MYR' and public_active;

-- The existing platform_plan_usd trigger enforces USD. This separate guard keeps old
-- clients from creating country-specific catalogs or changing historical plans into current ones.
create or replace function mushavo_private.guard_single_usd_pricing()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if old.country_code = 'MY' and old.currency_code = 'MYR' then
      raise exception 'Retired Malaysian prices are retained for historical receipts.' using errcode = '23514';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' and (old.country_code is distinct from 'ZW' or old.currency_code is distinct from 'USD') then
    raise exception 'Legacy plans cannot be relabelled or published in the USD catalog.' using errcode = '23514';
  end if;
  if new.country_code is distinct from 'ZW' then
    raise exception 'Use the existing USD pricing catalog.' using errcode = '23514';
  end if;

  -- The code is the stable key. Resolve the display name from its country record,
  -- accepting older clients that omit the optional FK, but never a conflicting FK.
  select c.name into new.country_name from public.countries c
  where c.code = 'ZW' and (new.country_id is null or c.id = new.country_id);
  if not found then
    raise exception 'Pricing country does not match the USD catalog.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_single_usd_pricing() from public, anon, authenticated, service_role;
drop trigger if exists guard_single_usd_pricing on public.pricing_plans;
create trigger guard_single_usd_pricing before insert or update or delete on public.pricing_plans
for each row execute function mushavo_private.guard_single_usd_pricing();

notify pgrst, 'reload schema';
commit;
