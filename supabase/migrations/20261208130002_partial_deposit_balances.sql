-- Deposit receipts must never turn a partially paid deposit into a paid lease flag.
-- Retain existing lease attestations (including unverifiable historical flags).
-- New verified receipts are derived at read time; pending proofs are never receipts.
drop trigger if exists payments_mark_lease_deposit_paid on public.payments;
drop function if exists public.mark_lease_deposit_paid_from_payment();

create schema if not exists mushavo_private;
grant usage on schema mushavo_private to authenticated;
create or replace function mushavo_private.verified_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_total$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(p.amount_paid), 0) from public.payments p
    where p.lease_id = p_lease_id and (p.payment_purpose = 'deposit'
      or (p.payment_purpose = 'rent' and btrim(p.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_total$;
revoke all on function mushavo_private.verified_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.verified_deposit_total(uuid) to authenticated;

-- PostgREST computed field, requested only on views that display lease finances.
create or replace function public.verified_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.verified_deposit_total($1.id) $deposit_field$;
revoke all on function public.verified_deposit_total(public.leases) from public, anon;
grant execute on function public.verified_deposit_total(public.leases) to authenticated;

-- A separately named field prevents an unverified claim from becoming a receipt.
create or replace function mushavo_private.pending_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_pending$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(s.amount_claimed), 0) from public.payment_submissions s
    join public.leases l on l.id = s.lease_id and l.tenant_id = s.tenant_id
    where s.lease_id = p_lease_id and s.status = 'pending' and (s.payment_purpose = 'deposit'
      or (s.payment_purpose = 'rent' and btrim(s.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_pending$;
revoke all on function mushavo_private.pending_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.pending_deposit_total(uuid) to authenticated;
create or replace function public.pending_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.pending_deposit_total($1.id) $deposit_field$;
revoke all on function public.pending_deposit_total(public.leases) from public, anon;
grant execute on function public.pending_deposit_total(public.leases) to authenticated;

-- Reject, rather than silently change, a financial settlement inconsistent with evidence.
-- Existing settlement rows are not backfilled. Notes-only SQL updates are unaffected.
create or replace function mushavo_private.check_deposit_settlement_funds()
returns trigger language plpgsql security invoker set search_path = ''
as $settlement$
declare
  l public.leases%rowtype;
  verified numeric;
  held numeric;
begin
  select * into l from public.leases where id = new.lease_id;
  if not found or l.landlord_id is distinct from new.landlord_id or l.tenant_id is distinct from new.tenant_id then
    raise exception 'Settlement must match the visible tenant, landlord and lease.';
  end if;
  if tg_op = 'UPDATE' and old.lease_id = new.lease_id and old.landlord_id = new.landlord_id
     and old.tenant_id = new.tenant_id and old.status = new.status
     and old.settled_at is not distinct from new.settled_at and old.deposit_amount = new.deposit_amount
     and old.deductions_amount = new.deductions_amount and old.refund_amount = new.refund_amount then
    return new;
  end if;
  verified := mushavo_private.verified_deposit_total(l.id);
  if verified is null or verified > l.deposit_amount or (l.deposit_paid and verified > 0 and verified < l.deposit_amount) then
    raise exception 'Review deposit receipts before changing settlement amounts or status.';
  end if;
  held := case when l.deposit_paid then l.deposit_amount else verified end;
  if new.deposit_amount is distinct from held or new.deductions_amount not between 0 and held
     or new.refund_amount is distinct from held - new.deductions_amount then
    raise exception 'Refund and deductions must reconcile with the deposit actually collected. Refresh the lease before saving.';
  end if;
  return new;
end;
$settlement$;
revoke all on function mushavo_private.check_deposit_settlement_funds() from public, anon, authenticated;
drop trigger if exists deposit_settlements_check_funds on public.deposit_settlements;
create trigger deposit_settlements_check_funds before insert or update on public.deposit_settlements
for each row execute function mushavo_private.check_deposit_settlement_funds();
notify pgrst, 'reload schema';
