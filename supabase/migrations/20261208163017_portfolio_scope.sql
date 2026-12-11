-- Resolve the real property's owner before accepting a delegated property grant.
create schema if not exists mushavo_private;

create or replace function public.staff_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.staff_permissions sp on sp.landlord_id = p.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where p.id = p_property_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.archived_at is null and actor.access_suspended_at is null
      and actor.landlord_id = p.landlord_id and sp.status = 'approved'
      and (sp.all_properties or p.id = any(sp.property_ids))
  )
$$;

create or replace function public.management_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.management_landlord_permissions mlp on mlp.landlord_id = p.landlord_id
    join public.management_companies mc on mc.id = mlp.management_company_id
    join public.profiles actor on actor.id = auth.uid()
    where p.id = p_property_id and mc.archived_at is null and mlp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (mlp.all_properties or p.id = any(mlp.property_ids))
      and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = p.landlord_id and exists (
          select 1 from public.management_staff_permissions msp
          where msp.management_company_id = mc.id and msp.staff_profile_id = actor.id
            and msp.status = 'approved' and (msp.all_properties or p.id = any(msp.property_ids))
        )))
  )
$$;

-- An unassigned tenant belongs to a whole-portfolio assignment. For a limited
-- assignment, the tenant must have a lease at one of the permitted properties.
create or replace function public.staff_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.staff_permissions sp on sp.landlord_id = t.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where t.id = p_tenant_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.landlord_id = t.landlord_id and sp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (sp.all_properties or exists (
        select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
          and public.staff_can_access_unit(l.unit_id)))
  )
$$;

create or replace function public.management_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.management_landlord_permissions mlp on mlp.landlord_id = t.landlord_id and mlp.status = 'approved'
    join public.management_companies mc on mc.id = mlp.management_company_id and mc.archived_at is null
    join public.profiles actor on actor.id = auth.uid() and actor.archived_at is null and actor.access_suspended_at is null
    where t.id = p_tenant_id and (
      (mlp.all_properties and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = t.landlord_id and exists (
          select 1 from public.management_staff_permissions msp where msp.management_company_id = mc.id
            and msp.staff_profile_id = actor.id and msp.status = 'approved' and msp.all_properties))))
      or exists (select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
                 and public.management_can_access_unit(l.unit_id)))
  )
$$;

