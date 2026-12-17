-- These three billing functions were executable by anon with no check inside:
-- anyone could grant themselves Pro, rewrite the price ids, or look a user up
-- by Stripe customer id. They are only ever meant to be called server-side.
revoke execute on function pocket.apply_subscription_state(uuid, boolean, text, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function pocket.apply_subscription_state(uuid, boolean, text, text, timestamptz, text, text) to service_role;

revoke execute on function pocket.set_billing_config(text, text, text, text) from public, anon, authenticated;
grant execute on function pocket.set_billing_config(text, text, text, text) to service_role;

revoke execute on function pocket.find_user_by_stripe_customer(text) from public, anon, authenticated;
grant execute on function pocket.find_user_by_stripe_customer(text) to service_role;
