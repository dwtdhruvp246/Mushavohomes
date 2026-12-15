begin;

-- A profile's primary country and its assignment rows both grant access.
-- Save the two together with the caller's existing row policies.
create or replace function public.save_admin_staff_countries(
  p_staff_id uuid, p_full_name text, p_email text, p_phone text,
  p_country_ids uuid[], p_expected_country_ids uuid[]
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  prior_primary uuid;
  prior_ids uuid[];
  requested_ids uuid[];
begin
  if public.is_super_admin() is not true or public.my_account_access_state() is distinct from 'active' then
    raise insufficient_privilege using message = 'An active super administrator is required.';
  end if;
  if public.has_recent_sign_in() is not true then
    raise sqlstate 'PT403' using message = 'Please sign in with your password again to continue.';
  end if;

  if nullif(btrim(p_full_name), '') is null or nullif(btrim(p_email), '') is null
     or cardinality(p_country_ids) is null or cardinality(p_country_ids) = 0
     or array_ndims(p_country_ids) <> 1 or p_country_ids[1] is null
     or p_expected_country_ids is null then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  -- Serialize edits to this member and reject an out-of-date selection.
  select country_id into prior_primary from public.profiles
    where id = p_staff_id and role = 'admin_staff' and archived_at is null for update;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;
  prior_ids := array(
    select country_id from public.admin_staff_country_assignments where staff_profile_id = p_staff_id
    union select prior_primary where prior_primary is not null
    order by 1
  );
  if prior_ids is distinct from array(select unnest(p_expected_country_ids) order by 1) then
    raise exception 'Country assignments changed. Refresh and review them before saving.' using errcode = '40001';
  end if;

  requested_ids := array(
    select id from public.countries where id = any(p_country_ids) and archived_at is null
    order by id for share
  );
  if cardinality(requested_ids) <> cardinality(p_country_ids) then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  update public.profiles
    set full_name = btrim(p_full_name), email = btrim(p_email), phone = coalesce(btrim(p_phone), ''),
        country_id = p_country_ids[1]
    where id = p_staff_id and role = 'admin_staff' and archived_at is null;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;

  -- Keep attribution and timestamps for countries that were not changed.
  delete from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id and country_id <> all(requested_ids);
  insert into public.admin_staff_country_assignments (staff_profile_id, country_id, assigned_by)
    select p_staff_id, id, auth.uid() from unnest(requested_ids) as requested(id)
    on conflict (staff_profile_id, country_id) do nothing;
  if requested_ids is distinct from array(
    select country_id from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id order by country_id
  ) then
    raise exception 'Could not verify country assignments. No changes were saved.' using errcode = '23514';
  end if;
  return p_staff_id;
end;
$$;

revoke all on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;
