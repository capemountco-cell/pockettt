// Starts a Stripe Checkout session for lifetime Pro ($19.99, one payment).
// The signed-in user is read from their own access token, never from the
// request body, and is pinned to the session as client_reference_id so that
// pocket-verify-purchase can only ever grant Pro to the account that paid.
//
// Needs the POCKET_STRIPE_SECRET_KEY secret on the kazaa project. It carries a
// pocket- prefix because edge-function secrets are shared by every app there.
import { createClient } from "jsr:@supabase/supabase-js@2";

const PRICE_CENTS = 1999;
const CURRENCY = "usd";
const PRODUCT_NAME = "Pocket Pro — lifetime access";
const PRODUCT_DESCRIPTION = "One payment. No ads, ever. Keeps Pocket online and in development.";

const ALLOWED_ORIGINS = [
  /^https:\/\/(www\.)?p-o-c-k-e-t\.com$/,
  /^https:\/\/pockettt\.lovable\.app$/,
  /^https:\/\/[a-z0-9-]+--22e0a8b9-c50f-43bf-9d34-6c84f78013c5\.lovable\.app$/,
  /^http:\/\/localhost(:\d+)?$/,
];
const DEFAULT_ORIGIN = "https://p-o-c-k-e-t.com";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  const stripeKey = Deno.env.get("POCKET_STRIPE_SECRET_KEY");
  if (!stripeKey) return json({ ok: false, error: "not_configured" }, 503);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pocket" },
  });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: userData, error: userError } = await admin.auth.getUser(token);
  const user = userData?.user;
  if (userError || !user) return json({ ok: false, error: "sign_in_required" }, 401);

  let body: { device_id?: unknown; origin?: unknown } = {};
  try {
    body = await req.json();
  } catch {
    /* empty body is fine */
  }
  const deviceId = typeof body.device_id === "string" ? body.device_id.slice(0, 100) : "";
  const requested = typeof body.origin === "string" ? body.origin : "";
  const origin = ALLOWED_ORIGINS.some((re) => re.test(requested)) ? requested : DEFAULT_ORIGIN;

  const { data: profile } = await admin.from("profiles").select("is_pro").eq("id", user.id).maybeSingle();
  if (profile?.is_pro) return json({ ok: true, already_pro: true });

  const form = new URLSearchParams({
    mode: "payment",
    "line_items[0][quantity]": "1",
    "line_items[0][price_data][currency]": CURRENCY,
    "line_items[0][price_data][unit_amount]": String(PRICE_CENTS),
    "line_items[0][price_data][product_data][name]": PRODUCT_NAME,
    "line_items[0][price_data][product_data][description]": PRODUCT_DESCRIPTION,
    client_reference_id: user.id,
    customer_creation: "always",
    "metadata[app]": "pocket",
    "metadata[product]": "pro_lifetime",
    "metadata[user_id]": user.id,
    "metadata[device_id]": deviceId,
    "payment_intent_data[metadata][app]": "pocket",
    "payment_intent_data[metadata][user_id]": user.id,
    success_url: `${origin}/?checkout=success&session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `${origin}/?checkout=cancelled`,
  });
  if (user.email) form.set("customer_email", user.email);

  const res = await fetch("https://api.stripe.com/v1/checkout/sessions", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${stripeKey}`,
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: form,
  });
  const session = await res.json();
  if (!res.ok || !session?.url) {
    console.error("stripe checkout failed", res.status, session?.error?.message);
    return json({ ok: false, error: "stripe_error" }, 502);
  }

  const { error: insertError } = await admin.from("purchases").insert({
    stripe_session_id: session.id,
    user_id: user.id,
    device_id: deviceId || null,
    amount_cents: PRICE_CENTS,
    currency: CURRENCY,
    status: "open",
  });
  if (insertError) console.error("purchases insert failed", insertError.message);

  return json({ ok: true, url: session.url });
});
