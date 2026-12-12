begin;

-- The download gateway checks the caller's JWT on every request. Combine
-- the same per-bucket SELECT rules with exact registration and session checks.
create or replace function public.can_download_private_file(p_bucket text, p_key text)
returns boolean language sql stable security invoker set search_path = '' as $$
  select case
    when public.my_account_access_state() is distinct from 'active' then false
    when mushavo_private.private_file_allowed(p_bucket,p_key,false) is not true then false
    else case p_bucket
      when 'lease-documents' then public.can_read_lease_document(p_key)
      when 'tenant-documents' then public.can_read_tenant_document(p_key)
      when 'payment-proofs' then public.can_read_payment_proof(p_key)
      when 'maintenance-photos' then public.can_read_maintenance_photo(p_key)
      when 'inspection-files' then public.can_read_inspection_file(p_key)
      else false
    end is true
  end
$$;
revoke all on function public.can_download_private_file(text,text) from public, anon, authenticated, service_role;
grant execute on function public.can_download_private_file(text,text) to authenticated;

-- Block direct reads and metadata requests for these five buckets. Storage
-- still needs SELECT during writes and cleanup. Keep WITH CHECK unchanged.
alter policy mushavo_private_operations on storage.objects
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or (storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      and mushavo_private.private_file_allowed(bucket_id,name,true))
);

notify pgrst, 'reload schema';
commit;
