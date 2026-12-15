-- A manager can have permission for multiple landlords at once. Validate the
-- stored association independently of those permissions. Existing repairs are
-- untouched, including historical requests without a linked lease.
begin;

create or replace function mushavo_private.check_repair_owner()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- A second tab can finish uploading after the first has registered its photo.
    -- Check the locked row and keep the winner, even if both clients saw an empty path.
    if coalesce(nullif(old.photo_path, ''), nullif(old.photo_url, '')) is not null
       and (new.photo_path is distinct from old.photo_path or new.photo_url is distinct from old.photo_url) then
      raise exception 'Refresh the saved request before attaching another photo.' using errcode = '23514';
    end if;
    -- An existing repair can still be serviced after the tenancy ends.
    if new.unit_id is not distinct from old.unit_id and new.landlord_id is not distinct from old.landlord_id
       and new.lease_id is not distinct from old.lease_id then
      return new;
    end if;
  end if;

  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id)
     or (new.lease_id is not null and not exists (
       select 1 from public.leases l
       where l.id = new.lease_id and l.unit_id = new.unit_id
         and l.landlord_id = new.landlord_id and l.status = 'active'
     )) then
    raise exception 'The repair must match the unit and landlord, with a current lease if one is supplied.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_repair_owner() from public, anon, authenticated;
drop trigger if exists maintenance_owner_scope_check on public.maintenance_requests;
create trigger maintenance_owner_scope_check after insert or update of unit_id, landlord_id, lease_id, photo_path, photo_url
  on public.maintenance_requests for each row execute function mushavo_private.check_repair_owner();

commit;
