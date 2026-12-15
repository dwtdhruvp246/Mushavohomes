-- New personal staff invitations need the same property choice as pending edits.
-- The existing capacity policy still applies. Leave previously issued links intact.
begin;

create or replace function mushavo_private.check_personal_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
  portfolio jsonb := coalesce(new.metadata -> 'all_properties', 'false'::jsonb);
begin
  if jsonb_typeof(portfolio) <> 'boolean' or jsonb_typeof(ids) <> 'array'
     or (portfolio = 'false'::jsonb and ids = '[]'::jsonb) then
    raise exception 'Select at least one property, or choose All properties.' using errcode = '23514';
  end if;
  if exists (
    select from jsonb_array_elements_text(ids) requested(id)
    where not exists (
      select from public.properties p where p.id = requested.id::uuid
        and p.landlord_id = new.landlord_id and p.archived_at is null
    )
  ) then
    raise exception 'Select active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_personal_staff_invite_scope() from public, anon, authenticated;
drop trigger if exists personal_staff_invite_scope on public.invite_tokens;
create trigger personal_staff_invite_scope before insert on public.invite_tokens
for each row when (current_user = 'authenticated' and new.role = 'staff' and new.landlord_id is not null)
execute function mushavo_private.check_personal_staff_invite_scope();

commit;
