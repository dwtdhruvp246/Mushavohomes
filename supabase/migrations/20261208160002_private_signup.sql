-- Direct registration validates private identity details inside the authenticated transaction.

begin;

create or replace function public.clear_completed_tenant_signup_id()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  actor uuid := auth.uid();
begin
  if actor is null or not exists (
    select 1 from auth.users u join public.profiles p on p.id = u.id
    where u.id = actor and u.email_confirmed_at is not null
      and u.raw_user_meta_data ->> 'mushavo_signup' = 'tenant_direct'
      and p.role = 'tenant' and p.archived_at is null and p.access_suspended_at is null
    for update of u
  ) then
    return;
  end if;

  update auth.users u set raw_user_meta_data = u.raw_user_meta_data - 'id_number'
  where u.id = actor and exists (
    select 1 from public.tenants t where t.profile_id = actor and t.archived_at is null
      and nullif(lower(btrim(t.id_number)), '') = lower(btrim(u.raw_user_meta_data ->> 'id_number'))
  );
  update auth.identities i set identity_data = i.identity_data - 'id_number'
  where i.user_id = actor and i.provider = 'email' and exists (
    select 1 from public.tenants t where t.profile_id = actor and t.archived_at is null
      and nullif(lower(btrim(t.id_number)), '') = lower(btrim(i.identity_data ->> 'id_number'))
  );
end;
$$;

create or replace function public.register_tenant_account(
  p_full_name text,
  p_phone text,
  p_id_number text,
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  user_id uuid := auth.uid();
  user_email text;
  normalized_email text;
  normalized_name text := trim(coalesce(p_full_name, ''));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  raw_phone text := trim(coalesce(p_phone, ''));
  normalized_id text := lower(trim(coalesce(p_id_number, '')));
  tenant_id uuid;
  existing_profile public.profiles%rowtype;
begin
  if user_id is null then
    raise exception 'You must be signed in to create a tenant account.';
  end if;

  select lower(coalesce(u.email, '')) into user_email
  from auth.users u where u.id = user_id for update;

  select p.* into existing_profile from public.profiles p where p.id = user_id for update;
  if found then
    if existing_profile.role <> 'tenant' or existing_profile.archived_at is not null
       or existing_profile.access_suspended_at is not null then
      raise exception 'This account is not eligible for tenant signup.';
    end if;
    select t.id into tenant_id from public.tenants t
    where t.profile_id = user_id and t.archived_at is null
    order by (t.landlord_id is null) desc, t.created_at, t.id limit 1;
    if found then
      perform public.clear_completed_tenant_signup_id();
      return tenant_id;
    end if;
    if exists (select 1 from public.tenants t where t.profile_id = user_id) then
      raise exception 'Contact support to review the existing tenant record.';
    end if;
  end if;

  normalized_email := lower(trim(coalesce(user_email, '')));

  if normalized_name = '' or normalized_email = '' or length(normalized_phone) < 6 or normalized_id = '' or p_country_id is null then
    raise exception 'Name, country, email, phone number, and national ID number are required.';
  end if;

  if not exists (
    select 1
    from public.countries c
    where c.id = p_country_id
      and c.archived_at is null
  ) then
    raise exception 'Select a valid country before creating the tenant account.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || normalized_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-id:' || normalized_id, 0));

  if exists (
    select 1
    from public.profiles p
    where p.id <> user_id
      and lower(coalesce(p.email, '')) = normalized_email
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.profiles p
    where p.id <> user_id
      and regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and lower(coalesce(t.email, '')) = normalized_email
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  if exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and t.profile_id <> user_id
      and lower(trim(coalesce(t.id_number, ''))) = normalized_id
  ) then
    raise exception 'Your account already exists. Please contact Mushavo Homes support.';
  end if;

  insert into public.profiles (
    id,
    landlord_id,
    full_name,
    phone,
    email,
    role,
    country_id
  )
  values (
    user_id,
    null,
    normalized_name,
    raw_phone,
    normalized_email,
    'tenant',
    p_country_id
  ) on conflict (id) do nothing;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    id_number,
    country_id,
    invite_accepted
  )
  values (
    null,
    user_id,
    normalized_name,
    raw_phone,
    normalized_email,
    p_id_number,
    p_country_id,
    true
  )
  returning id into tenant_id;

  perform public.clear_completed_tenant_signup_id();
  return tenant_id;
