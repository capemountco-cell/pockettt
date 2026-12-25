import { Link } from "@tanstack/react-router";
import { useEffect } from "react";
import { APP_NAME } from "@/lib/brand";
import { usePaywallEnabled } from "@/lib/paywall";
import { termsLine } from "@/lib/pricing";
import { initTheme } from "@/lib/theme";
import { BrandMark } from "@/components/nav/BrandMark";
import { SheetButton } from "@/components/ui/sheet-button";
import { BODY, FG, MUTED, SiteFooter } from "@/components/content/parts";

/** The frame every public page shares: where you are, what it says, the way in. */
export function ContentPage({
  label,
  h1,
  intro,
  children,
}: {
  label: string;
  h1: string;
  intro: string;
  children: React.ReactNode;
}) {
  // These pages render outside the gate, so they apply the saved theme themselves.
  useEffect(() => {
    initTheme();
  }, []);

  return (
    <div
      // Named for the router, which resets it on each new page (src/router.tsx).
      data-scroll-restoration-id="content-page"
      style={{
        // Its own scroller, like every other screen: overscroll-behavior on
        // <body> stops the document itself from scrolling (see styles.css).
        position: "fixed",
        inset: 0,
        overflowY: "auto",
        background: "var(--app-chrome-bg, #000000)",
        color: FG,
        fontFamily: "Inter, system-ui, sans-serif",
        padding: "max(16px, env(safe-area-inset-top)) 22px max(32px, env(safe-area-inset-bottom))",
      }}
    >
      <div style={{ maxWidth: 640, margin: "0 auto" }}>
        <nav aria-label="Breadcrumb">
          <ol
            style={{
              display: "flex",
              flexWrap: "wrap",
              alignItems: "center",
              gap: 8,
              margin: 0,
              padding: 0,
              listStyle: "none",
              fontSize: 14,
            }}
          >
            <li>
              <Link
                to="/"
                style={{
                  display: "inline-flex",
                  minHeight: 44,
                  alignItems: "center",
                  gap: 10,
                  color: FG,
                  fontWeight: 700,
                  textDecoration: "none",
                }}
              >
                <BrandMark size={28} />
                {APP_NAME}
              </Link>
            </li>
            <li aria-hidden="true" style={{ color: MUTED }}>
              /
            </li>
            <li aria-current="page" style={{ color: MUTED }}>
              {label}
            </li>
          </ol>
        </nav>

        <main>
          <h1
            style={{
              margin: "28px 0 0",
              fontSize: 34,
              lineHeight: 1.1,
              fontWeight: 800,
              letterSpacing: "-0.02em",
              textWrap: "balance",
            }}
          >
            {h1}
          </h1>
          <p style={{ ...BODY, marginTop: 16, fontSize: 17, color: FG }}>{intro}</p>
          <TryIt />
          {children}
        </main>
        <SiteFooter />
      </div>
    </div>
  );
}

function TryIt() {
  const paywall = usePaywallEnabled();
  return (
    // Terms stay on the page but out of search snippets, which quote page text.
    <div data-nosnippet="" style={{ maxWidth: 440, marginTop: 26 }}>
      <SheetButton home>{paywall ? "Start free trial" : `Open ${APP_NAME}`}</SheetButton>
      <p style={{ margin: "10px 0 0", textAlign: "center", fontSize: 14, color: MUTED }}>
        {termsLine(paywall)}
      </p>
    </div>
  );
}
