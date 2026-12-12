begin;

-- Hosted Storage may check object information before serving a private GET.
-- Both reads require the same active session and registered file. Preserve the
-- restrictive policy, its roles, the upload check and all other operations.
alter policy mushavo_private_operations on storage.objects
using (
  bucket_id not in ('lease-documents','tenant-documents','payment-proofs','maintenance-photos','inspection-files')
  or case
    when storage.allow_any_operation(array['object.get_authenticated','object.get_authenticated_info'])
      then mushavo_private.private_file_allowed(bucket_id,name,false)
    when storage.allow_any_operation(array['object.upload','object.upload_update','object.delete','object.delete_many'])
      then mushavo_private.private_file_allowed(bucket_id,name,true)
    else false end
);

commit;
