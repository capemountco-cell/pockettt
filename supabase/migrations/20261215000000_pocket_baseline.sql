-- Baseline for the `pocket` schema: every table, function, policy, grant and
-- seed row the app needs, in a schema of its own so it can share a Supabase
-- project with unrelated apps without colliding with them.
--
-- Supersedes the three 20260819_* files that used to live here. They patched
-- objects in `public` that do not exist in this layout, and two of them both
-- redefined record_event under the same date prefix, so the one that sorted
-- last silently discarded the other's event names. Their changes are folded
-- in below, with record_event's allowlist made to match the EventKind union
-- in src/lib/discovery.ts again (see CLAUDE.md §5).
--
-- Generated with pg_dump from a database built by replaying the schema's full
-- history, then checked object-for-object against the live project. Apply it
-- to an empty project; it is not idempotent.
--
-- The schema must also be added to the project's exposed Data API schemas
-- (dashboard: Project Settings -> Data API), or every client call fails with
-- PGRST106. That setting is not reachable from SQL.

create extension if not exists vector with schema extensions;



SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

CREATE SCHEMA pocket;

CREATE TYPE pocket.moderation_status AS ENUM (
    'pending',
    'approved',
    'published',
    'rejected'
);

CREATE TYPE pocket.submission_destination AS ENUM (
    'stumble',
    'boost_only',
    'reader',
    'learn',
    'tv',
    'none'
);

CREATE FUNCTION pocket._paywall_variants_touch() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END;
$$;

CREATE FUNCTION pocket._set_boost_expires() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_days int;
begin
  if new.status = 'active' and new.expires_at is null then
    select coalesce(bt.duration_days, 7) into v_days
      from boost_tiers bt where bt.name = new.tier_name limit 1;
    new.expires_at := now() + make_interval(days => coalesce(v_days, 7));
  end if;
  return new;
end; $$;

CREATE FUNCTION pocket.activate_boost_on_site_live() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF (tg_op = 'INSERT' AND new.status = 'live')
     OR (tg_op = 'UPDATE' AND new.status = 'live' AND coalesce(old.status,'') <> 'live') THEN
    UPDATE boost_orders SET status = 'active'
      WHERE site_id = new.id AND status = 'paid';
    UPDATE sites s SET boosted = EXISTS (
      SELECT 1 FROM boost_orders bo WHERE bo.site_id = new.id AND bo.status = 'active'
    ) WHERE s.id = new.id;
  END IF;
  RETURN new;
END;
$$;

CREATE FUNCTION pocket.admin_add_banned(p_token uuid, p_domain text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare d text;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  d := lower(trim(p_domain));
  d := regexp_replace(d, '^https?://', '');
  d := regexp_replace(d, '^www\.', '');
  d := split_part(d, '/', 1);
  if d = '' then raise exception 'empty domain'; end if;
  insert into banned_domains(domain) values (d) on conflict (domain) do nothing;
  return true;
end; $$;

CREATE FUNCTION pocket.admin_add_donation(p_token uuid, p_amount_cents integer, p_name text, p_message text, p_created_at timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_amount_cents is null or p_amount_cents < 1 then raise exception 'invalid amount'; end if;
  insert into donations (amount_cents, currency, username, message, status, created_at)
  values (p_amount_cents, 'usd', nullif(trim(coalesce(p_name,'')),''), nullif(trim(coalesce(p_message,'')),''), 'completed', coalesce(p_created_at, now()));
end;
$$;

CREATE FUNCTION pocket.admin_apply_recategorization(p_token uuid, p_updates jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare e jsonb; v_count int := 0; v_id uuid; v_cat text; v_sec text[]; v_conf numeric;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  for e in select * from jsonb_array_elements(coalesce(p_updates,'[]'::jsonb)) loop
    begin
      v_id := (e->>'id')::uuid;
    exception when others then continue; end;
    v_cat := nullif(trim(coalesce(e->>'category','')), '');
    if v_cat is null then v_cat := 'other'; end if;
    v_sec := case
      when jsonb_typeof(e->'secondary_categories') = 'array'
        then array(select trim(both '"' from t::text) from jsonb_array_elements_text(e->'secondary_categories') t where trim(both '"' from t::text) <> '')
      else '{}'::text[]
    end;
    v_conf := case when (e ? 'confidence') then (e->>'confidence')::numeric else null end;
    update sites
      set category = v_cat,
          secondary_categories = coalesce(v_sec, '{}'::text[]),
          category_confidence = v_conf
      where id = v_id;
    if found then v_count := v_count + 1; end if;
  end loop;
  return jsonb_build_object('updated', v_count);
end;
$$;

CREATE FUNCTION pocket.admin_approve_submission(p_token uuid, p_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_url text; v_title text; v_is_embeddable boolean; v_device_id text;
  v_destination pocket.submission_destination;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update submissions
    set moderation_status = 'published',
        destination = case when destination = 'none' then 'stumble'::pocket.submission_destination else destination end
    where id = p_id
    returning url, title, is_embeddable, device_id, destination
    into v_url, v_title, v_is_embeddable, v_device_id, v_destination;
  if not found then return false; end if;
  if v_destination = 'stumble' and not exists (select 1 from sites where url = v_url) then
    insert into sites (url, title, status, is_adult, embeddable, submitted_by_device)
    values (v_url, coalesce(nullif(trim(v_title), ''), v_url), 'live', false, v_is_embeddable, v_device_id)
    on conflict (url) do nothing;
  end if;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_boost_dashboard(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return jsonb_build_object(
    'total_revenue_cents', (select coalesce(sum(amount_cents),0) from boost_orders where status <> 'refunded'),
    'orders', (select count(*) from boost_orders where status <> 'refunded'),
    'revenue_by_day', (select coalesce(jsonb_agg(jsonb_build_object('day', d, 'cents', c) order by d),'[]'::jsonb)
      from (select date(created_at) d, sum(amount_cents) c from boost_orders
            where status <> 'refunded' and created_at >= now() - interval '30 days' group by 1) z),
    'tier_stats', (select coalesce(jsonb_agg(jsonb_build_object('tier', tier_name, 'orders', cnt, 'revenue_cents', rev) order by rev desc),'[]'::jsonb)
      from (select coalesce(tier_name,'Custom') tier_name, count(*) cnt, sum(amount_cents) rev
            from boost_orders where status <> 'refunded' group by 1) t),
    'funnel', (
      select jsonb_build_object(
        'picker_views', (select count(*) from events where kind = 'boostfx_picker_viewed:'),
        'per_tier', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'tier', tier,
            'selections', sel,
            'checkouts', chk,
            'paid', pd,
            'select_to_checkout', case when sel > 0 then round((chk::numeric/sel)*100, 1) else 0 end,
            'checkout_to_paid', case when chk > 0 then round((pd::numeric/chk)*100, 1) else 0 end
          ) order by tier), '[]'::jsonb)
          from (
            select t.tier,
              (select count(*) from events where kind = 'boostfx_tier_selected:' || t.tier) sel,
              (select count(*) from events where kind = 'boostfx_checkout_started:' || t.tier) chk,
              (select count(*) from boost_orders where coalesce(tier_name,'Custom') = t.tier and status <> 'refunded') pd
            from (
              select distinct coalesce(tier_name, 'Custom') tier from boost_orders
              union select name from boost_tiers where active
              union select 'Custom'
            ) t
          ) z
        )
      )
    ),
    'links', (select coalesce(jsonb_agg(jsonb_build_object(
        'site_id', s.id, 'title', s.title, 'url', s.url, 'status', s.status, 'review_flags', s.review_flags, 'is_adult', s.is_adult,
        'revenue_cents', bo.rev, 'purchased', bo.purch, 'delivered', bo.deliv, 'boost_status', bo.last_status, 'order_id', bo.last_order,
        'likes', s.like_count, 'dislikes', s.dislike_count,
        'conversion', case when bo.deliv > 0 then round((s.like_count::numeric / bo.deliv) * 100, 2) else 0 end
      )), '[]'::jsonb)
      from (select site_id, sum(amount_cents) rev, sum(impressions_purchased) purch, sum(impressions_delivered) deliv,
              (array_agg(status order by created_at desc))[1] last_status, (array_agg(id order by created_at desc))[1] last_order
              from boost_orders where site_id is not null group by site_id) bo
      join sites s on s.id = bo.site_id));
end; $$;

CREATE FUNCTION pocket.admin_category_overview(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select jsonb_build_object(
    'total_live', (select count(*) from sites where status='live'),
    'unclassified', (select count(*) from sites where status='live' and (category is null or category='' or category='other')),
    'low_confidence', (select count(*) from sites where status='live' and category_confidence is not null and category_confidence < 0.5),
    'by_category', (
      select coalesce(jsonb_agg(jsonb_build_object('category', coalesce(nullif(category,''),'(none)'), 'count', c) order by c desc), '[]'::jsonb)
      from (select category, count(*) c from sites where status='live' group by category) z
    )
  ) into v;
  return v;
end;
$$;

CREATE FUNCTION pocket.admin_delete_boost_tier(p_token uuid, p_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  delete from boost_tiers where id = p_id;
end; $$;

CREATE FUNCTION pocket.admin_delete_paywall_variant(p_token uuid, p_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  DELETE FROM pocket.paywall_variants WHERE id = p_id;
END;
$$;

CREATE FUNCTION pocket.admin_delete_site(p_token uuid, p_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  delete from sites where id=p_id;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_delete_whats_new(p_token uuid, p_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  DELETE FROM whats_new_posts WHERE id = p_id;
END;
$$;

CREATE FUNCTION pocket.admin_duplicate_paywall_variant(p_token uuid, p_id uuid, p_new_key text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_src record; v_new uuid;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT * INTO v_src FROM pocket.paywall_variants WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'not_found'; END IF;
  INSERT INTO pocket.paywall_variants
    (key, name, enabled, weight, trial_days, background_image_url, headline, subhead, benefits, plans, sort)
  VALUES
    (p_new_key, v_src.name || ' (copy)', false, 0, v_src.trial_days, v_src.background_image_url,
     v_src.headline, v_src.subhead, v_src.benefits, v_src.plans, v_src.sort + 1)
  RETURNING id INTO v_new;
  RETURN v_new;
END;
$$;

CREATE FUNCTION pocket.admin_engagement_report(p_token uuid, p_limit integer DEFAULT 50) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_boosts jsonb; v_promos jsonb; v_neg numeric;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT COALESCE(promo_negative_multiplier, 1.75) INTO v_neg FROM app_settings WHERE id=1;
  SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) INTO v_boosts FROM (
    SELECT jsonb_build_object(
      'order_id', bo.id,
      'site_id', s.id,
      'title', COALESCE(s.title, s.url),
      'url', s.url,
      'is_promotional', COALESCE(s.is_promotional, false),
      'status', bo.status,
      'purchased', bo.impressions_purchased,
      'delivered', bo.impressions_delivered,
      'remaining', GREATEST(bo.impressions_purchased - bo.impressions_delivered, 0),
      'downvotes', COALESCE(bo.downvote_count, 0),
      'killed', (bo.status = 'killed'),
      'killed_at', bo.killed_at,
      'created_at', bo.created_at
    ) AS row
    FROM boost_orders bo
    JOIN sites s ON s.id = bo.site_id
    WHERE bo.status IN ('active','exhausted','killed')
    ORDER BY (CASE WHEN bo.status='active' THEN 0 WHEN bo.status='killed' THEN 1 ELSE 2 END),
             bo.created_at DESC
    LIMIT GREATEST(COALESCE(p_limit,50), 1)
  ) z;
  SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) INTO v_promos FROM (
    SELECT jsonb_build_object(
      'site_id', s.id,
      'title', COALESCE(s.title, s.url),
      'url', s.url,
      'like_count', s.like_count,
      'dislike_count', s.dislike_count,
      'effective_negative_multiplier', v_neg,
      'detected_at', s.promo_detected_at
    ) AS row
    FROM sites s
    WHERE COALESCE(s.is_promotional, false) = true
    ORDER BY s.dislike_count DESC, s.created_at DESC
    LIMIT GREATEST(COALESCE(p_limit,50), 1)
  ) y;
  RETURN jsonb_build_object('boosts', v_boosts, 'promo_sites', v_promos, 'negative_multiplier', v_neg);
END;
$$;

CREATE FUNCTION pocket.admin_export_sites(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at), '[]'::jsonb) into v from sites s;
  return v;
end; $$;

CREATE FUNCTION pocket.admin_feature_usage(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  with k as (
    select kind,
      count(*)::bigint as total,
      count(*) filter (where created_at >= now() - interval '7 days')::bigint as last_7d,
      count(*) filter (where created_at >= now() - interval '30 days')::bigint as last_30d,
      count(distinct device_id) filter (where device_id is not null)::bigint as unique_devices
    from events
    group by kind
  )
  select jsonb_build_object(
    'features', coalesce(jsonb_agg(jsonb_build_object(
      'kind', kind, 'total', total, 'last_7d', last_7d, 'last_30d', last_30d, 'unique_devices', unique_devices
    ) order by total desc), '[]'::jsonb),
    'total_events', (select count(*) from events),
    'total_events_30d', (select count(*) from events where created_at >= now() - interval '30 days'),
    'unique_devices_30d', (select count(distinct device_id) from events where device_id is not null and created_at >= now() - interval '30 days')
  ) into v from k;
  return v;
end;
$$;

CREATE FUNCTION pocket.admin_foryou_overview(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select jsonb_build_object(
    'affinity_rows', (select count(*) from user_category_affinity),
    'devices', (select count(distinct device_id) from user_category_affinity),
    'dwell_events', (select count(*) from events where kind = 'dwell'),
    'top_categories', (select coalesce(jsonb_agg(t), '[]'::jsonb) from (
        select category, round(sum(score)::numeric, 2) as total_score, count(*) as device_count
        from user_category_affinity group by category order by sum(score) desc limit 12) t)
  ) into v;
  return v;
end; $$;

CREATE FUNCTION pocket.admin_get_account_stats(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_total integer;
  v_total_pro integer;
  v_last_7d integer;
  v_last_30d integer;
  v_breakdown jsonb;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT count(*) INTO v_total FROM pocket.profiles;
  SELECT count(*) INTO v_total_pro FROM pocket.profiles
    WHERE is_pro = true OR sub_status IN ('trialing','active');
  SELECT count(*) INTO v_last_7d FROM pocket.profiles WHERE created_at >= now() - interval '7 days';
  SELECT count(*) INTO v_last_30d FROM pocket.profiles WHERE created_at >= now() - interval '30 days';
  SELECT COALESCE(jsonb_object_agg(method, c), '{}'::jsonb) INTO v_breakdown FROM (
    SELECT COALESCE(NULLIF(signup_method, ''), 'unknown') AS method, count(*) AS c
    FROM pocket.profiles
    GROUP BY 1
  ) t;
  RETURN jsonb_build_object(
    'total', COALESCE(v_total,0),
    'total_pro', COALESCE(v_total_pro,0),
    'last_7d', COALESCE(v_last_7d,0),
    'last_30d', COALESCE(v_last_30d,0),
    'by_method', v_breakdown
  );
END;
$$;

CREATE FUNCTION pocket.admin_get_billing_config(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v jsonb;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT jsonb_build_object(
    'pro_monthly_price_id', pro_monthly_price_id,
    'pro_yearly_price_id', pro_yearly_price_id,
    'pro_weekly_price_id', pro_weekly_price_id,
    'stripe_mode', stripe_mode,
    'webhook_endpoint_id', webhook_endpoint_id,
    'webhook_url', webhook_url,
    'webhook_secret_set', (webhook_secret IS NOT NULL AND length(webhook_secret) > 0),
    'webhook_updated_at', webhook_updated_at,
    'updated_at', updated_at
  ) INTO v FROM pocket.billing_config WHERE id = 1;
  RETURN v;
END; $$;

CREATE FUNCTION pocket.admin_get_boost_settings(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN (SELECT jsonb_build_object(
    'boost_mode', boost_mode,
    'boost_custom_cents_per_view', boost_custom_cents_per_view,
    'boost_custom_min_cents', boost_custom_min_cents,
    'boost_weight_default', boost_weight_default,
    'boost_widen_delivery', boost_widen_delivery,
    'splash_enabled', splash_enabled,
    'first_visit_paywall_enabled', first_visit_paywall_enabled,
    'tiers', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id',id,'name',name,'price_cents',price_cents,'impressions',impressions,'active',active,'sort',sort,'duration_days',duration_days
      ) ORDER BY sort), '[]'::jsonb) FROM boost_tiers)
  ) FROM app_settings WHERE id=1);
END; $$;

CREATE FUNCTION pocket.admin_get_engagement_config(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v jsonb;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT jsonb_build_object(
    'boost_downvote_decay', COALESCE(boost_downvote_decay, 0.5),
    'boost_kill_downvotes', COALESCE(boost_kill_downvotes, 3),
    'promo_boost_downvote_decay', COALESCE(promo_boost_downvote_decay, 0.7),
    'promo_boost_kill_downvotes', COALESCE(promo_boost_kill_downvotes, 2),
    'promo_negative_multiplier', COALESCE(promo_negative_multiplier, 1.75),
    'promo_flat_penalty', COALESCE(promo_flat_penalty, 0),
    'boost_kill_refund', COALESCE(boost_kill_refund, false)
  ) INTO v FROM app_settings WHERE id = 1;
  RETURN v;
END;
$$;

CREATE FUNCTION pocket.admin_get_foryou_config(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select to_jsonb(s) into v
  from (select foryou_weight_save, foryou_weight_like, foryou_weight_visit, foryou_weight_dislike,
               foryou_dwell_bounce_seconds, foryou_dwell_engaged_seconds, foryou_dwell_bounce_weight,
               foryou_dwell_short_weight, foryou_dwell_engaged_weight, foryou_dwell_max_seconds,
               foryou_halflife_days, foryou_affinity_scale, foryou_exploration_pct
        from app_settings where id = 1) s;
  return v;
end; $$;

CREATE FUNCTION pocket.admin_get_moderation(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_pending integer;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select count(*) into v_pending
    from submissions
    where moderation_status = 'pending' and destination is not null;
  return jsonb_build_object(
    'submission_mode', (select submission_mode from app_settings where id = 1),
    'api_health', coalesce((select moderation_api_health from app_settings where id = 1), '{}'::jsonb),
    'pending_count', coalesce(v_pending, 0)
  );
end;
$$;

CREATE FUNCTION pocket.admin_get_profile_billing(p_token uuid, p_email text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_uid uuid;
  v_email text;
  v_cust text;
  v_pro boolean;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT id, email INTO v_uid, v_email FROM auth.users WHERE lower(email) = lower(p_email) LIMIT 1;
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'user_not_found');
  END IF;
  SELECT stripe_customer_id, COALESCE(is_pro, false) INTO v_cust, v_pro
    FROM pocket.profiles WHERE id = v_uid;
  RETURN jsonb_build_object(
    'ok', true,
    'user_id', v_uid,
    'email', v_email,
    'stripe_customer_id', v_cust,
    'is_pro', COALESCE(v_pro, false)
  );
END;
$$;

CREATE FUNCTION pocket.admin_get_promo_config(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare r record;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select promo_gate_enabled, promo_signal_threshold, promo_fail_open, promo_allowlist, promo_signal_groups
    into r from app_settings where id=1;
  return jsonb_build_object(
    'enabled', coalesce(r.promo_gate_enabled, true),
    'threshold', coalesce(r.promo_signal_threshold, 2),
    'fail_open', coalesce(r.promo_fail_open, true),
    'allowlist', coalesce(to_jsonb(r.promo_allowlist), '[]'::jsonb),
    'groups', coalesce(r.promo_signal_groups, '[]'::jsonb)
  );
end; $$;

CREATE FUNCTION pocket.admin_get_rotation_config(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return jsonb_build_object(
    'hide_dislike_min', (select rot_hide_dislike_min from app_settings where id=1),
    'hide_dislike_ratio', (select rot_hide_dislike_ratio from app_settings where id=1),
    'like_boost_divisor', (select rot_like_boost_divisor from app_settings where id=1)
  );
end; $$;

CREATE FUNCTION pocket.admin_get_settings(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v jsonb; v_keys jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select gemini_keys into v_keys from app_settings where id=1;
  select jsonb_agg(jsonb_build_object(
    'id', e->>'id',
    'enabled', coalesce((e->>'enabled')::boolean, true),
    'status', coalesce(e->>'status','unknown'),
    'has_key', (coalesce(e->>'key','') <> ''),
    'masked', case when coalesce(e->>'key','')='' then '' else '••••••'|| right(e->>'key',4) end
  )) into v from jsonb_array_elements(coalesce(v_keys,'[]'::jsonb)) e;
  return jsonb_build_object(
    'gemini_keys', coalesce(v,'[]'::jsonb),
    'public_feed_limit', (select public_feed_limit from app_settings where id=1),
    'submission_mode', (select submission_mode from app_settings where id=1),
    'donations_enabled', (select donations_enabled from app_settings where id=1),
    'donation_goal_cents', (select donation_goal_cents from app_settings where id=1),
    'donation_preset_1_cents', (select donation_preset_1_cents from app_settings where id=1),
    'donation_preset_2_cents', (select donation_preset_2_cents from app_settings where id=1),
    'give_interstitial_enabled', (select give_interstitial_enabled from app_settings where id=1),
    'embed_timeout_ms', (select embed_timeout_ms from app_settings where id=1),
    'donation_bg_mobile_url', (select donation_bg_mobile_url from app_settings where id=1),
    'donation_bg_desktop_url', (select donation_bg_desktop_url from app_settings where id=1),
    'notfound_bg_url', (select notfound_bg_url from app_settings where id=1)
  );
end; $$;

CREATE FUNCTION pocket.admin_get_stats(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare result jsonb;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  result := jsonb_build_object(
    'totals', (select jsonb_build_object(
        'total_sites', count(*),
        'live_sites', count(*) filter (where status='live'),
        'pending_sites', count(*) filter (where status='pending'),
        'rejected_sites', count(*) filter (where status='rejected'),
        'total_likes', coalesce(sum(like_count),0),
        'total_dislikes', coalesce(sum(dislike_count),0)
      ) from sites),
    'total_saves', (select count(*) from saved_sites ss
        where exists (select 1 from sites s where s.id = ss.site_id)),
    'unique_devices', (select count(distinct device_id) from events
        where device_id is not null
          and (site_id is null or exists (select 1 from sites s where s.id = events.site_id))),
    'reaction_events_30d', (select count(*) from events
        where kind in ('like','dislike') and created_at >= now() - interval '30 days'
          and (site_id is null or exists (select 1 from sites s where s.id = events.site_id))),
    'stumbles_30d', (select count(*) from events
        where kind='stumble' and created_at >= now() - interval '30 days'
          and (site_id is null or exists (select 1 from sites s where s.id = events.site_id))),
    'embed_blocks_30d', (select count(*) from events
        where kind='embed_block' and created_at >= now() - interval '30 days'
          and (site_id is null or exists (select 1 from sites s where s.id = events.site_id))),
    'daily', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'day', d::date, 'likes', coalesce(l.cnt,0), 'dislikes', coalesce(dk.cnt,0),
        'saves', coalesce(sv.cnt,0), 'stumbles', coalesce(st.cnt,0)) order by d), '[]'::jsonb)
      from generate_series((current_date - 29), current_date, interval '1 day') d
      left join (select date(e.created_at) dt, count(*) cnt from events e
                 where e.kind='like'
                   and (e.site_id is null or exists (select 1 from sites s where s.id = e.site_id))
                 group by 1) l on l.dt=d::date
      left join (select date(e.created_at) dt, count(*) cnt from events e
                 where e.kind='dislike'
                   and (e.site_id is null or exists (select 1 from sites s where s.id = e.site_id))
                 group by 1) dk on dk.dt=d::date
      left join (select date(e.created_at) dt, count(*) cnt from events e
                 where e.kind='save'
                   and (e.site_id is null or exists (select 1 from sites s where s.id = e.site_id))
                 group by 1) sv on sv.dt=d::date
      left join (select date(e.created_at) dt, count(*) cnt from events e
                 where e.kind='stumble'
                   and (e.site_id is null or exists (select 1 from sites s where s.id = e.site_id))
                 group by 1) st on st.dt=d::date
    ),
    'by_category', (
      select coalesce(jsonb_agg(jsonb_build_object('category', coalesce(category,'uncategorized'),
        'site_count', c, 'likes', lk, 'dislikes', dk) order by c desc), '[]'::jsonb)
      from (select category, count(*) c, coalesce(sum(like_count),0) lk, coalesce(sum(dislike_count),0) dk
            from sites where status='live' group by category) z
    ),
    'top_liked', (select coalesce(jsonb_agg(jsonb_build_object('id',id,'title',title,'url',url,
        'like_count',like_count,'dislike_count',dislike_count) order by like_count desc), '[]'::jsonb)
      from (select id,title,url,like_count,dislike_count from sites order by like_count desc limit 10) a),
    'top_disliked', (select coalesce(jsonb_agg(jsonb_build_object('id',id,'title',title,'url',url,
        'like_count',like_count,'dislike_count',dislike_count) order by dislike_count desc), '[]'::jsonb)
      from (select id,title,url,like_count,dislike_count from sites order by dislike_count desc limit 10) b),
    'top_embed_blocked', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'title', s.title, 'url', s.url, 'block_count', z.c
      ) order by z.c desc), '[]'::jsonb)
      from (
        select site_id, count(*) c
        from events
        where kind='embed_block' and site_id is not null
          and created_at >= now() - interval '30 days'
        group by site_id
        order by c desc
        limit 20
      ) z
      join sites s on s.id = z.site_id
    )
  );
  return result;
end;
$$;

SET default_tablespace = '';

SET default_table_access_method = heap;

CREATE TABLE pocket.tm_campaign_config (
    id integer NOT NULL,
    published boolean DEFAULT false NOT NULL,
    evidence_cards_visible boolean DEFAULT true NOT NULL,
    donation_source text DEFAULT 'tm-letter'::text NOT NULL,
    receiving_entity text DEFAULT ''::text NOT NULL,
    tax_status text DEFAULT ''::text NOT NULL,
    fund_purpose text DEFAULT ''::text NOT NULL,
    unused_funds_policy text DEFAULT ''::text NOT NULL,
    letter_version text DEFAULT '2026-07-18'::text NOT NULL,
    consent_version text DEFAULT '2026-07-18'::text NOT NULL,
    public_list_enabled boolean DEFAULT false NOT NULL,
    redacted_correspondence_visible boolean DEFAULT false NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT tm_campaign_config_id_check CHECK ((id = 1))
);

CREATE FUNCTION pocket.admin_get_tm_campaign(p_token uuid) RETURNS pocket.tm_campaign_config
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v pocket.tm_campaign_config;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT * INTO v FROM pocket.tm_campaign_config WHERE id = 1;
  RETURN v;
END;
$$;

CREATE FUNCTION pocket.admin_import_sites(p_token uuid, p_rows jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare e jsonb; v_count int := 0; v_url text;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  for e in select * from jsonb_array_elements(coalesce(p_rows,'[]'::jsonb)) loop
    v_url := nullif(trim(e->>'url'),'');
    if v_url is null then continue; end if;
    insert into sites (url, title, description, category, og_image, status, is_adult, like_count, dislike_count, embeddable)
    values (
      v_url,
      coalesce(nullif(e->>'title',''), v_url),
      coalesce(e->>'description',''),
      coalesce(nullif(e->>'category',''),'other'),
      nullif(e->>'og_image',''),
      coalesce(nullif(e->>'status',''),'live'),
      coalesce((e->>'is_adult')::boolean, false),
      coalesce((e->>'like_count')::int, 0),
      coalesce((e->>'dislike_count')::int, 0),
      case when (e->>'embeddable') in ('true','false') then (e->>'embeddable')::boolean else null end
    )
    on conflict (url) do update set
      title = excluded.title,
      description = excluded.description,
      category = excluded.category,
      og_image = excluded.og_image,
      status = excluded.status,
      is_adult = excluded.is_adult,
      like_count = excluded.like_count,
      dislike_count = excluded.dislike_count,
      embeddable = excluded.embeddable;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('restored', v_count);
end; $$;

CREATE TABLE pocket.banned_domains (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    domain text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE FUNCTION pocket.admin_list_banned(p_token uuid) RETURNS SETOF pocket.banned_domains
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query select * from banned_domains order by domain asc;
end; $$;

CREATE TABLE pocket.donations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    amount_cents integer NOT NULL,
    currency text DEFAULT 'usd'::text NOT NULL,
    username text,
    message text,
    status text DEFAULT 'completed'::text NOT NULL,
    stripe_session_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT donations_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'completed'::text])))
);

CREATE FUNCTION pocket.admin_list_donations(p_token uuid, p_limit integer DEFAULT 200) RETURNS SETOF pocket.donations
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query select * from donations where status='completed' order by created_at desc limit greatest(coalesce(p_limit,200),1);
end;
$$;

CREATE FUNCTION pocket.admin_list_feedback(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(row ORDER BY (row->>'created_at') DESC), '[]'::jsonb)
    FROM (
      SELECT jsonb_build_object(
        'id', id,
        'kind', kind,
        'message', message,
        'email', email,
        'device_id', device_id,
        'created_at', created_at
      ) AS row
      FROM feedback
    ) s
  );
