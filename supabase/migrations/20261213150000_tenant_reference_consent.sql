begin;

-- Consent is a decision by the linked tenant. Keep the existing scoped
-- read policy but make the two RPCs the only browser writers.
drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
revoke insert, update, delete on public.tenant_reference_requests from public, anon, authenticated;

-- A recipient can mark an alert read. Only the consent workflow can create,
-- remove or change the decision on a reference alert.
create or replace function mushavo_private.protect_reference_alert()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated') and (
    (tg_op <> 'INSERT' and old.type = 'tenant_reference_request')
    or (tg_op <> 'DELETE' and new.type = 'tenant_reference_request')
  ) then
    if tg_op <> 'UPDATE' or (to_jsonb(new) - 'is_read') is distinct from (to_jsonb(old) - 'is_read') then
      raise exception 'Use the reference consent action to respond to this request.';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.protect_reference_alert() from public, anon, authenticated;
drop trigger if exists protect_reference_alert on public.notifications;
create trigger protect_reference_alert before insert or update or delete on public.notifications
for each row execute function mushavo_private.protect_reference_alert();

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid, p_requester_name text, p_requester_email text, p_purpose text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  target record;
  request_id uuid;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Sign in to an active account to request a reference.';
  end if;
  if nullif(btrim(p_requester_name), '') is null or nullif(btrim(p_requester_email), '') is null
     or nullif(btrim(p_purpose), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  -- Serialize retries for this lease and require a reachable, accepted tenant.
  -- A previous tenancy is eligible for a reference while its link still exists.
  select l.id, l.landlord_id, l.tenant_id, t.profile_id into target
  from public.leases l
  join public.tenants t on t.id = l.tenant_id and t.landlord_id = l.landlord_id
  where l.id = p_lease_id and t.archived_at is null and t.invite_accepted and t.profile_id is not null
    and (l.landlord_id = auth.uid()
      or public.is_super_admin()
      or public.admin_staff_can_access_landlord(l.landlord_id)
      or (public.staff_can_access_lease(l.id) and public.staff_permission_flag('can_edit_leases'))
      or (public.management_can_access_lease(l.id) and public.management_permission_flag('can_edit_leases', l.landlord_id)))
  for update of l, t;
  if not found then
    raise exception 'You need permission to edit this lease and an accepted tenant link.';
  end if;

  select r.id into request_id from public.tenant_reference_requests r
  where r.lease_id = target.id and r.landlord_id = target.landlord_id and r.tenant_id = target.tenant_id
    and r.consent_status = 'pending' and r.requester_name = btrim(p_requester_name)
    and r.requester_email = lower(btrim(p_requester_email)) and r.purpose = btrim(p_purpose)
  order by r.requested_at desc, r.id limit 1;
  if not found then
    insert into public.tenant_reference_requests
      (lease_id, landlord_id, tenant_id, requester_name, requester_email, purpose)
    values (target.id, target.landlord_id, target.tenant_id, btrim(p_requester_name),
            lower(btrim(p_requester_email)), btrim(p_purpose))
    returning id into request_id;
  end if;

  -- Keep names, contact details and purpose out of lock-screen notifications.
  insert into public.notifications(profile_id, landlord_id, type, message, related_id, response_status)
  select target.profile_id, target.landlord_id, 'tenant_reference_request',
         'Review the requester and purpose before consenting to a rental reference.', request_id, 'pending'
  where not exists (
    select from public.notifications n where n.profile_id = target.profile_id
      and n.type = 'tenant_reference_request' and n.related_id = request_id
  );
  return request_id;
end;
$$;

create or replace function public.respond_tenant_reference_request(p_request_id uuid, p_accept boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  current_status text;
  decision text := case when p_accept then 'approved' else 'rejected' end;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' or p_accept is null then
    raise exception 'Sign in to an active account and choose whether to approve or reject.';
  end if;

  select r.consent_status into current_status
  from public.tenant_reference_requests r
  join public.tenants t on t.id = r.tenant_id and t.landlord_id = r.landlord_id
  where r.id = p_request_id and t.profile_id = auth.uid() and t.invite_accepted and t.archived_at is null
    and nullif(btrim(r.requester_name), '') is not null and nullif(btrim(r.requester_email), '') is not null
    and nullif(btrim(r.purpose), '') is not null
  for update of t, r;
  if not found then raise exception 'This reference request is no longer available.'; end if;
  if current_status = decision then return p_request_id; end if;
  if current_status <> 'pending' then raise exception 'This reference request has already been answered.'; end if;

  update public.tenant_reference_requests set consent_status = decision, responded_at = now()
  where id = p_request_id;
  update public.notifications set is_read = true,
    response_status = case when p_accept then 'accepted' else 'rejected' end
  where profile_id = auth.uid() and type = 'tenant_reference_request' and related_id = p_request_id;
  if not found then raise exception 'The reference notification is unavailable. Please request a new one.'; end if;
  return p_request_id;
end;
$$;

revoke execute on function public.create_tenant_reference_request(uuid,text,text,text),
  public.respond_tenant_reference_request(uuid,boolean) from public, anon;
grant execute on function public.create_tenant_reference_request(uuid,text,text,text),
  public.respond_tenant_reference_request(uuid,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
