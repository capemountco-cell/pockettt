import { useCallback, useEffect, useRef, useState } from "react";
import { Bookmark, Shuffle, Sparkles } from "lucide-react";
import { toast } from "sonner";
import { APP_NAME } from "@/lib/brand";
import type { AuthState } from "@/lib/auth";
import {
  TRIAL_DAYS,
  WEEKLY_PRICE_LABEL,
  getTrialEligible,
  openBillingPortal,
  startCheckout,
  verifyPurchase,
  type ProStatus,
} from "@/lib/pro";
import { AuthSheet } from "@/components/sheets/AuthSheet";

const CREAM = "#FCF1E6";
const ACCENT = "#EE7733";
const INK = "#1A1614";
const MUTED = "#7A6E66";
const BORDER = "#E9DCCF";
const ICON_TINT = "#8A5A1E";

// Pocket's own claims, not reviews: there are no customer quotes to show yet,
// and inventing them would be a fabricated testimonial.
const SLIDES = [
  {
    icon: Shuffle,
    title: "Tap once. Get one hand-picked site.",
    body: "Full screen, no feed to scroll.",
  },
  {
    icon: Bookmark,
    title: "Like it, save it, send it on.",
    body: "Keep the best corners of the web.",
  },
  { icon: Sparkles, title: "No ads. Ever.", body: "Your subscription keeps it that way." },
];

