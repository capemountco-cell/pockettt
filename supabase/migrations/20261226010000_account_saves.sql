-- Saves follow the account. They were copied to the account at sign-in but only
-- ever read back by device, so signing in on another device showed nothing.
-- Signed in, the collection is the account's; signed out, the device's.

-- Whose collection a call is about. An account id is not a device id: passing
-- someone else's as one gets nobody's collection.
create function pocket.save_owner(p_device_id text) returns text
    language sql stable security definer
    set search_path to 'pocket', 'extensions'
    as $$
  select case
    when auth.uid() is not null then auth.uid()::text
    when exists (select 1 from pocket.profiles p where p.id::text = p_device_id) then null
    else p_device_id
  end;
$$;
revoke all on function pocket.save_owner(text) from public, anon, authenticated;

create or replace function pocket.get_my_saved_ids(p_device_id text) returns table(site_id uuid)
    language sql security definer
    set search_path to 'pocket', 'extensions'
    as $$
  select ss.site_id from pocket.saved_sites ss
  where ss.device_id = (select pocket.save_owner(p_device_id));
$$;

create or replace function pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) returns setof pocket.sites
    language sql security definer
    set search_path to 'pocket', 'extensions'
    as $$
  select s.*
  from pocket.saved_sites sv
  join pocket.sites s on s.id = sv.site_id
  where sv.device_id = (select pocket.save_owner(p_device_id))
  order by sv.created_at desc
  offset greatest(coalesce(p_from, 0), 0)
  limit greatest(coalesce(p_limit, 50), 1);
$$;

create or replace function pocket.clear_saved_sites(p_device_id text) returns void
    language sql security definer
    set search_path to 'pocket', 'extensions'
    as $$
  delete from pocket.saved_sites where device_id = (select pocket.save_owner(p_device_id));
$$;

create or replace function pocket.toggle_save(p_device_id text, p_site_id uuid) returns boolean
    language plpgsql security definer
    set search_path to 'pocket', 'extensions'
    as $$
declare v_saved boolean; v_ws double precision; v_owner text := pocket.save_owner(p_device_id);
begin
  if v_owner is null then return false; end if;
  if exists (select 1 from saved_sites where device_id=v_owner and site_id=p_site_id) then
    delete from saved_sites where device_id=v_owner and site_id=p_site_id;
    v_saved := false;
  else
    insert into saved_sites(device_id, site_id) values (v_owner, p_site_id);
    v_saved := true;
  end if;
  insert into events(kind, site_id, device_id) values (case when v_saved then 'save' else 'unsave' end, p_site_id, p_device_id);
  if v_saved then
    select coalesce(foryou_weight_save,0.8) into v_ws from app_settings where id=1;
    perform apply_affinity_for_site(p_device_id, p_site_id, v_ws);
  end if;
  return v_saved;
end;
$$;

-- Moves rather than copies: a copy left on the device would bring a removed
-- save back at the next sign-in.
create or replace function pocket.merge_device_bookmarks_to_user(p_user_id uuid, p_device_id text) returns integer
    language plpgsql security definer
    set search_path to 'pocket', 'extensions'
    as $$
declare v_count integer := 0;
begin
  if p_user_id is null or p_device_id is null or length(p_device_id) = 0 then return 0; end if;
  if auth.uid() is not null and auth.uid() <> p_user_id then return 0; end if;
  if exists (select 1 from pocket.profiles p where p.id::text = p_device_id) then return 0; end if;
  insert into pocket.saved_sites (device_id, site_id, created_at)
    select p_user_id::text, ss.site_id, ss.created_at from pocket.saved_sites ss
    where ss.device_id = p_device_id
    on conflict do nothing;
  get diagnostics v_count = row_count;
  delete from pocket.saved_sites where device_id = p_device_id;
  update pocket.profiles set linked_device_id = p_device_id where id = p_user_id;
  return v_count;
end;
$$;
-- With no signed-in user it would accept any account id. The app only calls it
-- signed in; server functions run as the owner.
revoke all on function pocket.merge_device_bookmarks_to_user(uuid, text) from public, anon;
