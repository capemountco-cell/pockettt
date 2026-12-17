// Confirms a lifetime-Pro payment with Stripe and grants Pro.
//
// Called by the app when Stripe sends someone back (with the session id), and
// again whenever a signed-in account without Pro opens the app -- so a payer
// who closed the tab before the redirect still gets access, by checking the
// sessions pocket-checkout recorded for them. No webhook is needed.
//
// Pro is granted only when Stripe itself says the session is paid, belongs to
// this app, is for at least the full price, and was created for the account
// whose token made this request.
import { createClient } from "jsr:@supabase/supabase-js@2";

const PRICE_CENTS = 1999;

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

type StripeSession = {
  id: string;
  payment_status?: string;
  status?: string;
  client_reference_id?: string | null;
  amount_total?: number | null;
  currency?: string | null;
  customer?: string | null;
  metadata?: Record<string, string> | null;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pocket" },
  });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: userData, error: userError } = await admin.auth.getUser(token);
  const user = userData?.user;
  if (userError || !user) return json({ ok: false, error: "sign_in_required" }, 401);

  const { data: profile } = await admin.from("profiles").select("is_pro").eq("id", user.id).maybeSingle();
  if (profile?.is_pro) return json({ ok: true, is_pro: true });

  const stripeKey = Deno.env.get("POCKET_STRIPE_SECRET_KEY");
  if (!stripeKey) return json({ ok: true, is_pro: false, error: "not_configured" });

  let body: { session_id?: unknown } = {};
  try {
    body = await req.json();
  } catch {
    /* empty body: check recorded sessions */
  }

  const candidates = new Set<string>();
  if (typeof body.session_id === "string" && /^cs_[A-Za-z0-9_]+$/.test(body.session_id)) {
    candidates.add(body.session_id);
  }
  const { data: rows } = await admin
    .from("purchases")
    .select("stripe_session_id")
    .eq("user_id", user.id)
    .eq("status", "open")
    .order("created_at", { ascending: false })
    .limit(5);
  for (const r of rows ?? []) candidates.add(r.stripe_session_id as string);

  for (const id of candidates) {
    const res = await fetch(`https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(id)}`, {
      headers: { Authorization: `Bearer ${stripeKey}` },
    });
    if (!res.ok) continue;
    const s = (await res.json()) as StripeSession;

    const paid =
      s.payment_status === "paid" &&
      s.client_reference_id === user.id &&
      s.metadata?.app === "pocket" &&
      s.metadata?.product === "pro_lifetime" &&
      (s.amount_total ?? 0) >= PRICE_CENTS &&
      (s.currency ?? "").toLowerCase() === "usd";

    if (!paid) {
      if (s.status === "expired") {
        await admin.from("purchases").update({ status: "expired" }).eq("stripe_session_id", s.id);
      }
      continue;
    }

    const customer = typeof s.customer === "string" ? s.customer : null;
    await admin.from("purchases").upsert({
      stripe_session_id: s.id,
      user_id: user.id,
      device_id: s.metadata?.device_id || null,
      amount_cents: s.amount_total,
      currency: s.currency,
      status: "paid",
      stripe_customer_id: customer,
      paid_at: new Date().toISOString(),
    });

    const { error } = await admin.rpc("apply_subscription_state", {
      p_user_id: user.id,
      p_is_pro: true,
      p_plan: "lifetime",
      p_sub_status: "paid",
      p_current_period_end: null,
      p_stripe_customer_id: customer,
      p_device_id: s.metadata?.device_id || null,
    });
    if (error) {
      console.error("apply_subscription_state failed", error.message);
      return json({ ok: false, error: "grant_failed" }, 500);
    }
    return json({ ok: true, is_pro: true });
  }

  return json({ ok: true, is_pro: false });
});
