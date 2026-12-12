begin;

-- Phase 2: the five private buckets require authenticated, operation-specific access.
-- Existing per-object grants and the restrictive session policy still apply.
-- A missing or unknown Storage operation must not fall back to a general SELECT.
-- https://supabase.com/docs/guides/storage/security/permissions
do $$
begin
  if to_regprocedure('storage.allow_any_operation(text[])') is null then
    raise exception 'Storage operation checks are required for private downloads.';
  end if;
  if not exists (select from pg_policy where polrelid = 'storage.objects'::regclass
                 and polname = 'mushavo_account_access' and not polpermissive) then
    raise exception 'Install the account access boundary before private downloads.';
  end if;
end;
$$;

update storage.buckets set public = false where public is distinct from false
  and id in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files');

-- Old records may store a Storage URL instead of a key. Match the bucket and
-- object only. Never return the URL, use its token or request an external file.
create or replace function mushavo_private.file_key(p_bucket text, p_saved text)
returns text language sql immutable strict security invoker set search_path = '' as $$
  select case when p_saved ~* '^https://' then
    replace(substring(p_saved from
      ('^https://[^/]+/storage/v1/object/(?:authenticated/|public/|sign/)?' || p_bucket || '/([^?#]+)')), '%20', ' ')
    else p_saved end
$$;
revoke all on function mushavo_private.file_key(text,text) from public, anon, authenticated;

-- A second metadata row must not turn an identity attachment into a routine
-- lease attachment. Keep the original row and bytes for a retention decision.
create or replace function mushavo_private.tenant_attachment_allowed(
  p_path text, p_landlord uuid, p_tenant uuid, p_lease uuid, p_write boolean
) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  key text := mushavo_private.file_key('tenant-documents',p_path);
begin
  if public.my_account_access_state() is distinct from 'active'
    or key is null or key !~ '^[0-9a-f-]+/[0-9a-f-]+/[a-zA-Z0-9_. -]+$' or key ~ '/[.]{1,2}$'
    or (p_write and key <> p_path)
    or split_part(key,'/',1) is distinct from p_tenant::text
    or split_part(key,'/',2) is distinct from p_lease::text then return false; end if;
  return exists (
    select from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease and l.landlord_id = p_landlord and l.tenant_id = p_tenant
      and l.landlord_id = t.landlord_id and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
      and (t.profile_id is distinct from auth.uid() or (t.invite_accepted and t.archived_at is null))
      and (public.current_profile_role() not in ('staff','management_leader','management_staff')
           or public.property_unit_permission_allowed('can_view_leases',l.landlord_id))
      and case when p_write then public.can_manage_tenant_document(key)
               else public.can_read_tenant_document(key) end
  ) and not exists (
    select from public.tenant_documents d where d.document_type = 'identity'
      and mushavo_private.file_key('tenant-documents',d.file_path) = key
  );
end;
$$;
revoke all on function mushavo_private.tenant_attachment_allowed(text,uuid,uuid,uuid,boolean) from public, anon, authenticated;
grant execute on function mushavo_private.tenant_attachment_allowed(text,uuid,uuid,uuid,boolean) to authenticated;

drop policy if exists mushavo_tenant_attachments on public.tenant_documents;
create policy mushavo_tenant_attachments on public.tenant_documents as restrictive for all to authenticated
using (document_type <> 'identity'
       and mushavo_private.tenant_attachment_allowed(file_path,landlord_id,tenant_id,lease_id,false))
with check (document_type <> 'identity' and uploaded_by = auth.uid()
       and mushavo_private.tenant_attachment_allowed(file_path,landlord_id,tenant_id,lease_id,true));

-- RLS alone does not apply to a parent deletion's foreign-key cascade.
create or replace function mushavo_private.keep_identity_attachment()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_setting('role',true) in ('anon','authenticated') then
    raise insufficient_privilege using message = 'This record requires a retention review.';
  end if;
  return old;
end;
$$;
revoke all on function mushavo_private.keep_identity_attachment() from public, anon, authenticated;
drop trigger if exists keep_identity_attachment on public.tenant_documents;
create trigger keep_identity_attachment before delete on public.tenant_documents
for each row when (old.document_type = 'identity')
execute function mushavo_private.keep_identity_attachment();

-- Scope a download to the registered object, not every file under the same
-- record's prefix. Uploads and failed-upload cleanup precede registration.
create or replace function mushavo_private.private_file_allowed(p_bucket text, p_key text, p_write boolean)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  actor_role public.user_role := public.current_profile_role();
  row_id uuid := public.media_object_row_id(p_key);
