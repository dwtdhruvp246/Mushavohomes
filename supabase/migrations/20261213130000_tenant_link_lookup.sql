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
