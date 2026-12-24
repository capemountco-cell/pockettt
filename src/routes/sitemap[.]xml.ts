import { createFileRoute } from "@tanstack/react-router";
import { absoluteUrl } from "@/lib/seo";
import { CONTENT_UPDATED, PUBLIC_PAGES } from "@/lib/content/links";

/**
 * Every page a search engine may index.
 *
 * Nothing comes from the database because nothing in it has a public page:
 * catalogue sites, saves and comments are only visible inside the app. If
 * collections ever get public URLs, their rows belong here.
 */
export const Route = createFileRoute("/sitemap.xml")({
  server: {
    handlers: {
      GET: () => {
        const urls = ["/", ...PUBLIC_PAGES.map((p) => p.path)]
          .map(
            (path) =>
              `  <url><loc>${absoluteUrl(path)}</loc><lastmod>${CONTENT_UPDATED}</lastmod></url>`,
          )
          .join("\n");
        return new Response(
          `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls}\n</urlset>\n`,
          {
            headers: {
              "content-type": "application/xml; charset=utf-8",
              "cache-control": "public, max-age=3600",
            },
          },
        );
      },
    },
  },
});
