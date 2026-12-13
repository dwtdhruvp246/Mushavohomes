begin;

-- Check pending invitations at issue and on changes, without broadening
-- access to company grants or properties. Acceptance retains its own check.
create or replace function mushavo_private.check_management_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  grant_row public.management_landlord_permissions%rowtype;
  assign_all boolean := coalesce((new.metadata ->> 'all_properties')::boolean, false);
  selected_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  -- A company without a landlord can invite an unassigned employee.
  if new.landlord_id is null and not assign_all and selected_ids = '[]'::jsonb then
    return new;
  end if;

  select mlp.* into grant_row
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = (new.metadata ->> 'management_company_id')::uuid
      and mlp.landlord_id = new.landlord_id and mlp.status = 'approved';

  if not found or (assign_all and not grant_row.all_properties) or exists (
    select 1 from jsonb_array_elements_text(selected_ids) as requested(id)
    where not exists (
      select 1 from public.properties pr
      where pr.id = requested.id::uuid and pr.landlord_id = new.landlord_id
        and pr.archived_at is null and (grant_row.all_properties or pr.id = any(grant_row.property_ids))
    )
  ) then
    raise exception 'Choose only properties granted by the selected landlord to this company.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.check_management_staff_invite_scope() from public, anon, authenticated;

drop trigger if exists management_staff_invite_scope on public.invite_tokens;
create trigger management_staff_invite_scope
before insert or update of role, landlord_id, metadata, used, expires_at on public.invite_tokens
for each row when (new.role = 'management_staff' and not new.used)
execute function mushavo_private.check_management_staff_invite_scope();

commit;
