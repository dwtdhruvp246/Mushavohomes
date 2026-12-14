begin;

-- Count the same staff and pending invitations for both paths. Only an
-- UPDATE of the same pending invitation can exclude its existing slot.
create or replace function mushavo_private.personal_staff_slot_available(
  p_landlord_id uuid, p_existing_invite uuid
) returns boolean language sql stable security invoker set search_path = '' as $$
  with limit_row as (
    select coalesce(ls.personal_staff_limit, 0) as personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    (
      select count(distinct sp.staff_profile_id)
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = p_landlord_id
        and sp.status = 'approved'
        and p.role = 'staff'
        and coalesce(p.staff_type, 'landlord') = 'landlord'
        and p.archived_at is null
    ) + (
      select count(*)
      from public.invite_tokens it
      where it.landlord_id = p_landlord_id
        and it.id is distinct from p_existing_invite
        and it.role = 'staff'
        and it.used = false
        and it.expires_at > now()
        and coalesce(it.metadata ->> 'staff_type', 'landlord') = 'landlord'
        and not exists (
          select 1
          from public.staff_permissions sp
          join public.profiles p on p.id = sp.staff_profile_id
          where sp.landlord_id = p_landlord_id
            and sp.status = 'approved'
            and p.role = 'staff'
            and coalesce(p.staff_type, 'landlord') = 'landlord'
            and p.archived_at is null
            and lower(p.email) = lower(it.email)
        )
    )
  ) < coalesce((select personal_staff_limit from limit_row), 0)
$$;
revoke all on function mushavo_private.personal_staff_slot_available(uuid,uuid) from public, anon;
grant execute on function mushavo_private.personal_staff_slot_available(uuid,uuid) to authenticated;

-- The existing INSERT policy always counts every active invitation.
create or replace function public.landlord_can_invite_personal_staff(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select mushavo_private.personal_staff_slot_available(p_landlord_id, null)
$$;

-- Permissive policies combine with OR. Compare the actual locked row to its
-- replacement so no other invite can be converted, renewed or reassigned.
create or replace function mushavo_private.guard_personal_staff_invite_edit()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  flags text[];
  property_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  if old.landlord_id is distinct from auth.uid() or old.role <> 'staff'
     or coalesce(old.metadata ->> 'staff_type', 'landlord') <> 'landlord'
     or old.used or old.accepted_by is not null or old.expires_at <= now()
     or (to_jsonb(new) - 'metadata') is distinct from (to_jsonb(old) - 'metadata')
     or jsonb_typeof(new.metadata) is distinct from 'object' then
    raise exception 'Only permissions on your pending staff invitation can be changed.' using errcode = '42501';
  end if;

  -- Match the invitation acceptance routine's boolean permission columns.
  select array_agg(a.attname::text) into flags
    from pg_catalog.pg_attribute a
    where a.attrelid = 'public.staff_permissions'::regclass and a.attnum > 0
      and not a.attisdropped and a.atttypid = 'boolean'::regtype
      and left(a.attname::text,4) = 'can_';
  flags := flags || array['all_properties'];
  if (new.metadata - flags - 'property_ids') is distinct from (old.metadata - flags - 'property_ids')
     or exists (select from jsonb_each(new.metadata) e
                where e.key = any(flags) and jsonb_typeof(e.value) <> 'boolean') then
    raise exception 'Only staff permissions and property selection can be edited.' using errcode = '42501';
  end if;

  if jsonb_typeof(property_ids) <> 'array'
     or (property_ids = '[]'::jsonb and not coalesce((new.metadata ->> 'all_properties')::boolean, false))
     or exists (
       select from jsonb_array_elements_text(property_ids) requested(id)
       where not exists (
         select from public.properties p where p.id = requested.id::uuid
           and p.landlord_id = old.landlord_id and p.archived_at is null
       )
     ) then
    raise exception 'Choose active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_personal_staff_invite_edit() from public, anon, authenticated;

-- Trusted acceptance runs as the function owner. Only direct client edits
-- need this guard. Company staff and independent manager invites stay separate.
drop trigger if exists personal_staff_invite_edit on public.invite_tokens;
create trigger personal_staff_invite_edit before update on public.invite_tokens
for each row when (current_user = 'authenticated' and (
  (old.role = 'staff' and old.landlord_id is not null)
  or (new.role = 'staff' and new.landlord_id is not null)
)) execute function mushavo_private.guard_personal_staff_invite_edit();

drop policy if exists "landlord edits pending personal staff permissions" on public.invite_tokens;
create policy "landlord edits pending personal staff permissions"
on public.invite_tokens for update to authenticated
using (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
)
with check (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
  and mushavo_private.personal_staff_slot_available(landlord_id,id)
);

commit;