-- Private owner lookups avoid RLS recursion when two related tables have policies
-- referring to one another. They are never exposed as public RPCs.
create or replace function mushavo_private.property_owner(p_property uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.properties p where p.id = p_property
$$;
create or replace function mushavo_private.unit_owner(p_unit uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.units u join public.properties p on p.id = u.property_id where u.id = p_unit
$$;
create or replace function mushavo_private.lease_owner(p_lease uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select l.landlord_id from public.leases l where l.id = p_lease
    and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
$$;
revoke all on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) from public, anon;
grant usage on schema mushavo_private to authenticated;
grant execute on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) to authenticated;

create or replace function mushavo_private.guard_tenant_relationship()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user not in ('anon','authenticated') then return new; end if;
  if tg_op = 'INSERT' then
    if new.profile_id is null and not new.invite_accepted then return new; end if;
  elsif new.profile_id is not distinct from old.profile_id
        and new.invite_accepted is not distinct from old.invite_accepted
        and new.landlord_id is not distinct from old.landlord_id then
    return new;
  end if;
  raise exception 'Tenant relationships must be changed through the invitation or account workflow.' using errcode = '42501';
end;
$$;
revoke all on function mushavo_private.guard_tenant_relationship() from public, anon, authenticated;
drop trigger if exists tenants_guard_api_relationship on public.tenants;
create trigger tenants_guard_api_relationship before insert or update of profile_id, invite_accepted, landlord_id
on public.tenants for each row execute function mushavo_private.guard_tenant_relationship();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.landlord_id, old.tenant_id) is not distinct from
                           (new.unit_id, new.landlord_id, new.tenant_id) then return new; end if;
  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) or not exists (
    select 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
      and t.profile_id is not null and t.invite_accepted and t.archived_at is null
  ) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_lease_relationship() from public, anon, authenticated;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id, landlord_id, unit_id
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Check one landlord contract and its parent permission flags together.
create or replace function public.management_permission_flag(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  allowed boolean;
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  select bool_or((
    case flag_name
    when 'can_view_properties' then mlp.can_view_properties
    when 'can_add_properties' then mlp.can_add_properties
    when 'can_edit_properties' then mlp.can_edit_properties
    when 'can_archive_properties' then mlp.can_archive_properties
    when 'can_view_units' then mlp.can_view_units
    when 'can_add_units' then mlp.can_add_units
    when 'can_edit_units' then mlp.can_edit_units
    when 'can_archive_units' then mlp.can_archive_units
    when 'can_mark_units_vacant' then mlp.can_mark_units_vacant
    when 'can_view_tenants' then mlp.can_view_tenants
    when 'can_add_tenants' then mlp.can_add_tenants
    when 'can_edit_tenants' then mlp.can_edit_tenants
    when 'can_archive_tenants' then mlp.can_archive_tenants
    when 'can_view_leases' then mlp.can_view_leases or mlp.can_manage_leases
    when 'can_create_leases' then mlp.can_create_leases or mlp.can_manage_leases
    when 'can_edit_leases' then mlp.can_edit_leases or mlp.can_manage_leases
    when 'can_terminate_leases' then mlp.can_terminate_leases or mlp.can_manage_leases
    when 'can_view_lease_documents' then mlp.can_view_lease_documents or mlp.can_manage_leases
    when 'can_upload_lease_documents' then mlp.can_upload_lease_documents or mlp.can_manage_leases
    when 'can_log_payments' then mlp.can_log_payments
    when 'can_reject_payments' then mlp.can_reject_payments
    when 'can_view_payment_proofs' then mlp.can_view_payment_proofs
    when 'can_manage_maintenance' then mlp.can_manage_maintenance
    when 'can_create_maintenance' then mlp.can_create_maintenance
    when 'can_assign_maintenance' then mlp.can_assign_maintenance
    when 'can_add_resolution_notes' then mlp.can_add_resolution_notes
    when 'can_view_payments' then mlp.can_view_payments
    when 'can_verify_payments' then mlp.can_verify_payments
    when 'can_manage_staff' then mlp.can_manage_staff
    when 'can_view_finance' then mlp.can_view_finance
    when 'can_publish_listings' then mlp.can_publish_listings
    when 'can_manage_leads' then mlp.can_manage_leads
    when 'can_schedule_viewings' then mlp.can_schedule_viewings
    else false
    end
  )
  and (
    profile_role <> 'management_staff'
    or case flag_name
      when 'can_view_properties' then msp.can_view_properties
      when 'can_add_properties' then msp.can_add_properties
      when 'can_edit_properties' then msp.can_edit_properties
      when 'can_archive_properties' then msp.can_archive_properties
      when 'can_view_units' then msp.can_view_units
      when 'can_add_units' then msp.can_add_units
      when 'can_edit_units' then msp.can_edit_units
      when 'can_archive_units' then msp.can_archive_units
      when 'can_mark_units_vacant' then msp.can_mark_units_vacant
      when 'can_view_tenants' then msp.can_view_tenants
      when 'can_add_tenants' then msp.can_add_tenants
      when 'can_edit_tenants' then msp.can_edit_tenants
      when 'can_archive_tenants' then msp.can_archive_tenants
      when 'can_view_leases' then msp.can_view_leases or msp.can_manage_leases
      when 'can_create_leases' then msp.can_create_leases or msp.can_manage_leases
      when 'can_edit_leases' then msp.can_edit_leases or msp.can_manage_leases
      when 'can_terminate_leases' then msp.can_terminate_leases or msp.can_manage_leases
      when 'can_view_lease_documents' then msp.can_view_lease_documents or msp.can_manage_leases
      when 'can_upload_lease_documents' then msp.can_upload_lease_documents or msp.can_manage_leases
      when 'can_log_payments' then msp.can_log_payments
      when 'can_reject_payments' then msp.can_reject_payments
      when 'can_view_payment_proofs' then msp.can_view_payment_proofs
      when 'can_manage_maintenance' then msp.can_manage_maintenance
      when 'can_create_maintenance' then msp.can_create_maintenance
      when 'can_assign_maintenance' then msp.can_assign_maintenance
      when 'can_add_resolution_notes' then msp.can_add_resolution_notes
      when 'can_view_payments' then msp.can_view_payments
      when 'can_verify_payments' then msp.can_verify_payments
      when 'can_manage_staff' then msp.can_manage_staff
      when 'can_view_finance' then msp.can_view_finance
      when 'can_publish_listings' then msp.can_publish_listings
      when 'can_manage_leads' then msp.can_manage_leads
      when 'can_schedule_viewings' then msp.can_schedule_viewings
      else false
    end
  ))
  into allowed
  from public.management_landlord_permissions mlp
  left join public.management_staff_permissions msp
    on msp.management_company_id = mlp.management_company_id
    and msp.staff_profile_id = auth.uid()
    and msp.status = 'approved'
  where mlp.landlord_id = p_landlord_id
    and mlp.management_company_id = public.current_management_company_id()
    and mlp.status = 'approved'
    and (
      profile_role <> 'management_staff'
      or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
    )
  ;

  if not coalesce(allowed, false) then
    return false;
  end if;

  if flag_name in ('can_add_properties', 'can_edit_properties', 'can_archive_properties') then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name = 'can_view_units' then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name in ('can_add_units', 'can_edit_units', 'can_archive_units', 'can_mark_units_vacant') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_add_tenants', 'can_edit_tenants', 'can_archive_tenants') then
    return public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name = 'can_view_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name = 'can_create_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id) and public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name in ('can_edit_leases', 'can_terminate_leases', 'can_view_lease_documents', 'can_upload_lease_documents', 'can_manage_leases') then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_publish_listings', 'can_manage_leads', 'can_schedule_viewings') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  return true;
