import { useEffect } from "react";
import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import { X } from "lucide-react";
import { HomeAbout } from "@/components/content/HomeAbout";
import { FG } from "@/components/content/parts";

/** The hash that opens this panel over the app, linked from the menu. */
export const ABOUT_HASH = "about";

/**
 * The home page's text while the paywall is off.
 *
 * With the app itself on the front page there is no plan for the text to sit
 * below, so it opens from the menu instead. It is always in the page, closed,
 * so readers that don't run the app still get it.
 */
export function AboutPanel() {
  const open = useRouterState({ select: (s) => s.location.hash === ABOUT_HASH });
  const navigate = useNavigate();

  useEffect(() => {
    if (!open) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") void navigate({ to: "/", replace: true });
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, navigate]);

  return (
    <div
      hidden={!open}
      style={{
        position: "fixed",
        inset: 0,
        // Over the bottom bar (50), which has nothing to act on from here.
        zIndex: 60,
        overflowY: "auto",
        background: "var(--app-chrome-bg, #000000)",
        padding: "max(16px, env(safe-area-inset-top)) 22px max(32px, env(safe-area-inset-bottom))",
      }}
    >
      <div style={{ maxWidth: 440, margin: "0 auto" }}>
        <div style={{ display: "flex", justifyContent: "flex-end", marginBottom: -36 }}>
          <Link
            to="/"
            replace
            aria-label="Close"
            style={{
              display: "inline-flex",
              width: 44,
              height: 44,
              alignItems: "center",
              justifyContent: "center",
              borderRadius: 999,
              background: "var(--app-chrome-fill, rgba(255,255,255,0.08))",
              color: FG,
            }}
          >
            <X size={20} />
          </Link>
        </div>
        <HomeAbout />
      </div>
    </div>
  );
}