end;
$$;

create or replace function public.register_free_landlord(
  p_full_name text,
  p_phone text default '',
  p_country_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  user_email text;
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a landlord account.';
  end if;

  select lower(trim(coalesce(u.email, ''))) into user_email from auth.users u where u.id = auth.uid() for update;

  if trim(coalesce(p_full_name, '')) = '' then
    raise exception 'Full name is required.';
  end if;

  if p_country_id is null then
    raise exception 'Country is required.';
  end if;

  if not exists (
    select 1
    from public.countries c
    where c.id = p_country_id
      and c.archived_at is null
  ) then
    raise exception 'Select a valid country before creating the landlord account.';
  end if;

  if user_email = '' then
    raise exception 'Email could not be read from the signed in user.';
  end if;

  if length(normalized_phone) < 6 then
    raise exception 'Enter a valid phone number.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || user_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));

  if exists (select 1 from public.profiles p where p.id = auth.uid()) then
    raise exception 'This login already has a Mushavo Homes profile.';
  end if;

  if exists (select 1 from public.profiles p where lower(p.email) = user_email and p.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (select 1 from public.tenants t where lower(t.email) = user_email and t.archived_at is null) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = user_email
      and it.used = false
      and it.expires_at > now()
  ) then
    raise exception 'A Mushavo Homes account already exists for this email.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
      and p.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
      and t.archived_at is null
  ) then
    raise exception 'A Mushavo Homes account already exists for this phone number.';
  end if;

  if exists (
    select 1 from public.invite_tokens it
    where not it.used and it.expires_at > now()
      and regexp_replace(coalesce(it.metadata ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    raise exception 'An account could not be registered with those details.';
  end if;

  insert into public.profiles (
    id,
    landlord_id,
    full_name,
    phone,
    email,
    role,
    country_id,
    email_verified,
    verified_at
  )
  values (
    auth.uid(),
    null,
    trim(p_full_name),
    coalesce(trim(p_phone), ''),
    user_email,
    'landlord',
    p_country_id,
    true,
    now()
  );

  update public.landlord_subscriptions
  set
    subscription_plan = 'free',
    property_limit = 1,
    unit_limit = 1,
    personal_staff_limit = 0,
    partner_connection_limit = 1,
    status = 'active',
    expires_at = '2099-12-31 23:59:59+00',
    country_id = p_country_id,
    notes = 'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.',
    updated_at = now()
  where landlord_id = auth.uid();

  if not found then
    insert into public.landlord_subscriptions (
      landlord_id,
      subscription_plan,
      property_limit,
      unit_limit,
      personal_staff_limit,
      partner_connection_limit,
      status,
      expires_at,
      country_id,
      notes
    )
    values (
      auth.uid(),
      'free',
      1,
      1,
      0,
      1,
      'active',
      '2099-12-31 23:59:59+00',
      p_country_id,
      'Free landlord plan: 1 property, 1 unit, 0 personal staff, and 1 IPM or PMC connection.'
    );
  end if;

  return auth.uid();
end;
$$;

revoke execute on function public.signup_identity_exists(text, text) from public, anon, authenticated;
revoke execute on function public.tenant_signup_identity_exists(text, text, text) from public, anon, authenticated;
revoke execute on function public.register_tenant_account(text, text, text, uuid) from public, anon;
revoke execute on function public.register_free_landlord(text, text, uuid) from public, anon;
revoke execute on function public.clear_completed_tenant_signup_id() from public, anon;
grant execute on function public.register_tenant_account(text, text, text, uuid), public.register_free_landlord(text, text, uuid), public.clear_completed_tenant_signup_id() to authenticated;
grant select (name, code) on public.countries to anon;

commit;
