import { APP_DESCRIPTION, APP_NAME, APP_ORIGIN, APP_SOCIAL_IMAGE } from "@/lib/brand";
import { TRIAL_DAYS, WEEKLY_PRICE } from "@/lib/pricing";

// Everything a page tells a crawler about itself is built here, so a route
// states its path, title and description once and cannot forget a tag.

export const SITE_URL = APP_ORIGIN;

/** Absolute address of a path on the live site. The home page keeps its slash. */
export function absoluteUrl(path: string): string {
  return `${SITE_URL}${path}`;
}

type HeadTag = Record<string, unknown>;
type Head = { meta: HeadTag[]; links: HeadTag[] };

/**
 * rel=canonical and og:url for a path.
 *
 * The router merges `meta` by name but not `links` by rel, so a canonical on
 * the root route would be emitted beside the page's own. Only leaf routes may
 * call this.
 */
export function canonical(path: string): Head {
  const href = absoluteUrl(path);
  return {
    meta: [{ property: "og:url", content: href }],
    links: [{ rel: "canonical", href }],
  };
}

/** A JSON-LD script tag. The router serialises and escapes it. */
export function jsonLd(data: Record<string, unknown>): HeadTag {
  return { "script:ld+json": { "@context": "https://schema.org", ...data } };
}

/** The complete head of a public page. */
export function pageHead({
  path,
  title,
  description,
  schema = [],
}: {
  path: string;
  title: string;
  description: string;
  schema?: Array<Record<string, unknown>>;
}): Head {
  const { meta, links } = canonical(path);
  return {
    meta: [
      { title },
      { name: "description", content: description },
      { property: "og:title", content: title },
      { property: "og:description", content: description },
      { property: "og:image", content: APP_SOCIAL_IMAGE },
      { name: "twitter:title", content: title },
      { name: "twitter:description", content: description },
      ...meta,
      ...schema.map(jsonLd),
    ],
    links,
  };
}

export type Faq = { q: string; a: string };

export function faqSchema(faqs: Faq[]): Record<string, unknown> {
  return {
    "@type": "FAQPage",
    mainEntity: faqs.map(({ q, a }) => ({
      "@type": "Question",
      name: q,
      acceptedAnswer: { "@type": "Answer", text: a },
    })),
  };
}

export type Step = { title: string; body: string };

export function howToSchema(name: string, steps: Step[]): Record<string, unknown> {
  return {
    "@type": "HowTo",
    name,
    step: steps.map((s, i) => ({
      "@type": "HowToStep",
      position: i + 1,
      name: s.title,
      text: s.body,
    })),
  };
}

/** Home, then this page: the same two levels the page shows at its top. */
export function breadcrumbSchema(label: string, path: string): Record<string, unknown> {
  return {
    "@type": "BreadcrumbList",
    itemListElement: [
      { "@type": "ListItem", position: 1, name: APP_NAME, item: absoluteUrl("/") },
      { "@type": "ListItem", position: 2, name: label, item: absoluteUrl(path) },
    ],
  };
}

const ORGANIZATION_ID = `${SITE_URL}/#organization`;

/** Declared once by the root route, so it is on every page. */
export const siteSchema = (paywall: boolean): Array<Record<string, unknown>> => [
  {
    "@type": "Organization",
    "@id": ORGANIZATION_ID,
    name: APP_NAME,
    url: absoluteUrl("/"),
    logo: absoluteUrl("/icon-512.png"),
  },
  {
    "@type": "WebSite",
    "@id": `${SITE_URL}/#website`,
    name: APP_NAME,
    url: absoluteUrl("/"),
    description: APP_DESCRIPTION,
    publisher: { "@id": ORGANIZATION_ID },
  },
  {
    "@type": "WebApplication",
    "@id": `${SITE_URL}/#app`,
    name: APP_NAME,
    url: absoluteUrl("/"),
    description: APP_DESCRIPTION,
    applicationCategory: "EntertainmentApplication",
    operatingSystem: "Any",
    browserRequirements: "Requires JavaScript",
    publisher: { "@id": ORGANIZATION_ID },
    offers: !paywall
      ? { "@type": "Offer", price: "0", priceCurrency: "USD" }
      : {
          "@type": "Offer",
          price: WEEKLY_PRICE,
          priceCurrency: "USD",
          description: `${TRIAL_DAYS}-day free trial, then $${WEEKLY_PRICE} a week`,
          priceSpecification: {
            "@type": "UnitPriceSpecification",
            price: WEEKLY_PRICE,
            priceCurrency: "USD",
            billingDuration: "P1W",
          },
        },
  },
];
