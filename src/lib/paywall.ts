import { useRouteContext } from "@tanstack/react-router";
import { supabase } from "@/integrations/supabase/client";

// Whether the hard paywall is on. The owner flips it in the operator console;
// it lives in pocket.app_settings and the feed enforces it on the server
// (pocket.get_discovery_queue), so this only decides what gets drawn.

const TTL_MS = typeof window === "undefined" ? 30_000 : 5 * 60_000;
const TIMEOUT_MS = 2_000;

let known: { value: boolean; at: number } | null = null;

/** Remember a value that is already known to be current. */
export function rememberPaywall(value: boolean): void {
  known = { value, at: Date.now() };
}

/**
 * Reads the switch, briefly cached.
 *
 * When it can't be read, the last answer stands, and with no answer at all it
 * counts as off: asking someone to pay by mistake is worse than drawing an app
 * whose feed the server is still guarding.
 */
export async function fetchPaywallEnabled(): Promise<boolean> {
  if (known && Date.now() - known.at < TTL_MS) return known.value;
  try {
    const { data, error } = await supabase
      .rpc("paywall_enabled")
      .abortSignal(AbortSignal.timeout(TIMEOUT_MS));
    if (!error && typeof data === "boolean") rememberPaywall(data);
  } catch {
    /* the fallback below is the answer */
  }
  return known?.value ?? false;
}

/** The switch as the page was loaded with it (set by the root route). */
export function usePaywallEnabled(): boolean {
  return useRouteContext({ from: "__root__", select: (context) => context.paywall });
}
