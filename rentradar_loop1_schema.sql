-- Mushavo Homes Supabase SQL Schema
-- Run this in the Supabase SQL Editor for a fresh project.
-- This script creates the schema, RLS policies, triggers, and RPC functions.

begin;

-- Clean up legacy auth triggers/functions from older RentRadar/Mushavo Homes schema versions.
-- Old projects may still have handle_new_user() attached to auth.users, and that
-- function references obsolete tables such as public.account_invitations.
do $$
declare
  legacy_trigger record;
begin
  for legacy_trigger in
    select t.tgname
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace cn on cn.oid = c.relnamespace
    where cn.nspname = 'auth'
      and c.relname = 'users'
      and p.proname = 'handle_new_user'
      and not t.tgisinternal
  loop
    execute format('drop trigger if exists %I on auth.users', legacy_trigger.tgname);
  end loop;

  execute 'drop trigger if exists on_auth_user_created on auth.users';
  execute 'drop trigger if exists handle_new_user on auth.users';
end $$;

drop function if exists public.handle_new_user();
drop function if exists auth.handle_new_user();

create extension if not exists pgcrypto;

create or replace function public.generate_six_digit_code()
returns text
language sql
volatile
as $$
  select lpad(floor(random() * 1000000)::int::text, 6, '0')
$$;

create or replace function public.generate_invite_token(p_bytes integer default 32)
returns text
language sql
volatile
as $$
  select left(
    replace(gen_random_uuid()::text, '-', '')
    || replace(gen_random_uuid()::text, '-', '')
    || md5(clock_timestamp()::text || random()::text),
    greatest(16, p_bytes * 2)
  )
$$;

create table if not exists public.countries (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  code text,
  currency_code text,
  market_enabled_at timestamptz,
  market_enabled_by uuid,
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  constraint countries_name_unique unique (name),
  constraint countries_code_unique unique (code)
);

alter table public.countries add column if not exists market_enabled_at timestamptz;
alter table public.countries add column if not exists market_enabled_by uuid;

create index if not exists countries_created_at_idx on public.countries (created_at desc);

insert into public.countries (code, name, currency_code)
values
  ('AF', 'Afghanistan', null),
  ('AL', 'Albania', null),
  ('DZ', 'Algeria', null),
  ('AD', 'Andorra', null),
  ('AO', 'Angola', null),
  ('AG', 'Antigua and Barbuda', null),
  ('AR', 'Argentina', null),
  ('AM', 'Armenia', null),
  ('AU', 'Australia', null),
  ('AT', 'Austria', null),
  ('AZ', 'Azerbaijan', null),
  ('BS', 'Bahamas', null),
  ('BH', 'Bahrain', null),
  ('BD', 'Bangladesh', null),
  ('BB', 'Barbados', null),
  ('BY', 'Belarus', null),
  ('BE', 'Belgium', null),
  ('BZ', 'Belize', null),
  ('BJ', 'Benin', null),
  ('BT', 'Bhutan', null),
  ('BO', 'Bolivia', null),
  ('BA', 'Bosnia and Herzegovina', null),
  ('BW', 'Botswana', null),
  ('BR', 'Brazil', null),
  ('BN', 'Brunei', null),
  ('BG', 'Bulgaria', null),
  ('BF', 'Burkina Faso', null),
  ('BI', 'Burundi', null),
  ('CV', 'Cabo Verde', null),
  ('KH', 'Cambodia', null),
  ('CM', 'Cameroon', null),
  ('CA', 'Canada', null),
  ('CF', 'Central African Republic', null),
  ('TD', 'Chad', null),
  ('CL', 'Chile', null),
  ('CN', 'China', null),
  ('CO', 'Colombia', null),
  ('KM', 'Comoros', null),
  ('CG', 'Congo', null),
  ('CD', 'Congo Democratic Republic', null),
  ('CR', 'Costa Rica', null),
  ('CI', 'Cote d''Ivoire', null),
  ('HR', 'Croatia', null),
  ('CU', 'Cuba', null),
  ('CY', 'Cyprus', null),
  ('CZ', 'Czechia', null),
  ('DK', 'Denmark', null),
  ('DJ', 'Djibouti', null),
  ('DM', 'Dominica', null),
  ('DO', 'Dominican Republic', null),
  ('EC', 'Ecuador', null),
  ('EG', 'Egypt', null),
  ('SV', 'El Salvador', null),
  ('GQ', 'Equatorial Guinea', null),
  ('ER', 'Eritrea', null),
  ('EE', 'Estonia', null),
  ('SZ', 'Eswatini', null),
  ('ET', 'Ethiopia', null),
  ('FJ', 'Fiji', null),
  ('FI', 'Finland', null),
  ('FR', 'France', null),
  ('GA', 'Gabon', null),
  ('GM', 'Gambia', null),
  ('GE', 'Georgia', null),
  ('DE', 'Germany', null),
  ('GH', 'Ghana', null),
  ('GR', 'Greece', null),
  ('GD', 'Grenada', null),
  ('GT', 'Guatemala', null),
  ('GN', 'Guinea', null),
  ('GW', 'Guinea-Bissau', null),
  ('GY', 'Guyana', null),
  ('HT', 'Haiti', null),
  ('HN', 'Honduras', null),
  ('HU', 'Hungary', null),
  ('IS', 'Iceland', null),
  ('IN', 'India', null),
  ('ID', 'Indonesia', null),
  ('IR', 'Iran', null),
  ('IQ', 'Iraq', null),
  ('IE', 'Ireland', null),
  ('IL', 'Israel', null),
  ('IT', 'Italy', null),
  ('JM', 'Jamaica', null),
  ('JP', 'Japan', null),
  ('JO', 'Jordan', null),
  ('KZ', 'Kazakhstan', null),
  ('KE', 'Kenya', null),
  ('KI', 'Kiribati', null),
  ('XK', 'Kosovo', null),
  ('KW', 'Kuwait', null),
  ('KG', 'Kyrgyzstan', null),
  ('LA', 'Laos', null),
  ('LV', 'Latvia', null),
  ('LB', 'Lebanon', null),
  ('LS', 'Lesotho', null),
  ('LR', 'Liberia', null),
  ('LY', 'Libya', null),
  ('LI', 'Liechtenstein', null),
  ('LT', 'Lithuania', null),
  ('LU', 'Luxembourg', null),
  ('MG', 'Madagascar', null),
  ('MW', 'Malawi', null),
  ('MY', 'Malaysia', 'MYR'),
  ('MV', 'Maldives', null),
  ('ML', 'Mali', null),
  ('MT', 'Malta', null),
  ('MH', 'Marshall Islands', null),
  ('MR', 'Mauritania', null),
  ('MU', 'Mauritius', null),
  ('MX', 'Mexico', null),
  ('FM', 'Micronesia', null),
  ('MD', 'Moldova', null),
  ('MC', 'Monaco', null),
  ('MN', 'Mongolia', null),
  ('ME', 'Montenegro', null),
  ('MA', 'Morocco', null),
  ('MZ', 'Mozambique', null),
  ('MM', 'Myanmar', null),
  ('NA', 'Namibia', null),
  ('NR', 'Nauru', null),
  ('NP', 'Nepal', null),
  ('NL', 'Netherlands', null),
  ('NZ', 'New Zealand', null),
  ('NI', 'Nicaragua', null),
  ('NE', 'Niger', null),
  ('NG', 'Nigeria', null),
  ('KP', 'North Korea', null),
  ('MK', 'North Macedonia', null),
  ('NO', 'Norway', null),
  ('OM', 'Oman', null),
  ('PK', 'Pakistan', null),
  ('PW', 'Palau', null),
  ('PS', 'Palestine', null),
  ('PA', 'Panama', null),
  ('PG', 'Papua New Guinea', null),
  ('PY', 'Paraguay', null),
  ('PE', 'Peru', null),
  ('PH', 'Philippines', null),
  ('PL', 'Poland', null),
  ('PT', 'Portugal', null),
  ('QA', 'Qatar', null),
  ('RO', 'Romania', null),
  ('RU', 'Russia', null),
  ('RW', 'Rwanda', null),
  ('KN', 'Saint Kitts and Nevis', null),
  ('LC', 'Saint Lucia', null),
  ('VC', 'Saint Vincent and the Grenadines', null),
  ('WS', 'Samoa', null),
  ('SM', 'San Marino', null),
  ('ST', 'Sao Tome and Principe', null),
  ('SA', 'Saudi Arabia', null),
  ('SN', 'Senegal', null),
  ('RS', 'Serbia', null),
  ('SC', 'Seychelles', null),
  ('SL', 'Sierra Leone', null),
  ('SG', 'Singapore', null),
  ('SK', 'Slovakia', null),
  ('SI', 'Slovenia', null),
  ('SB', 'Solomon Islands', null),
  ('SO', 'Somalia', null),
  ('ZA', 'South Africa', null),
  ('KR', 'South Korea', null),
  ('SS', 'South Sudan', null),
  ('ES', 'Spain', null),
  ('LK', 'Sri Lanka', null),
  ('SD', 'Sudan', null),
  ('SR', 'Suriname', null),
  ('SE', 'Sweden', null),
  ('CH', 'Switzerland', null),
  ('SY', 'Syria', null),
  ('TW', 'Taiwan', null),
  ('TJ', 'Tajikistan', null),
  ('TZ', 'Tanzania', null),
  ('TH', 'Thailand', null),
  ('TL', 'Timor-Leste', null),
  ('TG', 'Togo', null),
  ('TO', 'Tonga', null),
  ('TT', 'Trinidad and Tobago', null),
  ('TN', 'Tunisia', null),
  ('TR', 'Turkiye', null),
  ('TM', 'Turkmenistan', null),
  ('TV', 'Tuvalu', null),
  ('UG', 'Uganda', null),
  ('UA', 'Ukraine', null),
  ('AE', 'United Arab Emirates', null),
  ('GB', 'United Kingdom', null),
  ('US', 'United States', null),
  ('UY', 'Uruguay', null),
  ('UZ', 'Uzbekistan', null),
  ('VU', 'Vanuatu', null),
  ('VA', 'Vatican City', null),
  ('VE', 'Venezuela', null),
  ('VN', 'Vietnam', null),
  ('YE', 'Yemen', null),
  ('ZM', 'Zambia', null),
  ('ZW', 'Zimbabwe', 'USD')
on conflict (code) do update
set name = excluded.name,
    currency_code = coalesce(excluded.currency_code, public.countries.currency_code),
    archived_at = null;

create table if not exists public.pricing_plans (
  id uuid primary key default gen_random_uuid(),
  country_id uuid null references public.countries(id) on delete set null,
  country_code text,
  country_name text,
  currency_code text not null default 'USD',
  account_type text not null check (account_type in ('landlord', 'ipm', 'pmc')),
  plan_key text not null,
  plan_name text not null,
  display_order integer not null default 100,
  monthly_amount numeric(12,2) not null default 0 check (monthly_amount >= 0),
  yearly_amount numeric(12,2) not null default 0 check (yearly_amount >= 0),
  custom_price_label text,
  description text not null default '',
  limits_summary text not null default '',
  property_limit integer not null default 0 check (property_limit >= 0),
  unit_limit integer not null default 0 check (unit_limit >= 0),
  personal_staff_limit integer not null default 0 check (personal_staff_limit >= 0),
  partner_connection_limit integer not null default 0 check (partner_connection_limit >= 0),
  landlord_limit integer not null default 0 check (landlord_limit >= 0),
  properties_per_landlord_limit integer not null default 0 check (properties_per_landlord_limit >= 0),
  staff_limit integer not null default 0 check (staff_limit >= 0),
  cta_label text,
  cta_href text,
  popular boolean not null default false,
  public_active boolean not null default true,
  updated_by uuid null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  constraint pricing_plans_country_account_plan_unique unique (country_code, account_type, plan_key)
);

alter table public.pricing_plans add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.pricing_plans add column if not exists country_code text;
alter table public.pricing_plans add column if not exists country_name text;
alter table public.pricing_plans add column if not exists currency_code text not null default 'USD';
alter table public.pricing_plans add column if not exists account_type text;
alter table public.pricing_plans add column if not exists plan_key text;
alter table public.pricing_plans add column if not exists plan_name text;
alter table public.pricing_plans add column if not exists display_order integer not null default 100;
alter table public.pricing_plans add column if not exists monthly_amount numeric(12,2) not null default 0;
alter table public.pricing_plans add column if not exists yearly_amount numeric(12,2) not null default 0;
alter table public.pricing_plans add column if not exists custom_price_label text;
alter table public.pricing_plans add column if not exists description text not null default '';
alter table public.pricing_plans add column if not exists limits_summary text not null default '';
alter table public.pricing_plans add column if not exists property_limit integer not null default 0;
alter table public.pricing_plans add column if not exists unit_limit integer not null default 0;
alter table public.pricing_plans add column if not exists personal_staff_limit integer not null default 0;
alter table public.pricing_plans add column if not exists partner_connection_limit integer not null default 0;
alter table public.pricing_plans add column if not exists landlord_limit integer not null default 0;
alter table public.pricing_plans add column if not exists properties_per_landlord_limit integer not null default 0;
alter table public.pricing_plans add column if not exists staff_limit integer not null default 0;
alter table public.pricing_plans add column if not exists cta_label text;
alter table public.pricing_plans add column if not exists cta_href text;
alter table public.pricing_plans add column if not exists popular boolean not null default false;
alter table public.pricing_plans add column if not exists public_active boolean not null default true;
alter table public.pricing_plans add column if not exists updated_by uuid null;
alter table public.pricing_plans add column if not exists updated_at timestamptz not null default now();
alter table public.pricing_plans add column if not exists created_at timestamptz not null default now();

create unique index if not exists pricing_plans_country_account_plan_idx on public.pricing_plans (country_code, account_type, plan_key);
create index if not exists pricing_plans_lookup_idx on public.pricing_plans (country_id, account_type, display_order);
create index if not exists pricing_plans_public_idx on public.pricing_plans (public_active, country_code, account_type, display_order);

do $$
begin
  create type public.user_role as enum ('super_admin', 'landlord', 'staff', 'tenant');
exception when duplicate_object then null;
end $$;

do $$
begin
  alter type public.user_role add value if not exists 'management_leader';
  alter type public.user_role add value if not exists 'management_staff';
  alter type public.user_role add value if not exists 'admin_staff';
end $$;

-- PostgreSQL does not allow newly-added enum values to be used in constraints
-- until the transaction that added them has committed.
commit;

begin;

do $$
begin
  create type public.subscription_status as enum ('trial', 'active', 'suspended');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.unit_status as enum ('vacant', 'occupied');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.lease_status as enum ('active', 'expired', 'terminated');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.payment_method as enum ('cash', 'bank_transfer', 'mobile_money', 'other');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.submission_status as enum ('pending', 'approved', 'rejected');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.maintenance_status as enum (
    'open',
    'quote_requested',
    'quote_sent',
    'approved',
    'scheduled',
    'in_progress',
    'completed',
    'resolved',
    'cancelled'
  );
exception when duplicate_object then null;
end $$;

do $$
begin
  alter type public.maintenance_status add value if not exists 'quote_requested';
  alter type public.maintenance_status add value if not exists 'quote_sent';
  alter type public.maintenance_status add value if not exists 'approved';
  alter type public.maintenance_status add value if not exists 'scheduled';
  alter type public.maintenance_status add value if not exists 'completed';
  alter type public.maintenance_status add value if not exists 'cancelled';
end $$;

do $$
begin
  create type public.priority_level as enum ('low', 'medium', 'high');
exception when duplicate_object then null;
end $$;

do $$
begin
  create type public.notification_type as enum (
    'payment_submitted',
    'payment_approved',
    'payment_rejected',
    'lease_expiring',
    'maintenance_new',
    'maintenance_updated',
    'rent_due',
    'tenant_link_request',
    'tenant_reference_request',
    'lease_lifecycle_reminder',
    'tenant_application_update'
  );
exception when duplicate_object then null;
end $$;

do $$
begin
  alter type public.notification_type add value if not exists 'tenant_link_request';
  alter type public.notification_type add value if not exists 'staff_landlord_request';
  alter type public.notification_type add value if not exists 'management_landlord_request';
  alter type public.notification_type add value if not exists 'tenant_reference_request';
  alter type public.notification_type add value if not exists 'lease_lifecycle_reminder';
  alter type public.notification_type add value if not exists 'tenant_application_update';
  alter type public.notification_type add value if not exists 'listing_lead_created';
  alter type public.notification_type add value if not exists 'viewing_requested';
  alter type public.notification_type add value if not exists 'lead_followup_due';
  alter type public.notification_type add value if not exists 'rent_due_reminder';
  alter type public.notification_type add value if not exists 'overdue_rent_alert';
  alter type public.notification_type add value if not exists 'lease_expiry_reminder';
  alter type public.notification_type add value if not exists 'subscription_expiry_reminder';
  alter type public.notification_type add value if not exists 'maintenance_escalation';
  alter type public.notification_type add value if not exists 'payment_received';
  alter type public.notification_type add value if not exists 'automation_digest';
end $$;

-- Commit enum changes before functions use newly-added enum values.
commit;

begin;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  landlord_id uuid null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  landlord_code text,
  staff_type text not null default 'landlord' check (staff_type in ('landlord', 'freelancer')),
  staff_max_landlords integer not null default 2 check (staff_max_landlords >= 0),
  staff_max_properties_per_landlord integer not null default 5 check (staff_max_properties_per_landlord >= 0),
  staff_subscription_status text not null default 'free' check (staff_subscription_status in ('free', 'trial', 'active', 'suspended')),
  staff_subscription_expires_at date,
  email_verified boolean not null default false,
  verified_at timestamptz,
  full_name text not null,
  phone text,
  email text not null,
  role public.user_role not null,
  telegram_chat_id text,
  telegram_connected boolean not null default false,
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null,
  access_suspended_at timestamptz,
  access_suspended_by uuid null references public.profiles(id) on delete set null,
  constraint profiles_landlord_role_check check (
    (role in ('super_admin', 'landlord', 'management_leader', 'admin_staff') and landlord_id is null)
    or role in ('staff', 'management_staff')
    or role = 'tenant'
  )
);

create unique index if not exists profiles_email_unique_idx on public.profiles (lower(email));
create index if not exists profiles_landlord_id_idx on public.profiles (landlord_id);
alter table public.profiles add column if not exists country_id uuid null references public.countries(id) on delete set null;
create index if not exists profiles_country_id_idx on public.profiles (country_id);
alter table public.profiles add column if not exists landlord_code text;
alter table public.profiles add column if not exists staff_type text not null default 'landlord';
alter table public.profiles add column if not exists staff_max_landlords integer not null default 2;
alter table public.profiles add column if not exists staff_max_properties_per_landlord integer not null default 5;
alter table public.profiles add column if not exists staff_subscription_status text not null default 'free';
alter table public.profiles add column if not exists staff_subscription_expires_at date;
alter table public.profiles add column if not exists email_verified boolean not null default false;
alter table public.profiles add column if not exists verified_at timestamptz;
alter table public.profiles add column if not exists archived_at timestamptz;
alter table public.profiles add column if not exists archived_by uuid null references public.profiles(id) on delete set null;
alter table public.profiles add column if not exists access_suspended_at timestamptz;
alter table public.profiles add column if not exists access_suspended_by uuid null references public.profiles(id) on delete set null;
create unique index if not exists profiles_landlord_code_unique_idx
  on public.profiles (landlord_code)
  where landlord_code is not null;

do $$
begin
  alter table public.profiles drop constraint if exists profiles_landlord_role_check;
  alter table public.profiles add constraint profiles_landlord_role_check check (
    (role in ('super_admin', 'landlord', 'management_leader', 'admin_staff') and landlord_id is null)
    or role in ('staff', 'management_staff')
    or role = 'tenant'
  );
  alter table public.profiles drop constraint if exists profiles_staff_max_landlords_check;
  alter table public.profiles add constraint profiles_staff_max_landlords_check check (staff_max_landlords >= 0);
  alter table public.profiles drop constraint if exists profiles_staff_max_properties_per_landlord_check;
  alter table public.profiles add constraint profiles_staff_max_properties_per_landlord_check check (staff_max_properties_per_landlord >= 0);
  alter table public.profiles drop constraint if exists profiles_staff_type_check;
  alter table public.profiles add constraint profiles_staff_type_check check (staff_type in ('landlord', 'freelancer'));
  alter table public.profiles drop constraint if exists profiles_staff_subscription_status_check;
  alter table public.profiles add constraint profiles_staff_subscription_status_check check (staff_subscription_status in ('free', 'trial', 'active', 'suspended'));
end $$;

create table if not exists public.enquiries (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  email text not null,
  country_name text not null,
  country_id uuid null references public.countries(id) on delete set null,
  enquiry_type text not null,
  message text not null,
  status text not null default 'new',
  source text not null default 'website',
  handled_by uuid null references public.profiles(id) on delete set null,
  handled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint enquiries_status_check check (status in ('new', 'in_progress', 'resolved', 'archived')),
  constraint enquiries_full_name_not_blank check (length(trim(full_name)) > 0),
  constraint enquiries_email_not_blank check (length(trim(email)) > 0),
  constraint enquiries_country_name_not_blank check (length(trim(country_name)) > 0),
  constraint enquiries_message_not_blank check (length(trim(message)) > 0)
);

create index if not exists enquiries_created_at_idx on public.enquiries (created_at desc);
create index if not exists enquiries_country_id_idx on public.enquiries (country_id);
create index if not exists enquiries_status_idx on public.enquiries (status);

create table if not exists public.invite_tokens (
  id uuid primary key default gen_random_uuid(),
  token text not null unique default public.generate_invite_token(32),
  email text not null,
  role public.user_role not null check (role in ('landlord', 'staff', 'tenant', 'management_leader', 'management_staff', 'admin_staff')),
  landlord_id uuid null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  metadata jsonb not null default '{}'::jsonb,
  used boolean not null default false,
  expires_at timestamptz not null default (now() + interval '48 hours'),
  created_at timestamptz not null default now(),
  constraint invite_landlord_scope_check check (
    (role in ('landlord', 'management_leader', 'admin_staff') and landlord_id is null)
    or (role = 'staff' and (landlord_id is not null or metadata ->> 'staff_type' = 'freelancer'))
    or (role = 'tenant' and landlord_id is not null)
    or (role = 'management_staff' and (landlord_id is not null or metadata ->> 'management_company_id' is not null))
  )
);

do $$
begin
  alter table public.invite_tokens drop constraint if exists invite_tokens_role_check;
  alter table public.invite_tokens add constraint invite_tokens_role_check check (role in ('landlord', 'staff', 'tenant', 'management_leader', 'management_staff', 'admin_staff'));
  alter table public.invite_tokens drop constraint if exists invite_landlord_scope_check;
  alter table public.invite_tokens add constraint invite_landlord_scope_check check (
    (role in ('landlord', 'management_leader', 'admin_staff') and landlord_id is null)
    or (role = 'staff' and (landlord_id is not null or metadata ->> 'staff_type' = 'freelancer'))
    or (role = 'tenant' and landlord_id is not null)
    or (role = 'management_staff' and (landlord_id is not null or metadata ->> 'management_company_id' is not null))
  );
end $$;

create index if not exists invite_tokens_email_idx on public.invite_tokens (lower(email));
create index if not exists invite_tokens_landlord_id_idx on public.invite_tokens (landlord_id);
create index if not exists invite_tokens_valid_idx on public.invite_tokens (token, used, expires_at);
alter table public.invite_tokens add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.invite_tokens alter column token set default public.generate_invite_token(32);
create index if not exists invite_tokens_country_id_idx on public.invite_tokens (country_id);

create table if not exists public.landlord_subscriptions (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  subscription_plan text not null default 'free',
  property_limit integer not null default 1 check (property_limit >= 0),
  unit_limit integer not null default 1 check (unit_limit >= 0),
  personal_staff_limit integer not null default 0 check (personal_staff_limit >= 0),
  partner_connection_limit integer not null default 1 check (partner_connection_limit >= 0),
  status public.subscription_status not null default 'active',
  expires_at timestamptz not null default '2099-12-31 23:59:59+00',
  access_suspended_at timestamptz,
  access_suspended_by uuid null references public.profiles(id) on delete set null,
  notes text,
  invite_token_id uuid null references public.invite_tokens(id) on delete set null,
  updated_by uuid null references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

do $$
begin
  with ranked as (
    select
      id,
      row_number() over (
        partition by landlord_id
        order by coalesce(updated_at, created_at, expires_at) desc, created_at desc, id desc
      ) as rn
    from public.landlord_subscriptions
    where landlord_id is not null
  )
  delete from public.landlord_subscriptions ls
  using ranked r
  where ls.id = r.id
    and r.rn > 1;
end $$;

create unique index if not exists landlord_subscriptions_landlord_unique_idx
  on public.landlord_subscriptions (landlord_id)
  where landlord_id is not null;
create unique index if not exists landlord_subscriptions_invite_unique_idx
  on public.landlord_subscriptions (invite_token_id)
  where invite_token_id is not null;
alter table public.landlord_subscriptions add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.landlord_subscriptions add column if not exists subscription_plan text not null default 'free';
alter table public.landlord_subscriptions add column if not exists property_limit integer not null default 1;
alter table public.landlord_subscriptions add column if not exists unit_limit integer not null default 1;
alter table public.landlord_subscriptions add column if not exists personal_staff_limit integer not null default 0;
alter table public.landlord_subscriptions add column if not exists partner_connection_limit integer not null default 1;
alter table public.landlord_subscriptions add column if not exists access_suspended_at timestamptz;
alter table public.landlord_subscriptions add column if not exists access_suspended_by uuid null references public.profiles(id) on delete set null;
alter table public.landlord_subscriptions alter column subscription_plan set default 'free';
alter table public.landlord_subscriptions alter column property_limit set default 1;
alter table public.landlord_subscriptions alter column unit_limit set default 1;
alter table public.landlord_subscriptions alter column personal_staff_limit set default 0;
alter table public.landlord_subscriptions alter column partner_connection_limit set default 1;
alter table public.landlord_subscriptions alter column status set default 'active';
alter table public.landlord_subscriptions alter column expires_at set default '2099-12-31 23:59:59+00';
do $$
begin
  alter table public.landlord_subscriptions drop constraint if exists landlord_subscriptions_property_limit_check;
  alter table public.landlord_subscriptions add constraint landlord_subscriptions_property_limit_check check (property_limit >= 0);
  alter table public.landlord_subscriptions drop constraint if exists landlord_subscriptions_unit_limit_check;
  alter table public.landlord_subscriptions add constraint landlord_subscriptions_unit_limit_check check (unit_limit >= 0);
  alter table public.landlord_subscriptions drop constraint if exists landlord_subscriptions_personal_staff_limit_check;
  alter table public.landlord_subscriptions add constraint landlord_subscriptions_personal_staff_limit_check check (personal_staff_limit >= 0);
  alter table public.landlord_subscriptions drop constraint if exists landlord_subscriptions_partner_connection_limit_check;
  alter table public.landlord_subscriptions add constraint landlord_subscriptions_partner_connection_limit_check check (partner_connection_limit >= 0);
  alter table public.landlord_subscriptions drop constraint if exists landlord_subscriptions_plan_check;
  alter table public.landlord_subscriptions add constraint landlord_subscriptions_plan_check check (subscription_plan in ('free', 'starter', 'growth', 'portfolio', 'standard', 'custom'));
end $$;
create index if not exists landlord_subscriptions_country_id_idx on public.landlord_subscriptions (country_id);

create table if not exists public.landlord_subscription_admin_notes (
  landlord_id uuid primary key references public.profiles(id) on delete cascade,
  notes text not null default '',
  updated_by uuid null references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.admin_notes (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text not null default '',
  visibility text not null default 'personal',
  assigned_to uuid null references public.profiles(id) on delete set null,
  created_by uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'open',
  due_date date,
  completed_at timestamptz,
  completed_by uuid null references public.profiles(id) on delete set null,
  updated_by uuid null references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

alter table public.admin_notes add column if not exists title text not null default '';
alter table public.admin_notes add column if not exists body text not null default '';
alter table public.admin_notes add column if not exists visibility text not null default 'personal';
alter table public.admin_notes add column if not exists assigned_to uuid null references public.profiles(id) on delete set null;
alter table public.admin_notes add column if not exists created_by uuid references public.profiles(id) on delete cascade;
alter table public.admin_notes add column if not exists status text not null default 'open';
alter table public.admin_notes add column if not exists due_date date;
alter table public.admin_notes add column if not exists completed_at timestamptz;
alter table public.admin_notes add column if not exists completed_by uuid null references public.profiles(id) on delete set null;
alter table public.admin_notes add column if not exists updated_by uuid null references public.profiles(id) on delete set null;
alter table public.admin_notes add column if not exists updated_at timestamptz not null default now();
alter table public.admin_notes add column if not exists created_at timestamptz not null default now();

do $$
begin
  alter table public.admin_notes drop constraint if exists admin_notes_visibility_check;
  alter table public.admin_notes add constraint admin_notes_visibility_check check (visibility in ('personal', 'assigned'));
  alter table public.admin_notes drop constraint if exists admin_notes_status_check;
  alter table public.admin_notes add constraint admin_notes_status_check check (status in ('open', 'done'));
  alter table public.admin_notes drop constraint if exists admin_notes_assigned_visibility_check;
  alter table public.admin_notes add constraint admin_notes_assigned_visibility_check check (
    (visibility = 'personal' and assigned_to is null)
    or (visibility = 'assigned' and assigned_to is not null)
  );
end $$;

create index if not exists admin_notes_created_by_idx on public.admin_notes (created_by);
create index if not exists admin_notes_assigned_to_idx on public.admin_notes (assigned_to);
create index if not exists admin_notes_status_idx on public.admin_notes (status);

create table if not exists public.admin_staff_country_assignments (
  staff_profile_id uuid not null references public.profiles(id) on delete cascade,
  country_id uuid not null references public.countries(id) on delete cascade,
  assigned_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (staff_profile_id, country_id)
);

create index if not exists admin_staff_country_assignments_country_id_idx
  on public.admin_staff_country_assignments (country_id);

create table if not exists public.platform_payments (
  id uuid primary key default gen_random_uuid(),
  payer_type text not null default 'landlord' check (payer_type in ('landlord', 'staff', 'management')),
  landlord_id uuid null references public.profiles(id) on delete set null,
  staff_id uuid null references public.profiles(id) on delete set null,
  management_company_id uuid null,
  country_id uuid null references public.countries(id) on delete set null,
  amount_paid numeric(12,2) not null check (amount_paid > 0),
  paid_at date not null default current_date,
  period_start date not null,
  period_end date not null,
  payment_for text not null default 'subscription',
  pricing_plan_id uuid null references public.pricing_plans(id) on delete set null,
  plan_key text,
  plan_name text,
  billing_cycle text,
  notes text,
  recorded_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint platform_payments_payer_check check (
    (payer_type = 'landlord' and landlord_id is not null and staff_id is null and management_company_id is null)
    or (payer_type = 'staff' and staff_id is not null and landlord_id is null and management_company_id is null)
    or (payer_type = 'management' and management_company_id is not null and landlord_id is null and staff_id is null)
  ),
  constraint platform_payments_period_check check (period_end >= period_start)
);

create index if not exists platform_payments_landlord_id_idx on public.platform_payments (landlord_id);
create index if not exists platform_payments_paid_at_idx on public.platform_payments (paid_at desc);
alter table public.platform_payments add column if not exists payer_type text not null default 'landlord';
alter table public.platform_payments add column if not exists staff_id uuid null references public.profiles(id) on delete set null;
alter table public.platform_payments add column if not exists management_company_id uuid null;
alter table public.platform_payments alter column landlord_id drop not null;
alter table public.platform_payments add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.platform_payments add column if not exists payment_for text not null default 'subscription';
alter table public.platform_payments add column if not exists pricing_plan_id uuid null references public.pricing_plans(id) on delete set null;
alter table public.platform_payments add column if not exists plan_key text;
alter table public.platform_payments add column if not exists plan_name text;
alter table public.platform_payments add column if not exists billing_cycle text;
create index if not exists platform_payments_staff_id_idx on public.platform_payments (staff_id);
create index if not exists platform_payments_management_company_id_idx on public.platform_payments (management_company_id);
create index if not exists platform_payments_pricing_plan_id_idx on public.platform_payments (pricing_plan_id);
do $$
begin
  alter table public.platform_payments drop constraint if exists platform_payments_payer_type_check;
  alter table public.platform_payments add constraint platform_payments_payer_type_check check (payer_type in ('landlord', 'staff', 'management'));
  alter table public.platform_payments drop constraint if exists platform_payments_payment_for_check;
  alter table public.platform_payments add constraint platform_payments_payment_for_check check (payment_for in ('subscription'));
  alter table public.platform_payments drop constraint if exists platform_payments_billing_cycle_check;
  alter table public.platform_payments add constraint platform_payments_billing_cycle_check check (billing_cycle is null or billing_cycle in ('monthly', 'yearly'));
  alter table public.platform_payments drop constraint if exists platform_payments_payer_check;
  alter table public.platform_payments add constraint platform_payments_payer_check check (
    (payer_type = 'landlord' and landlord_id is not null and staff_id is null and management_company_id is null)
    or (payer_type = 'staff' and staff_id is not null and landlord_id is null and management_company_id is null)
    or (payer_type = 'management' and management_company_id is not null and landlord_id is null and staff_id is null)
  );
  alter table public.platform_payments drop constraint if exists platform_payments_landlord_id_fkey;
  alter table public.platform_payments add constraint platform_payments_landlord_id_fkey foreign key (landlord_id) references public.profiles(id) on delete set null;
exception when duplicate_object then null;
end $$;
create index if not exists platform_payments_country_id_idx on public.platform_payments (country_id);

create table if not exists public.properties (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  name text not null,
  address text not null,
  city text not null,
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null
);

create index if not exists properties_landlord_id_idx on public.properties (landlord_id);
alter table public.properties add column if not exists archived_at timestamptz;
alter table public.properties add column if not exists archived_by uuid null references public.profiles(id) on delete set null;

create table if not exists public.units (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete cascade,
  unit_number text not null,
  bedrooms numeric(4,1) not null default 0,
  bathrooms numeric(4,1) not null default 0,
  monthly_rent numeric(12,2) not null check (monthly_rent >= 0),
  status public.unit_status not null default 'vacant',
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null,
  unique (property_id, unit_number)
);

create index if not exists units_property_id_idx on public.units (property_id);
alter table public.units add column if not exists archived_at timestamptz;
alter table public.units add column if not exists archived_by uuid null references public.profiles(id) on delete set null;

create table if not exists public.staff_permissions (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  staff_profile_id uuid not null references public.profiles(id) on delete cascade,
  all_properties boolean not null default false,
  property_ids uuid[] not null default '{}'::uuid[],
  can_view_properties boolean not null default true,
  can_add_properties boolean not null default false,
  can_edit_properties boolean not null default false,
  can_archive_properties boolean not null default false,
  can_view_units boolean not null default false,
  can_add_units boolean not null default false,
  can_edit_units boolean not null default false,
  can_archive_units boolean not null default false,
  can_mark_units_vacant boolean not null default false,
  can_add_tenants boolean not null default false,
  can_edit_tenants boolean not null default false,
  can_archive_tenants boolean not null default false,
  can_view_leases boolean not null default false,
  can_create_leases boolean not null default false,
  can_edit_leases boolean not null default false,
  can_terminate_leases boolean not null default false,
  can_view_lease_documents boolean not null default false,
  can_upload_lease_documents boolean not null default false,
  can_log_payments boolean not null default false,
  can_reject_payments boolean not null default false,
  can_view_payment_proofs boolean not null default false,
  can_create_maintenance boolean not null default false,
  can_assign_maintenance boolean not null default false,
  can_add_resolution_notes boolean not null default false,
  can_manage_staff boolean not null default false,
  can_view_finance boolean not null default false,
  can_publish_listings boolean not null default false,
  can_manage_leads boolean not null default false,
  can_schedule_viewings boolean not null default false,
  can_view_tenants boolean not null default false,
  can_manage_maintenance boolean not null default false,
  can_view_payments boolean not null default false,
  can_verify_payments boolean not null default false,
  can_manage_leases boolean not null default false,
  invited_at timestamptz not null default now(),
  accepted_at timestamptz,
  contract_start_date date,
  contract_end_date date,
  status text not null default 'approved' check (status in ('pending', 'approved', 'rejected', 'suspended')),
  unique (landlord_id, staff_profile_id)
);

create index if not exists staff_permissions_landlord_id_idx on public.staff_permissions (landlord_id);
create index if not exists staff_permissions_staff_profile_id_idx on public.staff_permissions (staff_profile_id);
alter table public.staff_permissions add column if not exists can_view_properties boolean not null default true;
alter table public.staff_permissions add column if not exists can_add_properties boolean not null default false;
alter table public.staff_permissions add column if not exists can_edit_properties boolean not null default false;
alter table public.staff_permissions add column if not exists can_archive_properties boolean not null default false;
alter table public.staff_permissions add column if not exists can_view_units boolean not null default false;
alter table public.staff_permissions add column if not exists can_add_units boolean not null default false;
alter table public.staff_permissions add column if not exists can_edit_units boolean not null default false;
alter table public.staff_permissions add column if not exists can_archive_units boolean not null default false;
alter table public.staff_permissions add column if not exists can_mark_units_vacant boolean not null default false;
alter table public.staff_permissions alter column can_view_units set default false;
alter table public.staff_permissions add column if not exists can_add_tenants boolean not null default false;
alter table public.staff_permissions add column if not exists can_edit_tenants boolean not null default false;
alter table public.staff_permissions add column if not exists can_archive_tenants boolean not null default false;
alter table public.staff_permissions add column if not exists can_view_leases boolean not null default false;
alter table public.staff_permissions add column if not exists can_create_leases boolean not null default false;
alter table public.staff_permissions add column if not exists can_edit_leases boolean not null default false;
alter table public.staff_permissions add column if not exists can_terminate_leases boolean not null default false;
alter table public.staff_permissions add column if not exists can_view_lease_documents boolean not null default false;
alter table public.staff_permissions add column if not exists can_upload_lease_documents boolean not null default false;
alter table public.staff_permissions add column if not exists can_log_payments boolean not null default false;
alter table public.staff_permissions add column if not exists can_reject_payments boolean not null default false;
alter table public.staff_permissions add column if not exists can_view_payment_proofs boolean not null default false;
alter table public.staff_permissions add column if not exists can_create_maintenance boolean not null default false;
alter table public.staff_permissions add column if not exists can_assign_maintenance boolean not null default false;
alter table public.staff_permissions add column if not exists can_add_resolution_notes boolean not null default false;
alter table public.staff_permissions add column if not exists can_manage_staff boolean not null default false;
alter table public.staff_permissions add column if not exists can_view_finance boolean not null default false;
alter table public.staff_permissions add column if not exists can_publish_listings boolean not null default false;
alter table public.staff_permissions add column if not exists can_manage_leads boolean not null default false;
alter table public.staff_permissions add column if not exists can_schedule_viewings boolean not null default false;
alter table public.staff_permissions add column if not exists status text not null default 'approved';
alter table public.staff_permissions add column if not exists contract_start_date date;
alter table public.staff_permissions add column if not exists contract_end_date date;
do $$
begin
  alter table public.staff_permissions drop constraint if exists staff_permissions_staff_profile_id_key;
  alter table public.staff_permissions drop constraint if exists staff_permissions_landlord_staff_unique;
  alter table public.staff_permissions add constraint staff_permissions_landlord_staff_unique unique (landlord_id, staff_profile_id);
  alter table public.staff_permissions drop constraint if exists staff_permissions_status_check;
  alter table public.staff_permissions add constraint staff_permissions_status_check check (status in ('pending', 'approved', 'rejected', 'suspended'));
end $$;

create table if not exists public.staff_landlord_requests (
  id uuid primary key default gen_random_uuid(),
  staff_profile_id uuid not null references public.profiles(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  landlord_code text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  notes text,
  unique (staff_profile_id, landlord_id, status)
);

create index if not exists staff_landlord_requests_staff_idx on public.staff_landlord_requests (staff_profile_id);
create index if not exists staff_landlord_requests_landlord_idx on public.staff_landlord_requests (landlord_id);

create table if not exists public.management_companies (
  id uuid primary key default gen_random_uuid(),
  leader_profile_id uuid not null unique references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  company_name text not null,
  phone text,
  max_landlords integer not null default 2 check (max_landlords >= 0),
  max_properties integer not null default 10 check (max_properties >= 0),
  max_staff integer not null default 3 check (max_staff >= 0),
  subscription_status text not null default 'trial' check (subscription_status in ('trial', 'active', 'suspended')),
  subscription_expires_at date,
  access_suspended_at timestamptz,
  access_suspended_by uuid null references public.profiles(id) on delete set null,
  notes text,
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null
);

create index if not exists management_companies_country_idx on public.management_companies (country_id);
create index if not exists management_companies_status_idx on public.management_companies (subscription_status);
alter table public.management_companies add column if not exists max_landlords integer not null default 2;
alter table public.management_companies add column if not exists max_properties integer not null default 10;
alter table public.management_companies add column if not exists max_staff integer not null default 3;
alter table public.management_companies add column if not exists subscription_status text not null default 'trial';
alter table public.management_companies add column if not exists subscription_expires_at date;
alter table public.management_companies add column if not exists access_suspended_at timestamptz;
alter table public.management_companies add column if not exists access_suspended_by uuid null references public.profiles(id) on delete set null;
alter table public.management_companies add column if not exists archived_at timestamptz;
alter table public.management_companies add column if not exists archived_by uuid null references public.profiles(id) on delete set null;

do $$
begin
  alter table public.management_companies drop constraint if exists management_companies_max_landlords_check;
  alter table public.management_companies add constraint management_companies_max_landlords_check check (max_landlords >= 0);
  alter table public.management_companies drop constraint if exists management_companies_max_properties_check;
  alter table public.management_companies add constraint management_companies_max_properties_check check (max_properties >= 0);
  alter table public.management_companies drop constraint if exists management_companies_max_staff_check;
  alter table public.management_companies add constraint management_companies_max_staff_check check (max_staff >= 0);
  alter table public.management_companies drop constraint if exists management_companies_subscription_status_check;
  alter table public.management_companies add constraint management_companies_subscription_status_check check (subscription_status in ('trial', 'active', 'suspended'));
end $$;

do $$
begin
  alter table public.platform_payments drop constraint if exists platform_payments_management_company_id_fkey;
  alter table public.platform_payments add constraint platform_payments_management_company_id_fkey foreign key (management_company_id) references public.management_companies(id) on delete set null;
exception when duplicate_object then null;
end $$;

create table if not exists public.management_landlord_requests (
  id uuid primary key default gen_random_uuid(),
  management_company_id uuid not null references public.management_companies(id) on delete cascade,
  leader_profile_id uuid not null references public.profiles(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  landlord_code text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  notes text
);

create index if not exists management_landlord_requests_company_idx on public.management_landlord_requests (management_company_id);
create index if not exists management_landlord_requests_leader_idx on public.management_landlord_requests (leader_profile_id);
create index if not exists management_landlord_requests_landlord_idx on public.management_landlord_requests (landlord_id);
do $$
begin
  alter table public.management_landlord_requests drop constraint if exists management_landlord_requests_management_company_id_landlord_key;
  alter table public.management_landlord_requests drop constraint if exists management_landlord_requests_management_company_id_landlord_id_key;
  alter table public.management_landlord_requests drop constraint if exists management_landlord_requests_management_company_id_landlord_id_status_key;
end $$;
drop index if exists public.management_landlord_requests_management_company_id_landlord_key;
drop index if exists public.management_landlord_requests_management_company_id_landlord_id_key;
drop index if exists public.management_landlord_requests_management_company_id_landlord_id_status_key;
create unique index if not exists management_landlord_requests_pending_unique
on public.management_landlord_requests (management_company_id, landlord_id)
where status = 'pending';

create table if not exists public.management_landlord_permissions (
  id uuid primary key default gen_random_uuid(),
  management_company_id uuid not null references public.management_companies(id) on delete cascade,
  leader_profile_id uuid not null references public.profiles(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  all_properties boolean not null default false,
  property_ids uuid[] not null default '{}'::uuid[],
  can_view_properties boolean not null default true,
  can_add_properties boolean not null default false,
  can_edit_properties boolean not null default false,
  can_archive_properties boolean not null default false,
  can_view_units boolean not null default false,
  can_add_units boolean not null default false,
  can_edit_units boolean not null default false,
  can_archive_units boolean not null default false,
  can_mark_units_vacant boolean not null default false,
  can_view_tenants boolean not null default false,
  can_add_tenants boolean not null default false,
  can_edit_tenants boolean not null default false,
  can_archive_tenants boolean not null default false,
  can_view_leases boolean not null default false,
  can_create_leases boolean not null default false,
  can_edit_leases boolean not null default false,
  can_terminate_leases boolean not null default false,
  can_view_lease_documents boolean not null default false,
  can_upload_lease_documents boolean not null default false,
  can_manage_leases boolean not null default false,
  can_view_payments boolean not null default false,
  can_log_payments boolean not null default false,
  can_reject_payments boolean not null default false,
  can_view_payment_proofs boolean not null default false,
  can_verify_payments boolean not null default false,
  can_manage_maintenance boolean not null default false,
  can_create_maintenance boolean not null default false,
  can_assign_maintenance boolean not null default false,
  can_add_resolution_notes boolean not null default false,
  can_manage_staff boolean not null default true,
  can_view_finance boolean not null default false,
  can_publish_listings boolean not null default false,
  can_manage_leads boolean not null default false,
  can_schedule_viewings boolean not null default false,
  contract_start_date date,
  contract_end_date date,
  accepted_at timestamptz not null default now(),
  status text not null default 'approved' check (status in ('approved', 'suspended')),
  unique (management_company_id, landlord_id)
);

create index if not exists management_permissions_company_idx on public.management_landlord_permissions (management_company_id);
create index if not exists management_permissions_leader_idx on public.management_landlord_permissions (leader_profile_id);
create index if not exists management_permissions_landlord_idx on public.management_landlord_permissions (landlord_id);
alter table public.management_landlord_permissions add column if not exists contract_start_date date;
alter table public.management_landlord_permissions add column if not exists contract_end_date date;
alter table public.management_landlord_permissions add column if not exists can_publish_listings boolean not null default false;
alter table public.management_landlord_permissions add column if not exists can_manage_leads boolean not null default false;
alter table public.management_landlord_permissions add column if not exists can_schedule_viewings boolean not null default false;

create table if not exists public.partner_payments (
  id uuid primary key default gen_random_uuid(),
  partner_type text not null check (partner_type in ('ipm', 'pmc')),
  partner_staff_id uuid null references public.profiles(id) on delete set null,
  management_company_id uuid null references public.management_companies(id) on delete set null,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  amount_paid numeric(12,2) not null check (amount_paid > 0),
  paid_at date not null default current_date,
  period_start date not null,
  period_end date not null,
  notes text,
  recorded_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint partner_payments_partner_check check (
    (partner_type = 'ipm' and partner_staff_id is not null and management_company_id is null)
    or (partner_type = 'pmc' and management_company_id is not null and partner_staff_id is null)
  ),
  constraint partner_payments_period_check check (period_end >= period_start)
);

create index if not exists partner_payments_partner_staff_idx on public.partner_payments (partner_staff_id);
create index if not exists partner_payments_management_company_idx on public.partner_payments (management_company_id);
create index if not exists partner_payments_landlord_idx on public.partner_payments (landlord_id);
create index if not exists partner_payments_paid_at_idx on public.partner_payments (paid_at desc);

create table if not exists public.partner_reconciliations (
  id uuid primary key default gen_random_uuid(),
  partner_type text not null check (partner_type in ('ipm', 'pmc')),
  partner_staff_id uuid null references public.profiles(id) on delete set null,
  management_company_id uuid null references public.management_companies(id) on delete set null,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  period_start date not null,
  period_end date not null,
  gross_collected numeric(12,2) not null default 0 check (gross_collected >= 0),
  management_fee numeric(12,2) not null default 0 check (management_fee >= 0),
  expenses numeric(12,2) not null default 0 check (expenses >= 0),
  owner_distribution numeric(12,2) not null default 0 check (owner_distribution >= 0),
  status text not null default 'sent_for_approval' check (status in ('draft', 'sent_for_approval', 'approved', 'rejected', 'paid')),
  notes text,
  submitted_by uuid null references public.profiles(id) on delete set null,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  submitted_at timestamptz not null default now(),
  approved_at timestamptz,
  rejected_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint partner_reconciliations_partner_check check (
    (partner_type = 'ipm' and partner_staff_id is not null and management_company_id is null)
    or (partner_type = 'pmc' and management_company_id is not null and partner_staff_id is null)
  ),
  constraint partner_reconciliations_period_check check (period_end >= period_start)
);

create index if not exists partner_reconciliations_partner_staff_idx on public.partner_reconciliations (partner_staff_id);
create index if not exists partner_reconciliations_management_company_idx on public.partner_reconciliations (management_company_id);
create index if not exists partner_reconciliations_landlord_idx on public.partner_reconciliations (landlord_id);
create index if not exists partner_reconciliations_status_idx on public.partner_reconciliations (status);
create index if not exists partner_reconciliations_period_idx on public.partner_reconciliations (period_end desc);

create table if not exists public.management_staff_permissions (
  id uuid primary key default gen_random_uuid(),
  management_company_id uuid not null references public.management_companies(id) on delete cascade,
  staff_profile_id uuid not null references public.profiles(id) on delete cascade,
  all_properties boolean not null default false,
  property_ids uuid[] not null default '{}'::uuid[],
  can_view_properties boolean not null default true,
  can_add_properties boolean not null default false,
  can_edit_properties boolean not null default false,
  can_archive_properties boolean not null default false,
  can_view_units boolean not null default false,
  can_add_units boolean not null default false,
  can_edit_units boolean not null default false,
  can_archive_units boolean not null default false,
  can_mark_units_vacant boolean not null default false,
  can_view_tenants boolean not null default false,
  can_add_tenants boolean not null default false,
  can_edit_tenants boolean not null default false,
  can_archive_tenants boolean not null default false,
  can_view_leases boolean not null default false,
  can_create_leases boolean not null default false,
  can_edit_leases boolean not null default false,
  can_terminate_leases boolean not null default false,
  can_view_lease_documents boolean not null default false,
  can_upload_lease_documents boolean not null default false,
  can_manage_leases boolean not null default false,
  can_view_payments boolean not null default false,
  can_log_payments boolean not null default false,
  can_reject_payments boolean not null default false,
  can_view_payment_proofs boolean not null default false,
  can_verify_payments boolean not null default false,
  can_manage_maintenance boolean not null default false,
  can_create_maintenance boolean not null default false,
  can_assign_maintenance boolean not null default false,
  can_add_resolution_notes boolean not null default false,
  can_manage_staff boolean not null default false,
  can_view_finance boolean not null default false,
  can_publish_listings boolean not null default false,
  can_manage_leads boolean not null default false,
  can_schedule_viewings boolean not null default false,
  invited_at timestamptz not null default now(),
  accepted_at timestamptz,
  status text not null default 'approved' check (status in ('pending', 'approved', 'rejected', 'suspended')),
  unique (management_company_id, staff_profile_id)
);

create index if not exists management_staff_permissions_company_idx on public.management_staff_permissions (management_company_id);
create index if not exists management_staff_permissions_staff_idx on public.management_staff_permissions (staff_profile_id);
alter table public.management_staff_permissions add column if not exists can_publish_listings boolean not null default false;
alter table public.management_staff_permissions add column if not exists can_manage_leads boolean not null default false;
alter table public.management_staff_permissions add column if not exists can_schedule_viewings boolean not null default false;
alter table public.management_staff_permissions add column if not exists can_manage_staff boolean not null default false;
alter table public.management_staff_permissions add column if not exists can_manage_leases boolean not null default false;
alter table public.management_landlord_permissions add column if not exists can_archive_units boolean not null default false;
alter table public.management_landlord_permissions alter column can_view_units set default false;
alter table public.management_staff_permissions add column if not exists can_archive_units boolean not null default false;
alter table public.management_staff_permissions alter column can_view_units set default false;

create table if not exists public.tenants (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid null references public.profiles(id) on delete cascade,
  profile_id uuid null references public.profiles(id) on delete set null,
  country_id uuid null references public.countries(id) on delete set null,
  full_name text not null,
  phone text,
  email text not null,
  id_number text,
  invite_token text,
  invite_accepted boolean not null default false,
  created_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null
);

create index if not exists tenants_landlord_id_idx on public.tenants (landlord_id);
create index if not exists tenants_profile_id_idx on public.tenants (profile_id);
create index if not exists tenants_email_idx on public.tenants (lower(email));
alter table public.tenants alter column landlord_id drop not null;
alter table public.tenants add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.tenants add column if not exists archived_at timestamptz;
alter table public.tenants add column if not exists archived_by uuid null references public.profiles(id) on delete set null;
create index if not exists tenants_country_id_idx on public.tenants (country_id);

create or replace function public.signup_identity_exists(
  p_email text default '',
  p_phone text default ''
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if normalized_email <> '' and exists (
    select 1
    from auth.users u
    where lower(coalesce(u.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.profiles p
    where lower(coalesce(p.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.tenants t
    where lower(coalesce(t.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = normalized_email
      and it.used = false
      and it.expires_at > now()
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from auth.users u
    where regexp_replace(coalesce(u.raw_user_meta_data ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.invite_tokens it
    where regexp_replace(coalesce(it.metadata ->> 'phone', ''), '\D', '', 'g') = normalized_phone
      and it.used = false
      and it.expires_at > now()
  ) then
    return true;
  end if;

  return false;
end;
$$;

drop function if exists public.tenant_signup_identity_exists(text, text, text);

create or replace function public.tenant_signup_identity_exists(
  p_email text default '',
  p_phone text default '',
  p_id_number text default ''
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  normalized_id text := lower(trim(coalesce(p_id_number, '')));
begin
  if normalized_email <> '' and exists (
    select 1
    from auth.users u
    where lower(coalesce(u.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.profiles p
    where lower(coalesce(p.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from auth.users u
    where regexp_replace(coalesce(u.raw_user_meta_data ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if normalized_id <> '' and exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and lower(trim(coalesce(t.id_number, ''))) = normalized_id
  ) then
    return true;
  end if;

  return false;
end;
$$;

drop function if exists public.register_tenant_account(text, text, text);
drop function if exists public.register_tenant_account(text, text, text, uuid);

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
begin
  if user_id is null then
    raise exception 'You must be signed in to create a tenant account.';
  end if;

  select lower(coalesce(u.email, ''))
  into user_email
  from auth.users u
  where u.id = user_id;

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
  )
  on conflict (id) do update
  set full_name = excluded.full_name,
      phone = excluded.phone,
      email = excluded.email,
      role = 'tenant',
      country_id = excluded.country_id,
      landlord_id = null,
      archived_at = null,
      archived_by = null;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  select t.id
  into tenant_id
  from public.tenants t
  where t.profile_id = user_id
    and t.landlord_id is null
    and t.archived_at is null
  order by t.created_at desc
  limit 1;

  if tenant_id is null then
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
  else
    update public.tenants
    set full_name = normalized_name,
        phone = raw_phone,
        email = normalized_email,
        id_number = p_id_number,
        country_id = p_country_id,
        invite_accepted = true
    where id = tenant_id;
  end if;

  return tenant_id;
end;
$$;

create or replace function public.enforce_active_tenant_relationship_unique()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.landlord_id is not null and new.archived_at is null and exists (
    select 1
    from public.tenants t
    where t.landlord_id = new.landlord_id
      and lower(t.email) = lower(new.email)
      and t.archived_at is null
      and t.id <> new.id
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  return new;
end;
$$;

drop trigger if exists tenants_enforce_active_relationship_unique on public.tenants;
create trigger tenants_enforce_active_relationship_unique
before insert or update of landlord_id, email, archived_at on public.tenants
for each row execute function public.enforce_active_tenant_relationship_unique();

create table if not exists public.leases (
  id uuid primary key default gen_random_uuid(),
  unit_id uuid not null references public.units(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  start_date date not null,
  end_date date not null,
  monthly_rent numeric(12,2) not null check (monthly_rent >= 0),
  deposit_amount numeric(12,2) not null default 0 check (deposit_amount >= 0),
  deposit_paid boolean not null default false,
  lease_document_url text,
  lease_document_path text,
  lease_document_name text,
  lease_document_size integer,
  lease_document_uploaded_by uuid null references public.profiles(id) on delete set null,
  lease_document_uploaded_at timestamptz,
  status public.lease_status not null default 'active',
  created_at timestamptz not null default now(),
  constraint leases_date_check check (end_date >= start_date)
);

create index if not exists leases_landlord_id_idx on public.leases (landlord_id);
create index if not exists leases_unit_id_idx on public.leases (unit_id);
create index if not exists leases_tenant_id_idx on public.leases (tenant_id);
create unique index if not exists leases_one_active_per_unit_idx
  on public.leases (unit_id)
  where status = 'active';

alter table public.leases add column if not exists lease_document_path text;
alter table public.leases add column if not exists lease_document_name text;
alter table public.leases add column if not exists lease_document_size integer;
alter table public.leases add column if not exists lease_document_uploaded_by uuid null references public.profiles(id) on delete set null;
alter table public.leases add column if not exists lease_document_uploaded_at timestamptz;
do $$
begin
  alter table public.leases
    add constraint leases_document_size_check
    check (lease_document_size is null or lease_document_size > 0);
exception when duplicate_object then null;
end $$;

create table if not exists public.payment_submissions (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null references public.leases(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  amount_claimed numeric(12,2) not null check (amount_claimed > 0),
  payment_date date not null,
  payment_method public.payment_method not null,
  rent_period_start date,
  rent_period_end date,
  rent_period_label text,
  payment_purpose text not null default 'rent',
  purpose_description text,
  is_historical boolean not null default false,
  reference_note text,
  proof_image_url text,
  proof_image_path text,
  proof_image_name text,
  proof_image_size integer,
  proof_image_uploaded_by uuid null references public.profiles(id) on delete set null,
  proof_image_uploaded_at timestamptz,
  status public.submission_status not null default 'pending',
  rejection_reason text,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists payment_submissions_lease_id_idx on public.payment_submissions (lease_id);
create index if not exists payment_submissions_tenant_id_idx on public.payment_submissions (tenant_id);
create index if not exists payment_submissions_status_idx on public.payment_submissions (status);

alter table public.payment_submissions add column if not exists proof_image_path text;
alter table public.payment_submissions add column if not exists proof_image_name text;
alter table public.payment_submissions add column if not exists proof_image_size integer;
alter table public.payment_submissions add column if not exists proof_image_uploaded_by uuid null references public.profiles(id) on delete set null;
alter table public.payment_submissions add column if not exists proof_image_uploaded_at timestamptz;
alter table public.payment_submissions add column if not exists rent_period_start date;
alter table public.payment_submissions add column if not exists rent_period_end date;
alter table public.payment_submissions add column if not exists rent_period_label text;
alter table public.payment_submissions add column if not exists payment_purpose text not null default 'rent';
alter table public.payment_submissions add column if not exists purpose_description text;
alter table public.payment_submissions add column if not exists is_historical boolean not null default false;
do $$
begin
  alter table public.payment_submissions
    add constraint payment_submissions_proof_image_size_check
    check (proof_image_size is null or proof_image_size > 0);
exception when duplicate_object then null;
end $$;
do $$
begin
  alter table public.payment_submissions
    add constraint payment_submissions_rent_period_check
    check (rent_period_end is null or rent_period_start is null or rent_period_end >= rent_period_start);
exception when duplicate_object then null;
end $$;
do $$
begin
  alter table public.payment_submissions
    add constraint payment_submissions_payment_purpose_check
    check (payment_purpose in ('rent', 'deposit', 'maintenance', 'other'));
exception when duplicate_object then null;
end $$;

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null references public.leases(id) on delete cascade,
  submission_id uuid null references public.payment_submissions(id) on delete set null,
  amount_paid numeric(12,2) not null check (amount_paid > 0),
  payment_date date not null,
  payment_method public.payment_method not null,
  rent_period_start date,
  rent_period_end date,
  rent_period_label text,
  payment_purpose text not null default 'rent',
  purpose_description text,
  is_historical boolean not null default false,
  notes text,
  receipt_number text unique,
  proof_file_path text,
  proof_file_name text,
  proof_file_size integer,
  proof_file_uploaded_by uuid null references public.profiles(id) on delete set null,
  proof_file_uploaded_at timestamptz,
  recorded_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now()
);

create index if not exists payments_lease_id_idx on public.payments (lease_id);
create index if not exists payments_submission_id_idx on public.payments (submission_id);
alter table public.payments add column if not exists proof_file_path text;
alter table public.payments add column if not exists proof_file_name text;
alter table public.payments add column if not exists proof_file_size integer;
alter table public.payments add column if not exists proof_file_uploaded_by uuid null references public.profiles(id) on delete set null;
alter table public.payments add column if not exists proof_file_uploaded_at timestamptz;
alter table public.payments add column if not exists rent_period_start date;
alter table public.payments add column if not exists rent_period_end date;
alter table public.payments add column if not exists rent_period_label text;
alter table public.payments add column if not exists payment_purpose text not null default 'rent';
alter table public.payments add column if not exists purpose_description text;
alter table public.payments add column if not exists is_historical boolean not null default false;
do $$
begin
  alter table public.payments
    add constraint payments_proof_file_size_check
    check (proof_file_size is null or proof_file_size > 0);
exception when duplicate_object then null;
end $$;
do $$
begin
  alter table public.payments
    add constraint payments_payment_purpose_check
    check (payment_purpose in ('rent', 'deposit', 'maintenance', 'other'));
exception when duplicate_object then null;
end $$;
do $$
begin
  alter table public.payments
    add constraint payments_rent_period_check
    check (rent_period_end is null or rent_period_start is null or rent_period_end >= rent_period_start);
exception when duplicate_object then null;
end $$;

create table if not exists public.lease_charges (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null references public.leases(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  charge_type text not null default 'rent',
  charge_status text not null default 'open',
  due_date date not null,
  period_start date,
  period_end date,
  description text,
  amount numeric(12,2) not null check (amount > 0),
  amount_paid numeric(12,2) not null default 0 check (amount_paid >= 0),
  created_by uuid null references public.profiles(id) on delete set null,
  voided_by uuid null references public.profiles(id) on delete set null,
  voided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint lease_charges_type_check check (charge_type in ('rent', 'deposit', 'maintenance', 'late_fee', 'other')),
  constraint lease_charges_status_check check (charge_status in ('open', 'partially_paid', 'paid', 'void')),
  constraint lease_charges_period_check check (period_end is null or period_start is null or period_end >= period_start),
  constraint lease_charges_paid_not_over_amount check (amount_paid <= amount)
);

create index if not exists lease_charges_lease_id_idx on public.lease_charges (lease_id);
create index if not exists lease_charges_landlord_id_idx on public.lease_charges (landlord_id);
create index if not exists lease_charges_tenant_id_idx on public.lease_charges (tenant_id);
create index if not exists lease_charges_status_due_idx on public.lease_charges (charge_status, due_date);
create unique index if not exists lease_charges_one_rent_period_idx
  on public.lease_charges (lease_id, period_start)
  where charge_type = 'rent' and voided_at is null;
create unique index if not exists lease_charges_one_deposit_idx
  on public.lease_charges (lease_id)
  where charge_type = 'deposit' and voided_at is null;

create table if not exists public.payment_allocations (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.payments(id) on delete cascade,
  charge_id uuid not null references public.lease_charges(id) on delete cascade,
  amount numeric(12,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  constraint payment_allocations_payment_charge_unique unique (payment_id, charge_id)
);

create index if not exists payment_allocations_payment_id_idx on public.payment_allocations (payment_id);
create index if not exists payment_allocations_charge_id_idx on public.payment_allocations (charge_id);

create table if not exists public.lease_ledger_entries (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid null references public.tenants(id) on delete set null,
  lease_id uuid null references public.leases(id) on delete set null,
  unit_id uuid null references public.units(id) on delete set null,
  property_id uuid null references public.properties(id) on delete set null,
  entry_type text not null,
  entry_purpose text not null,
  debit numeric(12,2) not null default 0 check (debit >= 0),
  credit numeric(12,2) not null default 0 check (credit >= 0),
  entry_date date not null default current_date,
  source_table text,
  source_id uuid,
  description text,
  created_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint lease_ledger_entries_type_check check (entry_type in ('charge', 'payment', 'allocation', 'deposit_liability', 'adjustment', 'reversal')),
  constraint lease_ledger_entries_purpose_check check (entry_purpose in ('rent', 'deposit', 'maintenance', 'late_fee', 'other')),
  constraint lease_ledger_entries_amount_check check (debit > 0 or credit > 0)
);

create index if not exists lease_ledger_entries_landlord_id_idx on public.lease_ledger_entries (landlord_id);
create index if not exists lease_ledger_entries_tenant_id_idx on public.lease_ledger_entries (tenant_id);
create index if not exists lease_ledger_entries_lease_id_idx on public.lease_ledger_entries (lease_id);
create index if not exists lease_ledger_entries_entry_date_idx on public.lease_ledger_entries (entry_date);
create index if not exists lease_ledger_entries_source_idx on public.lease_ledger_entries (source_table, source_id);
create unique index if not exists lease_ledger_entries_one_source_entry_idx
  on public.lease_ledger_entries (source_table, source_id, entry_type)
  where source_table is not null and source_id is not null;

create table if not exists public.finance_audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_profile_id uuid null references public.profiles(id) on delete set null,
  landlord_id uuid null references public.profiles(id) on delete set null,
  lease_id uuid null references public.leases(id) on delete set null,
  target_table text not null,
  target_id uuid,
  action text not null,
  before_data jsonb,
  after_data jsonb,
  created_at timestamptz not null default now(),
  constraint finance_audit_events_action_check check (action in ('insert', 'update', 'delete', 'approve', 'void', 'allocate', 'reconcile'))
);

create index if not exists finance_audit_events_landlord_id_idx on public.finance_audit_events (landlord_id);
create index if not exists finance_audit_events_lease_id_idx on public.finance_audit_events (lease_id);
create index if not exists finance_audit_events_target_idx on public.finance_audit_events (target_table, target_id);

create table if not exists public.receipt_counters (
  receipt_year integer primary key,
  last_number integer not null default 0
);

create table if not exists public.maintenance_requests (
  id uuid primary key default gen_random_uuid(),
  unit_id uuid not null references public.units(id) on delete cascade,
  lease_id uuid null references public.leases(id) on delete set null,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  submitted_by_profile_id uuid not null references public.profiles(id) on delete cascade,
  assigned_to_staff_id uuid null references public.profiles(id) on delete set null,
  description text not null,
  photo_url text,
  photo_path text,
  photo_name text,
  photo_size integer,
  photo_uploaded_by uuid null references public.profiles(id) on delete set null,
  photo_uploaded_at timestamptz,
  status public.maintenance_status not null default 'open',
  priority public.priority_level not null default 'medium',
  resolution_notes text,
  workflow_notes text,
  scheduled_for timestamptz,
  final_cost numeric(12,2),
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  completed_at timestamptz,
  completed_by uuid null references public.profiles(id) on delete set null,
  cancelled_at timestamptz,
  cancellation_reason text,
  updated_at timestamptz not null default now(),
  archived_at timestamptz,
  archived_by uuid null references public.profiles(id) on delete set null
);

alter table public.maintenance_requests add column if not exists photo_path text;
alter table public.maintenance_requests add column if not exists photo_name text;
alter table public.maintenance_requests add column if not exists photo_size integer;
alter table public.maintenance_requests add column if not exists photo_uploaded_by uuid null references public.profiles(id) on delete set null;
alter table public.maintenance_requests add column if not exists photo_uploaded_at timestamptz;
alter table public.maintenance_requests add column if not exists workflow_notes text;
alter table public.maintenance_requests add column if not exists scheduled_for timestamptz;
alter table public.maintenance_requests add column if not exists final_cost numeric(12,2);
alter table public.maintenance_requests add column if not exists completed_at timestamptz;
alter table public.maintenance_requests add column if not exists completed_by uuid null references public.profiles(id) on delete set null;
alter table public.maintenance_requests add column if not exists cancelled_at timestamptz;
alter table public.maintenance_requests add column if not exists cancellation_reason text;
alter table public.maintenance_requests add column if not exists updated_at timestamptz not null default now();
alter table public.maintenance_requests add column if not exists archived_at timestamptz;
alter table public.maintenance_requests add column if not exists archived_by uuid null references public.profiles(id) on delete set null;

create index if not exists maintenance_requests_landlord_id_idx on public.maintenance_requests (landlord_id);
create index if not exists maintenance_requests_unit_id_idx on public.maintenance_requests (unit_id);
create index if not exists maintenance_requests_submitted_by_idx on public.maintenance_requests (submitted_by_profile_id);
create index if not exists maintenance_requests_status_idx on public.maintenance_requests (status);
create index if not exists maintenance_requests_scheduled_for_idx on public.maintenance_requests (scheduled_for);

do $$
begin
  alter table public.maintenance_requests
    add constraint maintenance_requests_photo_size_check
    check (photo_size is null or photo_size > 0);
exception when duplicate_object then null;
end $$;

do $$
begin
  alter table public.maintenance_requests
    add constraint maintenance_requests_final_cost_check
    check (final_cost is null or final_cost >= 0);
exception when duplicate_object then null;
end $$;

create table if not exists public.maintenance_quotes (
  id uuid primary key default gen_random_uuid(),
  maintenance_request_id uuid not null references public.maintenance_requests(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  unit_id uuid not null references public.units(id) on delete cascade,
  vendor_name text not null,
  vendor_phone text,
  vendor_email text,
  amount numeric(12,2) not null check (amount > 0),
  currency_code text not null default 'USD',
  notes text,
  status text not null default 'sent_for_approval' check (status in ('sent_for_approval', 'approved', 'rejected', 'cancelled')),
  requested_by uuid null references public.profiles(id) on delete set null,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  submitted_at timestamptz not null default now(),
  approved_at timestamptz,
  rejected_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists maintenance_quotes_request_idx on public.maintenance_quotes (maintenance_request_id);
create index if not exists maintenance_quotes_landlord_idx on public.maintenance_quotes (landlord_id);
create index if not exists maintenance_quotes_unit_idx on public.maintenance_quotes (unit_id);
create index if not exists maintenance_quotes_status_idx on public.maintenance_quotes (status);
create index if not exists maintenance_quotes_submitted_idx on public.maintenance_quotes (submitted_at desc);

create table if not exists public.maintenance_activity (
  id uuid primary key default gen_random_uuid(),
  maintenance_request_id uuid not null references public.maintenance_requests(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  actor_profile_id uuid null references public.profiles(id) on delete set null,
  activity_type text not null,
  title text not null,
  body text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists maintenance_activity_request_idx on public.maintenance_activity (maintenance_request_id);
create index if not exists maintenance_activity_landlord_idx on public.maintenance_activity (landlord_id);
create index if not exists maintenance_activity_created_idx on public.maintenance_activity (created_at desc);

create table if not exists public.property_inspections (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  property_id uuid not null references public.properties(id) on delete cascade,
  unit_id uuid not null references public.units(id) on delete cascade,
  lease_id uuid null references public.leases(id) on delete set null,
  tenant_id uuid null references public.tenants(id) on delete set null,
  maintenance_request_id uuid null references public.maintenance_requests(id) on delete set null,
  inspection_type text not null default 'routine',
  status text not null default 'draft',
  scheduled_for date,
  inspected_at timestamptz,
  inspector_profile_id uuid null references public.profiles(id) on delete set null,
  tenant_signature_name text,
  tenant_signed_at timestamptz,
  meter_readings jsonb not null default '{}'::jsonb,
  room_conditions jsonb not null default '[]'::jsonb,
  summary_notes text,
  deposit_deduction_amount numeric(12,2) not null default 0,
  deposit_deduction_notes text,
  compared_to_inspection_id uuid null references public.property_inspections(id) on delete set null,
  locked_at timestamptz,
  locked_by uuid null references public.profiles(id) on delete set null,
  created_by uuid null references public.profiles(id) on delete set null,
  updated_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint property_inspections_type_check check (inspection_type in ('move_in', 'routine', 'move_out')),
  constraint property_inspections_status_check check (status in ('draft', 'completed', 'locked')),
  constraint property_inspections_deduction_check check (deposit_deduction_amount >= 0)
);

create index if not exists property_inspections_landlord_idx on public.property_inspections (landlord_id);
create index if not exists property_inspections_property_idx on public.property_inspections (property_id);
create index if not exists property_inspections_unit_idx on public.property_inspections (unit_id);
create index if not exists property_inspections_lease_idx on public.property_inspections (lease_id);
create index if not exists property_inspections_tenant_idx on public.property_inspections (tenant_id);
create index if not exists property_inspections_type_idx on public.property_inspections (inspection_type);
create index if not exists property_inspections_status_idx on public.property_inspections (status);
create index if not exists property_inspections_scheduled_idx on public.property_inspections (scheduled_for);

create table if not exists public.inspection_files (
  id uuid primary key default gen_random_uuid(),
  inspection_id uuid not null references public.property_inspections(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  property_id uuid not null references public.properties(id) on delete cascade,
  unit_id uuid not null references public.units(id) on delete cascade,
  lease_id uuid null references public.leases(id) on delete set null,
  tenant_id uuid null references public.tenants(id) on delete set null,
  file_kind text not null default 'photo',
  room_name text,
  caption text,
  object_path text not null unique,
  mime_type text,
  file_size bigint,
  uploaded_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint inspection_files_kind_check check (file_kind in ('photo', 'video', 'document', 'signature', 'deduction_evidence')),
  constraint inspection_files_size_check check (file_size is null or file_size > 0)
);

create index if not exists inspection_files_inspection_idx on public.inspection_files (inspection_id);
create index if not exists inspection_files_landlord_idx on public.inspection_files (landlord_id);
create index if not exists inspection_files_unit_idx on public.inspection_files (unit_id);
create index if not exists inspection_files_tenant_idx on public.inspection_files (tenant_id);
create index if not exists inspection_files_created_idx on public.inspection_files (created_at desc);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  landlord_id uuid null references public.profiles(id) on delete cascade,
  type public.notification_type not null,
  message text not null,
  related_id uuid,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

alter table public.notifications add column if not exists response_status text;

do $$
begin
  alter table public.notifications
    add constraint notifications_response_status_check
    check (response_status is null or response_status in ('pending', 'accepted', 'rejected'));
exception when duplicate_object then null;
end $$;

create index if not exists notifications_profile_id_idx on public.notifications (profile_id, is_read, created_at desc);
create index if not exists notifications_landlord_id_idx on public.notifications (landlord_id);
create index if not exists notifications_related_idx on public.notifications (type, related_id);

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  p256dh_key text not null,
  auth_key text not null,
  device_label text,
  browser_name text,
  platform text,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_used_at timestamptz,
  constraint push_subscriptions_endpoint_not_blank check (length(trim(endpoint)) > 0),
  constraint push_subscriptions_endpoint_length check (length(endpoint) <= 2048),
  constraint push_subscriptions_p256dh_not_blank check (length(trim(p256dh_key)) > 0),
  constraint push_subscriptions_p256dh_length check (length(p256dh_key) <= 512),
  constraint push_subscriptions_auth_not_blank check (length(trim(auth_key)) > 0),
  constraint push_subscriptions_auth_length check (length(auth_key) <= 256),
  constraint push_subscriptions_device_label_length check (device_label is null or length(device_label) <= 120),
  constraint push_subscriptions_browser_name_length check (browser_name is null or length(browser_name) <= 80),
  constraint push_subscriptions_platform_length check (platform is null or length(platform) <= 80),
  constraint push_subscriptions_user_agent_length check (user_agent is null or length(user_agent) <= 1024)
);

create index if not exists push_subscriptions_user_id_idx
  on public.push_subscriptions (user_id, updated_at desc);
create index if not exists push_subscriptions_last_used_idx
  on public.push_subscriptions (last_used_at desc)
  where last_used_at is not null;

create table if not exists public.tenant_applications (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  property_id uuid null references public.properties(id) on delete set null,
  unit_id uuid null references public.units(id) on delete set null,
  tenant_id uuid null references public.tenants(id) on delete set null,
  applicant_name text not null,
  applicant_email text not null,
  applicant_phone text,
  applicant_id_number text,
  status text not null default 'submitted',
  notes text,
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint tenant_applications_status_check check (status in ('submitted', 'reviewing', 'approved', 'rejected', 'withdrawn'))
);

create index if not exists tenant_applications_landlord_idx on public.tenant_applications (landlord_id, status, created_at desc);
create index if not exists tenant_applications_tenant_idx on public.tenant_applications (tenant_id);
create index if not exists tenant_applications_email_idx on public.tenant_applications (lower(applicant_email));

create table if not exists public.tenant_documents (
  id uuid primary key default gen_random_uuid(),
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  lease_id uuid null references public.leases(id) on delete cascade,
  document_type text not null default 'other',
  title text not null,
  file_path text not null,
  file_name text not null,
  file_size integer,
  notes text,
  uploaded_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint tenant_documents_type_check check (document_type in ('identity', 'proof_of_income', 'lease_support', 'move_in', 'move_out', 'reference', 'other')),
  constraint tenant_documents_file_size_check check (file_size is null or file_size > 0)
);

create index if not exists tenant_documents_landlord_idx on public.tenant_documents (landlord_id, created_at desc);
create index if not exists tenant_documents_tenant_idx on public.tenant_documents (tenant_id, created_at desc);
create index if not exists tenant_documents_lease_idx on public.tenant_documents (lease_id);

create table if not exists public.lease_lifecycle_items (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null references public.leases(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  category text not null,
  title text not null,
  notes text,
  due_date date,
  is_done boolean not null default false,
  completed_at timestamptz,
  completed_by uuid null references public.profiles(id) on delete set null,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint lease_lifecycle_items_category_check check (category in ('lease_generation', 'move_in', 'renewal', 'expiry', 'move_out'))
);

create index if not exists lease_lifecycle_items_lease_idx on public.lease_lifecycle_items (lease_id, category, sort_order);
create index if not exists lease_lifecycle_items_landlord_idx on public.lease_lifecycle_items (landlord_id, due_date);
create unique index if not exists lease_lifecycle_items_unique_template_idx
  on public.lease_lifecycle_items (lease_id, category, title);

create table if not exists public.deposit_settlements (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null unique references public.leases(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  deposit_amount numeric(12,2) not null default 0 check (deposit_amount >= 0),
  deductions_amount numeric(12,2) not null default 0 check (deductions_amount >= 0),
  refund_amount numeric(12,2) not null default 0 check (refund_amount >= 0),
  status text not null default 'not_started',
  notes text,
  tenant_notes text,
  settled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint deposit_settlements_status_check check (status in ('not_started', 'draft', 'tenant_review', 'approved', 'paid', 'disputed'))
);

create index if not exists deposit_settlements_landlord_idx on public.deposit_settlements (landlord_id, status);
create index if not exists deposit_settlements_tenant_idx on public.deposit_settlements (tenant_id);
create unique index if not exists deposit_settlements_lease_unique_idx on public.deposit_settlements (lease_id);

create table if not exists public.tenant_reference_requests (
  id uuid primary key default gen_random_uuid(),
  lease_id uuid not null references public.leases(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  requester_name text not null,
  requester_email text not null,
  purpose text,
  consent_status text not null default 'pending',
  response_notes text,
  requested_at timestamptz not null default now(),
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint tenant_reference_requests_consent_check check (consent_status in ('pending', 'approved', 'rejected', 'withdrawn'))
);

create index if not exists tenant_reference_requests_landlord_idx on public.tenant_reference_requests (landlord_id, consent_status, requested_at desc);
create index if not exists tenant_reference_requests_tenant_idx on public.tenant_reference_requests (tenant_id, requested_at desc);
create index if not exists tenant_reference_requests_lease_idx on public.tenant_reference_requests (lease_id);

create table if not exists public.telegram_link_tokens (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  token text not null unique default public.generate_invite_token(32),
  used boolean not null default false,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '48 hours')
);

alter table public.telegram_link_tokens alter column token set default public.generate_invite_token(32);
create index if not exists telegram_link_tokens_profile_id_idx on public.telegram_link_tokens (profile_id);

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace function public.assign_landlord_code()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  next_code text;
  attempts integer := 0;
begin
  if new.role <> 'landlord' or new.landlord_code is not null then
    return new;
  end if;

  loop
    next_code := public.generate_six_digit_code();
    exit when not exists (
      select 1 from public.profiles p where p.landlord_code = next_code
    );
    attempts := attempts + 1;
    if attempts > 25 then
      raise exception 'Could not generate a unique landlord code.';
    end if;
  end loop;

  new.landlord_code := next_code;
  return new;
end;
$$;

drop trigger if exists lease_charges_touch_updated_at on public.lease_charges;
create trigger lease_charges_touch_updated_at
before update on public.lease_charges
for each row execute function public.touch_updated_at();

drop trigger if exists landlord_subscriptions_touch_updated_at on public.landlord_subscriptions;
create trigger landlord_subscriptions_touch_updated_at
before update on public.landlord_subscriptions
for each row execute function public.touch_updated_at();

drop trigger if exists partner_reconciliations_touch_updated_at on public.partner_reconciliations;
create trigger partner_reconciliations_touch_updated_at
before update on public.partner_reconciliations
for each row execute function public.touch_updated_at();

drop trigger if exists maintenance_quotes_touch_updated_at on public.maintenance_quotes;
create trigger maintenance_quotes_touch_updated_at
before update on public.maintenance_quotes
for each row execute function public.touch_updated_at();

drop trigger if exists maintenance_requests_touch_updated_at on public.maintenance_requests;
create trigger maintenance_requests_touch_updated_at
before update on public.maintenance_requests
for each row execute function public.touch_updated_at();

create or replace function public.prevent_locked_inspection_changes()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'DELETE' then
    if old.status = 'locked' then
      raise exception 'Locked inspection records cannot be deleted.';
    end if;
    return old;
  end if;

  if old.status = 'locked' then
    raise exception 'Locked inspection records cannot be changed.';
  end if;

  if new.status = 'locked' and old.status <> 'locked' then
    new.locked_at := coalesce(new.locked_at, now());
    new.locked_by := coalesce(new.locked_by, auth.uid());
  end if;

  new.updated_at := now();
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end;
$$;

create or replace function public.upsert_push_subscription(
  p_endpoint text,
  p_p256dh_key text,
  p_auth_key text,
  p_device_label text default null,
  p_browser_name text default null,
  p_platform text default null,
  p_user_agent text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  current_user_id uuid := auth.uid();
  subscription_id uuid;
  normalized_endpoint text := trim(coalesce(p_endpoint, ''));
begin
  if current_user_id is null then
    raise exception 'You must be signed in to enable push notifications.';
  end if;

  if normalized_endpoint = '' or normalized_endpoint !~ '^https://' or length(normalized_endpoint) > 2048 then
    raise exception 'The push subscription endpoint is invalid.';
  end if;

  if nullif(trim(coalesce(p_p256dh_key, '')), '') is null
     or nullif(trim(coalesce(p_auth_key, '')), '') is null then
    raise exception 'The push subscription keys are incomplete.';
  end if;

  if length(p_p256dh_key) > 512 or length(p_auth_key) > 256 then
    raise exception 'The push subscription keys are invalid.';
  end if;

  if length(coalesce(p_device_label, '')) > 120
     or length(coalesce(p_browser_name, '')) > 80
     or length(coalesce(p_platform, '')) > 80
     or length(coalesce(p_user_agent, '')) > 1024 then
    raise exception 'The push subscription device information is too long.';
  end if;

  insert into public.push_subscriptions (
    user_id,
    endpoint,
    p256dh_key,
    auth_key,
    device_label,
    browser_name,
    platform,
    user_agent,
    last_used_at
  )
  values (
    current_user_id,
    normalized_endpoint,
    trim(p_p256dh_key),
    trim(p_auth_key),
    nullif(trim(coalesce(p_device_label, '')), ''),
    nullif(trim(coalesce(p_browser_name, '')), ''),
    nullif(trim(coalesce(p_platform, '')), ''),
    nullif(trim(coalesce(p_user_agent, '')), ''),
    now()
  )
  on conflict (endpoint) do update
  set user_id = excluded.user_id,
      p256dh_key = excluded.p256dh_key,
      auth_key = excluded.auth_key,
      device_label = excluded.device_label,
      browser_name = excluded.browser_name,
      platform = excluded.platform,
      user_agent = excluded.user_agent,
      updated_at = now(),
      last_used_at = now()
  where public.push_subscriptions.user_id = current_user_id
     or (
       public.push_subscriptions.p256dh_key = excluded.p256dh_key
       and public.push_subscriptions.auth_key = excluded.auth_key
     )
  returning id into subscription_id;

  if subscription_id is null then
    raise exception 'This push subscription belongs to another account.';
  end if;

  return subscription_id;
end;
$$;

create or replace function public.delete_push_subscription(p_endpoint text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  deleted_count integer;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to disable push notifications.';
  end if;

  delete from public.push_subscriptions
  where user_id = auth.uid()
    and endpoint = trim(coalesce(p_endpoint, ''));

  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

drop trigger if exists property_inspections_lock_guard on public.property_inspections;
create trigger property_inspections_lock_guard
before update or delete on public.property_inspections
for each row execute function public.prevent_locked_inspection_changes();

create or replace function public.assign_enquiry_country_id()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.full_name := trim(new.full_name);
  new.email := trim(new.email);
  new.country_name := trim(new.country_name);
  new.enquiry_type := trim(new.enquiry_type);
  new.message := trim(new.message);

  select c.id
  into new.country_id
  from public.countries c
  where lower(c.name) = lower(new.country_name)
    and c.archived_at is null
  limit 1;

  return new;
end;
$$;

drop trigger if exists enquiries_assign_country on public.enquiries;
create trigger enquiries_assign_country
before insert or update of country_name on public.enquiries
for each row execute function public.assign_enquiry_country_id();

drop trigger if exists enquiries_touch_updated_at on public.enquiries;
create trigger enquiries_touch_updated_at
before update on public.enquiries
for each row execute function public.touch_updated_at();

drop trigger if exists push_subscriptions_touch_updated_at on public.push_subscriptions;
create trigger push_subscriptions_touch_updated_at
before update on public.push_subscriptions
for each row execute function public.touch_updated_at();

drop trigger if exists pricing_plans_touch_updated_at on public.pricing_plans;
create trigger pricing_plans_touch_updated_at
before update on public.pricing_plans
for each row execute function public.touch_updated_at();

drop trigger if exists admin_notes_touch_updated_at on public.admin_notes;
create trigger admin_notes_touch_updated_at
before update on public.admin_notes
for each row execute function public.touch_updated_at();

drop trigger if exists tenant_applications_touch_updated_at on public.tenant_applications;
create trigger tenant_applications_touch_updated_at
before update on public.tenant_applications
for each row execute function public.touch_updated_at();

drop trigger if exists tenant_documents_touch_updated_at on public.tenant_documents;
create trigger tenant_documents_touch_updated_at
before update on public.tenant_documents
for each row execute function public.touch_updated_at();

drop trigger if exists lease_lifecycle_items_touch_updated_at on public.lease_lifecycle_items;
create trigger lease_lifecycle_items_touch_updated_at
before update on public.lease_lifecycle_items
for each row execute function public.touch_updated_at();

drop trigger if exists deposit_settlements_touch_updated_at on public.deposit_settlements;
create trigger deposit_settlements_touch_updated_at
before update on public.deposit_settlements
for each row execute function public.touch_updated_at();

drop trigger if exists tenant_reference_requests_touch_updated_at on public.tenant_reference_requests;
create trigger tenant_reference_requests_touch_updated_at
before update on public.tenant_reference_requests
for each row execute function public.touch_updated_at();

drop trigger if exists profiles_assign_landlord_code on public.profiles;
create trigger profiles_assign_landlord_code
before insert or update on public.profiles
for each row execute function public.assign_landlord_code();

create or replace function public.current_profile_role()
returns public.user_role
language sql
stable
security definer
set search_path = public
as $$
  select p.role from public.profiles p where p.id = auth.uid()
$$;

create or replace function public.current_landlord_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select case
    when p.role = 'landlord' then p.id
    when p.role = 'staff' then p.landlord_id
    else null
  end
  from public.profiles p
  where p.id = auth.uid()
$$;

create or replace function public.landlord_can_add_property(p_landlord_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  with limit_row as (
    select coalesce(ls.property_limit, 1) as property_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    select count(*)
    from public.properties p
    where p.landlord_id = p_landlord_id
      and p.archived_at is null
  ) < coalesce((select property_limit from limit_row), 1)
$$;

create or replace function public.landlord_can_add_unit(p_landlord_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  with limit_row as (
    select coalesce(ls.unit_limit, 1) as unit_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    select count(*)
    from public.units u
    join public.properties p on p.id = u.property_id
    where p.landlord_id = p_landlord_id
      and p.archived_at is null
      and u.archived_at is null
  ) < coalesce((select unit_limit from limit_row), 1)
$$;

create or replace function public.landlord_can_invite_personal_staff(p_landlord_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  with limit_row as (
    select coalesce(ls.personal_staff_limit, 0) as personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    (
      select count(distinct sp.staff_profile_id)
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = p_landlord_id
        and sp.status = 'approved'
        and p.role = 'staff'
        and coalesce(p.staff_type, 'landlord') = 'landlord'
        and p.archived_at is null
    ) + (
      select count(*)
      from public.invite_tokens it
      where it.landlord_id = p_landlord_id
        and it.role = 'staff'
        and it.used = false
        and it.expires_at > now()
        and coalesce(it.metadata ->> 'staff_type', 'landlord') = 'landlord'
        and not exists (
          select 1
          from public.staff_permissions sp
          join public.profiles p on p.id = sp.staff_profile_id
          where sp.landlord_id = p_landlord_id
            and sp.status = 'approved'
            and p.role = 'staff'
            and coalesce(p.staff_type, 'landlord') = 'landlord'
            and p.archived_at is null
            and lower(p.email) = lower(it.email)
        )
    )
  ) < coalesce((select personal_staff_limit from limit_row), 0)
$$;

create or replace function public.landlord_can_accept_partner_connection(p_landlord_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  with limit_row as (
    select coalesce(ls.partner_connection_limit, 1) as partner_connection_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    (
      select count(*)
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = p_landlord_id
        and sp.status = 'approved'
        and p.role = 'staff'
        and p.staff_type = 'freelancer'
        and p.archived_at is null
    ) + (
      select count(*)
      from public.management_landlord_permissions mlp
      join public.management_companies mc on mc.id = mlp.management_company_id
      where mlp.landlord_id = p_landlord_id
        and mlp.status = 'approved'
        and mc.archived_at is null
    )
  ) < coalesce((select partner_connection_limit from limit_row), 1)
$$;

create or replace function public.enforce_unit_subscription_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  owner_landlord_id uuid;
begin
  select p.landlord_id
  into owner_landlord_id
  from public.properties p
  where p.id = new.property_id
    and p.archived_at is null;

  if owner_landlord_id is null then
    raise exception 'Property not found for this unit.';
  end if;

  if not public.landlord_can_add_unit(owner_landlord_id) then
    raise exception 'This landlord has reached the unit limit for their subscription.';
  end if;

  return new;
end;
$$;

drop trigger if exists units_enforce_subscription_limit on public.units;
create trigger units_enforce_subscription_limit
before insert on public.units
for each row execute function public.enforce_unit_subscription_limit();

create or replace function public.is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'super_admin'
  )
$$;

create or replace function public.is_super_admin_profile(p_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = p_profile_id
      and p.role = 'super_admin'
      and p.archived_at is null
  )
$$;

create or replace function public.admin_note_assignees()
returns table (
  id uuid,
  full_name text,
  email text,
  role public.user_role
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  caller_role public.user_role;
begin
  select p.role
    into caller_role
  from public.profiles p
  where p.id = auth.uid()
    and p.archived_at is null;

  if caller_role = 'super_admin' then
    return query
    select p.id, p.full_name, p.email, p.role
    from public.profiles p
    where p.role in ('super_admin', 'admin_staff')
      and p.archived_at is null
      and coalesce(p.staff_subscription_status, 'active') <> 'suspended'
    order by
      case when p.role = 'super_admin' then 0 else 1 end,
      nullif(trim(p.full_name), '') nulls last,
      p.email;
    return;
  end if;

  if caller_role = 'admin_staff' then
    return query
    select p.id, p.full_name, p.email, p.role
    from public.profiles p
    where p.archived_at is null
      and (
        p.role = 'super_admin'
        or p.id = auth.uid()
      )
      and coalesce(p.staff_subscription_status, 'active') <> 'suspended'
    order by
      case when p.role = 'super_admin' then 0 else 1 end,
      nullif(trim(p.full_name), '') nulls last,
      p.email;
  end if;
end;
$$;

create or replace function public.current_admin_staff_country_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select p.country_id
  from public.profiles p
  where p.id = auth.uid()
    and p.role = 'admin_staff'
    and p.archived_at is null
$$;

create or replace function public.is_admin_staff_for_country(p_country_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_country_id is not null
    and exists (
      select 1
      from public.profiles p
      where p.id = auth.uid()
        and p.role = 'admin_staff'
        and p.archived_at is null
        and (
          p.country_id = p_country_id
          or exists (
            select 1
            from public.admin_staff_country_assignments asca
            where asca.staff_profile_id = p.id
              and asca.country_id = p_country_id
          )
        )
    )
$$;

create or replace function public.can_access_enquiry(p_country_id uuid, p_country_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_super_admin()
    or exists (
      select 1
      from public.profiles staff
      left join public.admin_staff_country_assignments asca on asca.staff_profile_id = staff.id
      left join public.countries c on c.id = coalesce(asca.country_id, staff.country_id)
      where staff.id = auth.uid()
        and staff.role = 'admin_staff'
        and staff.archived_at is null
        and (
          staff.country_id = p_country_id
          or asca.country_id = p_country_id
          or lower(coalesce(c.name, '')) = lower(coalesce(p_country_name, ''))
        )
    )
$$;

create or replace function public.admin_staff_can_access_landlord(p_landlord_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles landlord
    where landlord.id = p_landlord_id
      and landlord.role = 'landlord'
      and public.is_admin_staff_for_country(landlord.country_id)
  )
$$;

create or replace function public.admin_staff_can_access_property(p_property_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.properties p
    where p.id = p_property_id
      and public.admin_staff_can_access_landlord(p.landlord_id)
  )
$$;

create or replace function public.admin_staff_can_access_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    where u.id = p_unit_id
      and public.admin_staff_can_access_property(u.property_id)
  )
$$;

create or replace function public.admin_staff_can_access_tenant(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.tenants t
    where t.id = p_tenant_id
      and public.admin_staff_can_access_landlord(t.landlord_id)
  )
$$;

create or replace function public.admin_staff_can_access_lease(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and public.admin_staff_can_access_landlord(l.landlord_id)
  )
$$;

create or replace function public.is_landlord()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'landlord'
  )
$$;

create or replace function public.get_current_profile()
returns public.profiles
language sql
stable
security definer
set search_path = public
as $$
  select p.*
  from public.profiles p
  where p.id = auth.uid()
$$;

create or replace function public.staff_permission_flag(flag_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  allowed boolean;
begin
  select case flag_name
    when 'can_view_properties' then sp.can_view_properties
    when 'can_add_properties' then sp.can_add_properties
    when 'can_edit_properties' then sp.can_edit_properties
    when 'can_archive_properties' then sp.can_archive_properties
    when 'can_view_units' then sp.can_view_units
    when 'can_add_units' then sp.can_add_units
    when 'can_edit_units' then sp.can_edit_units
    when 'can_archive_units' then sp.can_archive_units
    when 'can_mark_units_vacant' then sp.can_mark_units_vacant
    when 'can_view_tenants' then sp.can_view_tenants
    when 'can_add_tenants' then sp.can_add_tenants
    when 'can_edit_tenants' then sp.can_edit_tenants
    when 'can_archive_tenants' then sp.can_archive_tenants
    when 'can_view_leases' then sp.can_view_leases or sp.can_manage_leases
    when 'can_create_leases' then sp.can_create_leases or sp.can_manage_leases
    when 'can_edit_leases' then sp.can_edit_leases or sp.can_manage_leases
    when 'can_terminate_leases' then sp.can_terminate_leases or sp.can_manage_leases
    when 'can_view_lease_documents' then sp.can_view_lease_documents or sp.can_manage_leases
    when 'can_upload_lease_documents' then sp.can_upload_lease_documents or sp.can_manage_leases
    when 'can_log_payments' then sp.can_log_payments
    when 'can_reject_payments' then sp.can_reject_payments
    when 'can_view_payment_proofs' then sp.can_view_payment_proofs
    when 'can_manage_maintenance' then sp.can_manage_maintenance
    when 'can_create_maintenance' then sp.can_create_maintenance
    when 'can_assign_maintenance' then sp.can_assign_maintenance
    when 'can_add_resolution_notes' then sp.can_add_resolution_notes
    when 'can_view_payments' then sp.can_view_payments
    when 'can_verify_payments' then sp.can_verify_payments
    when 'can_manage_leases' then sp.can_manage_leases
    when 'can_manage_staff' then sp.can_manage_staff
    when 'can_view_finance' then sp.can_view_finance
    when 'can_publish_listings' then sp.can_publish_listings
    when 'can_manage_leads' then sp.can_manage_leads
    when 'can_schedule_viewings' then sp.can_schedule_viewings
    else false
  end
  into allowed
  from public.staff_permissions sp
  where sp.staff_profile_id = auth.uid()
    and sp.landlord_id = public.current_landlord_id()
    and sp.status = 'approved';

  if not coalesce(allowed, false) then
    return false;
  end if;

  if flag_name in ('can_add_properties', 'can_edit_properties', 'can_archive_properties') then
    return public.staff_permission_flag('can_view_properties');
  end if;

  if flag_name = 'can_view_units' then
    return public.staff_permission_flag('can_view_properties');
  end if;

  if flag_name in ('can_add_units', 'can_edit_units', 'can_archive_units', 'can_mark_units_vacant') then
    return public.staff_permission_flag('can_view_properties') and public.staff_permission_flag('can_view_units');
  end if;

  if flag_name in ('can_add_tenants', 'can_edit_tenants', 'can_archive_tenants') then
    return public.staff_permission_flag('can_view_tenants');
  end if;

  if flag_name = 'can_view_leases' then
    return public.staff_permission_flag('can_view_units');
  end if;

  if flag_name = 'can_create_leases' then
    return public.staff_permission_flag('can_view_units') and public.staff_permission_flag('can_view_tenants');
  end if;

  if flag_name in ('can_edit_leases', 'can_terminate_leases', 'can_view_lease_documents', 'can_upload_lease_documents', 'can_manage_leases') then
    return public.staff_permission_flag('can_view_units');
  end if;

  if flag_name in ('can_publish_listings', 'can_manage_leads', 'can_schedule_viewings') then
    return public.staff_permission_flag('can_view_properties') and public.staff_permission_flag('can_view_units');
  end if;

  return true;
end;
$$;

-- Fresh database bootstrap placeholder.
-- Some RLS policies below reference management_permission_flag(text) before the
-- full implementation is declared later in the file. On an existing database
-- this already existed, but after wiping Supabase the policy creation fails.
-- The real function body later replaces this placeholder with CREATE OR REPLACE.
create or replace function public.management_permission_flag(flag_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.management_can_access_property(p_property_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.management_can_access_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.management_can_access_lease(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.management_can_access_tenant(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.tenant_link_allowed(
  p_tenant_id uuid,
  p_landlord_id uuid,
  p_email text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select false
$$;

create or replace function public.staff_can_access_property(p_property_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = public.current_landlord_id()
      and sp.status = 'approved'
      and (sp.all_properties or p_property_id = any(sp.property_ids))
  )
$$;

create or replace function public.tenant_can_access_property(p_property_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.leases l on l.unit_id = u.id
    join public.tenants t on t.id = l.tenant_id
    where u.property_id = p_property_id
      and t.profile_id = auth.uid()
  )
$$;

create or replace function public.staff_can_access_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    where u.id = p_unit_id
      and public.staff_can_access_property(u.property_id)
  )
$$;

create or replace function public.staff_can_access_lease(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and public.staff_can_access_unit(l.unit_id)
  )
$$;

create or replace function public.staff_can_access_tenant(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.tenants t
    where t.id = p_tenant_id
      and t.landlord_id = public.current_landlord_id()
  )
  or exists (
    select 1
    from public.leases l
    where l.tenant_id = p_tenant_id
      and public.staff_can_access_unit(l.unit_id)
  )
$$;

create or replace function public.lease_document_lease_id(p_object_name text)
returns uuid
language plpgsql
immutable
as $$
declare
  lease_uuid uuid;
begin
  lease_uuid := nullif(split_part(p_object_name, '/', 2), '')::uuid;
  return lease_uuid;
exception when others then
  return null;
end;
$$;

create or replace function public.can_read_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents')
          and public.management_can_access_lease(l.id)
        )
        or t.profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents')
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.tenant_document_tenant_id(p_object_name text)
returns uuid
language plpgsql
immutable
as $$
declare
  tenant_uuid uuid;
begin
  tenant_uuid := nullif(split_part(p_object_name, '/', 1), '')::uuid;
  return tenant_uuid;
exception when others then
  return null;
end;
$$;

create or replace function public.tenant_document_lease_id(p_object_name text)
returns uuid
language plpgsql
immutable
as $$
declare
  lease_uuid uuid;
begin
  lease_uuid := nullif(split_part(p_object_name, '/', 2), '')::uuid;
  return lease_uuid;
exception when others then
  return null;
end;
$$;

create or replace function public.can_read_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents')
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_manage_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents')
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.media_object_row_id(p_object_name text)
returns uuid
language plpgsql
immutable
as $$
declare
  row_uuid uuid;
begin
  row_uuid := nullif(split_part(p_object_name, '/', 2), '')::uuid;
  return row_uuid;
exception when others then
  return null;
end;
$$;

create or replace function public.can_read_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments') or public.management_permission_flag('can_verify_payments'))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      join public.tenants t on t.id = l.tenant_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments') or public.management_permission_flag('can_verify_payments'))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
$$;

create or replace function public.can_manage_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments')
            and public.management_can_access_lease(l.id)
          )
          or (t.profile_id = auth.uid() and ps.status = 'pending')
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments')
            and public.management_can_access_lease(l.id)
          )
        )
    )
$$;

create or replace function public.can_read_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (
            public.management_permission_flag('can_manage_maintenance')
            or public.management_permission_flag('can_create_maintenance')
            or public.management_permission_flag('can_assign_maintenance')
            or public.management_permission_flag('can_add_resolution_notes')
          )
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_manage_maintenance')
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_manage_maintenance')
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.inspection_file_inspection_id(p_object_name text)
returns uuid
language plpgsql
immutable
as $$
declare
  inspection_uuid uuid;
begin
  inspection_uuid := nullif(split_part(p_object_name, '/', 2), '')::uuid;
  return inspection_uuid;
exception when others then
  return null;
end;
$$;

create or replace function public.can_create_inspection_for_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.properties p on p.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_unit(u.id)
        or p.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(u.id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
            or public.staff_permission_flag('can_edit_units')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(u.id)
          and (
            public.current_profile_role() = 'management_leader'
            or public.management_permission_flag('can_manage_maintenance')
            or public.management_permission_flag('can_create_maintenance')
            or public.management_permission_flag('can_add_resolution_notes')
            or public.management_permission_flag('can_edit_units')
          )
        )
      )
  )
$$;

create or replace function public.can_access_inspection(p_inspection_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
begin
  select *
  into inspection_row
  from public.property_inspections
  where id = p_inspection_id;

  if not found then
    return false;
  end if;

  if public.is_super_admin()
     or public.admin_staff_can_access_unit(inspection_row.unit_id)
     or inspection_row.landlord_id = auth.uid()
     or public.staff_can_access_unit(inspection_row.unit_id)
     or public.management_can_access_unit(inspection_row.unit_id) then
    return true;
  end if;

  return exists (
    select 1
    from public.tenants t
    join public.leases l
      on l.id = inspection_row.lease_id
     and l.tenant_id = t.id
     and l.unit_id = inspection_row.unit_id
     and l.landlord_id = inspection_row.landlord_id
    where t.id = inspection_row.tenant_id
      and t.profile_id = auth.uid()
      and t.archived_at is null
      and inspection_row.status in ('completed', 'locked')
  );
end;
$$;

create or replace function public.can_manage_inspection(p_inspection_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
begin
  select *
  into inspection_row
  from public.property_inspections
  where id = p_inspection_id;

  if not found then
    return false;
  end if;

  return public.can_create_inspection_for_unit(inspection_row.unit_id);
end;
$$;

create or replace function public.can_read_inspection_file(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.property_inspections pi
    where pi.id = public.inspection_file_inspection_id(p_object_name)
      and split_part(p_object_name, '/', 1) = pi.landlord_id::text
      and public.can_access_inspection(pi.id)
  )
$$;

create or replace function public.can_manage_inspection_file(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.property_inspections pi
    where pi.id = public.inspection_file_inspection_id(p_object_name)
      and split_part(p_object_name, '/', 1) = pi.landlord_id::text
      and pi.status <> 'locked'
      and public.can_manage_inspection(pi.id)
  )
$$;

create or replace function public.tenant_sign_inspection(
  p_inspection_id uuid,
  p_signature_name text
)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  signed_row public.property_inspections%rowtype;
begin
  if nullif(trim(p_signature_name), '') is null then
    raise exception 'Please enter the tenant signature name.';
  end if;

  update public.property_inspections pi
  set tenant_signature_name = trim(p_signature_name),
      tenant_signed_at = now(),
      updated_at = now(),
      updated_by = auth.uid()
  where pi.id = p_inspection_id
    and pi.status = 'completed'
    and pi.tenant_signed_at is null
    and exists (
      select 1
      from public.tenants t
      join public.leases l
        on l.id = pi.lease_id
       and l.tenant_id = t.id
       and l.unit_id = pi.unit_id
       and l.landlord_id = pi.landlord_id
      where t.id = pi.tenant_id
        and t.profile_id = auth.uid()
        and t.archived_at is null
    )
  returning * into signed_row;

  if not found then
    raise exception 'Inspection could not be signed.';
  end if;

  return signed_row;
end;
$$;

create or replace function public.save_property_inspection(
  p_inspection_id uuid,
  p_unit_id uuid,
  p_inspection_type text,
  p_status text,
  p_scheduled_for date,
  p_inspected_at timestamptz,
  p_compared_to_inspection_id uuid,
  p_meter_readings jsonb,
  p_room_conditions jsonb,
  p_summary_notes text,
  p_deposit_deduction_amount numeric,
  p_deposit_deduction_notes text
)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  property_uuid uuid;
  landlord_uuid uuid;
  lease_uuid uuid;
  tenant_uuid uuid;
  saved_row public.property_inspections%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required.';
  end if;

  if p_inspection_type is null or p_inspection_type not in ('move_in', 'routine', 'move_out') then
    raise exception 'Invalid inspection type.';
  end if;

  if p_status is null or p_status not in ('draft', 'completed') then
    raise exception 'Save the inspection as draft or completed, then use Lock Record.';
  end if;

  if jsonb_typeof(coalesce(p_room_conditions, '[]'::jsonb)) <> 'array' then
    raise exception 'Add at least one room condition before saving the inspection.';
  end if;

  if jsonb_array_length(coalesce(p_room_conditions, '[]'::jsonb)) = 0 then
    raise exception 'Add at least one room condition before saving the inspection.';
  end if;

  if p_inspection_id is null then
    select u.property_id, p.landlord_id, l.id, l.tenant_id
    into property_uuid, landlord_uuid, lease_uuid, tenant_uuid
    from public.units u
    join public.properties p on p.id = u.property_id
    join public.leases l
      on l.unit_id = u.id
     and l.landlord_id = p.landlord_id
     and l.status = 'active'
    join public.tenants t
      on t.id = l.tenant_id
     and t.archived_at is null
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
    order by l.created_at desc
    limit 1;

    if not found then
      raise exception 'An active lease and linked tenant are required for this inspection.';
    end if;

    if not public.can_create_inspection_for_unit(p_unit_id) then
      raise exception 'You do not have permission to manage inspections for this unit.';
    end if;
  else
    select pi.property_id, pi.landlord_id, pi.lease_id, pi.tenant_id
    into property_uuid, landlord_uuid, lease_uuid, tenant_uuid
    from public.property_inspections pi
    where pi.id = p_inspection_id
      and pi.unit_id = p_unit_id
      and pi.status <> 'locked';

    if not found then
      raise exception 'Inspection not found or already locked.';
    end if;

    if not public.can_manage_inspection(p_inspection_id) then
      raise exception 'You do not have permission to manage this inspection.';
    end if;
  end if;

  if p_compared_to_inspection_id is not null and not exists (
    select 1
    from public.property_inspections compared
    where compared.id = p_compared_to_inspection_id
      and compared.unit_id = p_unit_id
      and compared.id is distinct from p_inspection_id
  ) then
    raise exception 'The comparison inspection must belong to the same unit.';
  end if;

  if p_inspection_id is null then
    insert into public.property_inspections (
      landlord_id,
      property_id,
      unit_id,
      lease_id,
      tenant_id,
      inspection_type,
      status,
      scheduled_for,
      inspected_at,
      inspector_profile_id,
      meter_readings,
      room_conditions,
      summary_notes,
      deposit_deduction_amount,
      deposit_deduction_notes,
      compared_to_inspection_id,
      created_by
    ) values (
      landlord_uuid,
      property_uuid,
      p_unit_id,
      lease_uuid,
      tenant_uuid,
      p_inspection_type,
      p_status,
      p_scheduled_for,
      coalesce(p_inspected_at, now()),
      auth.uid(),
      coalesce(p_meter_readings, '{}'::jsonb),
      p_room_conditions,
      nullif(trim(coalesce(p_summary_notes, '')), ''),
      case when p_inspection_type = 'move_out' then greatest(coalesce(p_deposit_deduction_amount, 0), 0) else 0 end,
      case when p_inspection_type = 'move_out' then nullif(trim(coalesce(p_deposit_deduction_notes, '')), '') else null end,
      p_compared_to_inspection_id,
      auth.uid()
    )
    returning * into saved_row;
  else
    update public.property_inspections pi
    set inspection_type = p_inspection_type,
        status = p_status,
        scheduled_for = p_scheduled_for,
        inspected_at = coalesce(p_inspected_at, pi.inspected_at, now()),
        inspector_profile_id = auth.uid(),
        meter_readings = coalesce(p_meter_readings, '{}'::jsonb),
        room_conditions = p_room_conditions,
        summary_notes = nullif(trim(coalesce(p_summary_notes, '')), ''),
        deposit_deduction_amount = case when p_inspection_type = 'move_out' then greatest(coalesce(p_deposit_deduction_amount, 0), 0) else 0 end,
        deposit_deduction_notes = case when p_inspection_type = 'move_out' then nullif(trim(coalesce(p_deposit_deduction_notes, '')), '') else null end,
        compared_to_inspection_id = p_compared_to_inspection_id,
        updated_by = auth.uid()
    where pi.id = p_inspection_id
    returning * into saved_row;
  end if;

  return saved_row;
end;
$$;

create or replace function public.lock_property_inspection(p_inspection_id uuid)
returns public.property_inspections
language plpgsql
security definer
set search_path = public
as $$
declare
  locked_row public.property_inspections%rowtype;
begin
  if auth.uid() is null or not public.can_manage_inspection(p_inspection_id) then
    raise exception 'You do not have permission to lock this inspection.';
  end if;

  update public.property_inspections pi
  set status = 'locked',
      locked_at = now(),
      locked_by = auth.uid(),
      updated_by = auth.uid()
  where pi.id = p_inspection_id
    and pi.status <> 'locked'
  returning * into locked_row;

  if not found then
    raise exception 'Inspection not found or already locked.';
  end if;

  return locked_row;
end;
$$;

create or replace function public.register_inspection_file(
  p_inspection_id uuid,
  p_file_kind text,
  p_room_name text,
  p_caption text,
  p_object_path text,
  p_mime_type text,
  p_file_size bigint
)
returns public.inspection_files
language plpgsql
security definer
set search_path = public
as $$
declare
  inspection_row public.property_inspections%rowtype;
  saved_file public.inspection_files%rowtype;
  expected_prefix text;
begin
  select *
  into inspection_row
  from public.property_inspections pi
  where pi.id = p_inspection_id
    and pi.status <> 'locked';

  if not found or not public.can_manage_inspection(p_inspection_id) then
    raise exception 'You do not have permission to add evidence to this inspection.';
  end if;

  if p_file_kind is null or p_file_kind not in ('photo', 'video', 'document', 'signature', 'deduction_evidence') then
    raise exception 'Invalid inspection evidence type.';
  end if;

  if coalesce(p_file_size, 0) <= 0 then
    raise exception 'Inspection evidence file size is invalid.';
  end if;

  expected_prefix := inspection_row.landlord_id::text || '/' || inspection_row.id::text || '/';
  if p_object_path is null or left(p_object_path, length(expected_prefix)) <> expected_prefix then
    raise exception 'Inspection evidence path does not match the inspection.';
  end if;

  if not exists (
    select 1
    from storage.objects object_row
    where object_row.bucket_id = 'inspection-files'
      and object_row.name = p_object_path
  ) then
    raise exception 'Inspection evidence upload was not found.';
  end if;

  insert into public.inspection_files (
    inspection_id,
    landlord_id,
    property_id,
    unit_id,
    lease_id,
    tenant_id,
    file_kind,
    room_name,
    caption,
    object_path,
    mime_type,
    file_size,
    uploaded_by
  ) values (
    inspection_row.id,
    inspection_row.landlord_id,
    inspection_row.property_id,
    inspection_row.unit_id,
    inspection_row.lease_id,
    inspection_row.tenant_id,
    p_file_kind,
    nullif(trim(coalesce(p_room_name, '')), ''),
    nullif(trim(coalesce(p_caption, '')), ''),
    p_object_path,
    nullif(trim(coalesce(p_mime_type, '')), ''),
    p_file_size,
    auth.uid()
  )
  returning * into saved_file;

  return saved_file;
end;
$$;

create or replace function public.get_my_property_inspections()
returns setof public.property_inspections
language sql
stable
security definer
set search_path = public
as $$
  select pi.*
  from public.property_inspections pi
  join public.tenants t
    on t.id = pi.tenant_id
   and t.profile_id = auth.uid()
   and t.archived_at is null
  join public.leases l
    on l.id = pi.lease_id
   and l.tenant_id = t.id
   and l.unit_id = pi.unit_id
   and l.landlord_id = pi.landlord_id
  where pi.status in ('completed', 'locked')
  order by pi.created_at desc
$$;

create or replace function public.profile_insert_allowed(
  p_email text,
  p_role public.user_role,
  p_landlord_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = lower(p_email)
      and it.role = p_role
      and it.used = false
      and it.expires_at > now()
      and (
        (p_role in ('landlord', 'management_leader', 'admin_staff') and p_landlord_id is null and it.landlord_id is null)
        or (p_role = 'staff' and (
          it.landlord_id = p_landlord_id
          or (p_landlord_id is null and it.landlord_id is null and it.metadata ->> 'staff_type' = 'freelancer')
        ))
        or (p_role = 'management_staff' and (
          it.landlord_id = p_landlord_id
          or (p_landlord_id is null and it.landlord_id is null and it.metadata ->> 'management_company_id' is not null)
        ))
        or (p_role = 'tenant' and (p_landlord_id is null or it.landlord_id = p_landlord_id))
      )
  )
$$;

create or replace function public.current_management_company_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select case
    when p.role = 'management_leader' then mc.id
    when p.role = 'management_staff' then msp.management_company_id
    else null
  end
  from public.profiles p
  left join public.management_companies mc on mc.leader_profile_id = p.id and mc.archived_at is null
  left join public.management_staff_permissions msp on msp.staff_profile_id = p.id and msp.status = 'approved'
  where p.id = auth.uid()
  limit 1
$$;

create or replace function public.is_management_leader_for_company(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.management_companies mc
    where mc.id = p_company_id
      and mc.leader_profile_id = auth.uid()
      and mc.archived_at is null
  )
$$;

create or replace function public.is_management_staff_for_company(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.management_staff_permissions msp
    where msp.management_company_id = p_company_id
      and msp.staff_profile_id = auth.uid()
      and msp.status = 'approved'
  )
$$;

create or replace function public.management_permission_flag(flag_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  allowed boolean;
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  select bool_or((
    case flag_name
    when 'can_view_properties' then mlp.can_view_properties
    when 'can_add_properties' then mlp.can_add_properties
    when 'can_edit_properties' then mlp.can_edit_properties
    when 'can_archive_properties' then mlp.can_archive_properties
    when 'can_view_units' then mlp.can_view_units
    when 'can_add_units' then mlp.can_add_units
    when 'can_edit_units' then mlp.can_edit_units
    when 'can_archive_units' then mlp.can_archive_units
    when 'can_mark_units_vacant' then mlp.can_mark_units_vacant
    when 'can_view_tenants' then mlp.can_view_tenants
    when 'can_add_tenants' then mlp.can_add_tenants
    when 'can_edit_tenants' then mlp.can_edit_tenants
    when 'can_archive_tenants' then mlp.can_archive_tenants
    when 'can_view_leases' then mlp.can_view_leases or mlp.can_manage_leases
    when 'can_create_leases' then mlp.can_create_leases or mlp.can_manage_leases
    when 'can_edit_leases' then mlp.can_edit_leases or mlp.can_manage_leases
    when 'can_terminate_leases' then mlp.can_terminate_leases or mlp.can_manage_leases
    when 'can_view_lease_documents' then mlp.can_view_lease_documents or mlp.can_manage_leases
    when 'can_upload_lease_documents' then mlp.can_upload_lease_documents or mlp.can_manage_leases
    when 'can_log_payments' then mlp.can_log_payments
    when 'can_reject_payments' then mlp.can_reject_payments
    when 'can_view_payment_proofs' then mlp.can_view_payment_proofs
    when 'can_manage_maintenance' then mlp.can_manage_maintenance
    when 'can_create_maintenance' then mlp.can_create_maintenance
    when 'can_assign_maintenance' then mlp.can_assign_maintenance
    when 'can_add_resolution_notes' then mlp.can_add_resolution_notes
    when 'can_view_payments' then mlp.can_view_payments
    when 'can_verify_payments' then mlp.can_verify_payments
    when 'can_manage_staff' then mlp.can_manage_staff
    when 'can_view_finance' then mlp.can_view_finance
    when 'can_publish_listings' then mlp.can_publish_listings
    when 'can_manage_leads' then mlp.can_manage_leads
    when 'can_schedule_viewings' then mlp.can_schedule_viewings
    else false
    end
  )
  and (
    profile_role <> 'management_staff'
    or case flag_name
      when 'can_view_properties' then msp.can_view_properties
      when 'can_add_properties' then msp.can_add_properties
      when 'can_edit_properties' then msp.can_edit_properties
      when 'can_archive_properties' then msp.can_archive_properties
      when 'can_view_units' then msp.can_view_units
      when 'can_add_units' then msp.can_add_units
      when 'can_edit_units' then msp.can_edit_units
      when 'can_archive_units' then msp.can_archive_units
      when 'can_mark_units_vacant' then msp.can_mark_units_vacant
      when 'can_view_tenants' then msp.can_view_tenants
      when 'can_add_tenants' then msp.can_add_tenants
      when 'can_edit_tenants' then msp.can_edit_tenants
      when 'can_archive_tenants' then msp.can_archive_tenants
      when 'can_view_leases' then msp.can_view_leases or msp.can_manage_leases
      when 'can_create_leases' then msp.can_create_leases or msp.can_manage_leases
      when 'can_edit_leases' then msp.can_edit_leases or msp.can_manage_leases
      when 'can_terminate_leases' then msp.can_terminate_leases or msp.can_manage_leases
      when 'can_view_lease_documents' then msp.can_view_lease_documents or msp.can_manage_leases
      when 'can_upload_lease_documents' then msp.can_upload_lease_documents or msp.can_manage_leases
      when 'can_log_payments' then msp.can_log_payments
      when 'can_reject_payments' then msp.can_reject_payments
      when 'can_view_payment_proofs' then msp.can_view_payment_proofs
      when 'can_manage_maintenance' then msp.can_manage_maintenance
      when 'can_create_maintenance' then msp.can_create_maintenance
      when 'can_assign_maintenance' then msp.can_assign_maintenance
      when 'can_add_resolution_notes' then msp.can_add_resolution_notes
      when 'can_view_payments' then msp.can_view_payments
      when 'can_verify_payments' then msp.can_verify_payments
      when 'can_manage_staff' then msp.can_manage_staff
      when 'can_view_finance' then msp.can_view_finance
      when 'can_publish_listings' then msp.can_publish_listings
      when 'can_manage_leads' then msp.can_manage_leads
      when 'can_schedule_viewings' then msp.can_schedule_viewings
      else false
    end
  ))
  into allowed
  from public.management_landlord_permissions mlp
  left join public.management_staff_permissions msp
    on msp.management_company_id = mlp.management_company_id
    and msp.staff_profile_id = auth.uid()
    and msp.status = 'approved'
  where mlp.management_company_id = public.current_management_company_id()
    and mlp.status = 'approved'
    and (
      profile_role <> 'management_staff'
      or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
    )
  ;

  if not coalesce(allowed, false) then
    return false;
  end if;

  if flag_name in ('can_add_properties', 'can_edit_properties', 'can_archive_properties') then
    return public.management_permission_flag('can_view_properties');
  end if;

  if flag_name = 'can_view_units' then
    return public.management_permission_flag('can_view_properties');
  end if;

  if flag_name in ('can_add_units', 'can_edit_units', 'can_archive_units', 'can_mark_units_vacant') then
    return public.management_permission_flag('can_view_properties') and public.management_permission_flag('can_view_units');
  end if;

  if flag_name in ('can_add_tenants', 'can_edit_tenants', 'can_archive_tenants') then
    return public.management_permission_flag('can_view_tenants');
  end if;

  if flag_name = 'can_view_leases' then
    return public.management_permission_flag('can_view_units');
  end if;

  if flag_name = 'can_create_leases' then
    return public.management_permission_flag('can_view_units') and public.management_permission_flag('can_view_tenants');
  end if;

  if flag_name in ('can_edit_leases', 'can_terminate_leases', 'can_view_lease_documents', 'can_upload_lease_documents', 'can_manage_leases') then
    return public.management_permission_flag('can_view_units');
  end if;

  if flag_name in ('can_publish_listings', 'can_manage_leads', 'can_schedule_viewings') then
    return public.management_permission_flag('can_view_properties') and public.management_permission_flag('can_view_units');
  end if;

  return true;
end;
$$;

create or replace function public.property_unit_permission_allowed(flag_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if profile_role = 'landlord' then
    return true;
  end if;

  if profile_role = 'staff' then
    return public.staff_permission_flag(flag_name);
  end if;

  if profile_role in ('management_leader', 'management_staff') then
    return public.management_permission_flag(flag_name);
  end if;

  return false;
end;
$$;

create or replace function public.enforce_property_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.name is distinct from new.name
    or old.address is distinct from new.address
    or old.city is distinct from new.city
  ) and not public.property_unit_permission_allowed('can_edit_properties') then
    raise exception 'Missing permission: edit properties.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_properties') then
    raise exception 'Missing permission: archive properties.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units') then
    raise exception 'Missing permission: edit units.';
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not public.property_unit_permission_allowed('can_mark_units_vacant') then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units') then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_lease_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_id is distinct from new.unit_id
    or old.tenant_id is distinct from new.tenant_id
    or old.start_date is distinct from new.start_date
    or old.end_date is distinct from new.end_date
    or old.monthly_rent is distinct from new.monthly_rent
    or old.deposit_amount is distinct from new.deposit_amount
    or old.deposit_paid is distinct from new.deposit_paid
  ) and not public.property_unit_permission_allowed('can_edit_leases') then
    raise exception 'Missing permission: edit leases.';
  end if;

  if old.status is distinct from new.status then
    if new.status = 'terminated' then
      if not (
        public.property_unit_permission_allowed('can_terminate_leases')
        or public.property_unit_permission_allowed('can_mark_units_vacant')
      ) then
        raise exception 'Missing permission: terminate leases.';
      end if;
    elsif not public.property_unit_permission_allowed('can_edit_leases') then
      raise exception 'Missing permission: edit leases.';
    end if;
  end if;

  if (
    old.lease_document_url is distinct from new.lease_document_url
    or old.lease_document_path is distinct from new.lease_document_path
    or old.lease_document_name is distinct from new.lease_document_name
    or old.lease_document_size is distinct from new.lease_document_size
    or old.lease_document_uploaded_by is distinct from new.lease_document_uploaded_by
    or old.lease_document_uploaded_at is distinct from new.lease_document_uploaded_at
  ) and not public.property_unit_permission_allowed('can_upload_lease_documents') then
    raise exception 'Missing permission: upload lease PDFs.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_tenant_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if current_setting('request.mushavo_tenant_self_write', true) = 'true' then
    return new;
  end if;

  if profile_role in ('super_admin', 'landlord') then
    return new;
  end if;

  if (
    lower(old.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
    and public.tenant_link_allowed(old.id, old.landlord_id, old.email)
  ) then
    if (
      old.profile_id is distinct from new.profile_id
      or old.invite_accepted is distinct from new.invite_accepted
    )
    and old.landlord_id is not distinct from new.landlord_id
    and old.full_name is not distinct from new.full_name
    and old.phone is not distinct from new.phone
    and old.email is not distinct from new.email
    and old.id_number is not distinct from new.id_number
    and old.archived_at is not distinct from new.archived_at
    and old.archived_by is not distinct from new.archived_by then
      return new;
    end if;
  end if;

  if (
    old.full_name is distinct from new.full_name
    or old.phone is distinct from new.phone
    or old.email is distinct from new.email
    or old.id_number is distinct from new.id_number
  ) and not public.property_unit_permission_allowed('can_edit_tenants') then
    raise exception 'Missing permission: edit tenants.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_tenants') then
    raise exception 'Missing permission: archive tenants.';
  end if;

  if (
    old.landlord_id is distinct from new.landlord_id
    or old.profile_id is distinct from new.profile_id
    or old.invite_token is distinct from new.invite_token
    or old.invite_accepted is distinct from new.invite_accepted
  ) then
    raise exception 'Missing permission: update tenant system fields.';
  end if;

  return new;
end;
$$;

drop trigger if exists properties_enforce_update_permissions on public.properties;
create trigger properties_enforce_update_permissions
before update on public.properties
for each row execute function public.enforce_property_update_permissions();

drop trigger if exists units_enforce_update_permissions on public.units;
create trigger units_enforce_update_permissions
before update on public.units
for each row execute function public.enforce_unit_update_permissions();

drop trigger if exists leases_enforce_update_permissions on public.leases;
create trigger leases_enforce_update_permissions
before update on public.leases
for each row execute function public.enforce_lease_update_permissions();

drop trigger if exists tenants_enforce_update_permissions on public.tenants;
create trigger tenants_enforce_update_permissions
before update on public.tenants
for each row execute function public.enforce_tenant_update_permissions();

create or replace function public.management_can_access_property(p_property_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = public.current_management_company_id()
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
      and (mlp.all_properties or p_property_id = any(mlp.property_ids))
  )
$$;

create or replace function public.management_can_access_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    where u.id = p_unit_id
      and public.management_can_access_property(u.property_id)
  )
$$;

create or replace function public.management_can_access_lease(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and public.management_can_access_unit(l.unit_id)
  )
$$;

create or replace function public.management_can_access_tenant(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.tenants t
    join public.management_landlord_permissions mlp on mlp.landlord_id = t.landlord_id
    where t.id = p_tenant_id
      and mlp.management_company_id = public.current_management_company_id()
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
  )
  or exists (
    select 1
    from public.leases l
    where l.tenant_id = p_tenant_id
      and public.management_can_access_unit(l.unit_id)
  )
$$;

create or replace function public.uuid_array_from_jsonb(p_json jsonb)
returns uuid[]
language sql
immutable
as $$
  select coalesce(array_agg(value::uuid order by value), '{}'::uuid[])
  from jsonb_array_elements_text(coalesce(p_json, '[]'::jsonb)) as value
$$;

create or replace function public.sorted_uuid_array(p_values uuid[])
returns uuid[]
language sql
immutable
as $$
  select coalesce(array_agg(value order by value), '{}'::uuid[])
  from unnest(coalesce(p_values, '{}'::uuid[])) as value
$$;

create or replace function public.staff_permission_insert_allowed(
  p_landlord_id uuid,
  p_all_properties boolean,
  p_property_ids uuid[],
  p_can_view_tenants boolean,
  p_can_manage_maintenance boolean,
  p_can_view_payments boolean,
  p_can_verify_payments boolean,
  p_can_manage_leases boolean
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and it.role = 'staff'
      and it.landlord_id = p_landlord_id
      and it.used = false
      and it.expires_at > now()
      and coalesce((it.metadata ->> 'all_properties')::boolean, false) = p_all_properties
      and public.uuid_array_from_jsonb(it.metadata -> 'property_ids') = public.sorted_uuid_array(p_property_ids)
      and coalesce((it.metadata ->> 'can_view_tenants')::boolean, false) = p_can_view_tenants
      and coalesce((it.metadata ->> 'can_manage_maintenance')::boolean, false) = p_can_manage_maintenance
      and coalesce((it.metadata ->> 'can_view_payments')::boolean, false) = p_can_view_payments
      and coalesce((it.metadata ->> 'can_verify_payments')::boolean, false) = p_can_verify_payments
      and coalesce((it.metadata ->> 'can_manage_leases')::boolean, false) = p_can_manage_leases
  )
$$;

create or replace function public.management_staff_permission_insert_allowed(
  p_management_company_id uuid,
  p_landlord_id uuid,
  p_all_properties boolean,
  p_property_ids uuid[],
  p_can_view_tenants boolean,
  p_can_manage_maintenance boolean,
  p_can_view_payments boolean,
  p_can_verify_payments boolean,
  p_can_manage_leases boolean
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and it.role = 'management_staff'
      and (
        it.landlord_id = p_landlord_id
        or (p_landlord_id is null and it.landlord_id is null)
      )
      and it.used = false
      and it.expires_at > now()
      and it.metadata ->> 'management_company_id' = p_management_company_id::text
      and coalesce((it.metadata ->> 'all_properties')::boolean, false) = p_all_properties
      and public.uuid_array_from_jsonb(it.metadata -> 'property_ids') = public.sorted_uuid_array(p_property_ids)
      and coalesce((it.metadata ->> 'can_view_tenants')::boolean, false) = p_can_view_tenants
      and coalesce((it.metadata ->> 'can_manage_maintenance')::boolean, false) = p_can_manage_maintenance
      and coalesce((it.metadata ->> 'can_view_payments')::boolean, false) = p_can_view_payments
      and coalesce((it.metadata ->> 'can_verify_payments')::boolean, false) = p_can_verify_payments
      and coalesce((it.metadata ->> 'can_manage_leases')::boolean, false) = p_can_manage_leases
  )
$$;

create or replace function public.tenant_link_allowed(
  p_tenant_id uuid,
  p_landlord_id uuid,
  p_email text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.invite_tokens it
    where lower(it.email) = lower(p_email)
      and lower(it.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and it.role = 'tenant'
      and it.landlord_id = p_landlord_id
      and it.used = false
      and it.expires_at > now()
      and (
        it.metadata ->> 'tenant_id' = p_tenant_id::text
        or (it.metadata ? 'tenant_id') = false
      )
  )
$$;

create or replace function public.create_super_admin(email text, password text)
returns uuid
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  new_user_id uuid := gen_random_uuid();
  normalized_email text := lower(trim(email));
begin
  if normalized_email = '' or password = '' then
    raise exception 'Email and password are required.';
  end if;

  if exists (select 1 from auth.users u where lower(u.email) = normalized_email) then
    raise exception 'A user with email % already exists.', normalized_email;
  end if;

  insert into auth.users (
    instance_id,
    id,
    aud,
    role,
    email,
    encrypted_password,
    email_confirmed_at,
    raw_app_meta_data,
    raw_user_meta_data,
    created_at,
    updated_at,
    confirmation_token,
    email_change,
    email_change_token_new,
    recovery_token
  )
  values (
    '00000000-0000-0000-0000-000000000000',
    new_user_id,
    'authenticated',
    'authenticated',
    normalized_email,
    crypt(password, gen_salt('bf')),
    now(),
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    now(),
    now(),
    '',
    '',
    '',
    ''
  );

  insert into auth.identities (
    id,
    user_id,
    provider_id,
    identity_data,
    provider,
    last_sign_in_at,
    created_at,
    updated_at
  )
  values (
    gen_random_uuid(),
    new_user_id,
    new_user_id::text,
    jsonb_build_object(
      'sub', new_user_id::text,
      'email', normalized_email,
      'email_verified', true,
      'phone_verified', false
    ),
    'email',
    now(),
    now(),
    now()
  );

  insert into public.profiles (id, landlord_id, full_name, phone, email, role)
  values (new_user_id, null, 'Mushavo Homes Super Admin', null, normalized_email, 'super_admin');

  return new_user_id;
end;
$$;

drop function if exists public.validate_invite_token(text);

create or replace function public.validate_invite_token(p_token text)
returns table (
  id uuid,
  token text,
  email text,
  role public.user_role,
  landlord_id uuid,
  metadata jsonb,
  used boolean,
  expires_at timestamptz,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  return query
  select it.id, it.token, it.email, it.role, it.landlord_id, it.metadata, it.used, it.expires_at, it.created_at
  from public.invite_tokens it
  where it.token = p_token
    and it.used = false
    and it.expires_at > now();

  if not found then
    if not exists (select 1 from public.invite_tokens it where it.token = p_token) then
      raise exception 'Invite token not found.';
    elsif exists (select 1 from public.invite_tokens it where it.token = p_token and it.used = true) then
      raise exception 'Invite token has already been used.';
    else
      raise exception 'Invite token has expired.';
    end if;
  end if;
end;
$$;

create or replace function public.register_staff_with_landlord_code(
  p_full_name text,
  p_phone text,
  p_landlord_code text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  staff_id uuid := auth.uid();
  staff_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  landlord_record public.profiles%rowtype;
  existing_profile public.profiles%rowtype;
  request_id uuid;
begin
  if staff_id is null or staff_email = '' then
    raise exception 'You must be signed in to register as staff.';
  end if;

  select *
  into landlord_record
  from public.profiles
  where landlord_code = trim(p_landlord_code)
    and role = 'landlord'
    and archived_at is null;

  if not found then
    raise exception 'Landlord code not found.';
  end if;

  select *
  into existing_profile
  from public.profiles
  where id = staff_id;

  if found and existing_profile.role <> 'staff' then
    raise exception 'This login is already used by another Mushavo Homes account type.';
  end if;

  if not found then
    raise exception 'Freelancer staff accounts must be created by admin invite before requesting landlord access.';
  end if;

  if existing_profile.staff_type <> 'freelancer' then
    raise exception 'This staff account can only work for its original landlord.';
  end if;

  if (
    select count(*)
    from public.staff_permissions sp
    where sp.staff_profile_id = staff_id
      and sp.status = 'approved'
  ) >= coalesce((select p.staff_max_landlords from public.profiles p where p.id = staff_id), 2) then
    raise exception 'You have reached your landlord limit. Contact support to add more.';
  end if;

  if exists (
    select 1 from public.staff_permissions sp
    where sp.staff_profile_id = staff_id
      and sp.landlord_id = landlord_record.id
      and sp.status = 'approved'
  ) then
    raise exception 'You already have access to this landlord.';
  end if;

  insert into public.staff_landlord_requests (
    staff_profile_id,
    landlord_id,
    landlord_code,
    status
  )
  values (
    staff_id,
    landlord_record.id,
    trim(p_landlord_code),
    'pending'
  )
  on conflict (staff_profile_id, landlord_id, status)
  do update set requested_at = now()
  returning id into request_id;

  return request_id;
end;
$$;

drop function if exists public.register_free_landlord(text, text);
drop function if exists public.register_free_landlord(text, text, uuid);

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

  user_email := lower(coalesce(auth.jwt() ->> 'email', ''));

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

drop function if exists public.search_landlord_by_email(text);

create or replace function public.search_landlord_by_email(p_email text)
returns table (
  landlord_id uuid,
  full_name text,
  email text,
  phone text,
  account_found boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  requester public.profiles%rowtype;
begin
  select *
  into requester
  from public.profiles
  where id = auth.uid()
    and archived_at is null;

  if not found or not (
    requester.role = 'management_leader'
    or (requester.role = 'staff' and requester.staff_type = 'freelancer')
  ) then
    raise exception 'Only IPMs and PMC leaders can search landlord accounts.';
  end if;

  return query
  select p.id, p.full_name, p.email, p.phone, true
  from public.profiles p
  where p.role = 'landlord'
    and p.archived_at is null
    and lower(p.email) = lower(trim(p_email))
  limit 1;

  if not found then
    return query select null::uuid, null::text, lower(trim(p_email)), null::text, false;
  end if;
end;
$$;

drop function if exists public.search_tenant_by_email(text);

create or replace function public.search_tenant_by_email(p_email text)
returns table (
  tenant_profile_id uuid,
  full_name text,
  email text,
  phone text,
  account_found boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  requester public.profiles%rowtype;
  normalized_email text := lower(trim(coalesce(p_email, '')));
  tenant_found boolean := false;
begin
  select *
  into requester
  from public.profiles
  where id = auth.uid()
    and archived_at is null;

  if not found then
    raise exception 'Profile not found.';
  end if;

  if normalized_email = '' then
    raise exception 'Tenant email is required.';
  end if;

  if not (
    requester.role = 'landlord'
    or (
      requester.role = 'staff'
      and public.current_landlord_id() is not null
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      requester.role in ('management_leader', 'management_staff')
      and public.current_landlord_id() is not null
      and (
        public.management_permission_flag('can_add_tenants')
        or public.management_permission_flag('can_create_leases')
        or public.management_permission_flag('can_manage_leases')
      )
    )
  ) then
    raise exception 'You do not have permission to search tenant accounts.';
  end if;

  select exists (
    select 1
    from public.profiles p
    where p.role = 'tenant'
      and p.archived_at is null
      and lower(p.email) = normalized_email
  )
  into tenant_found;

  if tenant_found then
    return query
    select p.id, p.full_name, p.email, p.phone, true
    from public.profiles p
    where p.role = 'tenant'
      and p.archived_at is null
      and lower(p.email) = normalized_email
    limit 1;
  else
    return query select null::uuid, null::text, normalized_email, null::text, false;
  end if;
end;
$$;

drop function if exists public.validate_landlord_code(text);

create or replace function public.validate_landlord_code(p_landlord_code text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles p
    where p.role = 'landlord'
      and p.archived_at is null
      and p.landlord_code = trim(p_landlord_code)
  )
$$;

drop function if exists public.request_staff_landlord_access(text);

create or replace function public.request_staff_landlord_access(p_landlord_code text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'staff' then
    raise exception 'Only staff accounts can request landlord access.';
  end if;

  return public.register_staff_with_landlord_code(profile_record.full_name, profile_record.phone, p_landlord_code);
end;
$$;

drop function if exists public.request_staff_landlord_access_by_email(text);

create or replace function public.request_staff_landlord_access_by_email(p_landlord_email text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
  landlord_record public.profiles%rowtype;
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'staff' or profile_record.staff_type <> 'freelancer' then
    raise exception 'Only IPM accounts can request landlord access by email.';
  end if;

  select *
  into landlord_record
  from public.profiles
  where role = 'landlord'
    and archived_at is null
    and lower(email) = lower(trim(p_landlord_email));

  if not found then
    raise exception 'Landlord account not found.';
  end if;

  return public.register_staff_with_landlord_code(profile_record.full_name, profile_record.phone, landlord_record.landlord_code);
end;
$$;

drop function if exists public.invite_landlord_from_ipm(text);

create or replace function public.invite_landlord_from_ipm(p_landlord_email text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
  new_token text := public.generate_invite_token(32);
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'staff' or profile_record.staff_type <> 'freelancer' then
    raise exception 'Only IPMs can invite landlords.';
  end if;

  if trim(coalesce(p_landlord_email, '')) = '' then
    raise exception 'Landlord email is required.';
  end if;

  if exists (
    select 1 from public.profiles p
    where lower(p.email) = lower(trim(p_landlord_email))
      and p.archived_at is null
  ) then
    raise exception 'This landlord is already on Mushavo Homes. Send an access request instead.';
  end if;

  insert into public.invite_tokens (token, email, role, expires_at, metadata, country_id)
  values (
    new_token,
    lower(trim(p_landlord_email)),
    'landlord',
    now() + interval '14 days',
    jsonb_build_object(
      'source', 'ipm_landlord_invite',
      'requested_by_type', 'ipm',
      'staff_profile_id', auth.uid(),
      'subscription_plan', 'free',
      'subscription_status', 'active',
      'subscription_expires_at', '2099-12-31 23:59:59+00',
      'property_limit', 1,
      'unit_limit', 1,
      'personal_staff_limit', 0,
      'partner_connection_limit', 1
    ),
    profile_record.country_id
  );

  return new_token;
end;
$$;

create or replace function public.approve_staff_landlord_request(p_request_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  request_record public.staff_landlord_requests%rowtype;
  staff_record public.profiles%rowtype;
  permission_id uuid;
begin
  select *
  into request_record
  from public.staff_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Staff request not found.';
  end if;

  if request_record.landlord_id <> auth.uid() then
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

  insert into public.staff_permissions (
    landlord_id,
    staff_profile_id,
    all_properties,
    property_ids,
    status,
    accepted_at
  )
  values (
    request_record.landlord_id,
    request_record.staff_profile_id,
    true,
    '{}'::uuid[],
    'approved',
    now()
  )
  on conflict (landlord_id, staff_profile_id)
  do update set status = 'approved', accepted_at = now()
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

create or replace function public.approve_staff_landlord_request_with_permissions(
  p_request_id uuid,
  p_permissions jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public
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

  if request_record.landlord_id <> auth.uid() then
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

create or replace function public.reject_staff_landlord_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.staff_landlord_requests
  set status = 'rejected',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id
    and landlord_id = auth.uid()
    and status = 'pending';

  if not found then
    raise exception 'Pending staff request not found for this landlord.';
  end if;
end;
$$;

create or replace function public.switch_staff_landlord(p_landlord_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (
    select 1
    from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = p_landlord_id
      and sp.status = 'approved'
  ) then
    raise exception 'You do not have approved access to this landlord.';
  end if;

  update public.profiles
  set landlord_id = p_landlord_id
  where id = auth.uid()
    and role = 'staff';
end;
$$;

drop function if exists public.request_management_landlord_access(text);

create or replace function public.request_management_landlord_access(p_landlord_code text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
  company_record public.management_companies%rowtype;
  landlord_record public.profiles%rowtype;
  request_id uuid;
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'management_leader' then
    raise exception 'Only management leaders can request landlord access.';
  end if;

  select *
  into company_record
  from public.management_companies
  where leader_profile_id = auth.uid()
    and archived_at is null;

  if not found then
    raise exception 'Management company record not found.';
  end if;

  if company_record.access_suspended_at is not null or company_record.subscription_status = 'suspended' then
    raise exception 'This management company account is suspended.';
  end if;

  if company_record.subscription_expires_at is not null and company_record.subscription_expires_at < current_date then
    raise exception 'This management company subscription has expired.';
  end if;

  select *
  into landlord_record
  from public.profiles
  where role = 'landlord'
    and archived_at is null
    and landlord_code = trim(p_landlord_code);

  if not found then
    raise exception 'Landlord code not found.';
  end if;

  if (
    select count(*)
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = company_record.id
      and mlp.status = 'approved'
  ) >= company_record.max_landlords then
    raise exception 'This management company has reached its landlord limit.';
  end if;

  if exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = company_record.id
      and mlp.landlord_id = landlord_record.id
      and mlp.status = 'approved'
  ) then
    raise exception 'This management company already has access to this landlord.';
  end if;

  update public.management_landlord_requests
  set
    leader_profile_id = auth.uid(),
    landlord_code = trim(p_landlord_code),
    requested_at = now(),
    reviewed_at = null,
    reviewed_by = null,
    notes = null
  where management_company_id = company_record.id
    and landlord_id = landlord_record.id
    and status = 'pending'
  returning id into request_id;

  if request_id is null then
    insert into public.management_landlord_requests (
      management_company_id,
      leader_profile_id,
      landlord_id,
      landlord_code,
      status
    )
    values (
      company_record.id,
      auth.uid(),
      landlord_record.id,
      trim(p_landlord_code),
      'pending'
    )
    returning id into request_id;
  end if;

  return request_id;
end;
$$;

drop function if exists public.request_management_landlord_access_by_email(text);

create or replace function public.request_management_landlord_access_by_email(p_landlord_email text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  landlord_record public.profiles%rowtype;
begin
  select *
  into landlord_record
  from public.profiles
  where role = 'landlord'
    and archived_at is null
    and lower(email) = lower(trim(p_landlord_email));

  if not found then
    raise exception 'Landlord account not found.';
  end if;

  return public.request_management_landlord_access(landlord_record.landlord_code);
end;
$$;

drop function if exists public.invite_landlord_from_management(text);

create or replace function public.invite_landlord_from_management(p_landlord_email text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
  company_record public.management_companies%rowtype;
  new_token text := public.generate_invite_token(32);
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'management_leader' then
    raise exception 'Only PMC leaders can invite landlords.';
  end if;

  select *
  into company_record
  from public.management_companies
  where leader_profile_id = auth.uid()
    and archived_at is null;

  if not found then
    raise exception 'PMC account not found.';
  end if;

  if trim(coalesce(p_landlord_email, '')) = '' then
    raise exception 'Landlord email is required.';
  end if;

  if exists (
    select 1 from public.profiles p
    where lower(p.email) = lower(trim(p_landlord_email))
      and p.archived_at is null
  ) then
    raise exception 'This landlord is already on Mushavo Homes. Send an access request instead.';
  end if;

  insert into public.invite_tokens (token, email, role, expires_at, metadata, country_id)
  values (
    new_token,
    lower(trim(p_landlord_email)),
    'landlord',
    now() + interval '14 days',
    jsonb_build_object(
      'source', 'pmc_landlord_invite',
      'requested_by_type', 'management',
      'management_company_id', company_record.id,
      'leader_profile_id', auth.uid(),
      'subscription_plan', 'free',
      'subscription_status', 'active',
      'subscription_expires_at', '2099-12-31 23:59:59+00',
      'property_limit', 1,
      'unit_limit', 1,
      'personal_staff_limit', 0,
      'partner_connection_limit', 1
    ),
    company_record.country_id
  );

  return new_token;
end;
$$;

create or replace function public.approve_management_landlord_request(p_request_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  request_record public.management_landlord_requests%rowtype;
  company_record public.management_companies%rowtype;
  permission_id uuid;
begin
  select *
  into request_record
  from public.management_landlord_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'Management request not found.';
  end if;

  if request_record.landlord_id <> auth.uid() then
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
  ) >= company_record.max_landlords then
    raise exception 'This management company has reached its landlord limit.';
  end if;

  insert into public.management_landlord_permissions (
    management_company_id,
    leader_profile_id,
    landlord_id,
    all_properties,
    property_ids,
    can_view_properties,
    can_view_units,
    can_archive_units,
    can_view_tenants,
    can_view_leases,
    can_manage_maintenance,
    can_create_maintenance,
    can_assign_maintenance,
    can_add_resolution_notes,
    can_view_payments,
    can_view_payment_proofs,
    can_manage_staff,
    status,
    accepted_at
  )
  values (
    request_record.management_company_id,
    request_record.leader_profile_id,
    request_record.landlord_id,
    true,
    '{}'::uuid[],
    true,
    false,
    false,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    'approved',
    now()
  )
  on conflict (management_company_id, landlord_id)
  do update set status = 'approved', accepted_at = now()
  returning id into permission_id;

  update public.management_landlord_requests
  set status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id;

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
set search_path = public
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

  if request_record.landlord_id <> auth.uid() then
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

create or replace function public.unassign_management_landlord_permission(p_permission_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.management_landlord_permissions
  set status = 'suspended'
  where id = p_permission_id
    and landlord_id = auth.uid()
    and status = 'approved';

  if not found then
    raise exception 'Approved management company assignment not found for this landlord.';
  end if;
end;
$$;

create or replace function public.drop_partner_landlord(p_partner_type text, p_permission_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_partner_type = 'pmc' then
    update public.management_landlord_permissions mlp
    set status = 'suspended'
    where mlp.id = p_permission_id
      and mlp.status = 'approved'
      and exists (
        select 1 from public.management_companies mc
        where mc.id = mlp.management_company_id
          and mc.leader_profile_id = auth.uid()
      );
  elsif p_partner_type = 'ipm' then
    update public.staff_permissions sp
    set status = 'suspended'
    where sp.id = p_permission_id
      and sp.status = 'approved'
      and sp.staff_profile_id = auth.uid();
  else
    raise exception 'Unknown partner type.';
  end if;

  if not found then
    raise exception 'Approved landlord assignment was not found for this account.';
  end if;
end;
$$;

drop function if exists public.update_partner_landlord_contract(text, uuid, date);

create or replace function public.update_partner_landlord_contract(
  p_partner_type text,
  p_permission_id uuid,
  p_contract_start_date date,
  p_contract_end_date date
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_partner_type = 'pmc' then
    update public.management_landlord_permissions mlp
    set contract_start_date = p_contract_start_date,
        contract_end_date = p_contract_end_date
    where mlp.id = p_permission_id
      and mlp.status = 'approved'
      and exists (
        select 1 from public.management_companies mc
        where mc.id = mlp.management_company_id
          and mc.leader_profile_id = auth.uid()
      );
  elsif p_partner_type = 'ipm' then
    update public.staff_permissions sp
    set contract_start_date = p_contract_start_date,
        contract_end_date = p_contract_end_date
    where sp.id = p_permission_id
      and sp.status = 'approved'
      and sp.staff_profile_id = auth.uid();
  else
    raise exception 'Unknown partner type.';
  end if;

  if not found then
    raise exception 'Approved landlord assignment was not found for this account.';
  end if;
end;
$$;

create or replace function public.reject_management_landlord_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.management_landlord_requests
  set status = 'rejected',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where id = p_request_id
    and landlord_id = auth.uid()
    and status = 'pending';

  if not found then
    raise exception 'Pending management request not found for this landlord.';
  end if;
end;
$$;

create or replace function public.regenerate_landlord_code()
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  next_code text;
  attempts integer := 0;
begin
  if not public.is_landlord() then
    raise exception 'Only landlords can regenerate their code.';
  end if;

  loop
    next_code := public.generate_six_digit_code();
    exit when not exists (select 1 from public.profiles p where p.landlord_code = next_code);
    attempts := attempts + 1;
    if attempts > 25 then
      raise exception 'Could not generate a unique landlord code.';
    end if;
  end loop;

  update public.profiles
  set landlord_code = next_code
  where id = auth.uid()
    and role = 'landlord';

  return next_code;
end;
$$;

create or replace function public.handle_landlord_subscription_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  requester_type text;
  staff_request_id uuid;
begin
  if new.role <> 'landlord' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where lower(it.email) = lower(new.email)
    and it.role = 'landlord'
  order by it.created_at desc
  limit 1;

  if matching_invite.id is not null then
    update public.profiles p
    set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
    where p.id = new.id
      and p.country_id is null;

    if exists (select 1 from public.landlord_subscriptions ls where ls.invite_token_id = matching_invite.id) then
      update public.landlord_subscriptions ls
      set landlord_id = new.id,
          country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          updated_at = now()
      where ls.invite_token_id = matching_invite.id
        and ls.landlord_id is null;
    else
      update public.landlord_subscriptions ls
      set country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          invite_token_id = coalesce(ls.invite_token_id, matching_invite.id),
          updated_at = now()
      where ls.landlord_id = new.id;

      if not found then
        insert into public.landlord_subscriptions (
          landlord_id,
          country_id,
          subscription_plan,
          property_limit,
          unit_limit,
          personal_staff_limit,
          partner_connection_limit,
          status,
          expires_at,
          invite_token_id,
          notes
        )
        values (
          new.id,
          coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), 'free'),
          coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, 0),
          coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, 'active'),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, '2099-12-31 23:59:59+00'),
          matching_invite.id,
          'Free landlord plan created from partner invitation.'
        );
      end if;
    end if;

    requester_type := matching_invite.metadata ->> 'requested_by_type';

    if requester_type = 'ipm' and nullif(matching_invite.metadata ->> 'staff_profile_id', '') is not null then
      update public.staff_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code
      where staff_profile_id = (matching_invite.metadata ->> 'staff_profile_id')::uuid
        and landlord_id = new.id
        and status = 'pending'
      returning id into staff_request_id;

      if staff_request_id is null then
        insert into public.staff_landlord_requests (staff_profile_id, landlord_id, landlord_code, status)
        values ((matching_invite.metadata ->> 'staff_profile_id')::uuid, new.id, new.landlord_code, 'pending')
        returning id into staff_request_id;
      end if;
    elsif requester_type = 'management' and nullif(matching_invite.metadata ->> 'management_company_id', '') is not null then
      update public.management_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code,
          reviewed_at = null,
          reviewed_by = null
      where management_company_id = (matching_invite.metadata ->> 'management_company_id')::uuid
        and landlord_id = new.id
        and status = 'pending';

      if not found then
        insert into public.management_landlord_requests (
          management_company_id,
          leader_profile_id,
          landlord_id,
          landlord_code,
          status
        )
        values (
          (matching_invite.metadata ->> 'management_company_id')::uuid,
          (matching_invite.metadata ->> 'leader_profile_id')::uuid,
          new.id,
          new.landlord_code,
          'pending'
        );
      end if;
    end if;

    update public.invite_tokens
    set used = true
    where id = matching_invite.id;
  end if;

  return new;
end;
$$;

drop trigger if exists profiles_link_landlord_subscription on public.profiles;
create trigger profiles_link_landlord_subscription
after insert on public.profiles
for each row execute function public.handle_landlord_subscription_link();

create or replace function public.handle_admin_staff_country_assignments()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  country_text text;
  country_uuid uuid;
begin
  if new.role <> 'admin_staff' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where lower(it.email) = lower(new.email)
    and it.role = 'admin_staff'
  order by it.created_at desc
  limit 1;

  if new.country_id is not null then
    insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
    values (new.id, new.country_id)
    on conflict do nothing;
  end if;

  if matching_invite.id is not null and jsonb_typeof(matching_invite.metadata -> 'country_ids') = 'array' then
    for country_text in
      select jsonb_array_elements_text(matching_invite.metadata -> 'country_ids')
    loop
      begin
        country_uuid := nullif(country_text, '')::uuid;
        insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
        values (new.id, country_uuid)
        on conflict do nothing;
      exception when invalid_text_representation then
        country_uuid := null;
      end;
    end loop;
  end if;

  return new;
end;
$$;

drop trigger if exists profiles_link_admin_staff_countries on public.profiles;
create trigger profiles_link_admin_staff_countries
after insert on public.profiles
for each row execute function public.handle_admin_staff_country_assignments();

create or replace function public.handle_management_company_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
begin
  if new.role <> 'management_leader' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where lower(it.email) = lower(new.email)
    and it.role = 'management_leader'
  order by it.created_at desc
  limit 1;

  insert into public.management_companies (
    leader_profile_id,
    country_id,
    company_name,
    phone,
    max_landlords,
    max_properties,
    max_staff,
    subscription_status,
    subscription_expires_at,
    notes
  )
  values (
    new.id,
    coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
    coalesce(nullif(matching_invite.metadata ->> 'company_name', ''), new.full_name),
    coalesce(new.phone, matching_invite.metadata ->> 'phone'),
    coalesce((matching_invite.metadata ->> 'max_landlords')::integer, 2),
    coalesce((matching_invite.metadata ->> 'max_properties')::integer, 10),
    coalesce((matching_invite.metadata ->> 'max_staff')::integer, 3),
    coalesce(nullif(matching_invite.metadata ->> 'subscription_status', ''), 'trial'),
    nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::date,
    coalesce(matching_invite.metadata ->> 'notes', '')
  )
  on conflict (leader_profile_id)
  do update set
    country_id = coalesce(excluded.country_id, public.management_companies.country_id),
    company_name = excluded.company_name,
    phone = excluded.phone,
    max_landlords = excluded.max_landlords,
    max_properties = excluded.max_properties,
    max_staff = excluded.max_staff,
    subscription_status = excluded.subscription_status,
    subscription_expires_at = excluded.subscription_expires_at,
    notes = excluded.notes;

  update public.profiles p
  set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
  where p.id = new.id
    and p.country_id is null;

  return new;
end;
$$;

drop trigger if exists profiles_link_management_company on public.profiles;
create trigger profiles_link_management_company
after insert on public.profiles
for each row execute function public.handle_management_company_link();

create or replace function public.handle_unit_status_from_lease()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    if new.status = 'active' then
      update public.units set status = 'occupied' where id = new.unit_id;
    end if;
    return new;
  end if;

  if tg_op = 'UPDATE' then
    if new.status = 'active' then
      update public.units set status = 'occupied' where id = new.unit_id;
    end if;

    if old.status = 'active' and (new.status in ('terminated', 'expired') or new.unit_id <> old.unit_id) then
      update public.units u
      set status = 'vacant'
      where u.id = old.unit_id
        and not exists (
          select 1 from public.leases l
          where l.unit_id = old.unit_id
            and l.status = 'active'
            and l.id <> new.id
        );
    end if;

    return new;
  end if;

  if tg_op = 'DELETE' then
    if old.status = 'active' then
      update public.units u
      set status = 'vacant'
      where u.id = old.unit_id
        and not exists (
          select 1 from public.leases l
          where l.unit_id = old.unit_id
            and l.status = 'active'
            and l.id <> old.id
        );
    end if;

    return old;
  end if;

  return new;
end;
$$;

drop trigger if exists leases_update_unit_status on public.leases;
create trigger leases_update_unit_status
after insert or update of status, unit_id on public.leases
for each row execute function public.handle_unit_status_from_lease();

drop trigger if exists leases_delete_update_unit_status on public.leases;
create trigger leases_delete_update_unit_status
after delete on public.leases
for each row execute function public.handle_unit_status_from_lease();

create or replace function public.generate_receipt_number()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_receipt_year integer := extract(year from coalesce(new.payment_date, current_date))::integer;
  next_number integer;
begin
  if new.receipt_number is not null then
    return new;
  end if;

  insert into public.receipt_counters (receipt_year, last_number)
  values (v_receipt_year, 1)
  on conflict (receipt_year)
  do update set last_number = public.receipt_counters.last_number + 1
  returning last_number into next_number;

  new.receipt_number := 'RR-' || v_receipt_year::text || '-' || lpad(next_number::text, 4, '0');
  return new;
end;
$$;

drop trigger if exists payments_generate_receipt_number on public.payments;
create trigger payments_generate_receipt_number
before insert on public.payments
for each row execute function public.generate_receipt_number();

create or replace function public.current_user_can_access_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments') or public.staff_permission_flag('can_view_finance'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_view_payments') or public.management_permission_flag('can_verify_payments') or public.management_permission_flag('can_view_finance'))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.current_user_can_manage_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_log_payments') or public.staff_permission_flag('can_verify_payments'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_log_payments') or public.management_permission_flag('can_verify_payments'))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

-- Read-only ended-lease rent report. Never generate charges from this report.
drop function if exists public.get_ended_lease_rent();
create or replace function public.get_ended_lease_rent()
returns table (
  lease_id uuid, tenant_id uuid, tenant_name text, property_name text, unit_number text,
  period_start date, charged numeric, verified_paid numeric, submitted numeric,
  amount_pending numeric, review_reason text
)
language sql stable security invoker set search_path = ''
as $$
  with ended as (
    select l.id, l.tenant_id, l.landlord_id, l.start_date, l.end_date, l.status,
           t.full_name as tenant_name, p.name as property_name, u.unit_number::text as unit_number
    from public.leases l
    left join public.tenants t on t.id=l.tenant_id
    left join public.units u on u.id=l.unit_id
    left join public.properties p on p.id=u.property_id
    where l.status in ('expired','terminated') and public.current_user_can_access_lease_finance(l.id)
  ), charges as (
    select c.* from public.lease_charges c join ended e on e.id=c.lease_id
    where c.charge_type='rent' and c.voided_at is null and c.charge_status <> 'void'
  ), paid as (
    select p.* from public.payments p join ended e on e.id=p.lease_id
    where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
  ), allocations as (
    select a.charge_id,a.payment_id,a.amount,c.lease_id as charge_lease,p.lease_id as payment_lease
    from public.payment_allocations a
    left join charges c on c.id=a.charge_id
    left join paid p on p.id=a.payment_id
    where c.id is not null or p.id is not null
  ), allocated_payment as (
    select payment_id,sum(amount) as total from allocations group by payment_id
  ), allocated_charge as (
    select charge_id,sum(amount) as total from allocations group by charge_id
  ), unallocated as (
    select p.*,p.amount_paid-coalesce(a.total,0) as remainder
    from paid p left join allocated_payment a on a.payment_id=p.id
  ), balances as (
    select c.*, coalesce(a.total,0) as allocated,
      coalesce(a.total,0) + coalesce((
        select sum(u.remainder) from unallocated u where u.lease_id=c.lease_id
          and u.remainder>0 and date_trunc('month',u.rent_period_start)=date_trunc('month',c.period_start)
      ),0) as credited
    from charges c left join allocated_charge a on a.charge_id=c.id
  ), checked as (
    select e.*,case
      when e.status='terminated' then 'Actual termination date not recorded.'
      when e.end_date>current_date then 'Lease end date is in the future.'
      when exists(select 1 from allocations a where (a.charge_lease=e.id or a.payment_lease=e.id)
        and a.charge_lease is distinct from a.payment_lease) then 'Payment allocation does not match a visible rent charge and payment.'
      when exists(select 1 from unallocated u where u.lease_id=e.id and (u.remainder<0 or
        (u.remainder>0 and (u.rent_period_start is null or date_trunc('month',u.rent_period_start) <>
          date_trunc('month',coalesce(u.rent_period_end,u.rent_period_start)) or not exists(
          select 1 from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=date_trunc('month',u.rent_period_start))))))
        then 'Verified rent needs a matching period or allocation.'
      when exists(select 1 from balances c where c.lease_id=e.id and
        (c.tenant_id<>e.tenant_id or c.landlord_id<>e.landlord_id or c.period_start is null or
         c.period_start not between e.start_date and e.end_date or c.amount_paid<>c.allocated or c.credited>c.amount))
        then 'Recorded rent charges and payments do not reconcile.'
      when exists(select 1 from generate_series(date_trunc('month',e.start_date),date_trunc('month',e.end_date),interval '1 month') m
        where (select count(*) from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=m)<>1)
        then 'Missing or ambiguous recorded rent period.'
    end as reason from ended e
  )
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,
    null::date,null::numeric,null::numeric,null::numeric,null::numeric,e.reason
    from checked e where e.reason is not null
  union all
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,c.period_start,c.amount,c.credited,
    coalesce((select sum(s.amount_claimed) from public.payment_submissions s where s.lease_id=e.id
      and s.tenant_id=e.tenant_id and s.payment_purpose='rent' and s.status='pending'
      and date_trunc('month',s.rent_period_start)=date_trunc('month',c.period_start)),0),
    c.amount-c.credited,null::text
    from checked e join balances c on c.lease_id=e.id where e.reason is null and c.amount>c.credited
$$;
revoke all on function public.get_ended_lease_rent() from public, anon;
grant execute on function public.get_ended_lease_rent() to authenticated;

create or replace function public.recalculate_charge_paid(p_charge_id uuid)
returns public.lease_charges
language plpgsql
security definer
set search_path = public
as $$
declare
  total_paid numeric(12,2);
  updated_charge public.lease_charges;
begin
  select coalesce(sum(pa.amount), 0)
  into total_paid
  from public.payment_allocations pa
  where pa.charge_id = p_charge_id;

  update public.lease_charges lc
  set
    amount_paid = least(total_paid, lc.amount),
    charge_status = case
      when lc.voided_at is not null then 'void'
      when least(total_paid, lc.amount) <= 0 then 'open'
      when least(total_paid, lc.amount) >= lc.amount then 'paid'
      else 'partially_paid'
    end,
    updated_at = now()
  where lc.id = p_charge_id
  returning * into updated_charge;

  return updated_charge;
end;
$$;

create or replace function public.ensure_rent_charges_for_lease(
  p_lease_id uuid,
  p_through_date date default current_date
)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_row public.leases;
  month_start date;
  target_month date;
  inserted_count integer := 0;
begin
  select * into lease_row
  from public.leases
  where id = p_lease_id;

  if lease_row.id is null then
    raise exception 'Lease was not found.';
  end if;

  if not public.current_user_can_manage_lease_finance(p_lease_id) then
    raise exception 'You do not have permission to prepare rent charges for this lease.';
  end if;

  month_start := date_trunc('month', lease_row.start_date)::date;
  target_month := date_trunc('month', least(lease_row.end_date, coalesce(p_through_date, current_date)))::date;

  if target_month < month_start then
    return 0;
  end if;

  insert into public.lease_charges (
    lease_id,
    landlord_id,
    tenant_id,
    charge_type,
    charge_status,
    due_date,
    period_start,
    period_end,
    description,
    amount,
    created_by
  )
  select
    lease_row.id,
    lease_row.landlord_id,
    lease_row.tenant_id,
    'rent',
    'open',
    greatest(gs.month_date::date, lease_row.start_date),
    greatest(gs.month_date::date, lease_row.start_date),
    least((gs.month_date + interval '1 month - 1 day')::date, lease_row.end_date),
    to_char(gs.month_date, 'Mon YYYY') || ' rent',
    lease_row.monthly_rent,
    auth.uid()
  from generate_series(month_start, target_month, interval '1 month') as gs(month_date)
  where lease_row.monthly_rent > 0
  on conflict do nothing;

  get diagnostics inserted_count = row_count;

  insert into public.lease_ledger_entries (
    landlord_id,
    tenant_id,
    lease_id,
    unit_id,
    property_id,
    entry_type,
    entry_purpose,
    debit,
    entry_date,
    source_table,
    source_id,
    description,
    created_by
  )
  select
    lc.landlord_id,
    lc.tenant_id,
    lc.lease_id,
    l.unit_id,
    u.property_id,
    'charge',
    'rent',
    lc.amount,
    lc.due_date,
    'lease_charges',
    lc.id,
    lc.description,
    lc.created_by
  from public.lease_charges lc
  join public.leases l on l.id = lc.lease_id
  join public.units u on u.id = l.unit_id
  where lc.lease_id = lease_row.id
    and lc.charge_type = 'rent'
    and not exists (
      select 1
      from public.lease_ledger_entries e
      where e.source_table = 'lease_charges'
        and e.source_id = lc.id
        and e.entry_type = 'charge'
    );

  return inserted_count;
end;
$$;

create or replace function public.ensure_deposit_charge_for_lease(p_lease_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_row public.leases;
  charge_id uuid;
begin
  if not public.current_user_can_manage_lease_finance(p_lease_id) then
    raise exception 'You do not have permission to prepare deposit charges for this lease.';
  end if;

  select * into lease_row
  from public.leases
  where id = p_lease_id;

  if lease_row.id is null or coalesce(lease_row.deposit_amount, 0) <= 0 then
    return null;
  end if;

  select id into charge_id
  from public.lease_charges
  where lease_id = p_lease_id
    and charge_type = 'deposit'
    and voided_at is null
  limit 1;

  if charge_id is null then
    insert into public.lease_charges (
      lease_id,
      landlord_id,
      tenant_id,
      charge_type,
      charge_status,
      due_date,
      description,
      amount,
      created_by
    )
    values (
      lease_row.id,
      lease_row.landlord_id,
      lease_row.tenant_id,
      'deposit',
      'open',
      lease_row.start_date,
      'Refundable security deposit',
      lease_row.deposit_amount,
      auth.uid()
    )
    returning id into charge_id;
  end if;

  insert into public.lease_ledger_entries (
    landlord_id,
    tenant_id,
    lease_id,
    unit_id,
    property_id,
    entry_type,
    entry_purpose,
    debit,
    entry_date,
    source_table,
    source_id,
    description,
    created_by
  )
  select
    lc.landlord_id,
    lc.tenant_id,
    lc.lease_id,
    l.unit_id,
    u.property_id,
    'charge',
    'deposit',
    lc.amount,
    lc.due_date,
    'lease_charges',
    lc.id,
    lc.description,
    lc.created_by
  from public.lease_charges lc
  join public.leases l on l.id = lc.lease_id
  join public.units u on u.id = l.unit_id
  where lc.id = charge_id
  on conflict do nothing;

  return charge_id;
end;
$$;

create or replace function public.allocate_payment_to_charge(
  p_payment_id uuid,
  p_charge_id uuid,
  p_amount numeric default null
)
returns public.payment_allocations
language plpgsql
security definer
set search_path = public
as $$
declare
  payment_row public.payments;
  charge_row public.lease_charges;
  already_allocated numeric(12,2);
  amount_to_allocate numeric(12,2);
  allocation_row public.payment_allocations;
begin
  select * into payment_row
  from public.payments
  where id = p_payment_id;

  select * into charge_row
  from public.lease_charges
  where id = p_charge_id;

  if payment_row.id is null or charge_row.id is null then
    raise exception 'Payment or charge was not found.';
  end if;

  if payment_row.lease_id <> charge_row.lease_id then
    raise exception 'Payment and charge belong to different leases.';
  end if;

  if not public.current_user_can_manage_lease_finance(payment_row.lease_id) then
    raise exception 'You do not have permission to allocate this payment.';
  end if;

  select coalesce(sum(amount), 0)
  into already_allocated
  from public.payment_allocations
  where payment_id = payment_row.id
    and charge_id <> charge_row.id;

  amount_to_allocate := coalesce(
    p_amount,
    least(payment_row.amount_paid - already_allocated, charge_row.amount - charge_row.amount_paid)
  );

  if amount_to_allocate <= 0 then
    raise exception 'There is no remaining amount to allocate.';
  end if;

  if amount_to_allocate > payment_row.amount_paid - already_allocated then
    raise exception 'Allocation is higher than the remaining payment amount.';
  end if;

  if amount_to_allocate > charge_row.amount - charge_row.amount_paid then
    raise exception 'Allocation is higher than the remaining charge amount.';
  end if;

  insert into public.payment_allocations (payment_id, charge_id, amount)
  values (payment_row.id, charge_row.id, amount_to_allocate)
  on conflict (payment_id, charge_id)
  do update set amount = excluded.amount
  returning * into allocation_row;

  perform public.recalculate_charge_paid(charge_row.id);

  insert into public.lease_ledger_entries (
    landlord_id,
    tenant_id,
    lease_id,
    unit_id,
    property_id,
    entry_type,
    entry_purpose,
    credit,
    entry_date,
    source_table,
    source_id,
    description,
    created_by
  )
  select
    charge_row.landlord_id,
    charge_row.tenant_id,
    charge_row.lease_id,
    l.unit_id,
    u.property_id,
    'allocation',
    charge_row.charge_type,
    amount_to_allocate,
    payment_row.payment_date,
    'payment_allocations',
    allocation_row.id,
    'Payment allocated to ' || charge_row.charge_type,
    auth.uid()
  from public.leases l
  join public.units u on u.id = l.unit_id
  where l.id = charge_row.lease_id
  on conflict do nothing;

  insert into public.finance_audit_events (
    actor_profile_id,
    landlord_id,
    lease_id,
    target_table,
    target_id,
    action,
    after_data
  )
  values (
    auth.uid(),
    charge_row.landlord_id,
    charge_row.lease_id,
    'payment_allocations',
    allocation_row.id,
    'allocate',
    to_jsonb(allocation_row)
  );

  return allocation_row;
end;
$$;

create or replace function public.sync_payment_finance_entries()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_row record;
  matching_charge_id uuid;
  remaining_charge_amount numeric(12,2);
begin
  select
    l.id,
    l.landlord_id,
    l.tenant_id,
    l.unit_id,
    u.property_id,
    l.deposit_amount
  into lease_row
  from public.leases l
  join public.units u on u.id = l.unit_id
  where l.id = new.lease_id;

  if lease_row.id is null then
    return new;
  end if;

  insert into public.lease_ledger_entries (
    landlord_id,
    tenant_id,
    lease_id,
    unit_id,
    property_id,
    entry_type,
    entry_purpose,
    credit,
    entry_date,
    source_table,
    source_id,
    description,
    created_by
  )
  values (
    lease_row.landlord_id,
    lease_row.tenant_id,
    new.lease_id,
    lease_row.unit_id,
    lease_row.property_id,
    case when new.payment_purpose = 'deposit' then 'deposit_liability' else 'payment' end,
    new.payment_purpose,
    new.amount_paid,
    new.payment_date,
    'payments',
    new.id,
    coalesce(new.purpose_description, new.rent_period_label, new.notes, new.payment_purpose),
    new.recorded_by
  )
  on conflict do nothing;

  if new.payment_purpose = 'rent' and new.rent_period_start is not null then
    perform public.ensure_rent_charges_for_lease(new.lease_id, new.rent_period_start);

    select lc.id into matching_charge_id
    from public.lease_charges lc
    where lc.lease_id = new.lease_id
      and lc.charge_type = 'rent'
      and lc.voided_at is null
      and date_trunc('month', lc.period_start)::date = date_trunc('month', new.rent_period_start)::date
    order by lc.period_start desc
    limit 1;

    if matching_charge_id is not null then
      select amount - amount_paid
      into remaining_charge_amount
      from public.lease_charges
      where id = matching_charge_id;

      if coalesce(remaining_charge_amount, 0) > 0 then
        perform public.allocate_payment_to_charge(new.id, matching_charge_id, least(new.amount_paid, remaining_charge_amount));
      end if;
    end if;
  elsif new.payment_purpose = 'deposit' then
    matching_charge_id := public.ensure_deposit_charge_for_lease(new.lease_id);

    if matching_charge_id is not null then
      select amount - amount_paid
      into remaining_charge_amount
      from public.lease_charges
      where id = matching_charge_id;

      if coalesce(remaining_charge_amount, 0) > 0 then
        perform public.allocate_payment_to_charge(new.id, matching_charge_id, least(new.amount_paid, remaining_charge_amount));
      end if;
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists payments_sync_finance_entries on public.payments;
create trigger payments_sync_finance_entries
after insert on public.payments
for each row execute function public.sync_payment_finance_entries();

create or replace function public.audit_finance_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  target_landlord_id uuid;
  target_lease_id uuid;
  target_id uuid;
begin
  if tg_table_name = 'lease_charges' then
    target_landlord_id := coalesce(new.landlord_id, old.landlord_id);
    target_lease_id := coalesce(new.lease_id, old.lease_id);
    target_id := coalesce(new.id, old.id);
  elsif tg_table_name = 'payments' then
    select l.landlord_id, l.id
    into target_landlord_id, target_lease_id
    from public.leases l
    where l.id = coalesce(new.lease_id, old.lease_id);
    target_id := coalesce(new.id, old.id);
  elsif tg_table_name = 'payment_submissions' then
    select l.landlord_id, l.id
    into target_landlord_id, target_lease_id
    from public.leases l
    where l.id = coalesce(new.lease_id, old.lease_id);
    target_id := coalesce(new.id, old.id);
  elsif tg_table_name = 'payment_allocations' then
    select lc.landlord_id, lc.lease_id
    into target_landlord_id, target_lease_id
    from public.lease_charges lc
    where lc.id = coalesce(new.charge_id, old.charge_id);
    target_id := coalesce(new.id, old.id);
  end if;

  insert into public.finance_audit_events (
    actor_profile_id,
    landlord_id,
    lease_id,
    target_table,
    target_id,
    action,
    before_data,
    after_data
  )
  values (
    auth.uid(),
    target_landlord_id,
    target_lease_id,
    tg_table_name,
    target_id,
    lower(tg_op),
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) else null end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) else null end
  );

  if tg_op = 'DELETE' then
    return old;
  end if;

  return new;
end;
$$;

drop trigger if exists payments_audit_finance_change on public.payments;
create trigger payments_audit_finance_change
after insert or update or delete on public.payments
for each row execute function public.audit_finance_change();

drop trigger if exists payment_submissions_audit_finance_change on public.payment_submissions;
create trigger payment_submissions_audit_finance_change
after insert or update or delete on public.payment_submissions
for each row execute function public.audit_finance_change();

drop trigger if exists lease_charges_audit_finance_change on public.lease_charges;
create trigger lease_charges_audit_finance_change
after insert or update or delete on public.lease_charges
for each row execute function public.audit_finance_change();

drop trigger if exists payment_allocations_audit_finance_change on public.payment_allocations;
create trigger payment_allocations_audit_finance_change
after insert or update or delete on public.payment_allocations
for each row execute function public.audit_finance_change();

create or replace function public.notify_payment_submission_created()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  target_landlord_id uuid;
begin
  select l.landlord_id into target_landlord_id
  from public.leases l
  where l.id = new.lease_id;

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (
    target_landlord_id,
    target_landlord_id,
    'payment_submitted',
    'A tenant submitted a payment for review.',
    new.id
  );

  return new;
end;
$$;

drop trigger if exists payment_submissions_notify_created on public.payment_submissions;
create trigger payment_submissions_notify_created
after insert on public.payment_submissions
for each row execute function public.notify_payment_submission_created();

create or replace function public.notify_payment_submission_reviewed()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  tenant_profile_id uuid;
  target_landlord_id uuid;
  notification_kind public.notification_type;
  notification_message text;
begin
  if old.status = new.status or new.status not in ('approved', 'rejected') then
    return new;
  end if;

  select t.profile_id, t.landlord_id
  into tenant_profile_id, target_landlord_id
  from public.tenants t
  where t.id = new.tenant_id;

  if tenant_profile_id is null then
    return new;
  end if;

  if new.status = 'approved' then
    notification_kind := 'payment_approved';
    notification_message := 'Your payment submission was approved.';
  else
    notification_kind := 'payment_rejected';
    notification_message := 'Your payment submission was rejected.';
  end if;

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (tenant_profile_id, target_landlord_id, notification_kind, notification_message, new.id);

  return new;
end;
$$;

drop trigger if exists payment_submissions_notify_reviewed on public.payment_submissions;
create trigger payment_submissions_notify_reviewed
after update of status on public.payment_submissions
for each row execute function public.notify_payment_submission_reviewed();

create or replace function public.notify_maintenance_created()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (
    new.landlord_id,
    new.landlord_id,
    'maintenance_new',
    'A new maintenance request was submitted.',
    new.id
  );

  return new;
end;
$$;

drop trigger if exists maintenance_requests_notify_created on public.maintenance_requests;
create trigger maintenance_requests_notify_created
after insert on public.maintenance_requests
for each row execute function public.notify_maintenance_created();

create or replace function public.notify_maintenance_status_updated()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if old.status = new.status then
    return new;
  end if;

  if new.status = 'resolved' and new.resolved_at is null then
    new.resolved_at := now();
  end if;

  if new.status = 'completed' then
    if new.completed_at is null then
      new.completed_at := now();
    end if;
    if new.completed_by is null then
      new.completed_by := auth.uid();
    end if;
  end if;

  if new.status = 'cancelled' and new.cancelled_at is null then
    new.cancelled_at := now();
  end if;

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (
    new.submitted_by_profile_id,
    new.landlord_id,
    'maintenance_updated',
    'Your maintenance request status was updated to ' || replace(new.status::text, '_', ' ') || '.',
    new.id
  );

  return new;
end;
$$;

drop trigger if exists maintenance_requests_notify_status_updated on public.maintenance_requests;
create trigger maintenance_requests_notify_status_updated
before update of status on public.maintenance_requests
for each row execute function public.notify_maintenance_status_updated();

create or replace function public.record_maintenance_request_activity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      body
    )
    values (
      new.id,
      new.landlord_id,
      new.submitted_by_profile_id,
      'created',
      'Maintenance request created',
      new.description
    );
    return new;
  end if;

  if old.status is distinct from new.status then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      body,
      metadata
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'status_changed',
      'Status changed to ' || replace(new.status::text, '_', ' '),
      null,
      jsonb_build_object('from', old.status::text, 'to', new.status::text)
    );
  end if;

  if old.assigned_to_staff_id is distinct from new.assigned_to_staff_id then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      metadata
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'assigned',
      case when new.assigned_to_staff_id is null then 'Staff assignment removed' else 'Staff assigned' end,
      jsonb_build_object('assigned_to_staff_id', new.assigned_to_staff_id)
    );
  end if;

  if old.scheduled_for is distinct from new.scheduled_for and new.scheduled_for is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      metadata
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'scheduled',
      'Maintenance scheduled',
      jsonb_build_object('scheduled_for', new.scheduled_for)
    );
  end if;

  if old.final_cost is distinct from new.final_cost and new.final_cost is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      metadata
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'final_cost_updated',
      'Final cost updated',
      jsonb_build_object('final_cost', new.final_cost)
    );
  end if;

  if old.completed_at is distinct from new.completed_at and new.completed_at is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title
    )
    values (
      new.id,
      new.landlord_id,
      coalesce(new.completed_by, auth.uid()),
      'completed',
      'Maintenance completed'
    );
  end if;

  if old.cancelled_at is distinct from new.cancelled_at and new.cancelled_at is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      body
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'cancelled',
      'Maintenance cancelled',
      new.cancellation_reason
    );
  end if;

  if old.resolution_notes is distinct from new.resolution_notes and new.resolution_notes is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      body
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'notes_updated',
      'Resolution notes updated',
      new.resolution_notes
    );
  end if;

  if old.workflow_notes is distinct from new.workflow_notes and new.workflow_notes is not null then
    insert into public.maintenance_activity (
      maintenance_request_id,
      landlord_id,
      actor_profile_id,
      activity_type,
      title,
      body
    )
    values (
      new.id,
      new.landlord_id,
      auth.uid(),
      'workflow_notes_updated',
      'Work notes updated',
      new.workflow_notes
    );
  end if;

  return new;
end;
$$;

drop trigger if exists maintenance_requests_record_activity on public.maintenance_requests;
create trigger maintenance_requests_record_activity
after insert or update on public.maintenance_requests
for each row execute function public.record_maintenance_request_activity();

create or replace function public.sync_maintenance_quote_workflow()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  next_status public.maintenance_status;
  activity_title text;
begin
  if tg_op = 'INSERT' then
    next_status := 'quote_sent';
    activity_title := 'Vendor quote sent for approval';
  elsif old.status is distinct from new.status and new.status = 'approved' then
    next_status := 'approved';
    activity_title := 'Vendor quote approved';
  elsif old.status is distinct from new.status and new.status = 'rejected' then
    next_status := 'quote_requested';
    activity_title := 'Vendor quote rejected';
  else
    return new;
  end if;

  update public.maintenance_requests
  set status = next_status
  where id = new.maintenance_request_id
    and status not in ('completed', 'resolved', 'cancelled');

  insert into public.maintenance_activity (
    maintenance_request_id,
    landlord_id,
    actor_profile_id,
    activity_type,
    title,
    body,
    metadata
  )
  values (
    new.maintenance_request_id,
    new.landlord_id,
    coalesce(new.reviewed_by, new.requested_by),
    'quote_' || new.status,
    activity_title,
    new.notes,
    jsonb_build_object(
      'quote_id', new.id,
      'vendor_name', new.vendor_name,
      'amount', new.amount,
      'currency_code', new.currency_code
    )
  );

  return new;
end;
$$;

drop trigger if exists maintenance_quotes_sync_workflow on public.maintenance_quotes;
create trigger maintenance_quotes_sync_workflow
after insert or update of status on public.maintenance_quotes
for each row execute function public.sync_maintenance_quote_workflow();

create or replace function public.check_lease_expiries()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  inserted_count integer := 0;
  lease_record record;
  days_left integer;
  message_text text;
begin
  for lease_record in
    select l.id, l.landlord_id, l.end_date, t.full_name, u.unit_number
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    join public.units u on u.id = l.unit_id
    where l.status = 'active'
      and (l.end_date - current_date) in (60, 30, 7)
  loop
    days_left := lease_record.end_date - current_date;
    message_text := 'Lease for ' || lease_record.full_name || ' in unit ' || lease_record.unit_number ||
      ' expires in ' || days_left::text || ' days.';

    if not exists (
      select 1
      from public.notifications n
      where n.type = 'lease_expiring'
        and n.related_id = lease_record.id
        and n.message = message_text
    ) then
      insert into public.notifications (profile_id, landlord_id, type, message, related_id)
      values (lease_record.landlord_id, lease_record.landlord_id, 'lease_expiring', message_text, lease_record.id);
      inserted_count := inserted_count + 1;
    end if;
  end loop;

  return inserted_count;
end;
$$;

create or replace function public.notify_staff_landlord_request_pending()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  staff_name text;
  notification_message text;
begin
  if new.status <> 'pending' then
    return new;
  end if;

  select coalesce(nullif(trim(p.full_name), ''), p.email, 'An IPM')
  into staff_name
  from public.profiles p
  where p.id = new.staff_profile_id;

  notification_message := staff_name || ' requested access to manage your landlord account. Review the request from Staff.';

  if exists (
    select 1
    from public.notifications n
    where n.profile_id = new.landlord_id
      and n.type = 'staff_landlord_request'
      and n.related_id = new.id
  ) then
    update public.notifications
    set
      message = notification_message,
      is_read = false,
      response_status = 'pending',
      created_at = now()
    where profile_id = new.landlord_id
      and type = 'staff_landlord_request'
      and related_id = new.id;
  else
    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      new.landlord_id,
      new.landlord_id,
      'staff_landlord_request',
      notification_message,
      new.id,
      'pending'
    );
  end if;

  return new;
end;
$$;

drop trigger if exists staff_landlord_requests_notify_pending on public.staff_landlord_requests;
create trigger staff_landlord_requests_notify_pending
after insert or update of status, requested_at on public.staff_landlord_requests
for each row execute function public.notify_staff_landlord_request_pending();

create or replace function public.notify_management_landlord_request_pending()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  company_name text;
  notification_message text;
begin
  if new.status <> 'pending' then
    return new;
  end if;

  select coalesce(nullif(trim(mc.company_name), ''), 'A Property Management Company')
  into company_name
  from public.management_companies mc
  where mc.id = new.management_company_id;

  notification_message := company_name || ' requested access to manage your landlord account. Review the request from Staff.';

  if exists (
    select 1
    from public.notifications n
    where n.profile_id = new.landlord_id
      and n.type = 'management_landlord_request'
      and n.related_id = new.id
  ) then
    update public.notifications
    set
      message = notification_message,
      is_read = false,
      response_status = 'pending',
      created_at = now()
    where profile_id = new.landlord_id
      and type = 'management_landlord_request'
      and related_id = new.id;
  else
    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      new.landlord_id,
      new.landlord_id,
      'management_landlord_request',
      notification_message,
      new.id,
      'pending'
    );
  end if;

  return new;
end;
$$;

drop trigger if exists management_landlord_requests_notify_pending on public.management_landlord_requests;
create trigger management_landlord_requests_notify_pending
after insert or update of status, requested_at on public.management_landlord_requests
for each row execute function public.notify_management_landlord_request_pending();

create table if not exists public.unit_listings (
  id uuid primary key default gen_random_uuid(),
  unit_id uuid not null references public.units(id) on delete cascade,
  property_id uuid not null references public.properties(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  published_by uuid null references public.profiles(id) on delete set null,
  manager_profile_id uuid null references public.profiles(id) on delete set null,
  management_company_id uuid null references public.management_companies(id) on delete set null,
  manager_role text not null default 'landlord',
  status text not null default 'draft',
  title text not null default '',
  summary text,
  public_area text,
  availability_status text not null default 'available',
  available_from date,
  show_rent boolean not null default true,
  show_photos boolean not null default true,
  photo_urls text[] not null default '{}'::text[],
  photo_paths text[] not null default '{}'::text[],
  published_at timestamptz,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.unit_listings add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.unit_listings add column if not exists published_by uuid null references public.profiles(id) on delete set null;
alter table public.unit_listings add column if not exists manager_profile_id uuid null references public.profiles(id) on delete set null;
alter table public.unit_listings add column if not exists management_company_id uuid null references public.management_companies(id) on delete set null;
alter table public.unit_listings add column if not exists manager_role text not null default 'landlord';
alter table public.unit_listings add column if not exists status text not null default 'draft';
alter table public.unit_listings add column if not exists title text not null default '';
alter table public.unit_listings add column if not exists summary text;
alter table public.unit_listings add column if not exists public_area text;
alter table public.unit_listings add column if not exists availability_status text not null default 'available';
alter table public.unit_listings add column if not exists available_from date;
alter table public.unit_listings add column if not exists show_rent boolean not null default true;
alter table public.unit_listings add column if not exists show_photos boolean not null default true;
alter table public.unit_listings add column if not exists photo_urls text[] not null default '{}'::text[];
alter table public.unit_listings add column if not exists photo_paths text[] not null default '{}'::text[];
alter table public.unit_listings add column if not exists published_at timestamptz;
alter table public.unit_listings add column if not exists archived_at timestamptz;
alter table public.unit_listings add column if not exists updated_at timestamptz not null default now();
do $$
begin
  alter table public.unit_listings drop constraint if exists unit_listings_manager_role_check;
  alter table public.unit_listings add constraint unit_listings_manager_role_check check (manager_role in ('landlord', 'landlord_staff', 'ipm', 'pmc', 'pmc_staff', 'admin', 'admin_staff'));
  alter table public.unit_listings drop constraint if exists unit_listings_status_check;
  alter table public.unit_listings add constraint unit_listings_status_check check (status in ('draft', 'published', 'paused', 'archived'));
  alter table public.unit_listings drop constraint if exists unit_listings_availability_status_check;
  alter table public.unit_listings add constraint unit_listings_availability_status_check check (availability_status in ('available', 'available_soon'));
exception when duplicate_object then null;
end $$;
create unique index if not exists unit_listings_active_unit_idx on public.unit_listings (unit_id) where archived_at is null;
create index if not exists unit_listings_unit_id_idx on public.unit_listings (unit_id);
create index if not exists unit_listings_property_id_idx on public.unit_listings (property_id);
create index if not exists unit_listings_landlord_id_idx on public.unit_listings (landlord_id);
create index if not exists unit_listings_country_id_idx on public.unit_listings (country_id);
create index if not exists unit_listings_status_idx on public.unit_listings (status);

create table if not exists public.listing_leads (
  id uuid primary key default gen_random_uuid(),
  listing_id uuid not null references public.unit_listings(id) on delete cascade,
  unit_id uuid not null references public.units(id) on delete cascade,
  property_id uuid not null references public.properties(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  manager_profile_id uuid null references public.profiles(id) on delete set null,
  management_company_id uuid null references public.management_companies(id) on delete set null,
  lead_name text not null,
  lead_email text not null,
  lead_phone text not null,
  message text,
  status text not null default 'new',
  source text not null default 'public_listing',
  saved boolean not null default false,
  converted_tenant_request_id uuid,
  converted_lease_id uuid null references public.leases(id) on delete set null,
  converted_by uuid null references public.profiles(id) on delete set null,
  converted_at timestamptz,
  lost_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.listing_leads add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.listing_leads add column if not exists manager_profile_id uuid null references public.profiles(id) on delete set null;
alter table public.listing_leads add column if not exists management_company_id uuid null references public.management_companies(id) on delete set null;
alter table public.listing_leads add column if not exists message text;
alter table public.listing_leads add column if not exists status text not null default 'new';
alter table public.listing_leads add column if not exists source text not null default 'public_listing';
alter table public.listing_leads add column if not exists saved boolean not null default false;
alter table public.listing_leads add column if not exists converted_tenant_request_id uuid;
alter table public.listing_leads add column if not exists converted_lease_id uuid null references public.leases(id) on delete set null;
alter table public.listing_leads add column if not exists converted_by uuid null references public.profiles(id) on delete set null;
alter table public.listing_leads add column if not exists converted_at timestamptz;
alter table public.listing_leads add column if not exists lost_reason text;
alter table public.listing_leads add column if not exists updated_at timestamptz not null default now();
do $$
begin
  alter table public.listing_leads drop constraint if exists listing_leads_status_check;
  alter table public.listing_leads add constraint listing_leads_status_check check (status in ('new', 'viewing_requested', 'viewing_scheduled', 'follow_up', 'converted', 'lost'));
exception when duplicate_object then null;
end $$;
create index if not exists listing_leads_listing_id_idx on public.listing_leads (listing_id);
create index if not exists listing_leads_property_id_idx on public.listing_leads (property_id);
create index if not exists listing_leads_landlord_id_idx on public.listing_leads (landlord_id);
create index if not exists listing_leads_country_id_idx on public.listing_leads (country_id);
create index if not exists listing_leads_status_idx on public.listing_leads (status);

create table if not exists public.viewing_requests (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.listing_leads(id) on delete cascade,
  listing_id uuid not null references public.unit_listings(id) on delete cascade,
  unit_id uuid not null references public.units(id) on delete cascade,
  property_id uuid not null references public.properties(id) on delete cascade,
  landlord_id uuid not null references public.profiles(id) on delete cascade,
  country_id uuid null references public.countries(id) on delete set null,
  requested_for timestamptz,
  scheduled_for timestamptz,
  status text not null default 'requested',
  notes text,
  created_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.viewing_requests add column if not exists country_id uuid null references public.countries(id) on delete set null;
alter table public.viewing_requests add column if not exists requested_for timestamptz;
alter table public.viewing_requests add column if not exists scheduled_for timestamptz;
alter table public.viewing_requests add column if not exists status text not null default 'requested';
alter table public.viewing_requests add column if not exists notes text;
alter table public.viewing_requests add column if not exists created_by uuid null references public.profiles(id) on delete set null;
alter table public.viewing_requests add column if not exists updated_at timestamptz not null default now();
do $$
begin
  alter table public.viewing_requests drop constraint if exists viewing_requests_status_check;
  alter table public.viewing_requests add constraint viewing_requests_status_check check (status in ('requested', 'scheduled', 'completed', 'cancelled'));
exception when duplicate_object then null;
end $$;
create index if not exists viewing_requests_lead_id_idx on public.viewing_requests (lead_id);
create index if not exists viewing_requests_property_id_idx on public.viewing_requests (property_id);
create index if not exists viewing_requests_country_id_idx on public.viewing_requests (country_id);
create index if not exists viewing_requests_status_idx on public.viewing_requests (status);

create table if not exists public.lead_followups (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.listing_leads(id) on delete cascade,
  due_at timestamptz not null,
  assigned_to uuid null references public.profiles(id) on delete set null,
  note text not null default '',
  status text not null default 'open',
  created_by uuid null references public.profiles(id) on delete set null,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.lead_followups add column if not exists assigned_to uuid null references public.profiles(id) on delete set null;
alter table public.lead_followups add column if not exists note text not null default '';
alter table public.lead_followups add column if not exists status text not null default 'open';
alter table public.lead_followups add column if not exists created_by uuid null references public.profiles(id) on delete set null;
alter table public.lead_followups add column if not exists completed_at timestamptz;
alter table public.lead_followups add column if not exists updated_at timestamptz not null default now();
do $$
begin
  alter table public.lead_followups drop constraint if exists lead_followups_status_check;
  alter table public.lead_followups add constraint lead_followups_status_check check (status in ('open', 'done', 'cancelled'));
exception when duplicate_object then null;
end $$;
create index if not exists lead_followups_lead_id_idx on public.lead_followups (lead_id);
create index if not exists lead_followups_assigned_to_idx on public.lead_followups (assigned_to);
create index if not exists lead_followups_due_at_idx on public.lead_followups (due_at);

create table if not exists public.lead_activity (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.listing_leads(id) on delete cascade,
  actor_profile_id uuid null references public.profiles(id) on delete set null,
  activity_type text not null,
  details text,
  created_at timestamptz not null default now()
);

alter table public.lead_activity add column if not exists actor_profile_id uuid null references public.profiles(id) on delete set null;
alter table public.lead_activity add column if not exists details text;
create index if not exists lead_activity_lead_id_idx on public.lead_activity (lead_id);
create index if not exists lead_activity_actor_profile_id_idx on public.lead_activity (actor_profile_id);

drop trigger if exists unit_listings_touch_updated_at on public.unit_listings;
create trigger unit_listings_touch_updated_at
before update on public.unit_listings
for each row execute function public.touch_updated_at();

drop trigger if exists listing_leads_touch_updated_at on public.listing_leads;
create trigger listing_leads_touch_updated_at
before update on public.listing_leads
for each row execute function public.touch_updated_at();

drop trigger if exists viewing_requests_touch_updated_at on public.viewing_requests;
create trigger viewing_requests_touch_updated_at
before update on public.viewing_requests
for each row execute function public.touch_updated_at();

drop trigger if exists lead_followups_touch_updated_at on public.lead_followups;
create trigger lead_followups_touch_updated_at
before update on public.lead_followups
for each row execute function public.touch_updated_at();

do $$
begin
  if to_regclass('public.unit_listings') is not null then
    drop policy if exists "unit listings crm read" on public.unit_listings;
    drop policy if exists "unit listings crm insert" on public.unit_listings;
    drop policy if exists "unit listings crm update" on public.unit_listings;
  end if;

  if to_regclass('public.listing_leads') is not null then
    drop policy if exists "listing leads crm read" on public.listing_leads;
    drop policy if exists "listing leads crm update" on public.listing_leads;
  end if;

  if to_regclass('public.viewing_requests') is not null then
    drop policy if exists "viewing requests crm read" on public.viewing_requests;
    drop policy if exists "viewing requests crm insert" on public.viewing_requests;
    drop policy if exists "viewing requests crm update" on public.viewing_requests;
  end if;

  if to_regclass('public.lead_followups') is not null then
    drop policy if exists "lead followups crm read" on public.lead_followups;
    drop policy if exists "lead followups crm insert" on public.lead_followups;
    drop policy if exists "lead followups crm update" on public.lead_followups;
  end if;

  if to_regclass('public.lead_activity') is not null then
    drop policy if exists "lead activity crm read" on public.lead_activity;
    drop policy if exists "lead activity crm insert" on public.lead_activity;
  end if;
end $$;

drop function if exists public.crm_can_access_property(uuid, text);
create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  select p.landlord_id, pr.country_id
    into property_landlord, property_country
  from public.properties p
  left join public.profiles pr on pr.id = p.landlord_id
  where p.id = p_property_id;

  if property_landlord is null then
    return false;
  end if;

  role_value := public.current_profile_role();

  if public.is_super_admin() then
    return true;
  end if;

  if role_value = 'admin_staff' and public.is_admin_staff_for_country(property_country) then
    return true;
  end if;

  if auth.uid() = property_landlord then
    return true;
  end if;

  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;

  if role_value in ('management_leader', 'management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action);
  end if;

  return false;
end;
$$;

drop function if exists public.crm_can_access_lead(uuid, text);
create or replace function public.crm_can_access_lead(p_lead_id uuid, p_action text default null)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.listing_leads ll
    where ll.id = p_lead_id
      and public.crm_can_access_property(ll.property_id, p_action)
  )
$$;

drop function if exists public.get_public_unit_listings(uuid, text, numeric, numeric, numeric, text);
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
  photo_paths text[]
)
language sql
stable
security definer
set search_path = public
as $$
  select
    ul.id,
    ul.country_id,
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
    case when ul.show_photos then ul.photo_urls else '{}'::text[] end,
    case when ul.show_photos then ul.photo_paths else '{}'::text[] end
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or u.monthly_rent >= p_min_rent)
    and (p_max_rent is null or u.monthly_rent <= p_max_rent)
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;

drop function if exists public.submit_listing_lead(uuid, text, text, text, text, timestamptz);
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

  select *
    into listing_record
  from public.unit_listings
  where id = p_listing_id
    and status = 'published'
    and archived_at is null;

  if listing_record.id is null then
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
    then 'New listing enquiry received from ' || trim(p_name) || '.'
    else 'New viewing request received from ' || trim(p_name) || '.'
  end;

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (listing_record.landlord_id, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);

  if listing_record.manager_profile_id is not null and listing_record.manager_profile_id <> listing_record.landlord_id then
    insert into public.notifications (profile_id, landlord_id, type, message, related_id)
    values (listing_record.manager_profile_id, listing_record.landlord_id, case when p_preferred_viewing is null then 'listing_lead_created'::public.notification_type else 'viewing_requested'::public.notification_type end, notify_message, new_lead_id);
  end if;

  return new_lead_id;
end;
$$;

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
  photo_paths text[]
)
language sql
stable
security definer
set search_path = public
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    pr.country_id,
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
    coalesce(ul.photo_paths, '{}'::text[])
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and public.crm_can_access_property(p.id)
  order by p.name, u.unit_number
$$;

drop function if exists public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[]);
drop function if exists public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]);
create or replace function public.upsert_unit_listing(
  p_unit_id uuid,
  p_status text,
  p_title text,
  p_summary text default null,
  p_public_area text default null,
  p_availability_status text default 'available',
  p_available_from date default null,
  p_show_rent boolean default true,
  p_show_photos boolean default true,
  p_photo_paths text[] default '{}'::text[],
  p_legacy_photo_urls text[] default '{}'::text[]
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  unit_record record;
  existing_id uuid;
  existing_photo_paths text[] := '{}'::text[];
  existing_photo_urls text[] := '{}'::text[];
  requested_photo_paths text[] := coalesce(p_photo_paths, '{}'::text[]);
  requested_photo_urls text[] := coalesce(p_legacy_photo_urls, '{}'::text[]);
  saved_id uuid;
  role_value public.user_role;
  object_path text;
  legacy_url text;
  expected_prefix text;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required.';
  end if;

  if p_status is null or p_status not in ('draft', 'published', 'paused') then
    raise exception 'Select a valid listing status.';
  end if;

  if p_availability_status is null or p_availability_status not in ('available', 'available_soon') then
    raise exception 'Select a valid availability status.';
  end if;

  select u.id as unit_id, u.property_id, p.landlord_id, pr.country_id,
         u.monthly_rent, u.bedrooms, u.bathrooms, u.status as unit_status
    into unit_record
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  where u.id = p_unit_id
    and u.archived_at is null
    and p.archived_at is null;

  if unit_record.unit_id is null then
    raise exception 'Unit not found.';
  end if;

  if not public.crm_can_access_property(unit_record.property_id, 'can_publish_listings') then
    raise exception 'You do not have permission to publish listings.';
  end if;

  role_value := public.current_profile_role();

  select id, coalesce(photo_paths, '{}'::text[]), coalesce(photo_urls, '{}'::text[])
    into existing_id, existing_photo_paths, existing_photo_urls
  from public.unit_listings
  where unit_id = p_unit_id
    and archived_at is null
  limit 1;

  existing_photo_paths := coalesce(existing_photo_paths, '{}'::text[]);
  existing_photo_urls := coalesce(existing_photo_urls, '{}'::text[]);

  if cardinality(requested_photo_paths) + cardinality(requested_photo_urls) > 10 then
    raise exception 'A listing can have a maximum of 10 photos.';
  end if;

  foreach legacy_url in array requested_photo_urls loop
    if nullif(trim(legacy_url), '') is null or not (legacy_url = any(existing_photo_urls)) then
      raise exception 'New URL-based listing photos are not allowed. Upload an image file instead.';
    end if;
  end loop;

  expected_prefix := auth.uid()::text || '/' || p_unit_id::text || '/';
  foreach object_path in array requested_photo_paths loop
    if nullif(trim(object_path), '') is null then
      raise exception 'A listing photo path is invalid.';
    end if;

    if not (object_path = any(existing_photo_paths)) then
      if left(object_path, length(expected_prefix)) <> expected_prefix then
        raise exception 'A listing photo does not belong to the current user and unit.';
      end if;

      if not exists (
        select 1
        from storage.objects object_row
        where object_row.bucket_id = 'listing-photos'
          and object_row.name = object_path
      ) then
        raise exception 'A listing photo upload could not be verified.';
      end if;
    end if;
  end loop;

  foreach object_path in array existing_photo_paths loop
    if not (object_path = any(requested_photo_paths))
       and split_part(object_path, '/', 1) <> auth.uid()::text then
      raise exception 'Only the person who uploaded a listing photo can remove it.';
    end if;
  end loop;

  if p_status = 'published' then
    if nullif(trim(coalesce(p_title, '')), '') is null
       or nullif(trim(coalesce(p_summary, '')), '') is null
       or nullif(trim(coalesce(p_public_area, '')), '') is null
       or p_available_from is null then
      raise exception 'Title, summary, public area, and available-from date are required before publishing.';
    end if;

    if coalesce(unit_record.monthly_rent, 0) <= 0 then
      raise exception 'Add the unit rent before publishing this listing.';
    end if;

    if coalesce(unit_record.bathrooms, 0) <= 0 then
      raise exception 'Add the unit bathroom details before publishing this listing.';
    end if;

    if cardinality(requested_photo_paths) + cardinality(requested_photo_urls) = 0 then
      raise exception 'Upload at least one property photo before publishing.';
    end if;

    if not coalesce(p_show_rent, false) or not coalesce(p_show_photos, false) then
      raise exception 'Published listings must show the saved rent and property photos.';
    end if;

    if p_availability_status = 'available' and unit_record.unit_status <> 'vacant' then
      raise exception 'Only a vacant unit can be listed as available now. Use available soon instead.';
    end if;
  end if;

  if existing_id is null then
    insert into public.unit_listings (
      unit_id, property_id, landlord_id, country_id, published_by,
      manager_profile_id, management_company_id, manager_role,
      status, title, summary, public_area, availability_status,
      available_from, show_rent, show_photos, photo_urls, photo_paths, published_at
    )
    values (
      p_unit_id, unit_record.property_id, unit_record.landlord_id, unit_record.country_id, auth.uid(),
      auth.uid(), public.current_management_company_id(),
      case
        when role_value = 'staff' then 'landlord_staff'
        when role_value = 'management_leader' and public.current_management_company_id() is not null then 'pmc'
        when role_value = 'management_staff' then 'pmc_staff'
        when role_value = 'super_admin' then 'admin'
        when role_value = 'admin_staff' then 'admin_staff'
        else 'landlord'
      end,
      p_status, coalesce(nullif(trim(p_title), ''), 'Draft listing'), nullif(trim(coalesce(p_summary, '')), ''), nullif(trim(coalesce(p_public_area, '')), ''), p_availability_status,
      p_available_from, coalesce(p_show_rent, true), coalesce(p_show_photos, true), requested_photo_urls, requested_photo_paths,
      case when p_status = 'published' then now() else null end
    )
    returning id into saved_id;
  else
    update public.unit_listings
    set status = p_status,
        title = coalesce(nullif(trim(p_title), ''), title),
        summary = nullif(trim(coalesce(p_summary, '')), ''),
        public_area = nullif(trim(coalesce(p_public_area, '')), ''),
        availability_status = p_availability_status,
        available_from = p_available_from,
        show_rent = coalesce(p_show_rent, true),
        show_photos = coalesce(p_show_photos, true),
        photo_urls = requested_photo_urls,
        photo_paths = requested_photo_paths,
        published_by = auth.uid(),
        published_at = case when p_status = 'published' and published_at is null then now() else published_at end
    where id = existing_id
    returning id into saved_id;
  end if;

  return saved_id;
end;
$$;

create or replace function public.can_manage_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  object_unit_id uuid;
  object_property_id uuid;
begin
  if auth.uid() is null
     or split_part(coalesce(p_object_name, ''), '/', 1) <> auth.uid()::text then
    return false;
  end if;

  object_unit_id := split_part(p_object_name, '/', 2)::uuid;

  select u.property_id
    into object_property_id
  from public.units u
  join public.properties p on p.id = u.property_id
  where u.id = object_unit_id
    and u.archived_at is null
    and p.archived_at is null;

  return object_property_id is not null
    and public.crm_can_access_property(object_property_id, 'can_publish_listings');
exception
  when invalid_text_representation then
    return false;
end;
$$;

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
  created_at timestamptz
)
language sql
stable
security definer
set search_path = public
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
    ll.created_at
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
  where public.crm_can_access_property(ll.property_id)
    and (p_status is null or p_status = '' or ll.status = p_status)
  order by ll.created_at desc
$$;

drop function if exists public.set_listing_lead_status(uuid, text, text);
create or replace function public.set_listing_lead_status(p_lead_id uuid, p_status text, p_lost_reason text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_status is null or p_status not in ('new', 'viewing_requested', 'viewing_scheduled', 'follow_up', 'lost') then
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

drop function if exists public.toggle_listing_lead_saved(uuid, boolean);
create or replace function public.toggle_listing_lead_saved(p_lead_id uuid, p_saved boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  update public.listing_leads set saved = coalesce(p_saved, false) where id = p_lead_id;

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), case when coalesce(p_saved, false) then 'saved' else 'unsaved' end, 'Saved flag updated.');
end;
$$;

drop function if exists public.schedule_listing_viewing(uuid, timestamptz, text);
create or replace function public.schedule_listing_viewing(p_lead_id uuid, p_scheduled_for timestamptz, p_notes text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  lead_record public.listing_leads%rowtype;
begin
  if p_scheduled_for is null then
    raise exception 'Choose a viewing date and time.';
  end if;

  if not public.crm_can_access_lead(p_lead_id, 'can_schedule_viewings') then
    raise exception 'You do not have permission to schedule viewings.';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id;

  insert into public.viewing_requests (
    lead_id, listing_id, unit_id, property_id, landlord_id, country_id, scheduled_for, status, notes, created_by
  )
  values (
    lead_record.id, lead_record.listing_id, lead_record.unit_id, lead_record.property_id, lead_record.landlord_id, lead_record.country_id, p_scheduled_for, 'scheduled', nullif(trim(coalesce(p_notes, '')), ''), auth.uid()
  );

  update public.listing_leads set status = 'viewing_scheduled' where id = p_lead_id and status <> 'converted';

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'viewing_scheduled', 'Viewing scheduled.');
end;
$$;

drop function if exists public.add_listing_lead_followup(uuid, timestamptz, text, uuid);
create or replace function public.add_listing_lead_followup(p_lead_id uuid, p_due_at timestamptz, p_note text, p_assigned_to uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public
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

drop function if exists public.complete_listing_followup(uuid);
create or replace function public.complete_listing_followup(p_followup_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  lead_id_value uuid;
begin
  select lead_id into lead_id_value from public.lead_followups where id = p_followup_id;

  if lead_id_value is null then
    raise exception 'Follow-up not found.';
  end if;

  if not public.crm_can_access_lead(lead_id_value, 'can_manage_leads') then
    raise exception 'You do not have permission to manage leads.';
  end if;

  update public.lead_followups
  set status = 'done', completed_at = now()
  where id = p_followup_id;

  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (lead_id_value, auth.uid(), 'followup_completed', 'Follow-up marked done.');
end;
$$;

drop function if exists public.convert_listing_lead(uuid);
create or replace function public.convert_listing_lead(p_lead_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lead_record public.listing_leads%rowtype;
  tenant_request_id uuid;
begin
  if auth.uid() is null or not public.crm_can_access_lead(p_lead_id, 'can_manage_leads') then
    raise exception 'You do not have permission to convert leads.';
  end if;

  select * into lead_record from public.listing_leads where id = p_lead_id for update;
  if not found then
    raise exception 'Lead not found.';
  end if;

  if lead_record.status = 'converted' or lead_record.converted_at is not null
     or lead_record.converted_by is not null or lead_record.converted_tenant_request_id is not null then
    if lead_record.status = 'converted' and exists (
      select 1 from public.tenants t
      where t.id = lead_record.converted_tenant_request_id and t.landlord_id = lead_record.landlord_id
        and lower(btrim(t.email)) = lower(btrim(lead_record.lead_email))
    ) then
      return lead_record.converted_tenant_request_id;
    end if;
    raise exception 'This lead has an earlier conversion that needs manual review. No new invitation was sent.';
  end if;

  -- The invite RPC enforces the separate tenant-invitation permission and consent flow.
  select i.tenant_id into strict tenant_request_id
  from public.create_tenant_invite(
    lead_record.landlord_id, lead_record.lead_name, lead_record.lead_phone, lead_record.lead_email, ''
  ) as i;
  if tenant_request_id is null then
    raise exception 'No tenant request was created.';
  end if;

  update public.listing_leads
  set status = 'converted', converted_by = auth.uid(), converted_at = now(),
      converted_tenant_request_id = tenant_request_id
  where id = p_lead_id;
  insert into public.lead_activity (lead_id, actor_profile_id, activity_type, details)
  values (p_lead_id, auth.uid(), 'converted', 'Lead converted to tenant-link request.');

  return tenant_request_id;
end;
$$;

-- Direct client writes must not forge conversion fields; normal saves and RPCs keep their existing grants.
create or replace function public.guard_listing_lead_conversion()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      if new.status = 'converted' or new.converted_tenant_request_id is not null
         or new.converted_at is not null or new.converted_by is not null then
        raise exception 'Use the Convert action to convert a lead.';
      end if;
    elsif (old.status is distinct from new.status and 'converted' in (old.status, new.status))
       or old.converted_tenant_request_id is distinct from new.converted_tenant_request_id
       or old.converted_at is distinct from new.converted_at or old.converted_by is distinct from new.converted_by then
      raise exception 'Use the Convert action; existing conversions cannot be reopened here.';
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists listing_lead_conversion_guard on public.listing_leads;
create trigger listing_lead_conversion_guard before insert or update on public.listing_leads
for each row execute function public.guard_listing_lead_conversion();

revoke execute on function public.convert_listing_lead(uuid), public.set_listing_lead_status(uuid, text, text) from public, anon;
grant execute on function public.convert_listing_lead(uuid), public.set_listing_lead_status(uuid, text, text) to authenticated;

alter table public.countries enable row level security;
alter table public.pricing_plans enable row level security;
alter table public.profiles enable row level security;
alter table public.enquiries enable row level security;
alter table public.landlord_subscriptions enable row level security;
alter table public.landlord_subscription_admin_notes enable row level security;
alter table public.admin_notes enable row level security;
alter table public.admin_staff_country_assignments enable row level security;
alter table public.platform_payments enable row level security;
alter table public.invite_tokens enable row level security;
alter table public.properties enable row level security;
alter table public.units enable row level security;
alter table public.staff_permissions enable row level security;
alter table public.staff_landlord_requests enable row level security;
alter table public.management_companies enable row level security;
alter table public.management_landlord_requests enable row level security;
alter table public.management_landlord_permissions enable row level security;
alter table public.management_staff_permissions enable row level security;
alter table public.tenants enable row level security;
alter table public.leases enable row level security;
alter table public.payment_submissions enable row level security;
alter table public.payments enable row level security;
alter table public.lease_charges enable row level security;
alter table public.payment_allocations enable row level security;
alter table public.lease_ledger_entries enable row level security;
alter table public.finance_audit_events enable row level security;
alter table public.partner_payments enable row level security;
alter table public.partner_reconciliations enable row level security;
alter table public.receipt_counters enable row level security;
alter table public.maintenance_requests enable row level security;
alter table public.maintenance_quotes enable row level security;
alter table public.maintenance_activity enable row level security;
alter table public.property_inspections enable row level security;
alter table public.inspection_files enable row level security;
alter table public.unit_listings enable row level security;
alter table public.listing_leads enable row level security;
alter table public.viewing_requests enable row level security;
alter table public.lead_followups enable row level security;
alter table public.lead_activity enable row level security;
alter table public.notifications enable row level security;
alter table public.push_subscriptions enable row level security;
alter table public.tenant_applications enable row level security;
alter table public.tenant_documents enable row level security;
alter table public.lease_lifecycle_items enable row level security;
alter table public.deposit_settlements enable row level security;
alter table public.tenant_reference_requests enable row level security;
alter table public.telegram_link_tokens enable row level security;

drop policy if exists "unit listings public published read" on public.unit_listings;

drop policy if exists "unit listings crm read" on public.unit_listings;
create policy "unit listings crm read"
on public.unit_listings for select to authenticated
using (public.crm_can_access_property(property_id));

drop policy if exists "unit listings crm insert" on public.unit_listings;
drop policy if exists "unit listings crm update" on public.unit_listings;

drop policy if exists "listing leads crm read" on public.listing_leads;
create policy "listing leads crm read"
on public.listing_leads for select to authenticated
using (public.crm_can_access_property(property_id));

drop policy if exists "listing leads crm update" on public.listing_leads;
create policy "listing leads crm update"
on public.listing_leads for update to authenticated
using (public.crm_can_access_property(property_id, 'can_manage_leads'))
with check (public.crm_can_access_property(property_id, 'can_manage_leads'));

drop policy if exists "viewing requests crm read" on public.viewing_requests;
create policy "viewing requests crm read"
on public.viewing_requests for select to authenticated
using (public.crm_can_access_property(property_id));

drop policy if exists "viewing requests crm insert" on public.viewing_requests;
create policy "viewing requests crm insert"
on public.viewing_requests for insert to authenticated
with check (public.crm_can_access_property(property_id, 'can_schedule_viewings'));

drop policy if exists "viewing requests crm update" on public.viewing_requests;
create policy "viewing requests crm update"
on public.viewing_requests for update to authenticated
using (public.crm_can_access_property(property_id, 'can_schedule_viewings'))
with check (public.crm_can_access_property(property_id, 'can_schedule_viewings'));

drop policy if exists "lead followups crm read" on public.lead_followups;
create policy "lead followups crm read"
on public.lead_followups for select to authenticated
using (public.crm_can_access_lead(lead_id));

drop policy if exists "lead followups crm insert" on public.lead_followups;
create policy "lead followups crm insert"
on public.lead_followups for insert to authenticated
with check (public.crm_can_access_lead(lead_id, 'can_manage_leads'));

drop policy if exists "lead followups crm update" on public.lead_followups;
create policy "lead followups crm update"
on public.lead_followups for update to authenticated
using (public.crm_can_access_lead(lead_id, 'can_manage_leads'))
with check (public.crm_can_access_lead(lead_id, 'can_manage_leads'));

drop policy if exists "lead activity crm read" on public.lead_activity;
create policy "lead activity crm read"
on public.lead_activity for select to authenticated
using (public.crm_can_access_lead(lead_id));

drop policy if exists "lead activity crm insert" on public.lead_activity;
create policy "lead activity crm insert"
on public.lead_activity for insert to authenticated
with check (public.crm_can_access_lead(lead_id));

drop policy if exists "countries super admin all" on public.countries;
create policy "countries super admin all"
on public.countries for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "countries admin staff assigned read" on public.countries;
create policy "countries admin staff assigned read"
on public.countries for select to authenticated
using (public.is_admin_staff_for_country(id));

drop policy if exists "countries public signup read" on public.countries;
create policy "countries public signup read"
on public.countries for select to anon, authenticated
using (archived_at is null);

drop policy if exists "pricing plans public read" on public.pricing_plans;
create policy "pricing plans public read"
on public.pricing_plans for select to anon, authenticated
using (
  public_active
  or public.is_super_admin()
  or public.current_profile_role() = 'admin_staff'
);

drop policy if exists "pricing plans super admin all" on public.pricing_plans;
create policy "pricing plans super admin all"
on public.pricing_plans for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "admin staff country assignments super admin all" on public.admin_staff_country_assignments;
create policy "admin staff country assignments super admin all"
on public.admin_staff_country_assignments for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "admin staff country assignments own read" on public.admin_staff_country_assignments;
create policy "admin staff country assignments own read"
on public.admin_staff_country_assignments for select to authenticated
using (staff_profile_id = auth.uid());

drop policy if exists "landlord subscription admin notes super admin all" on public.landlord_subscription_admin_notes;
create policy "landlord subscription admin notes super admin all"
on public.landlord_subscription_admin_notes for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "landlord subscription admin notes admin staff all" on public.landlord_subscription_admin_notes;
create policy "landlord subscription admin notes admin staff all"
on public.landlord_subscription_admin_notes for all to authenticated
using (public.admin_staff_can_access_landlord(landlord_id))
with check (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "admin notes super admin all" on public.admin_notes;
create policy "admin notes super admin all"
on public.admin_notes for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "admin notes admin staff read" on public.admin_notes;
create policy "admin notes admin staff read"
on public.admin_notes for select to authenticated
using (
  public.current_profile_role() = 'admin_staff'
  and (created_by = auth.uid() or assigned_to = auth.uid())
);

drop policy if exists "admin notes admin staff insert" on public.admin_notes;
create policy "admin notes admin staff insert"
on public.admin_notes for insert to authenticated
with check (
  public.current_profile_role() = 'admin_staff'
  and created_by = auth.uid()
  and (
    (visibility = 'personal' and assigned_to is null)
    or (
      visibility = 'assigned'
      and (
        assigned_to = auth.uid()
        or public.is_super_admin_profile(assigned_to)
      )
    )
  )
);

drop policy if exists "admin notes admin staff update" on public.admin_notes;
create policy "admin notes admin staff update"
on public.admin_notes for update to authenticated
using (
  public.current_profile_role() = 'admin_staff'
  and (created_by = auth.uid() or assigned_to = auth.uid())
)
with check (
  public.current_profile_role() = 'admin_staff'
  and (
    created_by = auth.uid()
    or assigned_to = auth.uid()
    or public.is_super_admin_profile(assigned_to)
  )
  and (
    (visibility = 'personal' and assigned_to is null)
    or (
      visibility = 'assigned'
      and (
        assigned_to = auth.uid()
        or public.is_super_admin_profile(assigned_to)
      )
    )
  )
);

drop policy if exists "admin notes admin staff delete own" on public.admin_notes;
create policy "admin notes admin staff delete own"
on public.admin_notes for delete to authenticated
using (
  public.current_profile_role() = 'admin_staff'
  and created_by = auth.uid()
);

drop policy if exists "enquiries public insert" on public.enquiries;
create policy "enquiries public insert"
on public.enquiries for insert to anon, authenticated
with check (
  length(trim(full_name)) > 0
  and length(trim(email)) > 0
  and length(trim(country_name)) > 0
  and length(trim(message)) > 0
  and coalesce(status, 'new') = 'new'
  and coalesce(source, 'website') = 'website'
  and handled_by is null
  and handled_at is null
);

drop policy if exists "enquiries admin read" on public.enquiries;
create policy "enquiries admin read"
on public.enquiries for select to authenticated
using (public.can_access_enquiry(country_id, country_name));

drop policy if exists "enquiries admin update" on public.enquiries;
create policy "enquiries admin update"
on public.enquiries for update to authenticated
using (public.can_access_enquiry(country_id, country_name))
with check (public.can_access_enquiry(country_id, country_name));

drop policy if exists "enquiries super admin delete" on public.enquiries;
create policy "enquiries super admin delete"
on public.enquiries for delete to authenticated
using (public.is_super_admin());

drop policy if exists "profiles super admin all" on public.profiles;
create policy "profiles super admin all"
on public.profiles for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "profiles admin staff country read" on public.profiles;
create policy "profiles admin staff country read"
on public.profiles for select to authenticated
using (
  public.is_admin_staff_for_country(country_id)
  or (role = 'tenant' and public.admin_staff_can_access_landlord(landlord_id))
);

drop policy if exists "profiles admin staff country update" on public.profiles;
create policy "profiles admin staff country update"
on public.profiles for update to authenticated
using (
  role in ('landlord', 'staff', 'tenant', 'management_leader')
  and (
    public.is_admin_staff_for_country(country_id)
    or public.admin_staff_can_access_landlord(landlord_id)
  )
)
with check (
  role in ('landlord', 'staff', 'tenant', 'management_leader')
  and (
    public.is_admin_staff_for_country(country_id)
    or public.admin_staff_can_access_landlord(landlord_id)
  )
);

drop policy if exists "profiles own read" on public.profiles;
create policy "profiles own read"
on public.profiles for select to authenticated
using (id = auth.uid());

drop policy if exists "profiles own update" on public.profiles;
create policy "profiles own update"
on public.profiles for update to authenticated
using (id = auth.uid())
with check (id = auth.uid() and role = public.current_profile_role());

drop policy if exists "profiles landlord manages owned users" on public.profiles;
create policy "profiles landlord manages owned users"
on public.profiles for all to authenticated
using (landlord_id = auth.uid() and public.is_landlord())
with check (landlord_id = auth.uid() and public.is_landlord() and role in ('staff', 'tenant'));

drop policy if exists "profiles landlord reads related staff" on public.profiles;
create policy "profiles landlord reads related staff"
on public.profiles for select to authenticated
using (
  role = 'staff'
  and public.is_landlord()
  and (
    exists (
      select 1 from public.staff_permissions sp
      where sp.staff_profile_id = profiles.id
        and sp.landlord_id = auth.uid()
    )
    or exists (
      select 1 from public.staff_landlord_requests slr
      where slr.staff_profile_id = profiles.id
        and slr.landlord_id = auth.uid()
    )
  )
);

drop policy if exists "profiles staff reads approved landlords" on public.profiles;
create policy "profiles staff reads approved landlords"
on public.profiles for select to authenticated
using (
  role = 'landlord'
  and exists (
    select 1 from public.staff_permissions sp
    where sp.landlord_id = profiles.id
      and sp.staff_profile_id = auth.uid()
      and sp.status = 'approved'
  )
);

drop policy if exists "profiles landlord reads related management" on public.profiles;
create policy "profiles landlord reads related management"
on public.profiles for select to authenticated
using (
  role = 'management_leader'
  and public.is_landlord()
  and (
    exists (
      select 1 from public.management_landlord_permissions mlp
      where mlp.leader_profile_id = profiles.id
        and mlp.landlord_id = auth.uid()
    )
    or exists (
      select 1 from public.management_landlord_requests mlr
      where mlr.leader_profile_id = profiles.id
        and mlr.landlord_id = auth.uid()
    )
  )
);

drop policy if exists "profiles management reads approved landlords" on public.profiles;
create policy "profiles management reads approved landlords"
on public.profiles for select to authenticated
using (
  role = 'landlord'
  and exists (
    select 1 from public.management_landlord_permissions mlp
    where mlp.landlord_id = profiles.id
      and mlp.management_company_id = public.current_management_company_id()
      and mlp.status = 'approved'
  )
);

drop policy if exists "profiles management leader reads own staff" on public.profiles;
create policy "profiles management leader reads own staff"
on public.profiles for select to authenticated
using (
  role = 'management_staff'
  and exists (
    select 1
    from public.management_staff_permissions msp
    join public.management_companies mc on mc.id = msp.management_company_id
    where msp.staff_profile_id = profiles.id
      and mc.leader_profile_id = auth.uid()
      and mc.archived_at is null
  )
);

drop policy if exists "profiles invited users insert own profile" on public.profiles;
create policy "profiles invited users insert own profile"
on public.profiles for insert to authenticated
with check (
  id = auth.uid()
  and role in ('landlord', 'staff', 'tenant', 'management_leader', 'management_staff', 'admin_staff')
  and lower(email) = lower(coalesce(auth.jwt() ->> 'email', email))
  and public.profile_insert_allowed(email, role, landlord_id)
);

drop policy if exists "landlord subscriptions super admin all" on public.landlord_subscriptions;
create policy "landlord subscriptions super admin all"
on public.landlord_subscriptions for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "landlord subscriptions admin staff country all" on public.landlord_subscriptions;
create policy "landlord subscriptions admin staff country all"
on public.landlord_subscriptions for all to authenticated
using (
  public.is_admin_staff_for_country(country_id)
  or public.admin_staff_can_access_landlord(landlord_id)
)
with check (
  public.is_admin_staff_for_country(country_id)
  or public.admin_staff_can_access_landlord(landlord_id)
);

drop policy if exists "landlord subscriptions landlord read own" on public.landlord_subscriptions;
create policy "landlord subscriptions landlord read own"
on public.landlord_subscriptions for select to authenticated
using (landlord_id = auth.uid());

drop policy if exists "landlord subscriptions approved staff read assigned landlord" on public.landlord_subscriptions;
create policy "landlord subscriptions approved staff read assigned landlord"
on public.landlord_subscriptions for select to authenticated
using (
  exists (
    select 1
    from public.staff_permissions sp
    where sp.landlord_id = landlord_subscriptions.landlord_id
      and sp.staff_profile_id = auth.uid()
      and sp.status = 'approved'
  )
);

drop policy if exists "platform payments super admin all" on public.platform_payments;
create policy "platform payments super admin all"
on public.platform_payments for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "platform payments admin staff country all" on public.platform_payments;
drop policy if exists "platform payments admin staff country select" on public.platform_payments;
create policy "platform payments admin staff country select"
on public.platform_payments for select to authenticated
using (
  public.is_admin_staff_for_country(country_id)
  or public.admin_staff_can_access_landlord(landlord_id)
);

drop policy if exists "platform payments admin staff country insert" on public.platform_payments;
create policy "platform payments admin staff country insert"
on public.platform_payments for insert to authenticated
with check (
  public.is_admin_staff_for_country(country_id)
  or public.admin_staff_can_access_landlord(landlord_id)
);

drop policy if exists "partner payments super admin all" on public.partner_payments;
create policy "partner payments super admin all"
on public.partner_payments for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "partner payments ipm own" on public.partner_payments;
create policy "partner payments ipm own"
on public.partner_payments for all to authenticated
using (
  partner_type = 'ipm'
  and partner_staff_id = auth.uid()
  and exists (
    select 1 from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = partner_payments.landlord_id
      and sp.status = 'approved'
  )
)
with check (
  partner_type = 'ipm'
  and partner_staff_id = auth.uid()
  and recorded_by = auth.uid()
  and exists (
    select 1 from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = partner_payments.landlord_id
      and sp.status = 'approved'
  )
);

drop policy if exists "partner payments pmc own" on public.partner_payments;
create policy "partner payments pmc own"
on public.partner_payments for all to authenticated
using (
  partner_type = 'pmc'
  and (
    exists (
      select 1 from public.management_companies mc
      where mc.id = partner_payments.management_company_id
        and mc.leader_profile_id = auth.uid()
    )
    or exists (
      select 1 from public.management_staff_permissions msp
      where msp.management_company_id = partner_payments.management_company_id
        and msp.staff_profile_id = auth.uid()
        and msp.status = 'approved'
        and (msp.can_view_finance = true or msp.can_log_payments = true or msp.can_view_payments = true)
    )
  )
)
with check (
  partner_type = 'pmc'
  and recorded_by = auth.uid()
  and exists (
    select 1 from public.management_landlord_permissions mlp
    where mlp.management_company_id = partner_payments.management_company_id
      and mlp.landlord_id = partner_payments.landlord_id
      and mlp.status = 'approved'
  )
  and (
    exists (
      select 1 from public.management_companies mc
      where mc.id = partner_payments.management_company_id
        and mc.leader_profile_id = auth.uid()
    )
    or exists (
      select 1 from public.management_staff_permissions msp
      where msp.management_company_id = partner_payments.management_company_id
        and msp.staff_profile_id = auth.uid()
        and msp.status = 'approved'
        and (msp.can_view_finance = true or msp.can_log_payments = true or msp.can_view_payments = true)
    )
  )
);

drop policy if exists "partner reconciliations super admin all" on public.partner_reconciliations;
create policy "partner reconciliations super admin all"
on public.partner_reconciliations for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "partner reconciliations landlord read" on public.partner_reconciliations;
create policy "partner reconciliations landlord read"
on public.partner_reconciliations for select to authenticated
using (landlord_id = auth.uid());

drop policy if exists "partner reconciliations landlord review" on public.partner_reconciliations;
create policy "partner reconciliations landlord review"
on public.partner_reconciliations for update to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "partner reconciliations ipm own" on public.partner_reconciliations;
create policy "partner reconciliations ipm own"
on public.partner_reconciliations for all to authenticated
using (
  partner_type = 'ipm'
  and partner_staff_id = auth.uid()
  and exists (
    select 1 from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = partner_reconciliations.landlord_id
      and sp.status = 'approved'
  )
)
with check (
  partner_type = 'ipm'
  and partner_staff_id = auth.uid()
  and submitted_by = auth.uid()
  and exists (
    select 1 from public.staff_permissions sp
    where sp.staff_profile_id = auth.uid()
      and sp.landlord_id = partner_reconciliations.landlord_id
      and sp.status = 'approved'
  )
);

drop policy if exists "partner reconciliations pmc own" on public.partner_reconciliations;
create policy "partner reconciliations pmc own"
on public.partner_reconciliations for all to authenticated
using (
  partner_type = 'pmc'
  and exists (
    select 1 from public.management_landlord_permissions mlp
    where mlp.management_company_id = partner_reconciliations.management_company_id
      and mlp.landlord_id = partner_reconciliations.landlord_id
      and mlp.status = 'approved'
  )
  and (
    exists (
      select 1 from public.management_companies mc
      where mc.id = partner_reconciliations.management_company_id
        and mc.leader_profile_id = auth.uid()
    )
    or exists (
      select 1 from public.management_staff_permissions msp
      where msp.management_company_id = partner_reconciliations.management_company_id
        and msp.staff_profile_id = auth.uid()
        and msp.status = 'approved'
        and (msp.can_view_finance = true or msp.can_log_payments = true or msp.can_view_payments = true)
    )
  )
)
with check (
  partner_type = 'pmc'
  and submitted_by = auth.uid()
  and exists (
    select 1 from public.management_landlord_permissions mlp
    where mlp.management_company_id = partner_reconciliations.management_company_id
      and mlp.landlord_id = partner_reconciliations.landlord_id
      and mlp.status = 'approved'
  )
  and (
    exists (
      select 1 from public.management_companies mc
      where mc.id = partner_reconciliations.management_company_id
        and mc.leader_profile_id = auth.uid()
    )
    or exists (
      select 1 from public.management_staff_permissions msp
      where msp.management_company_id = partner_reconciliations.management_company_id
        and msp.staff_profile_id = auth.uid()
        and msp.status = 'approved'
        and (msp.can_view_finance = true or msp.can_log_payments = true or msp.can_view_payments = true)
    )
  )
);

drop policy if exists "invite tokens super admin manage landlord invites" on public.invite_tokens;
create policy "invite tokens super admin manage landlord invites"
on public.invite_tokens for all to authenticated
using (public.is_super_admin() and role = 'landlord')
with check (public.is_super_admin() and role = 'landlord' and landlord_id is null);

drop policy if exists "invite tokens super admin manage management invites" on public.invite_tokens;
create policy "invite tokens super admin manage management invites"
on public.invite_tokens for all to authenticated
using (public.is_super_admin() and role = 'management_leader')
with check (public.is_super_admin() and role = 'management_leader' and landlord_id is null);

drop policy if exists "invite tokens super admin manage freelancer staff invites" on public.invite_tokens;
create policy "invite tokens super admin manage freelancer staff invites"
on public.invite_tokens for all to authenticated
using (
  public.is_super_admin()
  and role = 'staff'
  and landlord_id is null
  and metadata ->> 'staff_type' = 'freelancer'
)
with check (
  public.is_super_admin()
  and role = 'staff'
  and landlord_id is null
  and metadata ->> 'staff_type' = 'freelancer'
  and country_id is not null
);

drop policy if exists "invite tokens super admin manage admin staff invites" on public.invite_tokens;
create policy "invite tokens super admin manage admin staff invites"
on public.invite_tokens for all to authenticated
using (public.is_super_admin() and role = 'admin_staff')
with check (public.is_super_admin() and role = 'admin_staff' and landlord_id is null and country_id is not null);

drop policy if exists "invite tokens admin staff manage country invites" on public.invite_tokens;
create policy "invite tokens admin staff manage country invites"
on public.invite_tokens for all to authenticated
using (
  public.is_admin_staff_for_country(country_id)
  and role in ('landlord', 'management_leader', 'staff')
  and (
    role <> 'staff'
    or (landlord_id is null and metadata ->> 'staff_type' = 'freelancer')
  )
)
with check (
  public.is_admin_staff_for_country(country_id)
  and landlord_id is null
  and role in ('landlord', 'management_leader', 'staff')
  and (
    role <> 'staff'
    or metadata ->> 'staff_type' = 'freelancer'
  )
);

drop policy if exists "invite tokens landlord manage owned invites" on public.invite_tokens;
create policy "invite tokens landlord manage owned invites"
on public.invite_tokens for all to authenticated
using (landlord_id = auth.uid() and public.is_landlord())
with check (
  landlord_id = auth.uid()
  and public.is_landlord()
  and (
    role = 'tenant'
    or (
      role = 'staff'
      and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
      and public.landlord_can_invite_personal_staff(auth.uid())
    )
  )
);

drop policy if exists "invite tokens management leader manage staff invites" on public.invite_tokens;
create policy "invite tokens management leader manage staff invites"
on public.invite_tokens for all to authenticated
using (
  role = 'management_staff'
  and exists (
    select 1
    from public.management_companies mc
    where mc.id::text = invite_tokens.metadata ->> 'management_company_id'
      and mc.leader_profile_id = auth.uid()
      and mc.archived_at is null
  )
)
with check (
  role = 'management_staff'
  and exists (
    select 1
    from public.management_companies mc
    where mc.id::text = invite_tokens.metadata ->> 'management_company_id'
      and mc.leader_profile_id = auth.uid()
      and mc.archived_at is null
  )
);

drop policy if exists "invite tokens invited user mark used" on public.invite_tokens;
create policy "invite tokens invited user mark used"
on public.invite_tokens for update to authenticated
using (
  lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  and used = false
  and expires_at > now()
)
with check (
  lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  and used = true
);

drop policy if exists "properties landlord all" on public.properties;
drop policy if exists "properties super admin read" on public.properties;
drop policy if exists "properties landlord select" on public.properties;
drop policy if exists "properties landlord insert" on public.properties;
drop policy if exists "properties landlord update" on public.properties;
drop policy if exists "properties landlord delete" on public.properties;
create policy "properties super admin read"
on public.properties for select to authenticated
using (public.current_profile_role() = 'super_admin');

drop policy if exists "properties admin staff country read" on public.properties;
create policy "properties admin staff country read"
on public.properties for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

create policy "properties landlord select"
on public.properties for select to authenticated
using (landlord_id = auth.uid());

create policy "properties landlord insert"
on public.properties for insert to authenticated
with check (landlord_id = auth.uid() and public.landlord_can_add_property(auth.uid()));

create policy "properties landlord update"
on public.properties for update to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

create policy "properties landlord delete"
on public.properties for delete to authenticated
using (landlord_id = auth.uid());

drop policy if exists "properties staff read scoped" on public.properties;
create policy "properties staff read scoped"
on public.properties for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_view_properties')
  and public.staff_can_access_property(id)
);

drop policy if exists "properties staff insert scoped" on public.properties;
create policy "properties staff insert scoped"
on public.properties for insert to authenticated
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_add_properties')
  and landlord_id = public.current_landlord_id()
  and public.landlord_can_add_property(landlord_id)
);

drop policy if exists "properties staff edit scoped" on public.properties;
create policy "properties staff edit scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_properties')
  and public.staff_can_access_property(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_properties')
  and landlord_id = public.current_landlord_id()
  and archived_at is null
);

drop policy if exists "properties staff archive scoped" on public.properties;
create policy "properties staff archive scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_archive_properties')
  and public.staff_can_access_property(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_archive_properties')
  and landlord_id = public.current_landlord_id()
  and archived_at is not null
);

drop policy if exists "properties management read scoped" on public.properties;
create policy "properties management read scoped"
on public.properties for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_properties')
  and public.management_can_access_property(id)
);

drop policy if exists "properties management insert scoped" on public.properties;
create policy "properties management insert scoped"
on public.properties for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_properties')
  and public.landlord_can_add_property(landlord_id)
  and exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = public.current_management_company_id()
      and mlp.landlord_id = properties.landlord_id
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
  )
);

drop policy if exists "properties management edit scoped" on public.properties;
create policy "properties management edit scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties')
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties')
  and public.management_can_access_property(id)
  and archived_at is null
);

drop policy if exists "properties management archive scoped" on public.properties;
create policy "properties management archive scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties')
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties')
  and public.management_can_access_property(id)
  and archived_at is not null
);

drop policy if exists "properties tenant read own" on public.properties;
create policy "properties tenant read own"
on public.properties for select to authenticated
using (public.tenant_can_access_property(id));

drop policy if exists "units landlord all" on public.units;
drop policy if exists "units super admin read" on public.units;
create policy "units super admin read"
on public.units for select to authenticated
using (public.is_super_admin());

drop policy if exists "units admin staff country read" on public.units;
create policy "units admin staff country read"
on public.units for select to authenticated
using (public.admin_staff_can_access_unit(id));

create policy "units landlord all"
on public.units for all to authenticated
using (
  exists (select 1 from public.properties p where p.id = property_id and p.landlord_id = auth.uid())
)
with check (
  exists (select 1 from public.properties p where p.id = property_id and p.landlord_id = auth.uid())
);

drop policy if exists "units staff read scoped" on public.units;
create policy "units staff read scoped"
on public.units for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_view_units')
  and public.staff_can_access_unit(id)
);

drop policy if exists "units staff insert scoped" on public.units;
create policy "units staff insert scoped"
on public.units for insert to authenticated
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_add_units')
  and public.staff_can_access_property(property_id)
);

drop policy if exists "units staff edit scoped" on public.units;
create policy "units staff edit scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_units')
  and public.staff_can_access_unit(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_units')
  and public.staff_can_access_property(property_id)
  and archived_at is null
);

drop policy if exists "units staff mark vacant scoped" on public.units;
create policy "units staff mark vacant scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_mark_units_vacant')
  and public.staff_can_access_unit(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_mark_units_vacant')
  and public.staff_can_access_property(property_id)
  and status = 'vacant'
  and archived_at is null
);

drop policy if exists "units staff archive scoped" on public.units;
create policy "units staff archive scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_archive_units')
  and public.staff_can_access_unit(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_archive_units')
  and public.staff_can_access_property(property_id)
  and archived_at is not null
);

drop policy if exists "units management read scoped" on public.units;
create policy "units management read scoped"
on public.units for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_units')
  and public.management_can_access_unit(id)
);

drop policy if exists "units management insert scoped" on public.units;
create policy "units management insert scoped"
on public.units for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_units')
  and public.management_can_access_property(property_id)
);

drop policy if exists "units management edit scoped" on public.units;
create policy "units management edit scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units')
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units')
  and public.management_can_access_property(property_id)
  and archived_at is null
);

drop policy if exists "units management mark vacant scoped" on public.units;
create policy "units management mark vacant scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant')
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant')
  and public.management_can_access_property(property_id)
  and status = 'vacant'
  and archived_at is null
);

drop policy if exists "units management archive scoped" on public.units;
create policy "units management archive scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units')
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units')
  and public.management_can_access_property(property_id)
  and archived_at is not null
);

drop policy if exists "units tenant read own" on public.units;
create policy "units tenant read own"
on public.units for select to authenticated
using (
  exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.unit_id = units.id
      and t.profile_id = auth.uid()
  )
);

drop policy if exists "staff permissions landlord all" on public.staff_permissions;
create policy "staff permissions landlord all"
on public.staff_permissions for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "staff permissions super admin all" on public.staff_permissions;
create policy "staff permissions super admin all"
on public.staff_permissions for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "staff permissions admin staff country read" on public.staff_permissions;
create policy "staff permissions admin staff country read"
on public.staff_permissions for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "staff permissions staff read own" on public.staff_permissions;
create policy "staff permissions staff read own"
on public.staff_permissions for select to authenticated
using (staff_profile_id = auth.uid());

drop policy if exists "staff requests landlord all" on public.staff_landlord_requests;
create policy "staff requests landlord all"
on public.staff_landlord_requests for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "staff requests staff read own" on public.staff_landlord_requests;
create policy "staff requests staff read own"
on public.staff_landlord_requests for select to authenticated
using (staff_profile_id = auth.uid());

drop policy if exists "staff requests staff insert own" on public.staff_landlord_requests;
create policy "staff requests staff insert own"
on public.staff_landlord_requests for insert to authenticated
with check (staff_profile_id = auth.uid());

drop policy if exists "staff requests super admin all" on public.staff_landlord_requests;
create policy "staff requests super admin all"
on public.staff_landlord_requests for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "staff requests admin staff country read" on public.staff_landlord_requests;
create policy "staff requests admin staff country read"
on public.staff_landlord_requests for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "staff permissions invited staff insert own" on public.staff_permissions;
create policy "staff permissions invited staff insert own"
on public.staff_permissions for insert to authenticated
with check (
  staff_profile_id = auth.uid()
  and landlord_id = public.current_landlord_id()
  and public.staff_permission_insert_allowed(
    landlord_id,
    all_properties,
    property_ids,
    can_view_tenants,
    can_manage_maintenance,
    can_view_payments,
    can_verify_payments,
    can_manage_leases
  )
);

drop policy if exists "management companies super admin all" on public.management_companies;
create policy "management companies super admin all"
on public.management_companies for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "management companies admin staff country all" on public.management_companies;
create policy "management companies admin staff country all"
on public.management_companies for all to authenticated
using (public.is_admin_staff_for_country(country_id))
with check (public.is_admin_staff_for_country(country_id));

drop policy if exists "management companies leader read own" on public.management_companies;
create policy "management companies leader read own"
on public.management_companies for select to authenticated
using (leader_profile_id = auth.uid());

drop policy if exists "management companies landlord read related" on public.management_companies;
create policy "management companies landlord read related"
on public.management_companies for select to authenticated
using (
  public.is_landlord()
  and (
    exists (
      select 1 from public.management_landlord_permissions mlp
      where mlp.management_company_id = management_companies.id
        and mlp.landlord_id = auth.uid()
    )
    or exists (
      select 1 from public.management_landlord_requests mlr
      where mlr.management_company_id = management_companies.id
        and mlr.landlord_id = auth.uid()
    )
  )
);

drop policy if exists "management companies staff read own" on public.management_companies;
create policy "management companies staff read own"
on public.management_companies for select to authenticated
using (public.is_management_staff_for_company(id));

drop policy if exists "management requests leader all own" on public.management_landlord_requests;
create policy "management requests leader all own"
on public.management_landlord_requests for all to authenticated
using (leader_profile_id = auth.uid())
with check (leader_profile_id = auth.uid());

drop policy if exists "management requests landlord all own" on public.management_landlord_requests;
create policy "management requests landlord all own"
on public.management_landlord_requests for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "management requests super admin all" on public.management_landlord_requests;
create policy "management requests super admin all"
on public.management_landlord_requests for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "management requests admin staff country read" on public.management_landlord_requests;
create policy "management requests admin staff country read"
on public.management_landlord_requests for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "management permissions landlord all own" on public.management_landlord_permissions;
create policy "management permissions landlord all own"
on public.management_landlord_permissions for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "management permissions leader read own" on public.management_landlord_permissions;
create policy "management permissions leader read own"
on public.management_landlord_permissions for select to authenticated
using (leader_profile_id = auth.uid() or management_company_id = public.current_management_company_id());

drop policy if exists "management permissions super admin all" on public.management_landlord_permissions;
create policy "management permissions super admin all"
on public.management_landlord_permissions for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "management permissions admin staff country read" on public.management_landlord_permissions;
create policy "management permissions admin staff country read"
on public.management_landlord_permissions for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "management staff permissions leader all own" on public.management_staff_permissions;
create policy "management staff permissions leader all own"
on public.management_staff_permissions for all to authenticated
using (public.is_management_leader_for_company(management_company_id))
with check (public.is_management_leader_for_company(management_company_id));

drop policy if exists "management staff permissions staff read own" on public.management_staff_permissions;
create policy "management staff permissions staff read own"
on public.management_staff_permissions for select to authenticated
using (staff_profile_id = auth.uid());

drop policy if exists "management staff permissions invited staff insert own" on public.management_staff_permissions;
create policy "management staff permissions invited staff insert own"
on public.management_staff_permissions for insert to authenticated
with check (
  staff_profile_id = auth.uid()
  and public.current_profile_role() = 'management_staff'
  and public.management_staff_permission_insert_allowed(
    management_company_id,
    (select p.landlord_id from public.profiles p where p.id = auth.uid()),
    all_properties,
    property_ids,
    can_view_tenants,
    can_manage_maintenance,
    can_view_payments,
    can_verify_payments,
    can_manage_leases
  )
);

drop policy if exists "management staff permissions super admin read" on public.management_staff_permissions;
create policy "management staff permissions super admin read"
on public.management_staff_permissions for select to authenticated
using (public.is_super_admin());

drop policy if exists "management staff permissions admin staff country read" on public.management_staff_permissions;
create policy "management staff permissions admin staff country read"
on public.management_staff_permissions for select to authenticated
using (
  exists (
    select 1
    from public.management_companies mc
    where mc.id = management_staff_permissions.management_company_id
      and public.is_admin_staff_for_country(mc.country_id)
  )
);

drop policy if exists "tenants landlord all" on public.tenants;
create policy "tenants landlord all"
on public.tenants for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "tenants super admin read" on public.tenants;
drop policy if exists "tenants super admin all" on public.tenants;
create policy "tenants super admin all"
on public.tenants for all to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists "tenants admin staff country read" on public.tenants;
drop policy if exists "tenants admin staff country all" on public.tenants;
create policy "tenants admin staff country all"
on public.tenants for all to authenticated
using (public.admin_staff_can_access_landlord(landlord_id))
with check (public.admin_staff_can_access_landlord(landlord_id));

drop policy if exists "tenants staff read scoped" on public.tenants;
create policy "tenants staff read scoped"
on public.tenants for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_view_tenants')
  and public.staff_can_access_tenant(id)
);

drop policy if exists "tenants management read scoped" on public.tenants;
create policy "tenants management read scoped"
on public.tenants for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_tenants')
  and public.management_can_access_tenant(id)
);

drop policy if exists "tenants staff edit scoped" on public.tenants;
create policy "tenants staff edit scoped"
on public.tenants for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_tenants')
  and landlord_id = public.current_landlord_id()
  and public.staff_can_access_tenant(id)
  and archived_at is null
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_edit_tenants')
  and landlord_id = public.current_landlord_id()
  and public.staff_can_access_tenant(id)
  and archived_at is null
);

drop policy if exists "tenants management edit scoped" on public.tenants;
create policy "tenants management edit scoped"
on public.tenants for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants')
  and public.management_can_access_tenant(id)
  and archived_at is null
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants')
  and public.management_can_access_tenant(id)
  and archived_at is null
);

drop policy if exists "tenants tenant read own" on public.tenants;
create policy "tenants tenant read own"
on public.tenants for select to authenticated
using (
  profile_id = auth.uid()
  and invite_accepted = true
  and archived_at is null
);

drop policy if exists "tenants invited tenant link own row" on public.tenants;
create policy "tenants invited tenant link own row"
on public.tenants for update to authenticated
using (
  lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  and public.tenant_link_allowed(id, landlord_id, email)
)
with check (
  profile_id = auth.uid()
  and invite_accepted = true
  and public.tenant_link_allowed(id, landlord_id, email)
);

drop policy if exists "leases landlord all" on public.leases;
drop policy if exists "leases super admin read" on public.leases;
create policy "leases super admin read"
on public.leases for select to authenticated
using (public.is_super_admin());

drop policy if exists "leases admin staff country read" on public.leases;
create policy "leases admin staff country read"
on public.leases for select to authenticated
using (public.admin_staff_can_access_landlord(landlord_id));

create policy "leases landlord all"
on public.leases for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "leases staff read scoped" on public.leases;
create policy "leases staff read scoped"
on public.leases for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_can_access_lease(id)
  and (
    public.staff_permission_flag('can_view_leases')
    or public.staff_permission_flag('can_manage_leases')
    or public.staff_permission_flag('can_view_tenants')
    or public.staff_permission_flag('can_view_payments')
  )
);

drop policy if exists "leases management read scoped" on public.leases;
create policy "leases management read scoped"
on public.leases for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_lease(id)
  and (
    public.management_permission_flag('can_view_leases')
    or public.management_permission_flag('can_view_tenants')
    or public.management_permission_flag('can_view_payments')
  )
);

drop policy if exists "leases staff manage scoped" on public.leases;
drop policy if exists "leases staff insert scoped" on public.leases;
drop policy if exists "leases staff update scoped" on public.leases;
create policy "leases staff insert scoped"
on public.leases for insert to authenticated
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_create_leases')
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
);

drop policy if exists "leases management insert scoped" on public.leases;
create policy "leases management insert scoped"
on public.leases for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_leases')
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management update scoped" on public.leases;
create policy "leases management update scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases')
    or public.management_permission_flag('can_terminate_leases')
    or public.management_permission_flag('can_upload_lease_documents')
    or public.management_permission_flag('can_mark_units_vacant')
  )
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases')
    or public.management_permission_flag('can_terminate_leases')
    or public.management_permission_flag('can_upload_lease_documents')
    or public.management_permission_flag('can_mark_units_vacant')
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management mark unit vacant scoped" on public.leases;
create policy "leases management mark unit vacant scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant')
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant')
  and public.management_can_access_unit(unit_id)
  and status = 'terminated'
);

create policy "leases staff update scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and (
    public.staff_permission_flag('can_edit_leases')
    or public.staff_permission_flag('can_terminate_leases')
    or public.staff_permission_flag('can_upload_lease_documents')
    or public.staff_permission_flag('can_mark_units_vacant')
  )
  and public.staff_can_access_lease(id)
)
with check (
  public.current_profile_role() = 'staff'
  and (
    public.staff_permission_flag('can_edit_leases')
    or public.staff_permission_flag('can_terminate_leases')
    or public.staff_permission_flag('can_upload_lease_documents')
    or public.staff_permission_flag('can_mark_units_vacant')
  )
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
);

drop policy if exists "leases staff mark unit vacant scoped" on public.leases;
create policy "leases staff mark unit vacant scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_mark_units_vacant')
  and public.staff_can_access_lease(id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_mark_units_vacant')
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
  and status = 'terminated'
);

drop policy if exists "leases tenant read own" on public.leases;
create policy "leases tenant read own"
on public.leases for select to authenticated
using (
  exists (
    select 1 from public.tenants t
    where t.id = tenant_id and t.profile_id = auth.uid()
  )
);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lease-documents', 'lease-documents', false, 20971520, array['application/pdf']::text[])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'tenant-documents',
  'tenant-documents',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'payment-proofs',
  'payment-proofs',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'maintenance-photos',
  'maintenance-photos',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'inspection-files',
  'inspection-files',
  false,
  52428800,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'video/mp4', 'video/webm', 'application/pdf']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'listing-photos',
  'listing-photos',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "listing photos public read" on storage.objects;

drop policy if exists "listing photos insert own" on storage.objects;
create policy "listing photos insert own"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

drop policy if exists "listing photos update own" on storage.objects;
create policy "listing photos update own"
on storage.objects for update to authenticated
using (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
)
with check (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

drop policy if exists "listing photos delete own" on storage.objects;
create policy "listing photos delete own"
on storage.objects for delete to authenticated
using (
  bucket_id = 'listing-photos'
  and public.can_manage_listing_photo(name)
);

drop policy if exists "lease documents read scoped" on storage.objects;
create policy "lease documents read scoped"
on storage.objects for select to authenticated
using (
  bucket_id = 'lease-documents'
  and public.can_read_lease_document(name)
);

drop policy if exists "lease documents insert scoped" on storage.objects;
create policy "lease documents insert scoped"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'lease-documents'
  and public.can_manage_lease_document(name)
);

drop policy if exists "lease documents update scoped" on storage.objects;
create policy "lease documents update scoped"
on storage.objects for update to authenticated
using (
  bucket_id = 'lease-documents'
  and public.can_manage_lease_document(name)
)
with check (
  bucket_id = 'lease-documents'
  and public.can_manage_lease_document(name)
);

drop policy if exists "lease documents delete scoped" on storage.objects;
create policy "lease documents delete scoped"
on storage.objects for delete to authenticated
using (
  bucket_id = 'lease-documents'
  and public.can_manage_lease_document(name)
);

drop policy if exists "tenant documents files read scoped" on storage.objects;
create policy "tenant documents files read scoped"
on storage.objects for select to authenticated
using (
  bucket_id = 'tenant-documents'
  and public.can_read_tenant_document(name)
);

drop policy if exists "tenant documents files insert scoped" on storage.objects;
create policy "tenant documents files insert scoped"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'tenant-documents'
  and public.can_manage_tenant_document(name)
);

drop policy if exists "tenant documents files update scoped" on storage.objects;
create policy "tenant documents files update scoped"
on storage.objects for update to authenticated
using (
  bucket_id = 'tenant-documents'
  and public.can_manage_tenant_document(name)
)
with check (
  bucket_id = 'tenant-documents'
  and public.can_manage_tenant_document(name)
);

drop policy if exists "tenant documents files delete scoped" on storage.objects;
create policy "tenant documents files delete scoped"
on storage.objects for delete to authenticated
using (
  bucket_id = 'tenant-documents'
  and public.can_manage_tenant_document(name)
);

drop policy if exists "payment proofs read scoped" on storage.objects;
create policy "payment proofs read scoped"
on storage.objects for select to authenticated
using (
  bucket_id = 'payment-proofs'
  and public.can_read_payment_proof(name)
);

drop policy if exists "payment proofs insert scoped" on storage.objects;
create policy "payment proofs insert scoped"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'payment-proofs'
  and public.can_manage_payment_proof(name)
);

drop policy if exists "payment proofs update scoped" on storage.objects;
create policy "payment proofs update scoped"
on storage.objects for update to authenticated
using (
  bucket_id = 'payment-proofs'
  and public.can_manage_payment_proof(name)
)
with check (
  bucket_id = 'payment-proofs'
  and public.can_manage_payment_proof(name)
);

drop policy if exists "payment proofs delete scoped" on storage.objects;
create policy "payment proofs delete scoped"
on storage.objects for delete to authenticated
using (
  bucket_id = 'payment-proofs'
  and public.can_manage_payment_proof(name)
);

drop policy if exists "maintenance photos read scoped" on storage.objects;
create policy "maintenance photos read scoped"
on storage.objects for select to authenticated
using (
  bucket_id = 'maintenance-photos'
  and public.can_read_maintenance_photo(name)
);

drop policy if exists "maintenance photos insert scoped" on storage.objects;
create policy "maintenance photos insert scoped"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'maintenance-photos'
  and public.can_manage_maintenance_photo(name)
);

drop policy if exists "maintenance photos update scoped" on storage.objects;
create policy "maintenance photos update scoped"
on storage.objects for update to authenticated
using (
  bucket_id = 'maintenance-photos'
  and public.can_manage_maintenance_photo(name)
)
with check (
  bucket_id = 'maintenance-photos'
  and public.can_manage_maintenance_photo(name)
);

drop policy if exists "maintenance photos delete scoped" on storage.objects;
create policy "maintenance photos delete scoped"
on storage.objects for delete to authenticated
using (
  bucket_id = 'maintenance-photos'
  and public.can_manage_maintenance_photo(name)
);

drop policy if exists "inspection files read scoped" on storage.objects;
create policy "inspection files read scoped"
on storage.objects for select to authenticated
using (
  bucket_id = 'inspection-files'
  and public.can_read_inspection_file(name)
);

drop policy if exists "inspection files insert scoped" on storage.objects;
create policy "inspection files insert scoped"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'inspection-files'
  and public.can_manage_inspection_file(name)
);

drop policy if exists "inspection files update scoped" on storage.objects;
create policy "inspection files update scoped"
on storage.objects for update to authenticated
using (
  bucket_id = 'inspection-files'
  and public.can_manage_inspection_file(name)
)
with check (
  bucket_id = 'inspection-files'
  and public.can_manage_inspection_file(name)
);

drop policy if exists "inspection files delete scoped" on storage.objects;
create policy "inspection files delete scoped"
on storage.objects for delete to authenticated
using (
  bucket_id = 'inspection-files'
  and public.can_manage_inspection_file(name)
);

drop policy if exists "payment submissions landlord all" on public.payment_submissions;
create policy "payment submissions landlord all"
on public.payment_submissions for all to authenticated
using (
  exists (select 1 from public.leases l where l.id = lease_id and l.landlord_id = auth.uid())
)
with check (
  exists (select 1 from public.leases l where l.id = lease_id and l.landlord_id = auth.uid())
);

drop policy if exists "payment submissions staff read scoped" on public.payment_submissions;
create policy "payment submissions staff read scoped"
on public.payment_submissions for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
  and public.staff_can_access_lease(lease_id)
);

drop policy if exists "payment submissions staff verify scoped" on public.payment_submissions;
create policy "payment submissions staff verify scoped"
on public.payment_submissions for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_verify_payments')
  and public.staff_can_access_lease(lease_id)
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_verify_payments')
  and public.staff_can_access_lease(lease_id)
);

drop policy if exists "payment submissions management read scoped" on public.payment_submissions;
create policy "payment submissions management read scoped"
on public.payment_submissions for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments') or public.management_permission_flag('can_verify_payments'))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payment submissions management verify scoped" on public.payment_submissions;
create policy "payment submissions management verify scoped"
on public.payment_submissions for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments')
  and public.management_can_access_lease(lease_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments')
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payment submissions tenant own" on public.payment_submissions;
create policy "payment submissions tenant own"
on public.payment_submissions for select to authenticated
using (
  exists (select 1 from public.tenants t where t.id = tenant_id and t.profile_id = auth.uid())
);

drop policy if exists "payment submissions tenant insert own" on public.payment_submissions;
create policy "payment submissions tenant insert own"
on public.payment_submissions for insert to authenticated
with check (
  status = 'pending'
  and exists (select 1 from public.tenants t where t.id = tenant_id and t.profile_id = auth.uid())
  and exists (
    select 1 from public.leases l
    where l.id = lease_id and l.tenant_id = tenant_id and l.status = 'active'
  )
);

drop policy if exists "payments landlord all" on public.payments;
create policy "payments landlord all"
on public.payments for all to authenticated
using (
  exists (select 1 from public.leases l where l.id = lease_id and l.landlord_id = auth.uid())
)
with check (
  recorded_by = auth.uid()
  and exists (select 1 from public.leases l where l.id = lease_id and l.landlord_id = auth.uid())
);

drop policy if exists "payments staff read scoped" on public.payments;
create policy "payments staff read scoped"
on public.payments for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
  and public.staff_can_access_lease(lease_id)
);

drop policy if exists "payments staff insert scoped" on public.payments;
create policy "payments staff insert scoped"
on public.payments for insert to authenticated
with check (
  recorded_by = auth.uid()
  and public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_verify_payments')
  and public.staff_can_access_lease(lease_id)
);

drop policy if exists "payments management read scoped" on public.payments;
create policy "payments management read scoped"
on public.payments for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments') or public.management_permission_flag('can_verify_payments'))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management insert scoped" on public.payments;
create policy "payments management insert scoped"
on public.payments for insert to authenticated
with check (
  recorded_by = auth.uid()
  and public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments')
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments tenant read own" on public.payments;
create policy "payments tenant read own"
on public.payments for select to authenticated
using (
  exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = lease_id
      and t.profile_id = auth.uid()
  )
);

drop policy if exists "lease charges read scoped" on public.lease_charges;
create policy "lease charges read scoped"
on public.lease_charges for select to authenticated
using (public.current_user_can_access_lease_finance(lease_id));

drop policy if exists "lease charges manage scoped" on public.lease_charges;
create policy "lease charges manage scoped"
on public.lease_charges for all to authenticated
using (public.current_user_can_manage_lease_finance(lease_id))
with check (public.current_user_can_manage_lease_finance(lease_id));

drop policy if exists "payment allocations read scoped" on public.payment_allocations;
create policy "payment allocations read scoped"
on public.payment_allocations for select to authenticated
using (
  exists (
    select 1
    from public.lease_charges lc
    where lc.id = charge_id
      and public.current_user_can_access_lease_finance(lc.lease_id)
  )
);

drop policy if exists "payment allocations manage scoped" on public.payment_allocations;
create policy "payment allocations manage scoped"
on public.payment_allocations for all to authenticated
using (
  exists (
    select 1
    from public.lease_charges lc
    where lc.id = charge_id
      and public.current_user_can_manage_lease_finance(lc.lease_id)
  )
)
with check (
  exists (
    select 1
    from public.lease_charges lc
    where lc.id = charge_id
      and public.current_user_can_manage_lease_finance(lc.lease_id)
  )
);

drop policy if exists "lease ledger entries read scoped" on public.lease_ledger_entries;
create policy "lease ledger entries read scoped"
on public.lease_ledger_entries for select to authenticated
using (
  public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or landlord_id = auth.uid()
  or (lease_id is not null and public.current_user_can_access_lease_finance(lease_id))
);

drop policy if exists "lease ledger entries insert scoped" on public.lease_ledger_entries;
create policy "lease ledger entries insert scoped"
on public.lease_ledger_entries for insert to authenticated
with check (
  public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or landlord_id = auth.uid()
  or (lease_id is not null and public.current_user_can_manage_lease_finance(lease_id))
);

drop policy if exists "finance audit events read scoped" on public.finance_audit_events;
create policy "finance audit events read scoped"
on public.finance_audit_events for select to authenticated
using (
  public.is_super_admin()
  or (landlord_id is not null and public.admin_staff_can_access_landlord(landlord_id))
  or landlord_id = auth.uid()
  or (lease_id is not null and public.current_user_can_access_lease_finance(lease_id))
);

drop policy if exists "maintenance landlord all" on public.maintenance_requests;
create policy "maintenance landlord all"
on public.maintenance_requests for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "maintenance staff manage scoped" on public.maintenance_requests;
drop policy if exists "maintenance staff read scoped" on public.maintenance_requests;
drop policy if exists "maintenance staff insert scoped" on public.maintenance_requests;
drop policy if exists "maintenance staff update scoped" on public.maintenance_requests;
create policy "maintenance staff read scoped"
on public.maintenance_requests for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and (
    public.staff_permission_flag('can_manage_maintenance')
    or public.staff_permission_flag('can_create_maintenance')
    or public.staff_permission_flag('can_assign_maintenance')
    or public.staff_permission_flag('can_add_resolution_notes')
  )
  and public.staff_can_access_unit(unit_id)
);

create policy "maintenance staff insert scoped"
on public.maintenance_requests for insert to authenticated
with check (
  public.current_profile_role() = 'staff'
  and public.staff_permission_flag('can_create_maintenance')
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
);

create policy "maintenance staff update scoped"
on public.maintenance_requests for update to authenticated
using (
  public.current_profile_role() = 'staff'
  and (
    public.staff_permission_flag('can_assign_maintenance')
    or public.staff_permission_flag('can_add_resolution_notes')
  )
  and public.staff_can_access_unit(unit_id)
)
with check (
  public.current_profile_role() = 'staff'
  and (
    public.staff_permission_flag('can_assign_maintenance')
    or public.staff_permission_flag('can_add_resolution_notes')
  )
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
);

drop policy if exists "maintenance management read scoped" on public.maintenance_requests;
create policy "maintenance management read scoped"
on public.maintenance_requests for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_manage_maintenance')
    or public.management_permission_flag('can_create_maintenance')
    or public.management_permission_flag('can_assign_maintenance')
    or public.management_permission_flag('can_add_resolution_notes')
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management insert scoped" on public.maintenance_requests;
create policy "maintenance management insert scoped"
on public.maintenance_requests for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_maintenance')
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management update scoped" on public.maintenance_requests;
create policy "maintenance management update scoped"
on public.maintenance_requests for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance')
    or public.management_permission_flag('can_add_resolution_notes')
  )
  and public.management_can_access_unit(unit_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance')
    or public.management_permission_flag('can_add_resolution_notes')
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance tenant read own" on public.maintenance_requests;
create policy "maintenance tenant read own"
on public.maintenance_requests for select to authenticated
using (submitted_by_profile_id = auth.uid());

drop policy if exists "maintenance tenant insert own" on public.maintenance_requests;
create policy "maintenance tenant insert own"
on public.maintenance_requests for insert to authenticated
with check (
  submitted_by_profile_id = auth.uid()
  and exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = lease_id
      and l.unit_id = unit_id
      and t.profile_id = auth.uid()
      and l.status = 'active'
      and l.landlord_id = maintenance_requests.landlord_id
  )
);

drop policy if exists "maintenance quotes landlord all" on public.maintenance_quotes;
create policy "maintenance quotes landlord all"
on public.maintenance_quotes for all to authenticated
using (landlord_id = auth.uid())
with check (landlord_id = auth.uid());

drop policy if exists "maintenance quotes staff scoped" on public.maintenance_quotes;
create policy "maintenance quotes staff scoped"
on public.maintenance_quotes for all to authenticated
using (
  public.current_profile_role() = 'staff'
  and public.staff_can_access_unit(unit_id)
  and (
    public.staff_permission_flag('can_create_maintenance')
    or public.staff_permission_flag('can_assign_maintenance')
    or public.staff_permission_flag('can_add_resolution_notes')
  )
)
with check (
  public.current_profile_role() = 'staff'
  and public.staff_can_access_unit(unit_id)
  and landlord_id = public.current_landlord_id()
  and (
    public.staff_permission_flag('can_create_maintenance')
    or public.staff_permission_flag('can_assign_maintenance')
    or public.staff_permission_flag('can_add_resolution_notes')
  )
);

drop policy if exists "maintenance quotes management scoped" on public.maintenance_quotes;
create policy "maintenance quotes management scoped"
on public.maintenance_quotes for all to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance')
    or public.management_permission_flag('can_assign_maintenance')
    or public.management_permission_flag('can_add_resolution_notes')
  )
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance')
    or public.management_permission_flag('can_assign_maintenance')
    or public.management_permission_flag('can_add_resolution_notes')
  )
);

drop policy if exists "maintenance quotes tenant read own" on public.maintenance_quotes;
create policy "maintenance quotes tenant read own"
on public.maintenance_quotes for select to authenticated
using (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_quotes.maintenance_request_id
      and mr.submitted_by_profile_id = auth.uid()
  )
);

drop policy if exists "maintenance activity landlord read" on public.maintenance_activity;
create policy "maintenance activity landlord read"
on public.maintenance_activity for select to authenticated
using (landlord_id = auth.uid());

drop policy if exists "maintenance activity staff read scoped" on public.maintenance_activity;
create policy "maintenance activity staff read scoped"
on public.maintenance_activity for select to authenticated
using (
  public.current_profile_role() = 'staff'
  and exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and public.staff_can_access_unit(mr.unit_id)
      and (
        public.staff_permission_flag('can_manage_maintenance')
        or public.staff_permission_flag('can_create_maintenance')
        or public.staff_permission_flag('can_assign_maintenance')
        or public.staff_permission_flag('can_add_resolution_notes')
      )
  )
);

drop policy if exists "maintenance activity management read scoped" on public.maintenance_activity;
create policy "maintenance activity management read scoped"
on public.maintenance_activity for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and public.management_can_access_unit(mr.unit_id)
      and (
        public.management_permission_flag('can_manage_maintenance')
        or public.management_permission_flag('can_create_maintenance')
        or public.management_permission_flag('can_assign_maintenance')
        or public.management_permission_flag('can_add_resolution_notes')
      )
  )
);

drop policy if exists "maintenance activity tenant read own" on public.maintenance_activity;
create policy "maintenance activity tenant read own"
on public.maintenance_activity for select to authenticated
using (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and mr.submitted_by_profile_id = auth.uid()
  )
);

drop policy if exists "maintenance activity insert for scoped request" on public.maintenance_activity;
create policy "maintenance activity insert for scoped request"
on public.maintenance_activity for insert to authenticated
with check (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and (
        mr.landlord_id = auth.uid()
        or mr.submitted_by_profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(mr.unit_id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(mr.unit_id)
          and (
            public.management_permission_flag('can_manage_maintenance')
            or public.management_permission_flag('can_create_maintenance')
            or public.management_permission_flag('can_assign_maintenance')
            or public.management_permission_flag('can_add_resolution_notes')
          )
        )
      )
  )
);

drop policy if exists "property inspections read scoped" on public.property_inspections;
create policy "property inspections read scoped"
on public.property_inspections for select to authenticated
using (public.can_access_inspection(id));

drop policy if exists "property inspections insert scoped" on public.property_inspections;
-- Inspection ownership is derived by save_property_inspection(); direct browser
-- inserts remain denied because no authenticated INSERT policy is created.

drop policy if exists "property inspections update scoped" on public.property_inspections;
-- Inspection updates and locking use security-definer RPCs that derive trusted
-- relationships and actor IDs. No authenticated UPDATE policy is created.

drop policy if exists "property inspections delete scoped" on public.property_inspections;
create policy "property inspections delete scoped"
on public.property_inspections for delete to authenticated
using (
  status <> 'locked'
  and public.can_manage_inspection(id)
);

drop policy if exists "inspection files read scoped" on public.inspection_files;
create policy "inspection files read scoped"
on public.inspection_files for select to authenticated
using (public.can_access_inspection(inspection_id));

drop policy if exists "inspection files insert scoped" on public.inspection_files;
-- File metadata is derived by register_inspection_file(); direct inserts denied.

drop policy if exists "inspection files update scoped" on public.inspection_files;
-- No direct authenticated metadata updates are permitted.

drop policy if exists "inspection files delete scoped" on public.inspection_files;
create policy "inspection files delete scoped"
on public.inspection_files for delete to authenticated
using (public.can_manage_inspection(inspection_id));

drop policy if exists "tenant applications read scoped" on public.tenant_applications;
create policy "tenant applications read scoped"
on public.tenant_applications for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_applications.tenant_id
      and t.profile_id = auth.uid()
  )
  or (property_id is not null and public.staff_can_access_property(property_id))
  or (property_id is not null and public.management_can_access_property(property_id))
);

drop policy if exists "tenant applications manage scoped" on public.tenant_applications;
create policy "tenant applications manage scoped"
on public.tenant_applications for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants'))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants'))
);

drop policy if exists "tenant documents read scoped" on public.tenant_documents;
create policy "tenant documents read scoped"
on public.tenant_documents for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_view_leases'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_view_leases'))
);

drop policy if exists "tenant documents manage scoped" on public.tenant_documents;
create policy "tenant documents manage scoped"
on public.tenant_documents for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents'))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents'))
);

drop policy if exists "lease lifecycle read scoped" on public.lease_lifecycle_items;
create policy "lease lifecycle read scoped"
on public.lease_lifecycle_items for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = lease_lifecycle_items.tenant_id
      and t.profile_id = auth.uid()
  )
  or public.staff_can_access_lease(lease_id)
  or public.management_can_access_lease(lease_id)
);

drop policy if exists "lease lifecycle manage scoped" on public.lease_lifecycle_items;
create policy "lease lifecycle manage scoped"
on public.lease_lifecycle_items for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
);

drop policy if exists "deposit settlements read scoped" on public.deposit_settlements;
create policy "deposit settlements read scoped"
on public.deposit_settlements for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = deposit_settlements.tenant_id
      and t.profile_id = auth.uid()
  )
  or public.staff_can_access_lease(lease_id)
  or public.management_can_access_lease(lease_id)
);

drop policy if exists "deposit settlements manage scoped" on public.deposit_settlements;
create policy "deposit settlements manage scoped"
on public.deposit_settlements for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
);

drop policy if exists "tenant reference requests read scoped" on public.tenant_reference_requests;
create policy "tenant reference requests read scoped"
on public.tenant_reference_requests for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or public.staff_can_access_lease(lease_id)
  or public.management_can_access_lease(lease_id)
);

drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
create policy "tenant reference requests manage scoped"
on public.tenant_reference_requests for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases'))
);

drop policy if exists "notifications profile owner" on public.notifications;
create policy "notifications profile owner"
on public.notifications for all to authenticated
using (profile_id = auth.uid())
with check (profile_id = auth.uid());

drop policy if exists "push subscriptions owner read" on public.push_subscriptions;
create policy "push subscriptions owner read"
on public.push_subscriptions for select to authenticated
using (user_id = auth.uid());

drop policy if exists "telegram tokens profile owner" on public.telegram_link_tokens;
create policy "telegram tokens profile owner"
on public.telegram_link_tokens for all to authenticated
using (profile_id = auth.uid())
with check (profile_id = auth.uid());

create or replace function public.accept_payment_submission(p_submission_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  submission_record public.payment_submissions%rowtype;
  new_payment_id uuid;
begin
  select * into submission_record
  from public.payment_submissions
  where id = p_submission_id
  for update;

  if not found then
    raise exception 'Payment submission not found.';
  end if;

  if submission_record.status <> 'pending' then
    raise exception 'Only pending payment submissions can be approved.';
  end if;

  if not (
    exists (select 1 from public.leases l where l.id = submission_record.lease_id and l.landlord_id = auth.uid())
    or (
      public.current_profile_role() = 'staff'
      and public.staff_permission_flag('can_verify_payments')
      and public.staff_can_access_lease(submission_record.lease_id)
    )
    or (
      public.current_profile_role() in ('management_leader', 'management_staff')
      and public.management_permission_flag('can_verify_payments')
      and public.management_can_access_lease(submission_record.lease_id)
    )
  ) then
    raise exception 'You are not allowed to approve this payment submission.';
  end if;

  insert into public.payments (
    lease_id,
    submission_id,
    amount_paid,
    payment_date,
    payment_method,
    rent_period_start,
    rent_period_end,
    rent_period_label,
    payment_purpose,
    purpose_description,
    is_historical,
    notes,
    recorded_by
  )
  values (
    submission_record.lease_id,
    submission_record.id,
    submission_record.amount_claimed,
    submission_record.payment_date,
    submission_record.payment_method,
    submission_record.rent_period_start,
    submission_record.rent_period_end,
    submission_record.rent_period_label,
    submission_record.payment_purpose,
    submission_record.purpose_description,
    submission_record.is_historical,
    submission_record.reference_note,
    auth.uid()
  )
  returning id into new_payment_id;

  update public.payment_submissions
  set status = 'approved',
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      rejection_reason = null
  where id = submission_record.id;

  return new_payment_id;
end;
$$;

create or replace function public.link_current_tenant_account()
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_record public.profiles%rowtype;
  linked_tenant_id uuid;
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'tenant' then
    return null;
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  with existing_tenant as (
    select t.id
    from public.tenants t
    where t.profile_id = profile_record.id
      and t.archived_at is null
    order by t.created_at desc
    limit 1
  )
  update public.tenants t
  set invite_accepted = true
  from existing_tenant
  where t.id = existing_tenant.id
  returning t.id into linked_tenant_id;

  if linked_tenant_id is not null then
    return linked_tenant_id;
  end if;

  return null;
end;
$$;

drop function if exists public.accept_tenant_invite(uuid);
drop function if exists public.accept_tenant_invite(uuid, text, text, text);

create or replace function public.accept_tenant_invite(
  p_invite_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_id_number text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  token_record public.invite_tokens%rowtype;
  profile_record public.profiles%rowtype;
  metadata_tenant_id uuid;
  linked_tenant_id uuid;
  normalized_name text := nullif(trim(coalesce(p_full_name, '')), '');
  normalized_phone text := nullif(trim(coalesce(p_phone, '')), '');
  normalized_id_number text := nullif(trim(coalesce(p_id_number, '')), '');
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'tenant' then
    raise exception 'Tenant profile not found for this account.';
  end if;

  select *
  into token_record
  from public.invite_tokens
  where id = p_invite_id
  for update;

  if not found then
    raise exception 'Invite token not found.';
  end if;

  if token_record.role <> 'tenant'
    or token_record.used = true
    or token_record.expires_at <= now()
    or lower(token_record.email) <> lower(profile_record.email) then
    raise exception 'This tenant invite is invalid, expired, or already used.';
  end if;

  if token_record.metadata ? 'tenant_id' then
    metadata_tenant_id := nullif(token_record.metadata ->> 'tenant_id', '')::uuid;
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  with tenant_to_link as (
    select t.id
    from public.tenants t
    where t.landlord_id = token_record.landlord_id
      and lower(t.email) = lower(token_record.email)
      and (t.profile_id is null or t.profile_id = profile_record.id)
      and (metadata_tenant_id is null or t.id = metadata_tenant_id)
      and t.archived_at is null
    order by case when t.id = metadata_tenant_id then 0 else 1 end, t.created_at desc
    limit 1
  )
  update public.tenants t
  set full_name = coalesce(normalized_name, t.full_name),
      phone = coalesce(normalized_phone, t.phone),
      id_number = coalesce(normalized_id_number, t.id_number),
      profile_id = profile_record.id,
      invite_accepted = true,
      invite_token = token_record.token
  from tenant_to_link
  where t.id = tenant_to_link.id
  returning t.id into linked_tenant_id;

  if linked_tenant_id is null then
    insert into public.tenants (
      landlord_id,
      profile_id,
      full_name,
      phone,
      email,
      id_number,
      invite_token,
      invite_accepted
    )
    values (
      token_record.landlord_id,
      profile_record.id,
      coalesce(normalized_name, nullif(trim(profile_record.full_name), ''), token_record.metadata ->> 'full_name', token_record.email),
      coalesce(normalized_phone, nullif(trim(profile_record.phone), ''), nullif(trim(coalesce(token_record.metadata ->> 'phone', '')), '')),
      token_record.email,
      coalesce(normalized_id_number, nullif(trim(coalesce(token_record.metadata ->> 'id_number', '')), '')),
      token_record.token,
      true
    )
    returning id into linked_tenant_id;
  end if;

  update public.profiles
  set full_name = coalesce(normalized_name, full_name),
      phone = coalesce(normalized_phone, phone),
      landlord_id = null,
      archived_at = null,
      archived_by = null
  where id = profile_record.id;

  update public.invite_tokens
  set used = true
  where id = token_record.id;

  return linked_tenant_id;
end;
$$;

create or replace function public.accept_tenant_invite(p_invite_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
begin
  return public.accept_tenant_invite(p_invite_id, null, null, null);
end;
$$;

drop function if exists public.create_tenant_invite(uuid, text, text, text, text);

create or replace function public.create_tenant_invite(
  p_landlord_id uuid,
  p_full_name text,
  p_phone text,
  p_email text,
  p_id_number text
)
returns table (
  tenant_id uuid,
  invite_token text,
  tenant_email text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_name text := trim(coalesce(p_full_name, ''));
  new_token text := public.generate_invite_token(24);
  caller_role public.user_role;
  existing_tenant_profile_id uuid;
  existing_tenant_name text;
  landlord_name text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to invite tenants.';
  end if;

  if p_landlord_id is null then
    raise exception 'Landlord is required before inviting a tenant.';
  end if;

  caller_role := public.current_profile_role();

  if not (
    (caller_role = 'landlord' and p_landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and p_landlord_id = public.current_landlord_id()
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and (
        public.management_permission_flag('can_add_tenants')
        or public.management_permission_flag('can_create_leases')
        or public.management_permission_flag('can_manage_leases')
      )
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = p_landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or p_landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to invite tenants for this landlord.';
  end if;

  if normalized_name = '' or normalized_email = '' then
    raise exception 'Tenant name and email are required.';
  end if;

  select p.id, nullif(trim(p.full_name), '')
  into existing_tenant_profile_id, existing_tenant_name
  from public.profiles p
  where p.role = 'tenant'
    and p.archived_at is null
    and lower(p.email) = normalized_email
  limit 1;

  normalized_name := coalesce(existing_tenant_name, normalized_name);

  if exists (
    select 1
    from public.tenants t
    where t.landlord_id = p_landlord_id
      and lower(t.email) = normalized_email
      and t.archived_at is null
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    id_number,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    nullif(trim(coalesce(p_id_number, '')), ''),
    case when existing_tenant_profile_id is null then new_token else null end,
    false
  )
  returning id into tenant_id;

  if existing_tenant_profile_id is null then
    insert into public.invite_tokens (
      token,
      email,
      role,
      landlord_id,
      metadata,
      expires_at
    )
    values (
      new_token,
      normalized_email,
      'tenant',
      p_landlord_id,
      jsonb_build_object(
        'tenant_id', tenant_id,
        'full_name', normalized_name,
        'phone', coalesce(p_phone, ''),
        'id_number', coalesce(p_id_number, '')
      ),
      now() + interval '48 hours'
    );
  end if;

  if existing_tenant_profile_id is not null then
    select coalesce(nullif(trim(full_name), ''), email)
    into landlord_name
    from public.profiles
    where id = p_landlord_id;

    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      existing_tenant_profile_id,
      p_landlord_id,
      'tenant_link_request',
      coalesce(landlord_name, 'A landlord') || ' requested to link your tenant account to their property. Accept or reject this request from Notifications.',
      tenant_id,
      'pending'
    );
  end if;

  invite_token := case when existing_tenant_profile_id is null then new_token else null end;
  tenant_email := normalized_email;
  return next;
end;
$$;

do $$
begin
  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  update public.tenants
  set profile_id = null
  where invite_accepted = false
    and profile_id is not null
    and archived_at is null;

  update public.tenants t
  set profile_id = null,
      invite_accepted = false
  where t.invite_accepted = true
    and t.profile_id is not null
    and t.invite_token is not null
    and t.archived_at is null
    and exists (
      select 1
      from public.notifications n
      where n.related_id = t.id
        and n.type = 'tenant_link_request'
    );
end;
$$;

drop function if exists public.respond_tenant_link_request(uuid, boolean);

create or replace function public.respond_tenant_link_request(
  p_tenant_id uuid,
  p_accept boolean
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  tenant_record public.tenants%rowtype;
  tenant_email text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to respond to this request.';
  end if;

  select lower(email)
  into tenant_email
  from public.profiles
  where id = auth.uid()
    and role = 'tenant'
    and archived_at is null;

  if tenant_email is null then
    raise exception 'Only tenant accounts can respond to tenant link requests.';
  end if;

  select *
  into tenant_record
  from public.tenants
  where id = p_tenant_id
    and landlord_id is not null
    and archived_at is null
    and invite_accepted = false
    and lower(email) = tenant_email
  for update;

  if not found then
    raise exception 'This tenant request is no longer available.';
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  if coalesce(p_accept, false) then
    update public.tenants
    set profile_id = auth.uid(),
        invite_accepted = true,
        invite_token = null
    where id = tenant_record.id;
  else
    update public.tenants
    set archived_at = now(),
        archived_by = auth.uid()
    where id = tenant_record.id;
  end if;

  update public.invite_tokens
  set used = true
  where role = 'tenant'
    and used = false
    and (
      token = tenant_record.invite_token
      or (metadata ->> 'tenant_id')::uuid = tenant_record.id
    );

  update public.notifications
  set is_read = true,
      response_status = case when coalesce(p_accept, false) then 'accepted' else 'rejected' end
  where profile_id = auth.uid()
    and type = 'tenant_link_request'
    and related_id = tenant_record.id;

  return tenant_record.id;
end;
$$;

drop function if exists public.create_tenant_reference_request(uuid, text, text, text);

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid,
  p_requester_name text,
  p_requester_email text,
  p_purpose text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_record record;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a reference request.';
  end if;

  if nullif(trim(coalesce(p_requester_name, '')), '') is null
    or nullif(trim(coalesce(p_requester_email, '')), '') is null
    or nullif(trim(coalesce(p_purpose, '')), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  select
    l.id,
    l.landlord_id,
    l.tenant_id,
    t.profile_id as tenant_profile_id
  into lease_record
  from public.leases l
  join public.tenants t on t.id = l.tenant_id
  where l.id = p_lease_id
    and l.archived_at is null
    and t.archived_at is null;

  if not found then
    raise exception 'Lease not found.';
  end if;

  if not (
    lease_record.landlord_id = auth.uid()
    or public.is_super_admin()
    or public.admin_staff_can_access_landlord(lease_record.landlord_id)
    or (public.staff_can_access_lease(lease_record.id) and public.staff_permission_flag('can_edit_leases'))
    or (public.management_can_access_lease(lease_record.id) and public.management_permission_flag('can_edit_leases'))
  ) then
    raise exception 'Missing permission: edit leases.';
  end if;

  insert into public.tenant_reference_requests (
    lease_id,
    landlord_id,
    tenant_id,
    requester_name,
    requester_email,
    purpose,
    consent_status
  )
  values (
    lease_record.id,
    lease_record.landlord_id,
    lease_record.tenant_id,
    trim(p_requester_name),
    lower(trim(p_requester_email)),
    trim(p_purpose),
    'pending'
  )
  returning id into request_id;

  if lease_record.tenant_profile_id is not null then
    insert into public.notifications (
      profile_id,
      landlord_id,
      type,
      title,
      message,
      related_id,
      response_status
    )
    values (
      lease_record.tenant_profile_id,
      lease_record.landlord_id,
      'tenant_reference_request',
      'Tenant reference request',
      'A rental reference request needs your consent before any details are shared.',
      request_id,
      'pending'
    );
  end if;

  return request_id;
end;
$$;

drop function if exists public.respond_tenant_reference_request(uuid, boolean);

create or replace function public.respond_tenant_reference_request(
  p_request_id uuid,
  p_accept boolean
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  request_record record;
  next_status text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to respond to this request.';
  end if;

  select r.id, r.consent_status
  into request_record
  from public.tenant_reference_requests r
  join public.tenants t on t.id = r.tenant_id
  where r.id = p_request_id
    and t.profile_id = auth.uid()
    and t.archived_at is null
  for update;

  if not found then
    raise exception 'This reference request is no longer available.';
  end if;

  if request_record.consent_status is distinct from 'pending' then
    raise exception 'This reference request has already been responded to.';
  end if;

  next_status := case when coalesce(p_accept, false) then 'approved' else 'rejected' end;

  update public.tenant_reference_requests
  set consent_status = next_status,
      responded_at = now()
  where id = request_record.id;

  update public.notifications
  set is_read = true,
      response_status = next_status
  where profile_id = auth.uid()
    and type = 'tenant_reference_request'
    and related_id = request_record.id;

  return request_record.id;
end;
$$;

update public.notifications n
set response_status = case
  when t.invite_accepted = true and t.profile_id is not null and t.archived_at is null then 'accepted'
  when t.archived_at is not null then 'rejected'
  else 'pending'
end
from public.tenants t
where n.type = 'tenant_link_request'
  and n.related_id = t.id
  and n.response_status is distinct from case
    when t.invite_accepted = true and t.profile_id is not null and t.archived_at is null then 'accepted'
    when t.archived_at is not null then 'rejected'
    else 'pending'
  end;

create or replace function public.attach_payment_proof(
  p_submission_id uuid,
  p_path text,
  p_name text,
  p_size integer
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_size is null or p_size <= 0 then
    raise exception 'Invalid payment proof file size.';
  end if;

  if public.media_object_row_id(p_path) is distinct from p_submission_id then
    raise exception 'Payment proof file path does not match the payment submission.';
  end if;

  if not public.can_manage_payment_proof(p_path) then
    raise exception 'You are not allowed to attach this payment proof file.';
  end if;

  update public.payment_submissions
  set proof_image_url = p_path,
      proof_image_path = p_path,
      proof_image_name = p_name,
      proof_image_size = p_size,
      proof_image_uploaded_by = auth.uid(),
      proof_image_uploaded_at = now()
  where id = p_submission_id;
end;
$$;

create or replace function public.attach_payment_record_proof(
  p_payment_id uuid,
  p_path text,
  p_name text,
  p_size integer
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_size is null or p_size <= 0 then
    raise exception 'Invalid payment proof file size.';
  end if;

  if public.media_object_row_id(p_path) is distinct from p_payment_id then
    raise exception 'Payment proof file path does not match the payment.';
  end if;

  if not public.can_manage_payment_proof(p_path) then
    raise exception 'You are not allowed to attach this payment proof file.';
  end if;

  update public.payments
  set proof_file_path = p_path,
      proof_file_name = p_name,
      proof_file_size = p_size,
      proof_file_uploaded_by = auth.uid(),
      proof_file_uploaded_at = now()
  where id = p_payment_id;
end;
$$;

create or replace function public.attach_maintenance_photo(
  p_request_id uuid,
  p_path text,
  p_name text,
  p_size integer
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_size is null or p_size <= 0 then
    raise exception 'Invalid maintenance photo size.';
  end if;

  if public.media_object_row_id(p_path) is distinct from p_request_id then
    raise exception 'Maintenance photo path does not match the request.';
  end if;

  if not public.can_manage_maintenance_photo(p_path) then
    raise exception 'You are not allowed to attach this maintenance photo.';
  end if;

  update public.maintenance_requests
  set photo_url = p_path,
      photo_path = p_path,
      photo_name = p_name,
      photo_size = p_size,
      photo_uploaded_by = auth.uid(),
      photo_uploaded_at = now()
  where id = p_request_id;
end;
$$;

create or replace function public.delete_landlord_account(
  p_profile_id uuid,
  p_invite_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  target_country_id uuid;
begin
  if p_profile_id is not null then
    select p.country_id
    into target_country_id
    from public.profiles p
    where p.id = p_profile_id
      and p.role = 'landlord';
  elsif p_invite_id is not null then
    select it.country_id
    into target_country_id
    from public.invite_tokens it
    where it.id = p_invite_id
      and it.role = 'landlord';
  end if;

  if not (public.is_super_admin() or public.is_admin_staff_for_country(target_country_id)) then
    raise exception 'You are not allowed to manage landlord accounts outside your assigned country.';
  end if;

  if p_profile_id is not null then
    if not exists (
      select 1 from public.profiles p
      where p.id = p_profile_id and p.role = 'landlord'
    ) then
      raise exception 'Landlord profile not found.';
    end if;

    update public.units u
    set status = 'vacant',
        archived_at = coalesce(u.archived_at, now()),
        archived_by = auth.uid()
    where exists (
      select 1
      from public.properties p
      where p.id = u.property_id
        and p.landlord_id = p_profile_id
    );

    update public.properties p
    set archived_at = coalesce(p.archived_at, now()),
        archived_by = auth.uid()
    where p.landlord_id = p_profile_id
      and p.archived_at is null;

    update public.leases l
    set status = 'terminated'
    where l.landlord_id = p_profile_id
      and l.status = 'active';

    update public.tenants t
    set archived_at = coalesce(t.archived_at, now()),
        archived_by = auth.uid(),
        invite_accepted = false
    where t.landlord_id = p_profile_id
      and t.archived_at is null;

    update public.profiles p
    set archived_at = coalesce(p.archived_at, now()),
        archived_by = auth.uid()
    where (
        (p.id = p_profile_id and p.role = 'landlord')
        or (p.landlord_id = p_profile_id and p.role = 'staff')
      )
      and p.archived_at is null;

    update public.landlord_subscriptions ls
    set status = 'suspended',
        updated_by = auth.uid(),
        updated_at = now(),
        notes = trim(both from concat_ws(E'\n', nullif(ls.notes, ''), 'Archived by admin on ' || now()::date::text))
    where ls.landlord_id = p_profile_id;

    update public.invite_tokens it
    set used = true,
        expires_at = least(it.expires_at, now())
    where it.landlord_id = p_profile_id
      and it.used = false;
  end if;

  if p_invite_id is not null then
    delete from public.landlord_subscriptions ls
    where ls.invite_token_id = p_invite_id;

    delete from public.invite_tokens it
    where it.id = p_invite_id and it.role = 'landlord';
  end if;
end;
$$;

create or replace function public.delete_tenant_account(
  p_tenant_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  tenant_record public.tenants%rowtype;
  caller_role public.user_role;
begin
  select *
  into tenant_record
  from public.tenants
  where id = p_tenant_id;

  if not found then
    raise exception 'Tenant not found.';
  end if;

  caller_role := public.current_profile_role();

  if not (
    (caller_role = 'landlord' and tenant_record.landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and tenant_record.landlord_id = public.current_landlord_id()
      and public.staff_permission_flag('can_archive_tenants')
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and public.management_permission_flag('can_archive_tenants')
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = tenant_record.landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or tenant_record.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to archive this tenant.';
  end if;

  update public.units u
  set status = 'vacant'
  where u.id in (
    select l.unit_id
    from public.leases l
    where l.tenant_id = p_tenant_id
      and l.status = 'active'
  );

  update public.leases l
  set status = 'terminated'
  where l.tenant_id = p_tenant_id
    and l.status = 'active';

  update public.tenants t
  set archived_at = coalesce(t.archived_at, now()),
      archived_by = auth.uid(),
      profile_id = null,
      invite_accepted = false
  where t.id = p_tenant_id;

  update public.invite_tokens it
  set used = true,
      expires_at = least(it.expires_at, now())
  where it.role = 'tenant'
    and it.landlord_id = tenant_record.landlord_id
    and (
      it.metadata ->> 'tenant_id' = p_tenant_id::text
      or it.token = tenant_record.invite_token
    )
    and it.used = false;
end;
$$;

create or replace function public.delete_staff_account(
  p_profile_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  staff_record public.profiles%rowtype;
begin
  select p.*
  into staff_record
  from public.profiles p
  join public.staff_permissions sp on sp.staff_profile_id = p.id
  where p.id = p_profile_id
    and p.role = 'staff'
    and sp.landlord_id = auth.uid()
  limit 1;

  if staff_record.id is null then
    raise exception 'Staff account not found for this landlord.';
  end if;

  delete from public.staff_permissions sp
  where sp.staff_profile_id = p_profile_id
    and sp.landlord_id = auth.uid();

  update public.staff_landlord_requests slr
  set status = 'cancelled',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where slr.staff_profile_id = p_profile_id
    and slr.landlord_id = auth.uid()
    and slr.status = 'pending';

  delete from public.invite_tokens it
  where it.landlord_id = auth.uid()
    and it.role = 'staff'
    and lower(it.email) = lower(staff_record.email);

  if coalesce(staff_record.staff_type, 'landlord') <> 'freelancer' then
    delete from auth.users u
    where u.id = p_profile_id;
    return;
  end if;

  update public.profiles p
  set landlord_id = null
  where p.id = p_profile_id
    and p.role = 'staff'
    and p.landlord_id = auth.uid()
    and not exists (
      select 1
      from public.staff_permissions sp
      where sp.staff_profile_id = p_profile_id
        and sp.status = 'approved'
    );
end;
$$;

create or replace function public.unarchive_landlord_account(
  p_profile_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not (public.is_super_admin() or public.admin_staff_can_access_landlord(p_profile_id)) then
    raise exception 'You are not allowed to restore landlord accounts outside your assigned country.';
  end if;

  update public.profiles p
  set archived_at = null,
      archived_by = null
  where p.id = p_profile_id
    and p.role = 'landlord';

  if not found then
    raise exception 'Landlord profile not found.';
  end if;
end;
$$;

create or replace function public.unarchive_staff_account(
  p_profile_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not (
    public.is_super_admin()
    or exists (
      select 1
      from public.profiles p
      where p.id = p_profile_id
        and p.role = 'staff'
        and (
          public.is_admin_staff_for_country(p.country_id)
          or public.admin_staff_can_access_landlord(p.landlord_id)
        )
    )
  ) then
    raise exception 'You are not allowed to restore IPM accounts outside your assigned country.';
  end if;

  update public.profiles p
  set archived_at = null,
      archived_by = null
  where p.id = p_profile_id
    and p.role = 'staff';

  if not found then
    raise exception 'Staff profile not found.';
  end if;
end;
$$;

create or replace function public.unarchive_management_company(
  p_management_company_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  company_record public.management_companies%rowtype;
begin
  select *
  into company_record
  from public.management_companies
  where id = p_management_company_id;

  if not found then
    raise exception 'Management company not found.';
  end if;

  if not (public.is_super_admin() or public.is_admin_staff_for_country(company_record.country_id)) then
    raise exception 'You are not allowed to restore PMC accounts outside your assigned country.';
  end if;

  update public.management_companies mc
  set archived_at = null,
      archived_by = null
  where mc.id = p_management_company_id;

  update public.profiles p
  set archived_at = null,
      archived_by = null
  where p.id = company_record.leader_profile_id
    and p.role = 'management_leader';
end;
$$;

create or replace function public.permanently_delete_landlord_account(
  p_profile_id uuid,
  p_invite_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  target_country_id uuid;
begin
  if p_profile_id is not null then
    select p.country_id
    into target_country_id
    from public.profiles p
    where p.id = p_profile_id
      and p.role = 'landlord';
  elsif p_invite_id is not null then
    select it.country_id
    into target_country_id
    from public.invite_tokens it
    where it.id = p_invite_id
      and it.role = 'landlord';
  end if;

  if not (public.is_super_admin() or public.is_admin_staff_for_country(target_country_id)) then
    raise exception 'You are not allowed to permanently delete landlord accounts outside your assigned country.';
  end if;

  if p_profile_id is not null then
    if not exists (
      select 1 from public.profiles p
      where p.id = p_profile_id and p.role = 'landlord'
    ) then
      raise exception 'Landlord profile not found.';
    end if;

    delete from auth.users u
    where exists (
      select 1
      from public.tenants t
      where t.landlord_id = p_profile_id
        and t.profile_id = u.id
    );

    update public.profiles p
    set landlord_id = null
    where p.role = 'staff'
      and p.landlord_id = p_profile_id
      and exists (
        select 1
        from public.staff_permissions sp
        where sp.staff_profile_id = p.id
          and sp.landlord_id <> p_profile_id
      );

    delete from auth.users u
    where exists (
      select 1
      from public.profiles p
      where p.id = u.id
        and p.role = 'staff'
        and p.landlord_id = p_profile_id
    );

    delete from auth.users u
    where u.id = p_profile_id;
  end if;

  if p_invite_id is not null then
    delete from public.landlord_subscriptions ls
    where ls.invite_token_id = p_invite_id;

    delete from public.invite_tokens it
    where it.id = p_invite_id
      and it.role = 'landlord';
  end if;
end;
$$;

create or replace function public.permanently_delete_tenant_account(
  p_tenant_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  tenant_record public.tenants%rowtype;
begin
  select *
  into tenant_record
  from public.tenants
  where id = p_tenant_id;

  if not found then
    raise exception 'Tenant not found.';
  end if;

  if not (public.is_super_admin() or public.admin_staff_can_access_landlord(tenant_record.landlord_id)) then
    raise exception 'You are not allowed to permanently delete tenant accounts outside your assigned country.';
  end if;

  delete from public.tenants t
  where t.id = p_tenant_id;

  delete from public.invite_tokens it
  where it.role = 'tenant'
    and it.landlord_id = tenant_record.landlord_id
    and (
      it.metadata ->> 'tenant_id' = p_tenant_id::text
      or it.token = tenant_record.invite_token
    );

  if tenant_record.profile_id is not null
    and not exists (
      select 1
      from public.tenants other_tenant
      where other_tenant.profile_id = tenant_record.profile_id
        and other_tenant.id <> p_tenant_id
    ) then
    delete from auth.users u
    where u.id = tenant_record.profile_id;
  end if;
end;
$$;

create or replace function public.permanently_delete_staff_account(
  p_profile_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not (
    public.is_super_admin()
    or exists (
      select 1
      from public.profiles p
      where p.id = p_profile_id
        and p.role = 'staff'
        and (
          public.is_admin_staff_for_country(p.country_id)
          or public.admin_staff_can_access_landlord(p.landlord_id)
        )
    )
  ) then
    raise exception 'You are not allowed to permanently delete IPM accounts outside your assigned country.';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.id = p_profile_id and p.role = 'staff'
  ) then
    raise exception 'Staff profile not found.';
  end if;

  delete from auth.users u
  where u.id = p_profile_id;
end;
$$;

create or replace function public.permanently_delete_management_company(
  p_management_company_id uuid,
  p_invite_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  company_record public.management_companies%rowtype;
  target_country_id uuid;
begin
  if p_management_company_id is not null then
    select *
    into company_record
    from public.management_companies
    where id = p_management_company_id;

    if not found then
      raise exception 'Management company not found.';
    end if;

    target_country_id := company_record.country_id;

    if not (public.is_super_admin() or public.is_admin_staff_for_country(target_country_id)) then
      raise exception 'You are not allowed to permanently delete PMC accounts outside your assigned country.';
    end if;

    delete from auth.users u
    where exists (
      select 1
      from public.management_staff_permissions msp
      join public.profiles p on p.id = msp.staff_profile_id
      where msp.management_company_id = p_management_company_id
        and p.id = u.id
        and p.role = 'management_staff'
    );

    delete from auth.users u
    where u.id = company_record.leader_profile_id;
  end if;

  if p_invite_id is not null then
    if p_management_company_id is null then
      select it.country_id
      into target_country_id
      from public.invite_tokens it
      where it.id = p_invite_id
        and it.role = 'management_leader';

      if not (public.is_super_admin() or public.is_admin_staff_for_country(target_country_id)) then
        raise exception 'You are not allowed to permanently delete PMC accounts outside your assigned country.';
      end if;
    end if;

    delete from public.invite_tokens it
    where it.id = p_invite_id
      and it.role = 'management_leader';
  end if;
end;
$$;

create or replace function public.permanently_delete_management_staff_account(
  p_profile_id uuid
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not exists (
    select 1
    from public.management_staff_permissions msp
    join public.management_companies mc on mc.id = msp.management_company_id
    join public.profiles p on p.id = msp.staff_profile_id
    where msp.staff_profile_id = p_profile_id
      and mc.leader_profile_id = auth.uid()
      and p.role = 'management_staff'
  ) then
    raise exception 'Management staff account not found for this company.';
  end if;

  delete from auth.users u
  where u.id = p_profile_id;
end;
$$;

create or replace function public.external_assignment_scopes_overlap(
  p_left_all_properties boolean,
  p_left_property_ids uuid[],
  p_right_all_properties boolean,
  p_right_property_ids uuid[]
)
returns boolean
language sql
immutable
as $$
  select
    coalesce(p_left_all_properties, false)
    or coalesce(p_right_all_properties, false)
    or coalesce(p_left_property_ids, '{}'::uuid[]) && coalesce(p_right_property_ids, '{}'::uuid[])
$$;

create or replace function public.prevent_external_assignment_overlap()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  subject_staff_type text;
begin
  if TG_TABLE_NAME = 'staff_permissions' then
    if new.status <> 'approved' then
      return new;
    end if;

    select coalesce(p.staff_type, 'landlord')
    into subject_staff_type
    from public.profiles p
    where p.id = new.staff_profile_id;

    if subject_staff_type <> 'freelancer' then
      return new;
    end if;

    if exists (
      select 1
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = new.landlord_id
        and sp.id is distinct from new.id
        and sp.status = 'approved'
        and coalesce(p.staff_type, 'landlord') = 'freelancer'
        and public.external_assignment_scopes_overlap(new.all_properties, new.property_ids, sp.all_properties, sp.property_ids)
    ) then
      raise exception 'This property is already assigned to another freelancer staff member.';
    end if;

    if exists (
      select 1
      from public.management_landlord_permissions mlp
      where mlp.landlord_id = new.landlord_id
        and mlp.status = 'approved'
        and public.external_assignment_scopes_overlap(new.all_properties, new.property_ids, mlp.all_properties, mlp.property_ids)
    ) then
      raise exception 'This property is already assigned to a management company.';
    end if;

    return new;
  end if;

  if TG_TABLE_NAME = 'management_landlord_permissions' then
    if new.status <> 'approved' then
      return new;
    end if;

    if exists (
      select 1
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = new.landlord_id
        and sp.status = 'approved'
        and coalesce(p.staff_type, 'landlord') = 'freelancer'
        and public.external_assignment_scopes_overlap(new.all_properties, new.property_ids, sp.all_properties, sp.property_ids)
    ) then
      raise exception 'This property is already assigned to a freelancer staff member.';
    end if;

    if exists (
      select 1
      from public.management_landlord_permissions mlp
      where mlp.landlord_id = new.landlord_id
        and mlp.id is distinct from new.id
        and mlp.status = 'approved'
        and public.external_assignment_scopes_overlap(new.all_properties, new.property_ids, mlp.all_properties, mlp.property_ids)
    ) then
      raise exception 'This property is already assigned to another management company.';
    end if;

    return new;
  end if;

  return new;
end;
$$;

drop trigger if exists staff_permissions_external_assignment_overlap on public.staff_permissions;
create trigger staff_permissions_external_assignment_overlap
before insert or update of landlord_id, staff_profile_id, all_properties, property_ids, status
on public.staff_permissions
for each row
execute function public.prevent_external_assignment_overlap();

create or replace function public.staff_property_assignment_count(
  p_landlord_id uuid,
  p_all_properties boolean,
  p_property_ids uuid[]
)
returns integer
language sql
stable
as $$
  select case
    when coalesce(p_all_properties, false) then (
      select count(*)::integer
      from public.properties p
      where p.landlord_id = p_landlord_id
        and p.archived_at is null
    )
    else coalesce(array_length(coalesce(p_property_ids, '{}'::uuid[]), 1), 0)
  end
$$;

create or replace function public.enforce_ipm_property_assignment_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  subject_staff_type text;
  max_properties integer;
  assigned_properties integer;
begin
  if new.status <> 'approved' then
    return new;
  end if;

  select coalesce(p.staff_type, 'landlord'), coalesce(p.staff_max_properties_per_landlord, 0)
  into subject_staff_type, max_properties
  from public.profiles p
  where p.id = new.staff_profile_id;

  if subject_staff_type <> 'freelancer' then
    return new;
  end if;

  assigned_properties := public.staff_property_assignment_count(new.landlord_id, new.all_properties, new.property_ids);

  if assigned_properties > max_properties then
    raise exception 'This IPM can only be assigned % properties per landlord. You selected %.', max_properties, assigned_properties;
  end if;

  return new;
end;
$$;

drop trigger if exists staff_permissions_ipm_property_assignment_limit on public.staff_permissions;
create trigger staff_permissions_ipm_property_assignment_limit
before insert or update of landlord_id, staff_profile_id, all_properties, property_ids, status
on public.staff_permissions
for each row
execute function public.enforce_ipm_property_assignment_limit();

drop trigger if exists management_permissions_external_assignment_overlap on public.management_landlord_permissions;
create trigger management_permissions_external_assignment_overlap
before insert or update of landlord_id, all_properties, property_ids, status
on public.management_landlord_permissions
for each row
execute function public.prevent_external_assignment_overlap();

create or replace function public.prevent_management_staff_permission_overreach()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  staff_landlord_id uuid;
begin
  select p.landlord_id
  into staff_landlord_id
  from public.profiles p
  where p.id = new.staff_profile_id
    and p.role = 'management_staff'
    and p.archived_at is null;

  if staff_landlord_id is null then
    if new.all_properties = false and coalesce(array_length(new.property_ids, 1), 0) = 0 then
      return new;
    end if;

    raise exception 'Management staff must be linked to one landlord before property access is assigned.';
  end if;

  if new.all_properties then
    if not exists (
      select 1
      from public.management_landlord_permissions mlp
      where mlp.management_company_id = new.management_company_id
        and mlp.landlord_id = staff_landlord_id
        and mlp.status = 'approved'
        and mlp.all_properties = true
    ) then
      raise exception 'This staff member cannot be assigned to all properties because the landlord did not grant all-property access.';
    end if;

    return new;
  end if;

  if exists (
    select 1
    from unnest(coalesce(new.property_ids, '{}'::uuid[])) as selected_property(selected_property_id)
    where not exists (
      select 1
      from public.management_landlord_permissions mlp
      left join public.properties pr on pr.id = selected_property_id
      where mlp.management_company_id = new.management_company_id
        and mlp.landlord_id = staff_landlord_id
        and mlp.status = 'approved'
        and (
          (mlp.all_properties = true and pr.landlord_id = staff_landlord_id and pr.archived_at is null)
          or selected_property_id = any(mlp.property_ids)
        )
    )
  ) then
    raise exception 'This staff member can only be assigned to properties the landlord granted to this management company.';
  end if;

  return new;
end;
$$;

drop trigger if exists management_staff_permission_scope_check on public.management_staff_permissions;
create trigger management_staff_permission_scope_check
before insert or update of management_company_id, staff_profile_id, all_properties, property_ids
on public.management_staff_permissions
for each row
execute function public.prevent_management_staff_permission_overreach();

drop function if exists public.current_tenant_landlord();

create or replace function public.current_tenant_landlord()
returns table (
  id uuid,
  full_name text,
  phone text,
  email text
)
language sql
stable
security definer
set search_path = public
as $$
  select p.id, p.full_name, p.phone, p.email
  from public.tenants t
  join public.leases l on l.tenant_id = t.id
  join public.profiles p on p.id = l.landlord_id
  where t.profile_id = auth.uid()
    and t.archived_at is null
    and l.status = 'active'
    and p.archived_at is null
  order by l.created_at desc
  limit 1
$$;

drop function if exists public.tenant_landlord_relationships();

create or replace function public.tenant_landlord_relationships()
returns table (
  tenant_id uuid,
  landlord_id uuid,
  landlord_name text,
  landlord_email text,
  landlord_phone text,
  property_name text,
  unit_number text,
  lease_status text,
  unit_status text,
  can_drop boolean,
  accepted_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to view accepted landlords.';
  end if;

  if public.current_profile_role() <> 'tenant' then
    raise exception 'Only tenant accounts can view accepted landlords.';
  end if;

  return query
  select
    t.id as tenant_id,
    t.landlord_id,
    coalesce(nullif(trim(landlord.full_name), ''), landlord.email) as landlord_name,
    landlord.email as landlord_email,
    landlord.phone as landlord_phone,
    prop.name as property_name,
    u.unit_number as unit_number,
    le.status::text as lease_status,
    u.status::text as unit_status,
    not exists (
      select 1
      from public.leases active_lease
      where active_lease.tenant_id = t.id
        and active_lease.status = 'active'
    ) as can_drop,
    t.created_at as accepted_at
  from public.tenants t
  join public.profiles landlord on landlord.id = t.landlord_id and landlord.archived_at is null
  left join lateral (
    select lease_row.*
    from public.leases lease_row
    where lease_row.tenant_id = t.id
    order by
      case when lease_row.status = 'active' then 0 else 1 end,
      lease_row.created_at desc
    limit 1
  ) le on true
  left join public.units u on u.id = le.unit_id
  left join public.properties prop on prop.id = u.property_id
  where t.profile_id = auth.uid()
    and t.invite_accepted = true
    and t.archived_at is null
  order by t.created_at desc;
end;
$$;

drop function if exists public.drop_tenant_landlord(uuid);

create or replace function public.drop_tenant_landlord(
  p_tenant_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  tenant_record public.tenants%rowtype;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to drop a landlord.';
  end if;

  if public.current_profile_role() <> 'tenant' then
    raise exception 'Only tenant accounts can drop landlords.';
  end if;

  select *
  into tenant_record
  from public.tenants
  where id = p_tenant_id
    and profile_id = auth.uid()
    and invite_accepted = true
    and archived_at is null
  for update;

  if not found then
    raise exception 'This landlord connection is no longer available.';
  end if;

  if exists (
    select 1
    from public.leases lease_row
    where lease_row.tenant_id = tenant_record.id
      and lease_row.status = 'active'
  ) then
    raise exception 'You can drop this landlord after the unit is marked vacant.';
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  update public.tenants
  set archived_at = now(),
      archived_by = auth.uid()
  where id = tenant_record.id;

  return tenant_record.id;
end;
$$;

drop function if exists public.tenant_unit_contacts(uuid);

create or replace function public.tenant_unit_contacts(
  p_unit_id uuid
)
returns table (
  contact_type text,
  full_name text,
  phone text,
  email text
)
language sql
stable
security definer
set search_path = public
as $$
  with tenant_access as (
    select l.unit_id, l.landlord_id, u.property_id
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    join public.units u on u.id = l.unit_id
    where l.unit_id = p_unit_id
      and l.status = 'active'
      and t.profile_id = auth.uid()
      and t.archived_at is null
    limit 1
  ),
  landlord_staff as (
    select
      case when p.staff_type = 'freelancer' then 'Freelancer staff' else 'Landlord staff' end as contact_type,
      p.full_name,
      p.phone,
      p.email
    from tenant_access ta
    join public.staff_permissions sp on sp.landlord_id = ta.landlord_id and sp.status = 'approved'
    join public.profiles p on p.id = sp.staff_profile_id and p.role = 'staff' and p.archived_at is null
    where sp.all_properties or ta.property_id = any(sp.property_ids)
  ),
  management_leaders as (
    select
      'Management company'::text as contact_type,
      leader.full_name,
      coalesce(leader.phone, mc.phone) as phone,
      leader.email
    from tenant_access ta
    join public.management_landlord_permissions mlp on mlp.landlord_id = ta.landlord_id and mlp.status = 'approved'
    join public.management_companies mc on mc.id = mlp.management_company_id and mc.archived_at is null
    join public.profiles leader on leader.id = mc.leader_profile_id and leader.archived_at is null
    where mlp.all_properties or ta.property_id = any(mlp.property_ids)
  ),
  management_staff as (
    select
      'Management staff'::text as contact_type,
      staff.full_name,
      staff.phone,
      staff.email
    from tenant_access ta
    join public.management_landlord_permissions mlp on mlp.landlord_id = ta.landlord_id and mlp.status = 'approved'
    join public.management_staff_permissions msp on msp.management_company_id = mlp.management_company_id and msp.status = 'approved'
    join public.profiles staff on staff.id = msp.staff_profile_id and staff.landlord_id = ta.landlord_id and staff.archived_at is null
    where (mlp.all_properties or ta.property_id = any(mlp.property_ids))
      and (msp.all_properties or ta.property_id = any(msp.property_ids))
  )
  select distinct contact_type, full_name, phone, email
  from (
    select * from landlord_staff
    union all
    select * from management_leaders
    union all
    select * from management_staff
  ) contacts
  where full_name is not null or email is not null
  order by contact_type, full_name
$$;

create or replace function public.current_user_can_assign_maintenance_unit(
  p_unit_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.properties pr on pr.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and pr.archived_at is null
      and (
        (
          public.current_profile_role() = 'landlord'
          and pr.landlord_id = auth.uid()
        )
        or (
          public.current_profile_role() = 'staff'
          and exists (
            select 1
            from public.staff_permissions sp
            where sp.staff_profile_id = auth.uid()
              and sp.landlord_id = pr.landlord_id
              and sp.status = 'approved'
              and sp.can_assign_maintenance
              and (sp.all_properties or pr.id = any(sp.property_ids))
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and exists (
            select 1
            from public.management_landlord_permissions mlp
            where mlp.management_company_id = public.current_management_company_id()
              and mlp.landlord_id = pr.landlord_id
              and mlp.status = 'approved'
              and mlp.can_assign_maintenance
              and (mlp.all_properties or pr.id = any(mlp.property_ids))
              and (
                public.current_profile_role() = 'management_leader'
                or exists (
                  select 1
                  from public.management_staff_permissions msp
                  join public.profiles caller on caller.id = msp.staff_profile_id
                  where msp.management_company_id = mlp.management_company_id
                    and msp.staff_profile_id = auth.uid()
                    and msp.status = 'approved'
                    and msp.can_assign_maintenance
                    and caller.landlord_id = pr.landlord_id
                    and (msp.all_properties or pr.id = any(msp.property_ids))
                )
              )
          )
        )
      )
  )
$$;

create or replace function public.maintenance_assignee_allowed(
  p_staff_profile_id uuid,
  p_landlord_id uuid,
  p_unit_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_staff_profile_id is null or exists (
    select 1
    from public.units u
    join public.properties pr on pr.id = u.property_id
    where u.id = p_unit_id
      and pr.landlord_id = p_landlord_id
      and u.archived_at is null
      and pr.archived_at is null
      and (
        (
          public.current_profile_role() in ('landlord', 'staff')
          and exists (
            select 1
            from public.staff_permissions sp
            join public.profiles staff on staff.id = sp.staff_profile_id
            where sp.staff_profile_id = p_staff_profile_id
              and sp.landlord_id = p_landlord_id
              and sp.status = 'approved'
              and staff.role = 'staff'
              and staff.archived_at is null
              and (sp.all_properties or pr.id = any(sp.property_ids))
              and (
                sp.can_manage_maintenance
                or sp.can_create_maintenance
                or sp.can_assign_maintenance
                or sp.can_add_resolution_notes
              )
          )
        )
        or (
          public.current_profile_role() = 'landlord'
          and exists (
            select 1
            from public.management_landlord_permissions mlp
            join public.management_staff_permissions msp on msp.management_company_id = mlp.management_company_id
            join public.profiles staff on staff.id = msp.staff_profile_id
            where mlp.landlord_id = p_landlord_id
              and mlp.status = 'approved'
              and (mlp.all_properties or pr.id = any(mlp.property_ids))
              and (
                mlp.can_manage_maintenance
                or mlp.can_create_maintenance
                or mlp.can_assign_maintenance
                or mlp.can_add_resolution_notes
              )
              and msp.staff_profile_id = p_staff_profile_id
              and msp.status = 'approved'
              and (msp.all_properties or pr.id = any(msp.property_ids))
              and (
                msp.can_manage_maintenance
                or msp.can_create_maintenance
                or msp.can_assign_maintenance
                or msp.can_add_resolution_notes
              )
              and staff.role = 'management_staff'
              and staff.landlord_id = p_landlord_id
              and staff.archived_at is null
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and exists (
            select 1
            from public.management_landlord_permissions mlp
            join public.management_staff_permissions msp on msp.management_company_id = mlp.management_company_id
            join public.profiles staff on staff.id = msp.staff_profile_id
            where mlp.management_company_id = public.current_management_company_id()
              and mlp.landlord_id = p_landlord_id
              and mlp.status = 'approved'
              and (mlp.all_properties or pr.id = any(mlp.property_ids))
              and (
                mlp.can_manage_maintenance
                or mlp.can_create_maintenance
                or mlp.can_assign_maintenance
                or mlp.can_add_resolution_notes
              )
              and msp.staff_profile_id = p_staff_profile_id
              and msp.status = 'approved'
              and (msp.all_properties or pr.id = any(msp.property_ids))
              and (
                msp.can_manage_maintenance
                or msp.can_create_maintenance
                or msp.can_assign_maintenance
                or msp.can_add_resolution_notes
              )
              and staff.role = 'management_staff'
              and staff.landlord_id = p_landlord_id
              and staff.archived_at is null
          )
        )
      )
  )
$$;

create or replace function public.enforce_maintenance_assignment_scope()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'UPDATE' and (
    new.unit_id is distinct from old.unit_id
    or new.landlord_id is distinct from old.landlord_id
    or new.submitted_by_profile_id is distinct from old.submitted_by_profile_id
  ) then
    raise exception 'The maintenance request unit, landlord, and submitter cannot be changed.';
  end if;

  if (tg_op = 'INSERT' and new.assigned_to_staff_id is not null)
    or (tg_op = 'UPDATE' and new.assigned_to_staff_id is distinct from old.assigned_to_staff_id)
  then
    if not public.current_user_can_assign_maintenance_unit(new.unit_id) then
      raise exception 'You do not have permission to assign maintenance for this unit.';
    end if;

    if new.assigned_to_staff_id is not null
      and not public.maintenance_assignee_allowed(new.assigned_to_staff_id, new.landlord_id, new.unit_id)
    then
      raise exception 'That staff member is not assigned to this landlord and unit.';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists maintenance_assignment_scope_check on public.maintenance_requests;
create trigger maintenance_assignment_scope_check
before insert or update of unit_id, landlord_id, submitted_by_profile_id, assigned_to_staff_id
on public.maintenance_requests
for each row
execute function public.enforce_maintenance_assignment_scope();

drop function if exists public.maintenance_assignable_units();

create or replace function public.maintenance_assignable_units()
returns table (unit_id uuid)
language sql
stable
security definer
set search_path = public
as $$
  select u.id as unit_id
  from public.units u
  join public.properties pr on pr.id = u.property_id
  where u.archived_at is null
    and pr.archived_at is null
    and public.current_user_can_assign_maintenance_unit(u.id)
  order by u.id
$$;

drop function if exists public.maintenance_assignable_staff(uuid);

create or replace function public.maintenance_assignable_staff(
  p_unit_id uuid default null
)
returns table (
  unit_id uuid,
  profile_id uuid,
  full_name text,
  email text,
  phone text,
  staff_source text
)
language sql
stable
security definer
set search_path = public
as $$
  with eligible_units as (
    select u.id as unit_id, u.property_id, pr.landlord_id
    from public.units u
    join public.properties pr on pr.id = u.property_id
    where (p_unit_id is null or u.id = p_unit_id)
      and u.archived_at is null
      and pr.archived_at is null
      and public.current_user_can_assign_maintenance_unit(u.id)
  ),
  direct_staff as (
    select
      eu.unit_id,
      staff.id as profile_id,
      staff.full_name,
      staff.email,
      staff.phone,
      case when staff.staff_type = 'freelancer' then 'IPM' else 'Landlord staff' end::text as staff_source
    from eligible_units eu
    join public.staff_permissions sp on sp.landlord_id = eu.landlord_id
    join public.profiles staff on staff.id = sp.staff_profile_id
    where public.current_profile_role() in ('landlord', 'staff')
      and sp.status = 'approved'
      and (sp.all_properties or eu.property_id = any(sp.property_ids))
      and (
        sp.can_manage_maintenance
        or sp.can_create_maintenance
        or sp.can_assign_maintenance
        or sp.can_add_resolution_notes
      )
      and staff.role = 'staff'
      and staff.archived_at is null
  ),
  company_staff as (
    select
      eu.unit_id,
      staff.id as profile_id,
      staff.full_name,
      staff.email,
      staff.phone,
      'PMC staff'::text as staff_source
    from eligible_units eu
    join public.management_landlord_permissions mlp on mlp.landlord_id = eu.landlord_id
    join public.management_staff_permissions msp on msp.management_company_id = mlp.management_company_id
    join public.profiles staff on staff.id = msp.staff_profile_id
    where (
        public.current_profile_role() = 'landlord'
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and mlp.management_company_id = public.current_management_company_id()
        )
      )
      and mlp.status = 'approved'
      and (mlp.all_properties or eu.property_id = any(mlp.property_ids))
      and (
        mlp.can_manage_maintenance
        or mlp.can_create_maintenance
        or mlp.can_assign_maintenance
        or mlp.can_add_resolution_notes
      )
      and msp.status = 'approved'
      and (msp.all_properties or eu.property_id = any(msp.property_ids))
      and (
        msp.can_manage_maintenance
        or msp.can_create_maintenance
        or msp.can_assign_maintenance
        or msp.can_add_resolution_notes
      )
      and staff.role = 'management_staff'
      and staff.landlord_id = eu.landlord_id
      and staff.archived_at is null
  )
  select distinct assignments.unit_id, assignments.profile_id, assignments.full_name,
    assignments.email, assignments.phone, assignments.staff_source
  from (
    select * from direct_staff
    union all
    select * from company_staff
  ) assignments
  order by assignments.full_name, assignments.email, assignments.unit_id
$$;

drop function if exists public.unit_assigned_staff(uuid);

create or replace function public.unit_assigned_staff(
  p_unit_id uuid
)
returns table (
  profile_id uuid,
  full_name text,
  email text,
  phone text,
  assignment_type text
)
language sql
stable
security definer
set search_path = public
as $$
  with requested_unit as (
    select u.id as unit_id, u.property_id, pr.landlord_id
    from public.units u
    join public.properties pr on pr.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and pr.archived_at is null
      and (
        (public.current_profile_role() = 'landlord' and pr.landlord_id = auth.uid())
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(u.id)
        )
      )
  ),
  direct_staff as (
    select
      staff.id as profile_id,
      staff.full_name,
      staff.email,
      staff.phone,
      case when staff.staff_type = 'freelancer' then 'IPM' else 'Landlord staff' end::text as assignment_type
    from requested_unit ru
    join public.staff_permissions sp on sp.landlord_id = ru.landlord_id
    join public.profiles staff on staff.id = sp.staff_profile_id
    where public.current_profile_role() = 'landlord'
      and sp.status = 'approved'
      and (sp.all_properties or ru.property_id = any(sp.property_ids))
      and staff.role = 'staff'
      and staff.archived_at is null
  ),
  company_staff as (
    select
      staff.id as profile_id,
      staff.full_name,
      staff.email,
      staff.phone,
      'PMC staff'::text as assignment_type
    from requested_unit ru
    join public.management_landlord_permissions mlp on mlp.landlord_id = ru.landlord_id
    join public.management_staff_permissions msp on msp.management_company_id = mlp.management_company_id
    join public.profiles staff on staff.id = msp.staff_profile_id
    where (
        public.current_profile_role() = 'landlord'
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and mlp.management_company_id = public.current_management_company_id()
        )
      )
      and mlp.status = 'approved'
      and (mlp.all_properties or ru.property_id = any(mlp.property_ids))
      and msp.status = 'approved'
      and (msp.all_properties or ru.property_id = any(msp.property_ids))
      and staff.role = 'management_staff'
      and staff.landlord_id = ru.landlord_id
      and staff.archived_at is null
  )
  select distinct assignments.profile_id, assignments.full_name, assignments.email,
    assignments.phone, assignments.assignment_type
  from (
    select * from direct_staff
    union all
    select * from company_staff
  ) assignments
  order by assignments.full_name, assignments.email
$$;

insert into public.pricing_plans (
  country_id,
  country_code,
  country_name,
  currency_code,
  account_type,
  plan_key,
  plan_name,
  display_order,
  monthly_amount,
  yearly_amount,
  custom_price_label,
  description,
  limits_summary,
  property_limit,
  unit_limit,
  personal_staff_limit,
  partner_connection_limit,
  landlord_limit,
  properties_per_landlord_limit,
  staff_limit,
  cta_label,
  cta_href,
  popular,
  public_active
)
select
  c.id,
  seed.country_code,
  seed.country_name,
  seed.currency_code,
  seed.account_type,
  seed.plan_key,
  seed.plan_name,
  seed.display_order,
  seed.monthly_amount,
  seed.yearly_amount,
  seed.custom_price_label,
  seed.description,
  seed.limits_summary,
  seed.property_limit,
  seed.unit_limit,
  seed.personal_staff_limit,
  seed.partner_connection_limit,
  seed.landlord_limit,
  seed.properties_per_landlord_limit,
  seed.staff_limit,
  seed.cta_label,
  seed.cta_href,
  seed.popular,
  true
from (
  values
    ('ZW', 'Zimbabwe', 'USD', 'landlord', 'free', 'Free', 10, 0::numeric, 0::numeric, null::text, 'For one-unit landlords and landlords invited by an IPM or PMC.', '1 property, 1 unit, Finance page, 0 personal staff, 1 IPM or PMC connection', 1, 1, 0, 1, 0, 0, 0, 'Sign up for free', 'landlord-signup.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'landlord', 'starter', 'Starter', 20, 4::numeric, 44::numeric, null::text, 'For a small landlord who needs more than the free single-unit account.', '2 properties, 8 units, 1 staff, 1 IPM or PMC connection', 2, 8, 1, 1, 0, 0, 0, 'Enquire', 'contact.html', true),
    ('ZW', 'Zimbabwe', 'USD', 'landlord', 'growth', 'Growth', 30, 10::numeric, 110::numeric, null::text, 'For growing owners with multiple units.', '6 properties, 35 units, 3 staff, 2 IPM or PMC connections', 6, 35, 3, 2, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'landlord', 'portfolio', 'Portfolio', 40, 22::numeric, 242::numeric, null::text, 'For larger landlords with more staff and partner access.', '20 properties, 120 units, 8 staff, 5 IPM or PMC connections', 20, 120, 8, 5, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'landlord', 'custom', 'Custom', 50, 0::numeric, 0::numeric, 'From $50', 'For landlords who need custom limits and support.', 'Custom properties, units, staff, and partner connections', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'ipm', 'pro', 'Pro', 10, 15::numeric, 165::numeric, null::text, 'For Individual Portfolio Managers serving multiple landlords.', '5 landlords, 5 properties per landlord', 0, 0, 0, 0, 5, 5, 0, 'Enquire', 'contact.html', true),
    ('ZW', 'Zimbabwe', 'USD', 'ipm', 'growth', 'Growth', 20, 35::numeric, 385::numeric, null::text, 'For IPMs growing their landlord portfolio.', '15 landlords, 12 properties per landlord', 0, 0, 0, 0, 15, 12, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'ipm', 'portfolio', 'Portfolio', 30, 70::numeric, 770::numeric, null::text, 'For established IPMs managing many landlords.', '40 landlords, 30 properties per landlord', 0, 0, 0, 0, 40, 30, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'ipm', 'custom', 'Custom', 40, 0::numeric, 0::numeric, 'From $100', 'For IPMs who need custom landlord and property limits.', 'Custom landlord and property limits', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'pmc', 'starter', 'Starter', 10, 30::numeric, 330::numeric, null::text, 'For Property Management Companies starting on Mushavo Homes.', '3 landlords, 15 properties, 75 units, 5 staff', 15, 75, 0, 0, 3, 0, 5, 'Enquire', 'contact.html', true),
    ('ZW', 'Zimbabwe', 'USD', 'pmc', 'growth', 'Growth', 20, 75::numeric, 825::numeric, null::text, 'For PMCs managing a growing portfolio.', '12 landlords, 75 properties, 400 units, 15 staff', 75, 400, 0, 0, 12, 0, 15, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'pmc', 'business', 'Business', 30, 150::numeric, 1650::numeric, null::text, 'For larger PMCs with bigger teams and portfolios.', '35 landlords, 250 properties, 1500 units, 40 staff', 250, 1500, 0, 0, 35, 0, 40, 'Enquire', 'contact.html', false),
    ('ZW', 'Zimbabwe', 'USD', 'pmc', 'custom', 'Custom', 40, 0::numeric, 0::numeric, 'From $250', 'For PMCs that need custom limits and onboarding.', 'Custom landlords, properties, units, and staff', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'landlord', 'free', 'Free', 10, 0::numeric, 0::numeric, null::text, 'For one-unit landlords and landlords invited by an IPM or PMC.', '1 property, 1 unit, Finance page, 0 personal staff, 1 IPM or PMC connection', 1, 1, 0, 1, 0, 0, 0, 'Sign up for free', 'landlord-signup.html', false),
    ('MY', 'Malaysia', 'MYR', 'landlord', 'starter', 'Starter', 20, 19::numeric, 209::numeric, null::text, 'For a small landlord who needs more than the free single-unit account.', '2 properties, 8 units, 1 staff, 1 IPM or PMC connection', 2, 8, 1, 1, 0, 0, 0, 'Enquire', 'contact.html', true),
    ('MY', 'Malaysia', 'MYR', 'landlord', 'growth', 'Growth', 30, 59::numeric, 649::numeric, null::text, 'For growing owners with multiple units.', '6 properties, 35 units, 3 staff, 2 IPM or PMC connections', 6, 35, 3, 2, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'landlord', 'portfolio', 'Portfolio', 40, 149::numeric, 1639::numeric, null::text, 'For larger landlords with more staff and partner access.', '20 properties, 120 units, 8 staff, 5 IPM or PMC connections', 20, 120, 8, 5, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'landlord', 'custom', 'Custom', 50, 0::numeric, 0::numeric, 'From RM349', 'For landlords who need custom limits and support.', 'Custom properties, units, staff, and partner connections', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'ipm', 'pro', 'Pro', 10, 129::numeric, 1419::numeric, null::text, 'For Individual Portfolio Managers serving multiple landlords.', '5 landlords, 5 properties per landlord', 0, 0, 0, 0, 5, 5, 0, 'Enquire', 'contact.html', true),
    ('MY', 'Malaysia', 'MYR', 'ipm', 'growth', 'Growth', 20, 299::numeric, 3289::numeric, null::text, 'For IPMs growing their landlord portfolio.', '15 landlords, 12 properties per landlord', 0, 0, 0, 0, 15, 12, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'ipm', 'portfolio', 'Portfolio', 30, 599::numeric, 6589::numeric, null::text, 'For established IPMs managing many landlords.', '40 landlords, 30 properties per landlord', 0, 0, 0, 0, 40, 30, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'ipm', 'custom', 'Custom', 40, 0::numeric, 0::numeric, 'From RM899', 'For IPMs who need custom landlord and property limits.', 'Custom landlord and property limits', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'pmc', 'starter', 'Starter', 10, 249::numeric, 2739::numeric, null::text, 'For Property Management Companies starting on Mushavo Homes.', '3 landlords, 15 properties, 75 units, 5 staff', 15, 75, 0, 0, 3, 0, 5, 'Enquire', 'contact.html', true),
    ('MY', 'Malaysia', 'MYR', 'pmc', 'growth', 'Growth', 20, 649::numeric, 7139::numeric, null::text, 'For PMCs managing a growing portfolio.', '12 landlords, 75 properties, 400 units, 15 staff', 75, 400, 0, 0, 12, 0, 15, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'pmc', 'business', 'Business', 30, 1299::numeric, 14289::numeric, null::text, 'For larger PMCs with bigger teams and portfolios.', '35 landlords, 250 properties, 1500 units, 40 staff', 250, 1500, 0, 0, 35, 0, 40, 'Enquire', 'contact.html', false),
    ('MY', 'Malaysia', 'MYR', 'pmc', 'custom', 'Custom', 40, 0::numeric, 0::numeric, 'From RM1,999', 'For PMCs that need custom limits and onboarding.', 'Custom landlords, properties, units, and staff', 0, 0, 0, 0, 0, 0, 0, 'Enquire', 'contact.html', false)
) as seed(
  country_code,
  country_name,
  currency_code,
  account_type,
  plan_key,
  plan_name,
  display_order,
  monthly_amount,
  yearly_amount,
  custom_price_label,
  description,
  limits_summary,
  property_limit,
  unit_limit,
  personal_staff_limit,
  partner_connection_limit,
  landlord_limit,
  properties_per_landlord_limit,
  staff_limit,
  cta_label,
  cta_href,
  popular
)
left join public.countries c
  on upper(coalesce(c.code, '')) = seed.country_code
  and c.archived_at is null
where seed.currency_code = 'USD'
on conflict (country_code, account_type, plan_key) do nothing;

grant usage on schema public to anon, authenticated;
grant usage on type
  public.user_role,
  public.subscription_status,
  public.unit_status,
  public.lease_status,
  public.payment_method,
  public.submission_status,
  public.maintenance_status,
  public.priority_level,
  public.notification_type
to anon, authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
revoke all on public.push_subscriptions from public, anon, authenticated;
grant select on public.push_subscriptions to authenticated;
grant insert on public.enquiries to anon;
grant select, update, delete on public.enquiries to authenticated;
grant select on public.pricing_plans to anon, authenticated;
-- The public listings page looks up only its selected market's configured currency.
-- Anonymous rows remain restricted by the existing active-country SELECT policy.
grant select (id, currency_code, archived_at) on table public.countries to anon;
grant insert, update, delete on public.pricing_plans to authenticated;
revoke execute on function public.create_super_admin(text, text) from public, anon, authenticated;
grant execute on function public.get_current_profile() to authenticated;
revoke execute on function public.upsert_push_subscription(text, text, text, text, text, text, text) from public, anon;
revoke execute on function public.delete_push_subscription(text) from public, anon;
grant execute on function public.upsert_push_subscription(text, text, text, text, text, text, text) to authenticated;
grant execute on function public.delete_push_subscription(text) to authenticated;
grant execute on function public.is_super_admin_profile(uuid) to authenticated;
grant execute on function public.admin_note_assignees() to authenticated;
grant execute on function public.is_management_leader_for_company(uuid) to authenticated;
grant execute on function public.is_management_staff_for_company(uuid) to authenticated;
grant execute on function public.validate_invite_token(text) to anon, authenticated;
grant execute on function public.register_free_landlord(text, text, uuid) to authenticated;
grant execute on function public.signup_identity_exists(text, text) to anon, authenticated;
grant execute on function public.tenant_signup_identity_exists(text, text, text) to anon, authenticated;
grant execute on function public.register_tenant_account(text, text, text, uuid) to authenticated;
grant execute on function public.search_landlord_by_email(text) to authenticated;
grant execute on function public.search_tenant_by_email(text) to authenticated;
grant execute on function public.validate_landlord_code(text) to anon, authenticated;
grant execute on function public.register_staff_with_landlord_code(text, text, text) to authenticated;
grant execute on function public.request_staff_landlord_access(text) to authenticated;
grant execute on function public.request_staff_landlord_access_by_email(text) to authenticated;
grant execute on function public.invite_landlord_from_ipm(text) to authenticated;
grant execute on function public.approve_staff_landlord_request(uuid) to authenticated;
grant execute on function public.approve_staff_landlord_request_with_permissions(uuid, jsonb) to authenticated;
grant execute on function public.reject_staff_landlord_request(uuid) to authenticated;
grant execute on function public.switch_staff_landlord(uuid) to authenticated;
grant execute on function public.request_management_landlord_access(text) to authenticated;
grant execute on function public.request_management_landlord_access_by_email(text) to authenticated;
grant execute on function public.invite_landlord_from_management(text) to authenticated;
grant execute on function public.approve_management_landlord_request(uuid) to authenticated;
grant execute on function public.approve_management_landlord_request_with_permissions(uuid, jsonb) to authenticated;
grant execute on function public.unassign_management_landlord_permission(uuid) to authenticated;
grant execute on function public.drop_partner_landlord(text, uuid) to authenticated;
grant execute on function public.update_partner_landlord_contract(text, uuid, date, date) to authenticated;
grant execute on function public.reject_management_landlord_request(uuid) to authenticated;
grant execute on function public.regenerate_landlord_code() to authenticated;
grant execute on function public.check_lease_expiries() to authenticated;
grant execute on function public.accept_payment_submission(uuid) to authenticated;
grant execute on function public.current_user_can_access_lease_finance(uuid) to authenticated;
grant execute on function public.current_user_can_manage_lease_finance(uuid) to authenticated;
grant execute on function public.ensure_rent_charges_for_lease(uuid, date) to authenticated;
grant execute on function public.ensure_deposit_charge_for_lease(uuid) to authenticated;
grant execute on function public.recalculate_charge_paid(uuid) to authenticated;
grant execute on function public.allocate_payment_to_charge(uuid, uuid, numeric) to authenticated;
grant execute on function public.link_current_tenant_account() to authenticated;
grant execute on function public.accept_tenant_invite(uuid) to authenticated;
grant execute on function public.accept_tenant_invite(uuid, text, text, text) to authenticated;
grant execute on function public.respond_tenant_link_request(uuid, boolean) to authenticated;
grant execute on function public.create_tenant_reference_request(uuid, text, text, text) to authenticated;
grant execute on function public.respond_tenant_reference_request(uuid, boolean) to authenticated;
grant execute on function public.current_tenant_landlord() to authenticated;
grant execute on function public.tenant_landlord_relationships() to authenticated;
grant execute on function public.drop_tenant_landlord(uuid) to authenticated;
grant execute on function public.tenant_unit_contacts(uuid) to authenticated;
grant execute on function public.maintenance_assignable_units() to authenticated;
grant execute on function public.maintenance_assignable_staff(uuid) to authenticated;
grant execute on function public.unit_assigned_staff(uuid) to authenticated;
grant execute on function public.lease_document_lease_id(text) to authenticated;
grant execute on function public.can_read_lease_document(text) to authenticated;
grant execute on function public.can_manage_lease_document(text) to authenticated;
grant execute on function public.media_object_row_id(text) to authenticated;
grant execute on function public.can_read_payment_proof(text) to authenticated;
grant execute on function public.can_manage_payment_proof(text) to authenticated;
grant execute on function public.can_read_maintenance_photo(text) to authenticated;
grant execute on function public.can_manage_maintenance_photo(text) to authenticated;
revoke all on public.property_inspections from authenticated;
revoke all on public.inspection_files from authenticated;
grant select, delete on public.property_inspections to authenticated;
grant select, delete on public.inspection_files to authenticated;
revoke insert, update on public.unit_listings from authenticated;
grant select on public.unit_listings to authenticated;
grant select, insert, update on public.listing_leads to authenticated;
grant select, insert, update on public.viewing_requests to authenticated;
grant select, insert, update on public.lead_followups to authenticated;
grant select, insert on public.lead_activity to authenticated;
grant execute on function public.inspection_file_inspection_id(text) to authenticated;
grant execute on function public.can_create_inspection_for_unit(uuid) to authenticated;
grant execute on function public.can_access_inspection(uuid) to authenticated;
grant execute on function public.can_manage_inspection(uuid) to authenticated;
grant execute on function public.can_read_inspection_file(text) to authenticated;
grant execute on function public.can_manage_inspection_file(text) to authenticated;
grant execute on function public.tenant_sign_inspection(uuid, text) to authenticated;
revoke execute on function public.save_property_inspection(uuid, uuid, text, text, date, timestamptz, uuid, jsonb, jsonb, text, numeric, text) from public, anon;
revoke execute on function public.lock_property_inspection(uuid) from public, anon;
revoke execute on function public.register_inspection_file(uuid, text, text, text, text, text, bigint) from public, anon;
revoke execute on function public.get_my_property_inspections() from public, anon;
grant execute on function public.save_property_inspection(uuid, uuid, text, text, date, timestamptz, uuid, jsonb, jsonb, text, numeric, text) to authenticated;
grant execute on function public.lock_property_inspection(uuid) to authenticated;
grant execute on function public.register_inspection_file(uuid, text, text, text, text, text, bigint) to authenticated;
grant execute on function public.get_my_property_inspections() to authenticated;
grant execute on function public.get_public_unit_listings(uuid, text, numeric, numeric, numeric, text) to anon, authenticated;
grant execute on function public.submit_listing_lead(uuid, text, text, text, text, timestamptz) to anon, authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;
revoke execute on function public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]) from public, anon;
grant execute on function public.upsert_unit_listing(uuid, text, text, text, text, text, date, boolean, boolean, text[], text[]) to authenticated;
revoke execute on function public.can_manage_listing_photo(text) from public, anon;
grant execute on function public.can_manage_listing_photo(text) to authenticated;
grant execute on function public.get_listing_leads(text) to authenticated;
grant execute on function public.set_listing_lead_status(uuid, text, text) to authenticated;
grant execute on function public.toggle_listing_lead_saved(uuid, boolean) to authenticated;
grant execute on function public.schedule_listing_viewing(uuid, timestamptz, text) to authenticated;
grant execute on function public.add_listing_lead_followup(uuid, timestamptz, text, uuid) to authenticated;
grant execute on function public.complete_listing_followup(uuid) to authenticated;
grant execute on function public.convert_listing_lead(uuid) to authenticated;
revoke execute on function public.attach_payment_proof(uuid, text, text, integer) from public, anon;
revoke execute on function public.attach_payment_record_proof(uuid, text, text, integer) from public, anon;
revoke execute on function public.attach_maintenance_photo(uuid, text, text, integer) from public, anon;
revoke execute on function public.tenant_signup_identity_exists(text, text, text) from public;
revoke execute on function public.register_tenant_account(text, text, text, uuid) from public, anon;
revoke execute on function public.link_current_tenant_account() from public, anon;
revoke execute on function public.accept_tenant_invite(uuid) from public, anon;
revoke execute on function public.accept_tenant_invite(uuid, text, text, text) from public, anon;
revoke execute on function public.respond_tenant_link_request(uuid, boolean) from public, anon;
revoke execute on function public.create_tenant_reference_request(uuid, text, text, text) from public, anon;
revoke execute on function public.respond_tenant_reference_request(uuid, boolean) from public, anon;
revoke execute on function public.current_tenant_landlord() from public, anon;
revoke execute on function public.tenant_landlord_relationships() from public, anon;
revoke execute on function public.drop_tenant_landlord(uuid) from public, anon;
revoke execute on function public.create_tenant_invite(uuid, text, text, text, text) from public, anon;
revoke execute on function public.tenant_unit_contacts(uuid) from public, anon;
revoke execute on function public.delete_landlord_account(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.delete_tenant_account(uuid) from public, anon, authenticated;
revoke execute on function public.delete_staff_account(uuid) from public, anon, authenticated;
revoke execute on function public.unarchive_landlord_account(uuid) from public, anon, authenticated;
revoke execute on function public.unarchive_staff_account(uuid) from public, anon, authenticated;
revoke execute on function public.unarchive_management_company(uuid) from public, anon, authenticated;
revoke execute on function public.permanently_delete_landlord_account(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.permanently_delete_tenant_account(uuid) from public, anon, authenticated;
revoke execute on function public.permanently_delete_staff_account(uuid) from public, anon, authenticated;
revoke execute on function public.permanently_delete_management_company(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.permanently_delete_management_staff_account(uuid) from public, anon, authenticated;
grant execute on function public.attach_payment_proof(uuid, text, text, integer) to authenticated;
grant execute on function public.attach_payment_record_proof(uuid, text, text, integer) to authenticated;
grant execute on function public.attach_maintenance_photo(uuid, text, text, integer) to authenticated;
grant execute on function public.delete_landlord_account(uuid, uuid) to authenticated;
grant execute on function public.delete_tenant_account(uuid) to authenticated;
grant execute on function public.delete_staff_account(uuid) to authenticated;
grant execute on function public.create_tenant_invite(uuid, text, text, text, text) to authenticated;
grant execute on function public.respond_tenant_link_request(uuid, boolean) to authenticated;
grant execute on function public.create_tenant_reference_request(uuid, text, text, text) to authenticated;
grant execute on function public.respond_tenant_reference_request(uuid, boolean) to authenticated;
grant execute on function public.current_tenant_landlord() to authenticated;
grant execute on function public.tenant_landlord_relationships() to authenticated;
grant execute on function public.drop_tenant_landlord(uuid) to authenticated;
grant execute on function public.tenant_unit_contacts(uuid) to authenticated;
grant execute on function public.unarchive_landlord_account(uuid) to authenticated;
grant execute on function public.unarchive_staff_account(uuid) to authenticated;
grant execute on function public.unarchive_management_company(uuid) to authenticated;
grant execute on function public.permanently_delete_landlord_account(uuid, uuid) to authenticated;
grant execute on function public.permanently_delete_tenant_account(uuid) to authenticated;
grant execute on function public.permanently_delete_staff_account(uuid) to authenticated;
grant execute on function public.permanently_delete_management_company(uuid, uuid) to authenticated;
grant execute on function public.permanently_delete_management_staff_account(uuid) to authenticated;

-- PHASE 7 - PERMISSION MATRIX AND AUDIT CONTROL
create table if not exists public.audit_logs (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  actor_profile_id uuid references public.profiles(id) on delete set null,
  actor_role text,
  action text not null,
  target_table text not null,
  target_id uuid,
  landlord_id uuid,
  country_id uuid references public.countries(id) on delete set null,
  details jsonb not null default '{}'::jsonb
);

create index if not exists audit_logs_created_at_idx on public.audit_logs (created_at desc);
create index if not exists audit_logs_actor_profile_id_idx on public.audit_logs (actor_profile_id);
create index if not exists audit_logs_country_id_idx on public.audit_logs (country_id);
create index if not exists audit_logs_target_table_idx on public.audit_logs (target_table);

alter table public.audit_logs enable row level security;

drop policy if exists audit_logs_select_admin_scope on public.audit_logs;
create policy audit_logs_select_admin_scope on public.audit_logs
for select to authenticated
using (
  exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.role = 'super_admin'
  )
);

grant select on public.audit_logs to authenticated;

do $$
declare
  permission_table text;
  permission_column text;
begin
  foreach permission_table in array array[
    'staff_permissions',
    'management_landlord_permissions',
    'management_staff_permissions'
  ] loop
    if to_regclass('public.' || permission_table) is not null then
      foreach permission_column in array array[
        'can_view_properties','can_add_properties','can_edit_properties','can_archive_properties',
        'can_view_units','can_add_units','can_edit_units','can_archive_units','can_mark_units_vacant',
        'can_view_tenants','can_add_tenants','can_edit_tenants','can_archive_tenants',
        'can_view_leases','can_create_leases','can_edit_leases','can_terminate_leases',
        'can_view_lease_documents','can_upload_lease_documents',
        'can_manage_maintenance','can_create_maintenance','can_assign_maintenance','can_add_resolution_notes',
        'can_view_payments','can_log_payments','can_reject_payments','can_view_payment_proofs','can_verify_payments',
        'can_manage_leases','can_manage_staff','can_publish_listings','can_manage_leads','can_schedule_viewings','can_view_finance'
      ] loop
        execute format('alter table public.%I add column if not exists %I boolean not null default false', permission_table, permission_column);
      end loop;
    end if;
  end loop;
end $$;

create or replace function public.normalize_permission_dependencies()
returns trigger
language plpgsql
as $$
begin
  if coalesce(new.can_add_properties,false) or coalesce(new.can_edit_properties,false) or coalesce(new.can_archive_properties,false) then
    new.can_view_properties := true;
  end if;

  if coalesce(new.can_add_units,false) or coalesce(new.can_edit_units,false) or coalesce(new.can_archive_units,false)
     or coalesce(new.can_mark_units_vacant,false) or coalesce(new.can_publish_listings,false)
     or coalesce(new.can_manage_leads,false) or coalesce(new.can_schedule_viewings,false) then
    new.can_view_properties := true;
    new.can_view_units := true;
  end if;

  if not coalesce(new.can_view_properties,false) then
    new.can_add_properties := false;
    new.can_edit_properties := false;
    new.can_archive_properties := false;
    new.can_view_units := false;
  end if;

  if not coalesce(new.can_view_units,false) then
    new.can_add_units := false;
    new.can_edit_units := false;
    new.can_archive_units := false;
    new.can_mark_units_vacant := false;
    new.can_publish_listings := false;
    new.can_manage_leads := false;
    new.can_schedule_viewings := false;
  end if;

  if coalesce(new.can_add_tenants,false) or coalesce(new.can_edit_tenants,false) or coalesce(new.can_archive_tenants,false) then
    new.can_view_tenants := true;
  end if;

  if not coalesce(new.can_view_tenants,false) then
    new.can_add_tenants := false;
    new.can_edit_tenants := false;
    new.can_archive_tenants := false;
  end if;

  if coalesce(new.can_create_leases,false) or coalesce(new.can_edit_leases,false) or coalesce(new.can_terminate_leases,false)
     or coalesce(new.can_view_lease_documents,false) or coalesce(new.can_upload_lease_documents,false) or coalesce(new.can_manage_leases,false) then
    new.can_view_leases := true;
  end if;

  if not coalesce(new.can_view_leases,false) then
    new.can_create_leases := false;
    new.can_edit_leases := false;
    new.can_terminate_leases := false;
    new.can_view_lease_documents := false;
    new.can_upload_lease_documents := false;
    new.can_manage_leases := false;
  end if;

  if coalesce(new.can_create_maintenance,false) or coalesce(new.can_assign_maintenance,false) or coalesce(new.can_add_resolution_notes,false) then
    new.can_manage_maintenance := true;
  end if;

  if not coalesce(new.can_manage_maintenance,false) then
    new.can_create_maintenance := false;
    new.can_assign_maintenance := false;
    new.can_add_resolution_notes := false;
  end if;

  if coalesce(new.can_log_payments,false) or coalesce(new.can_reject_payments,false) or coalesce(new.can_view_payment_proofs,false)
     or coalesce(new.can_verify_payments,false) or coalesce(new.can_view_finance,false) then
    new.can_view_payments := true;
  end if;

  if not coalesce(new.can_view_payments,false) then
    new.can_log_payments := false;
    new.can_reject_payments := false;
    new.can_view_payment_proofs := false;
    new.can_verify_payments := false;
    new.can_view_finance := false;
  end if;

  if not coalesce(new.can_manage_leads,false) then
    new.can_schedule_viewings := false;
  end if;

  return new;
end;
$$;

do $$
declare
  permission_table text;
  trigger_name text;
begin
  foreach permission_table in array array[
    'staff_permissions',
    'management_landlord_permissions',
    'management_staff_permissions'
  ] loop
    if to_regclass('public.' || permission_table) is not null then
      trigger_name := 'normalize_' || permission_table || '_dependencies';
      execute format('drop trigger if exists %I on public.%I', trigger_name, permission_table);
      execute format('create trigger %I before insert or update on public.%I for each row execute function public.normalize_permission_dependencies()', trigger_name, permission_table);
    end if;
  end loop;
end $$;

create or replace function public.record_audit_event(
  p_action text,
  p_target_table text,
  p_target_id uuid default null,
  p_landlord_id uuid default null,
  p_country_id uuid default null,
  p_details jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  actor_row public.profiles%rowtype;
begin
  select * into actor_row from public.profiles where id = auth.uid();

  if auth.uid() is null or actor_row.id is null then
    raise exception 'Not authenticated';
  end if;

  insert into public.audit_logs (
    actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details
  ) values (
    actor_row.id,
    actor_row.role::text,
    p_action,
    p_target_table,
    p_target_id,
    p_landlord_id,
    p_country_id,
    coalesce(p_details, '{}'::jsonb)
  );
end;
$$;

grant execute on function public.record_audit_event(text, text, uuid, uuid, uuid, jsonb) to authenticated;

create or replace function public.audit_table_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  actor_row public.profiles%rowtype;
  row_data jsonb;
  old_data jsonb;
  new_data jsonb;
  action_name text;
  target_uuid uuid;
  landlord_uuid uuid;
  country_uuid uuid;
begin
  select * into actor_row from public.profiles where id = auth.uid();

  if tg_op = 'DELETE' then
    row_data := to_jsonb(old);
    old_data := to_jsonb(old);
    new_data := null;
    action_name := 'delete';
  elsif tg_op = 'INSERT' then
    row_data := to_jsonb(new);
    old_data := null;
    new_data := to_jsonb(new);
    action_name := 'insert';
  else
    row_data := to_jsonb(new);
    old_data := to_jsonb(old);
    new_data := to_jsonb(new);

    if coalesce(old_data->>'archived_at','') is distinct from coalesce(new_data->>'archived_at','') and coalesce(new_data->>'archived_at','') <> '' then
      action_name := 'archive';
    elsif coalesce(old_data->>'status','') is distinct from coalesce(new_data->>'status','')
      and lower(coalesce(new_data->>'status','')) in ('accepted','approved','active','verified') then
      action_name := 'approve';
    else
      action_name := 'update';
    end if;
  end if;

  begin target_uuid := nullif(row_data->>'id','')::uuid; exception when others then target_uuid := null; end;
  begin landlord_uuid := nullif(row_data->>'landlord_id','')::uuid; exception when others then landlord_uuid := null; end;

  if landlord_uuid is null and tg_table_name = 'profiles' and row_data->>'role' = 'landlord' then
    landlord_uuid := target_uuid;
  end if;

  begin country_uuid := nullif(row_data->>'country_id','')::uuid; exception when others then country_uuid := null; end;

  if country_uuid is null and landlord_uuid is not null then
    select country_id into country_uuid from public.profiles where id = landlord_uuid;
  end if;

  insert into public.audit_logs (
    actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details
  ) values (
    actor_row.id,
    actor_row.role::text,
    action_name,
    tg_table_name,
    target_uuid,
    landlord_uuid,
    country_uuid,
    jsonb_build_object('old', old_data, 'new', new_data)
  );

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

grant execute on function public.audit_table_change() to authenticated;

do $$
declare
  audit_table text;
  trigger_name text;
begin
  foreach audit_table in array array[
    'profiles','countries','pricing_plans','landlord_subscriptions','landlord_subscription_admin_notes',
    'properties','units','tenants','leases','payments','payment_submissions','lease_charges',
    'payment_allocations','lease_ledger_entries','finance_audit_events','platform_payments',
    'partner_payments','partner_reconciliations','maintenance_requests','maintenance_quotes',
    'maintenance_activity','property_inspections','inspection_files','unit_listings','listing_leads',
    'viewing_requests','lead_followups','lead_activity','staff_permissions','staff_landlord_requests',
    'management_companies','management_landlord_permissions','management_landlord_requests',
    'management_staff_permissions','admin_notes','enquiries','admin_staff_country_assignments'
  ] loop
    if to_regclass('public.' || audit_table) is not null then
      trigger_name := 'audit_' || audit_table || '_changes';
      execute format('drop trigger if exists %I on public.%I', trigger_name, audit_table);
      execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_table_change()', trigger_name, audit_table);
    end if;
  end loop;
end $$;

-- Realtime: allow the client to receive live insert/update/delete events.
-- RLS still controls which rows each signed-in account can read after a refresh.
create table if not exists public.automation_templates (
  id uuid primary key default gen_random_uuid(),
  template_key text not null unique,
  title text not null,
  message text not null,
  is_enabled boolean not null default true,
  updated_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint automation_templates_key_not_blank check (length(trim(template_key)) > 0),
  constraint automation_templates_title_not_blank check (length(trim(title)) > 0),
  constraint automation_templates_message_not_blank check (length(trim(message)) > 0)
);

create table if not exists public.automation_rules (
  id uuid primary key default gen_random_uuid(),
  rule_key text not null unique,
  name text not null,
  is_enabled boolean not null default true,
  days_before integer not null default 0 check (days_before >= 0),
  days_after integer not null default 0 check (days_after >= 0),
  threshold_days integer not null default 0 check (threshold_days >= 0),
  target_roles text[] not null default '{}'::text[],
  updated_by uuid null references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint automation_rules_key_check check (rule_key in (
    'rent_due_reminder',
    'overdue_rent_alert',
    'lease_expiry_reminder',
    'subscription_expiry_reminder',
    'maintenance_escalation',
    'payment_received_notifications'
  )),
  constraint automation_rules_name_not_blank check (length(trim(name)) > 0)
);

create table if not exists public.automation_runs (
  id uuid primary key default gen_random_uuid(),
  rule_key text not null,
  target_table text not null,
  target_id uuid not null,
  recipient_profile_id uuid null references public.profiles(id) on delete set null,
  landlord_id uuid null references public.profiles(id) on delete set null,
  dedupe_key text not null unique,
  notification_id uuid null references public.notifications(id) on delete set null,
  status text not null default 'sent',
  message text not null,
  run_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  constraint automation_runs_status_check check (status in ('sent', 'skipped', 'failed'))
);

create table if not exists public.notification_preferences (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  rent_due_reminders boolean not null default true,
  overdue_rent_alerts boolean not null default true,
  lease_expiry_reminders boolean not null default true,
  subscription_expiry_reminders boolean not null default true,
  maintenance_escalations boolean not null default true,
  payment_received_notifications boolean not null default true,
  updated_at timestamptz not null default now()
);

create index if not exists automation_runs_recipient_idx on public.automation_runs (recipient_profile_id, run_at desc);
create index if not exists automation_runs_landlord_idx on public.automation_runs (landlord_id, run_at desc);
create index if not exists automation_runs_rule_idx on public.automation_runs (rule_key, run_at desc);

drop trigger if exists automation_templates_touch_updated_at on public.automation_templates;
create trigger automation_templates_touch_updated_at
before update on public.automation_templates
for each row execute function public.touch_updated_at();

drop trigger if exists automation_rules_touch_updated_at on public.automation_rules;
create trigger automation_rules_touch_updated_at
before update on public.automation_rules
for each row execute function public.touch_updated_at();

drop trigger if exists notification_preferences_touch_updated_at on public.notification_preferences;
create trigger notification_preferences_touch_updated_at
before update on public.notification_preferences
for each row execute function public.touch_updated_at();

do $$
declare
  audit_table text;
  trigger_name text;
begin
  foreach audit_table in array array[
    'automation_templates',
    'automation_rules',
    'automation_runs',
    'notification_preferences'
  ] loop
    trigger_name := 'audit_' || audit_table || '_changes';
    execute format('drop trigger if exists %I on public.%I', trigger_name, audit_table);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_table_change()', trigger_name, audit_table);
  end loop;
end $$;

insert into public.automation_rules (rule_key, name, is_enabled, days_before, days_after, threshold_days, target_roles)
values
  ('rent_due_reminder', 'Rent due reminders', true, 5, 0, 0, array['tenant']),
  ('overdue_rent_alert', 'Overdue rent alerts', true, 0, 1, 0, array['tenant', 'landlord']),
  ('lease_expiry_reminder', 'Lease expiry reminders', true, 30, 0, 0, array['tenant', 'landlord']),
  ('subscription_expiry_reminder', 'Subscription expiry reminders', true, 7, 0, 0, array['landlord', 'staff', 'management_leader']),
  ('maintenance_escalation', 'Maintenance escalation', true, 0, 0, 3, array['landlord', 'staff']),
  ('payment_received_notifications', 'Payment received notifications', true, 0, 0, 0, array['tenant', 'landlord'])
on conflict (rule_key) do nothing;

insert into public.automation_templates (template_key, title, message)
values
  ('rent_due_reminder', 'Rent due reminder', 'Your rent for {property} / Unit {unit} is due on {date}.'),
  ('overdue_rent_alert', 'Overdue rent alert', 'Rent for {property} / Unit {unit} is overdue. Outstanding rent reminders only apply to rent payments.'),
  ('lease_expiry_reminder', 'Lease expiry reminder', 'The lease for {tenant} at {property} / Unit {unit} expires on {date}.'),
  ('subscription_expiry_reminder', 'Subscription expiry reminder', 'Your Mushavo Homes subscription expires on {date}. Please contact support if you need renewal help.'),
  ('maintenance_escalation', 'Maintenance escalation', 'Maintenance request for {property} / Unit {unit} has been open for {days} days and needs attention.'),
  ('payment_received_notifications', 'Payment received', 'Payment of {amount} for {purpose} has been recorded for {tenant}.')
on conflict (template_key) do nothing;

create or replace function public.is_admin_or_admin_staff()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.role in ('super_admin', 'admin_staff')
      and p.archived_at is null
      and p.access_suspended_at is null
  );
$$;

create or replace function public.automation_template_message(p_template_key text, p_fallback text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (
      select at.message
      from public.automation_templates at
      where at.template_key = p_template_key
        and at.is_enabled = true
      limit 1
    ),
    p_fallback
  );
$$;

create or replace function public.automation_preference_enabled(p_profile_id uuid, p_rule_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  prefs public.notification_preferences%rowtype;
begin
  select * into prefs
  from public.notification_preferences
  where profile_id = p_profile_id;

  if not found then
    return true;
  end if;

  if p_rule_key = 'rent_due_reminder' then
    return prefs.rent_due_reminders;
  elsif p_rule_key = 'overdue_rent_alert' then
    return prefs.overdue_rent_alerts;
  elsif p_rule_key = 'lease_expiry_reminder' then
    return prefs.lease_expiry_reminders;
  elsif p_rule_key = 'subscription_expiry_reminder' then
    return prefs.subscription_expiry_reminders;
  elsif p_rule_key = 'maintenance_escalation' then
    return prefs.maintenance_escalations;
  elsif p_rule_key = 'payment_received_notifications' then
    return prefs.payment_received_notifications;
  end if;

  return true;
end;
$$;

create or replace function public.create_automation_notification(
  p_rule_key text,
  p_profile_id uuid,
  p_landlord_id uuid,
  p_notification_type public.notification_type,
  p_message text,
  p_related_id uuid,
  p_target_table text,
  p_target_id uuid,
  p_dedupe_key text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  created_notification_id uuid;
begin
  if p_profile_id is null or p_dedupe_key is null then
    return false;
  end if;

  if exists (select 1 from public.automation_runs where dedupe_key = p_dedupe_key) then
    return false;
  end if;

  if not public.automation_preference_enabled(p_profile_id, p_rule_key) then
    insert into public.automation_runs (
      rule_key, target_table, target_id, recipient_profile_id, landlord_id, dedupe_key, status, message
    )
    values (
      p_rule_key, p_target_table, p_target_id, p_profile_id, p_landlord_id, p_dedupe_key, 'skipped', p_message
    )
    on conflict (dedupe_key) do nothing;
    return false;
  end if;

  insert into public.notifications (profile_id, landlord_id, type, message, related_id)
  values (p_profile_id, p_landlord_id, p_notification_type, p_message, p_related_id)
  returning id into created_notification_id;

  insert into public.automation_runs (
    rule_key, target_table, target_id, recipient_profile_id, landlord_id, dedupe_key, notification_id, status, message
  )
  values (
    p_rule_key, p_target_table, p_target_id, p_profile_id, p_landlord_id, p_dedupe_key, created_notification_id, 'sent', p_message
  )
  on conflict (dedupe_key) do nothing;

  return true;
end;
$$;

create or replace function public.run_automation_checks()
returns table(rule_key text, notifications_created integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  rule_record record;
  item_record record;
  created_count integer;
  due_date date;
  due_day integer;
  month_last_day integer;
  message_text text;
  amount_text text;
begin
  if not public.is_admin_or_admin_staff() then
    raise exception 'Only Mushavo Homes admin accounts can run automation checks.';
  end if;

  for rule_record in select * from public.automation_rules where is_enabled = true order by rule_key loop
    created_count := 0;

    if rule_record.rule_key = 'subscription_expiry_reminder' then
      for item_record in
        select ls.id, ls.landlord_id as profile_id, ls.landlord_id, ls.expires_at::date as expires_on
        from public.landlord_subscriptions ls
        join public.profiles p on p.id = ls.landlord_id
        where ls.access_suspended_at is null
          and p.archived_at is null
          and ls.status in ('trial', 'active')
          and ls.expires_at::date between current_date and (current_date + rule_record.days_before)

        union all

        select p.id, p.id as profile_id, null::uuid as landlord_id, p.staff_subscription_expires_at as expires_on
        from public.profiles p
        where p.role = 'staff'
          and p.staff_type = 'freelancer'
          and p.archived_at is null
          and p.access_suspended_at is null
          and p.staff_subscription_status in ('trial', 'active')
          and p.staff_subscription_expires_at between current_date and (current_date + rule_record.days_before)

        union all

        select mc.id, mc.leader_profile_id as profile_id, null::uuid as landlord_id, mc.subscription_expires_at as expires_on
        from public.management_companies mc
        join public.profiles p on p.id = mc.leader_profile_id
        where mc.archived_at is null
          and p.archived_at is null
          and mc.access_suspended_at is null
          and mc.subscription_status in ('trial', 'active')
          and mc.subscription_expires_at between current_date and (current_date + rule_record.days_before)
      loop
        message_text := replace(
          public.automation_template_message('subscription_expiry_reminder', 'Your Mushavo Homes subscription expires on {date}.'),
          '{date}',
          to_char(item_record.expires_on, 'Mon DD, YYYY')
        );
        if public.create_automation_notification(
          'subscription_expiry_reminder',
          item_record.profile_id,
          item_record.landlord_id,
          'subscription_expiry_reminder',
          message_text,
          item_record.id,
          'subscriptions',
          item_record.id,
          'subscription_expiry:' || item_record.id::text || ':' || item_record.expires_on::text
        ) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key = 'lease_expiry_reminder' then
      for item_record in
        select
          l.id,
          l.landlord_id,
          l.end_date,
          t.profile_id as tenant_profile_id,
          t.full_name as tenant_name,
          u.unit_number,
          p.name as property_name
        from public.leases l
        join public.tenants t on t.id = l.tenant_id
        join public.units u on u.id = l.unit_id
        join public.properties p on p.id = u.property_id
        where l.status = 'active'
          and l.end_date between current_date and (current_date + rule_record.days_before)
      loop
        message_text := public.automation_template_message('lease_expiry_reminder', 'The lease for {tenant} at {property} / Unit {unit} expires on {date}.');
        message_text := replace(message_text, '{tenant}', coalesce(item_record.tenant_name, 'Tenant'));
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{date}', to_char(item_record.end_date, 'Mon DD, YYYY'));

        if public.create_automation_notification('lease_expiry_reminder', item_record.landlord_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:landlord:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('lease_expiry_reminder', item_record.tenant_profile_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:tenant:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key = 'rent_due_reminder' then
      month_last_day := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::integer;
      for item_record in
        select
          l.id,
          l.landlord_id,
          l.start_date,
          t.profile_id as tenant_profile_id,
          u.unit_number,
          p.name as property_name
        from public.leases l
        join public.tenants t on t.id = l.tenant_id
        join public.units u on u.id = l.unit_id
        join public.properties p on p.id = u.property_id
        where l.status = 'active'
          and t.profile_id is not null
      loop
        due_day := least(extract(day from item_record.start_date)::integer, month_last_day);
        due_date := (date_trunc('month', current_date)::date + (due_day - 1));
        if current_date between (due_date - rule_record.days_before) and due_date then
          message_text := public.automation_template_message('rent_due_reminder', 'Your rent for {property} / Unit {unit} is due on {date}.');
          message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
          message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
          message_text := replace(message_text, '{date}', to_char(due_date, 'Mon DD, YYYY'));
          if public.create_automation_notification('rent_due_reminder', item_record.tenant_profile_id, item_record.landlord_id, 'rent_due_reminder', message_text, item_record.id, 'leases', item_record.id, 'rent_due:' || item_record.id::text || ':' || due_date::text) then
            created_count := created_count + 1;
          end if;
        end if;
      end loop;

    elsif rule_record.rule_key = 'overdue_rent_alert' then
      month_last_day := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::integer;
      for item_record in
        select
          l.id,
          l.landlord_id,
          l.start_date,
          t.profile_id as tenant_profile_id,
          u.unit_number,
          p.name as property_name
        from public.leases l
        join public.tenants t on t.id = l.tenant_id
        join public.units u on u.id = l.unit_id
        join public.properties p on p.id = u.property_id
        where l.status = 'active'
          and not exists (
            select 1
            from public.payments pay
            where pay.lease_id = l.id
              and coalesce(pay.payment_purpose, 'rent') = 'rent'
              and (
                pay.payment_date >= date_trunc('month', current_date)::date
                and pay.payment_date < (date_trunc('month', current_date)::date + interval '1 month')
              )
          )
      loop
        due_day := least(extract(day from item_record.start_date)::integer, month_last_day);
        due_date := (date_trunc('month', current_date)::date + (due_day - 1));
        if current_date > (due_date + rule_record.days_after) then
          message_text := public.automation_template_message('overdue_rent_alert', 'Rent for {property} / Unit {unit} is overdue.');
          message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
          message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
          message_text := replace(message_text, '{date}', to_char(due_date, 'Mon DD, YYYY'));
          if public.create_automation_notification('overdue_rent_alert', item_record.landlord_id, item_record.landlord_id, 'overdue_rent_alert', message_text, item_record.id, 'leases', item_record.id, 'overdue_rent:landlord:' || item_record.id::text || ':' || due_date::text) then
            created_count := created_count + 1;
          end if;
          if public.create_automation_notification('overdue_rent_alert', item_record.tenant_profile_id, item_record.landlord_id, 'overdue_rent_alert', message_text, item_record.id, 'leases', item_record.id, 'overdue_rent:tenant:' || item_record.id::text || ':' || due_date::text) then
            created_count := created_count + 1;
          end if;
        end if;
      end loop;

    elsif rule_record.rule_key = 'maintenance_escalation' then
      for item_record in
        select
          mr.id,
          mr.landlord_id,
          mr.assigned_to_staff_id,
          mr.created_at,
          u.unit_number,
          p.name as property_name
        from public.maintenance_requests mr
        left join public.units u on u.id = mr.unit_id
        left join public.properties p on p.id = u.property_id
        where mr.status in ('open', 'quote_requested', 'quote_sent', 'approved', 'scheduled', 'in_progress')
          and mr.created_at::date <= (current_date - rule_record.threshold_days)
      loop
        message_text := public.automation_template_message('maintenance_escalation', 'Maintenance request for {property} / Unit {unit} has been open for {days} days and needs attention.');
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{days}', greatest(0, current_date - item_record.created_at::date)::text);
        if public.create_automation_notification('maintenance_escalation', item_record.landlord_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:landlord:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('maintenance_escalation', item_record.assigned_to_staff_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:staff:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;
    end if;

    rule_key := rule_record.rule_key;
    notifications_created := created_count;
    return next;
  end loop;
end;
$$;

create or replace function public.notify_payment_recorded()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_record record;
  message_text text;
begin
  select
    l.landlord_id,
    t.profile_id as tenant_profile_id,
    t.full_name as tenant_name
  into lease_record
  from public.leases l
  left join public.tenants t on t.id = l.tenant_id
  where l.id = new.lease_id;

  message_text := public.automation_template_message('payment_received_notifications', 'Payment of {amount} for {purpose} has been recorded for {tenant}.');
  message_text := replace(message_text, '{amount}', coalesce(new.amount_paid, 0)::text);
  message_text := replace(message_text, '{purpose}', initcap(replace(coalesce(new.payment_purpose, 'rent'), '_', ' ')));
  message_text := replace(message_text, '{tenant}', coalesce(lease_record.tenant_name, 'the tenant'));

  perform public.create_automation_notification(
    'payment_received_notifications',
    lease_record.tenant_profile_id,
    lease_record.landlord_id,
    'payment_received',
    message_text,
    new.id,
    'payments',
    new.id,
    'payment_received:tenant:' || new.id::text
  );

  perform public.create_automation_notification(
    'payment_received_notifications',
    lease_record.landlord_id,
    lease_record.landlord_id,
    'payment_received',
    message_text,
    new.id,
    'payments',
    new.id,
    'payment_received:landlord:' || new.id::text
  );

  return new;
end;
$$;

drop trigger if exists payments_notify_payment_recorded on public.payments;
create trigger payments_notify_payment_recorded
after insert on public.payments
for each row execute function public.notify_payment_recorded();

alter table public.automation_templates enable row level security;
alter table public.automation_rules enable row level security;
alter table public.automation_runs enable row level security;
alter table public.notification_preferences enable row level security;

drop policy if exists automation_templates_admin_read on public.automation_templates;
create policy automation_templates_admin_read
on public.automation_templates
for select
to authenticated
using (public.is_admin_or_admin_staff());

drop policy if exists automation_templates_super_admin_write on public.automation_templates;
create policy automation_templates_super_admin_write
on public.automation_templates
for all
to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists automation_rules_admin_read on public.automation_rules;
create policy automation_rules_admin_read
on public.automation_rules
for select
to authenticated
using (public.is_admin_or_admin_staff());

drop policy if exists automation_rules_super_admin_write on public.automation_rules;
create policy automation_rules_super_admin_write
on public.automation_rules
for all
to authenticated
using (public.is_super_admin())
with check (public.is_super_admin());

drop policy if exists automation_runs_admin_or_recipient_read on public.automation_runs;
create policy automation_runs_admin_or_recipient_read
on public.automation_runs
for select
to authenticated
using (public.is_admin_or_admin_staff() or recipient_profile_id = auth.uid());

drop policy if exists automation_runs_admin_write on public.automation_runs;
create policy automation_runs_admin_write
on public.automation_runs
for all
to authenticated
using (public.is_admin_or_admin_staff())
with check (public.is_admin_or_admin_staff());

drop policy if exists notification_preferences_own_read on public.notification_preferences;
create policy notification_preferences_own_read
on public.notification_preferences
for select
to authenticated
using (profile_id = auth.uid() or public.is_admin_or_admin_staff());

drop policy if exists notification_preferences_own_write on public.notification_preferences;
create policy notification_preferences_own_write
on public.notification_preferences
for all
to authenticated
using (profile_id = auth.uid() or public.is_admin_or_admin_staff())
with check (profile_id = auth.uid() or public.is_admin_or_admin_staff());

grant select on table public.automation_templates, public.automation_rules, public.automation_runs, public.notification_preferences to authenticated;
grant insert, update, delete on table public.automation_templates, public.automation_rules to authenticated;
grant insert, update on table public.automation_runs, public.notification_preferences to authenticated;
grant execute on function public.is_admin_or_admin_staff() to authenticated;
grant execute on function public.automation_template_message(text, text) to authenticated;
grant execute on function public.automation_preference_enabled(uuid, text) to authenticated;
-- Internal writer: only the owner-backed payment trigger and automation runner call it.
revoke execute on function public.create_automation_notification(text, uuid, uuid, public.notification_type, text, uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function public.run_automation_checks() to authenticated;

do $$
declare
  realtime_table text;
begin
  foreach realtime_table in array array[
    'profiles',
    'countries',
    'pricing_plans',
    'landlord_subscriptions',
    'landlord_subscription_admin_notes',
    'properties',
    'units',
    'tenants',
    'leases',
    'payments',
    'payment_submissions',
    'lease_charges',
    'payment_allocations',
    'lease_ledger_entries',
    'finance_audit_events',
    'platform_payments',
    'partner_payments',
    'partner_reconciliations',
    'maintenance_requests',
    'maintenance_quotes',
    'maintenance_activity',
    'property_inspections',
    'inspection_files',
    'unit_listings',
    'listing_leads',
    'viewing_requests',
    'lead_followups',
    'lead_activity',
    'notifications',
    'staff_permissions',
    'staff_landlord_requests',
    'management_companies',
    'management_landlord_permissions',
    'management_landlord_requests',
    'management_staff_permissions',
    'invite_tokens',
    'admin_notes',
    'audit_logs',
    'enquiries',
    'automation_templates',
    'automation_rules',
    'automation_runs',
    'notification_preferences',
    'admin_staff_country_assignments'
  ]
  loop
    if to_regclass(format('public.%I', realtime_table)) is not null then
      begin
        execute format('alter publication supabase_realtime add table public.%I', realtime_table);
      exception
        when duplicate_object then null;
        when undefined_object then null;
      end;
    end if;
  end loop;
end $$;

commit;

-- SUPER ADMIN BOOTSTRAP
-- Create the initial super administrator only through a private, authenticated
-- deployment process. Never store an administrator email or password in source
-- control, SQL schema files, browser code, or deployment logs.

-- Platform payment currency is a receipt snapshot; historical currencies are never inferred.
alter table public.platform_payments add column if not exists currency_code text;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conrelid = 'public.platform_payments'::regclass
                   and conname = 'platform_payments_currency_code_check') then
    alter table public.platform_payments add constraint platform_payments_currency_code_check
      check (currency_code is null or currency_code ~ '^[A-Z]{3}$');
  end if;
end;
$$;

create or replace function public.enforce_platform_payment_currency()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.currency_code is null then
    raise exception 'Record the original payment currency before saving.' using errcode = '23514';
  elsif tg_op = 'UPDATE' then
    if old.currency_code is not null and new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded payment currency cannot be changed.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.enforce_platform_payment_currency() from public;
drop trigger if exists platform_payment_currency_guard on public.platform_payments;
create trigger platform_payment_currency_guard before insert or update of currency_code on public.platform_payments
for each row execute function public.enforce_platform_payment_currency();
notify pgrst, 'reload schema';

-- Deposit receipts must never turn a partially paid deposit into a paid lease flag.
-- Retain existing lease attestations (including unverifiable historical flags).
-- New verified receipts are derived at read time; pending proofs are never receipts.
drop trigger if exists payments_mark_lease_deposit_paid on public.payments;
drop function if exists public.mark_lease_deposit_paid_from_payment();

create schema if not exists mushavo_private;
grant usage on schema mushavo_private to authenticated;
create or replace function mushavo_private.verified_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_total$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(p.amount_paid), 0) from public.payments p
    where p.lease_id = p_lease_id and (p.payment_purpose = 'deposit'
      or (p.payment_purpose = 'rent' and btrim(p.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_total$;
revoke all on function mushavo_private.verified_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.verified_deposit_total(uuid) to authenticated;

-- PostgREST computed field, requested only on views that display lease finances.
create or replace function public.verified_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.verified_deposit_total($1.id) $deposit_field$;
revoke all on function public.verified_deposit_total(public.leases) from public, anon;
grant execute on function public.verified_deposit_total(public.leases) to authenticated;

-- A separately named field prevents an unverified claim from becoming a receipt.
create or replace function mushavo_private.pending_deposit_total(p_lease_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $deposit_pending$
  select case when public.current_user_can_access_lease_finance(p_lease_id) then (
    select coalesce(sum(s.amount_claimed), 0) from public.payment_submissions s
    join public.leases l on l.id = s.lease_id and l.tenant_id = s.tenant_id
    where s.lease_id = p_lease_id and s.status = 'pending' and (s.payment_purpose = 'deposit'
      or (s.payment_purpose = 'rent' and btrim(s.rent_period_label) ~* '^deposit\y'))
  ) end;
$deposit_pending$;
revoke all on function mushavo_private.pending_deposit_total(uuid) from public, anon;
grant execute on function mushavo_private.pending_deposit_total(uuid) to authenticated;
create or replace function public.pending_deposit_total(public.leases)
returns numeric language sql stable security invoker set search_path = ''
as $deposit_field$ select mushavo_private.pending_deposit_total($1.id) $deposit_field$;
revoke all on function public.pending_deposit_total(public.leases) from public, anon;
grant execute on function public.pending_deposit_total(public.leases) to authenticated;

-- Reject, rather than silently change, a financial settlement inconsistent with evidence.
-- Existing settlement rows are not backfilled. Notes-only SQL updates are unaffected.
create or replace function mushavo_private.check_deposit_settlement_funds()
returns trigger language plpgsql security invoker set search_path = ''
as $settlement$
declare
  l public.leases%rowtype;
  verified numeric;
  held numeric;
begin
  select * into l from public.leases where id = new.lease_id;
  if not found or l.landlord_id is distinct from new.landlord_id or l.tenant_id is distinct from new.tenant_id then
    raise exception 'Settlement must match the visible tenant, landlord and lease.';
  end if;
  if tg_op = 'UPDATE' and old.lease_id = new.lease_id and old.landlord_id = new.landlord_id
     and old.tenant_id = new.tenant_id and old.status = new.status
     and old.settled_at is not distinct from new.settled_at and old.deposit_amount = new.deposit_amount
     and old.deductions_amount = new.deductions_amount and old.refund_amount = new.refund_amount then
    return new;
  end if;
  verified := mushavo_private.verified_deposit_total(l.id);
  if verified is null or verified > l.deposit_amount or (l.deposit_paid and verified > 0 and verified < l.deposit_amount) then
    raise exception 'Review deposit receipts before changing settlement amounts or status.';
  end if;
  held := case when l.deposit_paid then l.deposit_amount else verified end;
  if new.deposit_amount is distinct from held or new.deductions_amount not between 0 and held
     or new.refund_amount is distinct from held - new.deductions_amount then
    raise exception 'Refund and deductions must reconcile with the deposit actually collected. Refresh the lease before saving.';
  end if;
  return new;
end;
$settlement$;
revoke all on function mushavo_private.check_deposit_settlement_funds() from public, anon, authenticated;
drop trigger if exists deposit_settlements_check_funds on public.deposit_settlements;
create trigger deposit_settlements_check_funds before insert or update on public.deposit_settlements
for each row execute function mushavo_private.check_deposit_settlement_funds();
notify pgrst, 'reload schema';

-- Audit fixes: read-only active rent and atomic, lease-scoped payment review.
create or replace function public.get_active_rent_periods(p_lease_id uuid default null)
returns table(lease_id uuid, period_start date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = ''
as $$
 with active as (
   select l.* from public.leases l where l.status='active' and (p_lease_id is null or l.id=p_lease_id)
     and public.current_user_can_access_lease_finance(l.id)
 ), c as (
   select c.* from public.lease_charges c join active l on l.id=c.lease_id
   where c.charge_type='rent' and c.voided_at is null and c.charge_status<>'void'
 ), p as (
   select p.* from public.payments p join active l on l.id=p.lease_id
   where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
 ), a as (
   select a.*, c.lease_id charge_lease,p.lease_id pay_lease from public.payment_allocations a
   left join c on c.id=a.charge_id left join p on p.id=a.payment_id
   where p.id is not null or c.id is not null
 ), cp as (
   select charge_id,sum(amount) paid from a group by charge_id
 ), remainder as (
   select p.*,p.amount_paid-coalesce(ap.total,0) rest from p left join
     (select payment_id,sum(amount) total from a group by payment_id) ap on ap.payment_id=p.id
 ), direct as (
   select lease_id,date_trunc('month',coalesce(rent_period_start,payment_date))::date m,sum(rest) paid
   from remainder where rest>0 group by 1,2
 ), proofs as (
   select s.lease_id,date_trunc('month',coalesce(s.rent_period_start,s.payment_date))::date m,sum(s.amount_claimed) claimed
   from public.payment_submissions s join active l on l.id=s.lease_id and l.tenant_id=s.tenant_id
   where s.status='pending' and s.payment_purpose='rent' and coalesce(s.rent_period_label,'') !~* '^(deposit\y|other(:|$))' group by 1,2
 ), periods as (
   select l.id,m.d::date m,coalesce(c.amount,l.monthly_rent) due,coalesce(cp.paid,0)+coalesce(d.paid,0) paid,
          coalesce(pr.claimed,0) claimed, coalesce(c.due_date,l.start_date)<=current_date is_due
   from active l cross join lateral generate_series(date_trunc('month',l.start_date),date_trunc('month',least(current_date,l.end_date)),interval '1 month') m(d)
   left join c on c.lease_id=l.id and date_trunc('month',c.period_start)=m.d
   left join cp on cp.charge_id=c.id left join direct d on d.lease_id=l.id and d.m=m.d
   left join proofs pr on pr.lease_id=l.id and pr.m=m.d
   where c.id is not null or not exists(select 1 from public.lease_charges v where v.lease_id=l.id and v.charge_type='rent' and date_trunc('month',v.period_start)=m.d)
 ), bad as (
   select l.id from active l where
     exists(select 1 from a where (a.charge_lease=l.id or a.pay_lease=l.id) and a.charge_lease is distinct from a.pay_lease)
     or exists(select 1 from c left join cp on cp.charge_id=c.id where c.lease_id=l.id and
       (c.tenant_id<>l.tenant_id or c.landlord_id<>l.landlord_id or c.period_start is null or c.amount_paid<>coalesce(cp.paid,0)))
     or exists(select 1 from c where c.lease_id=l.id group by date_trunc('month',c.period_start) having count(*)>1)
     or exists(select 1 from remainder r where r.lease_id=l.id and (r.rest<0 or (r.rest>0 and
       (coalesce(r.rent_period_start,r.payment_date) is null or date_trunc('month',coalesce(r.rent_period_start,r.payment_date))<>date_trunc('month',coalesce(r.rent_period_end,r.rent_period_start,r.payment_date))))))
     or exists(select 1 from direct d where d.lease_id=l.id and
       (d.m < date_trunc('month',l.start_date) or d.m > date_trunc('month',l.end_date)
        or (d.m <= date_trunc('month',current_date) and not exists(select 1 from periods x where x.id=l.id and x.m=d.m))))
     or exists(select 1 from periods x where x.id=l.id and x.paid>x.due)
 )
 select x.id,x.m,x.due,x.paid,x.claimed,null::text from periods x where x.is_due and x.due>x.paid and not exists(select 1 from bad b where b.id=x.id)
 union all select b.id,null::date,null::numeric,null::numeric,null::numeric,'Rent records need reconciliation.' from bad b
$$;
revoke all on function public.get_active_rent_periods(uuid) from public,anon;
grant execute on function public.get_active_rent_periods(uuid) to authenticated;

create schema if not exists mushavo_private;
grant usage on schema mushavo_private to authenticated;
create or replace function mushavo_private.can_review_rent(p_lease uuid, p_reject boolean)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(select 1 from public.leases l join public.units u on u.id=l.unit_id
   join public.profiles actor on actor.id=auth.uid()
   where l.id=p_lease and (
     (actor.role='landlord' and actor.id=l.landlord_id) or
     (actor.role='staff' and actor.landlord_id=l.landlord_id and exists(
       select 1 from public.staff_permissions s where s.landlord_id=l.landlord_id and s.staff_profile_id=actor.id and s.status='approved'
       and (s.all_properties or u.property_id=any(s.property_ids)) and s.can_view_payments and
       case when p_reject then s.can_reject_payments else s.can_verify_payments end)) or
     (actor.role in ('management_leader','management_staff') and exists(
       select 1 from public.management_landlord_permissions m where m.management_company_id=public.current_management_company_id()
       and m.landlord_id=l.landlord_id and m.status='approved' and (m.all_properties or u.property_id=any(m.property_ids))
       and m.can_view_payments and case when p_reject then m.can_reject_payments else m.can_verify_payments end
       and (actor.role='management_leader' or (actor.landlord_id=l.landlord_id and exists(
         select 1 from public.management_staff_permissions s where s.management_company_id=m.management_company_id
         and s.staff_profile_id=actor.id and s.status='approved' and (s.all_properties or u.property_id=any(s.property_ids))
         and s.can_view_payments and case when p_reject then s.can_reject_payments else s.can_verify_payments end)))))
   ))
$$;
revoke all on function mushavo_private.can_review_rent(uuid,boolean) from public,anon,authenticated;

create or replace function mushavo_private.reject_rent(p_submission_id uuid,p_reason text)
returns void language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null or nullif(btrim(p_reason),'') is null then raise exception 'A reviewer and rejection reason are required.'; end if;
 update public.payment_submissions s set status='rejected',reviewed_by=auth.uid(),reviewed_at=now(),rejection_reason=btrim(p_reason)
 where s.id=p_submission_id and s.status='pending' and mushavo_private.can_review_rent(s.lease_id,true);
 if not found then raise exception 'Submission already reviewed or not available to this reviewer. Refresh the list.'; end if;
end;
$$;
revoke all on function mushavo_private.reject_rent(uuid,text) from public,anon;
grant execute on function mushavo_private.reject_rent(uuid,text) to authenticated;
create or replace function public.reject_payment_submission(p_submission_id uuid,p_reason text)
returns void language sql security invoker set search_path=''
as $$ select mushavo_private.reject_rent(p_submission_id,p_reason) $$;
revoke all on function public.reject_payment_submission(uuid,text) from public,anon;
grant execute on function public.reject_payment_submission(uuid,text) to authenticated;
-- Review and proof attachment use checked RPCs. Deny direct client updates, including older clients.
revoke update on public.payment_submissions from public,anon,authenticated;

create or replace function public.accept_payment_submission(p_submission_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  submission_record public.payment_submissions%rowtype;
  new_payment_id uuid;
begin
  select * into submission_record
  from public.payment_submissions
  where id = p_submission_id
  for update;

  if not found then
    raise exception 'Payment submission not found.';
  end if;

  if submission_record.status <> 'pending' then
    raise exception 'Only pending payment submissions can be approved.';
  end if;

  if not mushavo_private.can_review_rent(submission_record.lease_id,false) then
    raise exception 'You are not allowed to approve this payment submission.';
  end if;

  insert into public.payments (
    lease_id,
    submission_id,
    amount_paid,
    payment_date,
    payment_method,
    rent_period_start,
    rent_period_end,
    rent_period_label,
    payment_purpose,
    purpose_description,
    is_historical,
    notes,
    recorded_by
  )
  values (
    submission_record.lease_id,
    submission_record.id,
    submission_record.amount_claimed,
    submission_record.payment_date,
    submission_record.payment_method,
    submission_record.rent_period_start,
    submission_record.rent_period_end,
    submission_record.rent_period_label,
    submission_record.payment_purpose,
    submission_record.purpose_description,
    submission_record.is_historical,
    submission_record.reference_note,
    auth.uid()
  )
  returning id into new_payment_id;

  update public.payment_submissions
  set status = 'approved',
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      rejection_reason = null
  where id = submission_record.id;

  return new_payment_id;
end;
$$;
revoke all on function public.accept_payment_submission(uuid) from public,anon;
grant execute on function public.accept_payment_submission(uuid) to authenticated;
notify pgrst, 'reload schema';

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


-- Period-aware rent: read-only accounting shared by reports, forms, and the existing admin checks.
create schema if not exists mushavo_private;

-- Invoker (never definer): browser access retains both the finance predicate and underlying RLS.
-- The existing admin-checked SECURITY DEFINER automation runner executes as its database owner.
-- Identify that server execution role from pg_proc; a client cannot opt into it via a parameter.
create or replace function mushavo_private.rent_period_balances(p_lease uuid, p_through date)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric,
              submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 with active as (
   select l.* from public.leases l where l.status='active' and l.id=p_lease and (
     current_user = (select pg_get_userbyid(f.proowner) from pg_proc f
                     where f.oid=to_regprocedure('public.run_automation_checks()'))
     or (auth.uid() is not null and public.current_user_can_access_lease_finance(l.id)
         and p_through <= (date_trunc('month',current_date) + interval '2 months - 1 day')::date)
   )
 ), c as (
   select c.* from public.lease_charges c join active l on l.id=c.lease_id
   where c.charge_type='rent' and c.voided_at is null and c.charge_status<>'void'
 ), p as (
   select p.* from public.payments p join active l on l.id=p.lease_id
   where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
 ), a as (
   select a.*, c.lease_id charge_lease,p.lease_id pay_lease from public.payment_allocations a
   left join c on c.id=a.charge_id left join p on p.id=a.payment_id
   where p.id is not null or c.id is not null
 ), cp as (
   select charge_id,sum(amount) paid from a group by charge_id
 ), remainder as (
   select p.*,p.amount_paid-coalesce(ap.total,0) rest from p left join
     (select payment_id,sum(amount) total from a group by payment_id) ap on ap.payment_id=p.id
 ), direct as (
   select lease_id,date_trunc('month',coalesce(rent_period_start,payment_date))::date m,sum(rest) paid
   from remainder where rest>0 group by 1,2
 ), proofs as (
   select s.lease_id,date_trunc('month',coalesce(s.rent_period_start,s.payment_date))::date m,sum(s.amount_claimed) claimed
   from public.payment_submissions s join active l on l.id=s.lease_id and l.tenant_id=s.tenant_id
   where s.status='pending' and s.payment_purpose='rent' and coalesce(s.rent_period_label,'') !~* '^(deposit\y|other(:|$))' group by 1,2
 ), periods as (
   select l.id,m.d::date m,coalesce(c.due_date,greatest(m.d::date,l.start_date)) due_on,
          coalesce(c.amount,l.monthly_rent) due, coalesce(cp.paid,0)+coalesce(d.paid,0) paid, coalesce(pr.claimed,0) claimed
   from active l cross join lateral generate_series(date_trunc('month',l.start_date),
     date_trunc('month',least(p_through,l.end_date)),interval '1 month') m(d)
   left join c on c.lease_id=l.id and date_trunc('month',c.period_start)=m.d
   left join cp on cp.charge_id=c.id left join direct d on d.lease_id=l.id and d.m=m.d
   left join proofs pr on pr.lease_id=l.id and pr.m=m.d
   where c.id is not null or not exists(select 1 from public.lease_charges v where v.lease_id=l.id and v.charge_type='rent' and date_trunc('month',v.period_start)=m.d)
 ), bad as (
   select l.id from active l where
     exists(select 1 from a where a.charge_lease is distinct from a.pay_lease)
     or exists(select 1 from c left join cp on cp.charge_id=c.id where
       c.tenant_id<>l.tenant_id or c.landlord_id<>l.landlord_id or c.period_start is null or c.amount_paid<>coalesce(cp.paid,0))
     or exists(select 1 from c group by date_trunc('month',c.period_start) having count(*)>1)
     or exists(select 1 from remainder r where r.rest<0 or (r.rest>0 and
       (coalesce(r.rent_period_start,r.payment_date) is null or date_trunc('month',coalesce(r.rent_period_start,r.payment_date))<>date_trunc('month',coalesce(r.rent_period_end,r.rent_period_start,r.payment_date)))))
     or exists(select 1 from direct d where d.m < date_trunc('month',l.start_date) or d.m > date_trunc('month',l.end_date)
       or (d.m <= date_trunc('month',p_through) and not exists(select 1 from periods x where x.m=d.m)))
     or exists(select 1 from periods x where x.paid>x.due)
 )
 select x.id,x.m,x.due_on,x.due,x.paid,x.claimed,null::text from periods x where x.due>x.paid and not exists(select 1 from bad)
 union all select b.id,null::date,null::date,null::numeric,null::numeric,null::numeric,'Rent records need reconciliation.' from bad b
$$;
revoke all on function mushavo_private.rent_period_balances(uuid,date) from public, anon;
grant execute on function mushavo_private.rent_period_balances(uuid,date) to authenticated;

-- Like the report this replaces, the client runs both wrappers as invoker. No new table privileges.
create or replace function mushavo_private.scoped_rent_periods(p_lease uuid, p_form boolean)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric,
              submitted numeric, review_reason text)
language plpgsql stable security invoker set search_path = '' as $$
declare
  scoped_lease uuid;
  horizon date := case when p_form then (date_trunc('month',current_date) + interval '2 months - 1 day')::date else current_date end;
begin
  if auth.uid() is null or (p_form and p_lease is null) then return; end if;
  for scoped_lease in select l.id from public.leases l where l.status='active' and (p_lease is null or l.id=p_lease)
    and public.current_user_can_access_lease_finance(l.id)
  loop
    return query select x.* from mushavo_private.rent_period_balances(scoped_lease,horizon) x
      where p_form or x.due_date <= current_date or x.review_reason is not null;
  end loop;
end;
$$;
revoke all on function mushavo_private.scoped_rent_periods(uuid,boolean) from public, anon;
grant execute on function mushavo_private.scoped_rent_periods(uuid,boolean) to authenticated;

create or replace function public.get_active_rent_periods(p_lease_id uuid default null)
returns table(lease_id uuid, period_start date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 select x.lease_id,x.period_start,x.charged,x.verified_paid,x.submitted,x.review_reason
 from mushavo_private.scoped_rent_periods(p_lease_id,false) x
$$;
revoke all on function public.get_active_rent_periods(uuid) from public,anon;
grant execute on function public.get_active_rent_periods(uuid) to authenticated;

create or replace function public.get_payment_form_rent_periods(p_lease_id uuid)
returns table(lease_id uuid, period_start date, due_date date, charged numeric, verified_paid numeric, submitted numeric, review_reason text)
language sql stable security invoker set search_path = '' as $$
 select * from mushavo_private.scoped_rent_periods(p_lease_id,true)
$$;
revoke all on function public.get_payment_form_rent_periods(uuid) from public,anon;
grant execute on function public.get_payment_form_rent_periods(uuid) to authenticated;

-- The outer admin guard and the existing preference/dedupe writer remain authoritative.
-- No job, invocation, backfill or device delivery is installed by this migration.
create or replace function mushavo_private.notify_rent_periods(p_rule text, p_today date, p_before int, p_after int)
returns integer language plpgsql security invoker set search_path = '' as $$
declare
  item record;
  recipient record;
  msg text;
  total integer := 0;
  prefix text;
  horizon date := case when p_rule='rent_due_reminder' then p_today+greatest(p_before,0) else p_today end;
begin
  for item in
    select l.id,l.landlord_id,t.profile_id tenant_profile_id,u.unit_number,p.name property_name,
           b.period_start,b.due_date,b.charged,b.verified_paid,b.submitted,
           least((b.period_start+interval '1 month - 1 day')::date,
                 b.period_start+(extract(day from l.start_date)::int-1)) legacy_due
    from public.leases l join public.tenants t on t.id=l.tenant_id and t.landlord_id=l.landlord_id
      and t.invite_accepted and t.archived_at is null
    join public.units u on u.id=l.unit_id and u.archived_at is null
    join public.properties p on p.id=u.property_id and p.landlord_id=l.landlord_id and p.archived_at is null
    cross join lateral mushavo_private.rent_period_balances(l.id,horizon) b
    where l.status='active' and l.end_date>=p_today and l.start_date<=horizon
      and (public.is_super_admin() or public.admin_staff_can_access_lease(l.id))
      and b.review_reason is null and b.charged>b.verified_paid+b.submitted
      and ( (p_rule='rent_due_reminder' and b.period_start>=date_trunc('month',p_today)::date
             and b.due_date between p_today and horizon)
         or (p_rule='overdue_rent_alert' and b.period_start=date_trunc('month',p_today)::date
             and p_today>b.due_date+greatest(p_after,0)) )
  loop
    msg := public.automation_template_message(p_rule,case when p_rule='rent_due_reminder'
      then 'Your rent for {property} / Unit {unit} is due on {date}.'
      else 'Rent for {property} / Unit {unit} is overdue.' end);
    msg := replace(replace(replace(msg,'{property}',coalesce(item.property_name,'Property')),
             '{unit}',coalesce(item.unit_number,'-')),'{date}',to_char(item.due_date,'Mon DD, YYYY'));
    msg := msg || ' Rent period: ' || to_char(item.period_start,'Mon YYYY') || '.';
    if item.submitted>0 then
      msg := msg || ' Proof awaiting verification: ' || round(item.submitted,2)::text
                 || '. Amount not covered by payment or pending proof: '
                 || round(item.charged-item.verified_paid-item.submitted,2)::text || ' (lease currency).';
    end if;
    for recipient in
      select item.tenant_profile_id profile_id,'tenant' kind
      union all select item.landlord_id,'landlord' where p_rule='overdue_rent_alert'
    loop
      if recipient.profile_id is null then continue; end if;
      prefix := (case when p_rule='rent_due_reminder' then 'rent_due:' else 'overdue_rent:'||recipient.kind||':' end)
                ||item.id::text||':';
      -- A previously attempted notice used a computed anniversary date; don't send it twice.
      if exists(select 1 from public.automation_runs ar where ar.dedupe_key=prefix||item.legacy_due::text)
        then continue; end if;
      if public.create_automation_notification(p_rule,recipient.profile_id,item.landlord_id,
         p_rule::public.notification_type,msg,item.id,'leases',item.id,prefix||item.period_start::text)
        then total:=total+1; end if;
    end loop;
  end loop;
  return total;
end;
$$;
revoke all on function mushavo_private.notify_rent_periods(text,date,int,int) from public,anon,authenticated;

create or replace function public.run_automation_checks()
returns table(rule_key text, notifications_created integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  rule_record record;
  item_record record;
  created_count integer;
  message_text text;
begin
  if not public.is_admin_or_admin_staff() then
    raise exception 'Only Mushavo Homes admin accounts can run automation checks.';
  end if;

  for rule_record in select * from public.automation_rules where is_enabled = true order by public.automation_rules.rule_key loop
    created_count := 0;

    if rule_record.rule_key = 'subscription_expiry_reminder' then
      for item_record in
        select ls.id, ls.landlord_id as profile_id, ls.landlord_id, ls.expires_at::date as expires_on
        from public.landlord_subscriptions ls
        join public.profiles p on p.id = ls.landlord_id
        where ls.access_suspended_at is null
          and p.archived_at is null
          and ls.status in ('trial', 'active')
          and ls.expires_at::date between current_date and (current_date + rule_record.days_before)

        union all

        select p.id, p.id as profile_id, null::uuid as landlord_id, p.staff_subscription_expires_at as expires_on
        from public.profiles p
        where p.role = 'staff'
          and p.staff_type = 'freelancer'
          and p.archived_at is null
          and p.access_suspended_at is null
          and p.staff_subscription_status in ('trial', 'active')
          and p.staff_subscription_expires_at between current_date and (current_date + rule_record.days_before)

        union all

        select mc.id, mc.leader_profile_id as profile_id, null::uuid as landlord_id, mc.subscription_expires_at as expires_on
        from public.management_companies mc
        join public.profiles p on p.id = mc.leader_profile_id
        where mc.archived_at is null
          and p.archived_at is null
          and mc.access_suspended_at is null
          and mc.subscription_status in ('trial', 'active')
          and mc.subscription_expires_at between current_date and (current_date + rule_record.days_before)
      loop
        message_text := replace(
          public.automation_template_message('subscription_expiry_reminder', 'Your Mushavo Homes subscription expires on {date}.'),
          '{date}',
          to_char(item_record.expires_on, 'Mon DD, YYYY')
        );
        if public.create_automation_notification(
          'subscription_expiry_reminder',
          item_record.profile_id,
          item_record.landlord_id,
          'subscription_expiry_reminder',
          message_text,
          item_record.id,
          'subscriptions',
          item_record.id,
          'subscription_expiry:' || item_record.id::text || ':' || item_record.expires_on::text
        ) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key = 'lease_expiry_reminder' then
      for item_record in
        select
          l.id,
          l.landlord_id,
          l.end_date,
          t.profile_id as tenant_profile_id,
          t.full_name as tenant_name,
          u.unit_number,
          p.name as property_name
        from public.leases l
        join public.tenants t on t.id = l.tenant_id
        join public.units u on u.id = l.unit_id
        join public.properties p on p.id = u.property_id
        where l.status = 'active'
          and l.end_date between current_date and (current_date + rule_record.days_before)
      loop
        message_text := public.automation_template_message('lease_expiry_reminder', 'The lease for {tenant} at {property} / Unit {unit} expires on {date}.');
        message_text := replace(message_text, '{tenant}', coalesce(item_record.tenant_name, 'Tenant'));
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{date}', to_char(item_record.end_date, 'Mon DD, YYYY'));

        if public.create_automation_notification('lease_expiry_reminder', item_record.landlord_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:landlord:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('lease_expiry_reminder', item_record.tenant_profile_id, item_record.landlord_id, 'lease_expiry_reminder', message_text, item_record.id, 'leases', item_record.id, 'lease_expiry:tenant:' || item_record.id::text || ':' || item_record.end_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;

    elsif rule_record.rule_key in ('rent_due_reminder','overdue_rent_alert') then
      created_count := mushavo_private.notify_rent_periods(
        rule_record.rule_key,current_date,rule_record.days_before,rule_record.days_after
      );

    elsif rule_record.rule_key = 'maintenance_escalation' then
      for item_record in
        select
          mr.id,
          mr.landlord_id,
          mr.assigned_to_staff_id,
          mr.created_at,
          u.unit_number,
          p.name as property_name
        from public.maintenance_requests mr
        left join public.units u on u.id = mr.unit_id
        left join public.properties p on p.id = u.property_id
        where mr.status in ('open', 'quote_requested', 'quote_sent', 'approved', 'scheduled', 'in_progress')
          and mr.created_at::date <= (current_date - rule_record.threshold_days)
      loop
        message_text := public.automation_template_message('maintenance_escalation', 'Maintenance request for {property} / Unit {unit} has been open for {days} days and needs attention.');
        message_text := replace(message_text, '{property}', coalesce(item_record.property_name, 'Property'));
        message_text := replace(message_text, '{unit}', coalesce(item_record.unit_number, '-'));
        message_text := replace(message_text, '{days}', greatest(0, current_date - item_record.created_at::date)::text);
        if public.create_automation_notification('maintenance_escalation', item_record.landlord_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:landlord:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
        if public.create_automation_notification('maintenance_escalation', item_record.assigned_to_staff_id, item_record.landlord_id, 'maintenance_escalation', message_text, item_record.id, 'maintenance_requests', item_record.id, 'maintenance_escalation:staff:' || item_record.id::text || ':' || current_date::text) then
          created_count := created_count + 1;
        end if;
      end loop;
    end if;

    rule_key := rule_record.rule_key;
    notifications_created := created_count;
    return next;
  end loop;
end;
$$;
notify pgrst, 'reload schema';

-- 20261208160002_private_signup.sql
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

-- 20261208162319_profile_and_invite_authorization.sql
-- Authorize profile edits and derive invite grants from the server's stored invitation.
create schema if not exists mushavo_private;

create or replace function mushavo_private.guard_profile_fields()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  -- Internal onboarding/management functions run under their owner and check the actor themselves.
  if current_user not in ('anon', 'authenticated') or public.is_super_admin() then
    return new;
  end if;
  if old.id = auth.uid() then
    if old.archived_at is not null or old.access_suspended_at is not null
       or old.staff_subscription_status = 'suspended'
       or (to_jsonb(new) - array['full_name','phone'])
            is distinct from (to_jsonb(old) - array['full_name','phone']) then
      raise exception 'Only your name and phone number can be edited here.' using errcode = '42501';
    end if;
  elsif new.id is distinct from old.id or new.role is distinct from old.role
        or new.landlord_id is distinct from old.landlord_id
        or new.staff_type is distinct from old.staff_type
        or new.email_verified is distinct from old.email_verified
        or new.verified_at is distinct from old.verified_at then
    raise exception 'This account identity or assignment is managed by the platform.' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_profile_fields() from public, anon, authenticated;
drop trigger if exists profiles_guard_api_fields on public.profiles;
create trigger profiles_guard_api_fields before update on public.profiles
for each row execute function mushavo_private.guard_profile_fields();

drop policy if exists "profiles landlord manages owned users" on public.profiles;
drop policy if exists "profiles landlord reads owned users" on public.profiles;
create policy "profiles landlord reads owned users" on public.profiles for select to authenticated
using (landlord_id = (select auth.uid()) and public.is_landlord());

-- The browser presents the token. It may not assign an operational role, staff grants or country.
drop policy if exists "profiles invited users insert own profile" on public.profiles;
drop policy if exists "staff permissions invited staff insert own" on public.staff_permissions;
drop policy if exists "management staff permissions invited staff insert own" on public.management_staff_permissions;
drop policy if exists "invite tokens invited user mark used" on public.invite_tokens;
drop policy if exists "tenants invited tenant link own row" on public.tenants;
alter table public.invite_tokens add column if not exists accepted_by uuid references auth.users(id) on delete set null;

create or replace function public.accept_profile_invitation(
  p_token text, p_full_name text, p_phone text default null, p_id_number text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  account_email text;
  invite public.invite_tokens%rowtype;
  profile public.profiles%rowtype;
  is_ipm boolean;
  grant_table regclass;
  scope_column text;
  scope_id uuid;
  flag_columns text;
  flag_values text;
begin
  -- Lock the identity as well as the invitation so two invitations cannot create competing profiles.
  select lower(u.email) into account_email from auth.users u where u.id = actor for update;
  if account_email is null or nullif(trim(p_token), '') is null then
    raise exception 'Sign in with the email on this invitation.' using errcode = '42501';
  end if;
  select * into invite from public.invite_tokens
    where token = p_token and lower(email) = account_email for update;
  if not found then
    raise exception 'This invitation is unavailable for this account.' using errcode = '42501';
  end if;
  if invite.used and invite.accepted_by = actor then return; end if;
  if invite.used or invite.expires_at <= now() then
    raise exception 'This invitation is no longer active.' using errcode = '42501';
  end if;
  select * into profile from public.profiles where id = actor for update;
  if found and (invite.role <> 'tenant' or profile.role <> 'tenant'
      or profile.archived_at is not null or profile.access_suspended_at is not null) then
    raise exception 'This invitation cannot change an existing account.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null then raise exception 'Enter your name.'; end if;
  if invite.role = 'tenant' and (nullif(trim(p_phone), '') is null or nullif(trim(p_id_number), '') is null) then
    raise exception 'A phone number and national ID are required for this tenant invitation.';
  end if;
  is_ipm := invite.role = 'staff' and invite.metadata ->> 'staff_type' = 'freelancer';
  if profile.id is null then
    -- Account/subscription triggers must select the very invitation verified here.
    perform set_config('request.mushavo_accepted_invite_id', invite.id::text, true);
    insert into public.profiles
      (id, email, full_name, phone, role, landlord_id, country_id, staff_type, staff_max_landlords,
       staff_max_properties_per_landlord, staff_subscription_status, staff_subscription_expires_at)
    values
      (actor, account_email, trim(p_full_name),
       case when invite.role = 'tenant' then nullif(trim(p_phone),'') else nullif(invite.metadata ->> 'phone','') end,
       invite.role, case when invite.role in ('staff','management_staff') then invite.landlord_id end,
       case when invite.role in ('landlord','management_leader','admin_staff') or is_ipm
         then coalesce(invite.country_id, nullif(invite.metadata ->> 'country_id','')::uuid) end,
       case when is_ipm then 'freelancer' else 'landlord' end,
       case when invite.role <> 'staff' then 2 else coalesce((invite.metadata ->> 'staff_max_landlords')::int, case when is_ipm then 2 else 1 end) end,
       case when invite.role <> 'staff' then 0 else coalesce((invite.metadata ->> 'staff_max_properties_per_landlord')::int, case when is_ipm then 5 else 0 end) end,
       case when invite.role = 'staff' then coalesce(invite.metadata ->> 'staff_subscription_status', case when is_ipm then 'free' else 'active' end) else 'free' end,
       case when invite.role = 'staff' then nullif(invite.metadata ->> 'staff_subscription_expires_at','')::date end);
  end if;

  if invite.role = 'tenant' then
    perform public.accept_tenant_invite(invite.id, p_full_name, p_phone, p_id_number);
  elsif invite.role = 'management_staff' or (invite.role = 'staff' and invite.landlord_id is not null) then
    if invite.role = 'management_staff' then
      grant_table := 'public.management_staff_permissions'::regclass;
      scope_column := 'management_company_id';
      scope_id := (invite.metadata ->> 'management_company_id')::uuid;
    else
      grant_table := 'public.staff_permissions'::regclass;
      scope_column := 'landlord_id';
      scope_id := invite.landlord_id;
    end if;
    -- Only existing boolean can_* columns may come from the invite. All omitted
    -- flags use the table defaults. Scope and the assignee are supplied separately.
    select string_agg(format(', %I', a.attname), '' order by a.attnum),
           string_agg(format(', ($5 ->> %L)::boolean', a.attname), '' order by a.attnum)
      into flag_columns, flag_values
      from pg_catalog.pg_attribute a where a.attrelid = grant_table and a.attnum > 0
        and not a.attisdropped and a.atttypid = 'boolean'::regtype
        and left(a.attname::text,4) = 'can_' and invite.metadata ? a.attname::text;
    execute format('insert into %s (%I, staff_profile_id, all_properties, property_ids, accepted_at%s)
                    values ($1, $2, $3, $4, now()%s)', grant_table, scope_column,
                    coalesce(flag_columns,''), coalesce(flag_values,''))
      using scope_id, actor, coalesce((invite.metadata ->> 'all_properties')::boolean, false),
            public.uuid_array_from_jsonb(invite.metadata -> 'property_ids'), invite.metadata;
  end if;
  update public.invite_tokens set used = true, accepted_by = actor where id = invite.id;
end;
$$;
revoke all on function public.accept_profile_invitation(text,text,text,text) from public, anon, authenticated;
grant execute on function public.accept_profile_invitation(text,text,text,text) to authenticated;
-- Internal callers retain their function-owner privileges. These routines expose
-- unrestricted ledger rows or global notification work if called directly.
revoke execute on function public.recalculate_charge_paid(uuid), public.check_lease_expiries(),
  public.accept_tenant_invite(uuid), public.accept_tenant_invite(uuid,text,text,text)
  from public, anon, authenticated;
grant execute on function public.check_lease_expiries() to service_role;

create or replace function public.handle_landlord_subscription_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  requester_type text;
  staff_request_id uuid;
begin
  if new.role <> 'landlord' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'landlord';

  if matching_invite.id is not null then
    update public.profiles p
    set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
    where p.id = new.id
      and p.country_id is null;

    if exists (select 1 from public.landlord_subscriptions ls where ls.invite_token_id = matching_invite.id) then
      update public.landlord_subscriptions ls
      set landlord_id = new.id,
          country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          updated_at = now()
      where ls.invite_token_id = matching_invite.id
        and ls.landlord_id is null;
    else
      update public.landlord_subscriptions ls
      set country_id = coalesce(ls.country_id, new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          subscription_plan = coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), ls.subscription_plan, 'free'),
          property_limit = coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, ls.property_limit, 1),
          unit_limit = coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, ls.unit_limit, 1),
          personal_staff_limit = coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, ls.personal_staff_limit, 0),
          partner_connection_limit = coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, ls.partner_connection_limit, 1),
          status = coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, ls.status, 'active'),
          expires_at = coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, ls.expires_at, '2099-12-31 23:59:59+00'),
          invite_token_id = coalesce(ls.invite_token_id, matching_invite.id),
          updated_at = now()
      where ls.landlord_id = new.id;

      if not found then
        insert into public.landlord_subscriptions (
          landlord_id,
          country_id,
          subscription_plan,
          property_limit,
          unit_limit,
          personal_staff_limit,
          partner_connection_limit,
          status,
          expires_at,
          invite_token_id,
          notes
        )
        values (
          new.id,
          coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_plan', ''), 'free'),
          coalesce(nullif(matching_invite.metadata ->> 'property_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'unit_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'personal_staff_limit', '')::integer, 0),
          coalesce(nullif(matching_invite.metadata ->> 'partner_connection_limit', '')::integer, 1),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_status', '')::public.subscription_status, 'active'),
          coalesce(nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::timestamptz, '2099-12-31 23:59:59+00'),
          matching_invite.id,
          'Free landlord plan created from partner invitation.'
        );
      end if;
    end if;

    requester_type := matching_invite.metadata ->> 'requested_by_type';

    if requester_type = 'ipm' and nullif(matching_invite.metadata ->> 'staff_profile_id', '') is not null then
      update public.staff_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code
      where staff_profile_id = (matching_invite.metadata ->> 'staff_profile_id')::uuid
        and landlord_id = new.id
        and status = 'pending'
      returning id into staff_request_id;

      if staff_request_id is null then
        insert into public.staff_landlord_requests (staff_profile_id, landlord_id, landlord_code, status)
        values ((matching_invite.metadata ->> 'staff_profile_id')::uuid, new.id, new.landlord_code, 'pending')
        returning id into staff_request_id;
      end if;
    elsif requester_type = 'management' and nullif(matching_invite.metadata ->> 'management_company_id', '') is not null then
      update public.management_landlord_requests
      set requested_at = now(),
          landlord_code = new.landlord_code,
          reviewed_at = null,
          reviewed_by = null
      where management_company_id = (matching_invite.metadata ->> 'management_company_id')::uuid
        and landlord_id = new.id
        and status = 'pending';

      if not found then
        insert into public.management_landlord_requests (
          management_company_id,
          leader_profile_id,
          landlord_id,
          landlord_code,
          status
        )
        values (
          (matching_invite.metadata ->> 'management_company_id')::uuid,
          (matching_invite.metadata ->> 'leader_profile_id')::uuid,
          new.id,
          new.landlord_code,
          'pending'
        );
      end if;
    end if;

    update public.invite_tokens
    set used = true
    where id = matching_invite.id;
  end if;

  return new;
end;
$$;

create or replace function public.handle_management_company_link()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
begin
  if new.role <> 'management_leader' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'management_leader';

  insert into public.management_companies (
    leader_profile_id,
    country_id,
    company_name,
    phone,
    max_landlords,
    max_properties,
    max_staff,
    subscription_status,
    subscription_expires_at,
    notes
  )
  values (
    new.id,
    coalesce(new.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid),
    coalesce(nullif(matching_invite.metadata ->> 'company_name', ''), new.full_name),
    coalesce(new.phone, matching_invite.metadata ->> 'phone'),
    coalesce((matching_invite.metadata ->> 'max_landlords')::integer, 2),
    coalesce((matching_invite.metadata ->> 'max_properties')::integer, 10),
    coalesce((matching_invite.metadata ->> 'max_staff')::integer, 3),
    coalesce(nullif(matching_invite.metadata ->> 'subscription_status', ''), 'trial'),
    nullif(matching_invite.metadata ->> 'subscription_expires_at', '')::date,
    coalesce(matching_invite.metadata ->> 'notes', '')
  )
  on conflict (leader_profile_id)
  do update set
    country_id = coalesce(excluded.country_id, public.management_companies.country_id),
    company_name = excluded.company_name,
    phone = excluded.phone,
    max_landlords = excluded.max_landlords,
    max_properties = excluded.max_properties,
    max_staff = excluded.max_staff,
    subscription_status = excluded.subscription_status,
    subscription_expires_at = excluded.subscription_expires_at,
    notes = excluded.notes;

  update public.profiles p
  set country_id = coalesce(p.country_id, matching_invite.country_id, nullif(matching_invite.metadata ->> 'country_id', '')::uuid)
  where p.id = new.id
    and p.country_id is null;

  return new;
end;
$$;

create or replace function public.handle_admin_staff_country_assignments()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matching_invite public.invite_tokens%rowtype;
  country_text text;
  country_uuid uuid;
begin
  if new.role <> 'admin_staff' then
    return new;
  end if;

  select *
  into matching_invite
  from public.invite_tokens it
  where it.id = nullif(current_setting('request.mushavo_accepted_invite_id', true), '')::uuid
    and not it.used and it.expires_at > now()
    and lower(it.email) = lower(new.email)
    and it.role = 'admin_staff';

  if new.country_id is not null then
    insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
    values (new.id, new.country_id)
    on conflict do nothing;
  end if;

  if matching_invite.id is not null and jsonb_typeof(matching_invite.metadata -> 'country_ids') = 'array' then
    for country_text in
      select jsonb_array_elements_text(matching_invite.metadata -> 'country_ids')
    loop
      begin
        country_uuid := nullif(country_text, '')::uuid;
        insert into public.admin_staff_country_assignments (staff_profile_id, country_id)
        values (new.id, country_uuid)
        on conflict do nothing;
      exception when invalid_text_representation then
        country_uuid := null;
      end;
    end loop;
  end if;

  return new;
end;
$$;

-- Keep the mutation trail without retaining another copy of IDs, enquiries and other field values.
create or replace function public.audit_table_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  actor_row public.profiles%rowtype;
  row_data jsonb;
  old_data jsonb;
  new_data jsonb;
  action_name text;
  target_uuid uuid;
  landlord_uuid uuid;
  country_uuid uuid;
begin
  select * into actor_row from public.profiles where id = auth.uid();

  if tg_op = 'DELETE' then
    row_data := to_jsonb(old);
    old_data := to_jsonb(old);
    new_data := null;
    action_name := 'delete';
  elsif tg_op = 'INSERT' then
    row_data := to_jsonb(new);
    old_data := null;
    new_data := to_jsonb(new);
    action_name := 'insert';
  else
    row_data := to_jsonb(new);
    old_data := to_jsonb(old);
    new_data := to_jsonb(new);

    if coalesce(old_data->>'archived_at','') is distinct from coalesce(new_data->>'archived_at','') and coalesce(new_data->>'archived_at','') <> '' then
      action_name := 'archive';
    elsif coalesce(old_data->>'status','') is distinct from coalesce(new_data->>'status','')
      and lower(coalesce(new_data->>'status','')) in ('accepted','approved','active','verified') then
      action_name := 'approve';
    else
      action_name := 'update';
    end if;
  end if;

  begin target_uuid := nullif(row_data->>'id','')::uuid; exception when others then target_uuid := null; end;
  begin landlord_uuid := nullif(row_data->>'landlord_id','')::uuid; exception when others then landlord_uuid := null; end;

  if landlord_uuid is null and tg_table_name = 'profiles' and row_data->>'role' = 'landlord' then
    landlord_uuid := target_uuid;
  end if;

  begin country_uuid := nullif(row_data->>'country_id','')::uuid; exception when others then country_uuid := null; end;

  if country_uuid is null and landlord_uuid is not null then
    select country_id into country_uuid from public.profiles where id = landlord_uuid;
  end if;

  insert into public.audit_logs (
    actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details
  ) values (
    actor_row.id,
    actor_row.role::text,
    action_name,
    tg_table_name,
    target_uuid,
    landlord_uuid,
    country_uuid,
    jsonb_build_object('changed_fields', coalesce((
      select jsonb_agg(field order by field)
      from jsonb_object_keys(coalesce(old_data, '{}'::jsonb) || coalesce(new_data, '{}'::jsonb)) as keys(field)
      where old_data -> field is distinct from new_data -> field
    ), '[]'::jsonb))
  );

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

-- The pre-login invite preview only needs a display name.
create or replace function public.validate_invite_token(p_token text)
returns table (
  id uuid,
  token text,
  email text,
  role public.user_role,
  landlord_id uuid,
  metadata jsonb,
  used boolean,
  expires_at timestamptz,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  return query
  select it.id, it.token, it.email, it.role, it.landlord_id,
         jsonb_strip_nulls(jsonb_build_object('full_name', coalesce(it.metadata ->> 'full_name', it.metadata ->> 'fullName'))),
         it.used, it.expires_at, it.created_at
  from public.invite_tokens it
  where it.token = p_token
    and it.used = false
    and it.expires_at > now();

  if not found then
    if not exists (select 1 from public.invite_tokens it where it.token = p_token) then
      raise exception 'Invite token not found.';
    elsif exists (select 1 from public.invite_tokens it where it.token = p_token and it.used = true) then
      raise exception 'Invite token has already been used.';
    else
      raise exception 'Invite token has expired.';
    end if;
  end if;
end;
$$;

-- Browser-reported views and exports are distinct from mutations recorded by database triggers.
create or replace function public.record_audit_event(
  p_action text, p_target_table text, p_target_id uuid default null,
  p_landlord_id uuid default null, p_country_id uuid default null, p_details jsonb default '{}'::jsonb
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor public.profiles%rowtype;
  event_source text := p_details ->> 'source';
begin
  select * into actor from public.profiles where id = auth.uid() and archived_at is null;
  if not found or p_action is null or p_action not in ('export','view_financial_record')
     or p_target_table is null or p_target_table not in ('payments','platform_payments','partner_payments','payment_submissions') then
    raise exception 'This audit event is unavailable.' using errcode = '42501';
  end if;
  if event_source is null or event_source not in
      ('dashboard_recent_payments','finance_csv','payment_receipt_pdf','platform_receipt_pdf','payment_proof') then
    event_source := null;
  end if;
  insert into public.audit_logs(actor_profile_id, actor_role, action, target_table, target_id, landlord_id, country_id, details)
  values (actor.id, actor.role::text, p_action, p_target_table, p_target_id, p_landlord_id, p_country_id,
          jsonb_strip_nulls(jsonb_build_object('reported_by','client','source',event_source)));
end;
$$;
revoke execute on function public.record_audit_event(text,text,uuid,uuid,uuid,jsonb) from public, anon;
grant execute on function public.record_audit_event(text,text,uuid,uuid,uuid,jsonb) to authenticated;

revoke execute on function public.profile_insert_allowed(text,public.user_role,uuid),
  public.staff_permission_insert_allowed(uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean),
  public.management_staff_permission_insert_allowed(uuid,uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)
  from public, anon, authenticated;

-- 20261208163001_account_requests_and_account_lifecycle.sql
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

-- 20261208163017_portfolio_scope.sql
-- Resolve the real property's owner before accepting a delegated property grant.
create schema if not exists mushavo_private;

create or replace function public.staff_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.staff_permissions sp on sp.landlord_id = p.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where p.id = p_property_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.archived_at is null and actor.access_suspended_at is null
      and actor.landlord_id = p.landlord_id and sp.status = 'approved'
      and (sp.all_properties or p.id = any(sp.property_ids))
  )
$$;

create or replace function public.management_can_access_property(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.properties p
    join public.management_landlord_permissions mlp on mlp.landlord_id = p.landlord_id
    join public.management_companies mc on mc.id = mlp.management_company_id
    join public.profiles actor on actor.id = auth.uid()
    where p.id = p_property_id and mc.archived_at is null and mlp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (mlp.all_properties or p.id = any(mlp.property_ids))
      and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = p.landlord_id and exists (
          select 1 from public.management_staff_permissions msp
          where msp.management_company_id = mc.id and msp.staff_profile_id = actor.id
            and msp.status = 'approved' and (msp.all_properties or p.id = any(msp.property_ids))
        )))
  )
$$;

-- An unassigned tenant belongs to a whole-portfolio assignment. For a limited
-- assignment, the tenant must have a lease at one of the permitted properties.
create or replace function public.staff_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.staff_permissions sp on sp.landlord_id = t.landlord_id
    join public.profiles actor on actor.id = sp.staff_profile_id
    where t.id = p_tenant_id and actor.id = auth.uid() and actor.role = 'staff'
      and actor.landlord_id = t.landlord_id and sp.status = 'approved'
      and actor.archived_at is null and actor.access_suspended_at is null
      and (sp.all_properties or exists (
        select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
          and public.staff_can_access_unit(l.unit_id)))
  )
$$;

create or replace function public.management_can_access_tenant(p_tenant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tenants t
    join public.management_landlord_permissions mlp on mlp.landlord_id = t.landlord_id and mlp.status = 'approved'
    join public.management_companies mc on mc.id = mlp.management_company_id and mc.archived_at is null
    join public.profiles actor on actor.id = auth.uid() and actor.archived_at is null and actor.access_suspended_at is null
    where t.id = p_tenant_id and (
      (mlp.all_properties and ((actor.role = 'management_leader' and mc.leader_profile_id = actor.id)
        or (actor.role = 'management_staff' and actor.landlord_id = t.landlord_id and exists (
          select 1 from public.management_staff_permissions msp where msp.management_company_id = mc.id
            and msp.staff_profile_id = actor.id and msp.status = 'approved' and msp.all_properties))))
      or exists (select 1 from public.leases l where l.tenant_id = t.id and l.landlord_id = t.landlord_id
                 and public.management_can_access_unit(l.unit_id)))
  )
$$;

-- Private owner lookups avoid RLS recursion when two related tables have policies
-- referring to one another. They are never exposed as public RPCs.
create or replace function mushavo_private.property_owner(p_property uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.properties p where p.id = p_property
$$;
create or replace function mushavo_private.unit_owner(p_unit uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select p.landlord_id from public.units u join public.properties p on p.id = u.property_id where u.id = p_unit
$$;
create or replace function mushavo_private.lease_owner(p_lease uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select l.landlord_id from public.leases l where l.id = p_lease
    and l.landlord_id = mushavo_private.unit_owner(l.unit_id)
$$;
revoke all on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) from public, anon;
grant usage on schema mushavo_private to authenticated;
grant execute on function mushavo_private.property_owner(uuid), mushavo_private.unit_owner(uuid), mushavo_private.lease_owner(uuid) to authenticated;

create or replace function mushavo_private.guard_tenant_relationship()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user not in ('anon','authenticated') then return new; end if;
  if tg_op = 'INSERT' then
    if new.profile_id is null and not new.invite_accepted then return new; end if;
  elsif new.profile_id is not distinct from old.profile_id
        and new.invite_accepted is not distinct from old.invite_accepted
        and new.landlord_id is not distinct from old.landlord_id then
    return new;
  end if;
  raise exception 'Tenant relationships must be changed through the invitation or account workflow.' using errcode = '42501';
end;
$$;
revoke all on function mushavo_private.guard_tenant_relationship() from public, anon, authenticated;
drop trigger if exists tenants_guard_api_relationship on public.tenants;
create trigger tenants_guard_api_relationship before insert or update of profile_id, invite_accepted, landlord_id
on public.tenants for each row execute function mushavo_private.guard_tenant_relationship();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.landlord_id, old.tenant_id) is not distinct from
                           (new.unit_id, new.landlord_id, new.tenant_id) then return new; end if;
  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) or not exists (
    select 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
      and t.profile_id is not null and t.invite_accepted and t.archived_at is null
  ) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_lease_relationship() from public, anon, authenticated;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id, landlord_id, unit_id
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Check one landlord contract and its parent permission flags together.
create or replace function public.management_permission_flag(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  allowed boolean;
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  select bool_or((
    case flag_name
    when 'can_view_properties' then mlp.can_view_properties
    when 'can_add_properties' then mlp.can_add_properties
    when 'can_edit_properties' then mlp.can_edit_properties
    when 'can_archive_properties' then mlp.can_archive_properties
    when 'can_view_units' then mlp.can_view_units
    when 'can_add_units' then mlp.can_add_units
    when 'can_edit_units' then mlp.can_edit_units
    when 'can_archive_units' then mlp.can_archive_units
    when 'can_mark_units_vacant' then mlp.can_mark_units_vacant
    when 'can_view_tenants' then mlp.can_view_tenants
    when 'can_add_tenants' then mlp.can_add_tenants
    when 'can_edit_tenants' then mlp.can_edit_tenants
    when 'can_archive_tenants' then mlp.can_archive_tenants
    when 'can_view_leases' then mlp.can_view_leases or mlp.can_manage_leases
    when 'can_create_leases' then mlp.can_create_leases or mlp.can_manage_leases
    when 'can_edit_leases' then mlp.can_edit_leases or mlp.can_manage_leases
    when 'can_terminate_leases' then mlp.can_terminate_leases or mlp.can_manage_leases
    when 'can_view_lease_documents' then mlp.can_view_lease_documents or mlp.can_manage_leases
    when 'can_upload_lease_documents' then mlp.can_upload_lease_documents or mlp.can_manage_leases
    when 'can_log_payments' then mlp.can_log_payments
    when 'can_reject_payments' then mlp.can_reject_payments
    when 'can_view_payment_proofs' then mlp.can_view_payment_proofs
    when 'can_manage_maintenance' then mlp.can_manage_maintenance
    when 'can_create_maintenance' then mlp.can_create_maintenance
    when 'can_assign_maintenance' then mlp.can_assign_maintenance
    when 'can_add_resolution_notes' then mlp.can_add_resolution_notes
    when 'can_view_payments' then mlp.can_view_payments
    when 'can_verify_payments' then mlp.can_verify_payments
    when 'can_manage_staff' then mlp.can_manage_staff
    when 'can_view_finance' then mlp.can_view_finance
    when 'can_publish_listings' then mlp.can_publish_listings
    when 'can_manage_leads' then mlp.can_manage_leads
    when 'can_schedule_viewings' then mlp.can_schedule_viewings
    else false
    end
  )
  and (
    profile_role <> 'management_staff'
    or case flag_name
      when 'can_view_properties' then msp.can_view_properties
      when 'can_add_properties' then msp.can_add_properties
      when 'can_edit_properties' then msp.can_edit_properties
      when 'can_archive_properties' then msp.can_archive_properties
      when 'can_view_units' then msp.can_view_units
      when 'can_add_units' then msp.can_add_units
      when 'can_edit_units' then msp.can_edit_units
      when 'can_archive_units' then msp.can_archive_units
      when 'can_mark_units_vacant' then msp.can_mark_units_vacant
      when 'can_view_tenants' then msp.can_view_tenants
      when 'can_add_tenants' then msp.can_add_tenants
      when 'can_edit_tenants' then msp.can_edit_tenants
      when 'can_archive_tenants' then msp.can_archive_tenants
      when 'can_view_leases' then msp.can_view_leases or msp.can_manage_leases
      when 'can_create_leases' then msp.can_create_leases or msp.can_manage_leases
      when 'can_edit_leases' then msp.can_edit_leases or msp.can_manage_leases
      when 'can_terminate_leases' then msp.can_terminate_leases or msp.can_manage_leases
      when 'can_view_lease_documents' then msp.can_view_lease_documents or msp.can_manage_leases
      when 'can_upload_lease_documents' then msp.can_upload_lease_documents or msp.can_manage_leases
      when 'can_log_payments' then msp.can_log_payments
      when 'can_reject_payments' then msp.can_reject_payments
      when 'can_view_payment_proofs' then msp.can_view_payment_proofs
      when 'can_manage_maintenance' then msp.can_manage_maintenance
      when 'can_create_maintenance' then msp.can_create_maintenance
      when 'can_assign_maintenance' then msp.can_assign_maintenance
      when 'can_add_resolution_notes' then msp.can_add_resolution_notes
      when 'can_view_payments' then msp.can_view_payments
      when 'can_verify_payments' then msp.can_verify_payments
      when 'can_manage_staff' then msp.can_manage_staff
      when 'can_view_finance' then msp.can_view_finance
      when 'can_publish_listings' then msp.can_publish_listings
      when 'can_manage_leads' then msp.can_manage_leads
      when 'can_schedule_viewings' then msp.can_schedule_viewings
      else false
    end
  ))
  into allowed
  from public.management_landlord_permissions mlp
  left join public.management_staff_permissions msp
    on msp.management_company_id = mlp.management_company_id
    and msp.staff_profile_id = auth.uid()
    and msp.status = 'approved'
  where mlp.landlord_id = p_landlord_id
    and mlp.management_company_id = public.current_management_company_id()
    and mlp.status = 'approved'
    and (
      profile_role <> 'management_staff'
      or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
    )
  ;

  if not coalesce(allowed, false) then
    return false;
  end if;

  if flag_name in ('can_add_properties', 'can_edit_properties', 'can_archive_properties') then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name = 'can_view_units' then
    return public.management_permission_flag('can_view_properties', p_landlord_id);
  end if;

  if flag_name in ('can_add_units', 'can_edit_units', 'can_archive_units', 'can_mark_units_vacant') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_add_tenants', 'can_edit_tenants', 'can_archive_tenants') then
    return public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name = 'can_view_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name = 'can_create_leases' then
    return public.management_permission_flag('can_view_units', p_landlord_id) and public.management_permission_flag('can_view_tenants', p_landlord_id);
  end if;

  if flag_name in ('can_edit_leases', 'can_terminate_leases', 'can_view_lease_documents', 'can_upload_lease_documents', 'can_manage_leases') then
    return public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  if flag_name in ('can_publish_listings', 'can_manage_leads', 'can_schedule_viewings') then
    return public.management_permission_flag('can_view_properties', p_landlord_id) and public.management_permission_flag('can_view_units', p_landlord_id);
  end if;

  return true;
end;
$$;

create or replace function public.property_unit_permission_allowed(flag_name text, p_landlord_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if profile_role = 'landlord' then
    return auth.uid() = p_landlord_id;
  end if;

  if profile_role = 'staff' then
    return public.current_landlord_id() = p_landlord_id and public.staff_permission_flag(flag_name);
  end if;

  if profile_role in ('management_leader', 'management_staff') then
    return public.management_permission_flag(flag_name, p_landlord_id);
  end if;

  return false;
end;
$$;

revoke all on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) from public, anon;
grant execute on function public.management_permission_flag(text,uuid), public.property_unit_permission_allowed(text,uuid) to authenticated;

create or replace function public.enforce_property_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.name is distinct from new.name
    or old.address is distinct from new.address
    or old.city is distinct from new.city
  ) and not public.property_unit_permission_allowed('can_edit_properties', old.landlord_id) then
    raise exception 'Missing permission: edit properties.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_properties', old.landlord_id) then
    raise exception 'Missing permission: archive properties.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_lease_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_id is distinct from new.unit_id
    or old.tenant_id is distinct from new.tenant_id
    or old.start_date is distinct from new.start_date
    or old.end_date is distinct from new.end_date
    or old.monthly_rent is distinct from new.monthly_rent
    or old.deposit_amount is distinct from new.deposit_amount
    or old.deposit_paid is distinct from new.deposit_paid
  ) and not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
    raise exception 'Missing permission: edit leases.';
  end if;

  if old.status is distinct from new.status then
    if new.status = 'terminated' then
      if not (
        public.property_unit_permission_allowed('can_terminate_leases', old.landlord_id)
        or public.property_unit_permission_allowed('can_mark_units_vacant', old.landlord_id)
      ) then
        raise exception 'Missing permission: terminate leases.';
      end if;
    elsif not public.property_unit_permission_allowed('can_edit_leases', old.landlord_id) then
      raise exception 'Missing permission: edit leases.';
    end if;
  end if;

  if (
    old.lease_document_url is distinct from new.lease_document_url
    or old.lease_document_path is distinct from new.lease_document_path
    or old.lease_document_name is distinct from new.lease_document_name
    or old.lease_document_size is distinct from new.lease_document_size
    or old.lease_document_uploaded_by is distinct from new.lease_document_uploaded_by
    or old.lease_document_uploaded_at is distinct from new.lease_document_uploaded_at
  ) and not public.property_unit_permission_allowed('can_upload_lease_documents', old.landlord_id) then
    raise exception 'Missing permission: upload lease PDFs.';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_tenant_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_role public.user_role;
begin
  profile_role := public.current_profile_role();

  if current_setting('request.mushavo_tenant_self_write', true) = 'true' then
    return new;
  end if;

  if profile_role in ('super_admin', 'landlord') then
    return new;
  end if;

  if (
    lower(old.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
    and public.tenant_link_allowed(old.id, old.landlord_id, old.email)
  ) then
    if (
      old.profile_id is distinct from new.profile_id
      or old.invite_accepted is distinct from new.invite_accepted
    )
    and old.landlord_id is not distinct from new.landlord_id
    and old.full_name is not distinct from new.full_name
    and old.phone is not distinct from new.phone
    and old.email is not distinct from new.email
    and old.id_number is not distinct from new.id_number
    and old.archived_at is not distinct from new.archived_at
    and old.archived_by is not distinct from new.archived_by then
      return new;
    end if;
  end if;

  if (
    old.full_name is distinct from new.full_name
    or old.phone is distinct from new.phone
    or old.email is distinct from new.email
    or old.id_number is distinct from new.id_number
  ) and not public.property_unit_permission_allowed('can_edit_tenants', old.landlord_id) then
    raise exception 'Missing permission: edit tenants.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_tenants', old.landlord_id) then
    raise exception 'Missing permission: archive tenants.';
  end if;

  if (
    old.landlord_id is distinct from new.landlord_id
    or old.profile_id is distinct from new.profile_id
    or old.invite_token is distinct from new.invite_token
    or old.invite_accepted is distinct from new.invite_accepted
  ) then
    raise exception 'Missing permission: update tenant system fields.';
  end if;

  return new;
end;
$$;

create or replace function public.can_read_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
        or t.profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_lease_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = public.lease_document_lease_id(p_object_name)
      and split_part(p_object_name, '/', 1) = l.landlord_id::text
      and (
        l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_view_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_view_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_manage_tenant_document(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = public.tenant_document_lease_id(p_object_name)
      and t.id = public.tenant_document_tenant_id(p_object_name)
      and (
        l.landlord_id = auth.uid()
        or public.is_super_admin()
        or public.admin_staff_can_access_landlord(l.landlord_id)
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_upload_lease_documents')
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_upload_lease_documents', l.landlord_id)
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.can_read_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      join public.tenants t on t.id = l.tenant_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments'))
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
            and public.management_can_access_lease(l.id)
          )
          or t.profile_id = auth.uid()
        )
    )
$$;

create or replace function public.can_manage_payment_proof(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1
      from public.payment_submissions ps
      join public.leases l on l.id = ps.lease_id
      join public.tenants t on t.id = ps.tenant_id
      where ps.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
          or (t.profile_id = auth.uid() and ps.status = 'pending')
        )
    )
    or exists (
      select 1
      from public.payments p
      join public.leases l on l.id = p.lease_id
      where p.id = public.media_object_row_id(p_object_name)
        and split_part(p_object_name, '/', 1) = l.landlord_id::text
        and (
          l.landlord_id = auth.uid()
          or (
            public.current_profile_role() = 'staff'
            and public.staff_permission_flag('can_verify_payments')
            and public.staff_can_access_lease(l.id)
          )
          or (
            public.current_profile_role() in ('management_leader', 'management_staff')
            and public.management_permission_flag('can_verify_payments', l.landlord_id)
            and public.management_can_access_lease(l.id)
          )
        )
    )
$$;

create or replace function public.can_read_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_manage_maintenance_photo(p_object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = public.media_object_row_id(p_object_name)
      and split_part(p_object_name, '/', 1) = mr.landlord_id::text
      and (
        mr.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_permission_flag('can_manage_maintenance')
          and public.staff_can_access_unit(mr.unit_id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
          and public.management_can_access_unit(mr.unit_id)
        )
        or mr.submitted_by_profile_id = auth.uid()
      )
  )
$$;

create or replace function public.can_create_inspection_for_unit(p_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.units u
    join public.properties p on p.id = u.property_id
    where u.id = p_unit_id
      and u.archived_at is null
      and p.archived_at is null
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_unit(u.id)
        or p.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(u.id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
            or public.staff_permission_flag('can_edit_units')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(u.id)
          and (
            public.current_profile_role() = 'management_leader'
            or public.management_permission_flag('can_manage_maintenance', p.landlord_id)
            or public.management_permission_flag('can_create_maintenance', p.landlord_id)
            or public.management_permission_flag('can_add_resolution_notes', p.landlord_id)
            or public.management_permission_flag('can_edit_units', p.landlord_id)
          )
        )
      )
  )
$$;

create or replace function public.current_user_can_access_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    join public.tenants t on t.id = l.tenant_id
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or t.profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_view_payments') or public.staff_permission_flag('can_verify_payments') or public.staff_permission_flag('can_view_finance'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_view_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id) or public.management_permission_flag('can_view_finance', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.current_user_can_manage_lease_finance(p_lease_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.leases l
    where l.id = p_lease_id
      and (
        public.is_super_admin()
        or public.admin_staff_can_access_lease(l.id)
        or l.landlord_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and (public.staff_permission_flag('can_log_payments') or public.staff_permission_flag('can_verify_payments'))
          and public.staff_can_access_lease(l.id)
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and (public.management_permission_flag('can_log_payments', l.landlord_id) or public.management_permission_flag('can_verify_payments', l.landlord_id))
          and public.management_can_access_lease(l.id)
        )
      )
  )
$$;

create or replace function public.crm_can_access_property(p_property_id uuid, p_action text default null)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  property_landlord uuid;
  property_country uuid;
  role_value public.user_role;
begin
  select p.landlord_id, pr.country_id
    into property_landlord, property_country
  from public.properties p
  left join public.profiles pr on pr.id = p.landlord_id
  where p.id = p_property_id;

  if property_landlord is null then
    return false;
  end if;

  role_value := public.current_profile_role();

  if public.is_super_admin() then
    return true;
  end if;

  if role_value = 'admin_staff' and public.is_admin_staff_for_country(property_country) then
    return true;
  end if;

  if auth.uid() = property_landlord then
    return true;
  end if;

  if role_value = 'staff' and public.staff_can_access_property(p_property_id) then
    return p_action is null or public.staff_permission_flag(p_action);
  end if;

  if role_value in ('management_leader', 'management_staff') and public.management_can_access_property(p_property_id) then
    return p_action is null or public.management_permission_flag(p_action, property_landlord);
  end if;

  return false;
end;
$$;

create or replace function public.create_tenant_invite(
  p_landlord_id uuid,
  p_full_name text,
  p_phone text,
  p_email text,
  p_id_number text
)
returns table (
  tenant_id uuid,
  invite_token text,
  tenant_email text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_name text := trim(coalesce(p_full_name, ''));
  new_token text := public.generate_invite_token(24);
  caller_role public.user_role;
  existing_tenant_profile_id uuid;
  landlord_name text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to invite tenants.';
  end if;

  if p_landlord_id is null then
    raise exception 'Landlord is required before inviting a tenant.';
  end if;

  caller_role := public.current_profile_role();

  if caller_role is null or not (
    (caller_role = 'landlord' and p_landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and p_landlord_id = public.current_landlord_id()
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and (
        public.management_permission_flag('can_add_tenants', p_landlord_id)
        or public.management_permission_flag('can_create_leases', p_landlord_id)
        or public.management_permission_flag('can_manage_leases', p_landlord_id)
      )
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = p_landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or p_landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to invite tenants for this landlord.';
  end if;

  if normalized_name = '' or normalized_email = '' then
    raise exception 'Tenant name and email are required.';
  end if;

  select p.id
  into existing_tenant_profile_id
  from public.profiles p
  where p.role = 'tenant'
    and p.archived_at is null
    and lower(p.email) = normalized_email
  limit 1;


  if exists (
    select 1
    from public.tenants t
    where t.landlord_id = p_landlord_id
      and lower(t.email) = normalized_email
      and t.archived_at is null
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    id_number,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    nullif(trim(coalesce(p_id_number, '')), ''),
    case when existing_tenant_profile_id is null then new_token else null end,
    false
  )
  returning id into tenant_id;

  if existing_tenant_profile_id is null then
    insert into public.invite_tokens (
      token,
      email,
      role,
      landlord_id,
      metadata,
      expires_at
    )
    values (
      new_token,
      normalized_email,
      'tenant',
      p_landlord_id,
      jsonb_build_object(
        'tenant_id', tenant_id,
        'full_name', normalized_name,
        'phone', coalesce(p_phone, ''),
        'id_number', coalesce(p_id_number, '')
      ),
      now() + interval '48 hours'
    );
  end if;

  if existing_tenant_profile_id is not null then
    select coalesce(nullif(trim(full_name), ''), email)
    into landlord_name
    from public.profiles
    where id = p_landlord_id;

    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      existing_tenant_profile_id,
      p_landlord_id,
      'tenant_link_request',
      coalesce(landlord_name, 'A landlord') || ' requested to link your tenant account to their property. Accept or reject this request from Notifications.',
      tenant_id,
      'pending'
    );
  end if;

  invite_token := case when existing_tenant_profile_id is null then new_token else null end;
  tenant_email := normalized_email;
  return next;
end;
$$;

create or replace function public.create_tenant_reference_request(
  p_lease_id uuid,
  p_requester_name text,
  p_requester_email text,
  p_purpose text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  lease_record record;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to create a reference request.';
  end if;

  if nullif(trim(coalesce(p_requester_name, '')), '') is null
    or nullif(trim(coalesce(p_requester_email, '')), '') is null
    or nullif(trim(coalesce(p_purpose, '')), '') is null then
    raise exception 'Requester name, email, and purpose are required.';
  end if;

  select
    l.id,
    l.landlord_id,
    l.tenant_id,
    t.profile_id as tenant_profile_id
  into lease_record
  from public.leases l
  join public.tenants t on t.id = l.tenant_id
  where l.id = p_lease_id
    and l.archived_at is null
    and t.archived_at is null;

  if not found then
    raise exception 'Lease not found.';
  end if;

  if not (
    lease_record.landlord_id = auth.uid()
    or public.is_super_admin()
    or public.admin_staff_can_access_landlord(lease_record.landlord_id)
    or (public.staff_can_access_lease(lease_record.id) and public.staff_permission_flag('can_edit_leases'))
    or (public.management_can_access_lease(lease_record.id) and public.management_permission_flag('can_edit_leases', lease_record.landlord_id))
  ) then
    raise exception 'Missing permission: edit leases.';
  end if;

  insert into public.tenant_reference_requests (
    lease_id,
    landlord_id,
    tenant_id,
    requester_name,
    requester_email,
    purpose,
    consent_status
  )
  values (
    lease_record.id,
    lease_record.landlord_id,
    lease_record.tenant_id,
    trim(p_requester_name),
    lower(trim(p_requester_email)),
    trim(p_purpose),
    'pending'
  )
  returning id into request_id;

  if lease_record.tenant_profile_id is not null then
    insert into public.notifications (
      profile_id,
      landlord_id,
      type,
      title,
      message,
      related_id,
      response_status
    )
    values (
      lease_record.tenant_profile_id,
      lease_record.landlord_id,
      'tenant_reference_request',
      'Tenant reference request',
      'A rental reference request needs your consent before any details are shared.',
      request_id,
      'pending'
    );
  end if;

  return request_id;
end;
$$;

drop policy if exists "properties management read scoped" on public.properties;
create policy "properties management read scoped"
on public.properties for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_properties', properties.landlord_id)
  and public.management_can_access_property(id)
);

drop policy if exists "properties management insert scoped" on public.properties;
create policy "properties management insert scoped"
on public.properties for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_properties', properties.landlord_id)
  and public.landlord_can_add_property(landlord_id)
  and exists (
    select 1
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = public.current_management_company_id()
      and mlp.landlord_id = properties.landlord_id
      and mlp.status = 'approved'
      and (
        public.current_profile_role() <> 'management_staff'
        or mlp.landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
      )
  )
);

drop policy if exists "properties management edit scoped" on public.properties;
create policy "properties management edit scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is null
);

drop policy if exists "properties management archive scoped" on public.properties;
create policy "properties management archive scoped"
on public.properties for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_properties', properties.landlord_id)
  and public.management_can_access_property(id)
  and archived_at is not null
);

drop policy if exists "units management read scoped" on public.units;
create policy "units management read scoped"
on public.units for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
);

drop policy if exists "units management insert scoped" on public.units;
create policy "units management insert scoped"
on public.units for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_add_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
);

drop policy if exists "units management edit scoped" on public.units;
create policy "units management edit scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is null
);

drop policy if exists "units management mark vacant scoped" on public.units;
create policy "units management mark vacant scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and status = 'vacant'
  and archived_at is null
);

drop policy if exists "units management archive scoped" on public.units;
create policy "units management archive scoped"
on public.units for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_unit(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_archive_units', mushavo_private.property_owner(units.property_id))
  and public.management_can_access_property(property_id)
  and archived_at is not null
);

drop policy if exists "tenants management read scoped" on public.tenants;
create policy "tenants management read scoped"
on public.tenants for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_view_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
);

drop policy if exists "tenants management edit scoped" on public.tenants;
create policy "tenants management edit scoped"
on public.tenants for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_edit_tenants', tenants.landlord_id)
  and public.management_can_access_tenant(id)
  and archived_at is null
);

drop policy if exists "leases management read scoped" on public.leases;
create policy "leases management read scoped"
on public.leases for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_lease(id)
  and (
    public.management_permission_flag('can_view_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_tenants', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_view_payments', mushavo_private.unit_owner(leases.unit_id))
  )
);

drop policy if exists "leases management insert scoped" on public.leases;
create policy "leases management insert scoped"
on public.leases for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_leases', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management update scoped" on public.leases;
create policy "leases management update scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_edit_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_terminate_leases', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_upload_lease_documents', mushavo_private.unit_owner(leases.unit_id))
    or public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "leases management mark unit vacant scoped" on public.leases;
create policy "leases management mark unit vacant scoped"
on public.leases for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_lease(id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_mark_units_vacant', mushavo_private.unit_owner(leases.unit_id))
  and public.management_can_access_unit(unit_id)
  and status = 'terminated'
);

drop policy if exists "payment submissions management read scoped" on public.payment_submissions;
create policy "payment submissions management read scoped"
on public.payment_submissions for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payment_submissions.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payment submissions management verify scoped" on public.payment_submissions;
create policy "payment submissions management verify scoped"
on public.payment_submissions for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payment_submissions.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management read scoped" on public.payments;
create policy "payments management read scoped"
on public.payments for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (public.management_permission_flag('can_view_payments', mushavo_private.lease_owner(payments.lease_id)) or public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id)))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "payments management insert scoped" on public.payments;
create policy "payments management insert scoped"
on public.payments for insert to authenticated
with check (
  recorded_by = auth.uid()
  and public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_verify_payments', mushavo_private.lease_owner(payments.lease_id))
  and public.management_can_access_lease(lease_id)
);

drop policy if exists "maintenance management read scoped" on public.maintenance_requests;
create policy "maintenance management read scoped"
on public.maintenance_requests for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management insert scoped" on public.maintenance_requests;
create policy "maintenance management insert scoped"
on public.maintenance_requests for insert to authenticated
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance management update scoped" on public.maintenance_requests;
create policy "maintenance management update scoped"
on public.maintenance_requests for update to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and (
    public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_requests.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_requests.unit_id))
  )
  and public.management_can_access_unit(unit_id)
);

drop policy if exists "maintenance quotes management scoped" on public.maintenance_quotes;
create policy "maintenance quotes management scoped"
on public.maintenance_quotes for all to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
)
with check (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and public.management_can_access_unit(unit_id)
  and (
    public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(maintenance_quotes.unit_id))
    or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(maintenance_quotes.unit_id))
  )
);

drop policy if exists "maintenance activity management read scoped" on public.maintenance_activity;
create policy "maintenance activity management read scoped"
on public.maintenance_activity for select to authenticated
using (
  public.current_profile_role() in ('management_leader', 'management_staff')
  and exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and public.management_can_access_unit(mr.unit_id)
      and (
        public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
        or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
      )
  )
);

drop policy if exists "maintenance activity insert for scoped request" on public.maintenance_activity;
create policy "maintenance activity insert for scoped request"
on public.maintenance_activity for insert to authenticated
with check (
  exists (
    select 1
    from public.maintenance_requests mr
    where mr.id = maintenance_activity.maintenance_request_id
      and (
        mr.landlord_id = auth.uid()
        or mr.submitted_by_profile_id = auth.uid()
        or (
          public.current_profile_role() = 'staff'
          and public.staff_can_access_unit(mr.unit_id)
          and (
            public.staff_permission_flag('can_manage_maintenance')
            or public.staff_permission_flag('can_create_maintenance')
            or public.staff_permission_flag('can_assign_maintenance')
            or public.staff_permission_flag('can_add_resolution_notes')
          )
        )
        or (
          public.current_profile_role() in ('management_leader', 'management_staff')
          and public.management_can_access_unit(mr.unit_id)
          and (
            public.management_permission_flag('can_manage_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_create_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_assign_maintenance', mushavo_private.unit_owner(mr.unit_id))
            or public.management_permission_flag('can_add_resolution_notes', mushavo_private.unit_owner(mr.unit_id))
          )
        )
      )
  )
);

drop policy if exists "tenant applications manage scoped" on public.tenant_applications;
create policy "tenant applications manage scoped"
on public.tenant_applications for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (property_id is not null and public.staff_can_access_property(property_id) and public.staff_permission_flag('can_add_tenants'))
  or (property_id is not null and public.management_can_access_property(property_id) and public.management_permission_flag('can_add_tenants', mushavo_private.property_owner(tenant_applications.property_id)))
);

drop policy if exists "tenant documents read scoped" on public.tenant_documents;
create policy "tenant documents read scoped"
on public.tenant_documents for select to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_view_leases'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_view_leases', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "tenant documents manage scoped" on public.tenant_documents;
create policy "tenant documents manage scoped"
on public.tenant_documents for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_documents.tenant_id
      and t.profile_id = auth.uid()
  )
  or (lease_id is not null and public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_upload_lease_documents'))
  or (lease_id is not null and public.management_can_access_lease(lease_id) and public.management_permission_flag('can_upload_lease_documents', mushavo_private.lease_owner(tenant_documents.lease_id)))
);

drop policy if exists "lease lifecycle manage scoped" on public.lease_lifecycle_items;
create policy "lease lifecycle manage scoped"
on public.lease_lifecycle_items for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(lease_lifecycle_items.lease_id)))
);

drop policy if exists "deposit settlements manage scoped" on public.deposit_settlements;
create policy "deposit settlements manage scoped"
on public.deposit_settlements for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(deposit_settlements.lease_id)))
);

drop policy if exists "tenant reference requests manage scoped" on public.tenant_reference_requests;
create policy "tenant reference requests manage scoped"
on public.tenant_reference_requests for all to authenticated
using (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
)
with check (
  landlord_id = auth.uid()
  or public.is_super_admin()
  or public.admin_staff_can_access_landlord(landlord_id)
  or exists (
    select 1 from public.tenants t
    where t.id = tenant_reference_requests.tenant_id
      and t.profile_id = auth.uid()
  )
  or (public.staff_can_access_lease(lease_id) and public.staff_permission_flag('can_edit_leases'))
  or (public.management_can_access_lease(lease_id) and public.management_permission_flag('can_edit_leases', mushavo_private.lease_owner(tenant_reference_requests.lease_id)))
);

-- A lookup before tenant consent confirms only whether a request can be sent.
create or replace function public.search_tenant_by_email(p_email text, p_landlord_id uuid)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  address text := lower(trim(coalesce(p_email, '')));
  actor_role public.user_role := public.current_profile_role();
begin
  if address = '' or p_landlord_id is null or not coalesce(
      (actor_role = 'landlord' and auth.uid() = p_landlord_id)
      or (actor_role = 'staff' and public.current_landlord_id() = p_landlord_id and
          (public.staff_permission_flag('can_add_tenants') or public.staff_permission_flag('can_create_leases')
           or public.staff_permission_flag('can_manage_leases')))
      or (actor_role in ('management_leader','management_staff') and
          (public.management_permission_flag('can_add_tenants',p_landlord_id)
            or public.management_permission_flag('can_create_leases',p_landlord_id)
            or public.management_permission_flag('can_manage_leases',p_landlord_id))), false) then
    raise exception 'Select an authorized landlord before searching for a tenant.' using errcode = '42501';
  end if;
  return query select null::uuid, null::text, address, null::text, exists (
    select 1 from public.profiles p where p.role = 'tenant' and p.archived_at is null and lower(p.email) = address);
end;
$$;
create or replace function public.search_tenant_by_email(p_email text)
returns table (tenant_profile_id uuid, full_name text, email text, phone text, account_found boolean)
language sql stable security invoker set search_path = '' as $$
  select * from public.search_tenant_by_email(p_email, public.current_landlord_id())
$$;
revoke all on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) from public, anon;
grant execute on function public.search_tenant_by_email(text),public.search_tenant_by_email(text,uuid) to authenticated;

-- Validate the actual outer payment/maintenance row against its lease.
drop policy if exists "payment submissions tenant insert own" on public.payment_submissions;
create policy "payment submissions tenant insert own" on public.payment_submissions for insert to authenticated
with check (status = 'pending' and reviewed_by is null and reviewed_at is null and rejection_reason is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = payment_submissions.lease_id and l.tenant_id = payment_submissions.tenant_id
      and l.status = 'active' and t.profile_id = (select auth.uid())));

drop policy if exists "maintenance tenant insert own" on public.maintenance_requests;
create policy "maintenance tenant insert own" on public.maintenance_requests for insert to authenticated
with check (submitted_by_profile_id = (select auth.uid()) and status = 'open' and assigned_to_staff_id is null
  and completed_by is null and completed_at is null and resolved_at is null
  and final_cost is null and cancelled_at is null
  and exists (select 1 from public.leases l join public.tenants t on t.id = l.tenant_id
    where l.id = maintenance_requests.lease_id and l.unit_id = maintenance_requests.unit_id
      and l.landlord_id = maintenance_requests.landlord_id and l.status = 'active' and t.profile_id = (select auth.uid())));

-- 20261208170500_account_access_boundary.sql
begin;

-- Own account only. Reading entitlements as the table owner avoids recursive profile RLS.
create or replace function public.my_account_access_state()
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  actor public.profiles;
  owner_profile public.profiles;
  plan public.landlord_subscriptions;
  company public.management_companies;
  parent_id uuid;
  parent_ids uuid[];
  today_utc date := (now() at time zone 'UTC')::date;
begin
  select * into actor from public.profiles where id = auth.uid();
  if not found then return 'onboarding'; end if;
  if actor.archived_at is not null then return 'archived'; end if;
  if actor.access_suspended_at is not null or actor.staff_subscription_status = 'suspended' then return 'suspended'; end if;

  if actor.role = 'staff' and actor.staff_type = 'freelancer' then
    if actor.staff_subscription_expires_at < today_utc then return 'expired'; end if;
  elsif actor.role in ('landlord', 'staff') then
    if actor.role = 'landlord' then
      parent_id := actor.id;
    else
      -- Legacy personal staff can have a single approved parent before the profile pointer is populated.
      select array_agg(sp.landlord_id) into parent_ids from public.staff_permissions sp
      where sp.staff_profile_id = actor.id and sp.status = 'approved'
        and (actor.landlord_id is null or sp.landlord_id = actor.landlord_id);
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      parent_id := parent_ids[1];
      select * into owner_profile from public.profiles where id = parent_id and role = 'landlord';
      if not found or owner_profile.archived_at is not null or owner_profile.access_suspended_at is not null
         or owner_profile.staff_subscription_status = 'suspended' then return 'suspended'; end if;
    end if;
    select * into plan from public.landlord_subscriptions where landlord_id = parent_id
      order by coalesce(updated_at, created_at, expires_at) desc, created_at desc, id desc limit 1;
    if not found then return 'pending'; end if;
    if plan.access_suspended_at is not null or plan.status = 'suspended' then return 'suspended'; end if;
    if not (plan.status = 'active' and plan.subscription_plan = 'free')
       and (plan.expires_at at time zone 'UTC')::date < today_utc then return 'expired'; end if;
  elsif actor.role in ('management_leader', 'management_staff') then
    if actor.role = 'management_leader' then
      select * into company from public.management_companies where leader_profile_id = actor.id;
    else
      select array_agg(msp.management_company_id) into parent_ids from public.management_staff_permissions msp
        where msp.staff_profile_id = actor.id and msp.status = 'approved';
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      select * into company from public.management_companies where id = parent_ids[1];
    end if;
    if company.id is null then return 'pending'; end if;
    if company.archived_at is not null or company.access_suspended_at is not null or company.subscription_status = 'suspended'
       then return 'suspended'; end if;
    if actor.role = 'management_staff' and exists (select from public.profiles where id = company.leader_profile_id
       and (archived_at is not null or access_suspended_at is not null or staff_subscription_status = 'suspended')) then return 'suspended'; end if;
    if company.subscription_expires_at < today_utc then return 'expired'; end if;
  end if;
  return 'active';
end;
$$;
revoke all on function public.my_account_access_state() from public, anon, authenticated;
grant execute on function public.my_account_access_state() to authenticated;

-- A restrictive policy is ANDed with existing per-record permissions. The named table list
-- intentionally excludes other applications' tables and provider-managed schemas.
do $$
declare
  relation_name text;
  predicate text;
begin
  foreach relation_name in array array[
    'countries','pricing_plans','profiles','enquiries','invite_tokens','landlord_subscriptions',
    'landlord_subscription_admin_notes','admin_notes','admin_staff_country_assignments','platform_payments',
    'properties','units','staff_permissions','staff_landlord_requests','management_companies',
    'management_landlord_requests','management_landlord_permissions','partner_payments','partner_reconciliations',
    'management_staff_permissions','tenants','leases','payment_submissions','payments','lease_charges',
    'payment_allocations','lease_ledger_entries','finance_audit_events','receipt_counters','maintenance_requests',
    'maintenance_quotes','maintenance_activity','property_inspections','inspection_files','notifications',
    'push_subscriptions','tenant_applications','tenant_documents','lease_lifecycle_items','deposit_settlements',
    'tenant_reference_requests','telegram_link_tokens','unit_listings','listing_leads','viewing_requests',
    'lead_followups','lead_activity','audit_logs','automation_templates','automation_rules','automation_runs',
    'notification_preferences'
  ] loop
    predicate := '(select public.my_account_access_state()) = ''active''';
    if relation_name = 'countries' then
      predicate := '(select public.my_account_access_state()) in (''active'', ''onboarding'')';
    end if;
    execute format('drop policy if exists mushavo_account_access on public.%I', relation_name);
    execute format('create policy mushavo_account_access on public.%I as restrictive for all to authenticated using (%s) with check ((select public.my_account_access_state()) = ''active'')', relation_name, predicate);
  end loop;
end;
$$;

drop policy if exists mushavo_account_access on storage.objects;
create policy mushavo_account_access on storage.objects as restrictive for all to authenticated
using (bucket_id not in ('inspection-files','lease-documents','listing-photos','maintenance-photos','payment-proofs','tenant-documents')
       or (select public.my_account_access_state()) = 'active')
with check (bucket_id not in ('inspection-files','lease-documents','listing-photos','maintenance-photos','payment-proofs','tenant-documents')
       or (select public.my_account_access_state()) = 'active');

-- Run at the Data API boundary, including SECURITY DEFINER RPCs which can bypass RLS.
-- Preserve the deployment's existing pre-request hook. See docs/ACCOUNT_ACCESS.md for activation.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/delete_push_subscription') then return; end if;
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
commit;

-- 20261208203000_private_listing_photos.sql
-- Keep approved listing photos visible through per-request Storage authorization.
-- Deploy the matching download-based client alongside this change.
begin;

update storage.buckets set public = false where id = 'listing-photos';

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
  photo_paths text[]
)
language sql
stable
security definer
set search_path = public
as $$
  select
    ul.id,
    ul.country_id,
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
    ) else '{}'::text[] end
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and mushavo_private.listing_landlord_available(p.landlord_id)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
    and (p_area is null or p_area = '' or p.city ilike '%' || p_area || '%' or ul.public_area ilike '%' || p_area || '%' or p.name ilike '%' || p_area || '%')
    and (p_min_rent is null or (ul.show_rent and u.monthly_rent >= p_min_rent))
    and (p_max_rent is null or (ul.show_rent and u.monthly_rent <= p_max_rent))
    and (p_bedrooms is null or u.bedrooms >= p_bedrooms)
    and (p_availability is null or p_availability = '' or ul.availability_status = p_availability)
  order by ul.published_at desc nulls last, ul.created_at desc
$$;

-- Public visitors use the projection, which applies the listing's visibility choices.
drop policy if exists "unit listings public published read" on public.unit_listings;
revoke select on public.unit_listings from public, anon;
revoke execute on function public.get_manageable_listing_units() from public, anon;
grant execute on function public.get_manageable_listing_units() to authenticated;

create or replace function public.can_read_listing_photo(p_object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $listing_photo$
declare
  target_unit uuid;
begin
  target_unit := split_part(p_object_name, '/', 2)::uuid;
  return exists (
    select 1
    from public.unit_listings listing
    join public.units unit on unit.id = listing.unit_id
    join public.properties property on property.id = unit.property_id and property.id = listing.property_id
      and property.landlord_id = listing.landlord_id
    where listing.unit_id = target_unit
      and p_object_name = any(listing.photo_paths)
      and listing.archived_at is null
      and unit.archived_at is null
      and property.archived_at is null
      and (
        (listing.status = 'published' and listing.show_photos and mushavo_private.listing_landlord_available(property.landlord_id) and
          (unit.status = 'vacant' or listing.availability_status = 'available_soon'))
        or (auth.uid() is not null and public.crm_can_access_property(property.id, 'can_publish_listings'))
      )
  );
exception when invalid_text_representation then
  return false;
end;
$listing_photo$;
revoke all on function public.can_read_listing_photo(text) from public;
grant execute on function public.can_read_listing_photo(text) to anon, authenticated;

drop policy if exists "listing photos public read" on storage.objects;
drop policy if exists "listing photos read eligible" on storage.objects;
create policy "listing photos read eligible"
on storage.objects for select to anon, authenticated
using (
  bucket_id = 'listing-photos'
  and storage.allow_any_operation(array['object.get_authenticated', 'object.get_authenticated_info', 'object.head_authenticated_info'])
  and public.can_read_listing_photo(name)
);

-- Storage also checks SELECT when removing an upload or cleaning up a failed save.
drop policy if exists "listing photos own file changes" on storage.objects;
create policy "listing photos own file changes"
on storage.objects for select to authenticated
using (
  bucket_id = 'listing-photos'
  and storage.allow_any_operation(array['object.upload', 'object.upload_update', 'object.delete', 'object.delete_many'])
  and public.can_manage_listing_photo(name)
);

notify pgrst, 'reload schema';
commit;

-- 20261208205000_scoped_tenant_archive.sql
begin;

-- The management archive and platform list actions operate on one landlord's
-- relationship. An authenticated tenant account can have several such rows.
create or replace function mushavo_private.change_tenant_archive(
  p_tenant_id uuid, p_archived boolean, p_platform_list boolean
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  actor_role public.user_role;
  target public.tenants%rowtype;
  tenancy record;
  allowed boolean;
  prior_self_write text := current_setting('request.mushavo_tenant_self_write',true);
begin
  if actor is null or p_archived is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;
  actor_role := public.current_profile_role();
  select * into target from public.tenants where id = p_tenant_id for update;
  if not found or target.landlord_id is null then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;

  if p_platform_list then
    allowed := public.is_super_admin() or
      (actor_role = 'admin_staff' and public.admin_staff_can_access_landlord(target.landlord_id));
  elsif p_archived then
    allowed := case
      when actor_role = 'landlord' then target.landlord_id = actor
      when actor_role = 'staff' then public.current_landlord_id() = target.landlord_id
        and public.staff_permission_flag('can_view_tenants') and public.staff_permission_flag('can_archive_tenants')
        and public.staff_can_access_tenant(target.id)
      when actor_role in ('management_leader','management_staff') then
        public.management_permission_flag('can_view_tenants',target.landlord_id)
        and public.management_permission_flag('can_archive_tenants',target.landlord_id)
        and public.management_can_access_tenant(target.id)
      else false end;
  end if;
  if allowed is distinct from true then
    raise exception 'This landlord relationship is unavailable.' using errcode = '42501';
  end if;
  if p_archived = (target.archived_at is not null) then return; end if;

  if not p_archived then
    -- A platform administrator can reverse a platform list action. Restore does
    -- not undo a tenant's withdrawal or grant consent for a pending invitation.
    if not target.invite_accepted or target.profile_id is null or not exists (
      select 1 from public.profiles p where p.id = target.archived_by and p.role in ('super_admin','admin_staff')
    ) then
      raise exception 'Ask the landlord to send a fresh tenant invitation.' using errcode = '42501';
    end if;
    perform set_config('request.mushavo_tenant_self_write','true',true);
    update public.tenants set archived_at = null, archived_by = null where id = target.id;
    perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
    return;
  end if;

  -- Taking the relationship lock above serializes with the lease guard below.
  -- Check every active lease before changing any. A relationship can span units.
  for tenancy in select l.id, l.unit_id, l.landlord_id from public.leases l
      where l.tenant_id = target.id and l.status = 'active' order by l.id for update
  loop
    if p_platform_list then
      raise exception 'Close active leases before archiving the relationship from this list.' using errcode = '23514';
    end if;
    if tenancy.landlord_id is distinct from target.landlord_id or
       mushavo_private.unit_owner(tenancy.unit_id) is distinct from target.landlord_id or
       (actor_role = 'staff' and not public.staff_can_access_unit(tenancy.unit_id)) or
       (actor_role in ('management_leader','management_staff') and not public.management_can_access_unit(tenancy.unit_id)) then
      raise exception 'Every active lease must be within your assignment.' using errcode = '42501';
    end if;
    if not (public.property_unit_permission_allowed('can_terminate_leases',target.landlord_id)
            or public.property_unit_permission_allowed('can_mark_units_vacant',target.landlord_id)) then
      raise exception 'Closing active leases requires lease termination or vacancy permission.' using errcode = '42501';
    end if;
  end loop;
  if not p_platform_list then
    -- The lease trigger updates occupancy only if no other active lease remains.
    update public.leases set status = 'terminated'
      where tenant_id = target.id and landlord_id = target.landlord_id and status = 'active';
  end if;
  -- Retain the original profile link as historical evidence. Active-relationship
  -- queries and creation of new leases both exclude the archived row.
  perform set_config('request.mushavo_tenant_self_write','true',true);
  update public.tenants set archived_at = now(), archived_by = actor where id = target.id;
  perform set_config('request.mushavo_tenant_self_write',coalesce(prior_self_write,''),true);
  update public.invite_tokens it set used = true, expires_at = least(it.expires_at,now())
    where it.role = 'tenant' and it.landlord_id = target.landlord_id and not it.used
      and (it.metadata ->> 'tenant_id' = target.id::text or it.token = target.invite_token);
end;
$$;
revoke all on function mushavo_private.change_tenant_archive(uuid,boolean,boolean) from public, anon, authenticated;

create or replace function public.delete_tenant_account(p_tenant_id uuid)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,true,false)
$$;
create or replace function public.set_tenant_relationship_archived(p_tenant_id uuid, p_archived boolean)
returns void language sql security definer set search_path = '' as $$
  select mushavo_private.change_tenant_archive(p_tenant_id,p_archived,true)
$$;
revoke all on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) from public, anon, authenticated;
grant execute on function public.delete_tenant_account(uuid), public.set_tenant_relationship_archived(uuid,boolean) to authenticated;

-- The browser cannot bypass the scoped transaction by setting archive columns
-- in either a relationship or the tenant's independent global profile.
create or replace function mushavo_private.guard_direct_tenant_archive()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('authenticated','anon') and
     (old.archived_at,old.archived_by) is distinct from (new.archived_at,new.archived_by) then
    if tg_table_name = 'tenants' then
      raise exception 'Use the tenant relationship archive action.' using errcode = '42501';
    elsif old.role = 'tenant' or new.role = 'tenant' then
      raise exception 'A landlord relationship cannot archive the independent tenant account.' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_direct_tenant_archive() from public, anon, authenticated;
drop trigger if exists tenants_guard_direct_archive on public.tenants;
create trigger tenants_guard_direct_archive before update of archived_at,archived_by on public.tenants
for each row execute function mushavo_private.guard_direct_tenant_archive();
drop trigger if exists tenant_profiles_guard_direct_archive on public.profiles;
create trigger tenant_profiles_guard_direct_archive before update of archived_at,archived_by on public.profiles
for each row execute function mushavo_private.guard_direct_tenant_archive();

create or replace function mushavo_private.guard_lease_relationship()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id,old.landlord_id,old.tenant_id) is not distinct from
                           (new.unit_id,new.landlord_id,new.tenant_id)
    and (new.status <> 'active' or old.status = 'active') then return new; end if;
  perform 1 from public.tenants t where t.id = new.tenant_id and t.landlord_id = new.landlord_id
    and t.profile_id is not null and t.invite_accepted and t.archived_at is null for share;
  if not found or new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id) then
    raise exception 'Choose a unit you manage and a tenant who accepted this landlord relationship.' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists leases_guard_relationship on public.leases;
create trigger leases_guard_relationship before insert or update of tenant_id,landlord_id,unit_id,status
on public.leases for each row execute function mushavo_private.guard_lease_relationship();

-- Ending the final permitted lease derives vacancy through its nested trigger.
-- Direct vacancy edits still require the dedicated action permission.
create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not (
    public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id))
    or (
      pg_trigger_depth() > 1
      and public.property_unit_permission_allowed('can_terminate_leases', mushavo_private.unit_owner(old.id))
      and (public.staff_can_access_unit(old.id) or public.management_can_access_unit(old.id))
      and not exists (select 1 from public.leases l where l.unit_id = old.id and l.status = 'active')
    )
  ) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

commit;

-- 20261208211000_signup_markets.sql
-- Controls new self-service profiles only. Existing accounts and token-based invitations keep their paths.
alter table public.countries add column if not exists market_enabled_at timestamptz;

create or replace function public.signup_markets(p_country_id uuid default null)
returns table (id uuid, name text, code text, currency_code text, signup_enabled boolean)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.name, c.code, c.currency_code, coalesce(c.market_enabled_at <= now(), false)
  from public.countries c
  where c.archived_at is null and (p_country_id is null or c.id = p_country_id)
  order by c.name, c.id;
$$;

create or replace function public.signup_market_enabled(p_country_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.signup_markets(p_country_id) c
    where c.id = p_country_id and c.signup_enabled
  );
$$;

revoke all on function public.signup_markets(uuid), public.signup_market_enabled(uuid) from public;
grant execute on function public.signup_markets(uuid), public.signup_market_enabled(uuid) to anon, authenticated;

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

  -- Serialize disabling this market with accepting a new direct registration.
  perform c.id from public.countries c
  where c.id = p_country_id and c.archived_at is null
    and (existing_profile.id is not null or c.market_enabled_at <= now())
  for share;
  if not found then
    raise exception 'Self-service signup is unavailable in this country.';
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

  -- Serialize disabling this market with accepting a new direct registration.
  perform c.id from public.countries c
  where c.id = p_country_id and c.archived_at is null
    and c.market_enabled_at <= now()
  for share;
  if not found then
    raise exception 'Self-service signup is unavailable in this country.';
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

revoke all on function public.register_tenant_account(text,text,text,uuid),
  public.register_free_landlord(text,text,uuid) from public, anon;
grant execute on function public.register_tenant_account(text,text,text,uuid),
  public.register_free_landlord(text,text,uuid) to authenticated;

-- Monthly billing rollout: 20261211110000_cancellation_receipts.sql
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

-- Monthly billing rollout: 20261211120000_manual_monthly_billing.sql
-- Manual Zimbabwe monthly platform fees. Receipting, entitlement and refund obligations
-- commit together. No routine moves money. Rental receipts and deposits are separate.
begin;

create table if not exists mushavo_private.billing_agreements (
  id uuid primary key,
  account_id uuid not null references public.profiles(id),
  accepted_at timestamptz not null,
  cancelled_at timestamptz,
  cancellation_mode text check (cancellation_mode in ('immediate','period_end')),
  effective_end date,
  cancellation_request uuid unique references public.enquiries(id),
  verified_by uuid references public.profiles(id)
);
create unique index if not exists billing_one_open_agreement
  on mushavo_private.billing_agreements(account_id) where cancelled_at is null;

create table if not exists mushavo_private.billing_quotes (
  id uuid primary key,
  account_id uuid not null references public.profiles(id),
  agreement_id uuid references mushavo_private.billing_agreements(id),
  kind text not null check (kind in ('new','invoice')),
  period_no integer not null check (period_no >= 0),
  plan text not null, plan_id uuid not null, plan_data jsonb not null,
  country_id uuid not null references public.countries(id), payer_type text not null,
  company_id uuid, currency text not null, recurring_amount numeric(12,2) not null check (recurring_amount>0),
  setup_milestones jsonb not null, completed_milestones jsonb not null default '[]',
  offer jsonb not null, terms_version text not null, period_start date not null, period_end date not null,
  issued_at timestamptz not null default now(), issued_by uuid not null references public.profiles(id),
  accepted_at timestamptz, accepted_by uuid references public.profiles(id), declined_at timestamptz, decline_reason text,
  paid_at timestamptz, check (period_end >= period_start)
);
create unique index if not exists billing_one_period on mushavo_private.billing_quotes(agreement_id,period_no)
  where agreement_id is not null and declined_at is null;
create index if not exists billing_quotes_account on mushavo_private.billing_quotes(account_id,issued_at);

-- Link actual platform receipts to offers, with independent transaction references for real duplicate transfers.
create table if not exists mushavo_private.billing_payments (
  id uuid primary key references public.platform_payments(id),
  quote_id uuid not null references mushavo_private.billing_quotes(id),
  request_id uuid not null unique,
  reference text not null, amount numeric(12,2) not null check (amount>0), currency text not null,
  verified_at timestamptz not null default now(), verified_by uuid not null references public.profiles(id),
  duplicate_of uuid references mushavo_private.billing_payments(id)
);
create unique index if not exists billing_verified_transfer_reference on mushavo_private.billing_payments(lower(reference));
create unique index if not exists billing_single_quote_payment on mushavo_private.billing_payments(quote_id) where duplicate_of is null;
create table if not exists mushavo_private.billing_refunds (
  id uuid primary key default gen_random_uuid(), payment_id uuid not null unique references mushavo_private.billing_payments(id),
  amount numeric(12,2) not null check (amount>0), currency text not null, reason text not null, due_on date not null,
  returned_at timestamptz, returned_by uuid references public.profiles(id), reference text
);
create unique index if not exists billing_return_reference on mushavo_private.billing_refunds(lower(reference)) where reference is not null;

alter table mushavo_private.billing_agreements enable row level security;
alter table mushavo_private.billing_quotes enable row level security;
alter table mushavo_private.billing_payments enable row level security;
alter table mushavo_private.billing_refunds enable row level security;
revoke all on mushavo_private.billing_agreements,mushavo_private.billing_quotes,
  mushavo_private.billing_payments,mushavo_private.billing_refunds from public,anon,authenticated;

-- Lock order is always account, then related billing records. All writes use this lock,
-- including simultaneous cancellation, duplicate receipt, setup completion and repeat clicks.
create or replace function mushavo_private.billing_lock(p_account_id uuid)
returns void language sql volatile set search_path='' as $$
  select pg_advisory_xact_lock(hashtextextended('mushavo-billing:' || p_account_id::text, 0));
$$;

create or replace function mushavo_private.billing_context(p_account_id uuid)
returns table(country_id uuid,company_id uuid,account_type text,payer_type text)
language sql stable security definer set search_path='' as $$
  select c.id, m.id,
    case p.role when 'landlord' then 'landlord' when 'staff' then 'ipm' else 'pmc' end,
    case p.role when 'landlord' then 'landlord' when 'staff' then 'staff' else 'management' end
  from public.profiles p left join public.management_companies m on p.role='management_leader' and m.leader_profile_id=p.id
  join public.countries c on c.id=case when p.role='management_leader' then m.country_id else p.country_id end
  where p.id=p_account_id and p.archived_at is null and c.archived_at is null and upper(c.code)='ZW' and
    (p.role='landlord' or (p.role='staff' and p.staff_type='freelancer') or
       (p.role='management_leader' and m.archived_at is null and m.id is not null));
$$;

create or replace function public.billing_issue_quote(
  p_account_id uuid,p_plan text,p_currency text,p_recurring_amount numeric,p_setup_milestones jsonb,
  p_terms_version text,p_request_id uuid,p_offer jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  ctx record; tier public.pricing_plans; q mushavo_private.billing_quotes; item jsonb; k text; start_day date;
  today date := (now() at time zone 'UTC')::date; setup_total numeric := 0;
begin
  perform mushavo_private.require_active_super_admin();
  if p_request_id is null or p_account_id is null then raise exception 'Choose a payer and request ID.'; end if;
  -- Save the reviewed version at the server. The caller supplies commercial specifics.
  p_offer := jsonb_set(p_offer,'{terms_text}',jsonb_build_array(
    'The agreement continues month to month. Each invoice is paid manually in advance. The agreed recurring price continues unless you accept new terms. We give advance notice of proposed changes.',
    'Cancel immediately or at the end of the paid period without a cancellation fee. The date we receive your instruction sets the effective date for an immediate stop.',
    'For either choice, a request received through the 14th UTC calendar day after acceptance of a new paid agreement receives a full refund, including setup. A regular invoice does not restart this window.',
    'After the guarantee, immediate cancellation refunds recurring fees actually paid, including recurring add-ons, for full unused UTC days after receipt. Unstarted setup is fully refundable. Only separately agreed, completed setup milestones are payable.',
    'Duplicate payments are refunded in full. We refund the verified payer in the original currency within 14 calendar days of receiving cancellation or identifying a duplicate, or sooner where required. These terms cover Mushavo platform fees. Stronger statutory rights apply.'));
  perform mushavo_private.billing_lock(p_account_id);
  select * into q from mushavo_private.billing_quotes where id=p_request_id;
  if found then
    if q.kind='new' and q.account_id=p_account_id and q.plan=p_plan and q.currency=p_currency
      and q.recurring_amount=p_recurring_amount and q.setup_milestones=p_setup_milestones
      and q.offer=p_offer and q.terms_version=p_terms_version then return q.id; end if;
    raise exception 'This request ID was already used for a different offer.';
  end if;
  select * into ctx from mushavo_private.billing_context(p_account_id);
  if not found then raise exception 'New paid offers require an eligible Zimbabwe payer.'; end if;
  select * into tier from public.pricing_plans t where t.public_active and upper(t.country_code)='ZW'
    and t.account_type=ctx.account_type and t.plan_key=p_plan and t.plan_key<>'free' and t.monthly_amount>0;
  if not found or p_currency is distinct from tier.currency_code then raise exception 'Select a published Zimbabwe monthly plan and its quoted currency.'; end if;
  if p_recurring_amount is null or p_recurring_amount::text in ('NaN','Infinity','-Infinity') or
    p_recurring_amount<=0 or p_recurring_amount>=10000000000 or p_recurring_amount<>round(p_recurring_amount,2) or
    p_terms_version is distinct from 'ZW-monthly-2026-12-11' then raise exception 'Enter a valid recurring total and terms version.'; end if;
  if jsonb_typeof(p_offer) is distinct from 'object' or length(p_offer::text)>24000 then raise exception 'Complete the written offer.'; end if;
  foreach k in array array['seller_name','seller_address','seller_email','service_description','payment_instructions','tax_summary','start_date'] loop
    if jsonb_typeof(p_offer->k) is distinct from 'string' or nullif(trim(p_offer->>k),'') is null then
      raise exception 'Missing written offer field: %',k; end if;
  end loop;
  if (p_offer->>'seller_email') !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' or
    (p_offer->>'start_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Check the seller contact and dated offer.'; end if;
  start_day := (p_offer->>'start_date')::date;
  if start_day < today then raise exception 'A new offer cannot start in the past.'; end if;
  if jsonb_typeof(p_setup_milestones) is distinct from 'array' then raise exception 'Itemise the one-off setup work.'; end if;
  if jsonb_array_length(p_setup_milestones)>50 then raise exception 'At most 50 milestones are allowed.'; end if;
  for item in select value from jsonb_array_elements(p_setup_milestones) loop
    if jsonb_typeof(item->'label') is distinct from 'string' or nullif(trim(item->>'label'),'') is null or length(item->>'label')>300
      or jsonb_typeof(item->'amount') is distinct from 'number' then raise exception 'Each setup milestone needs a description and amount.'; end if;
    if (item->>'amount')::numeric<=0 or (item->>'amount')::numeric<>round((item->>'amount')::numeric,2) then raise exception 'Check setup amounts.'; end if;
    setup_total := setup_total+(item->>'amount')::numeric;
  end loop;
  if setup_total+p_recurring_amount>=10000000000 then raise exception 'The quoted total exceeds the supported amount.'; end if;
  if exists (select from mushavo_private.billing_agreements where account_id=p_account_id and cancelled_at is null)
    or exists (select from mushavo_private.billing_quotes where account_id=p_account_id and kind='new'
      and accepted_at is null and declined_at is null and period_end>=today) then raise exception 'Resolve the current agreement or open offer first.'; end if;
  insert into mushavo_private.billing_quotes(id,account_id,kind,period_no,plan,plan_id,plan_data,country_id,payer_type,company_id,
    currency,recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
  values(p_request_id,p_account_id,'new',0,p_plan,tier.id,to_jsonb(tier),ctx.country_id,ctx.payer_type,ctx.company_id,
    p_currency,p_recurring_amount,p_setup_milestones,p_offer,p_terms_version,start_day,(start_day+interval '1 month')::date-1,auth.uid());
  return p_request_id;
end;
$$;

create or replace function public.billing_accept_quote(p_quote_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes; actor uuid := auth.uid();
begin
  if actor is null then raise insufficient_privilege; end if;
  perform mushavo_private.billing_lock(actor);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id and account_id=actor;
  if not found then raise insufficient_privilege using message='Only the quoted payer can accept.'; end if;
  if q.accepted_at is not null then return q.id; end if;
  if q.declined_at is not null or q.period_end<(now() at time zone 'UTC')::date
    or not exists (select from mushavo_private.billing_context(actor) x where x.country_id=q.country_id
      and x.company_id is not distinct from q.company_id and x.payer_type=q.payer_type) then raise exception 'This offer is no longer available.'; end if;
  if q.kind='new' then
    insert into mushavo_private.billing_agreements(id,account_id,accepted_at) values(q.id,actor,now());
    q.agreement_id := q.id;
  elsif not exists (select from mushavo_private.billing_agreements where id=q.agreement_id and cancelled_at is null) then raise exception 'Agreement closed.'; end if;
  update mushavo_private.billing_quotes set accepted_at=now(),accepted_by=actor,agreement_id=q.agreement_id where id=q.id;
  return q.id;
end;
$$;

create or replace function public.billing_decline_quote(p_quote_id uuid,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes;
begin
  perform mushavo_private.billing_lock(auth.uid());
  select * into q from mushavo_private.billing_quotes where id=p_quote_id and account_id=auth.uid();
  if not found then raise insufficient_privilege; end if;
  if q.accepted_at is not null then raise exception 'Use the cancellation route for an accepted offer.'; end if;
  if q.declined_at is null then
    update mushavo_private.billing_quotes set declined_at=now(),decline_reason=left(coalesce(p_reason,''),2000) where id=q.id;
  end if;
  return q.id;
end;
$$;

create or replace function public.billing_issue_invoice(p_agreement_id uuid,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; q mushavo_private.billing_quotes; first_q mushavo_private.billing_quotes;
  next_no integer; start_day date; end_day date;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found or p_request_id is null then raise exception 'Select the agreement and request ID.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  select * into q from mushavo_private.billing_quotes where id=p_request_id;
  if found then
    if q.kind='invoice' and q.agreement_id=a.id then return q.id; end if;
    raise exception 'Request ID already used.';
  end if;
  if a.cancelled_at is not null or not exists (select from mushavo_private.billing_context(a.account_id))
    then raise exception 'Agreement is unavailable for recurring invoices.'; end if;
  select * into first_q from mushavo_private.billing_quotes where id=a.id;
  select * into q from mushavo_private.billing_quotes where agreement_id=a.id and declined_at is null order by period_no desc limit 1;
  if q.paid_at is null and q.period_end>=(now() at time zone 'UTC')::date then
    raise exception 'An unpaid invoice is already open.'; end if;
  next_no := q.period_no+1;
  start_day := (first_q.period_start+make_interval(months=>next_no))::date;
  end_day := (first_q.period_start+make_interval(months=>next_no+1))::date-1;
  -- Missed months create no charge. Resume at the current anchored month at the
  -- originally accepted price, with an explicit new invoice/payment instruction.
  if end_day<(now() at time zone 'UTC')::date then
    next_no := (extract(year from age((now() at time zone 'UTC')::date,first_q.period_start))::int*12)
               + extract(month from age((now() at time zone 'UTC')::date,first_q.period_start))::int;
    if (first_q.period_start+make_interval(months=>next_no+1))::date <= (now() at time zone 'UTC')::date then
      next_no:=next_no+1; end if;
    start_day := (first_q.period_start+make_interval(months=>next_no))::date;
    end_day := (first_q.period_start+make_interval(months=>next_no+1))::date-1;
  end if;
  insert into mushavo_private.billing_quotes(id,account_id,agreement_id,kind,period_no,plan,plan_id,plan_data,country_id,payer_type,company_id,currency,
    recurring_amount,setup_milestones,offer,terms_version,period_start,period_end,issued_by)
  values(p_request_id,a.account_id,a.id,'invoice',next_no,first_q.plan,first_q.plan_id,first_q.plan_data,first_q.country_id,first_q.payer_type,first_q.company_id,
    first_q.currency,first_q.recurring_amount,'[]',jsonb_set(first_q.offer,'{start_date}',to_jsonb(start_day::text)),first_q.terms_version,start_day,end_day,auth.uid());
  return p_request_id;
end;
$$;
-- A private receipt for the entitlement last written by monthly billing. Existing
-- independent subscriptions and subsequent manual grants retain ownership.
create table if not exists mushavo_private.billing_entitlement_owners (
  account_id uuid primary key references public.profiles(id) on delete cascade,
  agreement_id uuid not null,
  plan_id uuid not null,
  paid_through date not null,
  grant_fields jsonb not null
);
alter table mushavo_private.billing_entitlement_owners enable row level security;
revoke all on mushavo_private.billing_entitlement_owners from public, anon, authenticated;

create or replace function mushavo_private.billing_apply_entitlement(
  p_account_id uuid, p_plan_id uuid, p_plan_data jsonb,
  p_start date, p_end date, p_cancel_now boolean, p_agreement_id uuid
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  owner_row mushavo_private.billing_entitlement_owners%rowtype;
  account public.profiles%rowtype;
  plan public.pricing_plans%rowtype;
  landlord_plan public.landlord_subscriptions%rowtype;
  company public.management_companies%rowtype;
  kind text;
  today_utc date := (now() at time zone 'UTC')::date;
  through_date date;
  existing_expiry date;
  existing_status text;
  current_fields jsonb;
  grant_limits jsonb;
  previous_limits jsonb;
  entitlement_row_id uuid;
  account_country uuid;
begin
  if p_cancel_now is null or p_agreement_id is null or p_plan_id is null then
    raise exception 'Missing billing agreement or plan.';
  end if;
  select * into account from public.profiles where id = p_account_id for update;
  if not found then raise exception 'Billing account missing.'; end if;
  select * into owner_row from mushavo_private.billing_entitlement_owners where account_id = account.id for update;
  if p_cancel_now and (owner_row.agreement_id is distinct from p_agreement_id or owner_row.plan_id is distinct from p_plan_id) then
    return;
  end if;
  select * into plan from jsonb_populate_record(null::public.pricing_plans, p_plan_data);
  kind := case when account.role = 'landlord' then 'landlord'
               when account.role = 'staff' and account.staff_type = 'freelancer' then 'ipm'
               when account.role = 'management_leader' then 'pmc' end;
  if kind is null or kind is distinct from plan.account_type or plan.id is distinct from p_plan_id then
    if p_cancel_now then return; end if;
    raise exception 'Paid plan and account type do not match.';
  end if;

  account_country := account.country_id;
  case kind
    when 'landlord' then
      select * into landlord_plan from public.landlord_subscriptions where landlord_id = account.id
        order by coalesce(updated_at,created_at,expires_at) desc, created_at desc, id desc limit 1 for update;
      existing_expiry := (landlord_plan.expires_at at time zone 'UTC')::date;
      existing_status := landlord_plan.status::text;
      entitlement_row_id := landlord_plan.id;
      previous_limits := jsonb_build_array(landlord_plan.subscription_plan, landlord_plan.property_limit,
        landlord_plan.unit_limit, landlord_plan.personal_staff_limit, landlord_plan.partner_connection_limit);
      grant_limits := jsonb_build_array(plan.plan_key, plan.property_limit, plan.unit_limit, plan.personal_staff_limit, plan.partner_connection_limit);
    when 'ipm' then
      existing_expiry := account.staff_subscription_expires_at;
      existing_status := account.staff_subscription_status;
      entitlement_row_id := account.id;
      previous_limits := jsonb_build_array(account.staff_max_landlords,account.staff_max_properties_per_landlord);
      grant_limits := jsonb_build_array(plan.landlord_limit,plan.properties_per_landlord_limit);
    when 'pmc' then
      select * into company from public.management_companies where leader_profile_id = account.id for update;
      if not found then
        if p_cancel_now then return; end if;
        raise exception 'The billing account has no management company.';
      end if;
      account_country := company.country_id;
      existing_expiry := company.subscription_expires_at;
      existing_status := company.subscription_status;
      entitlement_row_id := company.id;
      previous_limits := jsonb_build_array(company.max_landlords, company.max_properties, company.max_staff);
      grant_limits := jsonb_build_array(plan.landlord_limit,plan.property_limit,plan.staff_limit);
  end case;

  current_fields := jsonb_build_array(entitlement_row_id,previous_limits,existing_expiry);
  if owner_row.account_id is not null and
     (owner_row.grant_fields <> current_fields or existing_status not in ('active','suspended')) then
    -- Someone independently changed limits, the grant row or its expiry. Do
    -- not shorten that access. A new receipt must reconcile it first.
    if p_cancel_now then return; end if;
    raise exception 'Billing entitlement was changed independently. Reconcile before recording payment.';
  end if;

  if p_cancel_now then
    through_date := least(existing_expiry,today_utc - 1);
    if through_date is distinct from existing_expiry then
      case kind
        when 'landlord' then
          update public.landlord_subscriptions
          set expires_at=((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond'
          where id=entitlement_row_id;
        when 'ipm' then
          update public.profiles set staff_subscription_expires_at=through_date where id=account.id;
        when 'pmc' then
          update public.management_companies set subscription_expires_at=through_date where id=company.id;
      end case;
      update mushavo_private.billing_entitlement_owners
      set paid_through=through_date,grant_fields=jsonb_build_array(entitlement_row_id,previous_limits,through_date)
      where account_id=account.id;
    end if;
    return;
  else
    if p_start is null or p_end is null or p_start > p_end or p_end < today_utc then
      raise exception 'The payment period must be current or continuous with current access.';
    end if;
    if plan.country_code is distinct from 'ZW' or account_country is null
      or not exists (select 1 from public.countries where id=account_country and code='ZW') then
      raise exception 'Monthly billing is available in Zimbabwe only.';
    end if;
    if plan.plan_key is null or plan.plan_key = 'free' or grant_limits @> '[null]'::jsonb then
      raise exception 'A paid plan with complete capacity limits is required.';
    end if;
    if owner_row.agreement_id is not null and owner_row.agreement_id <> p_agreement_id and owner_row.paid_through >= today_utc then
      raise exception 'A different paid agreement still owns this entitlement.';
    end if;
    if owner_row.agreement_id = p_agreement_id and owner_row.plan_id <> p_plan_id then
      raise exception 'The existing agreement uses a different plan.';
    end if;
    if p_start > today_utc and (owner_row.agreement_id is distinct from p_agreement_id
       or owner_row.paid_through < today_utc or p_start > owner_row.paid_through + 1 or previous_limits <> grant_limits) then
      raise exception 'A new entitlement cannot activate before its start.';
    end if;
    if owner_row.account_id is null and entitlement_row_id is not null and (
       (coalesce(existing_expiry,'infinity'::date) >= today_utc and (
          existing_status = 'suspended'
          or (existing_status = 'active' and (kind <> 'landlord' or landlord_plan.subscription_plan <> 'free'))
       ))
       or (existing_status = 'trial' and existing_expiry > p_end)
       or (kind='landlord' and landlord_plan.subscription_plan='free' and existing_status='active'
         and (landlord_plan.property_limit > plan.property_limit or landlord_plan.unit_limit > plan.unit_limit
              or landlord_plan.personal_staff_limit > plan.personal_staff_limit
              or landlord_plan.partner_connection_limit > plan.partner_connection_limit))
    ) then
      raise exception 'Independent subscription already grants access. Reconcile its term and limits before recording payment.';
    end if;
    through_date := case when owner_row.agreement_id = p_agreement_id then greatest(owner_row.paid_through,p_end) else p_end end;
  end if;

  case kind
    when 'landlord' then
      if landlord_plan.id is null then
        insert into public.landlord_subscriptions(landlord_id,country_id,subscription_plan,property_limit,
          unit_limit,personal_staff_limit,partner_connection_limit,status,expires_at)
        values (account.id,account_country,plan.plan_key,plan.property_limit,plan.unit_limit,plan.personal_staff_limit,
          plan.partner_connection_limit,'active',((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond')
        returning id into entitlement_row_id;
      else
        update public.landlord_subscriptions
        set subscription_plan=plan.plan_key, property_limit=plan.property_limit, unit_limit=plan.unit_limit,
          personal_staff_limit=plan.personal_staff_limit, partner_connection_limit=plan.partner_connection_limit,
          status=case when status='suspended' then status else 'active'::public.subscription_status end,
          expires_at=((through_date + 1)::timestamp at time zone 'UTC') - interval '1 microsecond'
        where id=landlord_plan.id;
      end if;
    when 'ipm' then
      update public.profiles set staff_max_landlords=plan.landlord_limit,
        staff_max_properties_per_landlord=plan.properties_per_landlord_limit,
        staff_subscription_status=case when staff_subscription_status='suspended' then 'suspended' else 'active' end,
        staff_subscription_expires_at=through_date where id=account.id;
    when 'pmc' then
      update public.management_companies set max_landlords=plan.landlord_limit,max_properties=plan.property_limit,
        max_staff=plan.staff_limit,
        subscription_status=case when subscription_status='suspended' then 'suspended' else 'active' end,
        subscription_expires_at=through_date where id=company.id;
  end case;
  insert into mushavo_private.billing_entitlement_owners(account_id,agreement_id,plan_id,paid_through,grant_fields)
  values (account.id,p_agreement_id,p_plan_id,through_date,jsonb_build_array(entitlement_row_id,grant_limits,through_date))
  on conflict (account_id) do update set agreement_id=excluded.agreement_id, plan_id=excluded.plan_id,
    paid_through=excluded.paid_through, grant_fields=excluded.grant_fields;
end;
$$;
revoke all on function mushavo_private.billing_apply_entitlement(uuid,uuid,jsonb,date,date,boolean,uuid)
  from public, anon, authenticated;

alter table mushavo_private.billing_quotes add column if not exists milestone_times jsonb not null default '{}';

-- A cleared future invoice is refundable immediately. Its account capacity starts
-- on its quoted UTC date, including when only delegated staff return to the app.
create table if not exists mushavo_private.billing_scheduled_access (
  quote_id uuid primary key references mushavo_private.billing_quotes(id),
  account_id uuid not null references public.profiles(id),
  start_day date not null,
  finished_at timestamptz,
  last_review_at timestamptz
);
create index if not exists billing_due_access on mushavo_private.billing_scheduled_access(account_id,start_day)
  where finished_at is null;
alter table mushavo_private.billing_scheduled_access enable row level security;
revoke all on mushavo_private.billing_scheduled_access from public,anon,authenticated;

create or replace function mushavo_private.billing_credit_entitlement(q mushavo_private.billing_quotes)
returns void language plpgsql set search_path='' as $$
declare
  today date := (now() at time zone 'UTC')::date;
  legacy_overlap boolean;
begin
  if q.period_start <= today then
    perform mushavo_private.billing_apply_entitlement(q.account_id,q.plan_id,q.plan_data,q.period_start,q.period_end,false,q.agreement_id);
    return;
  end if;
  -- Do not take payment against an independently funded overlapping subscription.
  -- Acquisition and expiry are checked again against the actual account on its start date.
  select exists(select from public.landlord_subscriptions l where l.landlord_id=q.account_id and l.status in ('active','suspended')
      and l.subscription_plan <> 'free' and (l.expires_at at time zone 'UTC')::date >= q.period_start)
    or exists(select from public.profiles p where p.id=q.account_id and p.role='staff' and p.staff_type='freelancer'
        and p.staff_subscription_status in ('active','suspended') and coalesce(p.staff_subscription_expires_at,'infinity'::date)>=q.period_start)
    or exists(select from public.management_companies c where c.leader_profile_id=q.account_id and c.subscription_status in ('active','suspended')
        and coalesce(c.subscription_expires_at,'infinity'::date)>=q.period_start) into legacy_overlap;
  if legacy_overlap and not exists (select from mushavo_private.billing_entitlement_owners o
        where o.account_id=q.account_id and o.agreement_id=q.agreement_id and o.plan_id=q.plan_id) then
    raise exception 'An independent paid entitlement overlaps the quoted start.';
  end if;
  insert into mushavo_private.billing_scheduled_access(quote_id,account_id,start_day)
    values(q.id,q.account_id,q.period_start) on conflict(quote_id) do nothing;
end;
$$;

create or replace function mushavo_private.billing_activate_due_account(p_account uuid,p_retry_review boolean)
returns integer language plpgsql set search_path='' as $$
declare
  today date := (now() at time zone 'UTC')::date;
  due record; through_day date; activated integer := 0;
begin
  if p_account is null or not exists (select from mushavo_private.billing_scheduled_access
       where account_id=p_account and start_day<=today and finished_at is null and (last_review_at is null or p_retry_review)) then return 0; end if;
  perform mushavo_private.billing_lock(p_account);
  for due in select q.*, a.cancelled_at,a.cancellation_mode,a.effective_end
    from mushavo_private.billing_scheduled_access x join mushavo_private.billing_quotes q on q.id=x.quote_id
    join mushavo_private.billing_agreements a on a.id=q.agreement_id and a.account_id=q.account_id
    where x.account_id=p_account and x.start_day<=today and x.finished_at is null and q.paid_at is not null
      and (x.last_review_at is null or p_retry_review)
    order by x.start_day,q.period_no,q.id
  loop
    through_day := least(due.period_end,due.effective_end);
    if through_day >= today and (due.cancelled_at is null or due.cancellation_mode='period_end') then
      begin
        perform mushavo_private.billing_apply_entitlement(due.account_id,due.plan_id,due.plan_data,
          due.period_start,through_day,false,due.agreement_id);
      exception when raise_exception then
        -- A concurrent legacy entitlement, changed legal payer, or manual capacity
        -- has priority. An administrator can review and retry without changing the receipt.
        update mushavo_private.billing_scheduled_access set last_review_at=now() where quote_id=due.id;
        continue;
      end;
      activated := activated + 1;
    end if;
    update mushavo_private.billing_scheduled_access set finished_at=now(),last_review_at=null where quote_id=due.id;
  end loop;
  return activated;
end;
$$;

-- Explicit write RPC, called before the stable access-state read. It can only
-- realize a verified, dated grant; members cannot choose a payer or modify a plan.
create or replace function public.billing_activate_due_access()
returns void language plpgsql security definer set search_path='' as $$
declare actor public.profiles; parent uuid;
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  select * into actor from public.profiles where id=auth.uid() and archived_at is null;
  if not found then return; end if;
  if actor.role in ('landlord','management_leader') or (actor.role='staff' and actor.staff_type='freelancer') then
    perform mushavo_private.billing_activate_due_account(actor.id,false);
  elsif actor.role='staff' then
    select (array_agg(sp.landlord_id))[1] into parent from public.staff_permissions sp
      where sp.staff_profile_id=actor.id and sp.status='approved' and (actor.landlord_id is null or actor.landlord_id=sp.landlord_id)
      having count(*)=1;
    perform mushavo_private.billing_activate_due_account(parent,false);
  elsif actor.role='management_staff' then
    select (array_agg(c.leader_profile_id))[1] into parent from public.management_staff_permissions msp
      join public.management_companies c on c.id=msp.management_company_id
      where msp.staff_profile_id=actor.id and msp.status='approved' having count(*)=1;
    perform mushavo_private.billing_activate_due_account(parent,false);
  end if;
end;
$$;
-- A payer-owned quote awaiting manual review also appears in the administrator's
-- account overview. Retrying a specific account only touches its own cleared receipts.
create or replace function public.billing_activate_due_entitlements(p_account_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
begin
  perform mushavo_private.require_active_super_admin();
  return mushavo_private.billing_activate_due_account(p_account_id,true);
end;
$$;

-- Reconcile period-end notice using its original notice date. Previously paid or
-- queued future invoices cannot lengthen the requested paid-through date.
create or replace function mushavo_private.billing_clip_entitlement(
  p_account_id uuid,p_agreement_id uuid,p_inclusive_end date
) returns void language plpgsql set search_path='' as $$
declare
  owner_row mushavo_private.billing_entitlement_owners;
  actor public.profiles; s public.landlord_subscriptions; c public.management_companies;
  current_end date; entitlement_id uuid; limits jsonb; status text;
begin
  if p_inclusive_end is null then raise exception 'The verified end date is required.'; end if;
  select * into actor from public.profiles where id=p_account_id for update;
  select * into owner_row from mushavo_private.billing_entitlement_owners where account_id=p_account_id for update;
  if not found or owner_row.agreement_id<>p_agreement_id or owner_row.paid_through<=p_inclusive_end then return; end if;
  if actor.role='landlord' then
    select * into s from public.landlord_subscriptions where landlord_id=actor.id
      order by coalesce(updated_at,created_at,expires_at) desc,created_at desc,id desc limit 1 for update;
    entitlement_id:=s.id; current_end:=(s.expires_at at time zone 'UTC')::date; status:=s.status::text;
    limits:=jsonb_build_array(s.subscription_plan,s.property_limit,s.unit_limit,s.personal_staff_limit,s.partner_connection_limit);
  elsif actor.role='staff' and actor.staff_type='freelancer' then
    entitlement_id:=actor.id; current_end:=actor.staff_subscription_expires_at; status:=actor.staff_subscription_status;
    limits:=jsonb_build_array(actor.staff_max_landlords,actor.staff_max_properties_per_landlord);
  elsif actor.role='management_leader' then
    select * into c from public.management_companies where leader_profile_id=actor.id for update;
    entitlement_id:=c.id; current_end:=c.subscription_expires_at; status:=c.subscription_status;
    limits:=jsonb_build_array(c.max_landlords,c.max_properties,c.max_staff);
  else return;
  end if;
  if status is null or status not in ('active','suspended') or
     owner_row.grant_fields<>jsonb_build_array(entitlement_id,limits,current_end) then return; end if;
  if actor.role='landlord' then
    update public.landlord_subscriptions set expires_at=((p_inclusive_end+1)::timestamp at time zone 'UTC')-interval '1 microsecond' where id=s.id;
  elsif actor.role='staff' then
    update public.profiles set staff_subscription_expires_at=p_inclusive_end where id=actor.id;
  else
    update public.management_companies set subscription_expires_at=p_inclusive_end where id=c.id;
  end if;
  update mushavo_private.billing_entitlement_owners set paid_through=p_inclusive_end,
    grant_fields=jsonb_build_array(entitlement_id,limits,p_inclusive_end) where account_id=actor.id;
end;
$$;
revoke all on function mushavo_private.billing_credit_entitlement(mushavo_private.billing_quotes),
  mushavo_private.billing_activate_due_account(uuid,boolean), mushavo_private.billing_clip_entitlement(uuid,uuid,date),
  public.billing_activate_due_access(), public.billing_activate_due_entitlements(uuid) from public,anon,authenticated;
grant execute on function public.billing_activate_due_access(),public.billing_activate_due_entitlements(uuid) to authenticated;


drop function if exists mushavo_private.billing_add_receipt(mushavo_private.billing_quotes,text,uuid,uuid,numeric);
create or replace function mushavo_private.billing_add_receipt(q mushavo_private.billing_quotes,p_reference text,
  p_request_id uuid,p_duplicate_of uuid,p_amount numeric,p_received_at timestamptz)
returns uuid language plpgsql set search_path='' as $$
declare receipt_id uuid;
begin
  if nullif(trim(p_reference),'') is null or length(p_reference)>200 or p_request_id is null then
    raise exception 'Enter a verified transfer or cash receipt reference and request ID.'; end if;
  insert into public.platform_payments(payer_type,landlord_id,staff_id,management_company_id,country_id,amount_paid,
    paid_at,period_start,period_end,payment_for,pricing_plan_id,plan_key,plan_name,billing_cycle,notes,recorded_by,currency_code)
  values(q.payer_type,case when q.payer_type='landlord' then q.account_id end,case when q.payer_type='staff' then q.account_id end,
    q.company_id,q.country_id,p_amount,(p_received_at at time zone 'UTC')::date,q.period_start,q.period_end,'subscription',(select id from public.pricing_plans where id=q.plan_id),
    q.plan,q.plan_data->>'plan_name','monthly',case when p_duplicate_of is null then 'Cleared monthly invoice' else 'Cleared duplicate; refund due' end,
    auth.uid(),q.currency) returning id into receipt_id;
  insert into mushavo_private.billing_payments(id,quote_id,request_id,reference,amount,currency,verified_by,duplicate_of,received_at)
    values(receipt_id,q.id,p_request_id,trim(p_reference),p_amount,q.currency,auth.uid(),p_duplicate_of,p_received_at);
  return receipt_id;
end;
$$;

alter table mushavo_private.billing_payments add column if not exists received_at timestamptz not null default now();

drop function if exists public.billing_record_payment(uuid,text,uuid);
create or replace function public.billing_record_payment(p_quote_id uuid,p_reference text,p_request_id uuid,p_received_at timestamptz default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes; receipt mushavo_private.billing_payments; total numeric; a mushavo_private.billing_agreements;
  received timestamptz := coalesce(p_received_at,now());
begin
  perform mushavo_private.require_active_super_admin();
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if not found then raise exception 'Unknown invoice.'; end if;
  perform mushavo_private.billing_lock(q.account_id);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  select * into receipt from mushavo_private.billing_payments where request_id=p_request_id or
    (quote_id=q.id and duplicate_of is null) limit 1;
  if found then
    if receipt.quote_id=q.id and receipt.duplicate_of is null and lower(receipt.reference)=lower(trim(p_reference)) and (p_received_at is null or receipt.received_at=p_received_at) then return receipt.id; end if;
    raise exception 'An invoice or transfer has already been recorded. Reconcile any separate duplicate funds.';
  end if;
  select * into a from mushavo_private.billing_agreements where id=q.agreement_id;
  if q.accepted_at is null or q.declined_at is not null or a.id is null or received<q.accepted_at or received>now() then
    raise exception 'A dated accepted invoice and verifiable payment time are required.'; end if;
  if a.cancelled_at is null and not exists (select from mushavo_private.billing_context(q.account_id) x where x.country_id=q.country_id and
      x.company_id is not distinct from q.company_id and x.payer_type=q.payer_type) then raise exception 'A current eligible payer is required.'; end if;
  -- The original dated and accepted total is paid in full. A partial or unverified remittance is not a receipt.
  select q.recurring_amount+coalesce(sum((m->>'amount')::numeric),0) into total from jsonb_array_elements(q.setup_milestones) m;
  if a.cancelled_at is null then
    perform mushavo_private.billing_credit_entitlement(q);
  end if;
  receipt.id := mushavo_private.billing_add_receipt(q,p_reference,p_request_id,null,total,received);
  if a.cancelled_at is not null then
    insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
      values(receipt.id,total,q.currency,'payment_after_cancellation',(now() at time zone 'UTC')::date+14);
  end if;
  update mushavo_private.billing_quotes set paid_at=now() where id=q.id;
  return receipt.id;
end;
$$;

create or replace function public.billing_record_duplicate(p_payment_id uuid,p_reference text,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare original mushavo_private.billing_payments; q mushavo_private.billing_quotes; duplicate mushavo_private.billing_payments;
begin
  perform mushavo_private.require_active_super_admin();
  select * into original from mushavo_private.billing_payments where id=p_payment_id and duplicate_of is null;
  if not found then raise exception 'Select the original cleared receipt.'; end if;
  select * into q from mushavo_private.billing_quotes where id=original.quote_id;
  perform mushavo_private.billing_lock(q.account_id);
  select * into duplicate from mushavo_private.billing_payments where request_id=p_request_id or lower(reference)=lower(trim(p_reference)) limit 1;
  if found then
    if duplicate.duplicate_of=original.id and lower(duplicate.reference)=lower(trim(p_reference)) then return duplicate.id; end if;
    raise exception 'A duplicate requires a distinct cleared transfer.'; end if;
  duplicate.id := mushavo_private.billing_add_receipt(q,p_reference,p_request_id,original.id,original.amount,now());
  insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
    values(duplicate.id,original.amount,original.currency,'duplicate',(now() at time zone 'UTC')::date+14);
  return duplicate.id;
end;
$$;

create or replace function public.billing_complete_setup(p_quote_id uuid,p_milestone integer)
returns void language plpgsql security definer set search_path='' as $$
declare q mushavo_private.billing_quotes;
begin
  perform mushavo_private.require_active_super_admin();
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if not found then raise exception 'Unknown quote.'; end if;
  perform mushavo_private.billing_lock(q.account_id);
  select * into q from mushavo_private.billing_quotes where id=p_quote_id;
  if p_milestone is null or p_milestone<0 or p_milestone>=jsonb_array_length(q.setup_milestones) then raise exception 'Unknown setup milestone.'; end if;
  if q.milestone_times ? p_milestone::text then return; end if;
  if q.paid_at is null or not exists(select from mushavo_private.billing_agreements where id=q.agreement_id and cancelled_at is null)
    then raise exception 'Only paid, open work can be marked complete.'; end if;
  update mushavo_private.billing_quotes set completed_milestones=completed_milestones||to_jsonb(p_milestone),
    milestone_times=milestone_times||jsonb_build_object(p_milestone::text,now()) where id=q.id;
end;
$$;

-- Capture a verified notice arriving through the monitored support channel. Keep the
-- actual received time, transfer-independent reference and verifying administrator.
create table if not exists mushavo_private.billing_support_notices (
  request_id uuid primary key, agreement_id uuid not null references mushavo_private.billing_agreements(id),
  enquiry_id uuid not null unique references public.enquiries(id), received_at timestamptz not null, mode text not null,
  reference text not null, recorded_by uuid not null references public.profiles(id), recorded_at timestamptz not null default now()
);
create unique index if not exists billing_support_original_notice on mushavo_private.billing_support_notices(agreement_id,lower(reference));
alter table mushavo_private.billing_support_notices enable row level security;
revoke all on mushavo_private.billing_support_notices from public,anon,authenticated;

create or replace function public.billing_log_cancellation_notice(p_agreement_id uuid,p_mode text,p_received_at timestamptz,p_reference text,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; n mushavo_private.billing_support_notices; account public.profiles; enquiry_id uuid;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found then raise exception 'Select the agreement for the verified support notice.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  if p_request_id is null or p_received_at is null or p_received_at>now() or p_received_at<a.accepted_at or
    p_mode is null or p_mode not in ('immediate','period_end') or nullif(trim(p_reference),'') is null or length(p_reference)>200 then
    raise exception 'Check the original received date, reference and cancellation instruction.'; end if;
  select * into n from mushavo_private.billing_support_notices where request_id=p_request_id or
    (agreement_id=a.id and lower(reference)=lower(trim(p_reference))) limit 1;
  if found then
    if n.agreement_id=a.id and n.received_at=p_received_at and n.mode=p_mode and lower(n.reference)=lower(trim(p_reference)) then
      return n.enquiry_id; end if;
    raise exception 'The case reference or request ID was already used.'; end if;
  select * into account from public.profiles where id=a.account_id;
  insert into public.enquiries(enquiry_type,email,full_name,country_name,message,source,created_at,cancellation_choice)
    values('cancellation',lower(trim(account.email)),account.full_name,'Not provided','Verified support notice: '||trim(p_reference),
      'account_request',p_received_at,p_mode) returning id into enquiry_id;
  insert into mushavo_private.billing_support_notices(request_id,agreement_id,enquiry_id,received_at,mode,reference,recorded_by)
    values(p_request_id,a.id,enquiry_id,p_received_at,p_mode,trim(p_reference),auth.uid());
  return enquiry_id;
end;
$$;

create or replace function public.billing_verify_cancellation(p_agreement_id uuid,p_request_id uuid,p_mode text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a mushavo_private.billing_agreements; e public.enquiries; original mushavo_private.billing_quotes;
  received_day date; last_day date; paid_at_receipt date; effective date; protection boolean; paid record; setup_credit numeric; credit numeric;
begin
  perform mushavo_private.require_active_super_admin();
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if not found then raise exception 'Unknown agreement.'; end if;
  perform mushavo_private.billing_lock(a.account_id);
  select * into a from mushavo_private.billing_agreements where id=p_agreement_id;
  if a.cancelled_at is not null then
    if a.cancellation_request=p_request_id and a.cancellation_mode=p_mode then return a.id; end if;
    raise exception 'This agreement has already been cancelled.'; end if;
  if p_mode is null or p_mode not in ('immediate','period_end') then raise exception 'Confirm the customer’s chosen end date.'; end if;
  -- The administrator verifies the caller out-of-band. An anonymous request alone never changes access.
  select e0.* into e from public.enquiries e0 join public.profiles p on p.id=a.account_id and lower(trim(p.email))=lower(trim(e0.email))
    where e0.id=p_request_id and e0.source='account_request' and e0.enquiry_type='cancellation'
    and e0.created_at>=a.accepted_at and e0.created_at<=now()
    and (e0.cancellation_choice=p_mode or e0.cancellation_choice is null) for share of e0;
  if not found then raise exception 'Select a matching, verified cancellation request and its original instruction.'; end if;
  received_day := (e.created_at at time zone 'UTC')::date;
  protection := received_day <= (a.accepted_at at time zone 'UTC')::date+14;
  select * into original from mushavo_private.billing_quotes where id=a.id;
  select max(q.period_end),max(q.period_end) filter (where r.received_at<=e.created_at) into last_day,paid_at_receipt
    from mushavo_private.billing_quotes q join mushavo_private.billing_payments r on r.quote_id=q.id and r.duplicate_of is null
    where q.agreement_id=a.id;
  effective := case when p_mode='period_end' then greatest(received_day,paid_at_receipt) else received_day end;
  update mushavo_private.billing_agreements set cancelled_at=now(),verified_by=auth.uid(),cancellation_request=e.id,
    cancellation_mode=p_mode,effective_end=effective where id=a.id;
  -- Stop collecting on every outstanding invoice. Acceptance and prior financial records remain intact.
  if last_day is not null then
    if p_mode='immediate' then
      perform mushavo_private.billing_apply_entitlement(a.account_id,original.plan_id,original.plan_data,original.period_start,effective,true,a.id);
    elsif effective<last_day then
      perform mushavo_private.billing_clip_entitlement(a.account_id,a.id,effective);
    end if;
  end if;
  for paid in select r.id,r.amount,r.currency,q.recurring_amount,q.setup_milestones,q.milestone_times,q.period_start,q.period_end
    from mushavo_private.billing_quotes q join mushavo_private.billing_payments r on r.quote_id=q.id and r.duplicate_of is null
    where q.agreement_id=a.id loop
    if protection then credit := paid.amount;
    else
      select coalesce(sum((x.value->>'amount')::numeric),0) into setup_credit
        from jsonb_array_elements(paid.setup_milestones) with ordinality x(value,i)
        where not (paid.milestone_times ? (x.i-1)::text) or (paid.milestone_times->>((x.i-1)::text))::timestamptz>e.created_at;
      credit := setup_credit + round(paid.recurring_amount *
        greatest(0,least(paid.period_end-paid.period_start+1,paid.period_end-effective))::numeric /
        (paid.period_end-paid.period_start+1),2);
    end if;
    if credit>0 then
      insert into mushavo_private.billing_refunds(payment_id,amount,currency,reason,due_on)
        values(paid.id,least(credit,paid.amount),paid.currency,case when protection then '14_day_guarantee' else 'unused_service_and_setup' end,received_day+14);
    end if;
  end loop;
  update public.enquiries set status='resolved',handled_by=auth.uid(),handled_at=now() where id=e.id;
  return a.id;
end;
$$;

alter table mushavo_private.billing_refunds add column if not exists reconciled_at timestamptz;
drop function if exists public.billing_record_refund(uuid,text);
create or replace function public.billing_record_refund(p_refund_id uuid,p_reference text,p_returned_at timestamptz default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare r mushavo_private.billing_refunds; transferred timestamptz := coalesce(p_returned_at,now());
begin
  perform mushavo_private.require_active_super_admin();
  if nullif(trim(p_reference),'') is null or length(p_reference)>200 then raise exception 'Enter the completed refund transfer reference.'; end if;
  select * into r from mushavo_private.billing_refunds where id=p_refund_id for update;
  if not found then raise exception 'Select a refund obligation.'; end if;
  if r.returned_at is not null then
    if lower(r.reference)=lower(trim(p_reference)) and (p_returned_at is null or r.returned_at=p_returned_at) then return r.id; end if;
    raise exception 'Refund already reconciled with a different transfer.'; end if;
  if transferred>now() or transferred<(select received_at from mushavo_private.billing_payments where id=r.payment_id) then
    raise exception 'Check the verified return-transfer timestamp.'; end if;
  update mushavo_private.billing_refunds set returned_at=transferred,reconciled_at=now(),returned_by=auth.uid(),reference=trim(p_reference) where id=r.id;
  return r.id;
end;
$$;

create or replace function mushavo_private.billing_overview(p_account_id uuid,p_admin boolean)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object(
    'quotes',coalesce((select jsonb_agg((to_jsonb(q)-'milestone_times'-'issued_by'||jsonb_build_object('plan_data',q.plan_data-'updated_by')) order by q.issued_at desc,q.id) from mushavo_private.billing_quotes q where q.account_id=p_account_id),'[]'::jsonb),
    'agreements',coalesce((select jsonb_agg((to_jsonb(a)-'verified_by'||jsonb_build_object('status',case when a.cancelled_at is null then 'open' else 'cancelled' end))
      order by a.accepted_at desc,a.id) from mushavo_private.billing_agreements a where a.account_id=p_account_id),'[]'::jsonb),
    'payments',coalesce((select jsonb_agg((to_jsonb(r)-'verified_by'-'request_id') order by r.verified_at desc,r.id) from mushavo_private.billing_payments r
      join mushavo_private.billing_quotes q on q.id=r.quote_id where q.account_id=p_account_id),'[]'::jsonb),
    'refunds',coalesce((select jsonb_agg((to_jsonb(f)-'returned_by') order by f.due_on desc,f.id) from mushavo_private.billing_refunds f
      join mushavo_private.billing_payments r on r.id=f.payment_id join mushavo_private.billing_quotes q on q.id=r.quote_id where q.account_id=p_account_id),'[]'::jsonb),
    'scheduled_access',coalesce((select jsonb_agg(to_jsonb(b)-'account_id' order by b.start_day,b.quote_id)
      from mushavo_private.billing_scheduled_access b where p_admin and b.account_id=p_account_id),'[]'::jsonb),
    'requests',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'created_at',e.created_at,'email',e.email,
      'cancellation_choice',e.cancellation_choice,'message',e.message) order by e.created_at desc,e.id)
      from public.enquiries e join public.profiles p on lower(trim(p.email))=lower(trim(e.email))
      where p_admin and p.id=p_account_id and e.source='account_request' and e.enquiry_type='cancellation'
        and not exists(select from mushavo_private.billing_agreements a where a.cancellation_request=e.id)),'[]'::jsonb)
  );
$$;

create or replace function public.billing_my_overview() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise insufficient_privilege; end if;
  return mushavo_private.billing_overview(auth.uid(),false);
end;
$$;
create or replace function public.billing_admin_overview(p_account_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform mushavo_private.require_active_super_admin();
  return mushavo_private.billing_overview(p_account_id,true);
end;
$$;

-- Capture the original receipt IDs once. Direct legacy entries can reconcile only
-- a known prior commercial relationship on its existing terms. New sales use the
-- accepted-quote route. Creating a legacy receipt cannot expand this baseline.
create table if not exists mushavo_private.billing_cutover (
  singleton boolean primary key default true check (singleton), started_at timestamptz not null default now()
);
create table if not exists mushavo_private.billing_legacy_terms (
  payment_id uuid primary key,payer_type text,account_id uuid,plan_key text,currency text,
  country_id uuid,billing_cycle text,amount numeric
);
create index if not exists billing_legacy_payer on mushavo_private.billing_legacy_terms(payer_type,account_id);
alter table mushavo_private.billing_cutover enable row level security;
alter table mushavo_private.billing_legacy_terms enable row level security;
revoke all on mushavo_private.billing_cutover,mushavo_private.billing_legacy_terms from public,anon,authenticated;
with first_install as (
  insert into mushavo_private.billing_cutover(singleton) values(true) on conflict do nothing returning singleton
)
insert into mushavo_private.billing_legacy_terms(payment_id,payer_type,account_id,plan_key,currency,country_id,billing_cycle,amount)
  select id,payer_type,coalesce(landlord_id,staff_id,management_company_id),plan_key,currency_code,country_id,billing_cycle,amount_paid
  from public.platform_payments cross join first_install where currency_code is not null and plan_key is not null and billing_cycle is not null;

create or replace function mushavo_private.billing_allow_legacy(p public.platform_payments)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from mushavo_private.billing_legacy_terms h where h.account_id=coalesce(p.landlord_id,p.staff_id,p.management_company_id)
    and h.payer_type=p.payer_type and h.plan_key=p.plan_key and h.currency=p.currency_code
    and h.country_id is not distinct from p.country_id and h.billing_cycle=p.billing_cycle and h.amount=p.amount_paid)
  and not exists(select from mushavo_private.billing_quotes q where q.paid_at is not null and
    p.period_end>=q.period_start and (q.account_id=coalesce(p.landlord_id,p.staff_id) or q.company_id=p.management_company_id));
$$;

create or replace function mushavo_private.billing_protect_receipt()
returns trigger language plpgsql security definer set search_path='' as $$
begin
    if tg_op='INSERT' and not mushavo_private.billing_allow_legacy(new) then
      raise exception 'Use an accepted Zimbabwe monthly quote for a new platform payment.'; end if;
    if tg_op='UPDATE' and to_jsonb(new) is distinct from to_jsonb(old) and mushavo_private.billing_is_managed_receipt(old.id) then raise exception 'A cleared monthly receipt is immutable.'; end if;
    if tg_op='UPDATE' and row(new.payer_type,new.landlord_id,new.staff_id,new.management_company_id,
      new.country_id,new.plan_key,new.billing_cycle) is distinct from row(old.payer_type,old.landlord_id,
      old.staff_id,old.management_company_id,old.country_id,old.plan_key,old.billing_cycle)
      and not mushavo_private.billing_allow_legacy(new) then raise exception 'Use a quote to start a different commercial relationship.'; end if;
  return new;
end;
$$;
create or replace function mushavo_private.billing_is_managed_receipt(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from mushavo_private.billing_payments where id=p_id);
$$;
drop trigger if exists mushavo_billing_receipt_guard on public.platform_payments;
create trigger mushavo_billing_receipt_guard before insert or update on public.platform_payments
for each row when (current_user in ('authenticated','anon')) execute function mushavo_private.billing_protect_receipt();

-- Keep anonymous intake and private access restrictions. The exact billing paths
-- below operate solely on auth.uid() and allow a paused payer to inspect or respond.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := current_setting('request.path', true);
  request_method text := current_setting('request.method', true);
  state text;
begin
  -- The role setting correctly identifies the Data API caller even inside an existing definer hook.
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path in ('/rpc/my_account_access_state','/rpc/submit_account_request','/rpc/submit_cancellation_request','/rpc/delete_push_subscription',
    '/rpc/billing_activate_due_access','/rpc/billing_my_overview','/rpc/billing_accept_quote','/rpc/billing_decline_quote') then return; end if;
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
revoke all on function mushavo_private.billing_lock(uuid),mushavo_private.billing_context(uuid),
  mushavo_private.billing_add_receipt(mushavo_private.billing_quotes,text,uuid,uuid,numeric,timestamptz),
  mushavo_private.billing_overview(uuid,boolean),mushavo_private.billing_protect_receipt(),
  mushavo_private.billing_allow_legacy(public.platform_payments),mushavo_private.billing_is_managed_receipt(uuid)
  from public,anon,authenticated;


do $privileges$
declare signature text;
begin
  foreach signature in array array[
    'public.billing_issue_quote(uuid,text,text,numeric,jsonb,text,uuid,jsonb)','public.billing_accept_quote(uuid)',
    'public.billing_decline_quote(uuid,text)','public.billing_issue_invoice(uuid,uuid)',
    'public.billing_record_payment(uuid,text,uuid,timestamptz)','public.billing_record_duplicate(uuid,text,uuid)',
    'public.billing_complete_setup(uuid,integer)','public.billing_verify_cancellation(uuid,uuid,text)',
    'public.billing_log_cancellation_notice(uuid,text,timestamptz,text,uuid)',
    'public.billing_record_refund(uuid,text,timestamptz)','public.billing_my_overview()','public.billing_admin_overview(uuid)'
  ] loop
    execute format('revoke all on function %s from public,anon,authenticated',signature);
    execute format('grant execute on function %s to authenticated',signature);
  end loop;
end;
$privileges$;
notify pgrst,'reload schema';
commit;

-- Monthly billing rollout: 20261211130000_platform_refund_reporting.sql
-- Cash reporting is computed over the full permitted ledger, independently of
-- paginated receipt history. Money due is reported as cash only once returned.
create or replace function public.admin_platform_cash_report()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor_role public.user_role;
  month_start date := date_trunc('month', now() at time zone 'UTC')::date;
  report jsonb;
begin
  select p.role into actor_role from public.profiles p where p.id = auth.uid();
  if actor_role is null or actor_role not in ('super_admin','admin_staff')
     or public.my_account_access_state() is distinct from 'active' then
    raise insufficient_privilege using message = 'An active platform administrator is required.';
  end if;

  with receipt_scope as (
    select p.id, p.amount_paid, p.currency_code, p.paid_at,
      coalesce(p.country_id, landlord.country_id, staff.country_id, company.country_id) as market
    from public.platform_payments p
    left join public.profiles landlord on landlord.id = p.landlord_id
    left join public.profiles staff on staff.id = p.staff_id
    left join public.management_companies company on company.id = p.management_company_id
    where actor_role = 'super_admin' or (
      -- Match receipt RLS and the staff member's country selection, including
      -- a scoped landlord receipt with a missing historic country snapshot.
      (public.is_admin_staff_for_country(p.country_id) or public.admin_staff_can_access_landlord(p.landlord_id))
      and public.is_admin_staff_for_country(coalesce(p.country_id, landlord.country_id, staff.country_id, company.country_id))
    )
  ), movements as (
    select p.market, p.currency_code as currency, p.paid_at as cash_day, p.amount_paid as amount, false as returned
    from receipt_scope p
    union all
    select p.market, r.currency, (r.returned_at at time zone 'UTC')::date, r.amount, true
    from mushavo_private.billing_refunds r join receipt_scope p on p.id = r.payment_id
    where r.returned_at is not null
  ), totals as (
    select case when grouping(market) = 1 then 'all' else coalesce(market::text, 'unassigned') end as country,
      currency, period.name as period,
      count(*) filter (where not returned) as receipt_count, count(*) filter (where returned) as refund_count,
      -- A historic receipt may have no currency. Keep a count, never add such amounts.
      case when currency is not null then round(coalesce(sum(amount) filter (where not returned), 0), 2)::text end as gross,
      case when currency is not null then round(coalesce(sum(amount) filter (where returned), 0), 2)::text end as refunded,
      case when currency is not null then round(sum(case when returned then -amount else amount end), 2)::text end as net
    from movements
    cross join (values ('all'), ('month')) as period(name)
    where period.name = 'all' or (cash_day >= month_start and cash_day < month_start + interval '1 month')
    group by grouping sets ((market, currency, period.name), (currency, period.name))
  )
  select coalesce(jsonb_agg(to_jsonb(t) order by t.country, t.period, t.currency), '[]'::jsonb) into report from totals t;
  return report;
end;
$$;
revoke all on function public.admin_platform_cash_report() from public, anon, authenticated;
grant execute on function public.admin_platform_cash_report() to authenticated;
notify pgrst, 'reload schema';

-- Phase 1 access security: 20261212110000_phase_one_permissions.sql
begin;
-- Mushavo Phase 1.3. Apply as the app's migration owner, in one transaction.
-- A schema-specific REVOKE cannot cancel PostgreSQL's global PUBLIC default.
-- For this creator only, future functions in *any* schema must now grant access
-- explicitly. Also remove additive API-role defaults on the two app schemas.
-- Existing provider functions, other owners and service_role defaults are untouched.
alter default privileges revoke execute on functions from public, anon, authenticated;
alter default privileges in schema public, mushavo_private
  revoke execute on functions from public, anon, authenticated;

-- Anonymous pricing reads need no account or admin helpers. Authenticated users
-- keep published plans and staff visibility. The existing super-admin ALL policy
-- and restrictive account access policy continue to apply independently.
alter policy "pricing plans public read" on public.pricing_plans
  to anon, authenticated using (public_active);
drop policy if exists "pricing plans admin staff read" on public.pricing_plans;
create policy "pricing plans admin staff read" on public.pricing_plans
  for select to authenticated using (public.current_profile_role() = 'admin_staff');

-- These invoker routines use built-ins and explicitly qualified app relations.
-- Avoid inheriting an API caller's or job's search_path.
alter function public.external_assignment_scopes_overlap(boolean,uuid[],boolean,uuid[]) set search_path = '';
alter function public.generate_invite_token(integer) set search_path = '';
alter function public.generate_six_digit_code() set search_path = '';
alter function public.inspection_file_inspection_id(text) set search_path = '';
alter function public.lease_document_lease_id(text) set search_path = '';
alter function public.media_object_row_id(text) set search_path = '';
alter function public.normalize_permission_dependencies() set search_path = '';
alter function public.sorted_uuid_array(uuid[]) set search_path = '';
alter function public.staff_property_assignment_count(uuid,boolean,uuid[]) set search_path = '';
alter function public.tenant_document_lease_id(text) set search_path = '';
alter function public.tenant_document_tenant_id(text) set search_path = '';
alter function public.touch_updated_at() set search_path = '';
alter function public.uuid_array_from_jsonb(jsonb) set search_path = '';

-- Match only checked-in app signatures. New overloads, extensions and unrelated
-- routines are never selected by schema-wide wildcards. A missing signature
-- stops the migration so drift can be reviewed before granting access.
do $permissions$
declare
  -- Public website, pre-login checks, listing object reads and PostgREST hook.
  shared constant text[] := array[
    'can_read_listing_photo(text)',
    'get_public_unit_listings(uuid,text,numeric,numeric,numeric,text)',
    'mushavo_guard_data_request()',
    'signup_market_enabled(uuid)',
    'signup_markets(uuid)',
    'submit_account_request(text,text,text,text,text)',
    'submit_cancellation_request(uuid,text,text,text,text,text)',
    'submit_listing_lead(uuid,text,text,text,text,timestamptz)',
    'validate_invite_token(text)',
    'validate_landlord_code(text)'
  ];
  -- Browser RPCs. Actor, account status, relationship and permission checks
  -- remain mandatory inside the existing functions and request hook.
  signed_in constant text[] := array[
    'accept_payment_submission(uuid)',
    'accept_profile_invitation(text,text,text,text)',
    'add_listing_lead_followup(uuid,timestamptz,text,uuid)',
    'admin_note_assignees()',
    'admin_platform_cash_report()',
    'approve_management_landlord_request_with_permissions(uuid,jsonb)',
    'approve_staff_landlord_request_with_permissions(uuid,jsonb)',
    'archive_management_company(uuid)',
    'attach_maintenance_photo(uuid,text,text,integer)',
    'attach_payment_proof(uuid,text,text,integer)',
    'attach_payment_record_proof(uuid,text,text,integer)',
    'billing_accept_quote(uuid)',
    'billing_activate_due_access()',
    'billing_activate_due_entitlements(uuid)',
    'billing_admin_overview(uuid)',
    'billing_complete_setup(uuid,integer)',
    'billing_decline_quote(uuid,text)',
    'billing_issue_invoice(uuid,uuid)',
    'billing_issue_quote(uuid,text,text,numeric,jsonb,text,uuid,jsonb)',
    'billing_log_cancellation_notice(uuid,text,timestamptz,text,uuid)',
    'billing_my_overview()',
    'billing_record_duplicate(uuid,text,uuid)',
    'billing_record_payment(uuid,text,uuid,timestamptz)',
    'billing_record_refund(uuid,text,timestamptz)',
    'billing_verify_cancellation(uuid,uuid,text)',
    'clear_completed_tenant_signup_id()',
    'convert_listing_lead(uuid)',
    'create_inspection_revision(uuid)',
    'create_tenant_invite(uuid,text,text,text,text)',
    'create_tenant_reference_request(uuid,text,text,text)',
    'current_tenant_landlord()',
    'delete_landlord_account(uuid,uuid)',
    'delete_staff_account(uuid)',
    'delete_tenant_account(uuid)',
    'drop_tenant_landlord(uuid)',
    'get_active_rent_periods(uuid)',
    'get_current_profile()',
    'get_ended_lease_rent()',
    'get_listing_leads(text)',
    'get_manageable_listing_units()',
    'get_my_property_inspections()',
    'get_payment_form_rent_periods(uuid)',
    'link_current_tenant_account()',
    'lock_property_inspection(uuid)',
    'maintenance_assignable_staff(uuid)',
    'maintenance_assignable_units()',
    'my_account_access_state()',
    'permanently_delete_landlord_account(uuid,uuid)',
    'permanently_delete_management_company(uuid,uuid)',
    'permanently_delete_management_staff_account(uuid)',
    'permanently_delete_staff_account(uuid)',
    'permanently_delete_tenant_account(uuid)',
    'record_audit_event(text,text,uuid,uuid,uuid,jsonb)',
    'regenerate_landlord_code()',
    'register_free_landlord(text,text,uuid)',
    'register_inspection_version_file(uuid,text,text,text,text,text,bigint,timestamptz)',
    'register_staff_with_landlord_code(text,text,text)',
    'register_tenant_account(text,text,text,uuid)',
    'reject_management_landlord_request(uuid)',
    'reject_payment_submission(uuid,text)',
    'reject_staff_landlord_request(uuid)',
    'request_management_landlord_access(text)',
    'request_management_landlord_access_by_email(text)',
    'request_staff_landlord_access(text)',
    'request_staff_landlord_access_by_email(text)',
    'respond_tenant_link_request(uuid,boolean)',
    'respond_tenant_reference_request(uuid,boolean)',
    'run_automation_checks()',
    'save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz)',
    'schedule_listing_viewing(uuid,timestamptz,text)',
    'search_landlord_by_email(text)',
    'search_tenant_by_email(text,uuid)',
    'set_listing_lead_status(uuid,text,text)',
    'set_tenant_relationship_archived(uuid,boolean)',
    'sign_inspection_version(uuid,text,timestamptz)',
    'switch_staff_landlord(uuid)',
    'tenant_landlord_relationships()',
    'tenant_unit_contacts(uuid)',
    'toggle_listing_lead_saved(uuid,boolean)',
    'unarchive_landlord_account(uuid)',
    'unarchive_management_company(uuid)',
    'unarchive_staff_account(uuid)',
    'unassign_management_landlord_permission(uuid)',
    'unit_assigned_staff(uuid)',
    'upsert_unit_listing(uuid,text,text,text,text,text,date,boolean,boolean,text[],text[])',
    -- Computed lease columns, invite defaults and the signed-in push API.
    'delete_push_subscription(text)',
    'generate_invite_token(integer)',
    'pending_deposit_total(public.leases)',
    'upsert_push_subscription(text,text,text,text,text,text,text)',
    'verified_deposit_total(public.leases)',
    -- Direct dependencies of authenticated table and Storage policies.
    'admin_staff_can_access_landlord(uuid)',
    'admin_staff_can_access_unit(uuid)',
    'can_access_enquiry(uuid,text)',
    'can_access_inspection(uuid)',
    'can_manage_inspection(uuid)',
    'can_manage_inspection_file(text)',
    'can_manage_lease_document(text)',
    'can_manage_listing_photo(text)',
    'can_manage_maintenance_photo(text)',
    'can_manage_payment_proof(text)',
    'can_manage_tenant_document(text)',
    'can_read_inspection_file(text)',
    'can_read_lease_document(text)',
    'can_read_maintenance_photo(text)',
    'can_read_payment_proof(text)',
    'can_read_tenant_document(text)',
    'crm_can_access_lead(uuid,text)',
    'crm_can_access_property(uuid,text)',
    'current_landlord_id()',
    'current_management_company_id()',
    'current_profile_role()',
    'current_user_can_access_lease_finance(uuid)',
    'current_user_can_manage_lease_finance(uuid)',
    'is_admin_or_admin_staff()',
    'is_admin_staff_for_country(uuid)',
    'is_landlord()',
    'is_management_leader_for_company(uuid)',
    'is_management_staff_for_company(uuid)',
    'is_super_admin()',
    'is_super_admin_profile(uuid)',
    'landlord_can_add_property(uuid)',
    'landlord_can_invite_personal_staff(uuid)',
    'management_can_access_lease(uuid)',
    'management_can_access_property(uuid)',
    'management_can_access_tenant(uuid)',
    'management_can_access_unit(uuid)',
    'management_permission_flag(text,uuid)',
    'staff_can_access_lease(uuid)',
    'staff_can_access_property(uuid)',
    'staff_can_access_tenant(uuid)',
    'staff_can_access_unit(uuid)',
    'staff_permission_flag(text)',
    'tenant_can_access_property(uuid)'
  ];
  -- No browser entry point. Includes nested definer calls, superseded APIs,
  -- provisioning and service jobs. Existing explicit service grants are kept.
  internal_only constant text[] := array[
    'accept_tenant_invite(uuid)',
    'accept_tenant_invite(uuid,text,text,text)',
    'admin_staff_can_access_lease(uuid)',
    'admin_staff_can_access_property(uuid)',
    'admin_staff_can_access_tenant(uuid)',
    'allocate_payment_to_charge(uuid,uuid,numeric)',
    'approve_management_landlord_request(uuid)',
    'approve_staff_landlord_request(uuid)',
    'automation_preference_enabled(uuid,text)',
    'automation_template_message(text,text)',
    'can_create_inspection_for_unit(uuid)',
    'check_lease_expiries()',
    'complete_listing_followup(uuid)',
    'create_automation_notification(text,uuid,uuid,public.notification_type,text,uuid,text,uuid,text)',
    'create_super_admin(text,text)',
    'current_admin_staff_country_id()',
    'current_user_can_assign_maintenance_unit(uuid)',
    'drop_partner_landlord(text,uuid)',
    'ensure_deposit_charge_for_lease(uuid)',
    'ensure_rent_charges_for_lease(uuid,date)',
    'external_assignment_scopes_overlap(boolean,uuid[],boolean,uuid[])',
    'generate_six_digit_code()',
    'inspection_file_inspection_id(text)',
    'invite_landlord_from_ipm(text)',
    'invite_landlord_from_management(text)',
    'landlord_can_accept_partner_connection(uuid)',
    'landlord_can_add_unit(uuid)',
    'lease_document_lease_id(text)',
    'maintenance_assignee_allowed(uuid,uuid,uuid)',
    'management_permission_flag(text)',
    'management_staff_permission_insert_allowed(uuid,uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)',
    'media_object_row_id(text)',
    'profile_insert_allowed(text,public.user_role,uuid)',
    'property_unit_permission_allowed(text)',
    'property_unit_permission_allowed(text,uuid)',
    'recalculate_charge_paid(uuid)',
    'register_inspection_file(uuid,text,text,text,text,text,bigint)',
    'save_property_inspection(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text)',
    'search_tenant_by_email(text)',
    'signup_identity_exists(text,text)',
    'sorted_uuid_array(uuid[])',
    'staff_permission_insert_allowed(uuid,boolean,uuid[],boolean,boolean,boolean,boolean,boolean)',
    'staff_property_assignment_count(uuid,boolean,uuid[])',
    'tenant_document_lease_id(text)',
    'tenant_document_tenant_id(text)',
    'tenant_link_allowed(uuid,uuid,text)',
    'tenant_sign_inspection(uuid,text)',
    'tenant_signup_identity_exists(text,text,text)',
    'update_partner_landlord_contract(text,uuid,date,date)',
    'uuid_array_from_jsonb(jsonb)',
    -- PostgreSQL invokes attached triggers independently of caller EXECUTE.
    'assign_enquiry_country_id()',
    'assign_landlord_code()',
    'audit_finance_change()',
    'audit_table_change()',
    'enforce_active_tenant_relationship_unique()',
    'enforce_ipm_property_assignment_limit()',
    'enforce_lease_update_permissions()',
    'enforce_maintenance_assignment_scope()',
    'enforce_platform_payment_currency()',
    'enforce_property_update_permissions()',
    'enforce_tenant_update_permissions()',
    'enforce_unit_subscription_limit()',
    'enforce_unit_update_permissions()',
    'generate_receipt_number()',
    'guard_inspection_evidence_changes()',
    'guard_listing_lead_conversion()',
    'handle_admin_staff_country_assignments()',
    'handle_landlord_subscription_link()',
    'handle_management_company_link()',
    'handle_unit_status_from_lease()',
    'normalize_permission_dependencies()',
    'notify_maintenance_created()',
    'notify_maintenance_status_updated()',
    'notify_management_landlord_request_pending()',
    'notify_payment_recorded()',
    'notify_payment_submission_created()',
    'notify_payment_submission_reviewed()',
    'notify_staff_landlord_request_pending()',
    'prevent_external_assignment_overlap()',
    'prevent_locked_inspection_changes()',
    'prevent_management_staff_permission_overreach()',
    'record_maintenance_request_activity()',
    'sync_maintenance_quote_workflow()',
    'sync_payment_finance_entries()',
    'touch_updated_at()'
  ];
  signature text;
begin
  foreach signature in array shared || signed_in || internal_only loop
    -- Signatures are fixed constants above, with app-specific types qualified.
    execute format('revoke execute on function public.%s from public, anon, authenticated', signature);
    if signature = any(shared) then
      execute format('grant execute on function public.%s to anon, authenticated', signature);
    elsif signature = any(signed_in) then
      execute format('grant execute on function public.%s to authenticated', signature);
    end if;
  end loop;
end;
$permissions$;

notify pgrst, 'reload schema';
commit;

-- Phase 1 access security: 20261212120000_phase_one_sessions.sql
begin;

-- Check the provider schema and read privilege before replacing any policy
-- dependency. Do not read account records or modify the managed Auth schema.
do $$
begin
  perform s.id, s.user_id, s.created_at, s.updated_at, s.refreshed_at, s.not_after, s.user_agent
    from auth.sessions s limit 0;
end;
$$;

-- Auth owns session creation and revocation. This app only reads provider session
-- metadata. Never store a password, token, user agent or IP address here.
create table if not exists mushavo_private.admin_session_activity (
  session_id uuid primary key,
  last_active_at timestamptz not null
);
alter table mushavo_private.admin_session_activity enable row level security;
revoke all on mushavo_private.admin_session_activity from public, anon, authenticated, service_role;

-- A refreshed JWT alone cannot extend the administrator's activity window.
-- Missing, mismatched, expired and signed-out sessions all fail closed.
create or replace function mushavo_private.current_session_id()
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare
  claimed text := auth.jwt()->>'session_id';
  result uuid;
begin
  if claimed is null or claimed !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return null;
  end if;
  select s.id into result
    from auth.sessions s
    left join public.profiles p on p.id = s.user_id
    left join mushavo_private.admin_session_activity a on a.session_id = s.id
   where s.id = claimed::uuid and s.user_id = auth.uid()
     and (s.not_after is null or s.not_after > statement_timestamp())
     and (p.role is null or p.role not in ('super_admin','admin_staff')
       or coalesce(a.last_active_at, s.created_at) > statement_timestamp() - interval '15 minutes');
  return result;
end;
$$;
revoke all on function mushavo_private.current_session_id() from public, anon, authenticated, service_role;

-- Use the provider's signed password event, not token issuance, token refresh,
-- user-editable profile metadata or a caller-supplied timestamp.
create or replace function public.has_recent_sign_in()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  methods jsonb := auth.jwt()->'amr';
  current_epoch numeric := extract(epoch from statement_timestamp());
begin
  if mushavo_private.current_session_id() is null or jsonb_typeof(methods) is distinct from 'array' then
    return false;
  end if;
  return exists (
    select from jsonb_array_elements(methods) as m
    where m->>'method' = 'password'
      and case when jsonb_typeof(m->'timestamp') = 'number'
        then (m->>'timestamp')::numeric between current_epoch - 600 and current_epoch + 5
        else false end
  );
end;
$$;

create or replace function public.record_admin_activity()
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare
  current_id uuid := mushavo_private.current_session_id();
begin
  if current_id is null then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;
  if not exists(select from public.profiles where id = auth.uid() and role in ('super_admin','admin_staff')) then
    raise insufficient_privilege using message = 'Administrator sign-in required.';
  end if;
  insert into mushavo_private.admin_session_activity as a(session_id,last_active_at)
    values(current_id,statement_timestamp())
    on conflict(session_id) do update set last_active_at = greatest(a.last_active_at,excluded.last_active_at);
  -- Discard old timestamps without attaching triggers or keys to Auth tables.
  delete from mushavo_private.admin_session_activity
    where last_active_at <= statement_timestamp() - interval '15 minutes';
  return true;
end;
$$;

-- Only return coarse labels. Last activity is an estimate from the provider
-- refresh, session update or an administrator interaction.
create or replace function public.my_active_sessions()
returns table(is_current boolean, device_label text, last_active_at timestamptz, created_at timestamptz)
language plpgsql stable security definer set search_path = '' set timezone = 'UTC' as $$
declare
  current_id uuid := mushavo_private.current_session_id();
  is_admin boolean;
begin
  if current_id is null then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;
  select exists(select from public.profiles where id = auth.uid() and role in ('super_admin','admin_staff')) into is_admin;
  return query
    select s.id = current_id,
      case when s.user_agent ~* '(Edg|EdgA|EdgiOS|Edge)/' then 'Edge'
           when s.user_agent ~* '(Firefox|FxiOS)/' then 'Firefox'
           when s.user_agent ~* '(Chrome|CriOS)/' then 'Chrome'
           when s.user_agent ~* 'Safari/' then 'Safari'
           else 'Browser' end ||
      case when s.user_agent ~* '(iPhone|iPad|iPod)' then ' on iOS'
           when s.user_agent ~* 'Android' then ' on Android'
           when s.user_agent ~* 'Windows' then ' on Windows'
           when s.user_agent ~* 'Macintosh' then ' on macOS'
           when s.user_agent ~* 'Linux' then ' on Linux'
           else '' end,
      greatest(s.created_at,s.updated_at,s.refreshed_at::timestamptz,a.last_active_at),s.created_at
    from auth.sessions s
    left join mushavo_private.admin_session_activity a on a.session_id = s.id
    where s.user_id = auth.uid()
      and (s.not_after is null or s.not_after > statement_timestamp())
      and (not is_admin or coalesce(a.last_active_at,s.created_at) > statement_timestamp() - interval '15 minutes')
    order by 1 desc, 3 desc nulls last;
end;
$$;

revoke all on function public.my_active_sessions(), public.record_admin_activity(), public.has_recent_sign_in()
  from public, anon, authenticated, service_role;
grant execute on function public.my_active_sessions(), public.record_admin_activity(), public.has_recent_sign_in()
  to authenticated;

-- Retain the established entitlement checks and the existing function binding
-- used by restrictive row and Storage policies, including outside the Data API.
create or replace function public.my_account_access_state()
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  actor public.profiles;
  owner_profile public.profiles;
  plan public.landlord_subscriptions;
  company public.management_companies;
  parent_id uuid;
  parent_ids uuid[];
  today_utc date := (now() at time zone 'UTC')::date;
begin
  if mushavo_private.current_session_id() is null then return 'session_expired'; end if;
  select * into actor from public.profiles where id = auth.uid();
  if not found then return 'onboarding'; end if;
  if actor.archived_at is not null then return 'archived'; end if;
  if actor.access_suspended_at is not null or actor.staff_subscription_status = 'suspended' then return 'suspended'; end if;

  if actor.role = 'staff' and actor.staff_type = 'freelancer' then
    if actor.staff_subscription_expires_at < today_utc then return 'expired'; end if;
  elsif actor.role in ('landlord', 'staff') then
    if actor.role = 'landlord' then
      parent_id := actor.id;
    else
      -- Legacy personal staff can have a single approved parent before the profile pointer is populated.
      select array_agg(sp.landlord_id) into parent_ids from public.staff_permissions sp
      where sp.staff_profile_id = actor.id and sp.status = 'approved'
        and (actor.landlord_id is null or sp.landlord_id = actor.landlord_id);
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      parent_id := parent_ids[1];
      select * into owner_profile from public.profiles where id = parent_id and role = 'landlord';
      if not found or owner_profile.archived_at is not null or owner_profile.access_suspended_at is not null
         or owner_profile.staff_subscription_status = 'suspended' then return 'suspended'; end if;
    end if;
    select * into plan from public.landlord_subscriptions where landlord_id = parent_id
      order by coalesce(updated_at, created_at, expires_at) desc, created_at desc, id desc limit 1;
    if not found then return 'pending'; end if;
    if plan.access_suspended_at is not null or plan.status = 'suspended' then return 'suspended'; end if;
    if not (plan.status = 'active' and plan.subscription_plan = 'free')
       and (plan.expires_at at time zone 'UTC')::date < today_utc then return 'expired'; end if;
  elsif actor.role in ('management_leader', 'management_staff') then
    if actor.role = 'management_leader' then
      select * into company from public.management_companies where leader_profile_id = actor.id;
    else
      select array_agg(msp.management_company_id) into parent_ids from public.management_staff_permissions msp
        where msp.staff_profile_id = actor.id and msp.status = 'approved';
      if coalesce(cardinality(parent_ids), 0) <> 1 then return 'pending'; end if;
      select * into company from public.management_companies where id = parent_ids[1];
    end if;
    if company.id is null then return 'pending'; end if;
    if company.archived_at is not null or company.access_suspended_at is not null or company.subscription_status = 'suspended'
       then return 'suspended'; end if;
    if actor.role = 'management_staff' and exists (select from public.profiles where id = company.leader_profile_id
       and (archived_at is not null or access_suspended_at is not null or staff_subscription_status = 'suspended')) then return 'suspended'; end if;
    if company.subscription_expires_at < today_utc then return 'expired'; end if;
  end if;
  return 'active';
end;
$$;
revoke all on function public.my_account_access_state() from public, anon, authenticated;
grant execute on function public.my_account_access_state() to authenticated;

-- Preserve existing account exceptions, but only after validating the session.
-- The Data API must run this hook before EVERY request, including definer RPCs.
-- Keep the existing deployment hook composition described in docs/ACCOUNT_ACCESS.md.
create or replace function public.mushavo_guard_data_request()
returns void language plpgsql stable security invoker set search_path = '' as $$
declare
  request_path text := rtrim(current_setting('request.path', true), '/');
  request_method text := current_setting('request.method', true);
  state text;
begin
  if current_user <> 'authenticated' and current_setting('role', true) is distinct from 'authenticated' then return; end if;
  if request_path = '/rpc/my_account_access_state' then return; end if;
  state := public.my_account_access_state();
  if state = 'session_expired' then
    raise sqlstate 'PT401' using message = 'Session expired. Please sign in again.';
  end if;

  if request_path in (
    '/rpc/billing_accept_quote','/rpc/billing_issue_quote','/rpc/billing_issue_invoice',
    '/rpc/billing_record_payment','/rpc/billing_record_duplicate','/rpc/billing_complete_setup',
    '/rpc/billing_verify_cancellation','/rpc/billing_log_cancellation_notice','/rpc/billing_record_refund',
    '/rpc/archive_management_company','/rpc/unarchive_management_company','/rpc/delete_landlord_account',
    '/rpc/unarchive_landlord_account','/rpc/unarchive_staff_account','/rpc/delete_staff_account',
    '/rpc/delete_tenant_account','/rpc/set_tenant_relationship_archived',
    '/rpc/permanently_delete_landlord_account','/rpc/permanently_delete_management_staff_account',
    '/rpc/permanently_delete_staff_account','/rpc/permanently_delete_tenant_account',
    '/rpc/permanently_delete_management_company',
    '/rpc/approve_staff_landlord_request','/rpc/approve_staff_landlord_request_with_permissions',
    '/rpc/approve_management_landlord_request','/rpc/approve_management_landlord_request_with_permissions',
    '/rpc/unassign_management_landlord_permission'
  ) or (request_method in ('POST','PATCH','PUT','DELETE') and (
    request_path in ('/profiles','/admin_staff_country_assignments','/platform_payments',
      '/landlord_subscriptions','/pricing_plans','/countries','/management_companies',
      '/management_landlord_permissions','/management_staff_permissions','/staff_permissions')
    or (request_path = '/invite_tokens' and public.current_profile_role() in ('super_admin','admin_staff'))
  )) then
    if not public.has_recent_sign_in() then
      raise sqlstate 'PT403' using message = 'Please sign in with your password again to continue.';
    end if;
  end if;

  if state = 'active' or request_path in (
    '/rpc/my_active_sessions','/rpc/has_recent_sign_in','/rpc/submit_account_request',
    '/rpc/submit_cancellation_request','/rpc/delete_push_subscription','/rpc/billing_activate_due_access',
    '/rpc/billing_my_overview','/rpc/billing_accept_quote','/rpc/billing_decline_quote'
  ) then return; end if;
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
revoke all on function public.mushavo_guard_data_request() from public, anon, authenticated;
grant execute on function public.mushavo_guard_data_request() to anon, authenticated, service_role;
notify pgrst, 'reload schema';
commit;

-- Phase 2 customer data protection: 20261212120738_phase_two_tenant_privacy.sql
begin;

-- Phase 2. Retire structured national ID collection in every market. No public
-- lookup, matching index or disclosure function. Existing values are held apart
-- pending the owner's retention decision, including those of archived accounts.
create table if not exists mushavo_private.legacy_identity_data (
  source_table text not null,
  source_id uuid not null,
  auth_user_id uuid references auth.users(id) on delete no action,
  payload jsonb not null,
  quarantined_at timestamptz not null default transaction_timestamp(),
  check ((source_table in ('auth.users','auth.identities')) = (auth_user_id is not null)),
  primary key (source_table, source_id)
);
alter table mushavo_private.legacy_identity_data enable row level security;
revoke all on mushavo_private.legacy_identity_data from public, anon, authenticated, service_role;
create index if not exists legacy_identity_data_account_idx
  on mushavo_private.legacy_identity_data(auth_user_id) where auth_user_id is not null;

-- Run in a maintenance window with signups and writes paused. Never stream
-- old row images containing ID values or publish the private holding table.
do $$
begin
  if exists (
    select from pg_catalog.pg_publication_tables p
    join pg_catalog.pg_namespace n on n.nspname = p.schemaname
    join pg_catalog.pg_class c on c.relnamespace = n.oid and c.relname = p.tablename
    where p.pubname = 'supabase_realtime' and (
      c.oid = 'mushavo_private.legacy_identity_data'::regclass
      or (c.relreplident = 'f' and c.oid in (
        'public.tenants'::regclass, 'public.tenant_applications'::regclass,
        'public.invite_tokens'::regclass, 'public.audit_logs'::regclass,
        'auth.users'::regclass, 'auth.identities'::regclass
      ))
    )
  ) then
    raise exception 'Review Realtime membership and replica identity before moving private values.';
  end if;
end;
$$;

-- Exclusive writes during the copy prevent a later edit replacing the captured
-- value. If a source key was already quarantined and reappears, abort the whole
-- transaction for review instead of losing either copy.
lock table public.tenants, public.tenant_applications, public.invite_tokens, public.audit_logs
  in share row exclusive mode;

insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.tenants', id, jsonb_build_object('id_number', id_number)
from public.tenants where nullif(btrim(id_number), '') is not null;

-- Use the registration workflow's transaction-local write context. Keep the
-- audit trigger enabled. It records names of changed fields, never their values.
do $$
declare
  prior text := current_setting('request.mushavo_tenant_self_write', true);
begin
  perform set_config('request.mushavo_tenant_self_write', 'true', true);
  update public.tenants set id_number = null where id_number is not null;
  perform set_config('request.mushavo_tenant_self_write', coalesce(prior,''), true);
end;
$$;

insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.tenant_applications', id, jsonb_build_object('applicant_id_number', applicant_id_number)
from public.tenant_applications where nullif(btrim(applicant_id_number), '') is not null;
update public.tenant_applications set applicant_id_number = null where applicant_id_number is not null;

-- Old invitation code wrote an empty string for a missing ID. Do not put
-- ordinary invitations on hold when there is no actual value to protect.
insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
select 'public.invite_tokens', id, jsonb_build_object('id_number', metadata->'id_number')
from public.invite_tokens where nullif(btrim(metadata->>'id_number'), '') is not null;
update public.invite_tokens set metadata = metadata - 'id_number' where metadata ? 'id_number';

-- Keep the event, actor, timestamp and unrelated history intact. Earlier
-- versions saved whole tenant rows under old/new, before field-name auditing.
with snapshots as (
  select id, jsonb_strip_nulls(jsonb_build_object(
    'id_number', details->'id_number',
    'applicant_id_number', details->'applicant_id_number',
    'old', nullif(jsonb_strip_nulls(jsonb_build_object(
      'id_number', details#>'{old,id_number}', 'applicant_id_number', details#>'{old,applicant_id_number}'
    )), '{}'::jsonb),
    'new', nullif(jsonb_strip_nulls(jsonb_build_object(
      'id_number', details#>'{new,id_number}', 'applicant_id_number', details#>'{new,applicant_id_number}'
    )), '{}'::jsonb)
  )) as payload
  from public.audit_logs
  where details ?| array['id_number','applicant_id_number']
     or (details->'old') ?| array['id_number','applicant_id_number']
     or (details->'new') ?| array['id_number','applicant_id_number']
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, payload)
  select 'public.audit_logs', id, payload from snapshots where payload <> '{}'::jsonb
  returning source_id
)
update public.audit_logs a set details = details - 'id_number' - 'applicant_id_number'
  #- '{old,id_number}' #- '{new,id_number}' #- '{old,applicant_id_number}' #- '{new,applicant_id_number}'
from archived where a.id = archived.source_id;

-- Only the app's tenant_direct marker and that account's email identity.
-- No new triggers, schema changes or writes to unrelated login providers.
with originals as (
  select id, raw_user_meta_data->'id_number' as number
  from auth.users
  where raw_user_meta_data->>'mushavo_signup' = 'tenant_direct'
    and nullif(btrim(raw_user_meta_data->>'id_number'), '') is not null
  for update
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, auth_user_id, payload)
  select 'auth.users', id, id, jsonb_build_object('id_number', number) from originals
  returning source_id
)
update auth.users u set raw_user_meta_data = raw_user_meta_data - 'id_number'
from archived where u.id = archived.source_id;

with originals as (
  select i.id, i.user_id, i.identity_data->'id_number' as number
  from auth.identities i join auth.users u on u.id = i.user_id
  where u.raw_user_meta_data->>'mushavo_signup' = 'tenant_direct'
    and i.provider = 'email' and nullif(btrim(i.identity_data->>'id_number'), '') is not null
  for update of i
), archived as (
  insert into mushavo_private.legacy_identity_data(source_table, source_id, auth_user_id, payload)
  select 'auth.identities', id, user_id, jsonb_build_object('id_number', number) from originals
  returning source_id
)
update auth.identities i set identity_data = identity_data - 'id_number'
from archived where i.id = archived.source_id;

-- Leave only NULL placeholders so older clients and historical migrations can
-- still address the same columns. Block direct writes even by table owners.
alter table public.tenants drop constraint if exists tenants_no_id_number,
  add constraint tenants_no_id_number check (id_number is null);
alter table public.tenant_applications drop constraint if exists tenant_applications_no_id_number,
  add constraint tenant_applications_no_id_number check (applicant_id_number is null);
alter table public.invite_tokens drop constraint if exists invite_tokens_no_id_number,
  add constraint invite_tokens_no_id_number check (not (metadata ? 'id_number'));

-- A permanent deletion or primary key change must not orphan a retained
-- value. Soft archive, restore, invitation acceptance and ordinary edits are
-- unchanged. Once the privacy owner disposes of an entry, the hold ends.
-- Auth copies use the account FK above, even after unlinking a provider.
create or replace function mushavo_private.guard_retained_identity_source()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and new.id is not distinct from old.id then return new; end if;
  if exists (
    select from mushavo_private.legacy_identity_data
    where source_table = tg_table_schema || '.' || tg_table_name and source_id = old.id
  ) then
    raise exception 'Retained records need a privacy review before permanent removal.'
      using errcode = '23503';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_retained_identity_source()
  from public, anon, authenticated, service_role;
do $$
declare
  source text;
begin
  foreach source in array array['tenants','tenant_applications','invite_tokens','audit_logs'] loop
    execute format('drop trigger if exists guard_retained_identity_source on public.%I', source);
    execute format('create trigger guard_retained_identity_source before delete or update of id on public.%I
      for each row execute function mushavo_private.guard_retained_identity_source()', source);
  end loop;
end;
$$;

-- A stale client might still send signup metadata to Auth. Once the actor
-- has completed a verified tenant registration, remove only this obsolete
-- app key from their own metadata and email identity. No new ID is retained.
create or replace function public.clear_completed_tenant_signup_id()
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
begin
  if actor is null or not exists (
    select 1 from auth.users u join public.profiles p on p.id = u.id
    where u.id = actor and u.email_confirmed_at is not null
      and u.raw_user_meta_data ->> 'mushavo_signup' = 'tenant_direct'
      and p.role = 'tenant' and p.archived_at is null and p.access_suspended_at is null
      and exists (select from public.tenants t where t.profile_id = actor and t.archived_at is null)
    for update of u
  ) then
    return;
  end if;
  update auth.users set raw_user_meta_data = raw_user_meta_data - 'id_number'
    where id = actor and raw_user_meta_data ? 'id_number';
  update auth.identities set identity_data = identity_data - 'id_number'
    where user_id = actor and provider = 'email' and identity_data ? 'id_number';
end;
$$;

-- Preserve the contract of older clients and internal callers, ignoring the
-- obsolete argument. Only email and phone comparisons remain.
create or replace function public.tenant_signup_identity_exists(
  p_email text default '',
  p_phone text default '',
  p_id_number text default ''
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if normalized_email <> '' and exists (
    select 1
    from auth.users u
    where lower(coalesce(u.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if normalized_email <> '' and exists (
    select 1
    from public.profiles p
    where lower(coalesce(p.email, '')) = normalized_email
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from auth.users u
    where regexp_replace(coalesce(u.raw_user_meta_data ->> 'phone', ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.profiles p
    where regexp_replace(coalesce(p.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  if length(normalized_phone) >= 6 and exists (
    select 1
    from public.tenants t
    where t.profile_id is not null
      and regexp_replace(coalesce(t.phone, ''), '\D', '', 'g') = normalized_phone
  ) then
    return true;
  end if;

  return false;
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
set search_path = ''
as $$
declare
  user_id uuid := auth.uid();
  user_email text;
  normalized_email text;
  normalized_name text := trim(coalesce(p_full_name, ''));
  normalized_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  raw_phone text := trim(coalesce(p_phone, ''));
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

  if normalized_name = '' or normalized_email = '' or length(normalized_phone) < 6 or p_country_id is null then
    raise exception 'Name, country, email and phone number are required.';
  end if;

  -- Serialize disabling this market with accepting a new direct registration.
  perform c.id from public.countries c
  where c.id = p_country_id and c.archived_at is null
    and (existing_profile.id is not null or c.market_enabled_at <= now())
  for share;
  if not found then
    raise exception 'Self-service signup is unavailable in this country.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-email:' || normalized_email, 0));
  perform pg_advisory_xact_lock(hashtextextended('mushavo-signup-phone:' || normalized_phone, 0));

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
    country_id,
    invite_accepted
  )
  values (
    null,
    user_id,
    normalized_name,
    raw_phone,
    normalized_email,
    p_country_id,
    true
  )
  returning id into tenant_id;

  perform public.clear_completed_tenant_signup_id();
  return tenant_id;
end;
$$;

create or replace function public.create_tenant_invite(
  p_landlord_id uuid,
  p_full_name text,
  p_phone text,
  p_email text,
  p_id_number text
)
returns table (
  tenant_id uuid,
  invite_token text,
  tenant_email text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_email text := lower(trim(coalesce(p_email, '')));
  normalized_name text := trim(coalesce(p_full_name, ''));
  new_token text := public.generate_invite_token(24);
  caller_role public.user_role;
  existing_tenant_profile_id uuid;
  landlord_name text;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to invite tenants.';
  end if;

  if p_landlord_id is null then
    raise exception 'Landlord is required before inviting a tenant.';
  end if;

  caller_role := public.current_profile_role();

  if caller_role is null or not (
    (caller_role = 'landlord' and p_landlord_id = auth.uid())
    or (
      caller_role = 'staff'
      and p_landlord_id = public.current_landlord_id()
      and (
        public.staff_permission_flag('can_add_tenants')
        or public.staff_permission_flag('can_create_leases')
        or public.staff_permission_flag('can_manage_leases')
      )
    )
    or (
      caller_role in ('management_leader', 'management_staff')
      and (
        public.management_permission_flag('can_add_tenants', p_landlord_id)
        or public.management_permission_flag('can_create_leases', p_landlord_id)
        or public.management_permission_flag('can_manage_leases', p_landlord_id)
      )
      and exists (
        select 1
        from public.management_landlord_permissions mlp
        where mlp.management_company_id = public.current_management_company_id()
          and mlp.landlord_id = p_landlord_id
          and mlp.status = 'approved'
          and (
            caller_role <> 'management_staff'
            or p_landlord_id = (select p.landlord_id from public.profiles p where p.id = auth.uid())
          )
      )
    )
  ) then
    raise exception 'You do not have permission to invite tenants for this landlord.';
  end if;

  if normalized_name = '' or normalized_email = '' then
    raise exception 'Tenant name and email are required.';
  end if;

  select p.id
  into existing_tenant_profile_id
  from public.profiles p
  where p.role = 'tenant'
    and p.archived_at is null
    and lower(p.email) = normalized_email
  limit 1;


  if exists (
    select 1
    from public.tenants t
    where t.landlord_id = p_landlord_id
      and lower(t.email) = normalized_email
      and t.archived_at is null
  ) then
    raise exception 'This tenant already has an active record with this landlord.';
  end if;

  insert into public.tenants (
    landlord_id,
    profile_id,
    full_name,
    phone,
    email,
    invite_token,
    invite_accepted
  )
  values (
    p_landlord_id,
    null,
    normalized_name,
    nullif(trim(coalesce(p_phone, '')), ''),
    normalized_email,
    case when existing_tenant_profile_id is null then new_token else null end,
    false
  )
  returning id into tenant_id;

  if existing_tenant_profile_id is null then
    insert into public.invite_tokens (
      token,
      email,
      role,
      landlord_id,
      metadata,
      expires_at
    )
    values (
      new_token,
      normalized_email,
      'tenant',
      p_landlord_id,
      jsonb_build_object(
        'tenant_id', tenant_id,
        'full_name', normalized_name,
        'phone', coalesce(p_phone, '')
      ),
      now() + interval '48 hours'
    );
  end if;

  if existing_tenant_profile_id is not null then
    select coalesce(nullif(trim(full_name), ''), email)
    into landlord_name
    from public.profiles
    where id = p_landlord_id;

    insert into public.notifications (profile_id, landlord_id, type, message, related_id, response_status)
    values (
      existing_tenant_profile_id,
      p_landlord_id,
      'tenant_link_request',
      coalesce(landlord_name, 'A landlord') || ' requested to link your tenant account to their property. Accept or reject this request from Notifications.',
      tenant_id,
      'pending'
    );
  end if;

  invite_token := case when existing_tenant_profile_id is null then new_token else null end;
  tenant_email := normalized_email;
  return next;
end;
$$;

create or replace function public.accept_tenant_invite(
  p_invite_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_id_number text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  token_record public.invite_tokens%rowtype;
  profile_record public.profiles%rowtype;
  metadata_tenant_id uuid;
  linked_tenant_id uuid;
  normalized_name text := nullif(trim(coalesce(p_full_name, '')), '');
  normalized_phone text := nullif(trim(coalesce(p_phone, '')), '');
begin
  select *
  into profile_record
  from public.profiles
  where id = auth.uid();

  if not found or profile_record.role <> 'tenant' then
    raise exception 'Tenant profile not found for this account.';
  end if;

  select *
  into token_record
  from public.invite_tokens
  where id = p_invite_id
  for update;

  if not found then
    raise exception 'Invite token not found.';
  end if;

  if token_record.role <> 'tenant'
    or token_record.used = true
    or token_record.expires_at <= now()
    or lower(token_record.email) <> lower(profile_record.email) then
    raise exception 'This tenant invite is invalid, expired, or already used.';
  end if;

  if token_record.metadata ? 'tenant_id' then
    metadata_tenant_id := nullif(token_record.metadata ->> 'tenant_id', '')::uuid;
  end if;

  perform set_config('request.mushavo_tenant_self_write', 'true', true);

  with tenant_to_link as (
    select t.id
    from public.tenants t
    where t.landlord_id = token_record.landlord_id
      and lower(t.email) = lower(token_record.email)
      and (t.profile_id is null or t.profile_id = profile_record.id)
      and (metadata_tenant_id is null or t.id = metadata_tenant_id)
      and t.archived_at is null
    order by case when t.id = metadata_tenant_id then 0 else 1 end, t.created_at desc
    limit 1
  )
  update public.tenants t
  set full_name = coalesce(normalized_name, t.full_name),
      phone = coalesce(normalized_phone, t.phone),
      profile_id = profile_record.id,
      invite_accepted = true,
      invite_token = token_record.token
  from tenant_to_link
  where t.id = tenant_to_link.id
  returning t.id into linked_tenant_id;

  if linked_tenant_id is null then
    insert into public.tenants (
      landlord_id,
      profile_id,
      full_name,
      phone,
      email,
      invite_token,
      invite_accepted
    )
    values (
      token_record.landlord_id,
      profile_record.id,
      coalesce(normalized_name, nullif(trim(profile_record.full_name), ''), token_record.metadata ->> 'full_name', token_record.email),
      coalesce(normalized_phone, nullif(trim(profile_record.phone), ''), nullif(trim(coalesce(token_record.metadata ->> 'phone', '')), '')),
      token_record.email,
      token_record.token,
      true
    )
    returning id into linked_tenant_id;
  end if;

  update public.profiles
  set full_name = coalesce(normalized_name, full_name),
      phone = coalesce(normalized_phone, phone),
      landlord_id = null,
      archived_at = null,
      archived_by = null
  where id = profile_record.id;

  update public.invite_tokens
  set used = true
  where id = token_record.id;

  return linked_tenant_id;
end;
$$;

create or replace function public.accept_profile_invitation(
  p_token text, p_full_name text, p_phone text default null, p_id_number text default null
) returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  account_email text;
  invite public.invite_tokens%rowtype;
  profile public.profiles%rowtype;
  is_ipm boolean;
  grant_table regclass;
  scope_column text;
  scope_id uuid;
  flag_columns text;
  flag_values text;
begin
  -- Lock the identity as well as the invitation so two invitations cannot create competing profiles.
  select lower(u.email) into account_email from auth.users u where u.id = actor for update;
  if account_email is null or nullif(trim(p_token), '') is null then
    raise exception 'Sign in with the email on this invitation.' using errcode = '42501';
  end if;
  select * into invite from public.invite_tokens
    where token = p_token and lower(email) = account_email for update;
  if not found then
    raise exception 'This invitation is unavailable for this account.' using errcode = '42501';
  end if;
  if invite.used and invite.accepted_by = actor then return; end if;
  if invite.used or invite.expires_at <= now() then
    raise exception 'This invitation is no longer active.' using errcode = '42501';
  end if;
  select * into profile from public.profiles where id = actor for update;
  if found and (invite.role <> 'tenant' or profile.role <> 'tenant'
      or profile.archived_at is not null or profile.access_suspended_at is not null) then
    raise exception 'This invitation cannot change an existing account.' using errcode = '42501';
  end if;
  if nullif(trim(p_full_name), '') is null then raise exception 'Enter your name.'; end if;
  if invite.role = 'tenant' and nullif(trim(p_phone), '') is null then
    raise exception 'A phone number is required for this tenant invitation.';
  end if;
  is_ipm := invite.role = 'staff' and invite.metadata ->> 'staff_type' = 'freelancer';
  if profile.id is null then
    -- Account/subscription triggers must select the very invitation verified here.
    perform set_config('request.mushavo_accepted_invite_id', invite.id::text, true);
    insert into public.profiles
      (id, email, full_name, phone, role, landlord_id, country_id, staff_type, staff_max_landlords,
       staff_max_properties_per_landlord, staff_subscription_status, staff_subscription_expires_at)
    values
      (actor, account_email, trim(p_full_name),
       case when invite.role = 'tenant' then nullif(trim(p_phone),'') else nullif(invite.metadata ->> 'phone','') end,
       invite.role, case when invite.role in ('staff','management_staff') then invite.landlord_id end,
       case when invite.role in ('landlord','management_leader','admin_staff') or is_ipm
         then coalesce(invite.country_id, nullif(invite.metadata ->> 'country_id','')::uuid) end,
       case when is_ipm then 'freelancer' else 'landlord' end,
       case when invite.role <> 'staff' then 2 else coalesce((invite.metadata ->> 'staff_max_landlords')::int, case when is_ipm then 2 else 1 end) end,
       case when invite.role <> 'staff' then 0 else coalesce((invite.metadata ->> 'staff_max_properties_per_landlord')::int, case when is_ipm then 5 else 0 end) end,
       case when invite.role = 'staff' then coalesce(invite.metadata ->> 'staff_subscription_status', case when is_ipm then 'free' else 'active' end) else 'free' end,
       case when invite.role = 'staff' then nullif(invite.metadata ->> 'staff_subscription_expires_at','')::date end);
  end if;

  if invite.role = 'tenant' then
    perform public.accept_tenant_invite(invite.id, p_full_name, p_phone, null);
  elsif invite.role = 'management_staff' or (invite.role = 'staff' and invite.landlord_id is not null) then
    if invite.role = 'management_staff' then
      grant_table := 'public.management_staff_permissions'::regclass;
      scope_column := 'management_company_id';
      scope_id := (invite.metadata ->> 'management_company_id')::uuid;
    else
      grant_table := 'public.staff_permissions'::regclass;
      scope_column := 'landlord_id';
      scope_id := invite.landlord_id;
    end if;
    -- Only existing boolean can_* columns may come from the invite. All omitted
    -- flags use the table defaults. Scope and the assignee are supplied separately.
    select string_agg(format(', %I', a.attname), '' order by a.attnum),
           string_agg(format(', ($5 ->> %L)::boolean', a.attname), '' order by a.attnum)
      into flag_columns, flag_values
      from pg_catalog.pg_attribute a where a.attrelid = grant_table and a.attnum > 0
        and not a.attisdropped and a.atttypid = 'boolean'::regtype
        and left(a.attname::text,4) = 'can_' and invite.metadata ? a.attname::text;
    execute format('insert into %s (%I, staff_profile_id, all_properties, property_ids, accepted_at%s)
                    values ($1, $2, $3, $4, now()%s)', grant_table, scope_column,
                    coalesce(flag_columns,''), coalesce(flag_values,''))
      using scope_id, actor, coalesce((invite.metadata ->> 'all_properties')::boolean, false),
            public.uuid_array_from_jsonb(invite.metadata -> 'property_ids'), invite.metadata;
  end if;
  update public.invite_tokens set used = true, accepted_by = actor where id = invite.id;
end;
$$;

-- ID-free RPCs for current clients. Use distinct required argument lists so
-- older migrations can still replay without removing function defaults.
create or replace function public.register_tenant_account(
  p_full_name text, p_phone text, p_country_id uuid
) returns uuid language sql security invoker set search_path = '' as $$
  select public.register_tenant_account(p_full_name, p_phone, null::text, p_country_id)
$$;
create or replace function public.create_tenant_invite(
  p_landlord_id uuid, p_full_name text, p_phone text, p_email text
) returns table(tenant_id uuid, invite_token text, tenant_email text)
language sql security invoker set search_path = '' as $$
  select * from public.create_tenant_invite(p_landlord_id, p_full_name, p_phone, p_email, null::text)
$$;

revoke all on function public.tenant_signup_identity_exists(text,text,text),
  public.accept_tenant_invite(uuid,text,text,text) from public, anon, authenticated;
revoke all on function public.register_tenant_account(text,text,uuid),
  public.register_tenant_account(text,text,text,uuid), public.create_tenant_invite(uuid,text,text,text),
  public.create_tenant_invite(uuid,text,text,text,text), public.accept_profile_invitation(text,text,text,text),
  public.clear_completed_tenant_signup_id() from public, anon;
grant execute on function public.register_tenant_account(text,text,uuid),
  public.register_tenant_account(text,text,text,uuid), public.create_tenant_invite(uuid,text,text,text),
  public.create_tenant_invite(uuid,text,text,text,text), public.accept_profile_invitation(text,text,text,text),
  public.clear_completed_tenant_signup_id() to authenticated;

-- Both new and already registered tenants can have a pending link. List only
-- the flag needed for the generic signup link, without requesting the token.
create or replace function public.has_signup_invitation(tenant public.tenants)
returns boolean language sql immutable security invoker set search_path = '' as $$
  select $1.archived_at is null and $1.profile_id is null and not $1.invite_accepted
    and nullif($1.invite_token, '') is not null
$$;
revoke all on function public.has_signup_invitation(public.tenants) from public, anon, service_role;
grant execute on function public.has_signup_invitation(public.tenants) to authenticated;

notify pgrst, 'reload schema';
commit;

-- Phase 2 customer data protection: 20261212120740_phase_two_private_downloads.sql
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

-- Phase 2 customer data protection: 20261212133615_phase_two_private_download_info.sql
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

-- Phase 2 customer data protection: 20261212134120_phase_two_download_gateway.sql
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

-- 20261213110000_atomic_occupancy.sql
begin;

-- Run these checks with full visibility, including rows hidden from the caller.
-- The existing lease trigger sets occupied when a lease starts and sets vacant
-- only when its final active lease ends. It also passes through the unit guard.
create or replace function mushavo_private.guard_unit_occupancy()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and new.status = 'occupied' then
    raise exception 'An occupied unit cannot be archived. End its tenancy separately.' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and new.status = 'vacant' and exists (
    select 1 from public.leases l where l.unit_id = new.id and l.status = 'active'
  ) then
    raise exception 'An active lease prevents this change. Refresh or ask the landlord to end the lease first.' using errcode = '23514';
  end if;
  -- Serialize additions, moves and restores with property archive. A lease
  -- cannot reopen an archived building, even on a previously inconsistent row.
  if new.archived_at is null and (tg_op = 'INSERT' or old.property_id is distinct from new.property_id
      or old.archived_at is not null or new.status = 'occupied') then
    perform 1 from public.properties p where p.id = new.property_id and p.archived_at is null for share;
    if not found then
      raise exception 'Choose an active property.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_unit_occupancy() from public, anon, authenticated, service_role;
drop trigger if exists units_guard_occupancy on public.units;
create trigger units_guard_occupancy before insert or update of status,archived_at,property_id on public.units
for each row execute function mushavo_private.guard_unit_occupancy();

create or replace function mushavo_private.guard_property_archive()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is not null and exists (
    select 1 from public.units u where u.property_id = old.id and (
      u.archived_at is null or u.status = 'occupied'
      or exists (select 1 from public.leases l where l.unit_id = u.id and l.status = 'active')
    )
  ) then
    raise exception 'Every unit must be vacant and archived. End active leases separately and check your unit archive permissions.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_property_archive() from public, anon, authenticated, service_role;
drop trigger if exists properties_guard_archive on public.properties;
create trigger properties_guard_archive before update of archived_at on public.properties
for each row execute function mushavo_private.guard_property_archive();

-- Keep the caller's RLS and action permissions. Reject a stale lease ID, a
-- missing row or a partial cascade. Any exception rolls back the whole action.
create or replace function public.change_unit_occupancy(p_action text, p_target_id uuid, p_expected_lease_id uuid default null)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  if p_action = 'archive_property' then
    perform 1 from public.properties where id = p_target_id and archived_at is null for update;
    if not found then
      raise exception 'Refresh the property list and check your archive permissions.' using errcode = '42501';
    end if;
    -- The property guard rejects any skipped, hidden or occupied unit, even
    -- when RLS made the preceding update appear successful.
    update public.units set archived_at = now(), archived_by = actor
      where property_id = p_target_id and archived_at is null and status = 'vacant';
    update public.properties set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null;
    if not found then
      raise exception 'The property could not be archived. Check your permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'archive_unit' then
    update public.units set archived_at = now(), archived_by = actor
      where id = p_target_id and archived_at is null and status = 'vacant';
    if not found then
      raise exception 'End any tenancy separately, then check your unit archive permissions.' using errcode = '42501';
    end if;
  elsif p_action = 'mark_vacant' then
    select p.landlord_id into owner_id from public.units u join public.properties p on p.id = u.property_id
      where u.id = p_target_id and u.archived_at is null and p.archived_at is null and u.status = 'occupied'
      for update of u;
    if not found or (case public.current_profile_role()
      when 'landlord' then owner_id = actor
      when 'staff' then public.staff_permission_flag('can_mark_units_vacant')
      when 'management_leader' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      when 'management_staff' then public.management_permission_flag('can_mark_units_vacant', owner_id)
      else false end) is not true then
      raise exception 'Refresh the unit and check your permission to mark it vacant.' using errcode = '42501';
    end if;
    if p_expected_lease_id is not null then
      update public.leases set status = 'terminated' where id = p_expected_lease_id
        and landlord_id = owner_id and unit_id = p_target_id and status = 'active';
      if not found then
        raise exception 'The lease changed or is unavailable. Refresh and review the tenancy first.' using errcode = '23514';
      end if;
    else
      -- The full-visibility guard refuses this if a hidden or new lease exists.
      update public.units set status = 'vacant' where id = p_target_id and status = 'occupied';
    end if;
    if not exists (select 1 from public.units where id = p_target_id and status = 'vacant' and archived_at is null) then
      raise exception 'The vacancy could not be verified. No changes were saved.' using errcode = '23514';
    end if;
  else
    raise exception 'Unknown occupancy action.' using errcode = '22023';
  end if;
  return p_target_id;
end;
$$;
revoke all on function public.change_unit_occupancy(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.change_unit_occupancy(text,uuid,uuid) to authenticated;

notify pgrst, 'reload schema';
commit;

-- 20261213120000_management_staff_invite_scope.sql
begin;

-- Check pending invitations at issue and on changes, without broadening
-- access to company grants or properties. Acceptance retains its own check.
create or replace function mushavo_private.check_management_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  grant_row public.management_landlord_permissions%rowtype;
  assign_all boolean := coalesce((new.metadata ->> 'all_properties')::boolean, false);
  selected_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  -- A company without a landlord can invite an unassigned employee.
  if new.landlord_id is null and not assign_all and selected_ids = '[]'::jsonb then
    return new;
  end if;

  select mlp.* into grant_row
    from public.management_landlord_permissions mlp
    where mlp.management_company_id = (new.metadata ->> 'management_company_id')::uuid
      and mlp.landlord_id = new.landlord_id and mlp.status = 'approved';

  if not found or (assign_all and not grant_row.all_properties) or exists (
    select 1 from jsonb_array_elements_text(selected_ids) as requested(id)
    where not exists (
      select 1 from public.properties pr
      where pr.id = requested.id::uuid and pr.landlord_id = new.landlord_id
        and pr.archived_at is null and (grant_row.all_properties or pr.id = any(grant_row.property_ids))
    )
  ) then
    raise exception 'Choose only properties granted by the selected landlord to this company.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.check_management_staff_invite_scope() from public, anon, authenticated;

drop trigger if exists management_staff_invite_scope on public.invite_tokens;
create trigger management_staff_invite_scope
before insert or update of role, landlord_id, metadata, used, expires_at on public.invite_tokens
for each row when (new.role = 'management_staff' and not new.used)
execute function mushavo_private.check_management_staff_invite_scope();

commit;

begin;

-- Invitations and relationship requests have their own consent actions. Keep the
-- legacy dashboard RPC read-only, including for open tabs on older versions.
create or replace function public.link_current_tenant_account()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select t.id
  from public.tenants t
  join public.profiles p on p.id = t.profile_id
  where p.id = auth.uid() and p.role = 'tenant' and p.archived_at is null
    and t.archived_at is null and t.invite_accepted is true
  order by t.created_at desc, t.id
  limit 1
$$;

revoke execute on function public.link_current_tenant_account() from public, anon;
grant execute on function public.link_current_tenant_account() to authenticated;

commit;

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

-- Tenant reference consent: 20261213150000_tenant_reference_consent.sql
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

begin;

-- Count the same staff and pending invitations for both paths. Only an
-- UPDATE of the same pending invitation can exclude its existing slot.
create or replace function mushavo_private.personal_staff_slot_available(
  p_landlord_id uuid, p_existing_invite uuid
) returns boolean language sql stable security invoker set search_path = '' as $$
  with limit_row as (
    select coalesce(ls.personal_staff_limit, 0) as personal_staff_limit
    from public.landlord_subscriptions ls
    where ls.landlord_id = p_landlord_id
    order by ls.created_at desc
    limit 1
  )
  select (
    (
      select count(distinct sp.staff_profile_id)
      from public.staff_permissions sp
      join public.profiles p on p.id = sp.staff_profile_id
      where sp.landlord_id = p_landlord_id
        and sp.status = 'approved'
        and p.role = 'staff'
        and coalesce(p.staff_type, 'landlord') = 'landlord'
        and p.archived_at is null
    ) + (
      select count(*)
      from public.invite_tokens it
      where it.landlord_id = p_landlord_id
        and it.id is distinct from p_existing_invite
        and it.role = 'staff'
        and it.used = false
        and it.expires_at > now()
        and coalesce(it.metadata ->> 'staff_type', 'landlord') = 'landlord'
        and not exists (
          select 1
          from public.staff_permissions sp
          join public.profiles p on p.id = sp.staff_profile_id
          where sp.landlord_id = p_landlord_id
            and sp.status = 'approved'
            and p.role = 'staff'
            and coalesce(p.staff_type, 'landlord') = 'landlord'
            and p.archived_at is null
            and lower(p.email) = lower(it.email)
        )
    )
  ) < coalesce((select personal_staff_limit from limit_row), 0)
$$;
revoke all on function mushavo_private.personal_staff_slot_available(uuid,uuid) from public, anon;
grant execute on function mushavo_private.personal_staff_slot_available(uuid,uuid) to authenticated;

-- The existing INSERT policy always counts every active invitation.
create or replace function public.landlord_can_invite_personal_staff(p_landlord_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select mushavo_private.personal_staff_slot_available(p_landlord_id, null)
$$;

-- Permissive policies combine with OR. Compare the actual locked row to its
-- replacement so no other invite can be converted, renewed or reassigned.
create or replace function mushavo_private.guard_personal_staff_invite_edit()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  flags text[];
  property_ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
begin
  if old.landlord_id is distinct from auth.uid() or old.role <> 'staff'
     or coalesce(old.metadata ->> 'staff_type', 'landlord') <> 'landlord'
     or old.used or old.accepted_by is not null or old.expires_at <= now()
     or (to_jsonb(new) - 'metadata') is distinct from (to_jsonb(old) - 'metadata')
     or jsonb_typeof(new.metadata) is distinct from 'object' then
    raise exception 'Only permissions on your pending staff invitation can be changed.' using errcode = '42501';
  end if;

  -- Match the invitation acceptance routine's boolean permission columns.
  select array_agg(a.attname::text) into flags
    from pg_catalog.pg_attribute a
    where a.attrelid = 'public.staff_permissions'::regclass and a.attnum > 0
      and not a.attisdropped and a.atttypid = 'boolean'::regtype
      and left(a.attname::text,4) = 'can_';
  flags := flags || array['all_properties'];
  if (new.metadata - flags - 'property_ids') is distinct from (old.metadata - flags - 'property_ids')
     or exists (select from jsonb_each(new.metadata) e
                where e.key = any(flags) and jsonb_typeof(e.value) <> 'boolean') then
    raise exception 'Only staff permissions and property selection can be edited.' using errcode = '42501';
  end if;

  if jsonb_typeof(property_ids) <> 'array'
     or (property_ids = '[]'::jsonb and not coalesce((new.metadata ->> 'all_properties')::boolean, false))
     or exists (
       select from jsonb_array_elements_text(property_ids) requested(id)
       where not exists (
         select from public.properties p where p.id = requested.id::uuid
           and p.landlord_id = old.landlord_id and p.archived_at is null
       )
     ) then
    raise exception 'Choose active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.guard_personal_staff_invite_edit() from public, anon, authenticated;

-- Trusted acceptance runs as the function owner. Only direct client edits
-- need this guard. Company staff and independent manager invites stay separate.
drop trigger if exists personal_staff_invite_edit on public.invite_tokens;
create trigger personal_staff_invite_edit before update on public.invite_tokens
for each row when (current_user = 'authenticated' and (
  (old.role = 'staff' and old.landlord_id is not null)
  or (new.role = 'staff' and new.landlord_id is not null)
)) execute function mushavo_private.guard_personal_staff_invite_edit();

drop policy if exists "landlord edits pending personal staff permissions" on public.invite_tokens;
create policy "landlord edits pending personal staff permissions"
on public.invite_tokens for update to authenticated
using (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
)
with check (
  landlord_id = (select auth.uid()) and public.is_landlord() and role = 'staff'
  and coalesce(metadata ->> 'staff_type', 'landlord') = 'landlord'
  and not used and accepted_by is null and expires_at > now()
  and mushavo_private.personal_staff_slot_available(landlord_id,id)
);

commit;

begin;

-- Change Tenant uses one transaction. Keep the caller's policies, including
-- property scope, and let the existing lease triggers maintain occupancy.
create or replace function public.replace_unit_tenant(
  p_unit_id uuid, p_expected_lease_id uuid, p_tenant_id uuid,
  p_start_date date, p_end_date date, p_monthly_rent numeric,
  p_deposit_amount numeric, p_deposit_paid boolean
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  actor uuid := auth.uid();
  owner_id uuid;
  replacement_id uuid;
begin
  if actor is null or public.my_account_access_state() is distinct from 'active' then
    raise exception 'An active account is required.' using errcode = '42501';
  end if;

  -- No unit edit grant is required. The conditional lease UPDATE below
  -- serializes concurrent changes to the reviewed tenancy.
  select p.landlord_id into owner_id
    from public.units u join public.properties p on p.id = u.property_id
    where u.id = p_unit_id and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null;
  if not found or (case public.current_profile_role()
    when 'landlord' then actor = owner_id
    when 'staff' then public.staff_permission_flag('can_create_leases')
                      and public.staff_permission_flag('can_terminate_leases')
    when 'management_leader' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    when 'management_staff' then public.management_permission_flag('can_create_leases', owner_id)
                      and public.management_permission_flag('can_terminate_leases', owner_id)
    else false end) is not true then
    raise exception 'Review the occupied unit and your permissions to create and end leases.' using errcode = '42501';
  end if;

  if p_start_date is null or p_end_date is null or not isfinite(p_start_date)
     or not isfinite(p_end_date) or p_end_date < p_start_date then
    raise exception 'Choose valid lease dates. The end date cannot precede the start date.' using errcode = '23514';
  end if;
  if p_monthly_rent is null or p_monthly_rent not between 0 and 9999999999.99
     or p_monthly_rent <> round(p_monthly_rent, 2)
     or p_deposit_amount is null or p_deposit_amount not between 0 and 9999999999.99
     or p_deposit_amount <> round(p_deposit_amount, 2) or p_deposit_paid is null then
    raise exception 'Check the rent, deposit and payment status. Enter non-negative amounts with at most two decimal places.' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.tenants t where t.id = p_tenant_id and t.landlord_id = owner_id
      and t.invite_accepted and t.profile_id is not null and t.archived_at is null
  ) then
    raise exception 'Select a tenant who has accepted this landlord relationship.' using errcode = '23514';
  end if;

  -- Match only the active lease the user reviewed. A stale retry must never
  -- terminate its replacement. A denied or suppressed update can affect zero rows.
  update public.leases set status = 'terminated'
    where id = p_expected_lease_id and unit_id = p_unit_id and landlord_id = owner_id
      and status = 'active' and tenant_id <> p_tenant_id;
  if not found then
    raise exception 'The lease changed or the tenant is unchanged. Refresh and review the unit.' using errcode = '23514';
  end if;

  -- The scoped read policy looks up the lease by ID. It cannot see the
  -- new row during INSERT ... RETURNING. Verify it in the next statement.
  replacement_id := gen_random_uuid();
  insert into public.leases (
    id, unit_id, landlord_id, tenant_id, start_date, end_date,
    monthly_rent, deposit_amount, deposit_paid, status
  ) values (
    replacement_id, p_unit_id, owner_id, p_tenant_id, p_start_date, p_end_date,
    p_monthly_rent, p_deposit_amount, p_deposit_paid, 'active'
  );

  if not found or not exists (
    select 1 from public.leases l join public.units u on u.id = l.unit_id
      join public.properties p on p.id = u.property_id
    where l.id = replacement_id and l.unit_id = p_unit_id and l.tenant_id = p_tenant_id
      and l.landlord_id = owner_id and l.status = 'active' and u.status = 'occupied'
      and u.archived_at is null and p.archived_at is null and p.landlord_id = owner_id
  ) or not exists (
    select 1 from public.leases where id = p_expected_lease_id and status = 'terminated'
  ) then
    raise exception 'Could not verify the replacement. No changes were saved.' using errcode = '23514';
  end if;
  return replacement_id;
end;
$$;

revoke all on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) from public, anon, authenticated, service_role;
grant execute on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;

-- Preserve unit rent on non-financial edits. Existing unit and lease amounts stay unchanged.
begin;

create or replace function public.enforce_unit_update_permissions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner_id uuid;
begin
  if public.current_profile_role() = 'landlord' then
    return new;
  end if;

  if (
    old.unit_number is distinct from new.unit_number
    or old.bedrooms is distinct from new.bedrooms
    or old.bathrooms is distinct from new.bathrooms
    or old.monthly_rent is distinct from new.monthly_rent
    or old.property_id is distinct from new.property_id
  ) and not public.property_unit_permission_allowed('can_edit_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: edit units.';
  end if;

  -- Older clients can submit zero when the rent was omitted from their query.
  if old.monthly_rent is distinct from new.monthly_rent then
    owner_id := mushavo_private.unit_owner(old.id);
    if (
      public.property_unit_permission_allowed('can_view_payments', owner_id)
      or public.property_unit_permission_allowed('can_view_finance', owner_id)
      or public.property_unit_permission_allowed('can_verify_payments', owner_id)
    ) is not true then
      raise exception 'Financial access is required to change unit rent. Refresh the unit and try again.'
        using errcode = '42501';
    end if;
  end if;

  if (
    old.status is distinct from new.status
    and new.status = 'vacant'
  ) and not (
    public.property_unit_permission_allowed('can_mark_units_vacant', mushavo_private.unit_owner(old.id))
    or (
      pg_trigger_depth() > 1
      and public.property_unit_permission_allowed('can_terminate_leases', mushavo_private.unit_owner(old.id))
      and (public.staff_can_access_unit(old.id) or public.management_can_access_unit(old.id))
      and not exists (select 1 from public.leases l where l.unit_id = old.id and l.status = 'active')
    )
  ) then
    raise exception 'Missing permission: mark units vacant.';
  end if;

  if (
    old.archived_at is distinct from new.archived_at
    or old.archived_by is distinct from new.archived_by
  ) and not public.property_unit_permission_allowed('can_archive_units', mushavo_private.unit_owner(old.id)) then
    raise exception 'Missing permission: archive units.';
  end if;

  return new;
end;
$$;

revoke execute on function public.enforce_unit_update_permissions() from public, anon, authenticated;

commit;

-- 20261215150000_atomic_admin_countries.sql
begin;

-- A profile's primary country and its assignment rows both grant access.
-- Save the two together with the caller's existing row policies.
create or replace function public.save_admin_staff_countries(
  p_staff_id uuid, p_full_name text, p_email text, p_phone text,
  p_country_ids uuid[], p_expected_country_ids uuid[]
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  prior_primary uuid;
  prior_ids uuid[];
  requested_ids uuid[];
begin
  if public.is_super_admin() is not true or public.my_account_access_state() is distinct from 'active' then
    raise insufficient_privilege using message = 'An active super administrator is required.';
  end if;
  if public.has_recent_sign_in() is not true then
    raise sqlstate 'PT403' using message = 'Please sign in with your password again to continue.';
  end if;

  if nullif(btrim(p_full_name), '') is null or nullif(btrim(p_email), '') is null
     or cardinality(p_country_ids) is null or cardinality(p_country_ids) = 0
     or array_ndims(p_country_ids) <> 1 or p_country_ids[1] is null
     or p_expected_country_ids is null then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  -- Serialize edits to this member and reject an out-of-date selection.
  select country_id into prior_primary from public.profiles
    where id = p_staff_id and role = 'admin_staff' and archived_at is null for update;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;
  prior_ids := array(
    select country_id from public.admin_staff_country_assignments where staff_profile_id = p_staff_id
    union select prior_primary where prior_primary is not null
    order by 1
  );
  if prior_ids is distinct from array(select unnest(p_expected_country_ids) order by 1) then
    raise exception 'Country assignments changed. Refresh and review them before saving.' using errcode = '40001';
  end if;

  requested_ids := array(
    select id from public.countries where id = any(p_country_ids) and archived_at is null
    order by id for share
  );
  if cardinality(requested_ids) <> cardinality(p_country_ids) then
    raise invalid_parameter_value using message = 'Check the staff details and selected countries.';
  end if;

  update public.profiles
    set full_name = btrim(p_full_name), email = btrim(p_email), phone = coalesce(btrim(p_phone), ''),
        country_id = p_country_ids[1]
    where id = p_staff_id and role = 'admin_staff' and archived_at is null;
  if not found then
    raise insufficient_privilege using message = 'Admin staff account unavailable.';
  end if;

  -- Keep attribution and timestamps for countries that were not changed.
  delete from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id and country_id <> all(requested_ids);
  insert into public.admin_staff_country_assignments (staff_profile_id, country_id, assigned_by)
    select p_staff_id, id, auth.uid() from unnest(requested_ids) as requested(id)
    on conflict (staff_profile_id, country_id) do nothing;
  if requested_ids is distinct from array(
    select country_id from public.admin_staff_country_assignments
    where staff_profile_id = p_staff_id order by country_id
  ) then
    raise exception 'Could not verify country assignments. No changes were saved.' using errcode = '23514';
  end if;
  return p_staff_id;
end;
$$;

revoke all on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.save_admin_staff_countries(uuid,text,text,text,uuid[],uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;

-- A unit may have multiple tenancies. Enforce comparison scope after the
-- inspection RPC has resolved the lease and tenant, including on revisions.
begin;

create or replace function public.guard_inspection_comparison()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and (old.unit_id, old.lease_id, old.tenant_id)
      is distinct from (new.unit_id, new.lease_id, new.tenant_id) then
    -- Preserve ON DELETE SET NULL for unsigned records when a tenancy is removed.
    if pg_trigger_depth() > 1 and (new.lease_id is null or new.tenant_id is null)
        and new.compared_to_inspection_id is not distinct from old.compared_to_inspection_id then
      new.compared_to_inspection_id := null;
      return new;
    end if;
    -- A move-in cannot change tenancy underneath another report that cites it.
    if exists (
      select 1 from public.property_inspections citing
      where citing.compared_to_inspection_id = old.id
        and (citing.unit_id, citing.lease_id, citing.tenant_id)
          is distinct from (new.unit_id, new.lease_id, new.tenant_id)
    ) then
      raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
    end if;
  end if;
  if new.compared_to_inspection_id is null then
    return new;
  end if;
  if exists (
    select 1 from public.property_inspections compared
    where compared.id = new.compared_to_inspection_id
      and compared.id <> new.id
      and compared.unit_id = new.unit_id
      and compared.lease_id = new.lease_id
      and compared.tenant_id = new.tenant_id
  ) then
    return new;
  end if;

  -- A revision can inherit a legacy comparison from a signed report.
  -- Keep the original immutable and start that revision with no comparison.
  if tg_op = 'INSERT' and new.revises_inspection_id is not null and exists (
    select 1 from public.property_inspections original
    where original.id = new.revises_inspection_id
      and original.tenant_signed_at is not null
      and original.compared_to_inspection_id = new.compared_to_inspection_id
  ) then
    new.compared_to_inspection_id := null;
    return new;
  end if;

  raise exception 'The comparison inspection must belong to the same unit, lease and tenant.';
end;
$$;

revoke execute on function public.guard_inspection_comparison() from public, anon, authenticated;
drop trigger if exists property_inspections_comparison_guard on public.property_inspections;
create trigger property_inspections_comparison_guard
  before insert or update of compared_to_inspection_id, unit_id, lease_id, tenant_id
  on public.property_inspections
  for each row execute function public.guard_inspection_comparison();

commit;

-- A manager can have permission for multiple landlords at once. Validate the
-- stored association independently of those permissions. Existing repairs are
-- untouched, including historical requests without a linked lease.
begin;

create or replace function mushavo_private.check_repair_owner()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- A second tab can finish uploading after the first has registered its photo.
    -- Check the locked row and keep the winner, even if both clients saw an empty path.
    if coalesce(nullif(old.photo_path, ''), nullif(old.photo_url, '')) is not null
       and (new.photo_path is distinct from old.photo_path or new.photo_url is distinct from old.photo_url) then
      raise exception 'Refresh the saved request before attaching another photo.' using errcode = '23514';
    end if;
    -- An existing repair can still be serviced after the tenancy ends.
    if new.unit_id is not distinct from old.unit_id and new.landlord_id is not distinct from old.landlord_id
       and new.lease_id is not distinct from old.lease_id then
      return new;
    end if;
  end if;

  if new.landlord_id is distinct from mushavo_private.unit_owner(new.unit_id)
     or (new.lease_id is not null and not exists (
       select 1 from public.leases l
       where l.id = new.lease_id and l.unit_id = new.unit_id
         and l.landlord_id = new.landlord_id and l.status = 'active'
     )) then
    raise exception 'The repair must match the unit and landlord, with a current lease if one is supplied.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_repair_owner() from public, anon, authenticated;
drop trigger if exists maintenance_owner_scope_check on public.maintenance_requests;
create trigger maintenance_owner_scope_check after insert or update of unit_id, landlord_id, lease_id, photo_path, photo_url
  on public.maintenance_requests for each row execute function mushavo_private.check_repair_owner();

commit;

-- Keep calendar-only history intact. No time or time zone was recorded on those dates.
begin;

alter table public.property_inspections add column if not exists scheduled_at timestamptz;

create or replace function mushavo_private.guard_inspection_appointment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.revises_inspection_id is not null then
      select original.scheduled_at into new.scheduled_at
        from public.property_inspections original where original.id = new.revises_inspection_id;
    end if;
  elsif old.scheduled_at is not null and new.scheduled_at is not distinct from old.scheduled_at
      and new.scheduled_for is distinct from old.scheduled_for then
    -- A date-only client cannot knowingly reschedule a timed appointment.
    raise exception 'Inspection changed. Refresh before changing the appointment.';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.guard_inspection_appointment() from public, anon, authenticated, service_role;
drop trigger if exists property_inspections_appointment_guard on public.property_inspections;
create trigger property_inspections_appointment_guard before insert or update of scheduled_for
  on public.property_inspections for each row execute function mushavo_private.guard_inspection_appointment();

-- Older installations use timestamptz for scheduled_for, while fresh installations
-- use date. Keep date coercions at UTC midnight even when called from another zone.
-- This is function-local. The original signature, grants and records do not change.
alter function public.save_inspection_version(uuid,uuid,text,text,date,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz)
  set timezone = 'UTC';

-- The extra required argument distinguishes this call from the old PostgREST route.
-- Reuse the versioned save for authorization, tenancy, comparison and stale-write checks.
create or replace function public.save_inspection_version(
  p_inspection_id uuid, p_unit_id uuid, p_inspection_type text, p_status text, p_scheduled_for timestamptz,
  p_inspected_at timestamptz, p_compared_to_inspection_id uuid, p_meter_readings jsonb, p_room_conditions jsonb,
  p_summary_notes text, p_deposit_deduction_amount numeric, p_deposit_deduction_notes text,
  p_expected_updated_at timestamptz, p_scheduled_date date
) returns public.property_inspections language plpgsql security definer
set search_path = '' set timezone = 'UTC' as $$
declare
  saved public.property_inspections;
  prior_date date;
begin
  if p_scheduled_for is not null and (p_scheduled_date is null or not isfinite(p_scheduled_for) or
    p_scheduled_date not between (p_scheduled_for at time zone 'UTC' - interval '12 hours')::date
                             and (p_scheduled_for at time zone 'UTC' + interval '14 hours')::date) then
    raise exception 'Invalid inspection appointment.';
  end if;

  -- Preserve the calendar day until the versioned save has locked and checked the row.
  if p_inspection_id is not null then
    select scheduled_for into prior_date from public.property_inspections where id=p_inspection_id;
  end if;
  saved := public.save_inspection_version(
    p_inspection_id, p_unit_id, p_inspection_type, p_status, prior_date, p_inspected_at,
    p_compared_to_inspection_id, p_meter_readings, p_room_conditions, p_summary_notes,
    p_deposit_deduction_amount, p_deposit_deduction_notes, p_expected_updated_at);

  -- An unchanged instant retains its original calendar day even when edited in another zone.
  if saved.scheduled_at is distinct from p_scheduled_for or
      (p_scheduled_for is null and saved.scheduled_for is distinct from p_scheduled_date) then
    update public.property_inspections set scheduled_for=p_scheduled_date, scheduled_at=p_scheduled_for
      where id=saved.id returning * into saved;
  end if;
  return saved;
end;
$$;

revoke all on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  from public, anon, authenticated, service_role;
grant execute on function public.save_inspection_version(uuid,uuid,text,text,timestamptz,timestamptz,uuid,jsonb,jsonb,text,numeric,text,timestamptz,date)
  to authenticated;
notify pgrst, 'reload schema';

commit;

-- New personal staff invitations need the same property choice as pending edits.
-- The existing capacity policy still applies. Leave previously issued links intact.
begin;

create or replace function mushavo_private.check_personal_staff_invite_scope()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  ids jsonb := coalesce(new.metadata -> 'property_ids', '[]'::jsonb);
  portfolio jsonb := coalesce(new.metadata -> 'all_properties', 'false'::jsonb);
begin
  if jsonb_typeof(portfolio) <> 'boolean' or jsonb_typeof(ids) <> 'array'
     or (portfolio = 'false'::jsonb and ids = '[]'::jsonb) then
    raise exception 'Select at least one property, or choose All properties.' using errcode = '23514';
  end if;
  if exists (
    select from jsonb_array_elements_text(ids) requested(id)
    where not exists (
      select from public.properties p where p.id = requested.id::uuid
        and p.landlord_id = new.landlord_id and p.archived_at is null
    )
  ) then
    raise exception 'Select active properties belonging to this landlord.' using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function mushavo_private.check_personal_staff_invite_scope() from public, anon, authenticated;
drop trigger if exists personal_staff_invite_scope on public.invite_tokens;
create trigger personal_staff_invite_scope before insert on public.invite_tokens
for each row when (current_user = 'authenticated' and new.role = 'staff' and new.landlord_id is not null)
execute function mushavo_private.check_personal_staff_invite_scope();

commit;

-- Operating currencies and USD-only platform billing.
begin;

-- A default is a suggestion for new records. It never converts or backfills amounts.
alter table public.profiles add column if not exists default_currency_code text;
alter table public.management_companies add column if not exists default_currency_code text;
alter table public.units add column if not exists currency_code text;
alter table public.leases add column if not exists currency_code text;
alter table public.payments add column if not exists currency_code text;
alter table public.payment_submissions add column if not exists currency_code text;
alter table public.maintenance_requests add column if not exists currency_code text;
alter table public.maintenance_quotes alter column currency_code drop default;
alter table public.partner_payments add column if not exists currency_code text;
alter table public.partner_reconciliations add column if not exists currency_code text;

-- The ledger supports two decimal places. Keep this list aligned with operatingCurrencyOptions.
create or replace function mushavo_private.operating_currency_allowed(code text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(code = any(string_to_array('AED AFN ALL AMD AOA ARS AUD AWG AZN BAM BBD BDT BIF BMD BND BOB BRL BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HRK HTG HUF IDR ILS INR IQD IRR ISK JMD JPY KES KGS KHR KMF KPW KRW KYD KZT LAK LBP LKR LRD LSL MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SYP SZL THB TJS TMT TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XCG XOF XPF YER ZAR ZMW ZWG',' ')),false)
$$;
revoke all on function mushavo_private.operating_currency_allowed(text) from public,anon,authenticated;

-- Admin profile editing and company status changes cannot silently change a customer's preference.
create or replace function mushavo_private.protect_currency_preference()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('anon','authenticated') and
    ((tg_op = 'INSERT' and new.default_currency_code is not null) or
     (tg_op = 'UPDATE' and new.default_currency_code is distinct from old.default_currency_code)) then
    raise exception 'Change your own default currency in Settings.' using errcode='42501';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.protect_currency_preference() from public,anon,authenticated;
drop trigger if exists protect_currency_preference on public.profiles;
create trigger protect_currency_preference before insert or update of default_currency_code on public.profiles
for each row execute function mushavo_private.protect_currency_preference();
drop trigger if exists protect_currency_preference on public.management_companies;
create trigger protect_currency_preference before insert or update of default_currency_code on public.management_companies
for each row execute function mushavo_private.protect_currency_preference();

-- The caller supplies no target id. A company preference belongs to the company, including its staff.
create or replace function public.set_operating_currency(p_currency_code text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  actor public.profiles%rowtype;
begin
  if not mushavo_private.operating_currency_allowed(p_currency_code) then
    raise exception 'Choose a supported currency.' using errcode='23514';
  end if;
  select * into actor from public.profiles where id=auth.uid() and archived_at is null
    and access_suspended_at is null for update;
  if not found or public.my_account_access_state() is distinct from 'active' then
    raise exception 'Account unavailable.' using errcode='42501';
  end if;
  if public.has_recent_sign_in() is not true then
    raise exception 'Sign in again to change your currency.' using errcode='42501';
  end if;
  if actor.role='management_leader' then
    update public.management_companies set default_currency_code=p_currency_code
      where leader_profile_id=actor.id and archived_at is null
        and access_suspended_at is null and subscription_status <> 'suspended';
  elsif actor.role='landlord' or (actor.role='staff' and actor.staff_type='freelancer'
        and actor.staff_subscription_status <> 'suspended') then
    update public.profiles set default_currency_code=p_currency_code where id=actor.id;
  else
    raise exception 'Only account owners can change the default currency.' using errcode='42501';
  end if;
  if not found then raise exception 'Account unavailable.' using errcode='42501'; end if;
  return p_currency_code;
end;
$$;
revoke all on function public.set_operating_currency(text) from public,anon,authenticated;
grant execute on function public.set_operating_currency(text) to authenticated;

-- No price is converted. A new rental record gets its denomination from the original
-- agreement or property, even if submitted from a tenant's device or by delegated staff.
create or replace function mushavo_private.record_operating_currency()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  code text;
begin
  if tg_op = 'UPDATE' then
    -- A deliberately revised asking price is a new amount, independent of signed leases.
    if tg_table_name='units' then
      if new.monthly_rent is distinct from old.monthly_rent then
        select coalesce(owner.default_currency_code,'USD') into code from public.properties p
          join public.profiles owner on owner.id=p.landlord_id where p.id=new.property_id;
        if new.currency_code is distinct from code then
          raise exception 'Review the asking rent in the current landlord currency.' using errcode='23514';
        end if;
        return new;
      end if;
    end if;
    if new.currency_code is distinct from old.currency_code then
      raise exception 'The recorded currency cannot be changed.' using errcode='23514';
    end if;
    if tg_table_name='units' then
      if old.property_id is not distinct from new.property_id then return new; end if;
    elsif tg_table_name='leases' or tg_table_name='maintenance_requests' then
      if old.unit_id is not distinct from new.unit_id then return new; end if;
    elsif tg_table_name='maintenance_quotes' then
      if old.maintenance_request_id is not distinct from new.maintenance_request_id then return new; end if;
    elsif tg_table_name in ('payments','payment_submissions') then
      if old.lease_id is not distinct from new.lease_id then return new; end if;
    else return new;
    end if;
  end if;
  if tg_table_name = 'units' then
    select coalesce(owner.default_currency_code,'USD') into code from public.properties p
      join public.profiles owner on owner.id=p.landlord_id where p.id=new.property_id;
  elsif tg_table_name in ('leases','maintenance_requests') then
    select coalesce(owner.default_currency_code,'USD') into code from public.units u
      join public.properties p on p.id=u.property_id join public.profiles owner on owner.id=p.landlord_id
      where u.id=new.unit_id;
  elsif tg_table_name='maintenance_quotes' then
    select coalesce(r.currency_code,owner.default_currency_code,'USD') into code
      from public.maintenance_requests r join public.profiles owner on owner.id=r.landlord_id
      where r.id=new.maintenance_request_id;
  elsif tg_table_name in ('payments','payment_submissions') then
    select l.currency_code into code from public.leases l where l.id=new.lease_id;
  elsif new.partner_type='ipm' then
    select coalesce(p.default_currency_code,'USD') into code
      from public.profiles p where p.id=new.partner_staff_id;
  else
    select coalesce(c.default_currency_code,'USD') into code
      from public.management_companies c where c.id=new.management_company_id;
  end if;
  if code is not null and not mushavo_private.operating_currency_allowed(code) then
    raise exception 'Choose a supported currency.' using errcode='23514';
  end if;
  if (new.currency_code is not null or tg_op='UPDATE') and code is distinct from new.currency_code then
    raise exception 'The currency must match the account or existing agreement.' using errcode='23514';
  end if;
  new.currency_code := code;
  return new;
end;
$$;
revoke all on function mushavo_private.record_operating_currency() from public,anon,authenticated;
drop trigger if exists record_operating_currency on public.maintenance_quotes;
create trigger record_operating_currency before insert or update of currency_code,maintenance_request_id on public.maintenance_quotes
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.units;
create trigger record_operating_currency before insert or update of currency_code,property_id,monthly_rent on public.units
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.leases;
create trigger record_operating_currency before insert or update of currency_code,unit_id on public.leases
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.payments;
create trigger record_operating_currency before insert or update of currency_code,lease_id on public.payments
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.payment_submissions;
create trigger record_operating_currency before insert or update of currency_code,lease_id on public.payment_submissions
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.maintenance_requests;
create trigger record_operating_currency before insert or update of currency_code,unit_id on public.maintenance_requests
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.partner_payments;
create trigger record_operating_currency before insert or update of currency_code on public.partner_payments
for each row execute function mushavo_private.record_operating_currency();
drop trigger if exists record_operating_currency on public.partner_reconciliations;
create trigger record_operating_currency before insert or update of currency_code on public.partner_reconciliations
for each row execute function mushavo_private.record_operating_currency();

-- This overload also verifies the denomination reviewed by the user. A stale draft
-- rolls back both the new tenancy and the termination, using the original permission checks.
create or replace function public.replace_unit_tenant(
  p_unit_id uuid, p_expected_lease_id uuid, p_tenant_id uuid,
  p_start_date date, p_end_date date, p_monthly_rent numeric,
  p_deposit_amount numeric, p_deposit_paid boolean, p_currency_code text
)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  replacement uuid;
begin
  replacement := public.replace_unit_tenant(p_unit_id,p_expected_lease_id,p_tenant_id,
    p_start_date,p_end_date,p_monthly_rent,p_deposit_amount,p_deposit_paid);
  if not exists(select from public.leases where id=replacement and currency_code=p_currency_code) then
    raise exception 'The account currency changed. Review the amounts before continuing.' using errcode='23514';
  end if;
  return replacement;
end;
$$;
revoke all on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.replace_unit_tenant(uuid,uuid,uuid,date,date,numeric,numeric,boolean,text) to authenticated;

-- Preserve the original visibility rules and add the currency alongside each amount.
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
  currency_code text
)
language sql
stable
security definer
set search_path = public
as $$
  select
    ul.id,
    ul.country_id,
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
    u.currency_code
  from public.unit_listings ul
  join public.units u on u.id = ul.unit_id
  join public.properties p on p.id = ul.property_id and p.id = u.property_id and p.landlord_id = ul.landlord_id
  left join public.countries c on c.id = ul.country_id
  where ul.status = 'published'
    and mushavo_private.listing_landlord_available(p.landlord_id)
    and ul.archived_at is null
    and p.archived_at is null
    and u.archived_at is null
    and (u.status = 'vacant' or ul.availability_status = 'available_soon')
    and (p_country_id is null or ul.country_id = p_country_id)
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
  currency_code text
)
language sql
stable
security definer
set search_path = public
as $$
  select
    u.id,
    p.id,
    p.landlord_id,
    pr.country_id,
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
    u.currency_code
  from public.units u
  join public.properties p on p.id = u.property_id
  join public.profiles pr on pr.id = p.landlord_id
  left join public.unit_listings ul on ul.unit_id = u.id and ul.archived_at is null
  where p.archived_at is null
    and u.archived_at is null
    and public.crm_can_access_property(p.id)
  order by p.name, u.unit_number
$$;
revoke all on function public.get_manageable_listing_units() from public,anon,authenticated;
grant execute on function public.get_manageable_listing_units() to authenticated;

drop function if exists public.get_ended_lease_rent();
create or replace function public.get_ended_lease_rent()
returns table (
  lease_id uuid, tenant_id uuid, tenant_name text, property_name text, unit_number text,
  period_start date, charged numeric, verified_paid numeric, submitted numeric,
  amount_pending numeric, review_reason text, currency_code text
)
language sql stable security invoker set search_path = ''
as $$
  with ended as (
    select l.id, l.currency_code, l.tenant_id, l.landlord_id, l.start_date, l.end_date, l.status,
           t.full_name as tenant_name, p.name as property_name, u.unit_number::text as unit_number
    from public.leases l
    left join public.tenants t on t.id=l.tenant_id
    left join public.units u on u.id=l.unit_id
    left join public.properties p on p.id=u.property_id
    where l.status in ('expired','terminated') and public.current_user_can_access_lease_finance(l.id)
  ), charges as (
    select c.* from public.lease_charges c join ended e on e.id=c.lease_id
    where c.charge_type='rent' and c.voided_at is null and c.charge_status <> 'void'
  ), paid as (
    select p.* from public.payments p join ended e on e.id=p.lease_id
    where p.payment_purpose='rent' and coalesce(p.rent_period_label,'') !~* '^(deposit\y|other(:|$))'
  ), allocations as (
    select a.charge_id,a.payment_id,a.amount,c.lease_id as charge_lease,p.lease_id as payment_lease
    from public.payment_allocations a
    left join charges c on c.id=a.charge_id
    left join paid p on p.id=a.payment_id
    where c.id is not null or p.id is not null
  ), allocated_payment as (
    select payment_id,sum(amount) as total from allocations group by payment_id
  ), allocated_charge as (
    select charge_id,sum(amount) as total from allocations group by charge_id
  ), unallocated as (
    select p.*,p.amount_paid-coalesce(a.total,0) as remainder
    from paid p left join allocated_payment a on a.payment_id=p.id
  ), balances as (
    select c.*, coalesce(a.total,0) as allocated,
      coalesce(a.total,0) + coalesce((
        select sum(u.remainder) from unallocated u where u.lease_id=c.lease_id
          and u.remainder>0 and date_trunc('month',u.rent_period_start)=date_trunc('month',c.period_start)
      ),0) as credited
    from charges c left join allocated_charge a on a.charge_id=c.id
  ), checked as (
    select e.*,case
      when e.status='terminated' then 'Actual termination date not recorded.'
      when e.end_date>current_date then 'Lease end date is in the future.'
      when exists(select 1 from allocations a where (a.charge_lease=e.id or a.payment_lease=e.id)
        and a.charge_lease is distinct from a.payment_lease) then 'Payment allocation does not match a visible rent charge and payment.'
      when exists(select 1 from unallocated u where u.lease_id=e.id and (u.remainder<0 or
        (u.remainder>0 and (u.rent_period_start is null or date_trunc('month',u.rent_period_start) <>
          date_trunc('month',coalesce(u.rent_period_end,u.rent_period_start)) or not exists(
          select 1 from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=date_trunc('month',u.rent_period_start))))))
        then 'Verified rent needs a matching period or allocation.'
      when exists(select 1 from balances c where c.lease_id=e.id and
        (c.tenant_id<>e.tenant_id or c.landlord_id<>e.landlord_id or c.period_start is null or
         c.period_start not between e.start_date and e.end_date or c.amount_paid<>c.allocated or c.credited>c.amount))
        then 'Recorded rent charges and payments do not reconcile.'
      when exists(select 1 from generate_series(date_trunc('month',e.start_date),date_trunc('month',e.end_date),interval '1 month') m
        where (select count(*) from charges c where c.lease_id=e.id and date_trunc('month',c.period_start)=m)<>1)
        then 'Missing or ambiguous recorded rent period.'
    end as reason from ended e
  )
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,
    null::date,null::numeric,null::numeric,null::numeric,null::numeric,e.reason,e.currency_code
    from checked e where e.reason is not null
  union all
  select e.id,e.tenant_id,e.tenant_name::text,e.property_name::text,e.unit_number,c.period_start,c.amount,c.credited,
    coalesce((select sum(s.amount_claimed) from public.payment_submissions s where s.lease_id=e.id
      and s.tenant_id=e.tenant_id and s.payment_purpose='rent' and s.status='pending'
      and date_trunc('month',s.rent_period_start)=date_trunc('month',c.period_start)),0),
    c.amount-c.credited,null::text,e.currency_code
    from checked e join balances c on c.lease_id=e.id where e.reason is null and c.amount>c.credited
$$;
revoke all on function public.get_ended_lease_rent() from public,anon,authenticated;
grant execute on function public.get_ended_lease_rent() to authenticated;

-- USD platform billing begins. Preserve past amounts, original-currency refunds and receipt classification.
create or replace function mushavo_private.require_platform_usd()
returns trigger language plpgsql set search_path = '' as $$
declare
  code text;
begin
  if tg_table_name in ('platform_payments', 'pricing_plans') then
    code := new.currency_code;
    if tg_op = 'UPDATE' and old.currency_code is distinct from 'USD' then
      raise exception 'Legacy prices cannot be relabelled. Use a new USD plan key.' using errcode = '23514';
    end if;
  else
    code := new.currency;
    if tg_op = 'UPDATE' and old.currency is distinct from new.currency then
      raise exception 'The original billing currency cannot be changed.' using errcode = '23514';
    end if;
  end if;
  if code is distinct from 'USD' then
    raise exception 'Mushavo platform fees must be billed and paid in USD.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function mushavo_private.require_platform_usd() from public, anon, authenticated;

-- Apply this to prices, not to country currencies, rents, repairs or partner fees.
drop trigger if exists platform_plan_usd on public.pricing_plans;
create trigger platform_plan_usd
before insert or update of currency_code, monthly_amount, yearly_amount, custom_price_label
on public.pricing_plans for each row execute function mushavo_private.require_platform_usd();

-- Includes renewals and acceptance of any outstanding offer issued before the change.
drop trigger if exists platform_quote_usd on mushavo_private.billing_quotes;
create trigger platform_quote_usd before insert or update of currency, accepted_at, paid_at
on mushavo_private.billing_quotes for each row execute function mushavo_private.require_platform_usd();

drop trigger if exists platform_billing_payment_usd on mushavo_private.billing_payments;
create trigger platform_billing_payment_usd before insert or update of currency
on mushavo_private.billing_payments for each row execute function mushavo_private.require_platform_usd();

-- The existing currency guard continues to protect receipts on edit. Apply USD on creation only.
drop trigger if exists platform_receipt_usd on public.platform_payments;
create trigger platform_receipt_usd before insert
on public.platform_payments for each row execute function mushavo_private.require_platform_usd();
-- USD platform billing ends.

notify pgrst, 'reload schema';
commit;
