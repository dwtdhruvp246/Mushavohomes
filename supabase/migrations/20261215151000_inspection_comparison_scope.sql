-- A unit may have multiple tenancies. Enforce comparison scope after the
-- inspection RPC has resolved the lease and tenant, including on revisions.
begin;

create or replace function public.guard_inspection_comparison()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.lease_id, old.tenant_id)
      is distinct from (new.unit_id, new.lease_id, new.tenant_id) then
    -- Preserve ON DELETE SET NULL for unsigned records when a tenancy is removed.
    if pg_trigger_depth() > 1 and (new.lease_id is null or new.tenant_id is null)
        and new.compared_to_inspection_id is not distinct from old.compared_to_inspection_id then
      new.compared_to_inspection_id := null;
      return new;
    end if;
    -- A move-in cannot change tenancy underneath another report that cites it.
    if exists (
      select 1 from public.property_inspections citing
      where citing.compared_to_inspection_id = old.id
        and (citing.unit_id, citing.lease_id, citing.tenant_id)
          is distinct from (new.unit_id, new.lease_id, new.tenant_id)
    ) then
      raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
    end if;
  end if;
  if new.compared_to_inspection_id is null then
    return new;
  end if;
  if exists (
    select 1 from public.property_inspections compared
    where compared.id = new.compared_to_inspection_id
      and compared.id <> new.id
      and compared.unit_id = new.unit_id
      and compared.lease_id = new.lease_id
      and compared.tenant_id = new.tenant_id
  ) then
    return new;
  end if;

  -- A revision can inherit a legacy comparison from a signed report.
  -- Keep the original immutable and start that revision with no comparison.
  if tg_op = 'INSERT' and new.revises_inspection_id is not null and exists (
    select 1 from public.property_inspections original
    where original.id = new.revises_inspection_id
      and original.tenant_signed_at is not null
      and original.compared_to_inspection_id = new.compared_to_inspection_id
  ) then
    new.compared_to_inspection_id := null;
    return new;
  end if;

  raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
end;
$$;

revoke execute on function public.guard_inspection_comparison() from public, anon, authenticated;
drop trigger if exists property_inspections_comparison_guard on public.property_inspections;
create trigger property_inspections_comparison_guard
  before insert or update of compared_to_inspection_id, unit_id, lease_id, tenant_id
  on public.property_inspections
  for each row execute function public.guard_inspection_comparison();

commit;