end;
$$;

create or replace function public.property_unit_permission_allowed(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if profile_role = 'landlord' then
    return auth.uid() = p_landlord_id;
  end if;

  if profile_role = 'staff' then
    return public.current_landlord_id() = p_landlord_id and public.staff_permission_flag(flag_name);
  end if;

  if profile_role in ('management_leader', 'management_staff') then
    return public.management_permission_flag(flag_name, p_landlord_id);
  end if;

  return false;
end;
$$;

revoke all on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) from public, anon;
grant execute on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) to authenticated;

create or replace function public.enforce_property_update_permissions()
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
    old.name is distinct from new.name
    or old.address is distinct from new.address
    or old.city is distinct from new.city
  ) and not public.property_unit_permission_allowed('can_edit_properties', old.landlord_id) then
    raise exception 'Missing permission: edit properties.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_properties', old.landlord_id) then
    raise exception 'Missing permission: archive properties.';
  end if;

  return new;
end;
$$;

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
  ) and not public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id)) then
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

create or replace function public.enforce_lease_update_permissions()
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
    old.unit_id is distinct from new.unit_id
    or old.tenant_id is distinct from new.tenant_id
    or old.start_date is distinct from new.start_date
    or old.end_date is distinct from new.end_date
    or old.monthly_rent is distinct from new.monthly_rent
    or old.deposit_amount is distinct from new.deposit_amount
    or old.deposit_paid is distinct from new.deposit_paid
  ) and not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
    raise exception 'Missing permission: edit leases.';
  end if;

  if old.status is distinct from new.status then
    if new.status = 'terminated' then
      if not (
        public.property_unit_permission_allowed('can_terminate_leases', old.landlord_id)
        or public.property_unit_permission_allowed('can_mark_units_vacant', old.landlord_id)
      ) then
        raise exception 'Missing permission: terminate leases.';
      end if;
    elsif not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
      raise exception 'Missing permission: edit leases.';
    end if;
  end if;

  if (
    old.lease_document_url is distinct from new.lease_document_url
    or old.lease_document_path is distinct from new.lease_document_path
    or old.lease_document_name is distinct from new.lease_document_name
    or old.lease_document_size is distinct from new.lease_document_size
    or old.lease_document_uploaded_by is distinct from new.lease_document_uploaded_by
    or old.lease_document_uploaded_at is distinct from new.lease_document_uploaded_at
  ) and not public.property_unit_permission_allowed('can_upload_lease_documents', old.landlord_id) then
    raise exception 'Missing permission: upload lease PDFs.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_tenant_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if current_setting('request.mushavo_tenant_self_write', true) = 'true' then
    return new;
  end if;

  if profile_role in ('super_admin', 'landlord') then
    return new;
  end if;

  if (
    lower(old.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
    and public.tenant_link_allowed(old.id, old.landlord_id, old.email)
  ) then
    if (
      old.profile_id is distinct from new.profile_id
      or old.invite_accepted is distinct from new.invite_accepted
    )
    and old.landlord_id is not distinct from new.landlord_id
    and old.full_name is not distinct from new.full_name
    and old.phone is not distinct from new.phone
    and old.email is not distinct from new.email
    and old.id_number is not distinct from new.id_number
    and old.archived_at is not distinct from new.archived_at
    and old.archived_by is not distinct from new.archived_by then
      return new;
    end if;
  end if;

  if (
    old.full_name is distinct from new.full_name
    or old.phone is distinct from new.phone
    or old.email is distinct from new.email
    or old.id_number is distinct from new.id_number
  ) and not public.property_unit_permission_allowed('can_edit_tenants', old.landlord_id) then
    raise exception 'Missing permission: edit tenants.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_tenants', old.landlord_id) then
    raise exception 'Missing permission: archive tenants.';
  end if;

  if (
    old.landlord_id is distinct from new.landlord_id
    or old.profile_id is distinct from new.profile_id
    or old.invite_token is distinct from new.invite_token
    or old.invite_accepted is distinct from new.invite_accepted
  ) then
    raise exception 'Missing permission: update tenant system fields.';
  end if;

  return new;
