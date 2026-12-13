begin;

-- Run these checks with full visibility, including rows hidden from the caller.
-- The existing lease trigger sets occupied when a lease starts and sets vacant
-- only when its final active lease ends. It also passes through the unit guard.
create or replace function mushavo_private.guard_unit_occupancy()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and new.status = 'occupied' then
    raise exception 'An occupied unit cannot be archived. End its tenancy separately.' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and new.status = 'vacant' and exists (
    select 1 from public.leases l where l.unit_id = new.id and l.status = 'active'
  ) then
    raise exception 'An active lease prevents this change. Refresh or ask the landlord to end the lease first.' using errcode = '23514';
  end if;
  -- Serialize additions, moves and restores with property archive. A lease
  -- cannot reopen an archived building, even on a previously inconsistent row.
  if new.archived_at is null and (tg_op = 'INSERT' or old.property_id is distinct from new.property_id
      or old.archived_at is not null or new.status = 'occupied') then
    perform 1 from public.properties p where p.id = new.property_id and p.archived_at is null for share;
    if not found then
      raise exception 'Choose an active property.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_unit_occupancy() from public, anon, authenticated, service_role;
drop trigger if exists units_guard_occupancy on public.units;
create trigger units_guard_occupancy before insert or update of status,archived_at,property_id on public.units
for each row execute function mushavo_private.guard_unit_occupancy();

create or replace function mushavo_private.guard_property_archive()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and exists (
    select 1 from public.units u where u.property_id = old.id and (
      u.archived_at is null or u.status = 'occupied'
      or exists (select 1 from public.leases l where l.unit_id = u.id and l.status = 'active')
    )
  ) then
    raise exception 'Every unit must be vacant and archived. End active leases separately and check your unit archive permissions.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_property_archive() from public, anon, authenticated, service_role;
drop trigger if exists properties_guard_archive on public.properties;
create trigger properties_guard_archive before update of archived_at on public.properties
for each row execute function mushavo_private.guard_property_archive();

-- Keep the caller's RLS and action permissions. Reject a stale lease ID, a
-- missing row or a partial cascade. Any exception rolls back the whole action.
create or replace function public.change_unit_occupancy(p_action text, p_target_id uuid, p_expected_lease_id uuid default null)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  if p_action = 'archive_property' then
    perform 1 from public.properties where id = p_target_id and archived_at is null for update;
    if not found then
      raise exception 'Refresh the property list and check your archive permissions.' using errcode = '42501';
    end if;
    -- The property guard rejects any skipped, hidden or occupied unit, even
    -- when RLS made the preceding update appear successful.
    update public.units set archived_at = now(), archived_by = actor
      where property_id = p_target_id and archived_at is null and status = 'vacant';
    update public.properties set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null;
    if not found then
      raise exception 'The property could not be archived. Check your permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'archive_unit' then
    update public.units set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null and status = 'vacant';
    if not found then
      raise exception 'End any tenancy separately, then check your unit archive permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'mark_vacant' then
    select p.landlord_id into owner_id from public.units u join public.properties p on p.id = u.property_id
      where u.id = p_target_id and u.archived_at is null and p.archived_at is null and u.status = 'occupied'
      for update of u;
    if not found or (case public.current_profile_role()
      when 'landlord' then owner_id = actor
      when 'staff' then public.staff_permission_flag('can_mark_units_vacant')
      when 'management_leader' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      when 'management_staff' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      else false end) is not true then
      raise exception 'Refresh the unit and check your permission to mark it vacant.' using errcode = '42501';
    end if;
    if p_expected_lease_id is not null then
      update public.leases set status = 'terminated' where id = p_expected_lease_id
        and landlord_id = owner_id and unit_id = p_target_id and status = 'active';
      if not found then
        raise exception 'The lease changed or is unavailable. Refresh and review the tenancy first.' using errcode = '23514';
      end if;
    else
      -- The full-visibility guard refuses this if a hidden or new lease exists.
      update public.units set status = 'vacant' where id = p_target_id and status = 'occupied';
    end if;
    if not exists (select 1 from public.units where id = p_target_id and status = 'vacant' and archived_at is null) then
      raise exception 'The vacancy could not be verified. No changes were saved.' using errcode = '23514';
    end if;
  else
    raise exception 'Unknown occupancy action.' using errcode = '22023';
  end if;
  return p_target_id;
end;
$$;
revoke all on function public.change_unit_occupancy(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.change_unit_occupancy(text,uuid,uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
