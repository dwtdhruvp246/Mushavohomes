-- Signed inspection revisions: preserve the signed record and its evidence.
alter table public.property_inspections
  add column if not exists revises_inspection_id uuid references public.property_inspections(id) on delete restrict,
  add column if not exists revision_number integer not null default 1 check (revision_number >= 1);
create unique index if not exists inspections_one_successor
  on public.property_inspections(revises_inspection_id) where revises_inspection_id is not null;

create or replace function public.prevent_locked_inspection_changes()
returns trigger language plpgsql set search_path = public as $$
begin
  if old.status = 'locked' then
    raise exception 'Locked inspection records cannot be changed.';
  end if;
  if tg_op = 'DELETE' then
    if old.tenant_signed_at is not null then raise exception 'Signed inspection records cannot be deleted.'; end if;
    return old;
  end if;
  if old.tenant_signed_at is not null then
    -- Management may seal a signed record, but cannot change anything the tenant signed.
    if new.status <> 'locked' or
       (to_jsonb(new) - array['status','locked_by','locked_at','updated_at','updated_by']) is distinct from
       (to_jsonb(old) - array['status','locked_by','locked_at','updated_at','updated_by']) then
      raise exception 'Signed inspection records cannot be edited. Create a revision instead.';
    end if;
  end if;
  if (old.revises_inspection_id, old.revision_number) is distinct from
     (new.revises_inspection_id, new.revision_number) then
    raise exception 'Inspection revision lineage cannot change.';
  end if;
  if old.revises_inspection_id is not null and old.tenant_signed_at is null and new.status='locked' then
    raise exception 'A revised inspection requires a fresh tenant signature before locking.';
  end if;
  if new.status = 'locked' then
    new.locked_at := coalesce(new.locked_at,now()); new.locked_by := coalesce(new.locked_by,auth.uid());
  end if;
  new.updated_at := greatest(clock_timestamp(), old.updated_at + interval '1 microsecond');
  new.updated_by := coalesce(auth.uid(),new.updated_by);
  return new;
end;
$$;
drop trigger if exists property_inspections_lock_guard on public.property_inspections;
create trigger property_inspections_lock_guard before update or delete on public.property_inspections
  for each row execute function public.prevent_locked_inspection_changes();

create or replace function public.create_inspection_revision(p_original_id uuid)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare original public.property_inspections; draft public.property_inspections;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_original_id) then
    raise exception 'No permission to revise this inspection.';
  end if;
  select * into original from public.property_inspections where id=p_original_id for update;
  if not found or original.tenant_signed_at is null then raise exception 'Only a signed inspection can be revised.'; end if;
  if not exists (select 1 from public.leases l join public.tenants t on t.id=l.tenant_id
       join public.units u on u.id=l.unit_id join public.properties p on p.id=u.property_id
       where l.id=original.lease_id and l.tenant_id=original.tenant_id and l.unit_id=original.unit_id
       and l.landlord_id=original.landlord_id and p.id=original.property_id and p.landlord_id=l.landlord_id
       and t.landlord_id=l.landlord_id and t.profile_id is not null and t.archived_at is null) then
    raise exception 'Original lease and tenant relationship are not available for a new signature.';
  end if;
  select * into draft from public.property_inspections where revises_inspection_id=original.id;
  if found then
    if draft.tenant_signed_at is not null or draft.status='locked' then
      raise exception 'A newer signed inspection exists. Open the latest version.';
    end if;
    return draft;
  end if;
  insert into public.property_inspections
    (landlord_id,property_id,unit_id,lease_id,tenant_id,maintenance_request_id,inspection_type,status,scheduled_for,
     inspected_at,inspector_profile_id,meter_readings,room_conditions,summary_notes,deposit_deduction_amount,
     deposit_deduction_notes,compared_to_inspection_id,revises_inspection_id,revision_number,created_by,updated_by)
  values (original.landlord_id,original.property_id,original.unit_id,original.lease_id,original.tenant_id,
    original.maintenance_request_id,original.inspection_type,'draft',original.scheduled_for,original.inspected_at,
    auth.uid(),original.meter_readings,original.room_conditions,original.summary_notes,original.deposit_deduction_amount,
    original.deposit_deduction_notes,original.compared_to_inspection_id,original.id,original.revision_number+1,auth.uid(),auth.uid())
  returning * into draft;
  return draft;
end;
$$;

-- Delegate business validation to the existing save. A stale editor must reload, not overwrite.
create or replace function public.save_inspection_version(
  p_inspection_id uuid, p_unit_id uuid, p_inspection_type text, p_status text, p_scheduled_for date,
  p_inspected_at timestamptz, p_compared_to_inspection_id uuid,p_meter_readings jsonb,p_room_conditions jsonb,
  p_summary_notes text,p_deposit_deduction_amount numeric,p_deposit_deduction_notes text,p_expected_updated_at timestamptz
) returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare old_row public.property_inspections;
begin
  if p_inspection_id is not null then
    if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then raise exception 'No permission to edit this inspection.'; end if;
    select * into old_row from public.property_inspections where id=p_inspection_id for update;
    if not found or p_expected_updated_at is null or old_row.updated_at is distinct from p_expected_updated_at then
      raise exception 'Inspection changed. Refresh and review the latest version.';
    end if;
  end if;
  return public.save_property_inspection(p_inspection_id,p_unit_id,p_inspection_type,p_status,p_scheduled_for,p_inspected_at,
    p_compared_to_inspection_id,p_meter_readings,p_room_conditions,p_summary_notes,p_deposit_deduction_amount,p_deposit_deduction_notes);