END;
$$;

CREATE FUNCTION pocket.admin_list_paywall_variants(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', id, 'key', key, 'name', name, 'enabled', enabled, 'weight', weight,
      'trial_days', trial_days, 'background_image_url', background_image_url,
      'headline', headline, 'subhead', subhead, 'benefits', benefits, 'plans', plans,
      'sort', sort, 'updated_at', updated_at
    ) ORDER BY sort, created_at), '[]'::jsonb) FROM pocket.paywall_variants
  );
END;
$$;

CREATE TABLE pocket.submissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    url text NOT NULL,
    device_id text,
    verdict text,
    reason text,
    category text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    submitted_by uuid,
    destination pocket.submission_destination,
    classification_reason text,
    is_embeddable boolean,
    dominant_color text,
    title text,
    author text,
    feed_url text,
    boosted boolean DEFAULT false NOT NULL,
    moderation_status pocket.moderation_status DEFAULT 'pending'::pocket.moderation_status NOT NULL
);

CREATE FUNCTION pocket.admin_list_pending_submissions(p_token uuid, p_limit integer DEFAULT 200) RETURNS SETOF pocket.submissions
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query
    select * from submissions
    where moderation_status = 'pending' and destination is not null
    order by created_at desc
    limit greatest(coalesce(p_limit, 200), 1);
end;
$$;

CREATE FUNCTION pocket.admin_list_petition_signatures(p_token uuid, p_status text DEFAULT NULL::text, p_limit integer DEFAULT 100, p_offset integer DEFAULT 0) RETURNS TABLE(id uuid, public_name text, name_hidden boolean, status text, letter_version text, source text, created_at timestamp with time zone, verified_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN QUERY
    SELECT s.id, s.public_name, s.name_hidden, s.status, s.letter_version, s.source, s.created_at, s.verified_at
    FROM pocket.petition_signatures s
    WHERE p_status IS NULL OR s.status = p_status
    ORDER BY s.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500)
    OFFSET GREATEST(COALESCE(p_offset, 0), 0);
END;
$$;

CREATE TABLE pocket.sites (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    url text NOT NULL,
    title text NOT NULL,
    description text,
    category text,
    og_image text,
    status text DEFAULT 'live'::text NOT NULL,
    is_adult boolean DEFAULT false NOT NULL,
    like_count integer DEFAULT 0 NOT NULL,
    dislike_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    embeddable boolean,
    secondary_categories text[] DEFAULT '{}'::text[] NOT NULL,
    category_confidence numeric,
    boosted boolean DEFAULT false NOT NULL,
    submitted_by_device text,
    review_flags text,
    tags text[] DEFAULT '{}'::text[] NOT NULL,
    spam_report_count integer DEFAULT 0 NOT NULL,
    mood jsonb DEFAULT '{}'::jsonb NOT NULL,
    is_promotional boolean DEFAULT false NOT NULL,
    promo_group text,
    promo_signals text[] DEFAULT '{}'::text[] NOT NULL,
    promo_detected_at timestamp with time zone,
    embed_checked_at timestamp with time zone,
    embed_block_reason text,
    final_url text,
    og_title text,
    og_description text,
    favicon_url text,
    embedding extensions.vector(1536),
    embedded_at timestamp with time zone,
    CONSTRAINT sites_status_check CHECK ((status = ANY (ARRAY['live'::text, 'pending'::text, 'rejected'::text])))
);

CREATE FUNCTION pocket.admin_list_sites(p_token uuid, p_search text DEFAULT NULL::text, p_status text DEFAULT NULL::text) RETURNS SETOF pocket.sites
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query
    select * from sites
    where (p_status is null or status = p_status)
      and (p_search is null or title ilike '%'||p_search||'%' or url ilike '%'||p_search||'%')
    order by created_at desc;
end;
$$;

CREATE FUNCTION pocket.admin_list_spam_sites(p_token uuid) RETURNS SETOF pocket.sites
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query
    select * from sites
    where spam_report_count > 0
    order by spam_report_count desc, created_at desc;
end;
$$;

CREATE FUNCTION pocket.admin_list_submissions(p_token uuid, p_limit integer DEFAULT 100) RETURNS SETOF pocket.submissions
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query select * from submissions order by created_at desc limit greatest(coalesce(p_limit,100),1);
end;
$$;

