-- Platform payment currency is a receipt snapshot; historical currencies are never inferred.
alter table public.platform_payments add column if not exists currency_code text;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conrelid = 'public.platform_payments'::regclass
                   and conname = 'platform_payments_currency_code_check') then
    alter table public.platform_payments add constraint platform_payments_currency_code_check
      check (currency_code is null or currency_code ~ '^[A-Z]{3}$');
  end if;
end;
$$;

create or replace function public.enforce_platform_payment_currency()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.currency_code is null then
    raise exception 'Record the original payment currency before saving.' using errcode = '23514';
  elsif tg_op = 'UPDATE' then
    if old.currency_code is not null and new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded payment currency cannot be changed.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.enforce_platform_payment_currency() from public;
drop trigger if exists platform_payment_currency_guard on public.platform_payments;
create trigger platform_payment_currency_guard before insert or update of currency_code on public.platform_payments
for each row execute function public.enforce_platform_payment_currency();
notify pgrst, 'reload schema';
