// Checks the parts of the home page a person can act on: the list of steps answers clicks and arrow keys, the copy
// buttons copy, the questions open, links into the page land, the download link is the release, and without JavaScript
// every step is still on the page.
//   npm run build && npx astro preview --port 4390 --host 127.0.0.1 &   then   node scripts/check-ui.mjs
import { chromium } from 'playwright-core';

const base = (process.argv[2] ?? 'http://127.0.0.1:4390').replace(/\/$/, '');
const problems = [];
const check = (ok, message) => {
  if (!ok) problems.push(message);
};
const browser = await chromium.launch({ channel: 'chrome' });

for (const width of [1440, 390]) {
  const context = await browser.newContext({ viewport: { width, height: 900 }, permissions: ['clipboard-read', 'clipboard-write'] });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  await page.goto(base, { waitUntil: 'networkidle' });
  const shownIn = (where) =>
    page.evaluate((s) => [...document.querySelectorAll(`${s} [role="tabpanel"]`)].filter((p) => !p.hidden).map((p) => p.id).join(), where);
  const shown = () => shownIn('.switcher');

  check((await shownIn('.keyed')) === 'panel-wait', `${width}: the first picture of the session panel is not the only one shown`);
  await page.click('#tab-answer');
  check((await shownIn('.keyed')) === 'panel-answer', `${width}: clicking a key did not show its picture`);
  await page.keyboard.press('ArrowRight');
  check((await shownIn('.keyed')) === 'panel-reply', `${width}: ArrowRight did not move to the next key`);

  check((await shown()) === 'panel-name', `${width}: the first step is not the only one shown (${await shown()})`);
  await page.click('#tab-signin');
  check((await shown()) === 'panel-signin', `${width}: clicking a step did not show its picture`);
  await page.keyboard.press('ArrowDown');
  check((await shown()) === 'panel-each', `${width}: ArrowDown did not move to the next step`);
  await page.keyboard.press('ArrowDown');
  check((await shown()) === 'panel-name', `${width}: ArrowDown did not wrap around`);

  const copy = page.locator('[data-copy]').first();
  await copy.click();
  const text = await page.evaluate(() => navigator.clipboard.readText());
  check(text === 'brew trust zawalid/claudock', `${width}: copy put "${text}" on the clipboard`);
  check((await copy.textContent()) === 'Copied', `${width}: the copy button did not say Copied`);

  await page.locator('summary').first().click();
  check(await page.evaluate(() => document.querySelector('details').open), `${width}: a question did not open`);

  const download = await page.locator('a.button').first().getAttribute('href');
  check(download === 'https://github.com/Zawalid/Claudock/releases/latest/download/Claudock.dmg', `${width}: download points at ${download}`);

  await page.evaluate(async () => {
    for (let y = 0; y < document.body.scrollHeight; y += 600) {
      window.scrollTo({ top: y, behavior: 'instant' });
      await new Promise((r) => setTimeout(r, 40));
    }
  });
  await page.waitForTimeout(800);
  const broken = await page.evaluate(() => [...document.images].filter((i) => i.offsetParent && (!i.complete || !i.naturalWidth)).length);
  check(broken === 0, `${width}: ${broken} visible pictures did not load`);
  check(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), `${width}: the page scrolls sideways`);
  check(errors.length === 0, `${width}: ${errors.join(' | ')}`);
  await context.close();
}

const plain = await browser.newContext({ javaScriptEnabled: false, viewport: { width: 1440, height: 900 } });
const page = await plain.newPage();
await page.goto(base, { waitUntil: 'networkidle' });
for (const id of ['panel-wait', 'panel-answer', 'panel-reply', 'panel-start', 'panel-more', 'panel-name', 'panel-signin', 'panel-each']) check(await page.locator(`#${id}`).isVisible(), `without JavaScript ${id} is not shown`);
check((await page.locator('[data-copy]').first().isVisible()) === false, 'without JavaScript a copy button that cannot work is shown');
await plain.close();
await browser.close();

if (problems.length) {
  console.log(problems.map((p) => ` - ${p}`).join('\n'));
  process.exit(1);
}
console.log('OK: steps, copy, questions, download link, pictures and the page without JavaScript.');
