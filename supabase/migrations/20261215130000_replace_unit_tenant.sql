begin;

-- Change Tenant uses one transaction. Keep the caller's policies, including
-- property scope, and let the existing lease triggers maintain occupancy.
create or replace function public.replace_unit_tenant(
  p_unit_id uuid, p_expected_lease_id uuid, p_tenant_id uuid,
  p_start_date date, p_end_date date, p_monthly_rent numeric,
  p_deposit_amount numeric, p_deposit_paid boolean
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
  replacement_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  -- No unit edit grant is required. The conditional lease UPDATE below
  -- serializes concurrent changes to the reviewed tenancy.
  select p.landlord_id into owner_id
    from public.units u join public.properties p on p.id = u.property_id
    where u.id = p_unit_id and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null;
  if not found or (case public.current_profile_role()
    when 'landlord' then actor = owner_id
    when 'staff' then public.staff_permission_flag('can_create_leases')
                      and public.staff_permission_flag('can_terminate_leases')
    when 'management_leader' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    when 'management_staff' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    else false end) is not true then
    raise exception 'Review the occupied unit and your permissions to create and end leases.' using errcode = '42501';
  end if;

  if p_start_date is null or p_end_date is null or not isfinite(p_start_date)
     or not isfinite(p_end_date) or p_end_date < p_start_date then
    raise exception 'Choose valid lease dates. The end date cannot precede the start date.' using errcode = '23514';
  end if;
  if p_monthly_rent is null or p_monthly_rent not between 0 and 9999999999.99
     or p_monthly_rent <> round(p_monthly_rent, 2)
     or p_deposit_amount is null or p_deposit_amount not between 0 and 9999999999.99
     or p_deposit_amount <> round(p_deposit_amount, 2) or p_deposit_paid is null then
    raise exception 'Check the rent, deposit and payment status. Enter non-negative amounts with at most two decimal places.' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.tenants t where t.id = p_tenant_id and t.landlord_id = owner_id
      and t.invite_accepted and t.profile_id is not null and t.archived_at is null
  ) then
    raise exception 'Select a tenant who has accepted this landlord relationship.' using errcode = '23514';
  end if;

  -- Match only the active lease the user reviewed. A stale retry must never
  -- terminate its replacement. A denied or suppressed update can affect zero rows.
  update public.leases set status = 'terminated'
    where id = p_expected_lease_id and unit_id = p_unit_id and landlord_id = owner_id
      and status = 'active' and tenant_id <> p_tenant_id;
  if not found then
    raise exception 'The lease changed or the tenant is unchanged. Refresh and review the unit.' using errcode = '23514';
  end if;

  -- The scoped read policy looks up the lease by ID. It cannot see the
  -- new row during INSERT ... RETURNING. Verify it in the next statement.
  replacement_id := gen_random_uuid();
  insert into public.leases (
    id, unit_id, landlord_id, tenant_id, start_date, end_date,
    monthly_rent, deposit_amount, deposit_paid, status
  ) values (
    replacement_id, p_unit_id, owner_id, p_tenant_id, p_start_date, p_end_date,
    p_monthly_rent, p_deposit_amount, p_deposit_paid, 'active'
  );

  if not found or not exists (
    select 1 from public.leases l join public.units u on u.id = l.unit_id
      join public.properties p on p.id = u.property_id
    where l.id = replacement_id and l.unit_id = p_unit_id and l.tenant_id = p_tenant_id
      and l.landlord_id = owner_id and l.status = 'active' and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null and p.landlord_id = owner_id
  ) or not exists (
    select 1 from public.leases where id = p_expected_lease_id and status = 'terminated'
  ) then
    raise exception 'Could not verify the replacement. No changes were saved.' using errcode = '23514';
  end if;
  return replacement_id;
end;
$$;

revoke all on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) from public, anon, authenticated, service_role;
grant execute on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
