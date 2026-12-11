begin;

create schema if not exists mushavo_private;
revoke all on schema mushavo_private from public, anon;
-- Existing row policies call narrowly granted helper functions.
grant usage on schema mushavo_private to authenticated;

create or replace function public.is_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid()
    and p.role = 'super_admin' and p.archived_at is null and p.access_suspended_at is null
    and p.staff_subscription_status <> 'suspended')
$$;

create or replace function mushavo_private.require_active_super_admin()
returns void language plpgsql volatile security definer set search_path = '' as $$
begin
  perform 1 from public.profiles p where p.id=auth.uid() and p.role='super_admin'
    and p.archived_at is null and p.access_suspended_at is null and p.staff_subscription_status<>'suspended'
    for share;
  if not found then
    raise insufficient_privilege using message = 'An active super administrator is required.';
  end if;
end;
$$;
revoke all on function mushavo_private.require_active_super_admin() from public, anon, authenticated;

-- A private request enters the existing admin enquiry inbox. A submitted email
-- identifies a contact address only. Intake never changes an account or a plan.
create or replace function public.submit_account_request(
  p_kind text, p_email text, p_name text default '', p_country text default '', p_message text default ''
) returns void language plpgsql security definer set search_path = '' as $$
declare
  k text := lower(btrim(coalesce(p_kind, '')));
  email_address text := lower(btrim(coalesce(p_email, '')));
  contact_name text := coalesce(nullif(btrim(p_name), ''), 'Not provided');
  contact_country text := coalesce(nullif(btrim(p_country), ''), 'Not provided');
  details text := coalesce(nullif(btrim(p_message), ''), 'Review requested.');
begin
  if k not in ('privacy','deletion','cancellation') or length(email_address) > 254
    or email_address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or length(contact_name) > 200 or length(contact_country) > 150 or length(details) > 4000 then
    raise invalid_parameter_value using message = 'Check the request type, email and message.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(k || '|' || email_address, 0));
  if exists (select 1 from public.enquiries e where e.source='account_request' and e.enquiry_type=k
    and e.email=email_address and e.full_name=contact_name and e.country_name=contact_country
    and e.message=details and e.created_at >= now() - interval '5 minutes') then return; end if;
  insert into public.enquiries(enquiry_type, email, full_name, country_name, message, source)
    values(k, email_address, contact_name, contact_country, details, 'account_request');
end;
$$;
revoke all on function public.submit_account_request(text,text,text,text,text) from public, anon, authenticated;
grant execute on function public.submit_account_request(text,text,text,text,text) to anon, authenticated;

drop policy if exists "enquiries public insert" on public.enquiries;
create policy "enquiries public insert" on public.enquiries for insert to anon, authenticated with check (
  source = 'website' and lower(trim(enquiry_type)) not in ('privacy', 'deletion', 'cancellation')
  and length(trim(full_name)) > 0 and length(trim(email)) > 0
  and length(trim(country_name)) > 0 and length(trim(message)) > 0
  and status = 'new' and handled_by is null and handled_at is null
);
drop policy if exists mushavo_private_request_read on public.enquiries;
create policy mushavo_private_request_read on public.enquiries as restrictive for select to authenticated
  using (source <> 'account_request' or public.is_super_admin());
drop policy if exists mushavo_private_request_update on public.enquiries;
create policy mushavo_private_request_update on public.enquiries as restrictive for update to authenticated
  using (source <> 'account_request' or public.is_super_admin()) with check (source <> 'account_request' or public.is_super_admin());
drop policy if exists mushavo_private_request_delete on public.enquiries;
create policy mushavo_private_request_delete on public.enquiries as restrictive for delete to authenticated
  using (source <> 'account_request' or public.is_super_admin());

-- Only the lifecycle RPCs can remove these rows. They protect related accounts
-- and retained records, including FKs inherited from older installations.
revoke delete on public.profiles, public.tenants, public.management_companies from public, anon, authenticated;

