import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { getDeviceId } from "@/lib/device-id";
import type { AuthState } from "@/lib/auth";

// Access to the app is a one-time lifetime purchase. This module is the only
// place that asks whether the signed-in account has it, starts a checkout, or
// confirms one. The server enforces the same rule on its own: the discovery
// queue returns nothing to an account without Pro (pocket.has_pro_access), so
// hiding the paywall in the browser gets nobody a feed.

export const PRO_PRICE_LABEL = "$19.99";

export type ProStatus = "loading" | "signed_out" | "free" | "pro";

async function hasProAccess(): Promise<boolean> {
  const { data, error } = await supabase.rpc("has_pro_access");
  if (error) return false;
  return data === true;
}

type VerifyResponse = { ok: boolean; is_pro?: boolean; error?: string };

/** Ask the server to check Stripe for a completed payment on this account. */
export async function verifyPurchase(sessionId?: string | null): Promise<VerifyResponse> {
  const { data, error } = await supabase.functions.invoke<VerifyResponse>(
    "pocket-verify-purchase",
    { body: sessionId ? { session_id: sessionId } : {} },
  );
  if (error || !data) return { ok: false, error: "unreachable" };
  return data;
}

type CheckoutResponse = { ok: boolean; url?: string; already_pro?: boolean; error?: string };

/** Create a Stripe Checkout session and return where to send the browser. */
export async function startCheckout(): Promise<CheckoutResponse> {
  const { data, error } = await supabase.functions.invoke<CheckoutResponse>("pocket-checkout", {
    body: {
      device_id: getDeviceId(),
      origin: typeof window !== "undefined" ? window.location.origin : undefined,
    },
  });
  if (data) return data;
  // functions.invoke reports a non-2xx as an error whose context is the response.
  const context = (error as { context?: Response } | null)?.context;
  if (context && typeof context.json === "function") {
    try {
      return (await context.json()) as CheckoutResponse;
    } catch {
      /* fall through */
    }
  }
  return { ok: false, error: "unreachable" };
}

/**
 * Whether the person in front of the app may use it.
 *
 * Signed-in accounts without Pro get one quiet server-side check against
 * Stripe on load, so someone who paid and closed the tab before being sent
 * back still gets in without doing anything.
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
