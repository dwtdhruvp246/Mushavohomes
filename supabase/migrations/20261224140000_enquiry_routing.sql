-- AU4. Derive the enquiry recipient from the current property assignment.
-- Keep the listing publisher independent of the person who receives enquiries.
begin;

create or replace function mushavo_private.enquiry_route(p_property_id uuid)
returns table (kind text, recipient uuid, company_id uuid, may_schedule boolean)
language sql stable security definer set search_path = '' as $$
  with target as (
    select p.id, p.landlord_id, plan.subscription_plan, rights.publishing_scope,
           (now() at time zone 'UTC')::date as today
    from public.properties p
    join public.landlord_subscriptions plan on plan.landlord_id=p.landlord_id and plan.status='active'
    -- This returns the management scope even if no one may currently publish.
    cross join lateral mushavo_private.listing_authority(p.id,null) rights
    where p.id=p_property_id and p.archived_at is null
      and mushavo_private.listing_landlord_available(p.landlord_id)
  )
  select 'self'::text, t.landlord_id, null::uuid, true
  from target t where t.publishing_scope='self'
    and t.subscription_plan in ('starter','growth','portfolio','standard','custom')
  union all
  select 'ipm', manager.id, null::uuid, sp.can_schedule_viewings
  from target t
  join public.staff_permissions sp on sp.landlord_id=t.landlord_id
  join public.profiles manager on manager.id=sp.staff_profile_id
  where t.publishing_scope='ipm' and manager.role='staff' and manager.staff_type='freelancer'
    and manager.archived_at is null and manager.access_suspended_at is null
    and manager.staff_subscription_status='active'
    and (manager.staff_subscription_expires_at is null or manager.staff_subscription_expires_at>=t.today)
    and sp.status='approved' and (sp.all_properties or t.id=any(sp.property_ids))
    and sp.can_view_properties and sp.can_view_units and sp.can_manage_leads
    and (sp.contract_start_date is null or sp.contract_start_date<=t.today)
    and (sp.contract_end_date is null or sp.contract_end_date>=t.today)
  union all
  select 'pmc', leader.id, company.id, mp.can_schedule_viewings
  from target t
  join public.management_landlord_permissions mp on mp.landlord_id=t.landlord_id
  join public.management_companies company on company.id=mp.management_company_id
  join public.profiles leader on leader.id=company.leader_profile_id and leader.id=mp.leader_profile_id
  where t.publishing_scope='pmc' and leader.role='management_leader'
    and leader.archived_at is null and leader.access_suspended_at is null
    and leader.staff_subscription_status<>'suspended'
    and company.archived_at is null and company.access_suspended_at is null
    and company.subscription_status='active'
    and (company.subscription_expires_at is null or company.subscription_expires_at>=t.today)
    and mp.status='approved' and (mp.all_properties or t.id=any(mp.property_ids))
    and mp.can_view_properties and mp.can_view_units and mp.can_manage_leads
    and (mp.contract_start_date is null or mp.contract_start_date<=t.today)
    and (mp.contract_end_date is null or mp.contract_end_date>=t.today)
$$;
revoke all on function mushavo_private.enquiry_route(uuid) from public,anon,authenticated,service_role;

-- Check the requester against the current grant AND, when supplied, the
-- original lead recipient. Reassigning a unit cannot transfer contact details.
create or replace function mushavo_private.may_handle_enquiry(p_property_id uuid, p_lead_id uuid, p_schedule boolean)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  owner_id uuid;
  country uuid;
  actor public.profiles;
  route record;
  lead public.listing_leads;
  today date := (now() at time zone 'UTC')::date;