-- Country-assigned staff may maintain the allowed account details in scope.
-- Changing archive status for an independent profile is a platform decision.
create or replace function mushavo_private.guard_profile_archive_role()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
     (new.archived_at,new.archived_by) is distinct from (old.archived_at,old.archived_by)
     and not public.is_super_admin() then
    raise insufficient_privilege using message = 'Platform archive permission is required.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_profile_archive_role() from public, anon, authenticated;
drop trigger if exists mushavo_guard_profile_archive_role on public.profiles;
create trigger mushavo_guard_profile_archive_role before update of archived_at, archived_by on public.profiles
for each row execute function mushavo_private.guard_profile_archive_role();
-- Included inside the account lifecycle migration after require_active_super_admin().
-- Landlord archive is reversible without rewriting tenancy, plan or suspension history.

create or replace function mushavo_private.lock_landlord_target(p_profile_id uuid, p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  invitation public.invite_tokens;
  linked_landlord uuid;
begin
  perform mushavo_private.require_active_super_admin();
  if p_profile_id is null and p_invite_id is null then
    raise exception 'Select a landlord or an invitation.' using errcode='22023';
  end if;
  if p_profile_id is not null then
    perform 1 from auth.users where id=p_profile_id for update;
    perform 1 from public.profiles where id=p_profile_id and role='landlord' for update;
    if not found then raise exception 'Landlord account not found.' using errcode='22023'; end if;
    perform 1 from public.landlord_subscriptions where landlord_id=p_profile_id for update;
  end if;
  if p_invite_id is null then return; end if;
  select * into invitation from public.invite_tokens where id=p_invite_id and role='landlord' for update;
  if not found then raise exception 'Landlord invitation not found.' using errcode='22023'; end if;
  select landlord_id into linked_landlord from public.landlord_subscriptions where invite_token_id=p_invite_id for update;
  if invitation.used and invitation.accepted_by is null and linked_landlord is null and exists(
      select 1 from public.profiles p where p.role='landlord' and lower(p.email)=lower(invitation.email)) then
    raise exception 'Review the original account link for this historical invitation.' using errcode='22023';
  end if;
  if (invitation.accepted_by is not null and invitation.accepted_by is distinct from p_profile_id)
     or (linked_landlord is not null and linked_landlord is distinct from p_profile_id)
     or (p_profile_id is not null and linked_landlord is distinct from p_profile_id
                               and invitation.accepted_by is distinct from p_profile_id) then
    raise exception 'Select the account belonging to this invitation.' using errcode='22023';
  end if;
end;
$$;
revoke all on function mushavo_private.lock_landlord_target(uuid,uuid) from public,anon,authenticated;

-- Retained business tables can refer to the same person as tenant, payer, signer,
-- reviewer, uploader or property owner. Check every ordinary single-column FK into
-- the target, including SET NULL links that would silently detach evidence.
create or replace function mushavo_private.has_lifecycle_records(p_parent regclass, p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  link record;
  present boolean;
begin
  if p_parent not in ('public.profiles'::regclass,'public.tenants'::regclass) or p_id is null then
    raise exception 'A valid lifecycle target is required.' using errcode='22023';
  end if;
  for link in
    select distinct child.relname, col.attname
    from pg_catalog.pg_constraint fk
    join pg_catalog.pg_class child on child.oid=fk.conrelid
    join pg_catalog.pg_namespace ns on ns.oid=child.relnamespace
    join pg_catalog.pg_attribute col on col.attrelid=child.oid and col.attnum=fk.conkey[1]
    where fk.contype='f' and fk.confrelid=p_parent and cardinality(fk.conkey)=1 and ns.nspname='public'
      and child.relname in ('properties','units','tenants','leases','payments','payment_submissions',
        'lease_charges','payment_allocations','lease_ledger_entries','finance_audit_events','platform_payments',
        'partner_payments','partner_reconciliations','tenant_applications','tenant_documents','lease_lifecycle_items',
        'deposit_settlements','tenant_reference_requests','property_inspections','inspection_files','maintenance_requests',
        'maintenance_quotes','maintenance_activity','unit_listings','listing_leads','viewing_requests','lead_followups','lead_activity')
  loop
    execute format('select exists(select 1 from public.%I where %I=$1)',link.relname,link.attname) into present using p_id;
    if present then return true; end if;
  end loop;
  return false;
end;
$$;
revoke all on function mushavo_private.has_lifecycle_records(regclass,uuid) from public,anon,authenticated;

create or replace function mushavo_private.has_lifecycle_files(p_record_id uuid,p_account_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  -- Unattached upload keys need not have a database FK. Avoid a check/delete race
  -- with Storage metadata writes, and let the administrator retry if Storage is busy.
  lock table storage.objects in share mode nowait;
  return exists(
    select 1 from storage.objects o
    where (p_account_id is not null and (to_jsonb(o)->>'owner_id'=p_account_id::text or to_jsonb(o)->>'owner'=p_account_id::text))
       or (o.bucket_id in ('inspection-files','lease-documents','tenant-documents','listing-photos','maintenance-photos','payment-proofs')
          and (split_part(o.name,'/',1) in (p_record_id::text,p_account_id::text)
            or split_part(o.name,'/',2)=p_record_id::text))
  );
exception when lock_not_available then
  raise exception 'File records are being updated. Retry the review.' using errcode='55P03';
end;
$$;
revoke all on function mushavo_private.has_lifecycle_files(uuid,uuid) from public,anon,authenticated;

create or replace function public.delete_landlord_account(p_profile_id uuid,p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,p_invite_id);
  update public.profiles set archived_at=now(), archived_by=auth.uid()
    where id=p_profile_id and archived_at is null;
  -- Keep the original invitation/subscription link as evidence. A restored account
  -- can issue a new invitation. Old registration credentials must remain retired.
  update public.invite_tokens set used=true, expires_at=least(expires_at,now())
    where used=false and (id=p_invite_id or (p_profile_id is not null and (
      (role='landlord' and accepted_by=p_profile_id)
      or (landlord_id=p_profile_id and (role='tenant' or
          (role='staff' and coalesce(metadata->>'staff_type','landlord')='landlord'))))));
end;
$$;

create or replace function public.unarchive_landlord_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,null);
  update public.profiles set archived_at=null,archived_by=null
    where id=p_profile_id and archived_at is not null;
end;
$$;

create or replace function public.permanently_delete_landlord_account(p_profile_id uuid,p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.lock_landlord_target(p_profile_id,p_invite_id);
  if p_profile_id is not null then
    if mushavo_private.has_lifecycle_records('public.profiles'::regclass,p_profile_id)
       or exists(select 1 from public.landlord_subscriptions where landlord_id=p_profile_id and subscription_plan<>'free')
       or exists(select 1 from public.landlord_subscription_admin_notes where landlord_id=p_profile_id and nullif(btrim(notes),'') is not null)
       or mushavo_private.has_lifecycle_files(p_profile_id,p_profile_id) then
      raise exception 'Retained rental, financial, document or file records need review. Use archive to pause this account.' using errcode='23503';
    end if;
    if exists(select 1 from public.invite_tokens where landlord_id=p_profile_id and
        (role not in ('tenant','staff','management_staff') or
         (role='management_staff' and nullif(metadata->>'management_company_id','') is null))) then
      raise exception 'Review linked invitations before removing this account.' using errcode='23503';
    end if;
    -- Old schemas cascade profiles.landlord_id when the landlord profile disappears.
    -- Release the pointer on EVERY other profile, leaving Auth, role, portfolio and
    -- suspension metadata intact, including independent tenants, IPMs and PMC staff.
    update public.profiles set landlord_id=null where landlord_id=p_profile_id and id<>p_profile_id;
    update public.invite_tokens set landlord_id=null where landlord_id=p_profile_id and
      ((role='staff' and metadata->>'staff_type'='freelancer') or role='management_staff');
    delete from auth.users where id=p_profile_id;
  end if;
  if p_invite_id is not null then
    delete from public.landlord_subscriptions where invite_token_id=p_invite_id and landlord_id is null;
    delete from public.invite_tokens where id=p_invite_id and role='landlord';
  end if;
end;
$$;

create or replace function public.permanently_delete_tenant_account(p_tenant_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  tenant public.tenants;
begin
  perform mushavo_private.require_active_super_admin();
  select * into tenant from public.tenants where id=p_tenant_id for update;
  if not found then raise exception 'Tenant record not found.' using errcode='22023'; end if;
  if tenant.landlord_id is null and tenant.profile_id is not null then
    raise exception 'This is an independent tenant account. Use the verified account request process.' using errcode='23503';
  end if;
  if mushavo_private.has_lifecycle_records('public.tenants'::regclass,p_tenant_id)
     or mushavo_private.has_lifecycle_files(p_tenant_id,tenant.profile_id) then
    raise exception 'Retained tenancy, financial, document or file records need review.' using errcode='23503';
  end if;
  -- Match the relationship itself. An email address or a shared account alone
  -- cannot identify which landlord's invitation to retire.
  update public.invite_tokens set used=true,expires_at=least(expires_at,now())
    where role='tenant' and landlord_id=tenant.landlord_id and used=false
      and (accepted_by is null or accepted_by=tenant.profile_id)
      and (metadata->>'tenant_id'=p_tenant_id::text or
        (nullif(metadata->>'tenant_id','') is null and token=tenant.invite_token));
  delete from public.tenants where id=p_tenant_id;
end;
$$;
revoke all on function public.delete_landlord_account(uuid,uuid), public.unarchive_landlord_account(uuid),
  public.permanently_delete_landlord_account(uuid,uuid), public.permanently_delete_tenant_account(uuid)
  from public,anon,authenticated;
grant execute on function public.delete_landlord_account(uuid,uuid), public.unarchive_landlord_account(uuid),
  public.permanently_delete_landlord_account(uuid,uuid), public.permanently_delete_tenant_account(uuid)
  to authenticated;

-- A public listing may reappear after restore only when the original plan and
-- publication controls still allow it. This does not modify anyone's lease.
create or replace function mushavo_private.listing_landlord_available(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from public.profiles p join public.landlord_subscriptions s on s.landlord_id=p.id
    where p.id=p_landlord_id and p.role='landlord' and p.archived_at is null and p.access_suspended_at is null
      and p.staff_subscription_status<>'suspended' and s.access_suspended_at is null and s.status in ('trial','active')
      and ((s.subscription_plan='free' and s.status='active') or
        (s.expires_at at time zone 'UTC')::date >= (now() at time zone 'UTC')::date)
  )
$$;
revoke all on function mushavo_private.listing_landlord_available(uuid) from public,anon,authenticated;

create or replace function public.submit_listing_lead(
  p_listing_id uuid,
  p_name text,
  p_email text,
  p_phone text,
  p_message text default null,
  p_preferred_viewing timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
begin
  if nullif(trim(p_name), '') is null or nullif(trim(p_email), '') is null or nullif(trim(p_phone), '') is null then
    raise exception 'Please enter your name, email, and phone number.';
  end if;

  select l.* into listing_record
  from public.unit_listings l
  join public.units u on u.id=l.unit_id and u.archived_at is null
  join public.properties p on p.id=u.property_id and p.id=l.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
  join public.profiles owner on owner.id=l.landlord_id
  join public.landlord_subscriptions s on s.landlord_id=owner.id
  where l.id=p_listing_id and l.status='published' and l.archived_at is null
    and (u.status='vacant' or l.availability_status='available_soon')
  for share of owner,s,l,p,u;

  if listing_record.id is null or not mushavo_private.listing_landlord_available(listing_record.landlord_id) then
    raise exception 'This listing is no longer available.';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    listing_record.manager_profile_id, listing_record.management_company_id,
    trim(p_name), lower(trim(p_email)), trim(p_phone), nullif(trim(coalesce(p_message, '')), ''), lead_status
  )
  returning id into new_lead_id;

  if p_preferred_viewing is not null then
    insert into public.viewing_requests (
      lead_id, listing_id, unit_id, property_id, landlord_id, country_id, requested_for, status
    )
    values (
      new_lead_id, listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id, p_preferred_viewing, 'requested'
    );
  end if;

  insert into public.lead_activity (lead_id, activity_type, details)
  values (new_lead_id, 'created', case when p_preferred_viewing is null then 'Public enquiry submitted.' else 'Public viewing request submitted.' end);

  notify_message := case when p_preferred_viewing is null
    then 'A new listing enquiry is available in the property inbox.'
    else 'A new viewing request is available in the property inbox.'
  end;

  -- The saved manager may be a former publisher. Current partners read the
  -- property inbox under their present assignment. Only notify the owner here.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (listing_record.landlord_id, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;
-- The operator can archive a management company and its leader atomically.
create or replace function mushavo_private.set_company_archived(p_company_id uuid, p_archive boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company public.management_companies;
  stamp timestamptz;
begin
  perform mushavo_private.require_active_super_admin();
  select mc.* into strict company from public.management_companies mc where mc.id=p_company_id for update;
  perform 1 from public.profiles where id=company.leader_profile_id and role='management_leader' for update;
  if not found then raise exception 'Review the leader account before changing this company.'; end if;
  if p_archive then
    if company.archived_at is not null then return; end if;
    stamp := clock_timestamp();
    update public.management_companies set archived_at=stamp, archived_by=auth.uid() where id=company.id;
    update public.profiles set archived_at=stamp, archived_by=auth.uid()
      where id=company.leader_profile_id and archived_at is null;
  elsif company.archived_at is not null then
    -- Only reverse the leader change made by this same archive operation.
    update public.profiles set archived_at=null, archived_by=null where id=company.leader_profile_id
      and archived_at=company.archived_at and archived_by is not distinct from company.archived_by;
    update public.management_companies set archived_at=null, archived_by=null where id=company.id;
  end if;
end;
$$;
revoke all on function mushavo_private.set_company_archived(uuid,boolean) from public, anon, authenticated;

create or replace function public.archive_management_company(p_management_company_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.set_company_archived(p_management_company_id, true)
$$;
create or replace function public.unarchive_management_company(p_management_company_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.set_company_archived(p_management_company_id, false)
$$;

create or replace function mushavo_private.guard_company_archive()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
    (new.archived_at,new.archived_by) is distinct from (old.archived_at,old.archived_by) then
    raise insufficient_privilege using message = 'Use the company archive action.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_company_archive() from public, anon, authenticated;
drop trigger if exists mushavo_guard_company_archive on public.management_companies;
create trigger mushavo_guard_company_archive before update of archived_at, archived_by on public.management_companies
for each row execute function mushavo_private.guard_company_archive();

create or replace function public.unarchive_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.require_active_super_admin();
  update public.profiles set archived_at=null, archived_by=null where id=p_profile_id and role='staff';
  if not found then raise exception 'Staff account not found.'; end if;
end;
$$;

create or replace function public.permanently_delete_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform mushavo_private.require_active_super_admin();
  perform 1 from public.profiles p where p.id=p_profile_id and p.role='staff' for update;
  if not found then raise exception 'Staff account not found.'; end if;
  if mushavo_private.has_lifecycle_records('public.profiles'::regclass,p_profile_id)
    or mushavo_private.has_lifecycle_files(p_profile_id,p_profile_id) then
    raise exception 'Financial or file records require a retention review.';
  end if;
  if exists (select from public.profiles where landlord_id=p_profile_id)
    or exists (select from public.tenants where profile_id=p_profile_id) then
    raise exception 'Review linked accounts before removing this login.';
  end if;
  delete from auth.users where id=p_profile_id;
end;
$$;

create or replace function public.permanently_delete_management_company(p_management_company_id uuid, p_invite_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company public.management_companies;
  invite public.invite_tokens;
begin
  perform mushavo_private.require_active_super_admin();
  if p_management_company_id is null and p_invite_id is null then raise exception 'Choose a company or invitation.'; end if;
  if p_management_company_id is not null then
    select * into strict company from public.management_companies where id=p_management_company_id for update;
    perform 1 from public.profiles where id=company.leader_profile_id and role='management_leader' for update;
    if not found then raise exception 'Review the company login before deleting this record.'; end if;
  end if;
  if p_invite_id is not null then
    select * into strict invite from public.invite_tokens where id=p_invite_id and role='management_leader' for update;
    if company.id is null and (invite.used or invite.accepted_by is not null) then
      raise exception 'An accepted invitation requires its matching company.';
    end if;
    if company.id is not null and (invite.accepted_by is not null and invite.accepted_by <> company.leader_profile_id
      or invite.accepted_by is null and lower(btrim(invite.email)) is distinct from
        (select lower(btrim(p.email)) from public.profiles p where p.id=company.leader_profile_id)) then
      raise exception 'This invitation belongs to another account.';
    end if;
  end if;
  if company.id is not null then
    if exists (select from public.platform_payments where management_company_id=company.id)
      or exists (select from public.partner_payments where management_company_id=company.id)
      or exists (select from public.partner_reconciliations where management_company_id=company.id)
      or exists (select from public.unit_listings where management_company_id=company.id)
      or exists (select from public.listing_leads where management_company_id=company.id)
      or mushavo_private.has_lifecycle_records('public.profiles'::regclass,company.leader_profile_id)
      or mushavo_private.has_lifecycle_files(company.id,company.leader_profile_id) then
      raise exception 'Company history or files require a retention review.';
    end if;
    if exists (select from public.profiles where landlord_id=company.leader_profile_id)
       or exists (select from public.tenants where profile_id=company.leader_profile_id) then
      raise exception 'Review linked accounts before removing the company login.';
    end if;
    -- Removing membership with the company leaves every staff login intact.
    delete from public.management_companies where id=company.id;
    delete from auth.users where id=company.leader_profile_id;
  end if;
  if p_invite_id is not null then delete from public.invite_tokens where id=p_invite_id; end if;
end;
$$;

create or replace function public.permanently_delete_management_staff_account(p_profile_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  company_id uuid;
begin
  select mc.id into company_id from public.management_companies mc join public.profiles p on p.id=mc.leader_profile_id
    where p.id=auth.uid() and p.role='management_leader' and p.archived_at is null and p.access_suspended_at is null
    and p.staff_subscription_status <> 'suspended' and mc.archived_at is null and mc.access_suspended_at is null
    and mc.subscription_status <> 'suspended' and (mc.subscription_expires_at is null or
    mc.subscription_expires_at >= (now() at time zone 'UTC')::date) for update of mc;
  if company_id is null then raise insufficient_privilege using message='Company access is required.'; end if;
  delete from public.management_staff_permissions msp
  where msp.management_company_id=company_id and msp.staff_profile_id=p_profile_id and
    exists (select from public.profiles p where p.id=p_profile_id and p.role='management_staff');
  if not found then raise exception 'Staff membership not found.'; end if;
end;
$$;
revoke all on function public.archive_management_company(uuid), public.unarchive_management_company(uuid),
  public.unarchive_staff_account(uuid), public.permanently_delete_staff_account(uuid),
  public.permanently_delete_management_company(uuid,uuid), public.permanently_delete_management_staff_account(uuid)
  from public, anon, authenticated;
grant execute on function public.archive_management_company(uuid), public.unarchive_management_company(uuid),
  public.unarchive_staff_account(uuid), public.permanently_delete_staff_account(uuid),
  public.permanently_delete_management_company(uuid,uuid), public.permanently_delete_management_staff_account(uuid)
  to authenticated;
notify pgrst, 'reload schema';
commit;
