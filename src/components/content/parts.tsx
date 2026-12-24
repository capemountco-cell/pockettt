import { Link } from "@tanstack/react-router";
import { ChevronDown } from "lucide-react";
import { APP_NAME } from "@/lib/brand";
import { ANSWERS, GUIDES, TOPICS } from "@/lib/content/links";
import type { Faq, Step } from "@/lib/seo";

// The pieces the public pages are built from. Colours come only from the
// chrome tokens, like every other screen, so these follow the active theme.
export const FG = "var(--app-chrome-fg, #ffffff)";
export const MUTED = "var(--app-chrome-muted, #9c9c97)";
export const BORDER = "var(--app-chrome-border, rgba(255,255,255,0.14))";
export const FILL = "var(--app-chrome-fill, #161616)";

export const H2: React.CSSProperties = {
  margin: "0 0 14px",
  fontSize: 22,
  lineHeight: 1.25,
  fontWeight: 700,
  letterSpacing: "-0.01em",
};
export const BODY: React.CSSProperties = {
  margin: 0,
  fontSize: 16,
  lineHeight: 1.6,
  color: MUTED,
};

export function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section style={{ marginTop: 40 }}>
      <h2 style={H2}>{title}</h2>
      {children}
    </section>
  );
}

/** Native disclosure, so every answer is in the HTML and opens without scripts. */
export function FaqList({ faqs }: { faqs: Faq[] }) {
  return (
    <div style={{ borderTop: `1px solid ${BORDER}` }}>
      {faqs.map(({ q, a }) => (
        <details key={q} className="content-faq" style={{ borderBottom: `1px solid ${BORDER}` }}>
          <summary
            style={{
              display: "flex",
              minHeight: 56,
              alignItems: "center",
              justifyContent: "space-between",
              gap: 12,
              padding: "10px 0",
              fontSize: 16,
              fontWeight: 600,
              cursor: "pointer",
              listStyle: "none",
            }}
          >
            {q}
            <ChevronDown size={18} aria-hidden="true" style={{ flex: "none" }} />
          </summary>
          <p style={{ ...BODY, padding: "0 0 18px" }}>{a}</p>
        </details>
      ))}
    </div>
  );
}

export function StepList({ steps, numbered }: { steps: Step[]; numbered?: boolean }) {
  const List = numbered ? "ol" : "ul";
  return (
    <List style={{ listStyle: "none", margin: 0, padding: 0, display: "grid", gap: 20 }}>
      {steps.map((s, i) => (
        <li key={s.title} style={{ display: "flex", gap: 14 }}>
          {numbered ? (
            <span
              aria-hidden="true"
              style={{
                flex: "none",
                display: "inline-flex",
                width: 30,
                height: 30,
                alignItems: "center",
                justifyContent: "center",
                borderRadius: 999,
                border: `1px solid ${BORDER}`,
                background: FILL,
                fontSize: 14,
                fontWeight: 700,
              }}
            >
              {i + 1}
            </span>
          ) : null}
          <div>
            <h3 style={{ margin: "3px 0 4px", fontSize: 17, fontWeight: 600 }}>{s.title}</h3>
            <p style={BODY}>{s.body}</p>
          </div>
        </li>
      ))}
    </List>
  );
}

export function SiteFooter() {
  return (
    <footer
      style={{
        width: "100%",
        marginTop: 56,
        paddingTop: 28,
        borderTop: `1px solid ${BORDER}`,
        fontSize: 14,
      }}
    >
      <nav
        aria-label={`About ${APP_NAME}`}
        style={{
          display: "grid",
          gridTemplateColumns: "repeat(auto-fit, minmax(150px, 1fr))",
          gap: "24px 20px",
        }}
      >
        <FooterGroup title="About">
          {GUIDES.map((g) => (
            <Link key={g.path} to={g.path} style={FOOTER_LINK}>
              {g.label}
            </Link>
          ))}
        </FooterGroup>
        <FooterGroup title="Questions">
          {ANSWERS.map((a) => (
            <Link key={a.slug} to="/answers/$slug" params={{ slug: a.slug }} style={FOOTER_LINK}>
              {a.label}
            </Link>
          ))}
        </FooterGroup>
        <FooterGroup title="Discover" wide>
          {TOPICS.map((t) => (
            <Link key={t.slug} to="/discover/$slug" params={{ slug: t.slug }} style={FOOTER_LINK}>
              {t.label}
            </Link>
          ))}
        </FooterGroup>
      </nav>
    </footer>
  );
}

function FooterGroup({
  title,
  wide,
  children,
}: {
  title: string;
  wide?: boolean;
  children: React.ReactNode;
}) {
  return (
    <div style={wide ? { gridColumn: "1 / -1" } : undefined}>
      <p style={{ margin: "0 0 4px", fontSize: 13, fontWeight: 600, color: MUTED }}>{title}</p>
      <div
        style={{
          display: "grid",
          gridTemplateColumns: wide ? "repeat(auto-fit, minmax(150px, 1fr))" : "1fr",
          columnGap: 20,
        }}
      >
        {children}
      </div>
    </div>
  );
}

const FOOTER_LINK: React.CSSProperties = {
  display: "inline-flex",
  minHeight: 44,
  alignItems: "center",
  color: FG,
  textDecoration: "none",
};
