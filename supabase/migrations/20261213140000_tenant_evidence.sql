-- Save the selected filename with the initial payment or repair. A name
-- without an object path now marks an interrupted upload across sessions.
begin;

create or replace function mushavo_private.check_tenant_evidence()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  bucket text;
  object_key text;
  previous_key text;
begin
  if tg_table_name = 'payment_submissions' then
    bucket := 'payment-proofs';
    object_key := coalesce(nullif(new.proof_image_path,''),nullif(new.proof_image_url,''));
    if tg_op = 'UPDATE' then
      previous_key := coalesce(nullif(old.proof_image_path,''),nullif(old.proof_image_url,''));
      if new.status = 'approved' and old.status = 'pending' and nullif(old.proof_image_name,'') is not null
          and previous_key is null then
        raise exception 'Wait for the tenant to finish uploading the payment proof before approval.';
      end if;
      if object_key is distinct from previous_key and old.status <> 'pending' then
        raise exception 'This payment has already been reviewed.';
      end if;
    end if;
  else
    bucket := 'maintenance-photos';
    object_key := coalesce(nullif(new.photo_path,''),nullif(new.photo_url,''));
    if tg_op = 'UPDATE' then
      previous_key := coalesce(nullif(old.photo_path,''),nullif(old.photo_url,''));
    end if;
  end if;
  if object_key is not distinct from previous_key or public.current_profile_role() is distinct from 'tenant' then
    return new;
  end if;

  -- A stale retry must not replace the file that won the first upload.
  if previous_key is not null or tg_op = 'INSERT' then
    raise exception 'Refresh the saved record before attaching a file.';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = bucket
      and o.name = object_key and o.owner_id = auth.uid()::text)
      or mushavo_private.private_file_allowed(bucket,object_key,true) is not true then
    raise exception 'The selected file could not be confirmed. Please retry the upload.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.check_tenant_evidence() from public, anon, authenticated;

drop trigger if exists tenant_payment_evidence on public.payment_submissions;
create trigger tenant_payment_evidence before insert or update of status,proof_image_path,proof_image_url
  on public.payment_submissions for each row execute function mushavo_private.check_tenant_evidence();
drop trigger if exists tenant_repair_evidence on public.maintenance_requests;
create trigger tenant_repair_evidence before insert or update of photo_path,photo_url
  on public.maintenance_requests for each row execute function mushavo_private.check_tenant_evidence();

commit;