CREATE FUNCTION pocket.admin_list_whats_new(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN (
    SELECT COALESCE(jsonb_agg(row ORDER BY (row->>'created_at') DESC), '[]'::jsonb)
    FROM (
      SELECT jsonb_build_object(
        'id', id,
        'title', title,
        'body_html', body_html,
        'published', published,
        'created_at', created_at,
        'reaction_total', (SELECT count(*) FROM whats_new_reactions r WHERE r.post_id = whats_new_posts.id)
      ) AS row
      FROM whats_new_posts
    ) s
  );
END;
$$;

CREATE FUNCTION pocket.admin_mark_boost_refunded(p_token uuid, p_order_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update boost_orders set status = 'refunded' where id = p_order_id;
  update sites s set boosted = exists (
    select 1 from boost_orders bo where bo.site_id = s.id and bo.status = 'active'
  ) where s.id = (select site_id from boost_orders where id = p_order_id);
end; $$;

CREATE FUNCTION pocket.admin_password_exists() RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select admin_password_hash is not null from app_settings where id=1;
$$;

CREATE FUNCTION pocket.admin_paywall_results(p_token uuid, p_since timestamp with time zone) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_since timestamptz := COALESCE(p_since, '1970-01-01'::timestamptz);
  v_result jsonb;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN
    RAISE EXCEPTION 'unauthorized';
  END IF;
  WITH
  ev AS (
    SELECT
      split_part(kind, ':', 1) AS k,
      substring(kind from position(':' in kind) + 1) AS variant_key
    FROM pocket.events
    WHERE created_at >= v_since
      AND (
        kind LIKE 'paywall_impression:%'
        OR kind LIKE 'paywall_checkout_started:%'
        OR kind LIKE 'paywall_subscription_started:%'
      )
  ),
  ev_agg AS (
    SELECT
      variant_key,
      COUNT(*) FILTER (WHERE k = 'paywall_impression') AS impressions,
      COUNT(*) FILTER (WHERE k = 'paywall_checkout_started') AS subscribe_starts,
      COUNT(*) FILTER (WHERE k = 'paywall_subscription_started') AS event_subs_started
    FROM ev
    WHERE variant_key IS NOT NULL AND variant_key <> ''
    GROUP BY variant_key
  ),
  prof AS (
    SELECT
      assigned_variant AS variant_key,
      plan,
      sub_status,
      pro_since
    FROM pocket.profiles
    WHERE assigned_variant IS NOT NULL
      AND pro_since IS NOT NULL
      AND pro_since >= v_since
  ),
  prof_agg AS (
    SELECT
      variant_key,
      COUNT(*) AS trials_started,
      COUNT(*) FILTER (WHERE sub_status = 'active') AS paid_conversions,
      jsonb_object_agg(COALESCE(plan, 'unknown'), c) AS plan_mix
    FROM (
      SELECT variant_key, plan, sub_status, COUNT(*) OVER (PARTITION BY variant_key, plan) AS c
      FROM prof
    ) x
    GROUP BY variant_key
  ),
  prof_plan AS (
    SELECT variant_key, COALESCE(plan, 'unknown') AS plan, COUNT(*) AS c
    FROM prof
    GROUP BY variant_key, COALESCE(plan, 'unknown')
  ),
  prof_plan_obj AS (
    SELECT variant_key, jsonb_object_agg(plan, c) AS plan_mix
    FROM prof_plan
    GROUP BY variant_key
  ),
  prof_summary AS (
    SELECT
      variant_key,
      COUNT(*) AS trials_started,
      COUNT(*) FILTER (WHERE sub_status = 'active') AS paid_conversions
    FROM prof
    GROUP BY variant_key
  )
  SELECT jsonb_build_object(
    'since', v_since,
    'now', now(),
    'variants', COALESCE(jsonb_agg(jsonb_build_object(
      'id', v.id,
      'key', v.key,
      'name', v.name,
      'enabled', v.enabled,
      'weight', v.weight,
      'trial_days', v.trial_days,
      'plans', v.plans,
      'impressions', COALESCE(ea.impressions, 0),
      'subscribe_starts', COALESCE(ea.subscribe_starts, 0),
      'event_subs_started', COALESCE(ea.event_subs_started, 0),
      'trials_started', COALESCE(ps.trials_started, 0),
      'paid_conversions', COALESCE(ps.paid_conversions, 0),
      'plan_mix', COALESCE(pp.plan_mix, '{}'::jsonb)
    ) ORDER BY v.sort, v.name), '[]'::jsonb)
  )
  INTO v_result
  FROM pocket.paywall_variants v
  LEFT JOIN ev_agg ea ON ea.variant_key = v.key
  LEFT JOIN prof_summary ps ON ps.variant_key = v.key
  LEFT JOIN prof_plan_obj pp ON pp.variant_key = v.key;
  RETURN v_result;
END;
$$;

CREATE FUNCTION pocket.admin_petition_stats(p_token uuid) RETURNS TABLE(pending integer, verified integer, rejected integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN QUERY SELECT
    COUNT(*) FILTER (WHERE status = 'pending')::integer,
    COUNT(*) FILTER (WHERE status = 'verified')::integer,
    COUNT(*) FILTER (WHERE status = 'rejected')::integer
  FROM pocket.petition_signatures;
END;
$$;

CREATE FUNCTION pocket.admin_pin_exists() RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select pin_hash is not null from app_settings where id = 1;
$$;

CREATE FUNCTION pocket.admin_purge_orphaned_data(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_events int := 0;
  v_interactions int := 0;
  v_saved int := 0;
  v_affinity int := 0;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  delete from pocket.events e
    where e.site_id is not null
      and not exists (select 1 from pocket.sites s where s.id = e.site_id);
  get diagnostics v_events = row_count;
  delete from pocket.interactions i
    where not exists (select 1 from pocket.sites s where s.id = i.site_id);
  get diagnostics v_interactions = row_count;
  delete from pocket.saved_sites ss
    where not exists (select 1 from pocket.sites s where s.id = ss.site_id);
  get diagnostics v_saved = row_count;
  delete from pocket.user_category_affinity ua
    where not exists (
      select 1 from pocket.sites s
       where s.status = 'live'
         and (s.category = ua.category or ua.category = any(coalesce(s.secondary_categories, '{}'::text[])))
    );
  get diagnostics v_affinity = row_count;
  return jsonb_build_object(
    'ok', true,
    'events_deleted', v_events,
    'interactions_deleted', v_interactions,
    'saved_sites_deleted', v_saved,
    'affinity_rows_deleted', v_affinity
  );
end;
$$;

CREATE FUNCTION pocket.admin_recalculate_stats(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_updated int := 0;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  with reactions as (
    select
      e.site_id,
      e.device_id,
      (array_agg(e.kind order by e.created_at desc))[1] as last_kind
    from pocket.events e
    where e.site_id is not null
      and e.kind in ('like','dislike')
      and e.device_id is not null
    group by e.site_id, e.device_id
  ), agg as (
    select
      site_id,
      count(*) filter (where last_kind='like')    as likes,
      count(*) filter (where last_kind='dislike') as dislikes
    from reactions
    group by site_id
  )
  update pocket.sites s
     set like_count    = coalesce(a.likes, 0),
         dislike_count = coalesce(a.dislikes, 0)
    from (
      select s2.id as site_id,
             coalesce(a.likes, 0)    as likes,
             coalesce(a.dislikes, 0) as dislikes
        from pocket.sites s2
        left join agg a on a.site_id = s2.id
    ) a
   where s.id = a.site_id
     and (s.like_count is distinct from a.likes or s.dislike_count is distinct from a.dislikes);
  get diagnostics v_updated = row_count;
  return jsonb_build_object('ok', true, 'sites_updated', v_updated);
end;
$$;

CREATE FUNCTION pocket.admin_recategorize_candidates(p_token uuid, p_limit integer DEFAULT 200, p_only_other boolean DEFAULT true) RETURNS SETOF pocket.sites
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return query
    select * from sites
    where status = 'live'
      and (
        (p_only_other and (category is null or category = '' or category = 'other'))
        or (not p_only_other)
      )
    order by created_at desc
    limit greatest(coalesce(p_limit,200),1);
end;
$$;

CREATE FUNCTION pocket.admin_reject_submission(p_token uuid, p_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update submissions
    set moderation_status = 'rejected', classification_reason = 'admin: rejected in manual review'
    where id = p_id;
  return found;
end;
$$;

CREATE FUNCTION pocket.admin_remove_banned(p_token uuid, p_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  delete from banned_domains where id=p_id;
  return true;
end; $$;

CREATE FUNCTION pocket.admin_set_donate_menu_item_enabled(p_token uuid, p_enabled boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE app_settings
     SET donate_menu_item_enabled = COALESCE(p_enabled, donate_menu_item_enabled),
         updated_at = now()
   WHERE id = 1;
  RETURN true;
END;
$$;

CREATE FUNCTION pocket.admin_set_donation_bg(p_token uuid, p_variant text, p_url text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_variant = 'mobile' then
    update app_settings set donation_bg_mobile_url = nullif(p_url, '') where id = 1;
  elsif p_variant = 'desktop' then
    update app_settings set donation_bg_desktop_url = nullif(p_url, '') where id = 1;
  elsif p_variant = 'notfound' then
    update app_settings set notfound_bg_url = nullif(p_url, '') where id = 1;
  else
    raise exception 'invalid_variant';
  end if;
end; $$;

CREATE FUNCTION pocket.admin_set_embed_timeout(p_token uuid, p_ms integer) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_ms is null then raise exception 'embed timeout required'; end if;
  update app_settings
    set embed_timeout_ms = least(greatest(p_ms, 1000), 30000),
        updated_at = now()
  where id = 1;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_set_give_interstitial(p_token uuid, p_enabled boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update app_settings set give_interstitial_enabled = coalesce(p_enabled, give_interstitial_enabled), updated_at = now() where id=1;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_set_petition_name_hidden(p_token uuid, p_id uuid, p_hidden boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE pocket.petition_signatures SET name_hidden = p_hidden WHERE id = p_id;
  RETURN FOUND;
END;
$$;

CREATE FUNCTION pocket.admin_set_petition_status(p_token uuid, p_id uuid, p_status text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_status NOT IN ('pending', 'verified', 'rejected') THEN RAISE EXCEPTION 'bad_status'; END IF;
  UPDATE pocket.petition_signatures SET status = p_status WHERE id = p_id;
  RETURN FOUND;
END;
$$;

CREATE FUNCTION pocket.admin_set_pro(p_token uuid, p_email text, p_is_pro boolean, p_device_id text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_uid uuid;
  v_merged integer := 0;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT id INTO v_uid FROM auth.users WHERE lower(email) = lower(p_email) LIMIT 1;
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'user_not_found');
  END IF;
  INSERT INTO pocket.profiles (id, email, is_pro, pro_since, signup_method)
    VALUES (v_uid, p_email, p_is_pro, CASE WHEN p_is_pro THEN now() ELSE NULL END, 'admin_grant')
    ON CONFLICT (id) DO UPDATE
      SET is_pro = EXCLUDED.is_pro,
          pro_since = CASE WHEN EXCLUDED.is_pro AND pocket.profiles.pro_since IS NULL THEN now()
                           WHEN NOT EXCLUDED.is_pro THEN NULL
                           ELSE pocket.profiles.pro_since END,
          email = COALESCE(pocket.profiles.email, EXCLUDED.email),
          signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
  IF p_is_pro AND p_device_id IS NOT NULL AND length(p_device_id) > 0 THEN
    v_merged := pocket.merge_device_bookmarks_to_user(v_uid, p_device_id);
  END IF;
  RETURN jsonb_build_object('ok', true, 'user_id', v_uid, 'is_pro', p_is_pro, 'merged_bookmarks', v_merged);
END;
$$;

CREATE FUNCTION pocket.admin_set_site_status(p_token uuid, p_id uuid, p_status text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_status not in ('live','pending','rejected') then raise exception 'invalid status'; end if;
  update sites set status = p_status where id = p_id;
end;
$$;

CREATE FUNCTION pocket.admin_set_submission_mode(p_token uuid, p_mode text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_mode not in ('auto','review') then raise exception 'invalid mode'; end if;
  update app_settings set submission_mode = p_mode, updated_at = now() where id=1;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_site_counts(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return (select jsonb_build_object(
    'total', count(*),
    'live', count(*) filter (where status='live'),
    'blocked', count(*) filter (where embeddable is false),
    'unchecked', count(*) filter (where embeddable is null)
  ) from sites);
end; $$;

CREATE FUNCTION pocket.admin_unenriched_count(p_token uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_cap integer := 5000;
  v_count integer;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select count(*)::int into v_count from (
    select 1 from sites
    where status = 'live'
      and (tags is null or tags = '{}' or mood is null or mood = '{}'::jsonb)
    limit v_cap
  ) t;
  return coalesce(v_count, 0);
end;
$$;

CREATE FUNCTION pocket.admin_untagged_count(p_token uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  return (select count(*)::int from sites where status='live' and (tags is null or array_length(tags,1) is null));
end;
$$;

CREATE FUNCTION pocket.admin_update_boost_settings(p_token uuid, p_config jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE app_settings SET
    boost_mode = COALESCE(p_config->>'boost_mode', boost_mode),
    boost_custom_cents_per_view = COALESCE((p_config->>'boost_custom_cents_per_view')::int, boost_custom_cents_per_view),
    boost_custom_min_cents = COALESCE((p_config->>'boost_custom_min_cents')::int, boost_custom_min_cents),
    boost_weight_default = COALESCE((p_config->>'boost_weight_default')::numeric, boost_weight_default),
    boost_widen_delivery = COALESCE((p_config->>'boost_widen_delivery')::boolean, boost_widen_delivery),
    splash_enabled = COALESCE((p_config->>'splash_enabled')::boolean, splash_enabled),
    first_visit_paywall_enabled = COALESCE((p_config->>'first_visit_paywall_enabled')::boolean, first_visit_paywall_enabled)
  WHERE id = 1;
END; $$;

CREATE FUNCTION pocket.admin_update_donation_config(p_token uuid, p_enabled boolean, p_goal_cents integer, p_preset_1_cents integer, p_preset_2_cents integer) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update app_settings set
    donations_enabled = coalesce(p_enabled, donations_enabled),
    donation_goal_cents = coalesce(greatest(p_goal_cents,0), donation_goal_cents),
    donation_preset_1_cents = coalesce(greatest(p_preset_1_cents,100), donation_preset_1_cents),
    donation_preset_2_cents = coalesce(greatest(p_preset_2_cents,100), donation_preset_2_cents),
    updated_at = now()
  where id=1;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_update_engagement_config(p_token uuid, p_boost_downvote_decay numeric, p_boost_kill_downvotes integer, p_promo_boost_downvote_decay numeric, p_promo_boost_kill_downvotes integer, p_promo_negative_multiplier numeric, p_promo_flat_penalty numeric, p_boost_kill_refund boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE app_settings SET
    boost_downvote_decay = GREATEST(0, LEAST(1, COALESCE(p_boost_downvote_decay, 0.5))),
    boost_kill_downvotes = GREATEST(1, COALESCE(p_boost_kill_downvotes, 3)),
    promo_boost_downvote_decay = GREATEST(0, LEAST(1, COALESCE(p_promo_boost_downvote_decay, 0.7))),
    promo_boost_kill_downvotes = GREATEST(1, COALESCE(p_promo_boost_kill_downvotes, 2)),
    promo_negative_multiplier = GREATEST(0, COALESCE(p_promo_negative_multiplier, 1.75)),
    promo_flat_penalty = GREATEST(0, COALESCE(p_promo_flat_penalty, 0)),
    boost_kill_refund = COALESCE(p_boost_kill_refund, false),
    updated_at = now()
  WHERE id = 1;
  RETURN true;
END;
$$;

CREATE FUNCTION pocket.admin_update_foryou_config(p_token uuid, p_config jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update app_settings set
    foryou_weight_save = coalesce((p_config->>'foryou_weight_save')::double precision, foryou_weight_save),
    foryou_weight_like = coalesce((p_config->>'foryou_weight_like')::double precision, foryou_weight_like),
    foryou_weight_visit = coalesce((p_config->>'foryou_weight_visit')::double precision, foryou_weight_visit),
    foryou_weight_dislike = coalesce((p_config->>'foryou_weight_dislike')::double precision, foryou_weight_dislike),
    foryou_dwell_bounce_seconds = coalesce((p_config->>'foryou_dwell_bounce_seconds')::int, foryou_dwell_bounce_seconds),
    foryou_dwell_engaged_seconds = coalesce((p_config->>'foryou_dwell_engaged_seconds')::int, foryou_dwell_engaged_seconds),
    foryou_dwell_bounce_weight = coalesce((p_config->>'foryou_dwell_bounce_weight')::double precision, foryou_dwell_bounce_weight),
    foryou_dwell_short_weight = coalesce((p_config->>'foryou_dwell_short_weight')::double precision, foryou_dwell_short_weight),
    foryou_dwell_engaged_weight = coalesce((p_config->>'foryou_dwell_engaged_weight')::double precision, foryou_dwell_engaged_weight),
    foryou_dwell_max_seconds = coalesce((p_config->>'foryou_dwell_max_seconds')::int, foryou_dwell_max_seconds),
    foryou_halflife_days = coalesce((p_config->>'foryou_halflife_days')::double precision, foryou_halflife_days),
    foryou_affinity_scale = coalesce((p_config->>'foryou_affinity_scale')::double precision, foryou_affinity_scale),
    foryou_exploration_pct = coalesce((p_config->>'foryou_exploration_pct')::int, foryou_exploration_pct)
  where id = 1;
end; $$;

CREATE FUNCTION pocket.admin_update_promo_config(p_token uuid, p_enabled boolean, p_threshold integer, p_fail_open boolean, p_allowlist text[], p_groups jsonb) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update app_settings set
    promo_gate_enabled = coalesce(p_enabled, promo_gate_enabled),
    promo_signal_threshold = greatest(coalesce(p_threshold, promo_signal_threshold), 1),
    promo_fail_open = coalesce(p_fail_open, promo_fail_open),
    promo_allowlist = coalesce(p_allowlist, promo_allowlist),
    promo_signal_groups = coalesce(p_groups, promo_signal_groups),
    updated_at = now()
  where id=1;
  return true;
end; $$;

CREATE FUNCTION pocket.admin_update_rotation_config(p_token uuid, p_hide_min integer, p_hide_ratio numeric, p_like_boost numeric) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  update app_settings set
    rot_hide_dislike_min = coalesce(greatest(p_hide_min,0), rot_hide_dislike_min),
    rot_hide_dislike_ratio = coalesce(greatest(p_hide_ratio,0::numeric), rot_hide_dislike_ratio),
    rot_like_boost_divisor = coalesce(greatest(p_like_boost,0.1::numeric), rot_like_boost_divisor),
    updated_at = now()
  where id=1;
  return true;
end; $$;

CREATE FUNCTION pocket.admin_update_settings(p_token uuid, p_gemini_keys jsonb, p_feed_limit integer) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_existing jsonb; v_new jsonb := '[]'::jsonb; e jsonb; v_id text; v_key text; v_old text;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  select gemini_keys into v_existing from app_settings where id=1;
  if p_gemini_keys is not null then
    for e in select * from jsonb_array_elements(p_gemini_keys) loop
      v_id := e->>'id';
      v_key := e->>'key';
      if v_key = '__KEEP__' then
        v_old := (select x->>'key' from jsonb_array_elements(coalesce(v_existing,'[]'::jsonb)) x where x->>'id' = v_id limit 1);
        v_key := coalesce(v_old,'');
      end if;
      v_new := v_new || jsonb_build_object('id', v_id, 'key', coalesce(v_key,''),
        'enabled', coalesce((e->>'enabled')::boolean, true), 'status', 'unknown');
    end loop;
    update app_settings set gemini_keys = v_new, updated_at=now() where id=1;
  end if;
  if p_feed_limit is not null then
    update app_settings set public_feed_limit = greatest(p_feed_limit,0), updated_at=now() where id=1;
  end if;
  return true;
end;
$$;

CREATE FUNCTION pocket.admin_update_tm_campaign(p_token uuid, p_published boolean, p_evidence_cards_visible boolean, p_donation_source text, p_receiving_entity text, p_tax_status text, p_fund_purpose text, p_unused_funds_policy text, p_letter_version text, p_consent_version text, p_public_list_enabled boolean, p_redacted_correspondence_visible boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE pocket.tm_campaign_config SET
    published = COALESCE(p_published, published),
    evidence_cards_visible = COALESCE(p_evidence_cards_visible, evidence_cards_visible),
    donation_source = COALESCE(NULLIF(trim(p_donation_source), ''), donation_source),
    receiving_entity = COALESCE(p_receiving_entity, receiving_entity),
    tax_status = COALESCE(p_tax_status, tax_status),
    fund_purpose = COALESCE(p_fund_purpose, fund_purpose),
    unused_funds_policy = COALESCE(p_unused_funds_policy, unused_funds_policy),
    letter_version = COALESCE(NULLIF(trim(p_letter_version), ''), letter_version),
    consent_version = COALESCE(NULLIF(trim(p_consent_version), ''), consent_version),
    public_list_enabled = COALESCE(p_public_list_enabled, public_list_enabled),
    redacted_correspondence_visible = COALESCE(p_redacted_correspondence_visible, redacted_correspondence_visible),
    updated_at = now()
  WHERE id = 1;
  RETURN true;
END;
$$;

CREATE FUNCTION pocket.admin_upsert_boost_tier(p_token uuid, p_id uuid, p_name text, p_price_cents integer, p_impressions integer, p_active boolean, p_sort integer, p_duration_days integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_id is null then
    insert into boost_tiers(name, price_cents, impressions, active, sort, duration_days)
      values (p_name, p_price_cents, p_impressions, coalesce(p_active,true), coalesce(p_sort,0), coalesce(p_duration_days,7));
  else
    update boost_tiers set
      name=p_name, price_cents=p_price_cents, impressions=p_impressions,
      active=coalesce(p_active,active), sort=coalesce(p_sort,sort),
      duration_days=coalesce(p_duration_days,duration_days)
    where id=p_id;
  end if;
end; $$;

CREATE FUNCTION pocket.admin_upsert_paywall_variant(p_token uuid, p_id uuid, p_key text, p_name text, p_enabled boolean, p_weight integer, p_trial_days integer, p_background_image_url text, p_headline text, p_subhead text, p_benefits jsonb, p_plans jsonb, p_sort integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_id uuid;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_key IS NULL OR length(trim(p_key)) = 0 THEN RAISE EXCEPTION 'key_required'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO pocket.paywall_variants
      (key, name, enabled, weight, trial_days, background_image_url, headline, subhead, benefits, plans, sort)
    VALUES
      (p_key, COALESCE(p_name, p_key), COALESCE(p_enabled, true), GREATEST(COALESCE(p_weight, 50), 0),
       GREATEST(COALESCE(p_trial_days, 3), 0), p_background_image_url,
       COALESCE(p_headline, 'Pocket Pro'), COALESCE(p_subhead, ''),
       COALESCE(p_benefits, '[]'::jsonb), COALESCE(p_plans, '[]'::jsonb), COALESCE(p_sort, 0))
    RETURNING id INTO v_id;
  ELSE
    UPDATE pocket.paywall_variants SET
      key = p_key, name = COALESCE(p_name, name), enabled = COALESCE(p_enabled, enabled),
      weight = GREATEST(COALESCE(p_weight, weight), 0),
      trial_days = GREATEST(COALESCE(p_trial_days, trial_days), 0),
      background_image_url = p_background_image_url,
      headline = COALESCE(p_headline, headline), subhead = COALESCE(p_subhead, subhead),
      benefits = COALESCE(p_benefits, benefits), plans = COALESCE(p_plans, plans),
      sort = COALESCE(p_sort, sort), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION pocket.admin_upsert_site(p_token uuid, p_id uuid, p_url text, p_title text, p_description text, p_category text, p_og_image text, p_status text, p_is_adult boolean) RETURNS pocket.sites
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_row pocket.sites;
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if p_id is null then
    insert into sites(url,title,description,category,og_image,status,is_adult)
      values(p_url,p_title,p_description,p_category,p_og_image,coalesce(p_status,'live'),coalesce(p_is_adult,false))
      returning * into v_row;
  else
    update sites set url=p_url, title=p_title, description=p_description,
      category=p_category, og_image=p_og_image, status=p_status, is_adult=p_is_adult
      where id=p_id returning * into v_row;
  end if;
  return v_row;
end;
$$;

CREATE FUNCTION pocket.admin_upsert_whats_new(p_token uuid, p_id uuid, p_title text, p_body_html text, p_published boolean) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_id uuid;
BEGIN
  IF NOT is_admin_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO whats_new_posts (title, body_html, published)
    VALUES (p_title, COALESCE(p_body_html, ''), COALESCE(p_published, false))
    RETURNING id INTO v_id;
  ELSE
    UPDATE whats_new_posts
       SET title = p_title,
           body_html = COALESCE(p_body_html, body_html),
           published = COALESCE(p_published, published),
           updated_at = now()
     WHERE id = p_id
    RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION pocket.apply_affinity(p_device_id text, p_category text, p_weight double precision) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_half double precision; v_score double precision; v_updated timestamptz; v_days double precision; v_decay double precision;
begin
  if p_device_id is null or p_category is null or p_category = '' then return; end if;
  select coalesce(foryou_halflife_days,30) into v_half from app_settings where id = 1;
  if v_half is null or v_half <= 0 then v_half := 30; end if;
  select score, updated_at into v_score, v_updated from user_category_affinity where device_id = p_device_id and category = p_category;
  if v_score is null then
    insert into user_category_affinity (device_id, category, score, updated_at)
    values (p_device_id, p_category, p_weight, now())
    on conflict (device_id, category) do update set score = excluded.score, updated_at = now();
  else
    v_days := extract(epoch from (now() - v_updated)) / 86400.0;
    v_decay := power(0.5, v_days / v_half);
    update user_category_affinity set score = v_score * v_decay + p_weight, updated_at = now()
    where device_id = p_device_id and category = p_category;
  end if;
end; $$;

CREATE FUNCTION pocket.apply_affinity_for_site(p_device_id text, p_site_id uuid, p_weight double precision) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_cat text; v_secondary text[]; v_tags text[]; s text; t text;
  v_promo boolean; v_neg_mul numeric; v_w double precision;
BEGIN
  IF p_device_id IS NULL OR p_site_id IS NULL OR p_weight IS NULL THEN RETURN; END IF;
  SELECT category, secondary_categories, tags, COALESCE(is_promotional,false)
    INTO v_cat, v_secondary, v_tags, v_promo
    FROM sites WHERE id = p_site_id;
  v_w := p_weight;
  IF v_promo AND p_weight < 0 THEN
    SELECT COALESCE(promo_negative_multiplier, 1.75) INTO v_neg_mul FROM app_settings WHERE id = 1;
    v_w := p_weight * COALESCE(v_neg_mul, 1.75);
  END IF;
  IF v_cat IS NOT NULL AND v_cat <> '' THEN
    PERFORM apply_affinity(p_device_id, v_cat, v_w);
  END IF;
  IF v_secondary IS NOT NULL THEN
    FOREACH s IN ARRAY v_secondary LOOP
      IF s IS NOT NULL AND s <> '' AND s <> COALESCE(v_cat,'') THEN
        PERFORM apply_affinity(p_device_id, s, v_w * 0.5);
      END IF;
    END LOOP;
  END IF;
  IF v_tags IS NOT NULL THEN
    FOREACH t IN ARRAY v_tags LOOP
      IF t IS NOT NULL AND t <> '' THEN
        PERFORM apply_affinity(p_device_id, 'tag:' || t, v_w * 0.5);
      END IF;
    END LOOP;
  END IF;
END;
$$;

CREATE FUNCTION pocket.apply_boost_downvote(p_site_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_order_id uuid; v_device text;
  v_purchased int; v_delivered int; v_dvc int;
  v_is_promo boolean;
  v_decay numeric; v_kill int;
  v_remaining int; v_new_remaining int;
BEGIN
  IF p_site_id IS NULL THEN RETURN; END IF;
  SELECT bo.id, bo.device_id, bo.impressions_purchased, bo.impressions_delivered, bo.downvote_count,
         COALESCE(s.is_promotional,false)
    INTO v_order_id, v_device, v_purchased, v_delivered, v_dvc, v_is_promo
    FROM boost_orders bo
    JOIN sites s ON s.id = bo.site_id
    WHERE bo.site_id = p_site_id AND bo.status = 'active'
    ORDER BY bo.created_at ASC LIMIT 1;
  IF v_order_id IS NULL THEN RETURN; END IF;
  IF v_is_promo THEN
    SELECT COALESCE(promo_boost_downvote_decay, 0.7), COALESCE(promo_boost_kill_downvotes, 2)
      INTO v_decay, v_kill FROM app_settings WHERE id = 1;
  ELSE
    SELECT COALESCE(boost_downvote_decay, 0.5), COALESCE(boost_kill_downvotes, 3)
      INTO v_decay, v_kill FROM app_settings WHERE id = 1;
  END IF;
  v_dvc := v_dvc + 1;
  v_remaining := GREATEST(v_purchased - v_delivered, 0);
  IF v_dvc >= v_kill THEN
    UPDATE boost_orders
       SET downvote_count = v_dvc,
           impressions_purchased = v_delivered,
           status = 'killed',
           killed_at = now()
     WHERE id = v_order_id;
    INSERT INTO pending_notifications(kind, order_id, device_id, title, body, url)
    VALUES ('boost_killed', v_order_id, v_device,
            'Your boost was ended',
            'Repeated downvotes ended the boost early.',
            '/')
    ON CONFLICT (kind, order_id) DO NOTHING;
  ELSE
    v_new_remaining := GREATEST(0, FLOOR(v_remaining * (1.0 - GREATEST(0.0, LEAST(1.0, v_decay))))::int);
    UPDATE boost_orders
       SET downvote_count = v_dvc,
           impressions_purchased = v_delivered + v_new_remaining,
           status = CASE WHEN v_new_remaining = 0 THEN 'exhausted' ELSE status END
     WHERE id = v_order_id;
  END IF;
  UPDATE sites s SET boosted = EXISTS (
    SELECT 1 FROM boost_orders bo WHERE bo.site_id = s.id AND bo.status = 'active'
  ) WHERE s.id = p_site_id;
END;
$$;

CREATE FUNCTION pocket.apply_mood_learning(p_device_id text, p_site_id uuid, p_strength numeric DEFAULT 1.0) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_mood jsonb;
  v_axis text;
  v_site_val numeric;
  v_rate numeric := 0.08 * greatest(0.0, least(1.0, coalesce(p_strength, 1.0)));
begin
  if p_device_id is null or p_site_id is null then return; end if;
  select mood into v_mood from sites where id = p_site_id;
  if v_mood is null or v_mood = '{}'::jsonb then return; end if;
  foreach v_axis in array array['pace','depth','interactivity'] loop
    if v_mood ? v_axis then
      v_site_val := greatest(0.0, least(1.0, (v_mood ->> v_axis)::numeric));
      insert into user_mood_affinity (device_id, axis, pref, weight, updated_at)
      values (p_device_id, v_axis, 0.5 + v_rate * (v_site_val - 0.5), 1, now())
      on conflict (device_id, axis) do update
        set pref = greatest(0.0, least(1.0, user_mood_affinity.pref + v_rate * (v_site_val - user_mood_affinity.pref))),
            weight = user_mood_affinity.weight + 1,
            updated_at = now();
    end if;
  end loop;
end;
$$;

CREATE FUNCTION pocket.apply_subscription_state(p_user_id uuid, p_is_pro boolean, p_plan text, p_sub_status text, p_current_period_end timestamp with time zone, p_stripe_customer_id text, p_device_id text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_email text;
  v_was_pro boolean;
  v_merged integer := 0;
BEGIN
  IF p_user_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'missing_user'); END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = p_user_id;
  SELECT COALESCE(is_pro, false) INTO v_was_pro FROM pocket.profiles WHERE id = p_user_id;
  INSERT INTO pocket.profiles (id, email, is_pro, pro_since, stripe_customer_id, plan, sub_status, current_period_end, signup_method)
    VALUES (
      p_user_id, v_email, p_is_pro,
      CASE WHEN p_is_pro THEN now() ELSE NULL END,
      p_stripe_customer_id, p_plan, p_sub_status, p_current_period_end,
      'stripe_checkout'
    )
    ON CONFLICT (id) DO UPDATE SET
      is_pro = EXCLUDED.is_pro,
      pro_since = CASE
        WHEN EXCLUDED.is_pro AND pocket.profiles.pro_since IS NULL THEN now()
        WHEN NOT EXCLUDED.is_pro THEN pocket.profiles.pro_since
        ELSE pocket.profiles.pro_since END,
      stripe_customer_id = COALESCE(EXCLUDED.stripe_customer_id, pocket.profiles.stripe_customer_id),
      plan = COALESCE(EXCLUDED.plan, pocket.profiles.plan),
      sub_status = COALESCE(EXCLUDED.sub_status, pocket.profiles.sub_status),
      current_period_end = COALESCE(EXCLUDED.current_period_end, pocket.profiles.current_period_end),
      email = COALESCE(pocket.profiles.email, EXCLUDED.email),
      signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
  IF p_is_pro AND NOT COALESCE(v_was_pro, false)
     AND p_device_id IS NOT NULL AND length(p_device_id) > 0 THEN
    v_merged := pocket.merge_device_bookmarks_to_user(p_user_id, p_device_id);
  END IF;
  RETURN jsonb_build_object('ok', true, 'merged_bookmarks', v_merged);
END;
$$;

CREATE FUNCTION pocket.change_admin_password(p_token uuid, p_new_password text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if length(p_new_password) < 8 then raise exception 'too short'; end if;
  update app_settings set admin_password_hash = extensions.crypt(p_new_password, extensions.gen_salt('bf')), updated_at=now() where id=1;
  return true;
end; $$;

CREATE FUNCTION pocket.change_admin_pin(p_token uuid, p_new_pin text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if not is_admin_token_valid(p_token) then raise exception 'unauthorized'; end if;
  if length(p_new_pin) < 4 then raise exception 'PIN too short'; end if;
  update app_settings set pin_hash = crypt(p_new_pin, gen_salt('bf')), updated_at = now() where id=1;
  return true;
end;
$$;

CREATE FUNCTION pocket.chrnic_broadcast_message(p_token uuid, p_subject text, p_body text, p_idempotency_key text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_bid uuid;
  v_count int;
  v_existing pocket.admin_broadcasts%ROWTYPE;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF COALESCE(btrim(p_subject), '') = '' THEN RAISE EXCEPTION 'empty_subject'; END IF;
  IF COALESCE(btrim(p_body), '') = '' THEN RAISE EXCEPTION 'empty_body'; END IF;
  IF COALESCE(btrim(p_idempotency_key), '') = '' THEN RAISE EXCEPTION 'no_idempotency_key'; END IF;
  SELECT * INTO v_existing FROM pocket.admin_broadcasts WHERE idempotency_key = p_idempotency_key;
  IF v_existing.id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'broadcast_id', v_existing.id, 'recipient_count', v_existing.recipient_count, 'duplicate', true);
  END IF;
  INSERT INTO pocket.admin_broadcasts (subject, body, idempotency_key, recipient_count)
    VALUES (left(p_subject, 200), left(p_body, 10000), p_idempotency_key, 0)
    RETURNING id INTO v_bid;
  WITH recipients AS (
    SELECT DISTINCT buyer_user_id AS uid FROM pocket.boost_orders WHERE buyer_user_id IS NOT NULL
  ), ins AS (
    INSERT INTO pocket.admin_messages (recipient_user_id, subject, body, broadcast_id)
      SELECT uid, left(p_subject, 200), left(p_body, 10000), v_bid FROM recipients
      RETURNING id
  )
  SELECT COUNT(*)::int INTO v_count FROM ins;
  UPDATE pocket.admin_broadcasts SET recipient_count = v_count WHERE id = v_bid;
  RETURN jsonb_build_object('ok', true, 'broadcast_id', v_bid, 'recipient_count', v_count);
END;
$$;

CREATE FUNCTION pocket.chrnic_disable_boost(p_token uuid, p_order_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_site uuid;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  UPDATE pocket.boost_orders
    SET status = 'exhausted',
        impressions_delivered = impressions_purchased,
        killed_at = COALESCE(killed_at, now())
    WHERE id = p_order_id
    RETURNING site_id INTO v_site;
  IF v_site IS NOT NULL THEN
    UPDATE pocket.sites s SET boosted = EXISTS (
      SELECT 1 FROM pocket.boost_orders bo WHERE bo.site_id = s.id AND bo.status = 'active'
    ) WHERE s.id = v_site;
  END IF;
  RETURN jsonb_build_object('ok', true, 'order_id', p_order_id);
END;
$$;

CREATE FUNCTION pocket.chrnic_get_account_stats(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_total integer;
  v_total_pro integer;
  v_last_hour integer;
  v_today integer;
  v_last_7d integer;
  v_last_30d integer;
  v_last_90d integer;
  v_breakdown jsonb;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT count(*) INTO v_total FROM pocket.profiles;
  SELECT count(*) INTO v_total_pro FROM pocket.profiles WHERE is_pro = true;
  SELECT count(*) INTO v_last_hour FROM pocket.profiles WHERE created_at >= now() - interval '1 hour';
  SELECT count(*) INTO v_today FROM pocket.profiles WHERE created_at >= date_trunc('day', now());
  SELECT count(*) INTO v_last_7d FROM pocket.profiles WHERE created_at >= now() - interval '7 days';
  SELECT count(*) INTO v_last_30d FROM pocket.profiles WHERE created_at >= now() - interval '30 days';
  SELECT count(*) INTO v_last_90d FROM pocket.profiles WHERE created_at >= now() - interval '90 days';
  SELECT COALESCE(jsonb_object_agg(method, c), '{}'::jsonb) INTO v_breakdown FROM (
    SELECT COALESCE(NULLIF(signup_method, ''), 'unknown') AS method, count(*) AS c
    FROM pocket.profiles
    GROUP BY 1
  ) t;
  RETURN jsonb_build_object(
    'total', COALESCE(v_total, 0),
    'total_pro', COALESCE(v_total_pro, 0),
    'last_hour', COALESCE(v_last_hour, 0),
    'today', COALESCE(v_today, 0),
    'last_7d', COALESCE(v_last_7d, 0),
    'last_30d', COALESCE(v_last_30d, 0),
    'last_90d', COALESCE(v_last_90d, 0),
    'by_method', v_breakdown
  );
END;
$$;

CREATE FUNCTION pocket.chrnic_get_boost_dashboard(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $_$
DECLARE
  v_rows jsonb;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT COALESCE(jsonb_agg(row), '[]'::jsonb) INTO v_rows FROM (
    SELECT jsonb_build_object(
      'order_id', bo.id,
      'created_at', bo.created_at,
      'expires_at', bo.expires_at,
      'status', bo.status,
      'tier_name', COALESCE(bo.tier_name, 'Custom'),
      'amount_cents', bo.amount_cents,
      'impressions_purchased', bo.impressions_purchased,
      'impressions_delivered', bo.impressions_delivered,
      'impressions_remaining', GREATEST(bo.impressions_purchased - bo.impressions_delivered, 0),
      'downvote_count', bo.downvote_count,
      'killed_at', bo.killed_at,
      'site_id', s.id,
      'url', COALESCE(s.url, bo.url),
      'title', s.title,
      'domain', CASE WHEN s.url IS NOT NULL
        THEN regexp_replace(regexp_replace(s.url, '^https?://', ''), '/.*$', '')
        ELSE regexp_replace(regexp_replace(bo.url, '^https?://', ''), '/.*$', '') END,
      'category', s.category,
      'site_status', s.status,
      'site_boosted', s.boosted,
      'likes', COALESCE(s.like_count, 0),
      'dislikes', COALESCE(s.dislike_count, 0),
      'net_score', COALESCE(s.like_count, 0) - COALESCE(s.dislike_count, 0),
      'downvote_rate', CASE
        WHEN COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0) > 0
        THEN round((COALESCE(s.dislike_count,0)::numeric
          / (COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0))) * 100, 1)
        ELSE 0 END,
      'buyer', jsonb_build_object(
        'email', bo.customer_email,
        'name', bo.buyer_name,
        'stripe_customer_id', bo.stripe_customer_id,
        'has_card_on_file', (bo.stripe_payment_method_id IS NOT NULL AND length(bo.stripe_payment_method_id) > 0),
        'user_id', bo.buyer_user_id
      )
    ) AS row
    FROM pocket.boost_orders bo
    LEFT JOIN pocket.sites s ON s.id = bo.site_id
    ORDER BY bo.created_at DESC
    LIMIT 500
  ) z;
  RETURN jsonb_build_object('orders', v_rows);
END;
$_$;

CREATE FUNCTION pocket.chrnic_get_boost_leaderboard(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $_$
DECLARE
  v_rows jsonb;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT COALESCE(jsonb_agg(row ORDER BY downvote_rate DESC, net_score ASC), '[]'::jsonb) INTO v_rows FROM (
    SELECT
      s.id AS site_id,
      s.url,
      s.title,
      s.category,
      s.status AS site_status,
      s.boosted,
      COALESCE(s.like_count,0) AS likes,
      COALESCE(s.dislike_count,0) AS dislikes,
      (COALESCE(s.like_count,0) - COALESCE(s.dislike_count,0)) AS net_score,
      CASE WHEN COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0) > 0
        THEN round((COALESCE(s.dislike_count,0)::numeric
          / (COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0))) * 100, 1)
        ELSE 0 END AS downvote_rate,
      bo.last_status,
      bo.last_created_at,
      bo.total_delivered,
      bo.total_purchased,
      jsonb_build_object(
        'site_id', s.id,
        'url', s.url,
        'title', s.title,
        'domain', regexp_replace(regexp_replace(s.url, '^https?://', ''), '/.*$', ''),
        'category', s.category,
        'site_status', s.status,
        'boosted', s.boosted,
        'likes', COALESCE(s.like_count,0),
        'dislikes', COALESCE(s.dislike_count,0),
        'net_score', COALESCE(s.like_count,0) - COALESCE(s.dislike_count,0),
        'downvote_rate', CASE WHEN COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0) > 0
          THEN round((COALESCE(s.dislike_count,0)::numeric
            / (COALESCE(s.like_count,0) + COALESCE(s.dislike_count,0))) * 100, 1)
          ELSE 0 END,
        'last_status', bo.last_status,
        'last_created_at', bo.last_created_at,
        'total_delivered', bo.total_delivered,
        'total_purchased', bo.total_purchased
      ) AS row
    FROM pocket.sites s
    JOIN (
      SELECT site_id,
        (array_agg(status ORDER BY created_at DESC))[1] AS last_status,
        max(created_at) AS last_created_at,
        sum(impressions_delivered) AS total_delivered,
        sum(impressions_purchased) AS total_purchased
      FROM pocket.boost_orders
      WHERE site_id IS NOT NULL
      GROUP BY site_id
    ) bo ON bo.site_id = s.id
    LIMIT 500
  ) t;
  RETURN jsonb_build_object('rows', v_rows);
END;
$_$;

CREATE FUNCTION pocket.chrnic_get_booster_recipient_count(p_token uuid) RETURNS integer
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  RETURN (SELECT COUNT(DISTINCT buyer_user_id)::int FROM pocket.boost_orders WHERE buyer_user_id IS NOT NULL);
END;
$$;

CREATE FUNCTION pocket.chrnic_get_sent_log(p_token uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_personal jsonb; v_bc jsonb;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT COALESCE(jsonb_agg(row ORDER BY created_at DESC), '[]'::jsonb) INTO v_personal FROM (
    SELECT created_at, jsonb_build_object(
      'id', m.id, 'created_at', m.created_at, 'subject', m.subject,
      'recipient_user_id', m.recipient_user_id,
      'recipient_email', p.email,
      'read_at', m.read_at
    ) AS row
    FROM pocket.admin_messages m
    LEFT JOIN pocket.profiles p ON p.id = m.recipient_user_id
    WHERE m.broadcast_id IS NULL
    ORDER BY m.created_at DESC LIMIT 200
  ) z;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', id, 'created_at', created_at, 'subject', subject, 'recipient_count', recipient_count
    ) ORDER BY created_at DESC), '[]'::jsonb) INTO v_bc
  FROM pocket.admin_broadcasts ORDER BY created_at DESC LIMIT 100;
  RETURN jsonb_build_object('personal', v_personal, 'broadcasts', v_bc);
END;
$$;

CREATE FUNCTION pocket.chrnic_logout(p_token uuid) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  DELETE FROM chrnic_sessions WHERE token = p_token
$$;

CREATE FUNCTION pocket.chrnic_password_exists() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT (chrnic_password_hash IS NOT NULL AND length(chrnic_password_hash) > 0)
  FROM app_settings WHERE id = 1
$$;

CREATE FUNCTION pocket.chrnic_record_reboost(p_token uuid, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_src pocket.boost_orders%ROWTYPE;
  v_new_id uuid;
  v_existing uuid;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  SELECT id INTO v_existing FROM pocket.boost_orders WHERE stripe_payment_intent_id = p_payment_intent_id LIMIT 1;
  IF v_existing IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'order_id', v_existing, 'duplicate', true);
  END IF;
  SELECT * INTO v_src FROM pocket.boost_orders WHERE id = p_source_order_id;
  IF v_src.id IS NULL THEN RAISE EXCEPTION 'source_not_found'; END IF;
  INSERT INTO pocket.boost_orders (
    site_id, url, customer_email, buyer_name, buyer_user_id,
    stripe_customer_id, stripe_payment_method_id, stripe_payment_intent_id,
    tier_name, amount_cents, impressions_purchased, impressions_delivered,
    status, reboost_of
  ) VALUES (
    v_src.site_id, v_src.url, v_src.customer_email, v_src.buyer_name, v_src.buyer_user_id,
    v_src.stripe_customer_id, v_src.stripe_payment_method_id, p_payment_intent_id,
    v_src.tier_name, p_amount_cents, p_impressions, 0,
    CASE WHEN v_src.site_id IS NOT NULL THEN 'active' ELSE 'paid' END,
    p_source_order_id
  ) RETURNING id INTO v_new_id;
  IF v_src.site_id IS NOT NULL THEN
    UPDATE pocket.sites SET boosted = true WHERE id = v_src.site_id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'order_id', v_new_id);
END;
$$;

CREATE FUNCTION pocket.chrnic_send_message(p_token uuid, p_recipient_user_id uuid, p_subject text, p_body text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_id uuid;
BEGIN
  IF NOT is_chrnic_token_valid(p_token) THEN RAISE EXCEPTION 'unauthorized'; END IF;
  IF p_recipient_user_id IS NULL THEN RAISE EXCEPTION 'no_recipient'; END IF;
  IF COALESCE(btrim(p_subject), '') = '' THEN RAISE EXCEPTION 'empty_subject'; END IF;
  IF COALESCE(btrim(p_body), '') = '' THEN RAISE EXCEPTION 'empty_body'; END IF;
  INSERT INTO pocket.admin_messages (recipient_user_id, subject, body)
    VALUES (p_recipient_user_id, left(p_subject, 200), left(p_body, 10000))
    RETURNING id INTO v_id;
  RETURN jsonb_build_object('ok', true, 'message_id', v_id);
END;
$$;

CREATE FUNCTION pocket.clear_saved_sites(p_device_id text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  delete from saved_sites where device_id = p_device_id;
$$;

CREATE FUNCTION pocket.delete_email(queue_name text, message_id bigint) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
  RETURN pgmq.delete(queue_name, message_id);
EXCEPTION WHEN undefined_table THEN
  RETURN FALSE;
END;
$$;

CREATE FUNCTION pocket.enqueue_email(queue_name text, payload jsonb) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
  RETURN pgmq.send(queue_name, payload);
EXCEPTION WHEN undefined_table THEN
  PERFORM pgmq.create(queue_name);
  RETURN pgmq.send(queue_name, payload);
END;
$$;

CREATE TABLE pocket.profiles (
    id uuid NOT NULL,
    email text,
    display_name text,
    avatar_url text,
    is_pro boolean DEFAULT false NOT NULL,
    pro_since timestamp with time zone,
    stripe_customer_id text,
    plan text,
    linked_device_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    sub_status text,
    current_period_end timestamp with time zone,
    assigned_variant text,
    signup_method text,
    theme text,
    pin text,
    username text,
    bio text
);

CREATE FUNCTION pocket.ensure_my_profile(p_method text DEFAULT NULL::text) RETURNS pocket.profiles
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_email text;
  v_has_pw boolean;
  v_method text;
  v_row pocket.profiles;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'unauthenticated'; END IF;
  SELECT email, (encrypted_password IS NOT NULL AND length(encrypted_password) > 0)
    INTO v_email, v_has_pw
    FROM auth.users WHERE id = v_uid;
  v_method := COALESCE(
    NULLIF(p_method, ''),
    CASE WHEN COALESCE(v_has_pw, false) THEN 'email_password' ELSE 'magic_link' END
  );
  INSERT INTO pocket.profiles (id, email, is_pro, signup_method)
    VALUES (v_uid, v_email, false, v_method)
    ON CONFLICT (id) DO UPDATE
      SET email = COALESCE(pocket.profiles.email, EXCLUDED.email),
          signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
  SELECT * INTO v_row FROM pocket.profiles WHERE id = v_uid;
  RETURN v_row;
END;
$$;

CREATE FUNCTION pocket.ensure_profile_for_user(p_user_id uuid, p_email text, p_signup_method text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF p_user_id IS NULL THEN RETURN; END IF;
  INSERT INTO pocket.profiles (id, email, is_pro, signup_method)
    VALUES (p_user_id, p_email, false, COALESCE(NULLIF(p_signup_method, ''), 'boost_auto'))
    ON CONFLICT (id) DO UPDATE
      SET email = COALESCE(pocket.profiles.email, EXCLUDED.email),
          signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
END;
$$;

CREATE FUNCTION pocket.find_user_by_stripe_customer(p_customer_id text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT id FROM pocket.profiles WHERE stripe_customer_id = p_customer_id LIMIT 1;
$$;

CREATE FUNCTION pocket.gen_profile_pin() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_alphabet text := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  v_pin text;
  v_i int;
  v_bytes bytea;
  v_try int := 0;
BEGIN
  LOOP
    v_pin := '';
    v_bytes := gen_random_bytes(8);
    FOR v_i IN 0..7 LOOP
      v_pin := v_pin || substr(v_alphabet, (get_byte(v_bytes, v_i) % 36) + 1, 1);
    END LOOP;
    
    EXIT WHEN NOT EXISTS (SELECT 1 FROM pocket.profiles WHERE pin = v_pin);
    v_try := v_try + 1;
    IF v_try > 12 THEN RAISE EXCEPTION 'could not allocate unique pin'; END IF;
  END LOOP;
  RETURN v_pin;
END;
$$;

CREATE FUNCTION pocket.get_active_paywall_variants() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'key', key, 'name', name, 'weight', weight, 'trial_days', trial_days,
    'background_image_url', background_image_url, 'headline', headline,
    'subhead', subhead, 'benefits', benefits, 'plans', plans
  ) ORDER BY sort, created_at), '[]'::jsonb)
  FROM pocket.paywall_variants WHERE enabled = true;
$$;

CREATE FUNCTION pocket.get_auth_user_status(p_email text) RETURNS TABLE(user_id uuid, email_confirmed boolean, has_signed_in boolean)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT
    u.id,
    (u.email_confirmed_at IS NOT NULL),
    (u.last_sign_in_at IS NOT NULL)
  FROM auth.users u
  WHERE lower(u.email) = lower(p_email)
  ORDER BY u.created_at ASC
  LIMIT 1;
$$;

CREATE FUNCTION pocket.get_billing_price_ids() RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT jsonb_build_object(
    'pro_monthly_price_id', pro_monthly_price_id,
    'pro_yearly_price_id', pro_yearly_price_id,
    'pro_weekly_price_id', pro_weekly_price_id
  ) FROM pocket.billing_config WHERE id = 1;
$$;

CREATE FUNCTION pocket.get_billing_webhook_secret() RETURNS text
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT webhook_secret FROM pocket.billing_config WHERE id = 1;
$$;

CREATE FUNCTION pocket.get_boost_config() RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select jsonb_build_object(
    'tiers', (select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'price_cents',price_cents,'impressions',impressions,'duration_days',duration_days) order by sort),'[]'::jsonb)
              from boost_tiers where active),
    'custom_cents_per_view', (select boost_custom_cents_per_view from app_settings where id=1),
    'custom_min_cents', (select boost_custom_min_cents from app_settings where id=1),
    'boost_mode', (select coalesce(boost_mode,'impressions') from app_settings where id=1));
$$;

CREATE FUNCTION pocket.get_discovery_queue(p_device_id text, p_limit integer DEFAULT 25, p_exclude_ids uuid[] DEFAULT '{}'::uuid[]) RETURNS SETOF pocket.sites
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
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
$$;

COMMENT ON FUNCTION pocket.get_discovery_queue(p_device_id text, p_limit integer, p_exclude_ids uuid[]) IS 'One serve of discovery candidates for a device, already filtered for disliked, blocked and seen sites.';

CREATE FUNCTION pocket.get_donation_state() RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare cfg record; total bigint; cnt bigint; recent jsonb;
begin
  select donations_enabled, donation_goal_cents, donation_preset_1_cents, donation_preset_2_cents,
         give_interstitial_enabled, donation_bg_mobile_url, donation_bg_desktop_url
    into cfg from app_settings where id=1;
  select coalesce(sum(amount_cents),0), count(*) into total, cnt from donations where status='completed';
  select coalesce(jsonb_agg(jsonb_build_object(
      'username', coalesce(nullif(username,''),'Anonymous'),
      'amount_cents', amount_cents, 'message', message, 'created_at', created_at) order by created_at desc),'[]'::jsonb)
    into recent
    from (select username, amount_cents, message, created_at from donations where status='completed' order by created_at desc limit 50) r;
  return jsonb_build_object(
    'enabled', cfg.donations_enabled, 'goal_cents', cfg.donation_goal_cents,
    'preset_1_cents', cfg.donation_preset_1_cents, 'preset_2_cents', cfg.donation_preset_2_cents,
    'interstitial_enabled', cfg.give_interstitial_enabled,
    'total_raised_cents', total, 'donor_count', cnt, 'recent', recent,
    'bg_mobile_url', cfg.donation_bg_mobile_url, 'bg_desktop_url', cfg.donation_bg_desktop_url
  );
end; $$;

CREATE FUNCTION pocket.get_mood_seed(p_device_id text) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v jsonb := '{}'::jsonb;
  r record;
begin
  if p_device_id is null or length(p_device_id) = 0 then
    return v;
  end if;
  for r in
    select axis, pref from user_mood_affinity
    where device_id = p_device_id and axis in ('pace','depth','interactivity')
  loop
    v := v || jsonb_build_object(r.axis, r.pref);
  end loop;
  return v;
end;
$$;

CREATE FUNCTION pocket.get_my_admin_messages() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN '[]'::jsonb; END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id', id, 'subject', subject, 'body', body,
    'created_at', created_at, 'read_at', read_at,
    'broadcast_id', broadcast_id
  ) ORDER BY created_at DESC), '[]'::jsonb) INTO v
  FROM pocket.admin_messages WHERE recipient_user_id = auth.uid()
  ORDER BY created_at DESC LIMIT 200;
  RETURN v;
END;
$$;

CREATE FUNCTION pocket.get_my_interactions(p_device_id text) RETURNS TABLE(site_id uuid, action text)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT site_id, action
  FROM pocket.interactions
  WHERE device_id = p_device_id;
$$;

CREATE FUNCTION pocket.get_my_profile() RETURNS pocket.profiles
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_email text;
  v_has_pw boolean;
  v_method text;
  v_row pocket.profiles;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'unauthenticated'; END IF;
  SELECT email, (encrypted_password IS NOT NULL AND length(encrypted_password) > 0)
    INTO v_email, v_has_pw
    FROM auth.users WHERE id = v_uid;
  v_method := CASE WHEN COALESCE(v_has_pw,false) THEN 'email_password' ELSE 'magic_link' END;
  INSERT INTO pocket.profiles (id, email, signup_method)
    VALUES (v_uid, v_email, v_method)
    ON CONFLICT (id) DO UPDATE
      SET email = COALESCE(pocket.profiles.email, EXCLUDED.email),
          signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
  
  UPDATE pocket.profiles
    SET pin = pocket.gen_profile_pin()
    WHERE id = v_uid AND pin IS NULL;
  SELECT * INTO v_row FROM pocket.profiles WHERE id = v_uid;
  RETURN v_row;
END;
$$;

CREATE FUNCTION pocket.get_my_saved_ids(p_device_id text) RETURNS TABLE(site_id uuid)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT site_id
  FROM pocket.saved_sites
  WHERE device_id = p_device_id;
$$;

CREATE FUNCTION pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) RETURNS SETOF pocket.sites
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT s.*
  FROM pocket.saved_sites sv
  JOIN pocket.sites s ON s.id = sv.site_id
  WHERE sv.device_id = p_device_id
  ORDER BY sv.created_at DESC
  OFFSET GREATEST(COALESCE(p_from, 0), 0)
  LIMIT GREATEST(COALESCE(p_limit, 50), 1);
$$;

CREATE FUNCTION pocket.get_my_submissions(p_device_id text) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id, 'title', s.title, 'url', s.url, 'status', s.status,
    'boosted', s.boosted, 'created_at', s.created_at,
    'boost', (
      select jsonb_build_object(
        'order_id', bo.id,
        'status', bo.status,
        'purchased', bo.impressions_purchased,
        'delivered', bo.impressions_delivered,
        'amount_cents', bo.amount_cents,
        'expires_at', bo.expires_at,
        'tier_name', bo.tier_name,
        'has_saved_card', (bo.stripe_customer_id is not null and bo.stripe_payment_method_id is not null)
      )
      from boost_orders bo where bo.site_id = s.id order by bo.created_at desc limit 1
    ),
    'stats', case when exists (select 1 from boost_orders bo2 where bo2.site_id = s.id) then jsonb_build_object(
      'impressions', (select count(*) from events e where e.site_id = s.id and e.kind = 'stumble'),
      'likes', s.like_count, 'dislikes', s.dislike_count) else null end
  ) order by s.created_at desc), '[]'::jsonb)
  from sites s where s.submitted_by_device = p_device_id;
$$;

CREATE FUNCTION pocket.get_paywall_variant_by_key(p_key text) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT jsonb_build_object(
    'key', key, 'name', name, 'enabled', enabled, 'trial_days', trial_days,
    'background_image_url', background_image_url, 'headline', headline,
    'subhead', subhead, 'benefits', benefits, 'plans', plans
  ) FROM pocket.paywall_variants WHERE key = p_key LIMIT 1;
$$;

CREATE FUNCTION pocket.get_public_config() RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT jsonb_build_object(
    'public_feed_limit', public_feed_limit,
    'embed_timeout_ms', embed_timeout_ms,
    'splash_enabled', splash_enabled,
    'notfound_bg_url', notfound_bg_url,
    'donate_menu_item_enabled', donate_menu_item_enabled,
    'like_coachmark_enabled', like_coachmark_enabled,
    'first_visit_paywall_enabled', first_visit_paywall_enabled,
    'latest_whats_new_at', (SELECT max(created_at) FROM whats_new_posts WHERE published = true)
  ) FROM app_settings WHERE id = 1;
$$;

CREATE FUNCTION pocket.get_public_profile(p_slug text) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_slug text := trim(p_slug);
  v_row pocket.profiles;
BEGIN
  IF v_slug IS NULL OR length(v_slug) = 0 THEN RETURN NULL; END IF;
  SELECT * INTO v_row FROM pocket.profiles
    WHERE lower(username) = lower(v_slug)
       OR pin = upper(v_slug)
    LIMIT 1;
  IF v_row.id IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'id', v_row.id,
    'display_name', v_row.display_name,
    'avatar_url', v_row.avatar_url,
    'username', v_row.username,
    'pin', v_row.pin,
    'bio', v_row.bio,
    'is_pro', v_row.is_pro
  );
END;
$$;

CREATE FUNCTION pocket.get_stumble_debug_stats(p_device_id text, p_tags text[] DEFAULT '{}'::text[], p_organic_only boolean DEFAULT false) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_min integer; v_ratio numeric;
  v_total_live integer;
  v_tag_matched integer;
  v_after_rating integer;
  v_after_device_dislike integer;
  v_eligible integer;
  v_seen_count integer;
  v_blocked_count integer;
begin
  select coalesce(rot_hide_dislike_min,5), coalesce(rot_hide_dislike_ratio,2.0)
    into v_min, v_ratio
  from app_settings where id=1;
  select count(*) into v_total_live from sites s where s.status='live';
  select count(*) into v_tag_matched from sites s
    where s.status='live' and (p_tags = '{}'::text[] or s.tags && p_tags);
  select count(*) into v_after_rating from sites s
    where s.status='live'
      and (p_tags = '{}'::text[] or s.tags && p_tags)
      and not (s.dislike_count >= v_min and s.dislike_count >= s.like_count * v_ratio);
  select count(*) into v_after_device_dislike from sites s
    where s.status='live'
      and (p_tags = '{}'::text[] or s.tags && p_tags)
      and not (s.dislike_count >= v_min and s.dislike_count >= s.like_count * v_ratio)
      and not exists (select 1 from interactions d where d.device_id=p_device_id and d.site_id=s.id and d.action='dislike');
  select count(*) into v_eligible from sites s
    where s.status='live'
      and (p_tags = '{}'::text[] or s.tags && p_tags)
      and not (s.dislike_count >= v_min and s.dislike_count >= s.like_count * v_ratio)
      and not exists (select 1 from interactions d where d.device_id=p_device_id and d.site_id=s.id and d.action='dislike')
      and not exists (select 1 from seen_sites ss where ss.device_id=p_device_id and ss.site_id=s.id)
      and not exists (select 1 from blocked_sites bs where bs.device_id=p_device_id and bs.site_id=s.id)
      and (not coalesce(p_organic_only,false) or coalesce(s.boosted,false) = false);
  select count(*) into v_seen_count from seen_sites where device_id = p_device_id;
  select count(*) into v_blocked_count from blocked_sites where device_id = p_device_id;
  return jsonb_build_object(
    'total_live', v_total_live,
    'tag_matched', v_tag_matched,
    'after_rating_filter', v_after_rating,
    'after_device_dislike_filter', v_after_device_dislike,
    'eligible_final', v_eligible,
    'seen_count', v_seen_count,
    'blocked_count', v_blocked_count
  );
end;
$$;

CREATE FUNCTION pocket.get_stumble_queue(p_device_id text, p_personalized boolean, p_limit integer DEFAULT 50, p_exclude_ids uuid[] DEFAULT '{}'::uuid[], p_mood_target jsonb DEFAULT '{}'::jsonb, p_tags text[] DEFAULT '{}'::text[], p_organic_only boolean DEFAULT false) RETURNS SETOF pocket.sites
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_min integer; v_ratio numeric; v_boost numeric;
  v_scale numeric; v_expl numeric; v_half numeric;
  v_lim integer; v_exp integer; v_aff integer;
  v_bweight numeric; v_widen boolean;
  v_has_mood boolean;
  v_pt numeric; v_dt numeric; v_it numeric;
  v_flat numeric;
BEGIN
  SELECT COALESCE(rot_hide_dislike_min,5),
         COALESCE(rot_hide_dislike_ratio,2.0),
         GREATEST(COALESCE(rot_like_boost_divisor,10.0),0.1),
         COALESCE(promo_flat_penalty, 0)
    INTO v_min, v_ratio, v_boost, v_flat
  FROM app_settings WHERE id=1;
  v_has_mood := p_mood_target IS NOT NULL
    AND p_mood_target <> '{}'::jsonb
    AND (p_mood_target ? 'pace' OR p_mood_target ? 'depth' OR p_mood_target ? 'interactivity');
  v_pt := COALESCE((p_mood_target->>'pace')::numeric, 0.5);
  v_dt := COALESCE((p_mood_target->>'depth')::numeric, 0.5);
  v_it := COALESCE((p_mood_target->>'interactivity')::numeric, 0.5);
  IF COALESCE(p_personalized,false) = false OR p_device_id IS NULL THEN
    RETURN QUERY
      SELECT * FROM sites s
      WHERE s.status='live'
        AND (p_tags = '{}'::text[] OR s.tags && p_tags)
        AND NOT (s.id = ANY(p_exclude_ids))
        AND NOT (s.dislike_count >= v_min AND s.dislike_count >= s.like_count * v_ratio)
        AND NOT EXISTS (SELECT 1 FROM interactions d WHERE d.device_id=p_device_id AND d.site_id=s.id AND d.action='dislike')
        AND NOT EXISTS (SELECT 1 FROM seen_sites ss WHERE ss.device_id=p_device_id AND ss.site_id=s.id)
        AND NOT EXISTS (SELECT 1 FROM blocked_sites bs WHERE bs.device_id=p_device_id AND bs.site_id=s.id)
        AND (NOT COALESCE(p_organic_only,false) OR COALESCE(s.boosted,false) = false)
      ORDER BY (
        ((1.0 + s.like_count/v_boost) * random())
        - (CASE WHEN COALESCE(s.is_promotional,false) THEN v_flat ELSE 0 END)
      ) DESC
      LIMIT GREATEST(COALESCE(p_limit,50),1);
    RETURN;
  END IF;
  SELECT COALESCE(foryou_affinity_scale,3),
         COALESCE(foryou_exploration_pct,25),
         COALESCE(foryou_halflife_days,30),
         COALESCE(boost_weight_default, 3.0),
         COALESCE(boost_widen_delivery, false)
    INTO v_scale, v_expl, v_half, v_bweight, v_widen
  FROM app_settings WHERE id=1;
  v_lim := GREATEST(COALESCE(p_limit,50),1);
  v_exp := FLOOR(v_lim * v_expl / 100.0)::int;
  v_aff := v_lim - v_exp;
  RETURN QUERY
  WITH
  user_aff AS (
    SELECT uca.category,
           uca.score * power(0.5,
             (extract(epoch FROM (now() - uca.updated_at))/86400.0) / nullif(v_half,0)
           ) AS score_d
    FROM user_category_affinity uca
    WHERE uca.device_id = p_device_id
  ),
  user_cat_aff AS (
    SELECT category, score_d FROM user_aff WHERE category NOT LIKE 'tag:%'
  ),
  user_tag_aff AS (
    SELECT substring(category from 5) AS tag, score_d FROM user_aff WHERE category LIKE 'tag:%'
  ),
  cand AS (
    SELECT s.id AS sid, s.category AS cat, s.tags AS tags,
           s.like_count AS lc, s.boosted AS is_boosted, s.mood AS mood,
           COALESCE(s.is_promotional,false) AS promo
    FROM sites s
    WHERE s.status='live'
      AND (p_tags = '{}'::text[] OR s.tags && p_tags)
      AND NOT (s.id = ANY(p_exclude_ids))
      AND NOT (s.dislike_count >= v_min AND s.dislike_count >= s.like_count * v_ratio)
      AND NOT EXISTS (SELECT 1 FROM interactions d WHERE d.device_id=p_device_id AND d.site_id=s.id AND d.action='dislike')
      AND NOT EXISTS (SELECT 1 FROM seen_sites ss WHERE ss.device_id=p_device_id AND ss.site_id=s.id)
      AND NOT EXISTS (SELECT 1 FROM blocked_sites bs WHERE bs.device_id=p_device_id AND bs.site_id=s.id)
      AND (NOT COALESCE(p_organic_only,false) OR COALESCE(s.boosted,false) = false)
  ),
  elig AS (
    SELECT c.sid,
      ( COALESCE((SELECT uca.score_d FROM user_cat_aff uca WHERE uca.category = c.cat LIMIT 1), 0)
        + 0.5 * COALESCE((
            SELECT avg(uta.score_d) FROM user_tag_aff uta
            WHERE uta.tag = ANY(c.tags)
          ), 0)
      ) AS eff,
      c.lc, c.is_boosted, c.promo,
      CASE WHEN v_has_mood THEN
        1.0 - (
          abs(v_pt - COALESCE((c.mood->>'pace')::numeric, 0.5))
          + abs(v_dt - COALESCE((c.mood->>'depth')::numeric, 0.5))
          + abs(v_it - COALESCE((c.mood->>'interactivity')::numeric, 0.5))
        ) / 3.0
      ELSE 1.0 END AS mood_match
    FROM cand c
  ),
  scored AS (
    SELECT e.sid, e.promo,
      greatest(0.05, 1 + tanh(e.eff / nullif(v_scale,0))) * (1 + e.lc/v_boost) *
      (CASE WHEN e.is_boosted AND (e.eff > 0 OR (v_widen AND e.eff >= 0)) THEN v_bweight ELSE 1.0 END) *
      (CASE WHEN v_has_mood THEN (0.4 + 1.6 * greatest(0.0, least(1.0, e.mood_match))) ELSE 1.0 END)
      - (CASE WHEN e.promo THEN v_flat ELSE 0 END) AS score
    FROM elig e
  ),
  aff_pick AS (
    SELECT sid FROM scored
    ORDER BY (score * random()) DESC
    LIMIT v_aff
  ),
  expl_pick AS (
    SELECT sid FROM scored
    WHERE sid NOT IN (SELECT sid FROM aff_pick)
    ORDER BY random()
    LIMIT v_exp
  ),
  picked AS (
    SELECT sid FROM aff_pick UNION ALL SELECT sid FROM expl_pick
  )
  SELECT s.* FROM sites s JOIN picked p ON p.sid = s.id
  ORDER BY random();
END;
$$;

CREATE FUNCTION pocket.get_tag_filters() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select coalesce(jsonb_agg(jsonb_build_object('tag', t.tag, 'label', t.label, 'count', t.cnt) order by t.cnt desc), '[]'::jsonb)
  from (
    select tg as tag,
           initcap(replace(tg, '-', ' ')) as label,
           count(*)::int as cnt
    from sites s, unnest(s.tags) as tg
    where s.status = 'live'
    group by tg
    having count(*) >= 5
  ) t;
$$;

CREATE FUNCTION pocket.get_taste_vector(p_device_id text) RETURNS extensions.vector
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  with liked as (
    select s.embedding
    from interactions i
    join sites s on s.id = i.site_id
    where i.device_id = p_device_id and i.action = 'like' and s.embedding is not null
    union all
    select s.embedding
    from saved_sites sv
    join sites s on s.id = sv.site_id
    where sv.device_id = p_device_id and s.embedding is not null
  )
  select case when count(*) = 0 then null else avg(embedding)::vector(1536) end
  from liked;
$$;

CREATE FUNCTION pocket.get_tm_campaign_config() RETURNS pocket.tm_campaign_config
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT * FROM pocket.tm_campaign_config WHERE id = 1;
$$;

CREATE FUNCTION pocket.get_trending_submissions(p_limit integer DEFAULT 40) RETURNS TABLE(id uuid, url text, title text, destination pocket.submission_destination, dominant_color text, boosted boolean, created_at timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select s.id, s.url, s.title, s.destination, s.dominant_color, s.boosted, s.created_at
  from pocket.submissions s
  where s.destination is not null
    and s.destination <> 'none'
    and s.moderation_status = 'published'
  order by s.boosted desc, s.created_at desc
  limit greatest(least(coalesce(p_limit, 40), 100), 1);
$$;

CREATE FUNCTION pocket.get_user_id_by_email(p_email text) RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT id FROM auth.users WHERE lower(email) = lower(p_email) LIMIT 1
$$;

CREATE FUNCTION pocket.get_whats_new(p_device_id text) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT COALESCE(jsonb_agg(row ORDER BY (row->>'created_at') DESC), '[]'::jsonb)
  FROM (
    SELECT jsonb_build_object(
      'id', p.id,
      'title', p.title,
      'body_html', p.body_html,
      'created_at', p.created_at,
      'reactions', (
        SELECT COALESCE(jsonb_object_agg(emoji, cnt), '{}'::jsonb)
        FROM (
          SELECT emoji, count(*) AS cnt
          FROM whats_new_reactions r
          WHERE r.post_id = p.id
          GROUP BY emoji
        ) z
      ),
      'my_reactions', (
        SELECT COALESCE(jsonb_agg(emoji), '[]'::jsonb)
        FROM whats_new_reactions r
        WHERE r.post_id = p.id AND r.device_id = p_device_id
      )
    ) AS row
    FROM whats_new_posts p
    WHERE p.published = true
  ) s;
$$;

CREATE FUNCTION pocket.is_admin_token_valid(p_token uuid) RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  select exists(select 1 from admin_sessions where token = p_token and expires_at > now());
$$;

CREATE FUNCTION pocket.is_chrnic_token_valid(p_token uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT EXISTS (SELECT 1 FROM chrnic_sessions WHERE token = p_token AND expires_at > now())
$$;

CREATE FUNCTION pocket.is_reserved_slug(p_slug text) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT lower(p_slug) IN (
    'aaravos','chrnic','learn','saved','reader','privacy','terms',
    'sitemap.xml','sitemap','cool-websites',
    'random-website-generators','lovable','api','admin','about','app',
    'login','logout','signin','signup','auth','settings','new','post','posts'
  );
$$;

CREATE FUNCTION pocket.mark_admin_message_read(p_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN; END IF;
  UPDATE pocket.admin_messages SET read_at = COALESCE(read_at, now())
    WHERE id = p_id AND recipient_user_id = auth.uid();
END;
$$;

CREATE FUNCTION pocket.merge_device_bookmarks_to_user(p_user_id uuid, p_device_id text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_count integer := 0;
BEGIN
  IF p_user_id IS NULL OR p_device_id IS NULL OR length(p_device_id) = 0 THEN RETURN 0; END IF;
  INSERT INTO pocket.saved_sites (device_id, site_id)
    SELECT p_user_id::text, ss.site_id FROM pocket.saved_sites ss
    WHERE ss.device_id = p_device_id
    ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  UPDATE pocket.profiles SET linked_device_id = p_device_id WHERE id = p_user_id;
  RETURN v_count;
END;
$$;

CREATE FUNCTION pocket.move_to_dlq(source_queue text, dlq_name text, message_id bigint, payload jsonb) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE new_id BIGINT;
BEGIN
  SELECT pgmq.send(dlq_name, payload) INTO new_id;
  PERFORM pgmq.delete(source_queue, message_id);
  RETURN new_id;
EXCEPTION WHEN undefined_table THEN
  BEGIN
    PERFORM pgmq.create(dlq_name);
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
  SELECT pgmq.send(dlq_name, payload) INTO new_id;
  BEGIN
    PERFORM pgmq.delete(source_queue, message_id);
  EXCEPTION WHEN undefined_table THEN
    NULL;
  END;
  RETURN new_id;
END;
$$;

CREATE FUNCTION pocket.petition_public_count() RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT COUNT(*)::integer FROM pocket.petition_signatures WHERE status = 'verified';
$$;

CREATE FUNCTION pocket.petition_public_list(p_limit integer DEFAULT 100) RETURNS TABLE(public_name text, signed_at timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  SELECT public_name, verified_at
  FROM pocket.petition_signatures
  WHERE status = 'verified'
    AND public_name IS NOT NULL
    AND name_hidden = false
  ORDER BY verified_at DESC
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
$$;

CREATE FUNCTION pocket.promote_due_blog_posts() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  
  UPDATE pocket.blog_posts
    SET status = 'published',
        published_at = COALESCE(publish_at, now()),
        publish_at = NULL
    WHERE status = 'scheduled'
      AND publish_at IS NOT NULL
      AND publish_at <= now();
  UPDATE pocket.blog_posts
    SET private_until = NULL
    WHERE private_until IS NOT NULL
      AND private_until <= now();
END;
$$;

CREATE FUNCTION pocket.read_email_batch(queue_name text, batch_size integer, vt integer) RETURNS TABLE(msg_id bigint, read_ct integer, message jsonb)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
BEGIN
  RETURN QUERY SELECT r.msg_id, r.read_ct, r.message FROM pgmq.read(queue_name, vt, batch_size) r;
EXCEPTION WHEN undefined_table THEN
  PERFORM pgmq.create(queue_name);
  RETURN;
END;
$$;

CREATE FUNCTION pocket.record_boost_event(p_device_id text, p_kind text, p_tier text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  insert into events(kind, device_id) values ('boostfx_' || p_kind || ':' || coalesce(p_tier,''), p_device_id);
$$;

CREATE FUNCTION pocket.record_discovery(p_device_id text, p_site_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  perform pocket.record_stumble(p_device_id, p_site_id);
end;
$$;

CREATE FUNCTION pocket.record_downvote(p_device_id text, p_site_id uuid, p_kind text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if p_device_id is null or p_site_id is null then return; end if;
  if p_kind = 'not_for_me' then
    perform record_interaction(p_device_id, p_site_id, 'dislike');
  elsif p_kind = 'spam' then
    insert into spam_reports(device_id, site_id) values (p_device_id, p_site_id);
    update sites set spam_report_count = spam_report_count + 1 where id = p_site_id;
    insert into blocked_sites(device_id, site_id) values (p_device_id, p_site_id) on conflict do nothing;
    perform record_interaction(p_device_id, p_site_id, 'dislike');
  elsif p_kind = 'block' then
    insert into blocked_sites(device_id, site_id) values (p_device_id, p_site_id) on conflict do nothing;
    perform record_interaction(p_device_id, p_site_id, 'dislike');
  end if;
end;
$$;

CREATE FUNCTION pocket.record_dwell(p_device_id text, p_site_id uuid, p_dwell_seconds double precision) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_max int; v_bounce int; v_engaged int; v_wb double precision; v_ws double precision; v_we double precision; v_sec double precision; v_weight double precision;
begin
  if p_device_id is null or p_site_id is null or p_dwell_seconds is null then return; end if;
  select coalesce(foryou_dwell_max_seconds,300), coalesce(foryou_dwell_bounce_seconds,5), coalesce(foryou_dwell_engaged_seconds,20),
         coalesce(foryou_dwell_bounce_weight,-0.3), coalesce(foryou_dwell_short_weight,0.2), coalesce(foryou_dwell_engaged_weight,1.0)
    into v_max, v_bounce, v_engaged, v_wb, v_ws, v_we from app_settings where id = 1;
  v_sec := least(greatest(p_dwell_seconds, 0), v_max);
  if v_sec < v_bounce then v_weight := v_wb;
  elsif v_sec < v_engaged then v_weight := v_ws;
  else v_weight := v_we;
  end if;
  perform apply_affinity_for_site(p_device_id, p_site_id, v_weight);
  insert into events (kind, site_id, device_id) values ('dwell', p_site_id, p_device_id);
end;
$$;

CREATE FUNCTION pocket.record_embed_block(p_device_id text, p_site_id uuid) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
  insert into events(kind, site_id, device_id) values ('embed_block', p_site_id, p_device_id);
$$;

CREATE FUNCTION pocket.record_event(p_device_id text, p_kind text, p_site_id uuid DEFAULT NULL::uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_kind text;
begin
  v_kind := lower(trim(coalesce(p_kind,'')));
  if v_kind = '' or length(v_kind) > 40 then return; end if;
  if v_kind not in (
    'rewind',
    'foryou_toggle_on','foryou_toggle_off',
    'share',
    'submit_open','submit_success',
    'menu_open','preferences_open',
    'donate_open','donate_interstitial_view',
    'bookmarks_open','bookmarks_export','bookmarks_clear',
    'report','flag',
    'react_open','sendto_open',
    'comments_open','comment_add',
    'copy_link','open_site',
    'catalogue_restart',
    'auth_open','auth_instant_created','auth_instant_claimed',
    'auth_instant_signin','auth_wrong_password','auth_magic_sent',
    'auth_signed_out','auth_error'
  ) then return; end if;
  insert into events(kind, site_id, device_id) values (v_kind, p_site_id, p_device_id);
end;
$$;

CREATE FUNCTION pocket.record_interaction(p_device_id text, p_site_id uuid, p_action text) RETURNS TABLE(state text, like_count integer, dislike_count integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_existing text; v_state text; v_wl double precision; v_wd double precision; v_wv double precision;
        v_was_dislike boolean;
BEGIN
  IF p_action NOT IN ('like','dislike','visit') THEN RAISE EXCEPTION 'invalid action: %', p_action; END IF;
  IF p_action = 'visit' THEN
    INSERT INTO events(kind, site_id, device_id) VALUES ('visit', p_site_id, p_device_id);
    SELECT COALESCE(foryou_weight_visit,0.3) INTO v_wv FROM app_settings WHERE id=1;
    PERFORM apply_affinity_for_site(p_device_id, p_site_id, v_wv);
    RETURN QUERY SELECT 'none'::text, s.like_count, s.dislike_count FROM sites s WHERE s.id = p_site_id;
    RETURN;
  END IF;
  SELECT action INTO v_existing FROM interactions WHERE device_id=p_device_id AND site_id=p_site_id;
  v_was_dislike := (v_existing = 'dislike');
  IF v_existing IS NULL THEN
    INSERT INTO interactions(device_id, site_id, action) VALUES (p_device_id, p_site_id, p_action);
    UPDATE sites s SET like_count = s.like_count + (CASE WHEN p_action='like' THEN 1 ELSE 0 END),
      dislike_count = s.dislike_count + (CASE WHEN p_action='dislike' THEN 1 ELSE 0 END) WHERE s.id=p_site_id;
    v_state := p_action;
  ELSIF v_existing = p_action THEN
    DELETE FROM interactions WHERE device_id=p_device_id AND site_id=p_site_id;
    UPDATE sites s SET like_count = GREATEST(s.like_count - (CASE WHEN p_action='like' THEN 1 ELSE 0 END), 0),
      dislike_count = GREATEST(s.dislike_count - (CASE WHEN p_action='dislike' THEN 1 ELSE 0 END), 0) WHERE s.id=p_site_id;
    v_state := 'none';
  ELSE
    UPDATE interactions SET action=p_action, created_at=now() WHERE device_id=p_device_id AND site_id=p_site_id;
    UPDATE sites s SET like_count = GREATEST(s.like_count + (CASE WHEN p_action='like' THEN 1 ELSE -1 END), 0),
      dislike_count = GREATEST(s.dislike_count + (CASE WHEN p_action='dislike' THEN 1 ELSE -1 END), 0) WHERE s.id=p_site_id;
    v_state := p_action;
  END IF;
  INSERT INTO events(kind, site_id, device_id)
    VALUES (CASE WHEN v_state='none' THEN 'unreact' ELSE v_state END, p_site_id, p_device_id);
  IF v_state IN ('like','dislike') THEN
    SELECT COALESCE(foryou_weight_like,0.5), COALESCE(foryou_weight_dislike,1.5)
      INTO v_wl, v_wd FROM app_settings WHERE id=1;
    IF v_state = 'like' THEN
      PERFORM apply_affinity_for_site(p_device_id, p_site_id, v_wl);
    ELSE
      PERFORM apply_affinity_for_site(p_device_id, p_site_id, -v_wd);
    END IF;
  END IF;
  IF v_state = 'dislike' AND NOT v_was_dislike THEN
    PERFORM apply_boost_downvote(p_site_id);
  END IF;
  RETURN QUERY SELECT v_state, s.like_count, s.dislike_count FROM sites s WHERE s.id=p_site_id;
END;
$$;

CREATE FUNCTION pocket.record_my_reboost(p_device_id text, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_src pocket.boost_orders%rowtype;
  v_owner text;
  v_existing uuid;
  v_new_id uuid;
begin
  if coalesce(btrim(p_device_id), '') = '' then raise exception 'unauthorized'; end if;
  select id into v_existing from pocket.boost_orders where stripe_payment_intent_id = p_payment_intent_id limit 1;
  if v_existing is not null then
    return jsonb_build_object('ok', true, 'order_id', v_existing, 'duplicate', true);
  end if;
  select * into v_src from pocket.boost_orders where id = p_source_order_id;
  if v_src.id is null then raise exception 'source_not_found'; end if;
  if v_src.site_id is null then raise exception 'no_site'; end if;
  select submitted_by_device into v_owner from pocket.sites where id = v_src.site_id;
  if v_owner is null or v_owner <> p_device_id then raise exception 'unauthorized'; end if;
  insert into pocket.boost_orders (
    site_id, url, customer_email, buyer_name, buyer_user_id,
    stripe_customer_id, stripe_payment_method_id, stripe_payment_intent_id,
    tier_name, amount_cents, impressions_purchased, impressions_delivered,
    status, reboost_of
  ) values (
    v_src.site_id, v_src.url, v_src.customer_email, v_src.buyer_name, v_src.buyer_user_id,
    v_src.stripe_customer_id, v_src.stripe_payment_method_id, p_payment_intent_id,
    v_src.tier_name, p_amount_cents, p_impressions, 0,
    'active', p_source_order_id
  ) returning id into v_new_id;
  update pocket.sites set boosted = true where id = v_src.site_id;
  return jsonb_build_object('ok', true, 'order_id', v_new_id);
end;
$$;

CREATE FUNCTION pocket.record_paywall_event(p_device_id text, p_kind text, p_variant_key text, p_interval text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_kind text; v_tag text;
BEGIN
  IF p_variant_key IS NULL OR length(p_variant_key) = 0 OR length(p_variant_key) > 80 THEN RETURN; END IF;
  v_kind := lower(trim(coalesce(p_kind,'')));
  IF v_kind NOT IN ('paywall_impression','paywall_checkout_started','paywall_subscription_started') THEN RETURN; END IF;
  v_tag := v_kind || ':' || p_variant_key;
  IF p_interval IS NOT NULL AND length(p_interval) > 0 THEN
    v_tag := v_tag || ':' || p_interval;
  END IF;
  INSERT INTO pocket.events(kind, device_id) VALUES (v_tag, p_device_id);
END;
$$;

CREATE FUNCTION pocket.record_stumble(p_device_id text, p_site_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare
  v_order_id uuid;
  v_mode text;
  v_device text;
  v_old_status text;
  v_new_status text;
begin
  insert into events(kind, site_id, device_id) values ('stumble', p_site_id, p_device_id);
  if p_device_id is not null and p_site_id is not null then
    insert into seen_sites(device_id, site_id) values (p_device_id, p_site_id)
      on conflict do nothing;
  end if;
  select id, status, device_id into v_order_id, v_old_status, v_device
    from boost_orders where site_id = p_site_id and status = 'active'
    order by created_at asc limit 1;
  if v_order_id is not null then
    select coalesce(boost_mode,'impressions') into v_mode from app_settings where id=1;
    update boost_orders
      set impressions_delivered = impressions_delivered + 1,
          status = case
            when v_mode = 'impressions' and impressions_delivered + 1 >= impressions_purchased then 'exhausted'
            when v_mode = 'time' and expires_at is not null and now() > expires_at then 'exhausted'
            when v_mode = 'hybrid' and (impressions_delivered + 1 >= impressions_purchased or (expires_at is not null and now() > expires_at)) then 'exhausted'
            else status
          end
      where id = v_order_id
      returning status into v_new_status;
    if v_new_status = 'exhausted' and coalesce(v_old_status,'') <> 'exhausted' then
      insert into pending_notifications(kind, order_id, device_id, title, body, url)
      values ('boost_exhausted', v_order_id, v_device,
              'Your boost finished',
              'All views delivered — reboost to keep the momentum going.',
              '/')
      on conflict (kind, order_id) do nothing;
    end if;
    update sites s set boosted = exists (
      select 1 from boost_orders bo where bo.site_id = s.id and bo.status = 'active'
    ) where s.id = p_site_id;
  end if;
end;
$$;

CREATE FUNCTION pocket.reset_discovery_history(p_device_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if p_device_id is null or length(p_device_id) = 0 then
    return;
  end if;
  delete from pocket.seen_sites where device_id = p_device_id;
end;
$$;

CREATE FUNCTION pocket.resolve_paywall_plan(p_variant_key text, p_interval text) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v_row record; v_plan jsonb; v_found jsonb;
BEGIN
  SELECT * INTO v_row FROM pocket.paywall_variants WHERE key = p_variant_key LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;
  FOR v_plan IN SELECT jsonb_array_elements(v_row.plans) LOOP
    IF (v_plan->>'interval') = p_interval THEN v_found := v_plan; EXIT; END IF;
  END LOOP;
  IF v_found IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'variant_key', v_row.key, 'trial_days', v_row.trial_days, 'interval', p_interval,
    'stripe_price_id', v_found->>'stripe_price_id', 'display_price', v_found->>'display_price'
  );
END;
$$;

CREATE FUNCTION pocket.set_billing_config(p_monthly text, p_yearly text, p_weekly text, p_mode text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  UPDATE pocket.billing_config
     SET pro_monthly_price_id = COALESCE(p_monthly, pro_monthly_price_id),
         pro_yearly_price_id  = COALESCE(p_yearly,  pro_yearly_price_id),
         pro_weekly_price_id  = COALESCE(p_weekly,  pro_weekly_price_id),
         stripe_mode          = COALESCE(p_mode,    stripe_mode),
         updated_at = now()
   WHERE id = 1;
  IF NOT FOUND THEN
    INSERT INTO pocket.billing_config (id, pro_monthly_price_id, pro_yearly_price_id, pro_weekly_price_id, stripe_mode)
    VALUES (1, p_monthly, p_yearly, p_weekly, p_mode);
  END IF;
END;
$$;

CREATE FUNCTION pocket.set_billing_webhook(p_endpoint_id text, p_secret text, p_url text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  INSERT INTO pocket.billing_config(id, webhook_endpoint_id, webhook_secret, webhook_url, webhook_updated_at)
    VALUES (1, p_endpoint_id, p_secret, p_url, now())
  ON CONFLICT (id) DO UPDATE
    SET webhook_endpoint_id = EXCLUDED.webhook_endpoint_id,
        webhook_secret = EXCLUDED.webhook_secret,
        webhook_url = EXCLUDED.webhook_url,
        webhook_updated_at = now(),
        updated_at = now();
END; $$;

CREATE FUNCTION pocket.set_initial_admin_password(p_password text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if (select admin_password_hash from app_settings where id=1) is not null then raise exception 'already set'; end if;
  if length(p_password) < 8 then raise exception 'too short'; end if;
  update app_settings set admin_password_hash = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at=now() where id=1;
  return true;
end; $$;

CREATE FUNCTION pocket.set_initial_admin_pin(p_pin text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
begin
  if (select pin_hash from app_settings where id=1) is not null then
    raise exception 'PIN already set';
  end if;
  if length(p_pin) < 4 then raise exception 'PIN too short'; end if;
  update app_settings set pin_hash = crypt(p_pin, gen_salt('bf')), updated_at = now() where id=1;
  return true;
end;
$$;

CREATE FUNCTION pocket.set_initial_chrnic_password(p_pin text, p_password text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF p_pin IS NULL OR p_pin <> '951753' THEN RAISE EXCEPTION 'bad pin'; END IF;
  IF p_password IS NULL OR length(p_password) < 8 THEN RAISE EXCEPTION 'too short'; END IF;
  IF (SELECT chrnic_password_hash FROM app_settings WHERE id = 1) IS NOT NULL THEN
    RAISE EXCEPTION 'already set';
  END IF;
  UPDATE app_settings
    SET chrnic_password_hash = extensions.crypt(p_password, extensions.gen_salt('bf')),
        updated_at = now()
    WHERE id = 1;
  RETURN true;
END;
$$;

CREATE FUNCTION pocket.set_my_assigned_variant(p_variant_key text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_uid uuid;
  v_has_pw boolean;
  v_method text;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN RETURN; END IF;
  IF p_variant_key IS NULL OR length(p_variant_key) = 0 OR length(p_variant_key) > 80 THEN RETURN; END IF;
  SELECT (encrypted_password IS NOT NULL AND length(encrypted_password) > 0) INTO v_has_pw
    FROM auth.users WHERE id = v_uid;
  v_method := CASE WHEN COALESCE(v_has_pw,false) THEN 'email_password' ELSE 'magic_link' END;
  INSERT INTO pocket.profiles (id, assigned_variant, signup_method)
    VALUES (v_uid, p_variant_key, v_method)
    ON CONFLICT (id) DO UPDATE
      SET assigned_variant = COALESCE(pocket.profiles.assigned_variant, EXCLUDED.assigned_variant),
          signup_method = COALESCE(pocket.profiles.signup_method, EXCLUDED.signup_method);
END;
$$;

CREATE FUNCTION pocket.set_my_username(p_username text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $_$
DECLARE
  v_uid uuid := auth.uid();
  v_slug text := lower(trim(p_username));
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'unauthenticated'; END IF;
  IF v_slug !~ '^[a-z0-9][a-z0-9_-]{2,29}$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_format');
  END IF;
  IF pocket.is_reserved_slug(v_slug) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reserved');
  END IF;
  IF EXISTS (
    SELECT 1 FROM pocket.profiles
    WHERE lower(username) = v_slug AND id <> v_uid
  ) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'taken');
  END IF;
  UPDATE pocket.profiles SET username = v_slug WHERE id = v_uid;
  RETURN jsonb_build_object('ok', true, 'username', v_slug);
END;
$_$;

CREATE FUNCTION pocket.submit_contact_message(p_owner uuid, p_name text, p_email text, p_message text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $_$
DECLARE
  v_owner_email text;
  v_recent int;
  v_name text := left(coalesce(trim(p_name), ''), 120);
  v_email text := left(coalesce(trim(p_email), ''), 254);
  v_msg text := left(coalesce(trim(p_message), ''), 5000);
BEGIN
  IF p_owner IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'missing_owner');
  END IF;
  IF length(v_msg) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'empty_message');
  END IF;
  IF v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_email');
  END IF;
  SELECT count(*) INTO v_recent FROM pocket.contact_messages
    WHERE owner_id = p_owner AND created_at > now() - interval '10 minutes';
  IF v_recent >= 50 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'rate_limited');
  END IF;
  INSERT INTO pocket.contact_messages (owner_id, name, email, message)
    VALUES (p_owner, v_name, v_email, v_msg);
  SELECT email INTO v_owner_email FROM pocket.profiles WHERE id = p_owner;
  IF v_owner_email IS NOT NULL THEN
    BEGIN
      PERFORM pocket.enqueue_email(
        'pocket_transactional_emails',
        jsonb_build_object(
          'template_name', 'contact_message',
          'recipient_email', v_owner_email,
          'data', jsonb_build_object(
            'from_name', v_name,
            'from_email', v_email,
            'message', v_msg
          )
        )
      );
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;
  RETURN jsonb_build_object('ok', true);
END;
$_$;

CREATE FUNCTION pocket.submit_feedback(p_device_id text, p_kind text, p_message text, p_email text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_id uuid;
  v_msg text := btrim(coalesce(p_message, ''));
  v_email text := nullif(btrim(coalesce(p_email, '')), '');
  v_kind text := lower(coalesce(p_kind, ''));
  v_recent int;
BEGIN
  IF v_kind NOT IN ('bug','suggestion') THEN RAISE EXCEPTION 'invalid kind'; END IF;
  IF length(v_msg) = 0 THEN RAISE EXCEPTION 'empty message'; END IF;
  IF length(v_msg) > 4000 THEN v_msg := substring(v_msg, 1, 4000); END IF;
  IF v_email IS NOT NULL AND length(v_email) > 320 THEN RAISE EXCEPTION 'email too long'; END IF;
  IF p_device_id IS NOT NULL AND length(p_device_id) > 0 THEN
    SELECT count(*) INTO v_recent FROM feedback
      WHERE device_id = p_device_id AND created_at > now() - interval '10 seconds';
    IF v_recent > 0 THEN RAISE EXCEPTION 'too fast'; END IF;
  END IF;
  INSERT INTO feedback(kind, message, email, device_id)
    VALUES (v_kind, v_msg, v_email, nullif(p_device_id, ''))
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION pocket.sync_variant_prices_from_billing_config() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE v record;
BEGIN
  SELECT * INTO v FROM pocket.billing_config WHERE id = 1;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE pocket.paywall_variants pv SET plans = (
    SELECT jsonb_agg(
      CASE
        WHEN p->>'interval' = 'month' AND COALESCE(NULLIF(p->>'stripe_price_id',''), '') = '' AND v.pro_monthly_price_id IS NOT NULL
          THEN jsonb_set(p, '{stripe_price_id}', to_jsonb(v.pro_monthly_price_id))
        WHEN p->>'interval' = 'year' AND COALESCE(NULLIF(p->>'stripe_price_id',''), '') = '' AND v.pro_yearly_price_id IS NOT NULL
          THEN jsonb_set(p, '{stripe_price_id}', to_jsonb(v.pro_yearly_price_id))
        WHEN p->>'interval' = 'week' AND COALESCE(NULLIF(p->>'stripe_price_id',''), '') = '' AND v.pro_weekly_price_id IS NOT NULL
          THEN jsonb_set(p, '{stripe_price_id}', to_jsonb(v.pro_weekly_price_id))
        ELSE p
      END
    ) FROM jsonb_array_elements(pv.plans) p
  );
END;
$$;

CREATE FUNCTION pocket.toggle_save(p_device_id text, p_site_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_saved boolean; v_ws double precision;
begin
  if exists (select 1 from saved_sites where device_id=p_device_id and site_id=p_site_id) then
    delete from saved_sites where device_id=p_device_id and site_id=p_site_id;
    v_saved := false;
  else
    insert into saved_sites(device_id, site_id) values (p_device_id, p_site_id);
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

CREATE FUNCTION pocket.toggle_whats_new_reaction(p_device_id text, p_post_id uuid, p_emoji text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
BEGIN
  IF p_device_id IS NULL OR length(p_device_id) = 0 THEN RETURN; END IF;
  IF p_emoji IS NULL OR length(p_emoji) = 0 OR length(p_emoji) > 16 THEN RETURN; END IF;
  
  IF NOT EXISTS (SELECT 1 FROM whats_new_posts WHERE id = p_post_id AND published = true) THEN
    RETURN;
  END IF;
  IF EXISTS (
    SELECT 1 FROM whats_new_reactions
    WHERE post_id = p_post_id AND device_id = p_device_id AND emoji = p_emoji
  ) THEN
    DELETE FROM whats_new_reactions
    WHERE post_id = p_post_id AND device_id = p_device_id AND emoji = p_emoji;
  ELSE
    INSERT INTO whats_new_reactions (post_id, device_id, emoji)
    VALUES (p_post_id, p_device_id, p_emoji);
  END IF;
END;
$$;

CREATE FUNCTION pocket.touch_profile_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;

CREATE FUNCTION pocket.verify_admin(p_pin text, p_password text) RETURNS TABLE(token uuid, expires_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_pin text; v_pw text; v_token uuid; v_exp timestamptz; v_attempts integer; v_locked timestamptz;
begin
  select pin_hash, admin_password_hash, coalesce(pin_failed_attempts,0), pin_locked_until
    into v_pin, v_pw, v_attempts, v_locked from app_settings where id=1;
  if v_pin is null or v_pw is null then raise exception 'not set'; end if;
  if v_locked is not null and v_locked > now() then raise exception 'locked'; end if;
  if extensions.crypt(p_pin, v_pin) = v_pin and extensions.crypt(p_password, v_pw) = v_pw then
    update app_settings set pin_failed_attempts=0, pin_locked_until=null where id=1;
    delete from admin_sessions s where s.expires_at < now();
    insert into admin_sessions default values returning admin_sessions.token, admin_sessions.expires_at into v_token, v_exp;
    return query select v_token, v_exp;
  else
    v_attempts := v_attempts + 1;
    if v_attempts >= 5 then
      update app_settings set pin_failed_attempts=0, pin_locked_until=now()+interval '15 minutes' where id=1;
    else
      update app_settings set pin_failed_attempts=v_attempts where id=1;
    end if;
    return;
  end if;
end; $$;

CREATE FUNCTION pocket.verify_admin_pin(p_pin text) RETURNS TABLE(token uuid, expires_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
declare v_hash text; v_token uuid; v_exp timestamptz; v_attempts integer; v_locked timestamptz;
begin
  select pin_hash, coalesce(pin_failed_attempts,0), pin_locked_until
    into v_hash, v_attempts, v_locked from app_settings where id=1;
  if v_hash is null then raise exception 'PIN not set'; end if;
  if v_locked is not null and v_locked > now() then raise exception 'locked'; end if;
  if extensions.crypt(p_pin, v_hash) = v_hash then
    update app_settings set pin_failed_attempts = 0, pin_locked_until = null where id=1;
    delete from admin_sessions s where s.expires_at < now();
    insert into admin_sessions default values
      returning admin_sessions.token, admin_sessions.expires_at into v_token, v_exp;
    token := v_token;
    expires_at := v_exp;
    return next;
  else
    v_attempts := v_attempts + 1;
    if v_attempts >= 5 then
      update app_settings set pin_failed_attempts = 0, pin_locked_until = now() + interval '15 minutes' where id=1;
    else
      update app_settings set pin_failed_attempts = v_attempts where id=1;
    end if;
    return;
  end if;
end; $$;

CREATE FUNCTION pocket.verify_chrnic(p_pin text, p_password text) RETURNS TABLE(token uuid, expires_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pocket', 'extensions'
    AS $$
DECLARE
  v_pw text;
  v_token uuid;
  v_exp timestamptz;
BEGIN
  IF p_pin IS NULL OR p_pin <> '951753' THEN RETURN; END IF;
  SELECT chrnic_password_hash INTO v_pw FROM app_settings WHERE id = 1;
  IF v_pw IS NULL THEN RAISE EXCEPTION 'not set'; END IF;
  IF extensions.crypt(p_password, v_pw) = v_pw THEN
    DELETE FROM chrnic_sessions s WHERE s.expires_at < now();
    INSERT INTO chrnic_sessions DEFAULT VALUES
      RETURNING chrnic_sessions.token, chrnic_sessions.expires_at
      INTO v_token, v_exp;
    RETURN QUERY SELECT v_token, v_exp;
  END IF;
END;
$$;

CREATE TABLE pocket.admin_broadcasts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subject text NOT NULL,
    body text NOT NULL,
    idempotency_key text,
    recipient_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.admin_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    recipient_user_id uuid NOT NULL,
    subject text NOT NULL,
    body text NOT NULL,
    broadcast_id uuid,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.admin_sessions (
    token uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '02:00:00'::interval) NOT NULL
);

CREATE TABLE pocket.app_settings (
    id integer DEFAULT 1 NOT NULL,
    pin_hash text,
    gemini_keys jsonb DEFAULT '[]'::jsonb NOT NULL,
    public_feed_limit integer DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    submission_mode text DEFAULT 'auto'::text NOT NULL,
    donations_enabled boolean DEFAULT false NOT NULL,
    donation_goal_cents integer DEFAULT 1000000 NOT NULL,
    donation_preset_1_cents integer DEFAULT 1000 NOT NULL,
    donation_preset_2_cents integer DEFAULT 5000 NOT NULL,
    give_interstitial_enabled boolean DEFAULT false NOT NULL,
    rot_hide_dislike_min integer DEFAULT 5 NOT NULL,
    rot_hide_dislike_ratio numeric DEFAULT 2.0 NOT NULL,
    rot_like_boost_divisor numeric DEFAULT 10.0 NOT NULL,
    embed_timeout_ms integer DEFAULT 5000 NOT NULL,
    pin_failed_attempts integer DEFAULT 0 NOT NULL,
    pin_locked_until timestamp with time zone,
    admin_password_hash text,
    foryou_weight_save double precision DEFAULT 0.8,
    foryou_weight_like double precision DEFAULT 0.5,
    foryou_weight_visit double precision DEFAULT 0.3,
    foryou_weight_dislike double precision DEFAULT 1.5,
    foryou_dwell_bounce_seconds integer DEFAULT 5,
    foryou_dwell_engaged_seconds integer DEFAULT 20,
    foryou_dwell_bounce_weight double precision DEFAULT '-0.3'::numeric,
    foryou_dwell_short_weight double precision DEFAULT 0.2,
    foryou_dwell_engaged_weight double precision DEFAULT 1.0,
    foryou_dwell_max_seconds integer DEFAULT 300,
    foryou_halflife_days double precision DEFAULT 30,
    foryou_affinity_scale double precision DEFAULT 3,
    foryou_exploration_pct integer DEFAULT 25,
    boost_mode text DEFAULT 'impressions'::text NOT NULL,
    boost_custom_cents_per_view integer DEFAULT 3 NOT NULL,
    boost_custom_min_cents integer DEFAULT 500 NOT NULL,
    boost_weight_default numeric DEFAULT 3.0 NOT NULL,
    boost_widen_delivery boolean DEFAULT false NOT NULL,
    splash_enabled boolean DEFAULT false NOT NULL,
    notfound_bg_url text,
    donation_bg_mobile_url text,
    donation_bg_desktop_url text,
    donate_menu_item_enabled boolean DEFAULT false NOT NULL,
    like_coachmark_enabled boolean DEFAULT true NOT NULL,
    promo_gate_enabled boolean DEFAULT true NOT NULL,
    promo_signal_threshold integer DEFAULT 2 NOT NULL,
    promo_fail_open boolean DEFAULT true NOT NULL,
    promo_allowlist text[] DEFAULT '{}'::text[] NOT NULL,
    promo_signal_groups jsonb DEFAULT '[]'::jsonb NOT NULL,
    boost_downvote_decay numeric DEFAULT 0.5 NOT NULL,
    boost_kill_downvotes integer DEFAULT 3 NOT NULL,
    promo_boost_downvote_decay numeric DEFAULT 0.7 NOT NULL,
    promo_boost_kill_downvotes integer DEFAULT 2 NOT NULL,
    promo_negative_multiplier numeric DEFAULT 1.75 NOT NULL,
    promo_flat_penalty numeric DEFAULT 0 NOT NULL,
    boost_kill_refund boolean DEFAULT false NOT NULL,
    first_visit_paywall_enabled boolean DEFAULT true NOT NULL,
    chrnic_password_hash text,
    moderation_api_health jsonb DEFAULT '{}'::jsonb NOT NULL,
    foryou_similarity_weight numeric DEFAULT 8.0 NOT NULL,
    CONSTRAINT app_settings_submission_mode_check CHECK ((submission_mode = ANY (ARRAY['auto'::text, 'review'::text]))),
    CONSTRAINT single_row CHECK ((id = 1))
);

CREATE TABLE pocket.billing_config (
    id integer DEFAULT 1 NOT NULL,
    pro_monthly_price_id text,
    pro_yearly_price_id text,
    pro_weekly_price_id text,
    stripe_mode text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    webhook_secret text,
    webhook_endpoint_id text,
    webhook_url text,
    webhook_updated_at timestamp with time zone,
    CONSTRAINT billing_config_singleton CHECK ((id = 1))
);

CREATE TABLE pocket.blocked_sites (
    device_id text NOT NULL,
    site_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.blog_posts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    author_id uuid NOT NULL,
    title text DEFAULT ''::text NOT NULL,
    slug text NOT NULL,
    body text DEFAULT ''::text NOT NULL,
    excerpt text,
    featured_image_url text,
    status text DEFAULT 'draft'::text NOT NULL,
    published_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    visibility text DEFAULT 'public'::text NOT NULL,
    private_until timestamp with time zone,
    publish_at timestamp with time zone,
    CONSTRAINT blog_posts_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'scheduled'::text]))),
    CONSTRAINT blog_posts_visibility_check CHECK ((visibility = ANY (ARRAY['public'::text, 'private'::text])))
);

CREATE TABLE pocket.boost_orders (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text,
    url text NOT NULL,
    site_id uuid,
    tier_name text,
    amount_cents integer NOT NULL,
    impressions_purchased integer NOT NULL,
    impressions_delivered integer DEFAULT 0 NOT NULL,
    customer_email text,
    status text DEFAULT 'paid'::text NOT NULL,
    stripe_session_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone,
    downvote_count integer DEFAULT 0 NOT NULL,
    killed_at timestamp with time zone,
    stripe_customer_id text,
    stripe_payment_method_id text,
    buyer_name text,
    buyer_user_id uuid,
    reboost_of uuid,
    stripe_payment_intent_id text,
    CONSTRAINT boost_orders_status_check CHECK ((status = ANY (ARRAY['paid'::text, 'active'::text, 'exhausted'::text, 'refunded'::text])))
);

CREATE TABLE pocket.boost_tiers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    price_cents integer NOT NULL,
    impressions integer NOT NULL,
    active boolean DEFAULT true NOT NULL,
    sort integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    duration_days integer DEFAULT 7 NOT NULL
);

CREATE TABLE pocket.campaign_updates_subscribers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email_hash text NOT NULL,
    consent_version text NOT NULL,
    source text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.checkout_attempts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text,
    ip text,
    kind text DEFAULT 'donation'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.chrnic_sessions (
    token uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '02:00:00'::interval) NOT NULL
);

CREATE TABLE pocket.contact_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid NOT NULL,
    name text DEFAULT ''::text NOT NULL,
    email text DEFAULT ''::text NOT NULL,
    message text DEFAULT ''::text NOT NULL,
    is_read boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.email_send_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    message_id text,
    template_name text NOT NULL,
    recipient_email text NOT NULL,
    status text NOT NULL,
    error_message text,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT email_send_log_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'suppressed'::text, 'failed'::text, 'bounced'::text, 'complained'::text, 'dlq'::text])))
);

CREATE TABLE pocket.email_send_state (
    id integer DEFAULT 1 NOT NULL,
    retry_after_until timestamp with time zone,
    batch_size integer DEFAULT 10 NOT NULL,
    send_delay_ms integer DEFAULT 200 NOT NULL,
    auth_email_ttl_minutes integer DEFAULT 15 NOT NULL,
    transactional_email_ttl_minutes integer DEFAULT 60 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT email_send_state_id_check CHECK ((id = 1))
);

CREATE TABLE pocket.email_unsubscribe_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    token text NOT NULL,
    email text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    used_at timestamp with time zone
);

CREATE TABLE pocket.events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    site_id uuid,
    device_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.feedback (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    message text NOT NULL,
    email text,
    device_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT feedback_kind_check CHECK ((kind = ANY (ARRAY['bug'::text, 'suggestion'::text])))
);

CREATE TABLE pocket.interactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text NOT NULL,
    site_id uuid NOT NULL,
    action text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT interactions_action_check CHECK ((action = ANY (ARRAY['like'::text, 'dislike'::text])))
);

CREATE TABLE pocket.paywall_variants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    key text NOT NULL,
    name text NOT NULL,
    enabled boolean DEFAULT true NOT NULL,
    weight integer DEFAULT 50 NOT NULL,
    trial_days integer DEFAULT 3 NOT NULL,
    background_image_url text,
    headline text DEFAULT 'Pocket Pro'::text NOT NULL,
    subhead text DEFAULT ''::text NOT NULL,
    benefits jsonb DEFAULT '[]'::jsonb NOT NULL,
    plans jsonb DEFAULT '[]'::jsonb NOT NULL,
    sort integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.pending_notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text,
    kind text NOT NULL,
    order_id uuid,
    title text NOT NULL,
    body text,
    url text,
    sent boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.petition_rate_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    ip_hash text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.petition_signatures (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email_hash text NOT NULL,
    public_name text,
    letter_version text NOT NULL,
    consent_version text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    source text,
    token_hash text,
    token_expires_at timestamp with time zone,
    name_hidden boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    verified_at timestamp with time zone,
    CONSTRAINT petition_signatures_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'verified'::text, 'rejected'::text])))
);

CREATE TABLE pocket.profile_links (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid NOT NULL,
    label text DEFAULT ''::text NOT NULL,
    url text DEFAULT ''::text NOT NULL,
    sort integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.saved_sites (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text NOT NULL,
    site_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.seen_sites (
    device_id text NOT NULL,
    site_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.spam_reports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id text,
    site_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.suppressed_emails (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    reason text NOT NULL,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT suppressed_emails_reason_check CHECK ((reason = ANY (ARRAY['unsubscribe'::text, 'bounce'::text, 'complaint'::text])))
);

CREATE TABLE pocket.user_category_affinity (
    device_id text NOT NULL,
    category text NOT NULL,
    score double precision DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.user_mood_affinity (
    device_id text NOT NULL,
    axis text NOT NULL,
    pref numeric DEFAULT 0.5 NOT NULL,
    weight numeric DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.whats_new_posts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    title text NOT NULL,
    body_html text DEFAULT ''::text NOT NULL,
    published boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE pocket.whats_new_reactions (
    post_id uuid NOT NULL,
    device_id text NOT NULL,
    emoji text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

INSERT INTO pocket.app_settings (id, pin_hash, gemini_keys, public_feed_limit, updated_at, submission_mode, donations_enabled, donation_goal_cents, donation_preset_1_cents, donation_preset_2_cents, give_interstitial_enabled, rot_hide_dislike_min, rot_hide_dislike_ratio, rot_like_boost_divisor, embed_timeout_ms, pin_failed_attempts, pin_locked_until, admin_password_hash, foryou_weight_save, foryou_weight_like, foryou_weight_visit, foryou_weight_dislike, foryou_dwell_bounce_seconds, foryou_dwell_engaged_seconds, foryou_dwell_bounce_weight, foryou_dwell_short_weight, foryou_dwell_engaged_weight, foryou_dwell_max_seconds, foryou_halflife_days, foryou_affinity_scale, foryou_exploration_pct, boost_mode, boost_custom_cents_per_view, boost_custom_min_cents, boost_weight_default, boost_widen_delivery, splash_enabled, notfound_bg_url, donation_bg_mobile_url, donation_bg_desktop_url, donate_menu_item_enabled, like_coachmark_enabled, promo_gate_enabled, promo_signal_threshold, promo_fail_open, promo_allowlist, promo_signal_groups, boost_downvote_decay, boost_kill_downvotes, promo_boost_downvote_decay, promo_boost_kill_downvotes, promo_negative_multiplier, promo_flat_penalty, boost_kill_refund, first_visit_paywall_enabled, chrnic_password_hash, moderation_api_health, foryou_similarity_weight) VALUES (1, NULL, '[{"id": "1", "key": "", "status": "unknown", "enabled": true}, {"id": "2", "key": "", "status": "unknown", "enabled": true}, {"id": "3", "key": "", "status": "unknown", "enabled": true}, {"id": "4", "key": "", "status": "unknown", "enabled": true}]', 0, '2026-12-15 14:30:50.672549+00', 'auto', false, 1000000, 1000, 5000, false, 5, 2.0, 10.0, 5000, 0, NULL, NULL, 0.8, 0.5, 0.3, 1.5, 5, 20, -0.3, 0.2, 1, 300, 30, 3, 25, 'impressions', 3, 500, 3.0, false, false, NULL, NULL, NULL, false, true, true, 2, true, '{}', '[{"key": "pricing", "label": "Pricing/subscription", "terms": ["pricing", "plans", "subscribe", "free trial", "upgrade", "billing"], "routes": ["/pricing", "/plans", "/billing"], "enabled": true}, {"key": "ecommerce", "label": "Shopping/e-commerce", "terms": ["cart", "checkout", "add to cart", "buy now", "shop", "store", "add to bag"], "routes": ["/cart", "/checkout", "/shop", "/store", "/product"], "enabled": true}, {"key": "services", "label": "Services/consulting", "terms": ["book a call", "hire", "consulting", "our services", "contact sales", "get a quote", "work with me"], "routes": ["/services", "/contact"], "enabled": true}, {"key": "app", "label": "App promotion", "terms": ["app store", "google play", "download the app", "get the app", "available on"], "routes": [], "enabled": true}]', 0.5, 3, 0.7, 2, 1.75, 0, false, true, NULL, '{}', 8.0);

INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('cf3eb013-b556-43e5-8e77-f8a02dd94ccd', 'wikipedia.org', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('5afb8f37-f747-4ccf-86d6-667f8c2f7f67', 'google.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('c851896b-9439-4bd0-92ae-e51e01c1c0e9', 'youtube.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('e1057c96-40f2-441f-9ae1-0932f59fd903', 'facebook.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('b9b11946-9bb6-401e-b268-259f7db1c12f', 'instagram.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('49347d84-1f51-416e-b648-3b3674e71fea', 'twitter.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('40729d19-ae58-4580-b7a8-4791c6a4066d', 'x.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('d7891f82-0a4d-42ae-bba9-be14383d8e69', 'amazon.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('4b253ea7-a705-4514-a7ae-bc2a112b4dae', 'reddit.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('0ca5a304-3cc7-4467-97c8-5f5a8c912234', 'tiktok.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('61bfa755-cbcb-4758-a0d8-e3fddc15d793', 'linkedin.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('67d4b59c-9424-4606-bc95-cc6afe34b59e', 'netflix.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('d6b33b2a-f1a3-404e-9bcf-95396ad77172', 'apple.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('acb0b853-2087-4458-8713-7571c4fdaf56', 'microsoft.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('fa73a140-cb65-4704-94d2-b75a34707887', 'yahoo.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('b2cee8d1-ff0f-4010-b270-5440f87e8b50', 'bing.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('c2b18053-69c1-403d-b802-2b4bf784856b', 'pinterest.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('e4f087d4-9b0a-4275-9468-24df61d82b1f', 'twitch.tv', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('2c41dada-3af6-443c-8031-a41cf48075f8', 'whatsapp.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('bd53a36c-7941-4143-bdc3-3aa51e8b4652', 'gmail.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('9ab39d00-56c0-46e3-a663-ecccf97fd319', 'chatgpt.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('df8b8e3f-533d-4780-9bee-2e47d2cd5c7d', 'openai.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('6c644c17-c67d-4df0-bc87-d2cacae6dd56', 'paypal.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('10ba5959-bba0-43d7-a619-11483a66be3e', 'ebay.com', '2026-12-15 14:30:50.672549+00');
INSERT INTO pocket.banned_domains (id, domain, created_at) VALUES ('3f693663-c2b7-42af-b2b1-366d0389083f', 'cnn.com', '2026-12-15 14:30:50.672549+00');

INSERT INTO pocket.billing_config (id, pro_monthly_price_id, pro_yearly_price_id, pro_weekly_price_id, stripe_mode, updated_at, webhook_secret, webhook_endpoint_id, webhook_url, webhook_updated_at) VALUES (1, NULL, NULL, NULL, NULL, '2026-12-15 14:30:50.672549+00', NULL, NULL, NULL, NULL);

INSERT INTO pocket.boost_tiers (id, name, price_cents, impressions, active, sort, created_at, duration_days) VALUES ('109ecd61-f372-418c-8eb4-9dd9b282cd1d', 'Starter', 500, 250, true, 1, '2026-12-15 14:30:50.672549+00', 7);
INSERT INTO pocket.boost_tiers (id, name, price_cents, impressions, active, sort, created_at, duration_days) VALUES ('4c5f3186-84d9-458f-8c9a-fce631f443f6', 'Boost', 1500, 600, true, 2, '2026-12-15 14:30:50.672549+00', 7);
INSERT INTO pocket.boost_tiers (id, name, price_cents, impressions, active, sort, created_at, duration_days) VALUES ('c1813357-7fea-4b60-aafd-66dac69156f6', 'Surge', 4000, 1500, true, 3, '2026-12-15 14:30:50.672549+00', 7);

INSERT INTO pocket.email_send_state (id, retry_after_until, batch_size, send_delay_ms, auth_email_ttl_minutes, transactional_email_ttl_minutes, updated_at) VALUES (1, NULL, 10, 200, 15, 60, '2026-12-15 14:30:50.672549+00');

INSERT INTO pocket.paywall_variants (id, key, name, enabled, weight, trial_days, background_image_url, headline, subhead, benefits, plans, sort, created_at, updated_at) VALUES ('9cee2880-3749-43e7-9a0c-820147e70aba', 'a_monthly_yearly', 'Monthly + Yearly', true, 50, 3, NULL, 'Pocket Pro', 'Support an independent web and unlock every corner of it.', '["No boosted links — a pure organic feed", "Unlimited rewind", "Saved bookmarks, synced across devices", "Pro badge", "Community-supported, ad-free forever"]', '[{"badge": null, "interval": "month", "is_default": true, "unit_label": "/ month", "display_price": "$3.99", "stripe_price_id": ""}, {"badge": "Save 38%", "interval": "year", "is_default": false, "unit_label": "/ year", "display_price": "$29", "stripe_price_id": ""}]', 0, '2026-12-15 14:30:50.672549+00', '2026-12-15 14:51:17.803776+00');
INSERT INTO pocket.paywall_variants (id, key, name, enabled, weight, trial_days, background_image_url, headline, subhead, benefits, plans, sort, created_at, updated_at) VALUES ('1acdbc0d-e414-4110-ab78-6bb65298d068', 'b_weekly_monthly', 'Weekly + Monthly', true, 50, 3, NULL, 'Pocket Pro', 'Support an independent web and unlock every corner of it.', '["No boosted links — a pure organic feed", "Unlimited rewind", "Saved bookmarks, synced across devices", "Pro badge", "Community-supported, ad-free forever"]', '[{"badge": null, "interval": "week", "is_default": true, "unit_label": "/ week", "display_price": "$0.99", "stripe_price_id": ""}, {"badge": null, "interval": "month", "is_default": false, "unit_label": "/ month", "display_price": "$3.99", "stripe_price_id": ""}]', 1, '2026-12-15 14:30:50.672549+00', '2026-12-15 14:51:17.803776+00');

INSERT INTO pocket.tm_campaign_config (id, published, evidence_cards_visible, donation_source, receiving_entity, tax_status, fund_purpose, unused_funds_policy, letter_version, consent_version, public_list_enabled, redacted_correspondence_visible, updated_at) VALUES (1, false, true, 'tm-letter', 'Contributions are received by the project''s organizers, who are planning an independent nonprofit steward for this initiative.', 'This initiative is planning an independent nonprofit structure but is not presently represented as an IRS-recognized 501(c)(3). Contributions are not represented as tax-deductible.', 'Certified records, trademark counsel, consumer research, TTAB filing fees, discovery, public reporting, and nonprofit formation and governance.', 'Funds not required for this work will be directed to the independent nonprofit steward (once formed) or to a comparable public-interest use consistent with these purposes. Contributions do not purchase equity or private rights.', '2026-07-18', '2026-07-18', false, false, '2026-12-15 14:30:50.672549+00');

ALTER TABLE ONLY pocket.admin_broadcasts
    ADD CONSTRAINT admin_broadcasts_idempotency_key_key UNIQUE (idempotency_key);

ALTER TABLE ONLY pocket.admin_broadcasts
    ADD CONSTRAINT admin_broadcasts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.admin_messages
    ADD CONSTRAINT admin_messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.admin_sessions
    ADD CONSTRAINT admin_sessions_pkey PRIMARY KEY (token);

ALTER TABLE ONLY pocket.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.banned_domains
    ADD CONSTRAINT banned_domains_domain_key UNIQUE (domain);

ALTER TABLE ONLY pocket.banned_domains
    ADD CONSTRAINT banned_domains_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.billing_config
    ADD CONSTRAINT billing_config_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.blocked_sites
    ADD CONSTRAINT blocked_sites_pkey PRIMARY KEY (device_id, site_id);

ALTER TABLE ONLY pocket.blog_posts
    ADD CONSTRAINT blog_posts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.boost_orders
    ADD CONSTRAINT boost_orders_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.boost_orders
    ADD CONSTRAINT boost_orders_stripe_session_id_key UNIQUE (stripe_session_id);

ALTER TABLE ONLY pocket.boost_tiers
    ADD CONSTRAINT boost_tiers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.campaign_updates_subscribers
    ADD CONSTRAINT campaign_updates_subscribers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.checkout_attempts
    ADD CONSTRAINT checkout_attempts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.chrnic_sessions
    ADD CONSTRAINT chrnic_sessions_pkey PRIMARY KEY (token);

ALTER TABLE ONLY pocket.contact_messages
    ADD CONSTRAINT contact_messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.donations
    ADD CONSTRAINT donations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.donations
    ADD CONSTRAINT donations_stripe_session_id_key UNIQUE (stripe_session_id);

ALTER TABLE ONLY pocket.email_send_log
    ADD CONSTRAINT email_send_log_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.email_send_state
    ADD CONSTRAINT email_send_state_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.email_unsubscribe_tokens
    ADD CONSTRAINT email_unsubscribe_tokens_email_key UNIQUE (email);

ALTER TABLE ONLY pocket.email_unsubscribe_tokens
    ADD CONSTRAINT email_unsubscribe_tokens_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.email_unsubscribe_tokens
    ADD CONSTRAINT email_unsubscribe_tokens_token_key UNIQUE (token);

ALTER TABLE ONLY pocket.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.feedback
    ADD CONSTRAINT feedback_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.interactions
    ADD CONSTRAINT interactions_device_id_site_id_key UNIQUE (device_id, site_id);

ALTER TABLE ONLY pocket.interactions
    ADD CONSTRAINT interactions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.paywall_variants
    ADD CONSTRAINT paywall_variants_key_key UNIQUE (key);

ALTER TABLE ONLY pocket.paywall_variants
    ADD CONSTRAINT paywall_variants_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.pending_notifications
    ADD CONSTRAINT pending_notifications_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.petition_rate_events
    ADD CONSTRAINT petition_rate_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.petition_signatures
    ADD CONSTRAINT petition_signatures_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.profile_links
    ADD CONSTRAINT profile_links_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.saved_sites
    ADD CONSTRAINT saved_sites_device_id_site_id_key UNIQUE (device_id, site_id);

ALTER TABLE ONLY pocket.saved_sites
    ADD CONSTRAINT saved_sites_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.seen_sites
    ADD CONSTRAINT seen_sites_pkey PRIMARY KEY (device_id, site_id);

ALTER TABLE ONLY pocket.sites
    ADD CONSTRAINT sites_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.sites
    ADD CONSTRAINT sites_url_key UNIQUE (url);

ALTER TABLE ONLY pocket.spam_reports
    ADD CONSTRAINT spam_reports_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.submissions
    ADD CONSTRAINT submissions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.suppressed_emails
    ADD CONSTRAINT suppressed_emails_email_key UNIQUE (email);

ALTER TABLE ONLY pocket.suppressed_emails
    ADD CONSTRAINT suppressed_emails_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.tm_campaign_config
    ADD CONSTRAINT tm_campaign_config_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.user_category_affinity
    ADD CONSTRAINT user_category_affinity_pkey PRIMARY KEY (device_id, category);

ALTER TABLE ONLY pocket.user_mood_affinity
    ADD CONSTRAINT user_mood_affinity_pkey PRIMARY KEY (device_id, axis);

ALTER TABLE ONLY pocket.whats_new_posts
    ADD CONSTRAINT whats_new_posts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY pocket.whats_new_reactions
    ADD CONSTRAINT whats_new_reactions_pkey PRIMARY KEY (post_id, device_id, emoji);

CREATE INDEX blog_posts_author_published_idx ON pocket.blog_posts USING btree (author_id, published_at DESC);

CREATE UNIQUE INDEX blog_posts_author_slug_key ON pocket.blog_posts USING btree (author_id, slug);

CREATE INDEX blog_posts_private_until_idx ON pocket.blog_posts USING btree (private_until) WHERE (private_until IS NOT NULL);

CREATE INDEX blog_posts_publish_at_idx ON pocket.blog_posts USING btree (publish_at) WHERE (status = 'scheduled'::text);

CREATE UNIQUE INDEX campaign_updates_email_uq ON pocket.campaign_updates_subscribers USING btree (email_hash);

CREATE INDEX contact_messages_owner_idx ON pocket.contact_messages USING btree (owner_id, created_at DESC);

CREATE UNIQUE INDEX donations_session_uidx ON pocket.donations USING btree (stripe_session_id) WHERE (stripe_session_id IS NOT NULL);

CREATE INDEX idx_admin_messages_broadcast ON pocket.admin_messages USING btree (broadcast_id);

CREATE INDEX idx_admin_messages_recipient ON pocket.admin_messages USING btree (recipient_user_id, created_at DESC);

CREATE INDEX idx_blocked_sites_device ON pocket.blocked_sites USING btree (device_id);

CREATE INDEX idx_boost_orders_buyer_user_id ON pocket.boost_orders USING btree (buyer_user_id);

CREATE INDEX idx_boost_orders_created_at ON pocket.boost_orders USING btree (created_at DESC);

CREATE INDEX idx_boost_orders_customer_email ON pocket.boost_orders USING btree (lower(customer_email));

CREATE INDEX idx_boost_orders_site ON pocket.boost_orders USING btree (site_id);

CREATE INDEX idx_checkout_attempts_device_time ON pocket.checkout_attempts USING btree (device_id, created_at DESC);

CREATE INDEX idx_checkout_attempts_ip_time ON pocket.checkout_attempts USING btree (ip, created_at DESC);

CREATE INDEX idx_donations_created ON pocket.donations USING btree (created_at);

CREATE INDEX idx_email_send_log_created ON pocket.email_send_log USING btree (created_at DESC);

CREATE INDEX idx_email_send_log_message ON pocket.email_send_log USING btree (message_id);

CREATE UNIQUE INDEX idx_email_send_log_message_sent_unique ON pocket.email_send_log USING btree (message_id) WHERE (status = 'sent'::text);

CREATE INDEX idx_email_send_log_recipient ON pocket.email_send_log USING btree (recipient_email);

CREATE INDEX idx_events_created ON pocket.events USING btree (created_at);

CREATE INDEX idx_events_kind ON pocket.events USING btree (kind);

CREATE INDEX idx_feedback_created_at ON pocket.feedback USING btree (created_at DESC);

CREATE INDEX idx_interactions_device ON pocket.interactions USING btree (device_id);

CREATE INDEX idx_profiles_created_at ON pocket.profiles USING btree (created_at DESC);

CREATE INDEX idx_profiles_signup_method ON pocket.profiles USING btree (signup_method);

CREATE INDEX idx_saved_device ON pocket.saved_sites USING btree (device_id);

CREATE INDEX idx_seen_sites_device ON pocket.seen_sites USING btree (device_id);

CREATE INDEX idx_sites_boosted ON pocket.sites USING btree (boosted) WHERE (boosted = true);

CREATE INDEX idx_sites_category_confidence ON pocket.sites USING btree (category_confidence);

CREATE INDEX idx_sites_embeddable ON pocket.sites USING btree (embeddable);

CREATE INDEX idx_sites_embeddable_unknown ON pocket.sites USING btree (id) WHERE (embeddable IS NULL);

CREATE INDEX idx_sites_mood_empty ON pocket.sites USING btree (((mood = '{}'::jsonb))) WHERE (status = 'live'::text);

CREATE INDEX idx_sites_mood_null ON pocket.sites USING btree (id) WHERE ((status = 'live'::text) AND (mood IS NULL));

CREATE INDEX idx_sites_secondary_categories ON pocket.sites USING gin (secondary_categories);

CREATE INDEX idx_sites_status ON pocket.sites USING btree (status);

CREATE INDEX idx_sites_status_live ON pocket.sites USING btree (id) WHERE ((status = 'live'::text) AND (embeddable IS DISTINCT FROM false));

CREATE INDEX idx_sites_submitter ON pocket.sites USING btree (submitted_by_device);

CREATE INDEX idx_sites_tags ON pocket.sites USING gin (tags);

CREATE INDEX idx_sites_tags_empty ON pocket.sites USING btree (((tags = '{}'::text[]))) WHERE (status = 'live'::text);

CREATE INDEX idx_sites_tags_null ON pocket.sites USING btree (id) WHERE ((status = 'live'::text) AND (tags IS NULL));

CREATE INDEX idx_submissions_created ON pocket.submissions USING btree (created_at);

CREATE INDEX idx_submissions_destination ON pocket.submissions USING btree (destination);

CREATE INDEX idx_submissions_device ON pocket.submissions USING btree (device_id);

CREATE INDEX idx_submissions_moderation ON pocket.submissions USING btree (moderation_status);

CREATE INDEX idx_suppressed_emails_email ON pocket.suppressed_emails USING btree (email);

CREATE INDEX idx_unsubscribe_tokens_token ON pocket.email_unsubscribe_tokens USING btree (token);

CREATE INDEX idx_user_category_affinity_device ON pocket.user_category_affinity USING btree (device_id);

CREATE INDEX idx_user_mood_affinity_device ON pocket.user_mood_affinity USING btree (device_id);

CREATE INDEX idx_whats_new_reactions_post ON pocket.whats_new_reactions USING btree (post_id);

CREATE UNIQUE INDEX petition_one_verified_per_email ON pocket.petition_signatures USING btree (email_hash) WHERE (status = 'verified'::text);

CREATE INDEX petition_rate_ip_created_idx ON pocket.petition_rate_events USING btree (ip_hash, created_at);

CREATE INDEX petition_status_created_idx ON pocket.petition_signatures USING btree (status, created_at);

CREATE INDEX petition_token_hash_idx ON pocket.petition_signatures USING btree (token_hash) WHERE (token_hash IS NOT NULL);

CREATE INDEX profile_links_owner_idx ON pocket.profile_links USING btree (owner_id, sort, created_at);

CREATE UNIQUE INDEX profiles_pin_key ON pocket.profiles USING btree (pin);

CREATE UNIQUE INDEX profiles_username_lower_key ON pocket.profiles USING btree (lower(username));

CREATE INDEX sites_embedding_hnsw ON pocket.sites USING hnsw (embedding extensions.vector_cosine_ops);

CREATE UNIQUE INDEX uq_boost_orders_payment_intent ON pocket.boost_orders USING btree (stripe_payment_intent_id) WHERE (stripe_payment_intent_id IS NOT NULL);

CREATE UNIQUE INDEX ux_pending_notifications_order_kind ON pocket.pending_notifications USING btree (kind, order_id) WHERE (order_id IS NOT NULL);

CREATE TRIGGER paywall_variants_touch BEFORE UPDATE ON pocket.paywall_variants FOR EACH ROW EXECUTE FUNCTION pocket._paywall_variants_touch();

CREATE TRIGGER trg_activate_boost_on_site_live AFTER INSERT OR UPDATE OF status ON pocket.sites FOR EACH ROW EXECUTE FUNCTION pocket.activate_boost_on_site_live();

CREATE TRIGGER trg_blog_posts_touch BEFORE UPDATE ON pocket.blog_posts FOR EACH ROW EXECUTE FUNCTION pocket.touch_profile_updated_at();

CREATE TRIGGER trg_profiles_touch BEFORE UPDATE ON pocket.profiles FOR EACH ROW EXECUTE FUNCTION pocket.touch_profile_updated_at();

CREATE TRIGGER trg_set_boost_expires BEFORE INSERT OR UPDATE OF status ON pocket.boost_orders FOR EACH ROW EXECUTE FUNCTION pocket._set_boost_expires();

ALTER TABLE ONLY pocket.admin_messages
    ADD CONSTRAINT admin_messages_broadcast_id_fkey FOREIGN KEY (broadcast_id) REFERENCES pocket.admin_broadcasts(id) ON DELETE SET NULL;

ALTER TABLE ONLY pocket.blocked_sites
    ADD CONSTRAINT blocked_sites_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.blog_posts
    ADD CONSTRAINT blog_posts_author_id_fkey FOREIGN KEY (author_id) REFERENCES pocket.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.boost_orders
    ADD CONSTRAINT boost_orders_buyer_user_id_fkey FOREIGN KEY (buyer_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE ONLY pocket.boost_orders
    ADD CONSTRAINT boost_orders_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE SET NULL;

ALTER TABLE ONLY pocket.contact_messages
    ADD CONSTRAINT contact_messages_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES pocket.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.events
    ADD CONSTRAINT events_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE SET NULL;

ALTER TABLE ONLY pocket.interactions
    ADD CONSTRAINT interactions_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.profile_links
    ADD CONSTRAINT profile_links_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES pocket.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.saved_sites
    ADD CONSTRAINT saved_sites_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.seen_sites
    ADD CONSTRAINT seen_sites_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.spam_reports
    ADD CONSTRAINT spam_reports_site_id_fkey FOREIGN KEY (site_id) REFERENCES pocket.sites(id) ON DELETE CASCADE;

ALTER TABLE ONLY pocket.whats_new_reactions
    ADD CONSTRAINT whats_new_reactions_post_id_fkey FOREIGN KEY (post_id) REFERENCES pocket.whats_new_posts(id) ON DELETE CASCADE;

CREATE POLICY "Service role can insert send log" ON pocket.email_send_log FOR INSERT WITH CHECK ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can insert suppressed emails" ON pocket.suppressed_emails FOR INSERT WITH CHECK ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can insert tokens" ON pocket.email_unsubscribe_tokens FOR INSERT WITH CHECK ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can manage send state" ON pocket.email_send_state USING ((auth.role() = 'service_role'::text)) WITH CHECK ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can mark tokens as used" ON pocket.email_unsubscribe_tokens FOR UPDATE USING ((auth.role() = 'service_role'::text)) WITH CHECK ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can read send log" ON pocket.email_send_log FOR SELECT USING ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can read suppressed emails" ON pocket.suppressed_emails FOR SELECT USING ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can read tokens" ON pocket.email_unsubscribe_tokens FOR SELECT USING ((auth.role() = 'service_role'::text));

CREATE POLICY "Service role can update send log" ON pocket.email_send_log FOR UPDATE USING ((auth.role() = 'service_role'::text)) WITH CHECK ((auth.role() = 'service_role'::text));

ALTER TABLE pocket.admin_broadcasts ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.admin_messages ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.admin_sessions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "anon insert submissions" ON pocket.submissions FOR INSERT TO anon, authenticated WITH CHECK (true);

CREATE POLICY "anon read active tiers" ON pocket.boost_tiers FOR SELECT USING ((active = true));

CREATE POLICY "anon read completed donations" ON pocket.donations FOR SELECT USING ((status = 'completed'::text));

CREATE POLICY "anon read interactions" ON pocket.interactions FOR SELECT USING (true);

CREATE POLICY "anon read live sites" ON pocket.sites FOR SELECT USING ((status = 'live'::text));

CREATE POLICY "anon read public submissions" ON pocket.submissions FOR SELECT TO anon, authenticated USING (((destination IS NOT NULL) AND (destination <> 'none'::pocket.submission_destination) AND (moderation_status = 'published'::pocket.moderation_status)));

CREATE POLICY "anon read published whats_new_posts" ON pocket.whats_new_posts FOR SELECT USING ((published = true));

CREATE POLICY "anon read saved_sites" ON pocket.saved_sites FOR SELECT USING (true);

CREATE POLICY "anon read whats_new_reactions" ON pocket.whats_new_reactions FOR SELECT USING (true);

CREATE POLICY "anyone reads links" ON pocket.profile_links FOR SELECT USING (true);

CREATE POLICY "anyone reads published posts" ON pocket.blog_posts FOR SELECT USING (((status = 'published'::text) AND (visibility = 'public'::text) AND ((published_at IS NULL) OR (published_at <= now())) AND ((private_until IS NULL) OR (private_until <= now()))));

ALTER TABLE pocket.app_settings ENABLE ROW LEVEL SECURITY;

CREATE POLICY "authors delete own posts" ON pocket.blog_posts FOR DELETE TO authenticated USING ((auth.uid() = author_id));

CREATE POLICY "authors insert own posts" ON pocket.blog_posts FOR INSERT TO authenticated WITH CHECK ((auth.uid() = author_id));

CREATE POLICY "authors read own posts" ON pocket.blog_posts FOR SELECT TO authenticated USING ((auth.uid() = author_id));

CREATE POLICY "authors update own posts" ON pocket.blog_posts FOR UPDATE TO authenticated USING ((auth.uid() = author_id)) WITH CHECK ((auth.uid() = author_id));

ALTER TABLE pocket.banned_domains ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.billing_config ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.blocked_sites ENABLE ROW LEVEL SECURITY;

CREATE POLICY blocked_sites_no_direct ON pocket.blocked_sites USING (false) WITH CHECK (false);

ALTER TABLE pocket.blog_posts ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.boost_orders ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.boost_tiers ENABLE ROW LEVEL SECURITY;

CREATE POLICY broadcasts_no_client ON pocket.admin_broadcasts FOR SELECT TO authenticated USING (false);

ALTER TABLE pocket.campaign_updates_subscribers ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.checkout_attempts ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.chrnic_sessions ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.contact_messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "device manages own seen rows" ON pocket.seen_sites USING (true) WITH CHECK (true);

ALTER TABLE pocket.donations ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.email_send_log ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.email_send_state ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.email_unsubscribe_tokens ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.events ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.feedback ENABLE ROW LEVEL SECURITY;

CREATE POLICY feedback_no_direct ON pocket.feedback USING (false) WITH CHECK (false);

ALTER TABLE pocket.interactions ENABLE ROW LEVEL SECURITY;

CREATE POLICY msg_owner_select ON pocket.admin_messages FOR SELECT TO authenticated USING ((recipient_user_id = auth.uid()));

CREATE POLICY msg_owner_update_read ON pocket.admin_messages FOR UPDATE TO authenticated USING ((recipient_user_id = auth.uid())) WITH CHECK ((recipient_user_id = auth.uid()));

CREATE POLICY "owner edits submissions" ON pocket.submissions FOR UPDATE TO authenticated USING ((submitted_by = auth.uid())) WITH CHECK ((submitted_by = auth.uid()));

CREATE POLICY "owner manages links" ON pocket.profile_links TO authenticated USING ((auth.uid() = owner_id)) WITH CHECK ((auth.uid() = owner_id));

CREATE POLICY "owner reads messages" ON pocket.contact_messages FOR SELECT TO authenticated USING ((auth.uid() = owner_id));

CREATE POLICY "owner updates messages" ON pocket.contact_messages FOR UPDATE TO authenticated USING ((auth.uid() = owner_id)) WITH CHECK ((auth.uid() = owner_id));

ALTER TABLE pocket.paywall_variants ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.pending_notifications ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.petition_rate_events ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.petition_signatures ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.profile_links ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.profiles ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.saved_sites ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.seen_sites ENABLE ROW LEVEL SECURITY;

CREATE POLICY "service writes attempts" ON pocket.checkout_attempts USING (true) WITH CHECK (true);

ALTER TABLE pocket.sites ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.spam_reports ENABLE ROW LEVEL SECURITY;

CREATE POLICY spam_reports_no_direct ON pocket.spam_reports USING (false) WITH CHECK (false);

ALTER TABLE pocket.submissions ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.suppressed_emails ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.tm_campaign_config ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.user_category_affinity ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.user_mood_affinity ENABLE ROW LEVEL SECURITY;

CREATE POLICY user_mood_affinity_no_direct ON pocket.user_mood_affinity USING (false) WITH CHECK (false);

CREATE POLICY "users select own profile" ON pocket.profiles FOR SELECT TO authenticated USING ((auth.uid() = id));

CREATE POLICY "users update own profile" ON pocket.profiles FOR UPDATE TO authenticated USING ((auth.uid() = id)) WITH CHECK ((auth.uid() = id));

ALTER TABLE pocket.whats_new_posts ENABLE ROW LEVEL SECURITY;

ALTER TABLE pocket.whats_new_reactions ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA pocket TO anon;
GRANT USAGE ON SCHEMA pocket TO authenticated;
GRANT USAGE ON SCHEMA pocket TO service_role;

GRANT ALL ON FUNCTION pocket._paywall_variants_touch() TO anon;
GRANT ALL ON FUNCTION pocket._paywall_variants_touch() TO authenticated;
GRANT ALL ON FUNCTION pocket._paywall_variants_touch() TO service_role;

GRANT ALL ON FUNCTION pocket._set_boost_expires() TO anon;
GRANT ALL ON FUNCTION pocket._set_boost_expires() TO authenticated;
GRANT ALL ON FUNCTION pocket._set_boost_expires() TO service_role;

GRANT ALL ON FUNCTION pocket.activate_boost_on_site_live() TO anon;
GRANT ALL ON FUNCTION pocket.activate_boost_on_site_live() TO authenticated;
GRANT ALL ON FUNCTION pocket.activate_boost_on_site_live() TO service_role;

GRANT ALL ON FUNCTION pocket.admin_add_banned(p_token uuid, p_domain text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_add_banned(p_token uuid, p_domain text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_add_banned(p_token uuid, p_domain text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_add_donation(p_token uuid, p_amount_cents integer, p_name text, p_message text, p_created_at timestamp with time zone) TO anon;
GRANT ALL ON FUNCTION pocket.admin_add_donation(p_token uuid, p_amount_cents integer, p_name text, p_message text, p_created_at timestamp with time zone) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_add_donation(p_token uuid, p_amount_cents integer, p_name text, p_message text, p_created_at timestamp with time zone) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_apply_recategorization(p_token uuid, p_updates jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.admin_apply_recategorization(p_token uuid, p_updates jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_apply_recategorization(p_token uuid, p_updates jsonb) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_approve_submission(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_approve_submission(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_approve_submission(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_boost_dashboard(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_boost_dashboard(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_boost_dashboard(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_category_overview(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_category_overview(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_category_overview(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_delete_boost_tier(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_delete_boost_tier(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_delete_boost_tier(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_delete_paywall_variant(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_delete_paywall_variant(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_delete_paywall_variant(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_delete_site(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_delete_site(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_delete_site(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_delete_whats_new(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_delete_whats_new(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_delete_whats_new(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_duplicate_paywall_variant(p_token uuid, p_id uuid, p_new_key text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_duplicate_paywall_variant(p_token uuid, p_id uuid, p_new_key text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_duplicate_paywall_variant(p_token uuid, p_id uuid, p_new_key text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_engagement_report(p_token uuid, p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_engagement_report(p_token uuid, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_engagement_report(p_token uuid, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_export_sites(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_export_sites(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_export_sites(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_feature_usage(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_feature_usage(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_feature_usage(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_foryou_overview(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_foryou_overview(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_foryou_overview(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_account_stats(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_account_stats(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_account_stats(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_billing_config(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_billing_config(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_billing_config(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_boost_settings(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_boost_settings(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_boost_settings(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_engagement_config(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_engagement_config(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_engagement_config(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_foryou_config(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_foryou_config(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_foryou_config(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_moderation(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_moderation(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_moderation(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_profile_billing(p_token uuid, p_email text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_profile_billing(p_token uuid, p_email text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_profile_billing(p_token uuid, p_email text) TO service_role;

REVOKE ALL ON FUNCTION pocket.admin_get_promo_config(p_token uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.admin_get_promo_config(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_promo_config(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_rotation_config(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_rotation_config(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_rotation_config(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_settings(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_settings(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_settings(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_stats(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_stats(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_stats(p_token uuid) TO service_role;

GRANT ALL ON TABLE pocket.tm_campaign_config TO anon;
GRANT ALL ON TABLE pocket.tm_campaign_config TO authenticated;
GRANT ALL ON TABLE pocket.tm_campaign_config TO service_role;

GRANT ALL ON FUNCTION pocket.admin_get_tm_campaign(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_get_tm_campaign(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_get_tm_campaign(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_import_sites(p_token uuid, p_rows jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.admin_import_sites(p_token uuid, p_rows jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_import_sites(p_token uuid, p_rows jsonb) TO service_role;

GRANT ALL ON TABLE pocket.banned_domains TO anon;
GRANT ALL ON TABLE pocket.banned_domains TO authenticated;
GRANT ALL ON TABLE pocket.banned_domains TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_banned(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_banned(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_banned(p_token uuid) TO service_role;

GRANT ALL ON TABLE pocket.donations TO anon;
GRANT ALL ON TABLE pocket.donations TO authenticated;
GRANT ALL ON TABLE pocket.donations TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_donations(p_token uuid, p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_donations(p_token uuid, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_donations(p_token uuid, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_feedback(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_feedback(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_feedback(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_paywall_variants(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_paywall_variants(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_paywall_variants(p_token uuid) TO service_role;

GRANT ALL ON TABLE pocket.submissions TO anon;
GRANT ALL ON TABLE pocket.submissions TO authenticated;
GRANT ALL ON TABLE pocket.submissions TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_pending_submissions(p_token uuid, p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_pending_submissions(p_token uuid, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_pending_submissions(p_token uuid, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_petition_signatures(p_token uuid, p_status text, p_limit integer, p_offset integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_petition_signatures(p_token uuid, p_status text, p_limit integer, p_offset integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_petition_signatures(p_token uuid, p_status text, p_limit integer, p_offset integer) TO service_role;

GRANT ALL ON TABLE pocket.sites TO anon;
GRANT ALL ON TABLE pocket.sites TO authenticated;
GRANT ALL ON TABLE pocket.sites TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_sites(p_token uuid, p_search text, p_status text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_sites(p_token uuid, p_search text, p_status text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_sites(p_token uuid, p_search text, p_status text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_spam_sites(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_spam_sites(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_spam_sites(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_submissions(p_token uuid, p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_submissions(p_token uuid, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_submissions(p_token uuid, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_list_whats_new(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_list_whats_new(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_list_whats_new(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_mark_boost_refunded(p_token uuid, p_order_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_mark_boost_refunded(p_token uuid, p_order_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_mark_boost_refunded(p_token uuid, p_order_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_password_exists() TO anon;
GRANT ALL ON FUNCTION pocket.admin_password_exists() TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_password_exists() TO service_role;

GRANT ALL ON FUNCTION pocket.admin_paywall_results(p_token uuid, p_since timestamp with time zone) TO anon;
GRANT ALL ON FUNCTION pocket.admin_paywall_results(p_token uuid, p_since timestamp with time zone) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_paywall_results(p_token uuid, p_since timestamp with time zone) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_petition_stats(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_petition_stats(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_petition_stats(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_pin_exists() TO anon;
GRANT ALL ON FUNCTION pocket.admin_pin_exists() TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_pin_exists() TO service_role;

GRANT ALL ON FUNCTION pocket.admin_purge_orphaned_data(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_purge_orphaned_data(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_purge_orphaned_data(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_recalculate_stats(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_recalculate_stats(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_recalculate_stats(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_recategorize_candidates(p_token uuid, p_limit integer, p_only_other boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_recategorize_candidates(p_token uuid, p_limit integer, p_only_other boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_recategorize_candidates(p_token uuid, p_limit integer, p_only_other boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_reject_submission(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_reject_submission(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_reject_submission(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_remove_banned(p_token uuid, p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_remove_banned(p_token uuid, p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_remove_banned(p_token uuid, p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_donate_menu_item_enabled(p_token uuid, p_enabled boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_donate_menu_item_enabled(p_token uuid, p_enabled boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_donate_menu_item_enabled(p_token uuid, p_enabled boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_donation_bg(p_token uuid, p_variant text, p_url text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_donation_bg(p_token uuid, p_variant text, p_url text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_donation_bg(p_token uuid, p_variant text, p_url text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_embed_timeout(p_token uuid, p_ms integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_embed_timeout(p_token uuid, p_ms integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_embed_timeout(p_token uuid, p_ms integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_give_interstitial(p_token uuid, p_enabled boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_give_interstitial(p_token uuid, p_enabled boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_give_interstitial(p_token uuid, p_enabled boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_petition_name_hidden(p_token uuid, p_id uuid, p_hidden boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_petition_name_hidden(p_token uuid, p_id uuid, p_hidden boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_petition_name_hidden(p_token uuid, p_id uuid, p_hidden boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_petition_status(p_token uuid, p_id uuid, p_status text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_petition_status(p_token uuid, p_id uuid, p_status text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_petition_status(p_token uuid, p_id uuid, p_status text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_pro(p_token uuid, p_email text, p_is_pro boolean, p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_pro(p_token uuid, p_email text, p_is_pro boolean, p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_pro(p_token uuid, p_email text, p_is_pro boolean, p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_site_status(p_token uuid, p_id uuid, p_status text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_site_status(p_token uuid, p_id uuid, p_status text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_site_status(p_token uuid, p_id uuid, p_status text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_set_submission_mode(p_token uuid, p_mode text) TO anon;
GRANT ALL ON FUNCTION pocket.admin_set_submission_mode(p_token uuid, p_mode text) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_set_submission_mode(p_token uuid, p_mode text) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_site_counts(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_site_counts(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_site_counts(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_unenriched_count(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_unenriched_count(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_unenriched_count(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_untagged_count(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.admin_untagged_count(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_untagged_count(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_boost_settings(p_token uuid, p_config jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_boost_settings(p_token uuid, p_config jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_boost_settings(p_token uuid, p_config jsonb) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_donation_config(p_token uuid, p_enabled boolean, p_goal_cents integer, p_preset_1_cents integer, p_preset_2_cents integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_donation_config(p_token uuid, p_enabled boolean, p_goal_cents integer, p_preset_1_cents integer, p_preset_2_cents integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_donation_config(p_token uuid, p_enabled boolean, p_goal_cents integer, p_preset_1_cents integer, p_preset_2_cents integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_engagement_config(p_token uuid, p_boost_downvote_decay numeric, p_boost_kill_downvotes integer, p_promo_boost_downvote_decay numeric, p_promo_boost_kill_downvotes integer, p_promo_negative_multiplier numeric, p_promo_flat_penalty numeric, p_boost_kill_refund boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_engagement_config(p_token uuid, p_boost_downvote_decay numeric, p_boost_kill_downvotes integer, p_promo_boost_downvote_decay numeric, p_promo_boost_kill_downvotes integer, p_promo_negative_multiplier numeric, p_promo_flat_penalty numeric, p_boost_kill_refund boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_engagement_config(p_token uuid, p_boost_downvote_decay numeric, p_boost_kill_downvotes integer, p_promo_boost_downvote_decay numeric, p_promo_boost_kill_downvotes integer, p_promo_negative_multiplier numeric, p_promo_flat_penalty numeric, p_boost_kill_refund boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_foryou_config(p_token uuid, p_config jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_foryou_config(p_token uuid, p_config jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_foryou_config(p_token uuid, p_config jsonb) TO service_role;

REVOKE ALL ON FUNCTION pocket.admin_update_promo_config(p_token uuid, p_enabled boolean, p_threshold integer, p_fail_open boolean, p_allowlist text[], p_groups jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.admin_update_promo_config(p_token uuid, p_enabled boolean, p_threshold integer, p_fail_open boolean, p_allowlist text[], p_groups jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_promo_config(p_token uuid, p_enabled boolean, p_threshold integer, p_fail_open boolean, p_allowlist text[], p_groups jsonb) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_rotation_config(p_token uuid, p_hide_min integer, p_hide_ratio numeric, p_like_boost numeric) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_rotation_config(p_token uuid, p_hide_min integer, p_hide_ratio numeric, p_like_boost numeric) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_rotation_config(p_token uuid, p_hide_min integer, p_hide_ratio numeric, p_like_boost numeric) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_settings(p_token uuid, p_gemini_keys jsonb, p_feed_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_settings(p_token uuid, p_gemini_keys jsonb, p_feed_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_settings(p_token uuid, p_gemini_keys jsonb, p_feed_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_update_tm_campaign(p_token uuid, p_published boolean, p_evidence_cards_visible boolean, p_donation_source text, p_receiving_entity text, p_tax_status text, p_fund_purpose text, p_unused_funds_policy text, p_letter_version text, p_consent_version text, p_public_list_enabled boolean, p_redacted_correspondence_visible boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_update_tm_campaign(p_token uuid, p_published boolean, p_evidence_cards_visible boolean, p_donation_source text, p_receiving_entity text, p_tax_status text, p_fund_purpose text, p_unused_funds_policy text, p_letter_version text, p_consent_version text, p_public_list_enabled boolean, p_redacted_correspondence_visible boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_update_tm_campaign(p_token uuid, p_published boolean, p_evidence_cards_visible boolean, p_donation_source text, p_receiving_entity text, p_tax_status text, p_fund_purpose text, p_unused_funds_policy text, p_letter_version text, p_consent_version text, p_public_list_enabled boolean, p_redacted_correspondence_visible boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_upsert_boost_tier(p_token uuid, p_id uuid, p_name text, p_price_cents integer, p_impressions integer, p_active boolean, p_sort integer, p_duration_days integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_upsert_boost_tier(p_token uuid, p_id uuid, p_name text, p_price_cents integer, p_impressions integer, p_active boolean, p_sort integer, p_duration_days integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_upsert_boost_tier(p_token uuid, p_id uuid, p_name text, p_price_cents integer, p_impressions integer, p_active boolean, p_sort integer, p_duration_days integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_upsert_paywall_variant(p_token uuid, p_id uuid, p_key text, p_name text, p_enabled boolean, p_weight integer, p_trial_days integer, p_background_image_url text, p_headline text, p_subhead text, p_benefits jsonb, p_plans jsonb, p_sort integer) TO anon;
GRANT ALL ON FUNCTION pocket.admin_upsert_paywall_variant(p_token uuid, p_id uuid, p_key text, p_name text, p_enabled boolean, p_weight integer, p_trial_days integer, p_background_image_url text, p_headline text, p_subhead text, p_benefits jsonb, p_plans jsonb, p_sort integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_upsert_paywall_variant(p_token uuid, p_id uuid, p_key text, p_name text, p_enabled boolean, p_weight integer, p_trial_days integer, p_background_image_url text, p_headline text, p_subhead text, p_benefits jsonb, p_plans jsonb, p_sort integer) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_upsert_site(p_token uuid, p_id uuid, p_url text, p_title text, p_description text, p_category text, p_og_image text, p_status text, p_is_adult boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_upsert_site(p_token uuid, p_id uuid, p_url text, p_title text, p_description text, p_category text, p_og_image text, p_status text, p_is_adult boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_upsert_site(p_token uuid, p_id uuid, p_url text, p_title text, p_description text, p_category text, p_og_image text, p_status text, p_is_adult boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.admin_upsert_whats_new(p_token uuid, p_id uuid, p_title text, p_body_html text, p_published boolean) TO anon;
GRANT ALL ON FUNCTION pocket.admin_upsert_whats_new(p_token uuid, p_id uuid, p_title text, p_body_html text, p_published boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.admin_upsert_whats_new(p_token uuid, p_id uuid, p_title text, p_body_html text, p_published boolean) TO service_role;

REVOKE ALL ON FUNCTION pocket.apply_affinity(p_device_id text, p_category text, p_weight double precision) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.apply_affinity(p_device_id text, p_category text, p_weight double precision) TO authenticated;
GRANT ALL ON FUNCTION pocket.apply_affinity(p_device_id text, p_category text, p_weight double precision) TO service_role;

GRANT ALL ON FUNCTION pocket.apply_affinity_for_site(p_device_id text, p_site_id uuid, p_weight double precision) TO anon;
GRANT ALL ON FUNCTION pocket.apply_affinity_for_site(p_device_id text, p_site_id uuid, p_weight double precision) TO authenticated;
GRANT ALL ON FUNCTION pocket.apply_affinity_for_site(p_device_id text, p_site_id uuid, p_weight double precision) TO service_role;

GRANT ALL ON FUNCTION pocket.apply_boost_downvote(p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.apply_boost_downvote(p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.apply_boost_downvote(p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.apply_mood_learning(p_device_id text, p_site_id uuid, p_strength numeric) TO anon;
GRANT ALL ON FUNCTION pocket.apply_mood_learning(p_device_id text, p_site_id uuid, p_strength numeric) TO authenticated;
GRANT ALL ON FUNCTION pocket.apply_mood_learning(p_device_id text, p_site_id uuid, p_strength numeric) TO service_role;

GRANT ALL ON FUNCTION pocket.apply_subscription_state(p_user_id uuid, p_is_pro boolean, p_plan text, p_sub_status text, p_current_period_end timestamp with time zone, p_stripe_customer_id text, p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.apply_subscription_state(p_user_id uuid, p_is_pro boolean, p_plan text, p_sub_status text, p_current_period_end timestamp with time zone, p_stripe_customer_id text, p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.apply_subscription_state(p_user_id uuid, p_is_pro boolean, p_plan text, p_sub_status text, p_current_period_end timestamp with time zone, p_stripe_customer_id text, p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.change_admin_password(p_token uuid, p_new_password text) TO anon;
GRANT ALL ON FUNCTION pocket.change_admin_password(p_token uuid, p_new_password text) TO authenticated;
GRANT ALL ON FUNCTION pocket.change_admin_password(p_token uuid, p_new_password text) TO service_role;

GRANT ALL ON FUNCTION pocket.change_admin_pin(p_token uuid, p_new_pin text) TO anon;
GRANT ALL ON FUNCTION pocket.change_admin_pin(p_token uuid, p_new_pin text) TO authenticated;
GRANT ALL ON FUNCTION pocket.change_admin_pin(p_token uuid, p_new_pin text) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_broadcast_message(p_token uuid, p_subject text, p_body text, p_idempotency_key text) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_broadcast_message(p_token uuid, p_subject text, p_body text, p_idempotency_key text) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_broadcast_message(p_token uuid, p_subject text, p_body text, p_idempotency_key text) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_disable_boost(p_token uuid, p_order_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_disable_boost(p_token uuid, p_order_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_disable_boost(p_token uuid, p_order_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_get_account_stats(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_get_account_stats(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_get_account_stats(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_get_boost_dashboard(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_get_boost_dashboard(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_get_boost_dashboard(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_get_boost_leaderboard(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_get_boost_leaderboard(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_get_boost_leaderboard(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_get_booster_recipient_count(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_get_booster_recipient_count(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_get_booster_recipient_count(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_get_sent_log(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_get_sent_log(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_get_sent_log(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_logout(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_logout(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_logout(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_password_exists() TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_password_exists() TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_password_exists() TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_record_reboost(p_token uuid, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_record_reboost(p_token uuid, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_record_reboost(p_token uuid, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO service_role;

GRANT ALL ON FUNCTION pocket.chrnic_send_message(p_token uuid, p_recipient_user_id uuid, p_subject text, p_body text) TO anon;
GRANT ALL ON FUNCTION pocket.chrnic_send_message(p_token uuid, p_recipient_user_id uuid, p_subject text, p_body text) TO authenticated;
GRANT ALL ON FUNCTION pocket.chrnic_send_message(p_token uuid, p_recipient_user_id uuid, p_subject text, p_body text) TO service_role;

GRANT ALL ON FUNCTION pocket.clear_saved_sites(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.clear_saved_sites(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.clear_saved_sites(p_device_id text) TO service_role;

REVOKE ALL ON FUNCTION pocket.delete_email(queue_name text, message_id bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.delete_email(queue_name text, message_id bigint) TO anon;
GRANT ALL ON FUNCTION pocket.delete_email(queue_name text, message_id bigint) TO authenticated;
GRANT ALL ON FUNCTION pocket.delete_email(queue_name text, message_id bigint) TO service_role;

REVOKE ALL ON FUNCTION pocket.enqueue_email(queue_name text, payload jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.enqueue_email(queue_name text, payload jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.enqueue_email(queue_name text, payload jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.enqueue_email(queue_name text, payload jsonb) TO service_role;

GRANT ALL ON TABLE pocket.profiles TO anon;
GRANT ALL ON TABLE pocket.profiles TO authenticated;
GRANT ALL ON TABLE pocket.profiles TO service_role;

GRANT ALL ON FUNCTION pocket.ensure_my_profile(p_method text) TO anon;
GRANT ALL ON FUNCTION pocket.ensure_my_profile(p_method text) TO authenticated;
GRANT ALL ON FUNCTION pocket.ensure_my_profile(p_method text) TO service_role;

GRANT ALL ON FUNCTION pocket.ensure_profile_for_user(p_user_id uuid, p_email text, p_signup_method text) TO anon;
GRANT ALL ON FUNCTION pocket.ensure_profile_for_user(p_user_id uuid, p_email text, p_signup_method text) TO authenticated;
GRANT ALL ON FUNCTION pocket.ensure_profile_for_user(p_user_id uuid, p_email text, p_signup_method text) TO service_role;

GRANT ALL ON FUNCTION pocket.find_user_by_stripe_customer(p_customer_id text) TO anon;
GRANT ALL ON FUNCTION pocket.find_user_by_stripe_customer(p_customer_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.find_user_by_stripe_customer(p_customer_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.gen_profile_pin() TO anon;
GRANT ALL ON FUNCTION pocket.gen_profile_pin() TO authenticated;
GRANT ALL ON FUNCTION pocket.gen_profile_pin() TO service_role;

GRANT ALL ON FUNCTION pocket.get_active_paywall_variants() TO anon;
GRANT ALL ON FUNCTION pocket.get_active_paywall_variants() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_active_paywall_variants() TO service_role;

REVOKE ALL ON FUNCTION pocket.get_auth_user_status(p_email text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_auth_user_status(p_email text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_billing_price_ids() TO anon;
GRANT ALL ON FUNCTION pocket.get_billing_price_ids() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_billing_price_ids() TO service_role;

REVOKE ALL ON FUNCTION pocket.get_billing_webhook_secret() FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_billing_webhook_secret() TO service_role;

GRANT ALL ON FUNCTION pocket.get_boost_config() TO anon;
GRANT ALL ON FUNCTION pocket.get_boost_config() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_boost_config() TO service_role;

GRANT ALL ON FUNCTION pocket.get_discovery_queue(p_device_id text, p_limit integer, p_exclude_ids uuid[]) TO anon;
GRANT ALL ON FUNCTION pocket.get_discovery_queue(p_device_id text, p_limit integer, p_exclude_ids uuid[]) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_discovery_queue(p_device_id text, p_limit integer, p_exclude_ids uuid[]) TO service_role;

GRANT ALL ON FUNCTION pocket.get_donation_state() TO anon;
GRANT ALL ON FUNCTION pocket.get_donation_state() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_donation_state() TO service_role;

GRANT ALL ON FUNCTION pocket.get_mood_seed(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_mood_seed(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_mood_seed(p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_my_admin_messages() TO anon;
GRANT ALL ON FUNCTION pocket.get_my_admin_messages() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_admin_messages() TO service_role;

REVOKE ALL ON FUNCTION pocket.get_my_interactions(p_device_id text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_my_interactions(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_my_interactions(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_interactions(p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_my_profile() TO anon;
GRANT ALL ON FUNCTION pocket.get_my_profile() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_profile() TO service_role;

REVOKE ALL ON FUNCTION pocket.get_my_saved_ids(p_device_id text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_my_saved_ids(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_my_saved_ids(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_saved_ids(p_device_id text) TO service_role;

REVOKE ALL ON FUNCTION pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_saved_sites(p_device_id text, p_from integer, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.get_my_submissions(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_my_submissions(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_my_submissions(p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_paywall_variant_by_key(p_key text) TO anon;
GRANT ALL ON FUNCTION pocket.get_paywall_variant_by_key(p_key text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_paywall_variant_by_key(p_key text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_public_config() TO anon;
GRANT ALL ON FUNCTION pocket.get_public_config() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_public_config() TO service_role;

GRANT ALL ON FUNCTION pocket.get_public_profile(p_slug text) TO anon;
GRANT ALL ON FUNCTION pocket.get_public_profile(p_slug text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_public_profile(p_slug text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_stumble_debug_stats(p_device_id text, p_tags text[], p_organic_only boolean) TO anon;
GRANT ALL ON FUNCTION pocket.get_stumble_debug_stats(p_device_id text, p_tags text[], p_organic_only boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_stumble_debug_stats(p_device_id text, p_tags text[], p_organic_only boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.get_stumble_queue(p_device_id text, p_personalized boolean, p_limit integer, p_exclude_ids uuid[], p_mood_target jsonb, p_tags text[], p_organic_only boolean) TO anon;
GRANT ALL ON FUNCTION pocket.get_stumble_queue(p_device_id text, p_personalized boolean, p_limit integer, p_exclude_ids uuid[], p_mood_target jsonb, p_tags text[], p_organic_only boolean) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_stumble_queue(p_device_id text, p_personalized boolean, p_limit integer, p_exclude_ids uuid[], p_mood_target jsonb, p_tags text[], p_organic_only boolean) TO service_role;

GRANT ALL ON FUNCTION pocket.get_tag_filters() TO anon;
GRANT ALL ON FUNCTION pocket.get_tag_filters() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_tag_filters() TO service_role;

GRANT ALL ON FUNCTION pocket.get_taste_vector(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_taste_vector(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_taste_vector(p_device_id text) TO service_role;

REVOKE ALL ON FUNCTION pocket.get_tm_campaign_config() FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.get_tm_campaign_config() TO anon;
GRANT ALL ON FUNCTION pocket.get_tm_campaign_config() TO authenticated;
GRANT ALL ON FUNCTION pocket.get_tm_campaign_config() TO service_role;

GRANT ALL ON FUNCTION pocket.get_trending_submissions(p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.get_trending_submissions(p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_trending_submissions(p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.get_user_id_by_email(p_email text) TO anon;
GRANT ALL ON FUNCTION pocket.get_user_id_by_email(p_email text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_user_id_by_email(p_email text) TO service_role;

GRANT ALL ON FUNCTION pocket.get_whats_new(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.get_whats_new(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.get_whats_new(p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.is_admin_token_valid(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.is_admin_token_valid(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.is_admin_token_valid(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.is_chrnic_token_valid(p_token uuid) TO anon;
GRANT ALL ON FUNCTION pocket.is_chrnic_token_valid(p_token uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.is_chrnic_token_valid(p_token uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.is_reserved_slug(p_slug text) TO anon;
GRANT ALL ON FUNCTION pocket.is_reserved_slug(p_slug text) TO authenticated;
GRANT ALL ON FUNCTION pocket.is_reserved_slug(p_slug text) TO service_role;

GRANT ALL ON FUNCTION pocket.mark_admin_message_read(p_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.mark_admin_message_read(p_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.mark_admin_message_read(p_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.merge_device_bookmarks_to_user(p_user_id uuid, p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.merge_device_bookmarks_to_user(p_user_id uuid, p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.merge_device_bookmarks_to_user(p_user_id uuid, p_device_id text) TO service_role;

REVOKE ALL ON FUNCTION pocket.move_to_dlq(source_queue text, dlq_name text, message_id bigint, payload jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.move_to_dlq(source_queue text, dlq_name text, message_id bigint, payload jsonb) TO anon;
GRANT ALL ON FUNCTION pocket.move_to_dlq(source_queue text, dlq_name text, message_id bigint, payload jsonb) TO authenticated;
GRANT ALL ON FUNCTION pocket.move_to_dlq(source_queue text, dlq_name text, message_id bigint, payload jsonb) TO service_role;

REVOKE ALL ON FUNCTION pocket.petition_public_count() FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.petition_public_count() TO anon;
GRANT ALL ON FUNCTION pocket.petition_public_count() TO authenticated;
GRANT ALL ON FUNCTION pocket.petition_public_count() TO service_role;

REVOKE ALL ON FUNCTION pocket.petition_public_list(p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.petition_public_list(p_limit integer) TO anon;
GRANT ALL ON FUNCTION pocket.petition_public_list(p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.petition_public_list(p_limit integer) TO service_role;

GRANT ALL ON FUNCTION pocket.promote_due_blog_posts() TO anon;
GRANT ALL ON FUNCTION pocket.promote_due_blog_posts() TO authenticated;
GRANT ALL ON FUNCTION pocket.promote_due_blog_posts() TO service_role;

REVOKE ALL ON FUNCTION pocket.read_email_batch(queue_name text, batch_size integer, vt integer) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.read_email_batch(queue_name text, batch_size integer, vt integer) TO anon;
GRANT ALL ON FUNCTION pocket.read_email_batch(queue_name text, batch_size integer, vt integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.read_email_batch(queue_name text, batch_size integer, vt integer) TO service_role;

GRANT ALL ON FUNCTION pocket.record_boost_event(p_device_id text, p_kind text, p_tier text) TO anon;
GRANT ALL ON FUNCTION pocket.record_boost_event(p_device_id text, p_kind text, p_tier text) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_boost_event(p_device_id text, p_kind text, p_tier text) TO service_role;

GRANT ALL ON FUNCTION pocket.record_discovery(p_device_id text, p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.record_discovery(p_device_id text, p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_discovery(p_device_id text, p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.record_downvote(p_device_id text, p_site_id uuid, p_kind text) TO anon;
GRANT ALL ON FUNCTION pocket.record_downvote(p_device_id text, p_site_id uuid, p_kind text) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_downvote(p_device_id text, p_site_id uuid, p_kind text) TO service_role;

GRANT ALL ON FUNCTION pocket.record_dwell(p_device_id text, p_site_id uuid, p_dwell_seconds double precision) TO anon;
GRANT ALL ON FUNCTION pocket.record_dwell(p_device_id text, p_site_id uuid, p_dwell_seconds double precision) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_dwell(p_device_id text, p_site_id uuid, p_dwell_seconds double precision) TO service_role;

GRANT ALL ON FUNCTION pocket.record_embed_block(p_device_id text, p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.record_embed_block(p_device_id text, p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_embed_block(p_device_id text, p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.record_event(p_device_id text, p_kind text, p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.record_event(p_device_id text, p_kind text, p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_event(p_device_id text, p_kind text, p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.record_interaction(p_device_id text, p_site_id uuid, p_action text) TO anon;
GRANT ALL ON FUNCTION pocket.record_interaction(p_device_id text, p_site_id uuid, p_action text) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_interaction(p_device_id text, p_site_id uuid, p_action text) TO service_role;

GRANT ALL ON FUNCTION pocket.record_my_reboost(p_device_id text, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO anon;
GRANT ALL ON FUNCTION pocket.record_my_reboost(p_device_id text, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_my_reboost(p_device_id text, p_source_order_id uuid, p_payment_intent_id text, p_amount_cents integer, p_impressions integer) TO service_role;

GRANT ALL ON FUNCTION pocket.record_paywall_event(p_device_id text, p_kind text, p_variant_key text, p_interval text) TO anon;
GRANT ALL ON FUNCTION pocket.record_paywall_event(p_device_id text, p_kind text, p_variant_key text, p_interval text) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_paywall_event(p_device_id text, p_kind text, p_variant_key text, p_interval text) TO service_role;

GRANT ALL ON FUNCTION pocket.record_stumble(p_device_id text, p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.record_stumble(p_device_id text, p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.record_stumble(p_device_id text, p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.reset_discovery_history(p_device_id text) TO anon;
GRANT ALL ON FUNCTION pocket.reset_discovery_history(p_device_id text) TO authenticated;
GRANT ALL ON FUNCTION pocket.reset_discovery_history(p_device_id text) TO service_role;

GRANT ALL ON FUNCTION pocket.resolve_paywall_plan(p_variant_key text, p_interval text) TO anon;
GRANT ALL ON FUNCTION pocket.resolve_paywall_plan(p_variant_key text, p_interval text) TO authenticated;
GRANT ALL ON FUNCTION pocket.resolve_paywall_plan(p_variant_key text, p_interval text) TO service_role;

GRANT ALL ON FUNCTION pocket.set_billing_config(p_monthly text, p_yearly text, p_weekly text, p_mode text) TO anon;
GRANT ALL ON FUNCTION pocket.set_billing_config(p_monthly text, p_yearly text, p_weekly text, p_mode text) TO authenticated;
GRANT ALL ON FUNCTION pocket.set_billing_config(p_monthly text, p_yearly text, p_weekly text, p_mode text) TO service_role;

REVOKE ALL ON FUNCTION pocket.set_billing_webhook(p_endpoint_id text, p_secret text, p_url text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.set_billing_webhook(p_endpoint_id text, p_secret text, p_url text) TO service_role;

REVOKE ALL ON FUNCTION pocket.set_initial_admin_password(p_password text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.set_initial_admin_password(p_password text) TO service_role;

REVOKE ALL ON FUNCTION pocket.set_initial_admin_pin(p_pin text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.set_initial_admin_pin(p_pin text) TO service_role;

REVOKE ALL ON FUNCTION pocket.set_initial_chrnic_password(p_pin text, p_password text) FROM PUBLIC;
GRANT ALL ON FUNCTION pocket.set_initial_chrnic_password(p_pin text, p_password text) TO service_role;

GRANT ALL ON FUNCTION pocket.set_my_assigned_variant(p_variant_key text) TO anon;
GRANT ALL ON FUNCTION pocket.set_my_assigned_variant(p_variant_key text) TO authenticated;
GRANT ALL ON FUNCTION pocket.set_my_assigned_variant(p_variant_key text) TO service_role;

GRANT ALL ON FUNCTION pocket.set_my_username(p_username text) TO anon;
GRANT ALL ON FUNCTION pocket.set_my_username(p_username text) TO authenticated;
GRANT ALL ON FUNCTION pocket.set_my_username(p_username text) TO service_role;

GRANT ALL ON FUNCTION pocket.submit_contact_message(p_owner uuid, p_name text, p_email text, p_message text) TO anon;
GRANT ALL ON FUNCTION pocket.submit_contact_message(p_owner uuid, p_name text, p_email text, p_message text) TO authenticated;
GRANT ALL ON FUNCTION pocket.submit_contact_message(p_owner uuid, p_name text, p_email text, p_message text) TO service_role;

GRANT ALL ON FUNCTION pocket.submit_feedback(p_device_id text, p_kind text, p_message text, p_email text) TO anon;
GRANT ALL ON FUNCTION pocket.submit_feedback(p_device_id text, p_kind text, p_message text, p_email text) TO authenticated;
GRANT ALL ON FUNCTION pocket.submit_feedback(p_device_id text, p_kind text, p_message text, p_email text) TO service_role;

GRANT ALL ON FUNCTION pocket.sync_variant_prices_from_billing_config() TO anon;
GRANT ALL ON FUNCTION pocket.sync_variant_prices_from_billing_config() TO authenticated;
GRANT ALL ON FUNCTION pocket.sync_variant_prices_from_billing_config() TO service_role;

GRANT ALL ON FUNCTION pocket.toggle_save(p_device_id text, p_site_id uuid) TO anon;
GRANT ALL ON FUNCTION pocket.toggle_save(p_device_id text, p_site_id uuid) TO authenticated;
GRANT ALL ON FUNCTION pocket.toggle_save(p_device_id text, p_site_id uuid) TO service_role;

GRANT ALL ON FUNCTION pocket.toggle_whats_new_reaction(p_device_id text, p_post_id uuid, p_emoji text) TO anon;
GRANT ALL ON FUNCTION pocket.toggle_whats_new_reaction(p_device_id text, p_post_id uuid, p_emoji text) TO authenticated;
GRANT ALL ON FUNCTION pocket.toggle_whats_new_reaction(p_device_id text, p_post_id uuid, p_emoji text) TO service_role;

GRANT ALL ON FUNCTION pocket.touch_profile_updated_at() TO anon;
GRANT ALL ON FUNCTION pocket.touch_profile_updated_at() TO authenticated;
GRANT ALL ON FUNCTION pocket.touch_profile_updated_at() TO service_role;

GRANT ALL ON FUNCTION pocket.verify_admin(p_pin text, p_password text) TO anon;
GRANT ALL ON FUNCTION pocket.verify_admin(p_pin text, p_password text) TO authenticated;
GRANT ALL ON FUNCTION pocket.verify_admin(p_pin text, p_password text) TO service_role;

GRANT ALL ON FUNCTION pocket.verify_admin_pin(p_pin text) TO anon;
GRANT ALL ON FUNCTION pocket.verify_admin_pin(p_pin text) TO authenticated;
GRANT ALL ON FUNCTION pocket.verify_admin_pin(p_pin text) TO service_role;

GRANT ALL ON FUNCTION pocket.verify_chrnic(p_pin text, p_password text) TO anon;
GRANT ALL ON FUNCTION pocket.verify_chrnic(p_pin text, p_password text) TO authenticated;
GRANT ALL ON FUNCTION pocket.verify_chrnic(p_pin text, p_password text) TO service_role;

GRANT ALL ON TABLE pocket.admin_broadcasts TO anon;
GRANT ALL ON TABLE pocket.admin_broadcasts TO authenticated;
GRANT ALL ON TABLE pocket.admin_broadcasts TO service_role;

GRANT ALL ON TABLE pocket.admin_messages TO anon;
GRANT ALL ON TABLE pocket.admin_messages TO authenticated;
GRANT ALL ON TABLE pocket.admin_messages TO service_role;

GRANT ALL ON TABLE pocket.admin_sessions TO anon;
GRANT ALL ON TABLE pocket.admin_sessions TO authenticated;
GRANT ALL ON TABLE pocket.admin_sessions TO service_role;

GRANT ALL ON TABLE pocket.app_settings TO anon;
GRANT ALL ON TABLE pocket.app_settings TO authenticated;
GRANT ALL ON TABLE pocket.app_settings TO service_role;

GRANT ALL ON TABLE pocket.billing_config TO anon;
GRANT ALL ON TABLE pocket.billing_config TO authenticated;
GRANT ALL ON TABLE pocket.billing_config TO service_role;

GRANT ALL ON TABLE pocket.blocked_sites TO anon;
GRANT ALL ON TABLE pocket.blocked_sites TO authenticated;
GRANT ALL ON TABLE pocket.blocked_sites TO service_role;

GRANT ALL ON TABLE pocket.blog_posts TO anon;
GRANT ALL ON TABLE pocket.blog_posts TO authenticated;
GRANT ALL ON TABLE pocket.blog_posts TO service_role;

GRANT ALL ON TABLE pocket.boost_orders TO anon;
GRANT ALL ON TABLE pocket.boost_orders TO authenticated;
GRANT ALL ON TABLE pocket.boost_orders TO service_role;

GRANT ALL ON TABLE pocket.boost_tiers TO anon;
GRANT ALL ON TABLE pocket.boost_tiers TO authenticated;
GRANT ALL ON TABLE pocket.boost_tiers TO service_role;

GRANT ALL ON TABLE pocket.campaign_updates_subscribers TO anon;
GRANT ALL ON TABLE pocket.campaign_updates_subscribers TO authenticated;
GRANT ALL ON TABLE pocket.campaign_updates_subscribers TO service_role;

GRANT ALL ON TABLE pocket.checkout_attempts TO anon;
GRANT ALL ON TABLE pocket.checkout_attempts TO authenticated;
GRANT ALL ON TABLE pocket.checkout_attempts TO service_role;

GRANT ALL ON TABLE pocket.chrnic_sessions TO anon;
GRANT ALL ON TABLE pocket.chrnic_sessions TO authenticated;
GRANT ALL ON TABLE pocket.chrnic_sessions TO service_role;

GRANT ALL ON TABLE pocket.contact_messages TO anon;
GRANT ALL ON TABLE pocket.contact_messages TO authenticated;
GRANT ALL ON TABLE pocket.contact_messages TO service_role;

GRANT ALL ON TABLE pocket.email_send_log TO anon;
GRANT ALL ON TABLE pocket.email_send_log TO authenticated;
GRANT ALL ON TABLE pocket.email_send_log TO service_role;

GRANT ALL ON TABLE pocket.email_send_state TO anon;
GRANT ALL ON TABLE pocket.email_send_state TO authenticated;
GRANT ALL ON TABLE pocket.email_send_state TO service_role;

GRANT ALL ON TABLE pocket.email_unsubscribe_tokens TO anon;
GRANT ALL ON TABLE pocket.email_unsubscribe_tokens TO authenticated;
GRANT ALL ON TABLE pocket.email_unsubscribe_tokens TO service_role;

GRANT ALL ON TABLE pocket.events TO anon;
GRANT ALL ON TABLE pocket.events TO authenticated;
GRANT ALL ON TABLE pocket.events TO service_role;

GRANT ALL ON TABLE pocket.feedback TO anon;
GRANT ALL ON TABLE pocket.feedback TO authenticated;
GRANT ALL ON TABLE pocket.feedback TO service_role;

GRANT ALL ON TABLE pocket.interactions TO anon;
GRANT ALL ON TABLE pocket.interactions TO authenticated;
GRANT ALL ON TABLE pocket.interactions TO service_role;

GRANT ALL ON TABLE pocket.paywall_variants TO anon;
GRANT ALL ON TABLE pocket.paywall_variants TO authenticated;
GRANT ALL ON TABLE pocket.paywall_variants TO service_role;

GRANT ALL ON TABLE pocket.pending_notifications TO anon;
GRANT ALL ON TABLE pocket.pending_notifications TO authenticated;
GRANT ALL ON TABLE pocket.pending_notifications TO service_role;

GRANT ALL ON TABLE pocket.petition_rate_events TO anon;
GRANT ALL ON TABLE pocket.petition_rate_events TO authenticated;
GRANT ALL ON TABLE pocket.petition_rate_events TO service_role;

GRANT ALL ON TABLE pocket.petition_signatures TO anon;
GRANT ALL ON TABLE pocket.petition_signatures TO authenticated;
GRANT ALL ON TABLE pocket.petition_signatures TO service_role;

GRANT ALL ON TABLE pocket.profile_links TO anon;
GRANT ALL ON TABLE pocket.profile_links TO authenticated;
GRANT ALL ON TABLE pocket.profile_links TO service_role;

GRANT ALL ON TABLE pocket.saved_sites TO anon;
GRANT ALL ON TABLE pocket.saved_sites TO authenticated;
GRANT ALL ON TABLE pocket.saved_sites TO service_role;

GRANT ALL ON TABLE pocket.seen_sites TO anon;
GRANT ALL ON TABLE pocket.seen_sites TO authenticated;
GRANT ALL ON TABLE pocket.seen_sites TO service_role;

GRANT ALL ON TABLE pocket.spam_reports TO anon;
GRANT ALL ON TABLE pocket.spam_reports TO authenticated;
GRANT ALL ON TABLE pocket.spam_reports TO service_role;

GRANT ALL ON TABLE pocket.suppressed_emails TO anon;
GRANT ALL ON TABLE pocket.suppressed_emails TO authenticated;
GRANT ALL ON TABLE pocket.suppressed_emails TO service_role;

GRANT ALL ON TABLE pocket.user_category_affinity TO anon;
GRANT ALL ON TABLE pocket.user_category_affinity TO authenticated;
GRANT ALL ON TABLE pocket.user_category_affinity TO service_role;

GRANT ALL ON TABLE pocket.user_mood_affinity TO anon;
GRANT ALL ON TABLE pocket.user_mood_affinity TO authenticated;
GRANT ALL ON TABLE pocket.user_mood_affinity TO service_role;

GRANT ALL ON TABLE pocket.whats_new_posts TO anon;
GRANT ALL ON TABLE pocket.whats_new_posts TO authenticated;
GRANT ALL ON TABLE pocket.whats_new_posts TO service_role;

GRANT ALL ON TABLE pocket.whats_new_reactions TO anon;
GRANT ALL ON TABLE pocket.whats_new_reactions TO authenticated;
GRANT ALL ON TABLE pocket.whats_new_reactions TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON SEQUENCES TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON FUNCTIONS TO service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA pocket GRANT ALL ON TABLES TO service_role;


-- Objects outside the `pocket` schema. Named with a pocket prefix so they
-- cannot clash with what other apps in the same project already own.
insert into storage.buckets (id, name, public) values ('blog-images', 'blog-images', true) on conflict (id) do nothing;
drop policy if exists "pocket Public read donation-backgrounds" on storage.objects;
create policy "pocket Public read donation-backgrounds" on storage.objects as PERMISSIVE for SELECT to public using ((bucket_id = 'donation-backgrounds'::text));
drop policy if exists "pocket blog-images owner delete" on storage.objects;
create policy "pocket blog-images owner delete" on storage.objects as PERMISSIVE for DELETE to authenticated using (((bucket_id = 'blog-images'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));
drop policy if exists "pocket blog-images owner insert" on storage.objects;
create policy "pocket blog-images owner insert" on storage.objects as PERMISSIVE for INSERT to authenticated with check (((bucket_id = 'blog-images'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));
drop policy if exists "pocket blog-images owner update" on storage.objects;
create policy "pocket blog-images owner update" on storage.objects as PERMISSIVE for UPDATE to authenticated using (((bucket_id = 'blog-images'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text))) with check (((bucket_id = 'blog-images'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text)));
drop policy if exists "pocket blog-images public read" on storage.objects;
create policy "pocket blog-images public read" on storage.objects as PERMISSIVE for SELECT to public using ((bucket_id = 'blog-images'::text));
drop policy if exists "pocket paywall-backgrounds public read" on storage.objects;
create policy "pocket paywall-backgrounds public read" on storage.objects as PERMISSIVE for SELECT to anon, authenticated using ((bucket_id = 'paywall-backgrounds'::text));
drop policy if exists "pocket whats-new-images public read" on storage.objects;
create policy "pocket whats-new-images public read" on storage.objects as PERMISSIVE for SELECT to public using ((bucket_id = 'whats-new-images'::text));
do $$ begin perform pgmq.create('pocket_auth_emails'); exception when others then null; end $$;
do $$ begin perform pgmq.create('pocket_transactional_emails'); exception when others then null; end $$;
do $$ begin perform pgmq.create('pocket_auth_emails_dlq'); exception when others then null; end $$;
do $$ begin perform pgmq.create('pocket_transactional_emails_dlq'); exception when others then null; end $$;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from cron.job where jobname = 'pocket-promote-due-blog-posts') then
      perform cron.unschedule('pocket-promote-due-blog-posts');
    end if;
    perform cron.schedule('pocket-promote-due-blog-posts', '* * * * *', 'select pocket.promote_due_blog_posts();');
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'pocket' and tablename = 'submissions') then
    alter publication supabase_realtime add table pocket.submissions;
  end if;
end $$;