end;
$$;

create or replace function public.can_read_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
        or t.profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_manage_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      join public.tenants t on t.id = l.tenant_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
$$;

create or replace function public.can_manage_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
          or (t.profile_id = auth.uid() and ps.status = 'pending')
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
        )
    )
$$;

create or replace function public.can_read_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_manage_maintenance')
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_create_inspection_for_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.properties p on p.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_unit(u.id)
        or p.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(u.id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
            or public.staff_permission_flag('can_edit_units')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(u.id)
          and (
            public.current_profile_role() = 'management_leader'
            or public.management_permission_flag('can_manage_maintenance', p.landlord_id)
            or public.management_permission_flag('can_create_maintenance', p.landlord_id)
            or public.management_permission_flag('can_add_resolution_notes', p.landlord_id)
            or public.management_permission_flag('can_edit_units', p.landlord_id)
          )
        )
      )
  )
$$;

create or replace function public.current_user_can_access_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments') or public.staff_permission_flag('can_view_finance'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id) or public.management_permission_flag('can_view_finance', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.current_user_can_manage_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_log_payments') or public.staff_permission_flag('can_verify_payments'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_log_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  select p.landlord_id, pr.country_id
    into property_landlord, property_country
  from public.properties p
  left join public.profiles pr on pr.id = p.landlord_id
  where p.id = p_property_id;

  if property_landlord is null then
    return false;
  end if;

  role_value := public.current_profile_role();

  if public.is_super_admin() then
    return true;
  end if;

  if role_value = 'admin_staff' and public.is_admin_staff_for_country(property_country) then
    return true;
  end if;

  if auth.uid() = property_landlord then
    return true;
  end if;

  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;

  if role_value in ('management_leader', 'management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;

  return false;
end;
$$;

create or replace function public.create_tenant_invite(
  p_landlord_id uuid,
  p_full_name text,
  p_phone text,
  p_email text,
  p_id_number text
)
returns table (
  tenant_id uuid,
  invite_token text,
  tenant_email text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_name text := trim(coalesce(p_full_name, ''));
  new_token text := public.generate_invite_token(24);
  caller_role public.user_role;
  existing_tenant_profile_id uuid;
  landlord_name text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to invite tenants.';
  end if;

  if p_landlord_id is null then
    raise exception 'Landlord is required before inviting a tenant.';
  end if;

  caller_role := public.current_profile_role();

  if caller_role is null or not (
    (caller_role = 'landlord' and p_landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and p_landlord_id = public.current_landlord_id()
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and (
        public.management_permission_flag('can_add_tenants', p_landlord_id)
        or public.management_permission_flag('can_create_leases', p_landlord_id)
        or public.management_permission_flag('can_manage_leases', p_landlord_id)
      )
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = p_landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or p_landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to invite tenants for this landlord.';
  end if;

  if normalized_name = '' or normalized_email = '' then
    raise exception 'Tenant name and email are required.';
  end if;

  select p.id
  into existing_tenant_profile_id
  from public.profiles p
  where p.role = 'tenant'
    and p.archived_at is null
    and lower(p.email) = normalized_email
  limit 1;


  if exists (
    select 1
    from public.tenants t
    where t.landlord_id = p_landlord_id
      and lower(t.email) = normalized_email
      and t.archived_at is null
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    id_number,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    nullif(trim(coalesce(p_id_number, '')), ''),
    case when existing_tenant_profile_id is null then new_token else null end,
    false
  )
  returning id into tenant_id;

  if existing_tenant_profile_id is null then
    insert into public.invite_tokens (
      token,
      email,
      role,
      landlord_id,
      metadata,
      expires_at
    )
    values (
      new_token,
      normalized_email,
      'tenant',
      p_landlord_id,
      jsonb_build_object(
        'tenant_id', tenant_id,
        'full_name', normalized_name,
        'phone', coalesce(p_phone, ''),
        'id_number', coalesce(p_id_number, '')
      ),
      now() + interval '48 hours'
    );
  end if;

  if existing_tenant_profile_id is not null then
    select coalesce(nullif(trim(full_name), ''), email)
    into landlord_name
    from public.profiles
    where id = p_landlord_id;

    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      existing_tenant_profile_id,
      p_landlord_id,
      'tenant_link_request',
      coalesce(landlord_name, 'A landlord') || ' requested to link your tenant account to their property. Accept or reject this request from Notifications.',
      tenant_id,
      'pending'
    );
  end if;

  invite_token := case when existing_tenant_profile_id is null then new_token else null end;
  tenant_email := normalized_email;
  return next;
end;
$$;

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid,
  p_requester_name text,
  p_requester_email text,
  p_purpose text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_record record;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a reference request.';
  end if;

  if nullif(trim(coalesce(p_requester_name, '')), '') is null
    or nullif(trim(coalesce(p_requester_email, '')), '') is null
    or nullif(trim(coalesce(p_purpose, '')), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  select
    l.id,
    l.landlord_id,
    l.tenant_id,
    t.profile_id as tenant_profile_id
  into lease_record
  from public.leases l
  join public.tenants t on t.id = l.tenant_id
  where l.id = p_lease_id
    and l.archived_at is null
    and t.archived_at is null;

  if not found then
    raise exception 'Lease not found.';
  end if;

  if not (
    lease_record.landlord_id = auth.uid()
    or public.is_super_admin()
    or public.admin_staff_can_access_landlord(lease_record.landlord_id)
    or (public.staff_can_access_lease(lease_record.id) and public.staff_permission_flag('can_edit_leases'))
    or (public.management_can_access_lease(lease_record.id) and public.management_permission_flag('can_edit_leases', lease_record.landlord_id))
  ) then
    raise exception 'Missing permission: edit leases.';
  end if;

  insert into public.tenant_reference_requests (
    lease_id,
    landlord_id,
    tenant_id,
    requester_name,
    requester_email,
    purpose,
    consent_status
  )
  values (
    lease_record.id,
    lease_record.landlord_id,
    lease_record.tenant_id,
    trim(p_requester_name),
    lower(trim(p_requester_email)),
    trim(p_purpose),
    'pending'
  )
  returning id into request_id;

  if lease_record.tenant_profile_id is not null then
    insert into public.notifications (
      profile_id,
      landlord_id,
      type,
      title,
      message,
      related_id,
      response_status
    )
    values (
      lease_record.tenant_profile_id,
      lease_record.landlord_id,
      'tenant_reference_request',
      'Tenant reference request',
      'A rental reference request needs your consent before any details are shared.',
      request_id,
      'pending'
    );
  end if;

  return request_id;
end;
$$;

drop policy if exists "properties management read scoped" on public.properties;
create policy "properties management read scoped"
on public.properties for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_properties', properties.landlord_id)
  and public.management_can_access_property(id)
);

drop policy if exists "properties management insert scoped" on public.properties;
create policy "properties management insert scoped"
on public.properties for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_properties', properties.landlord_id)
  and public.landlord_can_add_property(landlord_id)
  and exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = public.current_management_company_id()
      and mlp.landlord_id = properties.landlord_id
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
  )
);

drop policy if exists "properties management edit scoped" on public.properties;
create policy "properties management edit scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is null
);

drop policy if exists "properties management archive scoped" on public.properties;
create policy "properties management archive scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is not null
);

