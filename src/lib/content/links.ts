import { APP_NAME } from "@/lib/brand";

// Every public page, once. The footer, the sitemap, llms.txt and the paywall's
// list of ungated paths all read from here, so a page added to this file is
// added everywhere. Kept apart from the copy (./pages.ts), which is only
// loaded by the page that shows it.

export const GUIDES = [
  { path: "/how-it-works", label: "How it works" },
  { path: "/why", label: `Why ${APP_NAME}` },
] as const;

export const ANSWERS = [
  { slug: "is-it-free", label: `Is ${APP_NAME} free?` },
  { slug: "does-it-still-exist", label: `Does ${APP_NAME} still exist?` },
  // The one page that names another product, at the owner's request
  // (2026-12-24: the search goal is that name). It is a factual history with a
  // non-affiliation line, never "X alternative" framing. To take it down,
  // delete this line and its entry in ./pages.ts.
  { slug: "what-happened-to-stumbleupon", label: "What happened to StumbleUpon?" },
] as const;

export const TOPICS = [
  { slug: "random-website-button", label: "Random website button" },
  { slug: "cool-websites", label: "Cool websites" },
  { slug: "websites-when-bored", label: "Websites when bored" },
  { slug: "interesting-websites", label: "Interesting websites" },
  { slug: "useful-websites", label: "Useful websites" },
  { slug: "learn-something-new", label: "Learn something new" },
  { slug: "design-inspiration", label: "Design inspiration" },
  { slug: "hidden-gems", label: "Hidden gems" },
] as const;

export type AnswerSlug = (typeof ANSWERS)[number]["slug"];
export type TopicSlug = (typeof TOPICS)[number]["slug"];

/** When the public copy last changed. Move it when the copy moves. */
export const CONTENT_UPDATED = "2026-12-24";

export const PUBLIC_PAGES: Array<{ path: string; label: string }> = [
  ...GUIDES,
  ...ANSWERS.map((a) => ({ path: `/answers/${a.slug}`, label: a.label })),
  ...TOPICS.map((t) => ({ path: `/discover/${t.slug}`, label: t.label })),
];

// Whole sections rather than exact pages: an unknown slug has to reach the
// 404 screen, not the paywall.
const PUBLIC_SECTIONS = [...GUIDES.map((g) => g.path as string), "/answers", "/discover"];

export function isPublicPath(pathname: string): boolean {
  return PUBLIC_SECTIONS.some((p) => pathname === p || pathname.startsWith(`${p}/`));
}