begin
  if auth.uid() is null or public.my_account_access_state() is distinct from 'active' then return false; end if;
  select p.landlord_id,p.country_id into owner_id,country from public.properties p
    where p.id=p_property_id and p.archived_at is null;
  if not found then return false; end if;
  if p_lead_id is not null then
    select ll.* into lead from public.listing_leads ll
    join public.unit_listings ul on ul.id=ll.listing_id and ul.unit_id=ll.unit_id
      and ul.property_id=ll.property_id and ul.landlord_id=ll.landlord_id
    join public.units u on u.id=ll.unit_id and u.property_id=ll.property_id
    where ll.id=p_lead_id and ll.property_id=p_property_id and ll.landlord_id=owner_id;
    if not found then return false; end if;
  end if;
  select * into actor from public.profiles where id=auth.uid();
  if public.is_super_admin() then return true; end if;
  if actor.role='admin_staff' then return coalesce(public.is_admin_staff_for_country(country),false); end if;
  if public.crm_can_access_property(p_property_id,'can_view_units') is not true then return false; end if;
  select * into route from mushavo_private.enquiry_route(p_property_id);
  if not found or (p_schedule and not route.may_schedule) then return false; end if;
  if p_lead_id is not null and (lead.management_company_id is distinct from route.company_id
       or (route.kind<>'pmc' and lead.manager_profile_id is distinct from route.recipient)) then
    return false;
  end if;
  if actor.id=route.recipient then return true; end if;
  if actor.landlord_id is distinct from owner_id then return false; end if;
  if route.kind='self' and actor.role='staff' and actor.staff_type='landlord' then
    return exists (
      select from public.staff_permissions sp
      where sp.landlord_id=owner_id and sp.staff_profile_id=actor.id and sp.status='approved'
        and (sp.all_properties or p_property_id=any(sp.property_ids))
        and sp.can_view_properties and sp.can_view_units and sp.can_manage_leads
        and (not p_schedule or sp.can_schedule_viewings)
        and (sp.contract_start_date is null or sp.contract_start_date<=today)
        and (sp.contract_end_date is null or sp.contract_end_date>=today)
    );
  end if;
  if route.kind='pmc' and actor.role='management_staff' then
    return exists (
      select from public.management_staff_permissions emp
      where emp.management_company_id=route.company_id and emp.staff_profile_id=actor.id
        and emp.status='approved' and (emp.all_properties or p_property_id=any(emp.property_ids))
        and emp.can_view_properties and emp.can_view_units and emp.can_manage_leads
        and (not p_schedule or emp.can_schedule_viewings)
    );
  end if;
  return false;
end;
$$;
revoke all on function mushavo_private.may_handle_enquiry(uuid,uuid,boolean) from public,anon,authenticated,service_role;

create or replace function public.crm_can_access_lead(p_lead_id uuid,p_action text default null)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.listing_leads ll
    where ll.id=p_lead_id and (p_action is null or p_action in ('can_manage_leads','can_schedule_viewings'))
      and mushavo_private.may_handle_enquiry(ll.property_id,ll.id,coalesce(p_action='can_schedule_viewings',false))
  )
$$;

-- All mutations go through the checked RPCs, including status, assignment,
-- scheduling and conversion. Keep SELECT for scoped readers and realtime.
revoke insert,update,delete on public.listing_leads,public.viewing_requests,public.lead_followups,public.lead_activity
  from public,anon,authenticated;
alter policy "listing leads crm read" on public.listing_leads
  using (public.crm_can_access_lead(id));
alter policy "viewing requests crm read" on public.viewing_requests
  using (public.crm_can_access_lead(lead_id));

create index if not exists listing_leads_listing_id_idx on public.listing_leads(listing_id);

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  -- Evaluate this action before the ordinary owner and administration shortcuts.
  -- The view check also enforces the caller's selected staff workspace.
  if p_action in ('can_manage_leads','can_schedule_viewings') then
    return mushavo_private.may_handle_enquiry(p_property_id,null,p_action='can_schedule_viewings');
  end if;
  if p_action = 'can_publish_listings' then
    return public.my_account_access_state() = 'active'
      and public.crm_can_access_property(p_property_id, 'can_view_units')
      and mushavo_private.listing_publisher_eligible(p_property_id, auth.uid());
  end if;
  select p.landlord_id, p.country_id into property_landlord, property_country
    from public.properties p where p.id = p_property_id;
  if property_landlord is null then return false; end if;
  role_value := public.current_profile_role();
  if public.is_super_admin() or auth.uid() = property_landlord then return true; end if;
  if role_value = 'admin_staff' then return public.is_admin_staff_for_country(property_country); end if;
  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;
  if role_value in ('management_leader','management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;
  return false;
end;
$$;

drop function if exists public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text);
create or replace function public.get_public_unit_listings(
  p_country_id uuid default null,
  p_area text default null,
  p_min_rent numeric default null,
  p_max_rent numeric default null,
  p_bedrooms numeric default null,
  p_availability text default null
)
returns table (
  id uuid,
  country_id uuid,
  country_name text,
  country_code text,
  city text,
  public_area text,
  property_name text,
  title text,
  summary text,
  unit_summary text,
  monthly_rent numeric,
  availability_status text,
  available_from date,
  bedrooms numeric,
  bathrooms numeric,
  show_rent boolean,
  photo_urls text[],
  photo_paths text[],
  currency_code text,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ul.id,
    p.country_id,
    c.name,
    c.code,
    p.city,
    coalesce(nullif(ul.public_area, ''), p.city),
    p.name,
    ul.title,
    ul.summary,
    trim(concat('Unit ', u.unit_number, ' - ', u.bedrooms, ' bed, ', u.bathrooms, ' bath')),
    case when ul.show_rent then u.monthly_rent else null end,
    ul.availability_status,
    ul.available_from,
    u.bedrooms,
    u.bathrooms,
    ul.show_rent,
    '{}'::text[] as photo_urls,
    case when ul.show_photos then array(
      select photo.path from unnest(ul.photo_paths) with ordinality as photo(path, position)
      where split_part(photo.path, '/', 2) = ul.unit_id::text
      order by photo.position
    ) else '{}'::text[] end,
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  left join public.countries c on c.id = p.country_id
  where ul.status = 'published'
    and mushavo_private.listing_publisher_eligible(p.id,ul.published_by)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or p.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;
revoke all on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) from public,anon,authenticated;
grant execute on function public.get_public_unit_listings(uuid,text,numeric,numeric,numeric,text) to anon,authenticated;

