import { createFileRoute } from "@tanstack/react-router";
import { APP_NAME } from "@/lib/brand";
import { fetchPaywallEnabled } from "@/lib/paywall";
import { termsLine } from "@/lib/pricing";
import { absoluteUrl } from "@/lib/seo";
import { homeFaqs } from "@/lib/content/home";
import { PUBLIC_PAGES } from "@/lib/content/links";

/** A plain summary for AI assistants, built from the same copy as the pages. */
export const Route = createFileRoute("/llms.txt")({
  server: {
    handlers: {
      GET: async () => {
        const paywall = await fetchPaywallEnabled();
        const body = `# ${APP_NAME}

> ${APP_NAME} is a website discovery app for phones and computers. One tap opens one website, full screen. ${termsLine(paywall)}

This ${APP_NAME} (${absoluteUrl("/")}) is an independent product. It is not affiliated with any other app or company that has used the name.

## Features

- One website per tap, with no feed to scroll
- Sites already shown are left out until you start over
- Likes and passes shape what comes next, and part of each batch stays random
- Save sites to a private History
- Comment on a site, or send it to a friend
- Submit a website; some kinds are asked to buy a place on the Explore board
- Runs in the browser, with nothing to install
- ${paywall ? "An account and a payment card are required" : "No account is needed to start; the inbox needs one"}

## Pages

- [Home](${absoluteUrl("/")})
${PUBLIC_PAGES.map((p) => `- [${p.label}](${absoluteUrl(p.path)})`).join("\n")}

## FAQ

${homeFaqs(paywall)
  .map((f) => `### ${f.q}\n\n${f.a}`)
  .join("\n\n")}
`;
        return new Response(body, {
          headers: {
            "content-type": "text/plain; charset=utf-8",
            "cache-control": "public, max-age=3600",
          },
        });
      },
    },
  },
});
