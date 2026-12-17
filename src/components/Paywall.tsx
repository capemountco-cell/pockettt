import { useEffect, useRef, useState } from "react";
import { toast } from "sonner";
import { APP_NAME } from "@/lib/brand";
import type { AuthState } from "@/lib/auth";
import { PRO_PRICE_LABEL, startCheckout, verifyPurchase, type ProStatus } from "@/lib/pro";
import { AuthSheet } from "@/components/sheets/AuthSheet";

const BENEFITS = [
  "Unlimited hand-picked corners of the web",
  "No ads, ever",
  `Keeps ${APP_NAME} online for good`,
  "Funds continued development",
];

/** Reads and clears the ?checkout= marker Stripe sends people back with. */
function takeCheckoutReturn(): {
  result: "success" | "cancelled" | null;
  sessionId: string | null;
} {
  if (typeof window === "undefined") return { result: null, sessionId: null };
  const url = new URL(window.location.href);
  const raw = url.searchParams.get("checkout");
  const sessionId = url.searchParams.get("session_id");
  if (!raw) return { result: null, sessionId: null };
  url.searchParams.delete("checkout");
  url.searchParams.delete("session_id");
  window.history.replaceState(window.history.state, "", url.pathname + url.search + url.hash);
  return {
    result: raw === "success" ? "success" : raw === "cancelled" ? "cancelled" : null,
    sessionId,
  };
}

/**
 * The whole app sits behind this screen until the account has lifetime Pro.
 * It is the only thing rendered for anyone without access; see RootComponent.
 */
