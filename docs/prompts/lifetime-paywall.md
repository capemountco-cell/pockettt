# Prompt: hard paywall with a one-time lifetime purchase

Paste this into Claude Code inside the project's repo. Fill in the three
values in the first lines.

---

Price: **$19.99** one-time, lifetime access. Product name: **<App> Pro**.
Backend: the project's Supabase database (schema **<schema, usually public>**).

Put the whole app behind a hard paywall: nobody can use it until their account
has paid once. Build it end to end, then publish and verify.

**Server is the gate, the UI only presents it**
- Add `has_pro_access()`: a SECURITY DEFINER SQL function returning true only
  when `auth.uid()` has a profile row with `is_pro = true`.
- In every RPC that serves the app's core content, return nothing unless
  `has_pro_access()`. Revoke anon/authenticated execute on any ungated
  function underneath, so it can't be called directly.
- If anon can read the core content straight from a table, close that too.

**Close every way to grant yourself access** (check each, then fix):
- Any function that sets Pro/subscription state must be executable by
  `service_role` only.
- Clients must not be able to write `is_pro` (or plan or billing columns) on
  their own profile: revoke table-level UPDATE/INSERT and grant UPDATE only on
  the columns the client really edits.
- Any billing or checkout table must be service-role only.
- Look for other anon-callable functions that leak account data (for example
  an email → user id lookup) and lock them.

**Payment (no webhook needed)**
- Edge function `checkout`: reads the user from their access token (never from
  the body) and creates a Stripe Checkout session (`mode=payment`, price_data
  for the amount, `client_reference_id` = user id,
  `metadata[app]` and `metadata[product]=pro_lifetime`, `success_url` =
  `<origin>/?checkout=success&session_id={CHECKOUT_SESSION_ID}`, origin checked
  against an allowlist). It records the session in a `purchases` table.
- Edge function `verify-purchase`: for the token's user, retrieve their
  session(s) from Stripe and grant Pro only if `payment_status = paid`,
  `client_reference_id` matches, the metadata matches and the amount is the
  full price. Called on return from Stripe, and once on load for signed-in
  users without Pro, so someone who closed the tab still gets in.
- Read the Stripe secret from an edge-function secret. If the Supabase
  project is shared with other apps, prefix the function names and the
  secret name with the app's name. Without the key, answer `not_configured`
  and have the UI say "Payments aren't switched on yet".
- Account creation: email + password, confirmed instantly. Use an edge
  function with the admin API; it must never modify an account that already
  exists.

**UI**
- At the root layout, render a full-screen paywall instead of the app unless
  the user has Pro. Keep admin routes outside the gate, and show a blank
  screen while auth loads so paying users don't see the paywall flash.
- The paywall shows the price, "once · lifetime access", and a short list of
  benefits (no ads, keeps the site online, funds development). The main
  button reads "Create an account to continue" when signed out and
  "Get lifetime access — $19.99" once signed in. Add "I've already paid" and
  "Sign out" links, and handle `?checkout=success` / `?checkout=cancelled`.

**Verify before calling it done**
- Test the SQL locally or in a rolled-back transaction: an anonymous user and
  a free account get nothing; a Pro account gets content; self-granting fails.
- Call the deployed functions with a throwaway account; drive the real UI at
  390×844 (sign up → buy → paywall stays; mark Pro → app opens).
- Delete every test account and row afterwards.
- Build, typecheck and lint; merge; publish; confirm the live bundle changed.
- Finish by telling me exactly where to paste the Stripe secret key (the
  Supabase dashboard → Edge Functions → Secrets). Never ask me to paste it
  into the chat.
