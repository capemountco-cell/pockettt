// Reads the account's subscription from Stripe and sets Pro to match.
//
// No webhook: the app calls this when Stripe sends someone back, and whenever
// a signed-in account without current access opens the app. Access is stored
// with an end time (profiles.current_period_end) and has_pro_access() stops
// granting it after that, so a cancelled or unpaid subscription lapses on its
// own; a renewed one is picked up the next time this runs.
//
// Pro is granted only for a subscription Stripe reports as trialing or active,
// created by pocket-checkout for the account whose token made this request.
import { createClient } from "jsr:@supabase/supabase-js@2";

// Lets a renewal charge settle before access is considered over.
const GRACE_MS = 60 * 60 * 1000;

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });

type StripeSession = {
  id: string;
  status?: string;
  mode?: string;
  client_reference_id?: string | null;
  customer?: string | null;
  subscription?: string | null;
  metadata?: Record<string, string> | null;
};

type StripeSubscription = {
  id: string;
  status: string;
  customer?: string | null;
  cancel_at_period_end?: boolean;
  trial_end?: number | null;
  current_period_end?: number | null;
  items?: { data?: { current_period_end?: number | null }[] };
  metadata?: Record<string, string> | null;
};

function periodEnd(s: StripeSubscription): number | null {
  // Newer API versions moved current_period_end onto the subscription items.
  const fromItems = s.items?.data?.map((i) => i.current_period_end ?? 0) ?? [];
  const candidates = [s.current_period_end ?? 0, s.trial_end ?? 0, ...fromItems];
  const end = Math.max(...candidates);
  return end > 0 ? end : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false }, db: { schema: "pocket" } },
  );

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: userData, error: userError } = await admin.auth.getUser(token);
  const user = userData?.user;
  if (userError || !user) return json({ ok: false, error: "sign_in_required" }, 401);

  const stripeKey = Deno.env.get("POCKET_STRIPE_SECRET_KEY");
  if (!stripeKey) return json({ ok: true, is_pro: false, error: "not_configured" });
  const stripe = async <T>(path: string): Promise<T | null> => {
    const res = await fetch(`https://api.stripe.com/v1/${path}`, {
      headers: { Authorization: `Bearer ${stripeKey}` },
    });
    return res.ok ? ((await res.json()) as T) : null;
  };

  let body: { session_id?: unknown } = {};
  try {
    body = await req.json();
  } catch {
    /* empty body: check what is on record */
  }

  // 1. Completed checkouts that have not been linked to a subscription yet.
  const sessionIds = new Set<string>();
  if (typeof body.session_id === "string" && /^cs_[A-Za-z0-9_]+$/.test(body.session_id)) {
    sessionIds.add(body.session_id);
  }
  const { data: openRows } = await admin
    .from("purchases")
    .select("stripe_session_id")
    .eq("user_id", user.id)
    .eq("status", "open")
    .order("created_at", { ascending: false })
    .limit(5);
  for (const r of openRows ?? []) sessionIds.add(r.stripe_session_id as string);

  for (const id of sessionIds) {
    const s = await stripe<StripeSession>(`checkout/sessions/${encodeURIComponent(id)}`);
    if (!s) continue;
    if (s.status === "expired") {
      await admin.from("purchases").update({ status: "expired" }).eq("stripe_session_id", s.id);
      continue;
    }
    const ours =
      s.status === "complete" &&
      s.mode === "subscription" &&
      s.client_reference_id === user.id &&
      s.metadata?.app === "pocket" &&
      typeof s.subscription === "string";
    if (!ours) continue;
    await admin.from("purchases").upsert({
      stripe_session_id: s.id,
      user_id: user.id,
      device_id: s.metadata?.device_id || null,
      product: "pro_weekly",
      status: "subscribed",
      stripe_subscription_id: s.subscription,
      stripe_customer_id: typeof s.customer === "string" ? s.customer : null,
      trial: s.metadata?.trial === "1",
      paid_at: new Date().toISOString(),
    });
  }

  // 2. Every subscription this account has had: grant from the best one.
  const { data: subRows } = await admin
    .from("purchases")
    .select("stripe_subscription_id, device_id")
    .eq("user_id", user.id)
    .not("stripe_subscription_id", "is", null)
    .order("created_at", { ascending: false })
    .limit(5);
  if (!subRows?.length) return json({ ok: true, is_pro: false });

  let best: StripeSubscription | null = null;
  let latest: StripeSubscription | null = null;
  for (const row of subRows) {
    const sub = await stripe<StripeSubscription>(
      `subscriptions/${encodeURIComponent(row.stripe_subscription_id as string)}`,
    );
    if (!sub || sub.metadata?.app !== "pocket" || sub.metadata?.user_id !== user.id) continue;
    latest ??= sub;
    if (sub.status === "trialing" || sub.status === "active") {
      if (!best || (periodEnd(sub) ?? 0) > (periodEnd(best) ?? 0)) best = sub;
    }
  }
  const chosen = best ?? latest;
  if (!chosen) return json({ ok: true, is_pro: false });

  const end = periodEnd(chosen);
  const isPro = best !== null && end !== null;
  const { error } = await admin.rpc("apply_subscription_state", {
    p_user_id: user.id,
    p_is_pro: isPro,
    p_plan: "weekly",
    p_sub_status: chosen.status,
    p_current_period_end: end ? new Date(end * 1000 + GRACE_MS).toISOString() : null,
    p_stripe_customer_id: typeof chosen.customer === "string" ? chosen.customer : null,
    p_device_id: subRows[0]?.device_id ?? null,
  });
  if (error) {
    console.error("apply_subscription_state failed", error.message);
    return json({ ok: false, error: "grant_failed" }, 500);
  }

  return json({
    ok: true,
    is_pro: isPro,
    status: chosen.status,
    renews: !chosen.cancel_at_period_end,
    current_period_end: end ? new Date(end * 1000).toISOString() : null,
  });
});
