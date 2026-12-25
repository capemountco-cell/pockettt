import { createFileRoute, notFound } from "@tanstack/react-router";
import { breadcrumbSchema, faqSchema, pageHead } from "@/lib/seo";
import { ANSWERS } from "@/lib/content/links";
import { ContentPage } from "@/components/content/ContentPage";
import { BODY, FG, FaqList, Section } from "@/components/content/parts";

export const Route = createFileRoute("/answers/$slug")({
  loader: async ({ params, context }) => {
    const link = ANSWERS.find((a) => a.slug === params.slug);
    if (!link) throw notFound();
    const { answerPages } = await import("@/lib/content/pages");
    return {
      ...answerPages(context.paywall)[link.slug],
      label: link.label,
      path: `/answers/${link.slug}`,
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
  component: AnswerPage,
});

function AnswerPage() {
  const page = Route.useLoaderData();
  return (
    <ContentPage key={page.path} label={page.label} h1={page.h1} intro={page.intro}>
      {page.sections.map((s) => (
        <Section key={s.title} title={s.title}>
          <div style={{ display: "grid", gap: 12 }}>
            {s.body.map((p) => (
              <p key={p} style={BODY}>
                {p}
              </p>
            ))}
          </div>
        </Section>
      ))}
      <Section title="Questions">
        <FaqList faqs={page.faqs} />
      </Section>
      {page.sources ? (
        <Section title="Sources">
          <ul style={{ margin: 0, padding: 0, listStyle: "none" }}>
            {page.sources.map((s) => (
              <li key={s.href} style={{ padding: "8px 0" }}>
                <a href={s.href} rel="noopener" style={{ color: FG, textUnderlineOffset: 3 }}>
                  <span style={{ textDecoration: "underline" }}>{s.label}</span>
                </a>
              </li>
            ))}
          </ul>
        </Section>
      ) : null}
      {page.notice ? <p style={{ ...BODY, marginTop: 28, fontSize: 13 }}>{page.notice}</p> : null}
    </ContentPage>
  );
}
