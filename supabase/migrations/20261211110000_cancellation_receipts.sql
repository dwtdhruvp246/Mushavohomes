-- An intake receipt records a customer's instruction for verification by support.
-- It never changes entitlements, creates a credit, or initiates a refund.
alter table public.enquiries add column if not exists cancellation_choice text;
alter table public.enquiries drop constraint if exists enquiries_cancellation_choice_check;
alter table public.enquiries add constraint enquiries_cancellation_choice_check check (
  cancellation_choice is null or
  (source = 'account_request' and enquiry_type = 'cancellation' and cancellation_choice in ('immediate', 'period_end'))
);

create table if not exists mushavo_private.cancellation_receipt_keys (
  request_key uuid primary key,
  enquiry_id uuid not null unique references public.enquiries(id) on delete cascade
);
alter table mushavo_private.cancellation_receipt_keys enable row level security;
revoke all on mushavo_private.cancellation_receipt_keys from public, anon, authenticated;

-- Once a receipt has been issued its date, identity and instruction cannot be
-- retroactively changed by a routine inbox update. Staff can still triage it.
create or replace function mushavo_private.keep_cancellation_receipt()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.cancellation_choice is not null and
    row(new.id, new.created_at, new.email, new.source, new.enquiry_type, new.cancellation_choice,
        new.full_name, new.country_name, new.message) is distinct from
    row(old.id, old.created_at, old.email, old.source, old.enquiry_type, old.cancellation_choice,
        old.full_name, old.country_name, old.message) then
    raise exception 'The original cancellation request must be preserved.';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.keep_cancellation_receipt() from public, anon, authenticated;
drop trigger if exists keep_cancellation_receipt on public.enquiries;
create trigger keep_cancellation_receipt before update on public.enquiries
  for each row execute function mushavo_private.keep_cancellation_receipt();

create or replace function public.submit_cancellation_request(
  p_request_key uuid, p_choice text, p_email text, p_name text default '',
  p_country text default '', p_message text default ''
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  email_address text := lower(btrim(coalesce(p_email, '')));
  contact_name text := coalesce(nullif(btrim(p_name), ''), 'Not provided');
  contact_country text := coalesce(nullif(btrim(p_country), ''), 'Not provided');
  details text := coalesce(nullif(btrim(p_message), ''), 'Review requested.');
  enquiry public.enquiries%rowtype;
begin
  if p_request_key is null or p_choice is null or p_choice not in ('immediate','period_end')
    or length(email_address) > 254 or email_address !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or length(contact_name) > 200 or length(contact_country) > 150 or length(details) > 4000 then
    raise invalid_parameter_value using message = 'Check the cancellation choice, email and message.';
  end if;

  -- Serialize a double submit or a retry after a lost network response. A new
  -- key can never be used to discover someone else's submission by their email.
  perform pg_advisory_xact_lock(hashtextextended('cancellation-receipt|' || p_request_key::text, 0));
  select e.* into enquiry from mushavo_private.cancellation_receipt_keys k
    join public.enquiries e on e.id = k.enquiry_id where k.request_key = p_request_key;
  if found then
    if row(enquiry.email, enquiry.cancellation_choice, enquiry.full_name, enquiry.country_name, enquiry.message)
      is distinct from row(email_address, p_choice, contact_name, contact_country, details) then
      raise sqlstate 'PT409' using message = 'Review the changed request and submit it using a fresh request key.';
    end if;
  else
    insert into public.enquiries(enquiry_type, email, full_name, country_name, message, source, cancellation_choice)
      values ('cancellation', email_address, contact_name, contact_country, details, 'account_request', p_choice)
      returning * into enquiry;
    insert into mushavo_private.cancellation_receipt_keys(request_key, enquiry_id) values(p_request_key, enquiry.id);
  end if;
  return jsonb_build_object('reference', enquiry.id, 'received_at', enquiry.created_at, 'choice', enquiry.cancellation_choice);
end;
$$;
revoke all on function public.submit_cancellation_request(uuid,text,text,text,text,text) from public, anon, authenticated;
grant execute on function public.submit_cancellation_request(uuid,text,text,text,text,text) to anon, authenticated;

-- Account and cancellation requests remain available during suspended access.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/submit_cancellation_request','/rpc/delete_push_subscription') then return; end if;
  state := public.my_account_access_state();
  if state = 'active' then return; end if;
  if state = 'onboarding' and (
    request_path in ('/rpc/get_current_profile','/rpc/register_tenant_account','/rpc/register_free_landlord',
                     '/rpc/register_staff_with_landlord_code','/rpc/accept_profile_invitation',
                     '/rpc/validate_invite_token','/rpc/validate_landlord_code',
                     '/rpc/signup_markets','/rpc/signup_market_enabled')
    or (request_method in ('GET','HEAD') and request_path in ('/countries','/profiles'))
  ) then return; end if;
  raise insufficient_privilege using message = 'Account access is paused. Contact Mushavo Homes for support.';
end;
$$;
revoke all on function public.mushavo_guard_data_request() from public;
grant execute on function public.mushavo_guard_data_request() to anon, authenticated, service_role;
notify pgrst, 'reload schema';
