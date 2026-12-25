import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { getDeviceId } from "@/lib/device-id";
import type { AuthState } from "@/lib/auth";

// Access to the app is a weekly subscription with a free trial. This module is
// the only place that asks whether the signed-in account has access, starts a
// checkout, confirms one, or opens subscription management. The server
// enforces the same rule on its own: the discovery queue returns nothing to an
// account without current access (pocket.has_pro_access), so hiding the
// paywall in the browser gets nobody a feed.

export { TRIAL_DAYS, WEEKLY_PRICE_LABEL } from "@/lib/pricing";

export type ProStatus = "loading" | "signed_out" | "free" | "pro";

async function hasProAccess(): Promise<boolean> {
  const { data, error } = await supabase.rpc("has_pro_access");
  if (error) return false;
  return data === true;
}

/** False once this account has had a subscription: one free trial each. */
export async function getTrialEligible(): Promise<boolean> {
  const { data, error } = await supabase.rpc("get_my_trial_eligible");
  if (error) return true;
  return data !== false;
}

/**
 * Whether this account has ever had a subscription, so there may be one to
 * manage. Deliberately wider than "has access now": someone whose access has
 * lapsed here may still be billed, and must be able to reach the cancel page.
 */
export function useHasSubscription(auth: AuthState): boolean {
  const userId = auth.user?.id ?? null;
  const [has, setHas] = useState(false);
  useEffect(() => {
    if (!userId) {
      setHas(false);
      return;
    }
    let live = true;
    void getTrialEligible().then((eligible) => {
      if (live) setHas(!eligible);
    });
    return () => {
      live = false;
    };
  }, [userId]);
  return has;
}

type FunctionResult = { ok: boolean; error?: string };

// functions.invoke reports a non-2xx as an error whose context is the response;
// the body still says what went wrong, so read it rather than guessing.
async function invoke<T extends FunctionResult>(name: string, body: object): Promise<T> {
  const { data, error } = await supabase.functions.invoke<T>(name, { body });
  if (data) return data;
  const context = (error as { context?: Response } | null)?.context;
  if (context && typeof context.json === "function") {
    try {
      return (await context.json()) as T;
    } catch {
      /* fall through */
    }
  }
  return { ok: false, error: "unreachable" } as T;
}

const origin = () => (typeof window !== "undefined" ? window.location.origin : undefined);

export type VerifyResponse = FunctionResult & {
  is_pro?: boolean;
  status?: string;
  renews?: boolean;
  current_period_end?: string | null;
};

/** Ask the server to read this account's subscription from Stripe. */
export function verifyPurchase(sessionId?: string | null): Promise<VerifyResponse> {
  return invoke<VerifyResponse>(
    "pocket-verify-purchase",
    sessionId ? { session_id: sessionId } : {},
  );
}

type CheckoutResponse = FunctionResult & { url?: string; already_pro?: boolean; trial?: boolean };

/** Create a Stripe Checkout session and return where to send the browser. */
export function startCheckout(trial: boolean): Promise<CheckoutResponse> {
  return invoke<CheckoutResponse>("pocket-checkout", {
    device_id: getDeviceId(),
    origin: origin(),
    trial,
  });
}

/** Stripe's page for cancelling or changing the card on a subscription. */
export function openBillingPortal(): Promise<FunctionResult & { url?: string }> {
  return invoke<FunctionResult & { url?: string }>("pocket-billing-portal", {
    origin: origin(),
  });
}

/**
 * Whether the person in front of the app may use it.
 *
 * A signed-in account without current access gets one server-side read of its
 * subscription on load: that is how a renewal, a payment made just before the
 * tab closed, or a trial that converted is picked up without a webhook.
 */
export function useProStatus(auth: AuthState): {
  status: ProStatus;
  refresh: () => Promise<boolean>;
} {
  const [status, setStatus] = useState<ProStatus>("loading");
  const userId = auth.user?.id ?? null;
  const reconciled = useRef<string | null>(null);

  const refresh = useCallback(async () => {
    if (!userId) {
      setStatus("signed_out");
      return false;
    }
    let pro = await hasProAccess();
    if (!pro && reconciled.current !== userId) {
      reconciled.current = userId;
      const result = await verifyPurchase();
      pro = result.is_pro === true;
    }
    setStatus(pro ? "pro" : "free");
    return pro;
  }, [userId]);

  useEffect(() => {
    if (auth.loading) {
      setStatus("loading");
      return;
    }
    void refresh();
  }, [auth.loading, refresh]);

  return { status, refresh };
}
