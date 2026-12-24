import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

/** A file of the app's repository, so the site never disagrees with it. The build runs from the website folder. */
function repoFile(name: string): string {
  for (const dir of [resolve(process.cwd(), '..'), process.cwd()]) {
    try {
      return readFileSync(resolve(dir, name), 'utf8');
    } catch {
      // try the next place
    }
  }
  throw new Error(`Could not read ${name} from the app's repository.`);
}

export const version = repoFile('VERSION').trim();

export interface Release {
  version: string;
  date: string;
  groups: { heading: string; items: string[] }[];
}

/** The releases in CHANGELOG.md: "## [x] - date", optional "### heading", then "- item" lines that may wrap. */
export function releases(): Release[] {
  const out: Release[] = [];
  let release: Release | undefined;
  for (const line of repoFile('CHANGELOG.md').split('\n')) {
    const head = line.match(/^## \[(\d[^\]]*)\]\s*-\s*(\S+)/);
    if (head?.[1] && head[2]) {
      release = { version: head[1], date: head[2], groups: [{ heading: '', items: [] }] };
      out.push(release);
      continue;
    }
    if (line.startsWith('## ')) {
      release = undefined;
      continue;
    }
    if (!release) continue;
    const sub = line.match(/^### (.+)/);
    const items = release.groups[release.groups.length - 1]?.items;
    if (sub?.[1]) release.groups.push({ heading: sub[1], items: [] });
    else if (line.startsWith('- ')) release.groups[release.groups.length - 1]?.items.push(line.slice(2).trim());
    else if (line.startsWith('  ') && items?.length) items[items.length - 1] += ` ${line.trim()}`;
  }
  return out;
}

const repo = 'https://github.com/Zawalid/Claudock';

export const links = {
  repo,
  releases: `${repo}/releases`,
  download: `${repo}/releases/latest/download/Claudock.dmg`,
  issues: `${repo}/issues`,
  license: `${repo}/blob/main/LICENSE`,
  author: 'https://www.zawalid.com',
  github: 'https://github.com/Zawalid',
  x: 'https://x.com/Zawaalid',
};

export const brew = ['brew trust zawalid/claudock', 'brew install --cask zawalid/claudock/claudock'];

export const disclaimer = "Claudock is not made by, endorsed by or affiliated with Anthropic. Claude is Anthropic's product and name.";

export const site = {
  name: 'Claudock',
  url: 'https://claudock.zawalid.com',
  title: 'Claudock: every Claude account on one Mac',
  description:
    'A free Mac app for running several Claude accounts side by side: see the limits of each, search your conversations and carry on where there is room.',
  /** The day the pages last changed in a way worth telling a search engine about. */
  updated: '2026-12-24',
  minimumMacOS: '26',
};
