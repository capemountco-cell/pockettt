# Prompt: hard paywall with a free trial, then a weekly subscription

Paste this into Claude Code inside the project's repo, with a screenshot of
the paywall design you want if you have one. Change the numbers on the first
line to suit.

---

Plan: **3-day free trial, then $2.99/week**, one trial per account, cancel
anytime. Backend: the project's Supabase database. Payments: Stripe.

Put the whole app behind a hard paywall, so nobody can use it without a
trialing or active subscription. Build it end to end, then publish and verify
it.

**Paywall screen**: use the attached design for layout only. Its look must
match the app's current UI exactly, and keep matching it:
- colours only from the app's existing theme tokens or CSS variables, never
  new hex values, so it follows the theme and any later redesign;
- reuse the app's own button, switch, logo and type scale;
- apply the saved theme even though the paywall renders outside the normal
  routes;
- check it in the default theme and in one other theme.
- Brand wordmark, "Choose your **plan**", and an auto-rotating carousel with
  dots. Only use real customer reviews; if there are none, use the product's
  own selling points. Never invent testimonials or star ratings.
- A card with a "3-Day Free Trial Activated" toggle and a timeline: "Due
  Today — 3 days free — $0.00", then the date the trial ends — "Weekly Access,
  only $2.99/week". When the toggle is off: "Due Today — $2.99/week".
- A big button ("Start free trial" / "Subscribe for $2.99/week"), with fine
  print underneath that states the price exactly ("$0.00 today, then
  $2.99/week after 3 days. Cancel anytime.").
- No close (X) button on a hard paywall.
- Signed out: the button opens sign-up, then carries straight on to checkout.
  Include "Already subscribed? Sign in", and once signed in, "Restore",
  "Manage subscription" and "Sign out".
- Hide the trial toggle for accounts that have already had a subscription.

**Server is the gate; the UI only presents it**
- `has_pro_access()`: a SECURITY DEFINER function that is true only when
  `auth.uid()`'s profile has `is_pro` and `current_period_end > now()` (a null
  end means a manual grant).
- Every RPC that serves the core content returns nothing without it. Revoke
  public execute on any ungated function underneath.
- Make self-granting impossible:
  - the Pro-setting function is executable by `service_role` only;
  - clients can't UPDATE `is_pro` or any billing column on their profile
    (grant column-level UPDATE only on the columns they really edit);
  - billing tables are service-role only.
- Look for other anon-callable functions that leak account data, and lock
  them.

**Stripe (no webhook needed)**
- `checkout` edge function:
  - reads the user from their access token, never from the request body;
  - creates a session with `mode=subscription`, `price_data` with
    `recurring[interval]=week`, and `payment_method_collection=always`;
  - sets `subscription_data[trial_period_days]=3` only when the account has
    never had a subscription;
  - puts the user id in `client_reference_id` and in the subscription
    metadata, with `metadata[app]` set too;
  - checks the requested origin against an allowlist and builds the return
    URL as `/?checkout=success&session_id={CHECKOUT_SESSION_ID}`;
  - records the session in a `purchases` table.
- `verify-purchase` edge function:
  - links completed sessions to their subscription;
  - retrieves the account's subscriptions from Stripe;
  - grants Pro while one is `trialing` or `active`, writing
    `current_period_end` (read it from the subscription items too: newer
    Stripe API versions moved it there) plus a 1-hour grace period, and
    revokes it otherwise;
  - is called on return from Stripe, and on load for any signed-in account
    without current access. That is how renewals and cancellations are picked
    up, and access lapses by itself at the period end.
- `billing-portal` edge function: opens Stripe's customer portal so people
  can cancel. Put "Manage subscription" in the app's menu as well.
- If the Supabase project is shared with other apps, prefix every function
  and secret name with the app's name. Without the Stripe key, return
  `not_configured` and have the UI say so plainly.

**Verify before calling it done**
- Test the SQL: anonymous and free accounts get nothing, a trialing account
  with a future period end gets in, and an expired period is locked out
  again. Self-granting must fail.
- Drive the real UI at 390×844: toggle on and off, and sign up → it should
  continue to `checkout.stripe.com`. Check that the recorded session has the
  trial flag.
- Don't complete a real live-mode payment. Say plainly that the
  paid-subscription path still needs one real (or test-mode) run.
- Delete every test account and row afterwards, touching only those rows.
- Build, typecheck and lint; merge; publish; confirm the live bundle changed.
- Finish by telling me what only I can do:
  - put the Stripe secret key in the backend's secret settings (never in the
    chat);
  - in Stripe, go to Settings → Billing → Customer portal and save it once so
    cancellation works in live mode.