export function Paywall({
  auth,
  status,
  refresh,
}: {
  auth: AuthState;
  status: Exclude<ProStatus, "pro">;
  refresh: () => Promise<boolean>;
}) {
  const [authOpen, setAuthOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const pendingSession = useRef<string | null>(null);
  const handledReturn = useRef(false);

  // Coming back from Stripe: confirm the payment before anything else.
  useEffect(() => {
    if (handledReturn.current) return;
    handledReturn.current = true;
    const { result, sessionId } = takeCheckoutReturn();
    if (result === "cancelled") toast("Checkout cancelled — nothing was charged.");
    if (result === "success") {
      pendingSession.current = sessionId;
      setConfirming(true);
    }
  }, []);

  useEffect(() => {
    if (!confirming || status === "loading") return;
    if (status === "signed_out") {
      // The session lives on the account that paid; sign in to claim it.
      setConfirming(false);
      toast("Sign in with the account you paid with to unlock it.");
      return;
    }
    let cancelled = false;
    void (async () => {
      // Stripe marks the session paid a moment after redirecting, so retry briefly.
      for (const delay of [0, 1500, 3000, 5000]) {
        if (delay) await new Promise((r) => setTimeout(r, delay));
        const res = await verifyPurchase(pendingSession.current);
        if (cancelled) return;
        if (res.is_pro) {
          await refresh();
          toast.success(`Welcome to ${APP_NAME} Pro. Thank you for supporting it.`);
          setConfirming(false);
          return;
        }
      }
      if (!cancelled) {
        setConfirming(false);
        toast.error("We couldn't confirm the payment yet. Tap “I've already paid” in a minute.");
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [confirming, status, refresh]);

  async function handleBuy() {
    if (status === "signed_out") {
      setAuthOpen(true);
      return;
    }
    setBusy(true);
    try {
      const res = await startCheckout();
      if (res.already_pro) {
        await refresh();
        return;
      }
      if (res.ok && res.url) {
        window.location.assign(res.url);
        return;
      }
      if (res.error === "not_configured") {
        toast.error("Payments aren't switched on yet. Please check back shortly.");
      } else if (res.error === "sign_in_required") {
        setAuthOpen(true);
      } else {
        toast.error("Couldn't start checkout. Please try again.");
      }
    } finally {
      setBusy(false);
    }
  }

  async function handleRestore() {
    setBusy(true);
    try {
      const res = await verifyPurchase();
      if (res.is_pro) {
        await refresh();
        toast.success("Purchase found — you're in.");
      } else {
        toast("No completed payment on this account yet.");
      }
    } finally {
      setBusy(false);
    }
  }

  const email = auth.user?.email ?? null;
  const waiting = status === "loading" || confirming;
  const primaryLabel = confirming
    ? "Confirming your payment…"
    : status === "signed_out"
      ? "Create an account to continue"
      : busy
        ? "Opening checkout…"
        : `Get lifetime access — ${PRO_PRICE_LABEL}`;

  return (
    <main
      className="app-paywall"
      style={{
        position: "fixed",
        inset: 0,
        overflowY: "auto",
        background: "var(--app-chrome-bg, #000000)",
        color: "var(--app-chrome-fg, #ffffff)",
        fontFamily: "Inter, system-ui, sans-serif",
        display: "flex",
        justifyContent: "center",
        padding: "max(32px, env(safe-area-inset-top)) 22px max(28px, env(safe-area-inset-bottom))",
      }}
    >
      <div style={{ width: "100%", maxWidth: 420, margin: "auto 0" }}>
        <img
          src="/icon.svg"
          alt=""
          width={56}
          height={56}
          style={{ display: "block", borderRadius: 14 }}
        />
        <p
          style={{
            margin: "22px 0 0",
            fontSize: 13,
            fontWeight: 600,
            letterSpacing: "0.08em",
            textTransform: "uppercase",
            color: "var(--app-chrome-muted, #9c9c97)",
          }}
        >
          {APP_NAME} Pro
        </p>
        <h1
          style={{
            margin: "8px 0 0",
            fontSize: 32,
            lineHeight: 1.1,
            fontWeight: 700,
            letterSpacing: "-0.02em",
          }}
        >
          One payment.
          <br />
          Yours for life.
        </h1>
        <p
          style={{
            margin: "14px 0 0",
            fontSize: 16,
            lineHeight: 1.5,
            color: "var(--app-chrome-muted, #9c9c97)",
          }}
        >
          {APP_NAME} is independent and ad-free. A single lifetime purchase keeps it that way — and
          keeps it online indefinitely.
        </p>

        <div
          style={{
            marginTop: 26,
            padding: "20px 20px 18px",
            borderRadius: 20,
            border: "1px solid var(--app-chrome-border, rgba(255,255,255,0.14))",
          }}
        >
          <div style={{ display: "flex", alignItems: "baseline", gap: 10 }}>
            <span style={{ fontSize: 40, fontWeight: 700, letterSpacing: "-0.02em" }}>
              {PRO_PRICE_LABEL}
            </span>
            <span style={{ fontSize: 15, color: "var(--app-chrome-muted, #9c9c97)" }}>
              once · lifetime access
            </span>
          </div>
          <ul style={{ listStyle: "none", margin: "16px 0 0", padding: 0 }}>
            {BENEFITS.map((b) => (
              <li
                key={b}
                style={{
                  display: "flex",
                  gap: 10,
                  alignItems: "flex-start",
                  fontSize: 15,
                  lineHeight: 1.45,
                  padding: "5px 0",
                }}
              >
                <span aria-hidden="true" style={{ color: "#34C759", fontWeight: 700 }}>
                  ✓
                </span>
                {b}
              </li>
            ))}
          </ul>
        </div>

        <button
          type="button"
          onClick={() => void handleBuy()}
          disabled={busy || waiting}
          style={{
            marginTop: 22,
            width: "100%",
            minHeight: 54,
            borderRadius: 999,
            border: "none",
            background: "#ffffff",
            color: "#000000",
            fontFamily: "inherit",
            fontSize: 17,
            fontWeight: 700,
            cursor: busy || waiting ? "default" : "pointer",
            opacity: busy || waiting ? 0.6 : 1,
          }}
        >
          {primaryLabel}
        </button>

        {status === "signed_out" ? (
          <p
            style={{
              margin: "14px 0 0",
              textAlign: "center",
              fontSize: 14,
              color: "var(--app-chrome-muted, #9c9c97)",
            }}
          >
            Already bought it?{" "}
            <button type="button" onClick={() => setAuthOpen(true)} style={LINK}>
              Sign in
            </button>
          </p>
        ) : status === "free" ? (
          <div
            style={{
              margin: "14px 0 0",
              textAlign: "center",
              fontSize: 14,
              lineHeight: 1.6,
              color: "var(--app-chrome-muted, #9c9c97)",
            }}
          >
            {email ? <div>Signed in as {email}</div> : null}
            <button type="button" onClick={() => void handleRestore()} disabled={busy} style={LINK}>
              I&apos;ve already paid
            </button>
            {" · "}
            <button type="button" onClick={() => void auth.signOut()} style={LINK}>
              Sign out
            </button>
          </div>
        ) : null}

        <p
          style={{
            margin: "22px 0 0",
            textAlign: "center",
            fontSize: 12,
            lineHeight: 1.5,
            color: "var(--app-chrome-muted, #9c9c97)",
          }}
        >
          Secure payment by Stripe. One charge, no subscription.
        </p>
      </div>

      <AuthSheet open={authOpen} onOpenChange={setAuthOpen} />
    </main>
  );
}

const LINK: React.CSSProperties = {
  background: "none",
  border: "none",
  padding: 0,
  font: "inherit",
  color: "var(--app-chrome-fg, #ffffff)",
  textDecoration: "underline",
  textUnderlineOffset: 3,
  cursor: "pointer",
};
