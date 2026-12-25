-- The hard paywall becomes a switch in the operator console, off by default.
--
-- The feed keeps enforcing it on the server: with the switch on, the rules of
-- 20261218090000 apply unchanged; with it off, anyone is served.

alter table pocket.app_settings
  add column if not exists hard_paywall_enabled boolean not null default false;

-- Public on purpose: the app has to know which front door to draw before
-- anyone has signed in. A missing settings row reads as on.
create or replace function pocket.paywall_enabled()
returns boolean
language sql
stable
security definer
set search_path to 'pocket', 'extensions'
as $$
  select coalesce((select hard_paywall_enabled from pocket.app_settings where id = 1), true);
$$;
revoke execute on function pocket.paywall_enabled() from public;
grant execute on function pocket.paywall_enabled() to anon, authenticated, service_role;

create or replace function pocket.admin_set_paywall(p_token uuid, p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path to 'pocket', 'extensions'
as $$
begin
  if not pocket.is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_enabled is null then raise exception 'invalid value'; end if;
  update pocket.app_settings
     set hard_paywall_enabled = p_enabled, updated_at = now()
   where id = 1;
  return p_enabled;
end;
$$;
revoke execute on function pocket.admin_set_paywall(uuid, boolean) from public;
grant execute on function pocket.admin_set_paywall(uuid, boolean) to anon, authenticated, service_role;

create or replace function pocket.get_discovery_queue(
  p_device_id text,
  p_limit integer default 25,
  p_exclude_ids uuid[] default '{}'::uuid[]
)
returns setof pocket.sites
language plpgsql
security definer
set search_path to 'pocket', 'extensions'
as $$
begin
  if pocket.paywall_enabled() and not pocket.has_pro_access() then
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