begin
  if actor is null or row_id is null or public.my_account_access_state() is distinct from 'active'
    or p_key !~ '^[0-9a-f-]+/[0-9a-f-]+/[a-zA-Z0-9_. -]+$' or p_key ~ '/[.]{1,2}$'
    or split_part(p_key,'/',2) <> row_id::text then return false; end if;

  case p_bucket
    when 'tenant-documents' then
      return exists (
        select from public.leases l where l.id = row_id
          and mushavo_private.tenant_attachment_allowed(p_key,l.landlord_id,l.tenant_id,l.id,p_write)
          and (p_write or exists (
            select from public.tenant_documents d where d.lease_id = l.id and d.tenant_id = l.tenant_id
              and d.landlord_id = l.landlord_id and d.document_type <> 'identity'
              and mushavo_private.file_key(p_bucket,d.file_path) = p_key
          ))
      );
    when 'lease-documents' then
      return exists (
        select from public.leases l join public.tenants t on t.id = l.tenant_id
        where l.id = row_id and l.landlord_id::text = split_part(p_key,'/',1)
          and l.landlord_id = t.landlord_id and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,coalesce(nullif(l.lease_document_path,''),l.lease_document_url)) = p_key)
          and (l.landlord_id = actor or (t.profile_id = actor and t.invite_accepted and t.archived_at is null)
               or public.property_unit_permission_allowed('can_view_leases',l.landlord_id))
      );
    when 'payment-proofs' then
      return exists (
        select from (
          select s.lease_id, s.tenant_id, coalesce(nullif(s.proof_image_path,''),s.proof_image_url) as file_path
            from public.payment_submissions s where s.id = row_id
          union all
          select p.lease_id, null::uuid, p.proof_file_path from public.payments p where p.id = row_id
        ) proof
        join public.leases l on l.id = proof.lease_id
        join public.tenants t on t.id = l.tenant_id and t.landlord_id = l.landlord_id
        where (proof.tenant_id is null or proof.tenant_id = l.tenant_id)
          and l.landlord_id::text = split_part(p_key,'/',1) and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,proof.file_path) = p_key)
          and (l.landlord_id = actor or (t.profile_id = actor and t.invite_accepted and t.archived_at is null)
            or (public.property_unit_permission_allowed('can_view_payments',l.landlord_id)
              and (p_write or public.property_unit_permission_allowed('can_view_payment_proofs',l.landlord_id))
              and (public.staff_can_access_lease(l.id) or public.management_can_access_lease(l.id))))
      );
    when 'maintenance-photos' then
      return exists (
        select from public.maintenance_requests m
        where m.id = row_id and m.landlord_id::text = split_part(p_key,'/',1)
          and m.landlord_id = mushavo_private.unit_owner(m.unit_id)
          and (p_write or mushavo_private.file_key(p_bucket,coalesce(nullif(m.photo_path,''),m.photo_url)) = p_key)
          and (m.landlord_id = actor or
            (actor_role = 'tenant' and m.submitted_by_profile_id = actor and exists (
              select from public.leases l join public.tenants t on t.id = l.tenant_id
              where l.id = m.lease_id and l.unit_id = m.unit_id and l.landlord_id = m.landlord_id
                and t.landlord_id = l.landlord_id and t.profile_id = actor and t.invite_accepted and t.archived_at is null
            )) or (public.property_unit_permission_allowed('can_manage_maintenance',m.landlord_id)
              and (public.staff_can_access_unit(m.unit_id) or public.management_can_access_unit(m.unit_id))))
      );
    when 'inspection-files' then
      return public.can_access_inspection(row_id) and (p_write or exists (
        select from public.inspection_files f join public.property_inspections i on i.id = f.inspection_id
        where i.id = row_id and f.object_path = p_key and i.landlord_id::text = split_part(p_key,'/',1)
          and (i.landlord_id,i.unit_id,i.property_id) = (f.landlord_id,f.unit_id,f.property_id)
          and i.landlord_id = mushavo_private.unit_owner(i.unit_id)
      ));
    else return false;
  end case;
end;
$$;
revoke all on function mushavo_private.private_file_allowed(text,text,boolean) from public, anon, authenticated;
grant execute on function mushavo_private.private_file_allowed(text,text,boolean) to authenticated;

-- Storage also uses SELECT when removing or replacing an object. Keep the
-- application's cleanup path, but exclude signing, listing, copying and moving.
drop policy if exists mushavo_private_operations on storage.objects;
create policy mushavo_private_operations on storage.objects as restrictive for all to authenticated
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or case
    when storage.allow_any_operation(array['object.get_authenticated'])
      then mushavo_private.private_file_allowed(bucket_id,name,false)
    when storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      then mushavo_private.private_file_allowed(bucket_id,name,true)
    else false end
)
with check (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or (storage.allow_any_operation(array['object.upload','object.upload_update'])
      and mushavo_private.private_file_allowed(bucket_id,name,true))
);

notify pgrst, 'reload schema';
commit;
