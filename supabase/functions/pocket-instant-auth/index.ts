// Single-step account creation for the paywall: email + password, confirmed
// at once so the inbox is not on the path to paying. Deployed to the shared
// kazaa project, hence the pocket- prefix.
//
// Auth users in kazaa are shared with other apps, so this never touches an
// account that already exists -- it only reports "exists" and the client signs
// in with the password the person gave. (The older function's "claim an
// unconfirmed signup" path is deliberately not carried over: on shared auth it
// would let anyone set the password on another app's pending account.)
import { createClient } from "jsr:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const MIN_PASSWORD = 8;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  let body: { email?: unknown; password?: unknown };
  try {
    body = await req.json();
  } catch {
    return json({ ok: false, error: "bad_request" }, 400);
  }
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  const password = typeof body.password === "string" ? body.password : "";
  if (!EMAIL_RE.test(email) || email.length > 254) return json({ ok: false, error: "invalid_email" }, 400);
  if (password.length < MIN_PASSWORD) return json({ ok: false, error: "password_too_short" }, 400);
  if (password.length > 72) return json({ ok: false, error: "password_too_long" }, 400);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { error } = await admin.auth.admin.createUser({ email, password, email_confirm: true });
  if (!error) return json({ ok: true, status: "created" });

  const msg = (error.message ?? "").toLowerCase();
  const code = (error as { code?: string }).code ?? "";
  if (code === "email_exists" || msg.includes("already been registered") || msg.includes("already exists")) {
    return json({ ok: true, status: "exists" });
  }
  if ((error as { status?: number }).status === 429) {
    return json({ ok: false, error: "rate_limited", message: "Too many attempts — try again later." }, 429);
  }
  console.error("createUser failed", code, error.message);
  return json({ ok: false, error: "server_error" }, 500);
});
