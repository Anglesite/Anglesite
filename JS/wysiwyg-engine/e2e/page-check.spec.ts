import { fileURLToPath } from "node:url";
import { expect, test, type Page } from "@playwright/test";

/**
 * The audit's full page check (`Resources/PageCheck`): axe-core and the script that runs it, as the
 * app's web view does. It is here because it needs a browser that draws the page.
 */

const file = (name: string) => fileURLToPath(new URL(`../../../Resources/PageCheck/${name}`, import.meta.url));

interface Report {
  isDark: boolean;
  problems: { rule: string; impact: string; help: string; selector: string | null; ratio?: number; needed?: number }[];
}

async function check(page: Page, body: string, { css = "", dark = false } = {}): Promise<Report> {
  await page.emulateMedia({ colorScheme: dark ? "dark" : "light" });
  await page.setContent(`<!doctype html><html lang="en"><head><title>Test</title><style>${css}</style></head><body><main>${body}</main></body></html>`);
  await page.addScriptTag({ path: file("axe.min.js") });
  await page.addScriptTag({ path: file("page-check.js") });
  const run = (contrastOnly: boolean) =>
    (window as unknown as { __anglesitePageCheck: (contrastOnly: boolean) => Promise<string> }).__anglesitePageCheck(contrastOnly);
  return JSON.parse(await page.evaluate(run, dark)) as Report;
}

const rules = ({ problems }: Report) => problems.map(({ rule }) => rule);

test("finds what only a drawn page shows, with a selector for each element", async ({ page }) => {
  const report = await check(page, `
    <h1>Title</h1>
    <p class="low">Hard to read</p>
    <img src="a.png">
    <button class="a" aria-label="a"></button><button class="b" aria-label="b"></button>`, {
    css: ".low { color: #aaa; background: #fff } button { width: 10px; height: 10px; padding: 0; border: 0 }",
  });
  expect(report.isDark).toBe(false);
  expect(rules(report)).toEqual(["color-contrast", "image-alt", "target-size", "target-size"]);
  expect(report.problems[0]).toMatchObject({ selector: "p", impact: "serious", ratio: 2.32, needed: 4.5 });
  for (const { selector } of report.problems) await expect(page.locator(selector!)).toHaveCount(1);
});

test("finds nothing on a good page", async ({ page }) => {
  expect((await check(page, `<h1>Title</h1><p>Text</p><img src="a.png" alt="">`)).problems).toEqual([]);
});

test("looks only at the colors in dark mode", async ({ page }) => {
  const report = await check(page, `<h1>Title</h1><img src="a.png">`, {
    css: "@media (prefers-color-scheme: dark) { body { background: #111; color: #333 } }",
    dark: true,
  });
  expect(report.isDark).toBe(true);
  expect(rules(report)).toEqual(["color-contrast"]);
});

test("waits for no animation, and leaves out what only the preview adds", async ({ page }) => {
  const report = await check(page, `
    <p class="fade">Comes in slowly</p>
    <vite-error-overlay><img src="a.png"></vite-error-overlay>`, {
    css: "@keyframes fade { from { opacity: 0 } } .fade { animation: fade 60s both; color: #aaa; background: #fff }",
  });
  expect(rules(report)).toEqual(["color-contrast"]);
});
