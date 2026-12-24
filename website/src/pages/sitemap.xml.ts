import type { APIRoute } from 'astro';
import { releases, site } from '../data/site';

const entry = (path: string, lastmod: string) =>
  `  <url>\n    <loc>${new URL(path, site.url).toString()}</loc>\n    <lastmod>${lastmod}</lastmod>\n  </url>`;

/** Every public page. The pages are known at build time, so this stays a plain list with no integration to maintain. */
export const GET: APIRoute = () => {
  const paths = ['/', '/install/', '/privacy/', '/guides/two-claude-accounts-on-one-mac/', '/guides/keep-claude-code-conversations/'];
  const urls = paths.map((p) => entry(p, site.updated));
  urls.push(entry('/changelog/', releases()[0]?.date ?? site.updated));
  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls.join('\n')}\n</urlset>\n`;
  return new Response(xml, { headers: { 'Content-Type': 'application/xml; charset=utf-8' } });
};
