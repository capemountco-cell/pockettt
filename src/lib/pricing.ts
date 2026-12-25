// The price, on its own so public pages and structured data can state it
// without loading the subscription client. The amount actually charged is set
// in supabase/functions/pocket-checkout; change both together.
export const TRIAL_DAYS = 3;
export const WEEKLY_PRICE = "2.99";
export const WEEKLY_PRICE_LABEL = `$${WEEKLY_PRICE}`;

/** The terms, in one line, shown wherever a public page asks for a tap. */
export const termsLine = (paywall: boolean) =>
  paywall
    ? `${TRIAL_DAYS} days free, then ${WEEKLY_PRICE_LABEL}/week. Cancel anytime.`
    : "Free to use. No account needed.";
