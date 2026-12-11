begin;

-- The management archive and platform list actions operate on one landlord's
-- relationship. An authenticated tenant account can have several such rows.
create or replace function mushavo_private.change_tenant_archive(
  p_tenant_id uuid, p_archived boolean, p_platform_list boolean
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  actor_role public.user_role;
  target public.tenants%rowtype;
  tenancy record;
  allowed boolean;
  prior_self_write text := current_setting('request.mushavo_tenant_self_write',true);
begin
  if actor is null or p_archived is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;
  actor_role := public.current_profile_role();
  select * into target from public.tenants where id = p_tenant_id for update;
  if not found or target.landlord_id is null then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;

  if p_platform_list then
    allowed := public.is_super_admin() or
      (actor_role = 'admin_staff' and public.admin_staff_can_access_landlord(target.landlord_id));
  elsif p_archived then
    allowed := case
      when actor_role = 'landlord' then target.landlord_id = actor
      when actor_role = 'staff' then public.current_landlord_id() = target.landlord_id
        and public.staff_permission_flag('can_view_tenants') and public.staff_permission_flag('can_archive_tenants')
        and public.staff_can_access_tenant(target.id)
      when actor_role in ('management_leader','management_staff') then
        public.management_permission_flag('can_view_tenants',target.landlord_id)
        and public.management_permission_flag('can_archive_tenants',target.landlord_id)
        and public.management_can_access_tenant(target.id)
      else false end;
  end if;
  if allowed is distinct from true then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;
  if p_archived = (target.archived_at is not null) then return; end if;

  if not p_archived then
    -- A platform administrator can reverse a platform list action. Restore does
    -- not undo a tenant's withdrawal or grant consent for a pending invitation.
    if not target.invite_accepted or target.profile_id is null or not exists (
      select 1 from public.profiles p where p.id = target.archived_by and p.role in ('super_admin','admin_staff')
    ) then
      raise exception 'Ask the landlord to send a fresh tenant invitation.' using errcode = '42501';
    end if;
    perform set_config('request.mushavo_tenant_self_write','true',true);
    update public.tenants set archived_at = null, archived_by = null where id = target.id;
    perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
    return;
  end if;

  -- Taking the relationship lock above serializes with the lease guard below.
  -- Check every active lease before changing any. A relationship can span units.
  for tenancy in select l.id, l.unit_id, l.landlord_id from public.leases l
      where l.tenant_id = target.id and l.status = 'active' order by l.id for update
  loop
    if p_platform_list then
      raise exception 'Close active leases before archiving the relationship from this list.' using errcode = '23514';
    end if;
    if tenancy.landlord_id is distinct from target.landlord_id or
       mushavo_private.unit_owner(tenancy.unit_id) is distinct from target.landlord_id or
       (actor_role = 'staff' and not public.staff_can_access_unit(tenancy.unit_id)) or
       (actor_role in ('management_leader','management_staff') and not public.management_can_access_unit(tenancy.unit_id)) then
      raise exception 'Every active lease must be within your assignment.' using errcode = '42501';
    end if;
    if not (public.property_unit_permission_allowed('can_terminate_leases',target.landlord_id)
            or public.property_unit_permission_allowed('can_mark_units_vacant',target.landlord_id)) then
      raise exception 'Closing active leases requires lease termination or vacancy permission.' using errcode = '42501';
    end if;
  end loop;
  if not p_platform_list then
    -- The lease trigger updates occupancy only if no other active lease remains.
    update public.leases set status = 'terminated'
      where tenant_id = target.id and landlord_id = target.landlord_id and status = 'active';
  end if;
  -- Retain the original profile link as historical evidence. Active-relationship
  -- queries and creation of new leases both exclude the archived row.
  perform set_config('request.mushavo_tenant_self_write','true',true);
  update public.tenants set archived_at = now(), archived_by = actor where id = target.id;
  perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
  update public.invite_tokens it set used = true, expires_at = least(it.expires_at,now())
    where it.role = 'tenant' and it.landlord_id = target.landlord_id and not it.used
      and (it.metadata ->> 'tenant_id' = target.id::text or it.token = target.invite_token);
end;
$$;
revoke all on function mushavo_private.change_tenant_archive(uuid,boolean,boolean) from public, anon, authenticated;

create or replace function public.delete_tenant_account(p_tenant_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,true,false)
$$;
create or replace function public.set_tenant_relationship_archived(p_tenant_id uuid, p_archived boolean)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,p_archived,true)
$$;
revoke all on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) from public, anon, authenticated;
grant execute on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) to authenticated;

-- The browser cannot bypass the scoped transaction by setting archive columns
-- in either a relationship or the tenant's independent global profile.
create or replace function mushavo_private.guard_direct_tenant_archive()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('authenticated','anon') and
     (old.archived_at,old.archived_by) is distinct from (new.archived_at,new.archived_by) then
    if tg_table_name = 'tenants' then
      raise exception 'Use the tenant relationship archive action.' using errcode = '42501';
    elsif old.role = 'tenant' or new.role = 'tenant' then
      raise exception 'A landlord relationship cannot archive the independent tenant account.' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_direct_tenant_archive() from public, anon, authenticated;
drop trigger if exists tenants_guard_direct_archive on public.tenants;
create trigger tenants_guard_direct_archive before update of archived_at,archived_by on public.tenants
for each row execute function mushavo_private.guard_direct_tenant_archive();
drop trigger if exists tenant_profiles_guard_direct_archive on public.profiles;
create trigger tenant_profiles_guard_direct_archive before update of archived_at,archived_by on public.profiles
for each row execute function mushavo_private.guard_direct_tenant_archive();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id,old.landlord_id,old.tenant_id) is not distinct from
                           (new.unit_id,new.landlord_id,new.tenant_id)
    and (new.status <> 'active' or old.status = 'active') then return new; end if;
  perform 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
    and t.profile_id is not null and t.invite_accepted and t.archived_at is null for share;
  if not found or new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id,landlord_id,unit_id,status
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Ending the final permitted lease derives vacancy through its nested trigger.
-- Direct vacancy edits still require the dedicated action permission.
create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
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

commit;