drop function if exists public.get_manageable_listing_units();
create or replace function public.get_manageable_listing_units()
returns table (
  unit_id uuid,
  property_id uuid,
  landlord_id uuid,
  country_id uuid,
  property_name text,
  city text,
  unit_number text,
  bedrooms numeric,
  bathrooms numeric,
  monthly_rent numeric,
  unit_status public.unit_status,
  listing_id uuid,
  listing_status text,
  listing_title text,
  listing_summary text,
  public_area text,
  availability_status text,
  available_from date,
  show_rent boolean,
  show_photos boolean,
  photo_urls text[],
  photo_paths text[],
  currency_code text,
  can_publish boolean,
  publishing_scope text,
  public_visible boolean,
  enquiry_count bigint,
  enquiries_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    p.country_id,
    p.name,
    p.city,
    u.unit_number,
    u.bedrooms,
    u.bathrooms,
    u.monthly_rent,
    u.status,
    ul.id,
    ul.status,
    ul.title,
    ul.summary,
    ul.public_area,
    ul.availability_status,
    ul.available_from,
    ul.show_rent,
    ul.show_photos,
    coalesce(ul.photo_urls, '{}'::text[]),
    coalesce(ul.photo_paths, '{}'::text[]),
    coalesce(u.currency_code, legacy.currency_code, 'XXX'),
    rights.can_publish,
    rights.publishing_scope,
    coalesce(ul.status = 'published' and (u.status = 'vacant' or ul.availability_status = 'available_soon')
      and mushavo_private.listing_publisher_eligible(p.id,ul.published_by),false),
    case when p.landlord_id=auth.uid() then
      (select count(*) from public.listing_leads ll where ll.listing_id=ul.id
        and ll.property_id=p.id and ll.unit_id=u.id and ll.landlord_id=p.landlord_id)
    end,
    exists (select from mushavo_private.enquiry_route(p.id))
  from public.units u
  join public.properties p on p.id = u.property_id
  left join mushavo_private.legacy_listing_currencies legacy on legacy.unit_id = u.id
  cross join lateral mushavo_private.listing_authority(p.id, auth.uid()) rights
  left join public.unit_listings ul on ul.unit_id = u.id and ul.property_id = p.id
    and ul.landlord_id = p.landlord_id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and (select public.my_account_access_state()) = 'active'
    and public.crm_can_access_property(p.id,'can_view_units')
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

drop function if exists public.get_listing_leads(text);
create or replace function public.get_listing_leads(p_status text default null)
returns table (
  lead_id uuid,
  listing_id uuid,
  unit_id uuid,
  property_id uuid,
  landlord_id uuid,
  country_id uuid,
  country_name text,
  property_name text,
  city text,
  unit_number text,
  listing_title text,
  lead_name text,
  lead_email text,
  lead_phone text,
  message text,
  status text,
  saved boolean,
  requested_for timestamptz,
  scheduled_for timestamptz,
  followup_due_at timestamptz,
  created_at timestamptz,
  can_schedule boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    ll.id,
    ll.listing_id,
    ll.unit_id,
    ll.property_id,
    ll.landlord_id,
    ll.country_id,
    c.name,
    p.name,
    p.city,
    u.unit_number,
    ul.title,
    ll.lead_name,
    ll.lead_email,
    ll.lead_phone,
    ll.message,
    ll.status,
    ll.saved,
    vr.requested_for,
    vr.scheduled_for,
    lf.due_at,
    ll.created_at,
    public.crm_can_access_lead(ll.id,'can_schedule_viewings')
  from public.listing_leads ll
  join public.unit_listings ul on ul.id = ll.listing_id
  join public.properties p on p.id = ll.property_id
  join public.units u on u.id = ll.unit_id
  left join public.countries c on c.id = ll.country_id
  left join lateral (
    select requested_for, scheduled_for
    from public.viewing_requests
    where lead_id = ll.id
    order by created_at desc
    limit 1
  ) vr on true
  left join lateral (
    select due_at
    from public.lead_followups
    where lead_id = ll.id and status = 'open'
    order by due_at asc
    limit 1
  ) lf on true
  where public.crm_can_access_lead(ll.id,'can_manage_leads')
    and (p_status is null or p_status = '' or ll.status = p_status)
  order by ll.created_at desc
$$;
revoke all on function public.get_listing_leads(text) from public,anon,authenticated;
grant execute on function public.get_listing_leads(text) to authenticated;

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
set search_path = ''
as $$
declare
  listing_record public.unit_listings%rowtype;
  new_lead_id uuid;
  lead_status text;
  notify_message text;
  route record;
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

  if listing_record.id is null or not mushavo_private.listing_publisher_eligible(listing_record.property_id,listing_record.published_by) then
    raise exception 'This listing is no longer available.';
  end if;

  -- Re-evaluate on submit. A previously opened form cannot use a revoked grant.
  select * into route from mushavo_private.enquiry_route(listing_record.property_id);
  if not found then
    raise exception 'Enquiries are currently unavailable for this listing.';
  end if;

  lead_status := case when p_preferred_viewing is null then 'new' else 'viewing_requested' end;

  insert into public.listing_leads (
    listing_id, unit_id, property_id, landlord_id, country_id,
    manager_profile_id, management_company_id,
    lead_name, lead_email, lead_phone, message, status
  )
  values (
    listing_record.id, listing_record.unit_id, listing_record.property_id, listing_record.landlord_id, listing_record.country_id,
    route.recipient, route.company_id,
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

  -- One in-app notification for the responsible owner, IPM or company leader.
  -- Keep the applicant's contact details and message in the protected inbox.
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (route.recipient, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  return new_lead_id;
end;
$$;

create or replace function public.set_listing_lead_status(p_lead_id uuid, p_status text, p_lost_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status='viewing_scheduled' then
    raise exception 'Use Schedule a viewing to record the appointment.' using errcode='42501';
  end if;

  if p_status is null or p_status not in ('new', 'viewing_requested', 'follow_up', 'lost') then
    raise exception 'Use the Convert action to convert a lead; otherwise select a valid status.';
  end if;

  if auth.uid() is null or not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  update public.listing_leads
  set status = p_status,
      lost_reason = case when p_status = 'lost' then nullif(trim(coalesce(p_lost_reason, '')), '') else lost_reason end
  where id = p_lead_id and status <> 'converted';
  if not found then
    raise exception 'This lead is missing or already converted. Refresh to see its current status.';
  end if;

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'status_changed', 'Lead marked as ' || replace(p_status, '_', ' ') || '.');
end;
$$;

create or replace function public.add_listing_lead_followup(p_lead_id uuid, p_due_at timestamptz, p_note text, p_assigned_to uuid default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  followup_id uuid;
  lead_record public.listing_leads%rowtype;
begin
  if p_due_at is null or nullif(trim(coalesce(p_note, '')), '') is null then
    raise exception 'Enter a follow-up date and note.';
  end if;

  if not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  -- The client creates reminders for the current handler. Never send a
  -- follow-up notification to an arbitrary profile supplied by a client.
  if p_assigned_to is not null and p_assigned_to is distinct from auth.uid() then
    raise exception 'You may only assign your own follow-up reminders.' using errcode='42501';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id;

  insert into public.lead_followups (lead_id, due_at, assigned_to, note, created_by)
  values (p_lead_id, p_due_at, coalesce(p_assigned_to, auth.uid()), trim(p_note), auth.uid())
  returning id into followup_id;

  update public.listing_leads set status = 'follow_up' where id = p_lead_id and status <> 'converted';

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'followup_added', 'Follow-up reminder added.');

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (coalesce(p_assigned_to, auth.uid()), lead_record.landlord_id, 'lead_followup_due'::public.notification_type, 'Lead follow-up reminder created.', followup_id);

  return followup_id;
end;
$$;

-- Save explicit enquiry and viewing permissions on approval, clearing prior grants on reconnect.

create or replace function public.approve_staff_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.staff_landlord_requests%rowtype;
  staff_record public.profiles%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.staff_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Staff request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  select *
  into staff_record
  from public.profiles
  where id = request_record.staff_profile_id
    and role = 'staff'
    and archived_at is null;

  if not found then
    raise exception 'Staff profile not found.';
  end if;

  if staff_record.staff_type = 'freelancer' and not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  if staff_record.staff_type <> 'freelancer' and (
    select count(*)
    from public.staff_permissions sp
    join public.profiles p on p.id = sp.staff_profile_id
    where sp.landlord_id = request_record.landlord_id
      and sp.status = 'approved'
      and p.role = 'staff'
      and coalesce(p.staff_type, 'landlord') <> 'freelancer'
      and p.archived_at is null
  ) >= coalesce((
    select ls.personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = request_record.landlord_id
    order by ls.created_at desc
    limit 1
  ), 1) then
    raise exception 'This landlord has reached the personal staff limit for their subscription.';
  end if;

  if (
    select count(*)
    from public.staff_permissions sp
    where sp.staff_profile_id = request_record.staff_profile_id
      and sp.status = 'approved'
  ) >= coalesce((select p.staff_max_landlords from public.profiles p where p.id = request_record.staff_profile_id), 2) then
    raise exception 'This staff member has reached their landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.staff_permissions (
    landlord_id,
    staff_profile_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_manage_leads,
    can_schedule_viewings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.landlord_id,
    request_record.staff_profile_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, false),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb
      and p_permissions -> 'can_schedule_viewings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (landlord_id, staff_profile_id)
  do update set
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_manage_leads = excluded.can_manage_leads,
    can_schedule_viewings = excluded.can_schedule_viewings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.staff_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  update public.profiles p
  set landlord_id = coalesce(p.landlord_id, request_record.landlord_id)
  where p.id = request_record.staff_profile_id
    and p.role = 'staff';

  return permission_id;
end;
$$;

create or replace function public.approve_management_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_record public.management_landlord_requests%rowtype;
  company_record public.management_companies%rowtype;
  permission_id uuid;
  selected_property_ids uuid[];
  all_properties_value boolean;
begin
  select *
  into request_record
  from public.management_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Management request not found.';
  end if;

  if request_record.landlord_id is distinct from auth.uid() or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Only this landlord can approve the request.';
  end if;

  if request_record.status <> 'pending' then
    raise exception 'This request has already been reviewed.';
  end if;

  if not public.landlord_can_accept_partner_connection(request_record.landlord_id) then
    raise exception 'This landlord has reached the IPM/PMC connection limit for their subscription.';
  end if;

  select *
  into company_record
  from public.management_companies
  where id = request_record.management_company_id
    and archived_at is null;

  if not found then
    raise exception 'Management company record not found.';
  end if;

  if (
    select count(*)
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = company_record.id
      and mlp.status = 'approved'
      and mlp.landlord_id <> request_record.landlord_id
  ) >= company_record.max_landlords then
    raise exception 'This management company has reached its landlord limit.';
  end if;

  all_properties_value := coalesce((p_permissions ->> 'all_properties')::boolean, false);
  selected_property_ids := case
    when all_properties_value then '{}'::uuid[]
    else public.uuid_array_from_jsonb(p_permissions -> 'property_ids')
  end;

  if not all_properties_value and coalesce(array_length(selected_property_ids, 1), 0) = 0 then
    raise exception 'Select at least one property, or choose All properties.';
  end if;

  if exists (
    select 1
    from unnest(selected_property_ids) selected_property(property_id)
    where not exists (
      select 1
      from public.properties p
      where p.id = selected_property.property_id
        and p.landlord_id = request_record.landlord_id
        and p.archived_at is null
    )
  ) then
    raise exception 'Selected properties must belong to this landlord.';
  end if;

  insert into public.management_landlord_permissions (
    management_company_id,
    leader_profile_id,
    landlord_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_add_properties,
    can_edit_properties,
    can_archive_properties,
    can_view_units,
    can_add_units,
    can_edit_units,
    can_archive_units,
    can_mark_units_vacant,
    can_view_tenants,
    can_add_tenants,
    can_edit_tenants,
    can_archive_tenants,
    can_view_leases,
    can_create_leases,
    can_edit_leases,
    can_terminate_leases,
    can_view_lease_documents,
    can_upload_lease_documents,
    can_manage_leases,
    can_view_payments,
    can_log_payments,
    can_reject_payments,
    can_view_payment_proofs,
    can_verify_payments,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_manage_staff,
    can_publish_listings,
    can_manage_leads,
    can_schedule_viewings,
    can_view_finance,
    status,
    accepted_at
  )
  values (
    request_record.management_company_id,
    request_record.leader_profile_id,
    request_record.landlord_id,
    all_properties_value,
    selected_property_ids,
    coalesce((p_permissions ->> 'can_view_properties')::boolean, true),
    coalesce((p_permissions ->> 'can_add_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_properties')::boolean, false),
    coalesce((p_permissions ->> 'can_view_units')::boolean, false),
    coalesce((p_permissions ->> 'can_add_units')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_units')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_units')::boolean, false),
    coalesce((p_permissions ->> 'can_mark_units_vacant')::boolean, false),
    coalesce((p_permissions ->> 'can_view_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_add_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_archive_tenants')::boolean, false),
    coalesce((p_permissions ->> 'can_view_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_create_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_edit_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_terminate_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_upload_lease_documents')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_leases')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_log_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_reject_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_view_payment_proofs')::boolean, false),
    coalesce((p_permissions ->> 'can_verify_payments')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_create_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_assign_maintenance')::boolean, false),
    coalesce((p_permissions ->> 'can_add_resolution_notes')::boolean, false),
    coalesce((p_permissions ->> 'can_manage_staff')::boolean, true),
    coalesce(p_permissions -> 'can_publish_listings' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb, false),
    coalesce(p_permissions -> 'can_manage_leads' = 'true'::jsonb
      and p_permissions -> 'can_schedule_viewings' = 'true'::jsonb, false),
    coalesce((p_permissions ->> 'can_view_finance')::boolean, false),
    'approved',
    now()
  )
  on conflict (management_company_id, landlord_id)
  do update set
    leader_profile_id = excluded.leader_profile_id,
    all_properties = excluded.all_properties,
    property_ids = excluded.property_ids,
    can_view_properties = excluded.can_view_properties,
    can_add_properties = excluded.can_add_properties,
    can_edit_properties = excluded.can_edit_properties,
    can_archive_properties = excluded.can_archive_properties,
    can_view_units = excluded.can_view_units,
    can_add_units = excluded.can_add_units,
    can_edit_units = excluded.can_edit_units,
    can_archive_units = excluded.can_archive_units,
    can_mark_units_vacant = excluded.can_mark_units_vacant,
    can_view_tenants = excluded.can_view_tenants,
    can_add_tenants = excluded.can_add_tenants,
    can_edit_tenants = excluded.can_edit_tenants,
    can_archive_tenants = excluded.can_archive_tenants,
    can_view_leases = excluded.can_view_leases,
    can_create_leases = excluded.can_create_leases,
    can_edit_leases = excluded.can_edit_leases,
    can_terminate_leases = excluded.can_terminate_leases,
    can_view_lease_documents = excluded.can_view_lease_documents,
    can_upload_lease_documents = excluded.can_upload_lease_documents,
    can_manage_leases = excluded.can_manage_leases,
    can_view_payments = excluded.can_view_payments,
    can_log_payments = excluded.can_log_payments,
    can_reject_payments = excluded.can_reject_payments,
    can_view_payment_proofs = excluded.can_view_payment_proofs,
    can_verify_payments = excluded.can_verify_payments,
    can_manage_maintenance = excluded.can_manage_maintenance,
    can_create_maintenance = excluded.can_create_maintenance,
    can_assign_maintenance = excluded.can_assign_maintenance,
    can_add_resolution_notes = excluded.can_add_resolution_notes,
    can_manage_staff = excluded.can_manage_staff,
    can_publish_listings = excluded.can_publish_listings,
    can_manage_leads = excluded.can_manage_leads,
    can_schedule_viewings = excluded.can_schedule_viewings,
    can_view_finance = excluded.can_view_finance,
    status = 'approved',
    accepted_at = now()
  returning id into permission_id;

  update public.management_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

  return permission_id;
end;
$$;

notify pgrst, 'reload schema';
commit;