drop policy if exists "units management read scoped" on public.units;
create policy "units management read scoped"
on public.units for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
);

drop policy if exists "units management insert scoped" on public.units;
create policy "units management insert scoped"
on public.units for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
);

drop policy if exists "units management edit scoped" on public.units;
create policy "units management edit scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is null
);

drop policy if exists "units management mark vacant scoped" on public.units;
create policy "units management mark vacant scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and status = 'vacant'
  and archived_at is null
);

drop policy if exists "units management archive scoped" on public.units;
create policy "units management archive scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is not null
);

drop policy if exists "tenants management read scoped" on public.tenants;
create policy "tenants management read scoped"
on public.tenants for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
);

drop policy if exists "tenants management edit scoped" on public.tenants;
create policy "tenants management edit scoped"
on public.tenants for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
);

drop policy if exists "leases management read scoped" on public.leases;
create policy "leases management read scoped"
on public.leases for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_lease(id)
  and (
    public.management_permission_flag('can_view_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_tenants', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_payments', mushavo_private.unit_owner(leases.unit_id))
  )
);

drop policy if exists "leases management insert scoped" on public.leases;
create policy "leases management insert scoped"
on public.leases for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_leases', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management update scoped" on public.leases;
create policy "leases management update scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management mark unit vacant scoped" on public.leases;
create policy "leases management mark unit vacant scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
  and status = 'terminated'
);

