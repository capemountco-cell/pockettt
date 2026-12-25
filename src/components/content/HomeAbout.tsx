import { homeFaqs } from "@/lib/content/home";
import { usePaywallEnabled } from "@/lib/paywall";
import { BODY, FG, FaqList, Section, SiteFooter } from "@/components/content/parts";

/** The home page's text: below the plan, or in the About panel when
 * there is no plan (AboutPanel.tsx). */
export function HomeAbout() {
  const paywall = usePaywallEnabled();
  return (
    <div
      style={{
        width: "100%",
        maxWidth: 440,
        flex: "none",
        paddingTop: 56,
        color: FG,
        fontFamily: "Inter, system-ui, sans-serif",
      }}
    >
      <h1
        style={{
          margin: 0,
          fontSize: 28,
          lineHeight: 1.15,
          fontWeight: 800,
          letterSpacing: "-0.02em",
        }}
      >
        A StumbleUpon alternative for finding cool new sites
      </h1>
      <p style={{ ...BODY, marginTop: 14 }}>
        For when you need to stumble upon a new cool site. Press the button and one opens, full
        screen. Like it, save it, send it to a friend, or tap again for another.
      </p>
      <Section title="Questions">
        <div data-nosnippet="">
          <FaqList faqs={homeFaqs(paywall)} />
        </div>
      </Section>
      <SiteFooter />
    </div>
  );
}
