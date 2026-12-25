import { createFileRoute } from "@tanstack/react-router";
import { breadcrumbSchema, faqSchema, howToSchema, pageHead } from "@/lib/seo";
import { ContentPage } from "@/components/content/ContentPage";
import { FaqList, Section, StepList } from "@/components/content/parts";

const PATH = "/how-it-works";
const LABEL = "How it works";

export const Route = createFileRoute("/how-it-works")({
  loader: async ({ context }) => (await import("@/lib/content/pages")).howItWorks(context.paywall),
  head: ({ loaderData: page }) =>
    page
      ? pageHead({
          path: PATH,
          title: page.title,
          description: page.description,
          schema: [
            howToSchema(page.h1, page.steps),
            faqSchema(page.faqs),
            breadcrumbSchema(LABEL, PATH),
          ],
        })
      : {},
  component: HowItWorksPage,
});

function HowItWorksPage() {
  const page = Route.useLoaderData();
  return (
    <ContentPage label={LABEL} h1={page.h1} intro={page.intro}>
      <Section title="Step by step">
        <StepList steps={page.steps} numbered />
      </Section>
      <Section title="Questions">
        <FaqList faqs={page.faqs} />
      </Section>
    </ContentPage>
  );
}