drop policy if exists "payment submissions management read scoped" on public.payment_submissions;
create policy "payment submissions management read scoped"
on public.payment_submissions for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payment_submissions.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payment submissions management verify scoped" on public.payment_submissions;
create policy "payment submissions management verify scoped"
on public.payment_submissions for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management read scoped" on public.payments;
create policy "payments management read scoped"
on public.payments for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payments.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management insert scoped" on public.payments;
create policy "payments management insert scoped"
on public.payments for insert to authenticated
with check (
  recorded_by = auth.uid()
  and public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "maintenance management read scoped" on public.maintenance_requests;
create policy "maintenance management read scoped"
on public.maintenance_requests for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management insert scoped" on public.maintenance_requests;
create policy "maintenance management insert scoped"
on public.maintenance_requests for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management update scoped" on public.maintenance_requests;
create policy "maintenance management update scoped"
on public.maintenance_requests for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance quotes management scoped" on public.maintenance_quotes;
create policy "maintenance quotes management scoped"
on public.maintenance_quotes for all to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
);

drop policy if exists "maintenance activity management read scoped" on public.maintenance_activity;
create policy "maintenance activity management read scoped"
on public.maintenance_activity for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and public.management_can_access_unit(mr.unit_id)
      and (
        public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
      )
  )
);

