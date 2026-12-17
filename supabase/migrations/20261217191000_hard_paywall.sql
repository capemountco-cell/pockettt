-- Hard paywall: the discovery feed is served only to signed-in accounts that
-- hold Pro, bought once for life. Payment runs through the pocket-checkout and
-- pocket-verify-purchase edge functions, which are the only callers able to
-- grant Pro (apply_subscription_state is service_role only, see
-- 20261217190000_lock_billing_rpcs.sql).

-- 1. Nobody may grant themselves Pro by writing their own profile row.
--    The client only ever updates avatar_url; the rest of the row is written by
--    SECURITY DEFINER functions.
revoke insert, update on table pocket.profiles from anon, authenticated;
grant update (display_name, avatar_url, bio, username, theme) on table pocket.profiles to authenticated;

-- 2. checkout_attempts held a policy open to every role (and IP addresses).
drop policy if exists "service writes attempts" on pocket.checkout_attempts;
revoke all on table pocket.checkout_attempts from anon, authenticated;
create policy "service writes attempts" on pocket.checkout_attempts
  for all to service_role using (true) with check (true);

-- 3. One row per Stripe Checkout session, written by the edge functions.
create table if not exists pocket.purchases (
  stripe_session_id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id text,
  product text not null default 'pro_lifetime',
  amount_cents integer,
  currency text,
  status text not null default 'open',
  stripe_customer_id text,
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists purchases_user_idx on pocket.purchases (user_id, created_at desc);
alter table pocket.purchases enable row level security;
revoke all on table pocket.purchases from anon, authenticated;
grant all on table pocket.purchases to service_role;

-- 4. Who has access.
create or replace function pocket.has_pro_access()
returns boolean
language sql
stable
security definer
set search_path to 'pocket', 'extensions'
as $$
  select auth.uid() is not null
     and exists (select 1 from pocket.profiles where id = auth.uid() and is_pro);
$$;
revoke execute on function pocket.has_pro_access() from public;
grant execute on function pocket.has_pro_access() to anon, authenticated, service_role;

-- 5. Enforce it on the feed itself, not just in the UI.
create or replace function pocket.get_discovery_queue(p_device_id text, p_limit integer default 25, p_exclude_ids uuid[] default '{}'::uuid[])
returns setof pocket.sites
language plpgsql
security definer
set search_path to 'pocket', 'extensions'
as $$
begin
  if not pocket.has_pro_access() then
    return;
  end if;
  return query
  select *
  from pocket.get_stumble_queue(
    p_device_id,
    true,
    coalesce(p_limit, 25),
    coalesce(p_exclude_ids, '{}'::uuid[]),
    '{}'::jsonb,
    '{}'::text[],
    false
  );
end;
$$;

-- The ungated function underneath is reachable only through the wrapper.
revoke execute on function pocket.get_stumble_queue(text, boolean, integer, uuid[], jsonb, text[], boolean) from public, anon, authenticated;
grant execute on function pocket.get_stumble_queue(text, boolean, integer, uuid[], jsonb, text[], boolean) to service_role;
