import type { APIRoute } from 'astro';
import { faq } from '../data/faq';
import { disclaimer, links, site, version } from '../data/site';

// A short plain-text guide to the site for language models (the llms.txt convention), built from the same records
// as the pages so it cannot disagree with them.
export const GET: APIRoute = () => {
  const lines = [
    `# ${site.name}`,
    '',
    `> ${site.description} A native macOS app, open source, made by Walid Zakan.`,
    '',
    '## Key facts',
    '',
    `- Version: ${version}, for macOS ${site.minimumMacOS} or later, with the Claude desktop app in Applications.`,
    '- Price: free, MIT licence.',
    '- Session panel: press ⌥⌘K in any app to see every running Claude Code session, reply to it, answer its question or start a new one.',
    '- Projects: rename a project folder and keep its conversations, memory and settings.',
    `- ${disclaimer}`,
    '- Privacy: it signs in to nothing and sends none of your files or conversations anywhere. It has your own Claude Code ask Anthropic for your usage. This site uses no cookies and no analytics.',
    `- Source and downloads: ${links.repo}. Latest release: ${links.releases}.`,
    `- Maker: Walid Zakan (${links.author}).`,
    '',
    '## Pages',
    '',
    `- [Home](${site.url}/): what Claudock does, with screenshots`,
    `- [Install](${site.url}/install/): DMG, Homebrew, first run and updates`,
    `- [Changelog](${site.url}/changelog/)`,
    `- [Privacy](${site.url}/privacy/)`,
    `- [Two Claude accounts on one Mac](${site.url}/guides/two-claude-accounts-on-one-mac/)`,
    `- [Keep Claude Code conversations past 30 days](${site.url}/guides/keep-claude-code-conversations/)`,
    '',
    '## Questions',
    '',
    ...faq.flatMap((f) => [`### ${f.q}`, '', f.a, '']),
  ];
  return new Response(lines.join('\n'), { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
};
