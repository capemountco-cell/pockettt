// Opens Stripe's customer portal so a subscriber can cancel or change their
// card. Cancelling has to be as easy as subscribing, so this is reachable from
// the app menu and from the paywall.
//
// Live mode refuses portal sessions until a portal configuration exists, so
// this creates Pocket's own one through the API the first time it is needed
// (tagged metadata.app=pocket) and reuses it from then on -- no dashboard step.
import { createClient } from "jsr:@supabase/supabase-js@2";

const ALLOWED_ORIGINS = [
  /^https:\/\/(www\.)?p-o-c-k-e-t\.com$/,
  /^https:\/\/pockettt\.lovable\.app$/,
  /^https:\/\/[a-z0-9-]+--22e0a8b9-c50f-43bf-9d34-6c84f78013c5\.lovable\.app$/,
  /^http:\/\/localhost(:\d+)?$/,
  /^http:\/\/127\.0\.0\.1(:\d+)?$/,
];
const DEFAULT_ORIGIN = "https://p-o-c-k-e-t.com";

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

type PortalConfig = { id: string; active: boolean; metadata?: Record<string, string> | null };

async function ensurePortalConfig(stripeKey: string): Promise<string | null> {
  const headers = { Authorization: `Bearer ${stripeKey}` };
  const list = await fetch(
    "https://api.stripe.com/v1/billing_portal/configurations?active=true&limit=100",
    { headers },
  );
  if (list.ok) {
    const { data } = (await list.json()) as { data: PortalConfig[] };
    const ours = data.find((c) => c.metadata?.app === "pocket");
    if (ours) return ours.id;
  }
  const res = await fetch("https://api.stripe.com/v1/billing_portal/configurations", {
    method: "POST",
    headers: { ...headers, "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      "business_profile[headline]": "Manage your Pocket Pro subscription",
      default_return_url: `${DEFAULT_ORIGIN}/`,
      // Cancelling keeps access to the end of the week already paid for.
      "features[subscription_cancel][enabled]": "true",
      "features[subscription_cancel][mode]": "at_period_end",
      "features[payment_method_update][enabled]": "true",
      "features[invoice_history][enabled]": "true",
      "features[customer_update][enabled]": "true",
      "features[customer_update][allowed_updates][0]": "email",
      "metadata[app]": "pocket",
    }),
  });
  const created = await res.json();
  if (!res.ok || !created?.id) {
    console.error("portal configuration failed", res.status, created?.error?.message);
    return null;
  }
  return created.id as string;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  const stripeKey = Deno.env.get("POCKET_STRIPE_SECRET_KEY");
  if (!stripeKey) return json({ ok: false, error: "not_configured" }, 503);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false }, db: { schema: "pocket" } },
  );

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: userData, error: userError } = await admin.auth.getUser(token);
  const user = userData?.user;
  if (userError || !user) return json({ ok: false, error: "sign_in_required" }, 401);

  let body: { origin?: unknown } = {};
  try {
    body = await req.json();
  } catch {
    /* empty body is fine */
  }
  const requested = typeof body.origin === "string" ? body.origin : "";
  const origin = ALLOWED_ORIGINS.some((re) => re.test(requested)) ? requested : DEFAULT_ORIGIN;

  const configuration = await ensurePortalConfig(stripeKey);
  if (!configuration) return json({ ok: false, error: "portal_unavailable" }, 502);

  const { data: profile } = await admin
    .from("profiles")
    .select("stripe_customer_id")
    .eq("id", user.id)
    .maybeSingle();
  const customer = profile?.stripe_customer_id;
  if (!customer) return json({ ok: false, error: "no_subscription", portal_ready: true }, 404);

  const res = await fetch("https://api.stripe.com/v1/billing_portal/sessions", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${stripeKey}`,
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({ customer, configuration, return_url: `${origin}/` }),
  });
  const portal = await res.json();
  if (!res.ok || !portal?.url) {
    console.error("billing portal failed", res.status, portal?.error?.message);
    return json({ ok: false, error: "portal_unavailable" }, 502);
  }
  return json({ ok: true, url: portal.url });
});
