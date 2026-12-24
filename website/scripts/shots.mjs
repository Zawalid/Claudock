// One screenshot per screen, top to footer, of a page of the running preview.
//   node scripts/shots.mjs <out-folder> [width] [path]
import { chromium } from 'playwright-core';
import { mkdirSync } from 'node:fs';

const [out = 'shots', width = '1440', path = '/'] = process.argv.slice(2);
mkdirSync(out, { recursive: true });
const browser = await chromium.launch({ channel: 'chrome' });
const height = Number(width) < 600 ? 844 : 900;
const page = await browser.newPage({ viewport: { width: Number(width), height }, deviceScaleFactor: 1 });
const errors = [];
page.on('pageerror', (e) => errors.push(String(e)));
page.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
await page.goto(`http://127.0.0.1:4390${path}`, { waitUntil: 'networkidle' });
const total = await page.evaluate(() => document.documentElement.scrollHeight);
for (let i = 0; i * height < total; i++) {
  await page.evaluate((y) => window.scrollTo({ top: y, behavior: 'instant' }), i * height);
  await page.waitForTimeout(350);
  await page.screenshot({ path: `${out}/${String(i).padStart(2, '0')}.png` });
}
const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
console.log({ total, sideways: wide, errors });
await browser.close();
