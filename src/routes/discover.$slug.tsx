import { createFileRoute, Link, notFound } from "@tanstack/react-router";
import { breadcrumbSchema, faqSchema, pageHead } from "@/lib/seo";
import { TOPICS } from "@/lib/content/links";
import { ContentPage } from "@/components/content/ContentPage";
import { BODY, BORDER, FG, FaqList, Section, StepList } from "@/components/content/parts";

export const Route = createFileRoute("/discover/$slug")({
  loader: async ({ params, context }) => {
    const link = TOPICS.find((t) => t.slug === params.slug);
    if (!link) throw notFound();
    const { topicPages } = await import("@/lib/content/pages");
    return {
      ...topicPages(context.paywall)[link.slug],
      label: link.label,
      path: `/discover/${link.slug}`,
    };
  },
  head: ({ loaderData: page }) =>
    page
      ? pageHead({
          path: page.path,
          title: page.title,
          description: page.description,
          schema: [faqSchema(page.faqs), breadcrumbSchema(page.label, page.path)],
        })
      : { meta: [{ name: "robots", content: "noindex" }] },
  component: TopicPage,
});

function TopicPage() {
  const page = Route.useLoaderData();
  return (
    <ContentPage key={page.path} label={page.label} h1={page.h1} intro={page.intro}>
      <Section title="How to do it">
        <StepList steps={page.steps} numbered />
      </Section>
      <Section title="Three tips">
        <StepList steps={page.tips} />
      </Section>
      <Section title="Recommended settings">
        <p style={BODY}>{page.settings}</p>
      </Section>
      <Section title="Questions">
        <FaqList faqs={page.faqs} />
      </Section>
      <Section title="More to discover">
        <ul
          style={{
            display: "flex",
            flexWrap: "wrap",
            gap: 10,
            margin: 0,
            padding: 0,
            listStyle: "none",
          }}
        >
          {TOPICS.filter((t) => t.label !== page.label).map((t) => (
            <li key={t.slug}>
              <Link
                to="/discover/$slug"
                params={{ slug: t.slug }}
                style={{
                  display: "inline-flex",
                  minHeight: 44,
                  alignItems: "center",
                  padding: "0 16px",
                  borderRadius: 999,
                  border: `1px solid ${BORDER}`,
                  fontSize: 15,
                  color: FG,
                  textDecoration: "none",
                }}
              >
                {t.label}
              </Link>
            </li>
          ))}
        </ul>
      </Section>
    </ContentPage>
  );
}