drop policy if exists "maintenance activity insert for scoped request" on public.maintenance_activity;
create policy "maintenance activity insert for scoped request"
on public.maintenance_activity for insert to authenticated
with check (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and (
        mr.landlord_id = auth.uid()
        or mr.submitted_by_profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(mr.unit_id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(mr.unit_id)
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
        )
      )
  )
);

drop policy if exists "tenant applications manage scoped" on public.tenant_applications;
create policy "tenant applications manage scoped"
on public.tenant_applications for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
);

drop policy if exists "tenant documents read scoped" on public.tenant_documents;
create policy "tenant documents read scoped"
on public.tenant_documents for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_view_leases'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_view_leases', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "tenant documents manage scoped" on public.tenant_documents;
create policy "tenant documents manage scoped"
on public.tenant_documents for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "lease lifecycle manage scoped" on public.lease_lifecycle_items;
create policy "lease lifecycle manage scoped"
on public.lease_lifecycle_items for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
);

drop policy if exists "deposit settlements manage scoped" on public.deposit_settlements;
create policy "deposit settlements manage scoped"
on public.deposit_settlements for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
);

drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
create policy "tenant reference requests manage scoped"
on public.tenant_reference_requests for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
);

-- A lookup before tenant consent confirms only whether a request can be sent.
create or replace function public.search_tenant_by_email(p_email text, p_landlord_id uuid)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  address text := lower(trim(coalesce(p_email, '')));
  actor_role public.user_role := public.current_profile_role();
begin
  if address = '' or p_landlord_id is null or not coalesce(
      (actor_role = 'landlord' and auth.uid() = p_landlord_id)
      or (actor_role = 'staff' and public.current_landlord_id() = p_landlord_id and
          (public.staff_permission_flag('can_add_tenants') or public.staff_permission_flag('can_create_leases')
           or public.staff_permission_flag('can_manage_leases')))
      or (actor_role in ('management_leader','management_staff') and
          (public.management_permission_flag('can_add_tenants',p_landlord_id)
            or public.management_permission_flag('can_create_leases',p_landlord_id)
            or public.management_permission_flag('can_manage_leases',p_landlord_id))), false) then
    raise exception 'Select an authorized landlord before searching for a tenant.' using errcode = '42501';
  end if;
  return query select null::uuid, null::text, address, null::text, exists (
    select 1 from public.profiles p where p.role = 'tenant' and p.archived_at is null and lower(p.email) = address);
end;
$$;
create or replace function public.search_tenant_by_email(p_email text)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language sql stable security invoker set search_path = '' as $$
  select * from public.search_tenant_by_email(p_email, public.current_landlord_id())
$$;
revoke all on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) from public, anon;
grant execute on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) to authenticated;

-- Validate the actual outer payment/maintenance row against its lease.
drop policy if exists "payment submissions tenant insert own" on public.payment_submissions;
create policy "payment submissions tenant insert own" on public.payment_submissions for insert to authenticated
with check (status = 'pending' and reviewed_by is null and reviewed_at is null and rejection_reason is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = payment_submissions.lease_id and l.tenant_id = payment_submissions.tenant_id
      and l.status = 'active' and t.profile_id = (select auth.uid())));

drop policy if exists "maintenance tenant insert own" on public.maintenance_requests;
create policy "maintenance tenant insert own" on public.maintenance_requests for insert to authenticated
with check (submitted_by_profile_id = (select auth.uid()) and status = 'open' and assigned_to_staff_id is null
  and completed_by is null and completed_at is null and resolved_at is null
  and final_cost is null and cancelled_at is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = maintenance_requests.lease_id and l.unit_id = maintenance_requests.unit_id
      and l.landlord_id = maintenance_requests.landlord_id and l.status = 'active' and t.profile_id = (select auth.uid())));