function trialEndLabel(): string {
  const d = new Date(Date.now() + TRIAL_DAYS * 24 * 60 * 60 * 1000);
  return d.toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
}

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
 * The whole app sits behind this screen until the account has a trialing or
 * active subscription. It is the only thing rendered for anyone without
 * access; see ProGate in src/routes/__root.tsx.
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
  const [eligible, setEligible] = useState(true);
  const [trialOn, setTrialOn] = useState(true);
  const [slide, setSlide] = useState(0);
  const pendingSession = useRef<string | null>(null);
  const handledReturn = useRef(false);
  // Set when a signed-out visitor taps the button: once they have an account,
  // carry on to checkout instead of making them tap again.
  const continueAfterAuth = useRef(false);
  const signedInViaSheet = useRef(false);

  const trial = eligible && trialOn;

  useEffect(() => {
    const id = window.setInterval(() => setSlide((s) => (s + 1) % SLIDES.length), 3500);
    return () => window.clearInterval(id);
  }, []);

  useEffect(() => {
    if (status !== "free") return;
    void getTrialEligible().then(setEligible);
  }, [status]);

  // Coming back from Stripe: confirm the subscription before anything else.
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
      setConfirming(false);
      toast("Sign in with the account you subscribed with to unlock it.");
      return;
    }
    let cancelled = false;
    void (async () => {
      // Stripe completes the session a moment after redirecting, so retry briefly.
      for (const delay of [0, 1500, 3000, 5000]) {
        if (delay) await new Promise((r) => setTimeout(r, delay));
        const res = await verifyPurchase(pendingSession.current);
        if (cancelled) return;
        if (res.is_pro) {
          await refresh();
          toast.success(
            res.status === "trialing"
              ? `Your ${TRIAL_DAYS}-day free trial has started.`
              : `Welcome to ${APP_NAME} Pro.`,
          );
          setConfirming(false);
          return;
        }
      }
      if (!cancelled) {
        setConfirming(false);
        toast.error("We couldn't confirm your subscription yet. Tap “Restore” in a minute.");
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [confirming, status, refresh]);

  const goToCheckout = useCallback(async () => {
    setBusy(true);
    try {
      const res = await startCheckout(trial);
      if (res.already_pro) {
        await refresh();
        return;
      }
      if (res.ok && res.url) {
        window.location.assign(res.url);
        return;
      }
      if (res.error === "not_configured") {
        toast.error("Subscriptions aren't switched on yet. Please check back shortly.");
      } else if (res.error === "sign_in_required") {
        setAuthOpen(true);
      } else {
        toast.error("Couldn't start checkout. Please try again.");
      }
    } finally {
      setBusy(false);
    }
  }, [trial, refresh]);

  useEffect(() => {
    if (status === "free" && continueAfterAuth.current && !authOpen) {
      continueAfterAuth.current = false;
      void goToCheckout();
    }
  }, [status, authOpen, goToCheckout]);

  function handleStart() {
    if (status === "signed_out") {
      continueAfterAuth.current = true;
      setAuthOpen(true);
      return;
    }
    void goToCheckout();
  }

  async function handleRestore() {
    setBusy(true);
    try {
      const res = await verifyPurchase();
      if (res.is_pro) {
        await refresh();
        toast.success("Subscription found — you're in.");
      } else {
        toast("No active subscription on this account.");
      }
    } finally {
      setBusy(false);
    }
  }

  async function handleManage() {
    setBusy(true);
    try {
      const res = await openBillingPortal();
      if (res.ok && res.url) window.location.assign(res.url);
      else toast.error("Couldn't open subscription settings. Please try again.");
    } finally {
      setBusy(false);
    }
  }

  const waiting = status === "loading" || confirming;
  const ctaLabel = confirming
    ? "Confirming…"
    : busy
      ? "Opening checkout…"
      : trial
        ? "Start free trial"
        : `Subscribe for ${WEEKLY_PRICE_LABEL}/week`;
  const finePrint = trial
    ? `$0.00 today, then ${WEEKLY_PRICE_LABEL}/week after ${TRIAL_DAYS} days. Cancel anytime.`
    : `${WEEKLY_PRICE_LABEL} today, then ${WEEKLY_PRICE_LABEL}/week. Cancel anytime.`;
  const current = SLIDES[slide] ?? SLIDES[0]!;
  const SlideIcon = current.icon;

  return (
    <main
      style={{
        position: "fixed",
        inset: 0,
        overflowY: "auto",
        background: CREAM,
        color: INK,
        fontFamily: "Inter, system-ui, sans-serif",
        display: "flex",
        justifyContent: "center",
        padding: "max(28px, env(safe-area-inset-top)) 22px max(22px, env(safe-area-inset-bottom))",
      }}
    >
      <div
        style={{
          width: "100%",
          maxWidth: 440,
          minHeight: "100%",
          display: "flex",
          flexDirection: "column",
        }}
      >
        <div style={{ textAlign: "center", marginTop: 8 }}>
          <div
            style={{
              fontSize: 44,
              fontWeight: 900,
              letterSpacing: "-0.04em",
              color: ACCENT,
              lineHeight: 1,
            }}
          >
            {APP_NAME.toLowerCase()}
          </div>
          <h1
            style={{
              margin: "22px 0 0",
              fontSize: 34,
              lineHeight: 1.1,
              fontWeight: 800,
              letterSpacing: "-0.02em",
            }}
          >
            Choose your <span style={{ color: ACCENT }}>plan</span>
          </h1>
        </div>

        <section
          aria-roledescription="carousel"
          aria-label={`Why ${APP_NAME} Pro`}
          style={{ textAlign: "center", marginTop: 30, minHeight: 132 }}
        >
          <div aria-live="polite" key={slide} className="paywall-slide">
            <SlideIcon
              size={34}
              color={ICON_TINT}
              strokeWidth={2.2}
              aria-hidden="true"
              style={{ display: "block", margin: "0 auto" }}
            />
            <p style={{ margin: "14px 0 0", fontSize: 20, fontWeight: 700, lineHeight: 1.3 }}>
              {current.title}
            </p>
            <p style={{ margin: "6px 0 0", fontSize: 15, color: MUTED }}>{current.body}</p>
          </div>
          <div
            style={{ display: "flex", justifyContent: "center", gap: 6, marginTop: 18 }}
            role="tablist"
          >
            {SLIDES.map((s, i) => (
              <button
                key={s.title}
                type="button"
                role="tab"
                aria-selected={i === slide}
                aria-label={`Slide ${i + 1}`}
                onClick={() => setSlide(i)}
                style={{
                  width: i === slide ? 30 : 9,
                  height: 9,
                  borderRadius: 99,
                  border: "none",
                  padding: 0,
                  background: i === slide ? ACCENT : "#DDD0C4",
                  transition: "width 0.25s ease",
                  cursor: "pointer",
                }}
              />
            ))}
          </div>
        </section>

        <div style={{ flex: 1, minHeight: 20 }} />

        <div
          style={{
            background: "#FFFFFF",
            border: `1px solid ${BORDER}`,
            borderRadius: 22,
            padding: "18px 20px 20px",
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              gap: 12,
            }}
          >
            <span style={{ fontSize: 17, fontWeight: 700 }}>
              {!eligible
                ? "Weekly Access"
                : trialOn
                  ? `${TRIAL_DAYS}-Day Free Trial Activated`
                  : `Enable ${TRIAL_DAYS}-Day Free Trial`}
            </span>
            {eligible ? (
              <button
                type="button"
                role="switch"
                aria-checked={trialOn}
                aria-label={`${TRIAL_DAYS}-day free trial`}
                onClick={() => setTrialOn((v) => !v)}
                style={{
                  flex: "none",
                  width: 54,
                  height: 32,
                  borderRadius: 99,
                  border: "none",
                  padding: 3,
                  background: trialOn ? ACCENT : "#D8CEC5",
                  cursor: "pointer",
                  display: "flex",
                  justifyContent: trialOn ? "flex-end" : "flex-start",
                  transition: "background 0.2s ease",
                }}
              >
                <span
                  style={{
                    width: 26,
                    height: 26,
                    borderRadius: 99,
                    background: "#FFFFFF",
                    boxShadow: "0 1px 3px rgba(0,0,0,0.2)",
                  }}
                />
              </button>
            ) : null}
          </div>

          <div style={{ height: 1, background: BORDER, margin: "16px 0 18px" }} />

          {trial ? (
            <div style={{ position: "relative", paddingLeft: 30 }}>
              <div style={{ position: "relative", paddingBottom: 26 }}>
                {/* Runs from the first dot's centre down to the second dot's. */}
                <span
                  aria-hidden="true"
                  style={{
                    position: "absolute",
                    left: -24,
                    top: 10,
                    bottom: -10,
                    width: 2,
                    background: ACCENT,
                  }}
                />
                <TimelineRow
                  left="Due Today"
                  right={
                    <>
                      <span
                        style={{
                          display: "inline-block",
                          padding: "6px 14px",
                          borderRadius: 99,
                          background: ACCENT,
                          color: INK,
                          fontSize: 14,
                          fontWeight: 700,
                        }}
                      >
                        {TRIAL_DAYS} days free
                      </span>
                      <div style={{ marginTop: 6, fontSize: 15, color: MUTED }}>$0.00</div>
                    </>
                  }
                />
              </div>
              <TimelineRow
                left={trialEndLabel()}
                right={
                  <>
                    <div style={{ fontSize: 17, fontWeight: 700, color: ACCENT }}>
                      Weekly Access
                    </div>
                    <div style={{ marginTop: 4, fontSize: 15, color: MUTED }}>
                      Only {WEEKLY_PRICE_LABEL}/week
                    </div>
                  </>
                }
              />
            </div>
          ) : (
            <div style={{ position: "relative", paddingLeft: 30 }}>
              <TimelineRow
                left="Due Today"
                right={
                  <>
                    <div style={{ fontSize: 17, fontWeight: 700, color: ACCENT }}>
                      Weekly Access
                    </div>
                    <div style={{ marginTop: 4, fontSize: 15, color: MUTED }}>
                      {WEEKLY_PRICE_LABEL}/week, renews weekly
                    </div>
                  </>
                }
              />
            </div>
          )}
        </div>

        <button
          type="button"
          onClick={handleStart}
          disabled={busy || waiting}
          style={{
            marginTop: 18,
            width: "100%",
            minHeight: 60,
            borderRadius: 20,
            border: "none",
            background: ACCENT,
            color: INK,
            fontFamily: "inherit",
            fontSize: 19,
            fontWeight: 800,
            cursor: busy || waiting ? "default" : "pointer",
            opacity: busy || waiting ? 0.7 : 1,
          }}
        >
          {ctaLabel}
        </button>

        <p style={{ margin: "12px 0 0", textAlign: "center", fontSize: 14, color: MUTED }}>
          {finePrint}
        </p>

        <div
          style={{
            margin: "10px 0 0",
            textAlign: "center",
            fontSize: 13,
            lineHeight: 1.7,
            color: MUTED,
          }}
        >
          {status === "signed_out" ? (
            <>
              Already subscribed?{" "}
              <button
                type="button"
                onClick={() => {
                  continueAfterAuth.current = false;
                  setAuthOpen(true);
                }}
                style={LINK}
              >
                Sign in
              </button>
            </>
          ) : status === "free" ? (
            <>
              {auth.user?.email ? <div>Signed in as {auth.user.email}</div> : null}
              <button
                type="button"
                onClick={() => void handleRestore()}
                disabled={busy}
                style={LINK}
              >
                Restore
              </button>
              {!eligible ? (
                <>
                  {" · "}
                  <button
                    type="button"
                    onClick={() => void handleManage()}
                    disabled={busy}
                    style={LINK}
                  >
                    Manage subscription
                  </button>
                </>
              ) : null}
              {" · "}
              <button type="button" onClick={() => void auth.signOut()} style={LINK}>
                Sign out
              </button>
            </>
          ) : null}
        </div>
      </div>

      <AuthSheet
        open={authOpen}
        onSignedIn={() => {
          signedInViaSheet.current = true;
        }}
        onOpenChange={(open) => {
          setAuthOpen(open);
          if (open) {
            signedInViaSheet.current = false;
          } else if (!signedInViaSheet.current) {
            // Closed without signing in: don't jump to checkout later.
            continueAfterAuth.current = false;
          }
        }}
      />
    </main>
  );
}

function TimelineRow({ left, right }: { left: string; right: React.ReactNode }) {
  return (
    <div
      style={{
        position: "relative",
        display: "flex",
        justifyContent: "space-between",
        alignItems: "flex-start",
        gap: 12,
      }}
    >
      <span
        aria-hidden="true"
        style={{
          position: "absolute",
          left: -30,
          top: 3,
          width: 14,
          height: 14,
          borderRadius: 99,
          background: ACCENT,
        }}
      />
      <span style={{ fontSize: 18, fontWeight: 700, lineHeight: 1.2 }}>{left}</span>
      <div style={{ textAlign: "right" }}>{right}</div>
    </div>
  );
}

const LINK: React.CSSProperties = {
  background: "none",
  border: "none",
  padding: 0,
  font: "inherit",
  color: INK,
  textDecoration: "underline",
  textUnderlineOffset: 3,
  cursor: "pointer",
};
