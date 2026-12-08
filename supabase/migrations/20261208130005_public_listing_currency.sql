-- The public listings page looks up only its selected market's configured currency.
-- Anonymous rows remain restricted by the existing active-country SELECT policy.
grant select (id, currency_code, archived_at) on table public.countries to anon;