end;
$$;

-- Leave the old signature installed, but it can only be called by the checked wrapper.
revoke execute on function public.tenant_sign_inspection(uuid,text) from public, anon, authenticated;
create or replace function public.sign_inspection_version(p_inspection_id uuid,p_signature_name text,p_expected_updated_at timestamptz)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare inspected public.property_inspections;
begin
  if auth.uid() is null or not public.can_access_inspection(p_inspection_id) then raise exception 'Inspection could not be signed.'; end if;
  select * into inspected from public.property_inspections where id=p_inspection_id for update;
  if not found or p_expected_updated_at is null or inspected.updated_at is distinct from p_expected_updated_at then
    raise exception 'Inspection changed. Refresh and review the latest version before signing.';
  end if;
  return public.tenant_sign_inspection(p_inspection_id,p_signature_name);
end;
$$;

-- File registration/deletion and signing serialize on the same parent. Advance the review timestamp for evidence changes.
create or replace function public.guard_inspection_evidence_changes()
returns trigger language plpgsql security definer set search_path = public as $$
declare target_id uuid; inspected public.property_inspections;
begin
  target_id := case when tg_op='DELETE' then old.inspection_id else new.inspection_id end;
  if tg_op='UPDATE' and (new.inspection_id,new.object_path) is distinct from (old.inspection_id,old.object_path) then
    raise exception 'Inspection evidence cannot be moved.';
  end if;
  select * into inspected from public.property_inspections where id=target_id for update;
  -- Parent delete may cascade only for an unsigned, unlocked original (the parent guard enforces it).
  if not found and tg_op='DELETE' then return old; end if;
  if not found or inspected.status='locked' or inspected.tenant_signed_at is not null then
    raise exception 'Signed or locked inspection evidence cannot change.';
  end if;
  update public.property_inspections set updated_at=clock_timestamp() where id=target_id;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
drop trigger if exists inspection_evidence_content_guard on public.inspection_files;
create trigger inspection_evidence_content_guard before insert or update or delete on public.inspection_files
  for each row execute function public.guard_inspection_evidence_changes();

create or replace function public.register_inspection_version_file(p_inspection_id uuid,p_file_kind text,
  p_room_name text,p_caption text,p_object_path text,p_mime_type text,p_file_size bigint,p_expected_updated_at timestamptz)
returns public.property_inspections language plpgsql security definer set search_path = public as $$
declare inspected public.property_inspections;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then raise exception 'No permission to add evidence.'; end if;
  select * into inspected from public.property_inspections where id=p_inspection_id for update;
  if not found or p_expected_updated_at is null or inspected.updated_at is distinct from p_expected_updated_at then
    raise exception 'Inspection changed. Refresh and review the latest version.';
  end if;
  perform public.register_inspection_file(p_inspection_id,p_file_kind,p_room_name,p_caption,p_object_path,p_mime_type,p_file_size);
  select * into inspected from public.property_inspections where id=p_inspection_id;
  return inspected;
end;
$$;

-- Storage uses this helper for INSERT, UPDATE and DELETE. Registered bytes are never overwritten:
-- for unsigned evidence remove its metadata first (which advances the review timestamp).
create or replace function public.can_manage_inspection_file(p_object_name text)
returns boolean language plpgsql volatile security definer set search_path = public as $$
declare target_id uuid := public.inspection_file_inspection_id(p_object_name); inspected public.property_inspections;
begin
  if auth.uid() is null or target_id is null or not public.can_manage_inspection(target_id) then return false; end if;
  select * into inspected from public.property_inspections where id=target_id for update;
  return found and inspected.landlord_id::text=split_part(p_object_name,'/',1)
    and inspected.status<>'locked' and inspected.tenant_signed_at is null
    and not exists(select 1 from public.inspection_files where object_path=p_object_name);
end;
$$;
revoke all on function public.guard_inspection_evidence_changes() from public,anon,authenticated;
-- Stale cached clients must refresh instead of writing through unversioned RPCs. Some earlier
-- installations also have a lease-argument overload. Target only this inspection surface.
do $inspection_acl$
declare old_save regprocedure;
begin
  for old_save in select p.oid::regprocedure from pg_proc p
    where p.pronamespace='public'::regnamespace and p.proname in ('save_property_inspection','register_inspection_file')
  loop execute format('revoke execute on function %s from public, anon, authenticated',old_save); end loop;
end;
$inspection_acl$;
revoke all on function public.register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz) from public,anon;
grant execute on function public.register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz) to authenticated;
revoke all on function public.create_inspection_revision(uuid),public.sign_inspection_version(uuid,text,timestamptz),
  public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz) from public,anon;
grant execute on function public.create_inspection_revision(uuid),public.sign_inspection_version(uuid,text,timestamptz),
  public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz) to authenticated;
notify pgrst, 'reload schema';
-- End signed inspection revisions.
