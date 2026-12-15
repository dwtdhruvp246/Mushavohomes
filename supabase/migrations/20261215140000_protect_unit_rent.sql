-- Preserve unit rent on non-financial edits. Existing unit and lease amounts stay unchanged.
begin;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner_id uuid;
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  -- Older clients can submit zero when the rent was omitted from their query.
  if old.monthly_rent is distinct from new.monthly_rent then
    owner_id := mushavo_private.unit_owner(old.id);
    if (
      public.property_unit_permission_allowed('can_view_payments', owner_id)
      or public.property_unit_permission_allowed('can_view_finance', owner_id)
      or public.property_unit_permission_allowed('can_verify_payments', owner_id)
    ) is not true then
      raise exception 'Financial access is required to change unit rent. Refresh the unit and try again.'
        using errcode = '42501';
    end if;
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not (
    public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id))
    or (
      pg_trigger_depth() > 1
      and public.property_unit_permission_allowed('can_terminate_leases', mushavo_private.unit_owner(old.id))
      and (public.staff_can_access_unit(old.id) or public.management_can_access_unit(old.id))
      and not exists (select 1 from public.leases l where l.unit_id = old.id and l.status = 'active')
    )
  ) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

revoke execute on function public.enforce_unit_update_permissions() from public, anon, authenticated;

commit;
