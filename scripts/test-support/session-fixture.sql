-- Disposable, invented identities only. Existing tests set request.jwt.claim.sub.
-- Give each such account one matching password session. Explicit JWT claims
-- entirely replace that default so missing, stale and mismatched claims are testable.
create or replace function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb,
    jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.sub',true),''),
      'amr', jsonb_build_array(jsonb_build_object('method','password','timestamp',extract(epoch from now())::bigint))))
$$;
create table auth.sessions (
  id uuid primary key, user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz default now(), updated_at timestamptz default now(),
  refreshed_at timestamp, not_after timestamptz, user_agent text
);
create function auth.seed_test_session() returns trigger language plpgsql as $$
begin
  insert into auth.sessions(id,user_id) values(new.id,new.id);
  return new;
end;
$$;
create trigger seed_test_session after insert on auth.users for each row execute function auth.seed_test_session();
