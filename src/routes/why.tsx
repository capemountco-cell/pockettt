import { createFileRoute } from "@tanstack/react-router";
import { APP_NAME } from "@/lib/brand";
import { breadcrumbSchema, faqSchema, pageHead } from "@/lib/seo";
import { ContentPage } from "@/components/content/ContentPage";
import { BORDER, FaqList, MUTED, Section, StepList } from "@/components/content/parts";

const PATH = "/why";
const LABEL = `Why ${APP_NAME}`;

export const Route = createFileRoute("/why")({
  loader: async ({ context }) => (await import("@/lib/content/pages")).why(context.paywall),
  head: ({ loaderData: page }) =>
    page
      ? pageHead({
          path: PATH,
          title: page.title,
          description: page.description,
          schema: [faqSchema(page.faqs), breadcrumbSchema(LABEL, PATH)],
        })
      : {},
  component: WhyPage,
});

function WhyPage() {
  const page = Route.useLoaderData();
  return (
    <ContentPage label={LABEL} h1={page.h1} intro={page.intro}>
      <Section title="What you get">
        <StepList steps={page.reasons} />
      </Section>
      <Section title="How it compares">
        <div
          role="region"
          aria-label="Comparison table"
          tabIndex={0}
          style={{ overflowX: "auto", border: `1px solid ${BORDER}`, borderRadius: 16 }}
        >
          <table style={{ width: "100%", minWidth: 620, borderCollapse: "collapse", fontSize: 14 }}>
            <thead>
              <tr>
                <td style={CELL} />
                {page.columns.map((c) => (
                  <th key={c} scope="col" style={{ ...CELL, fontWeight: 700 }}>
                    {c}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {page.rows.map((row) => (
                <tr key={row.label} style={{ borderTop: `1px solid ${BORDER}` }}>
                  <th scope="row" style={{ ...CELL, fontWeight: 600 }}>
                    {row.label}
                  </th>
                  {row.cells.map((cell, i) => (
                    <td key={page.columns[i]} style={i === 0 ? CELL : { ...CELL, color: MUTED }}>
                      {cell}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Section>
      <Section title="Questions">
        <FaqList faqs={page.faqs} />
      </Section>
    </ContentPage>
  );
}

const CELL: React.CSSProperties = { padding: "12px 14px", textAlign: "left", verticalAlign: "top" };
