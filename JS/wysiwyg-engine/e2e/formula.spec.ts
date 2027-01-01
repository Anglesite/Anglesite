import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

// Chromium and WebKit have a caret of their own beside an element that can't be edited, and the app's
// preview is WebKit, so this runs in both.

const SQUARE = "<math><msup><mi>x</mi><mn>2</mn></msup></math>";
const ROOT = "<math><msqrt><mi>y</mi></msqrt></math>";

/** A new last paragraph with `html`, in which each `<math>` is a formula of the page. */
async function open(page: Page, html: string): Promise<void> {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate(() => window.__enableBlockTyping());
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
  await page.keyboard.type("-");
  await page.evaluate((html) => {
    const nodes = Array.from(new DOMParser().parseFromString(html, "text/html").body.childNodes);
    const range = document.createRange();
    range.selectNodeContents(window.__richText.activeElement!);
    getSelection()!.removeAllRanges();
    getSelection()!.addRange(range);
    window.__richText.insert(nodes);
  }, html);
}

/** The saved text of the last paragraph, with each formula in braces. */
const saved = (page: Page) =>
  page.evaluate(() => {
    const { rootIds, blocks } = window.__engine.modelSync.current;
    const words = (run: { kind: string; text: string; value?: string }) =>
      run.kind === "math" ? `{${new DOMParser().parseFromString(run.value!, "text/html").body.textContent}}` : run.text.replaceAll("\u00a0", " ");
    return (blocks[rootIds.at(-1)!]?.richText ?? []).map(words).join("");
  });

test("typing goes on before, between and after formulas", async ({ page }) => {
  await open(page, SQUARE + ROOT);
  await page.keyboard.type(" end");
  await page.keyboard.press("Home");
  await page.keyboard.type("start ");
  await page.keyboard.press("ArrowRight"); // selects the first one
  await page.keyboard.press("ArrowRight");
  await page.keyboard.type(" and ");
  await expect.poll(() => saved(page)).toBe("start {x2} and {y} end");
});

test("the arrow keys select a formula on the way in the two directions", async ({ page }) => {
  await open(page, `a${SQUARE}b`);
  // Chromium gives the letter as it draws it, in italics.
  const selected = () => page.evaluate(() => getSelection()!.toString().normalize("NFKC").replace(/\s|\ufeff/g, ""));
  await page.keyboard.press("ArrowLeft"); // before the b
  await page.keyboard.press("ArrowLeft");
  expect(await selected()).toBe("x2");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.type("1");
  await page.keyboard.press("ArrowRight");
  expect(await selected()).toBe("x2");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.type("2");
  await expect.poll(() => saved(page)).toBe("a1{x2}2b");
});

test("a click selects a formula, and Delete takes it away", async ({ page }) => {
  await open(page, `a${SQUARE}b${ROOT}`);
  await page.locator("#canvas math").first().click();
  await page.keyboard.press("Delete");
  await page.keyboard.type("-");
  await expect.poll(() => saved(page)).toBe("a-b{y}");
  await page.keyboard.press("End");
  await page.keyboard.press("Backspace");
  await expect.poll(() => saved(page)).toBe("a-b");
});

test("typing takes the place of a selected formula", async ({ page }) => {
  await open(page, `a${SQUARE}b`);
  await page.locator("#canvas math").click();
  await page.keyboard.type("new");
  await expect.poll(() => saved(page)).toBe("anewb");
});

test("Return divides a text beside a formula, and Backspace joins it again", async ({ page }) => {
  await open(page, `a${SQUARE}${ROOT}`);
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("Enter");
  await expect.poll(() => saved(page)).toBe("{y}");
  await expect(page.locator("#canvas > p").last().locator("math")).toHaveCount(1);
  await page.keyboard.press("Backspace");
  await expect.poll(() => saved(page)).toBe("a{x2}{y}");
  await page.keyboard.type("+");
  await expect.poll(() => saved(page)).toBe("a{x2}+{y}");
});

test("the arrow keys go from a formula at the end of a text to the next text", async ({ page }) => {
  await open(page, SQUARE);
  await page.keyboard.press("Enter");
  await page.keyboard.type("Next");
  await page.keyboard.press("Home");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.type("!");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.type("?");
  await expect.poll(() => saved(page)).toBe("?Next");
  await expect(page.locator("#canvas > p").nth(-2)).toContainText("!");
});

test("the edit leaves nothing on the page", async ({ page }) => {
  await open(page, `a${SQUARE}`);
  await page.keyboard.press("Escape");
  await expect(page.locator("#canvas anglesite-formula")).toHaveCount(0);
  expect(await page.locator("#canvas > p").last().evaluate((p) => p.textContent)).toBe("ax2");
});

test("a new formula goes at the caret, and a changed one in its old place", async ({ page }) => {
  await open(page, `a${SQUARE}b`);
  const put = (source: string) =>
    page.evaluate((source) => {
      const context = window.__richText.beginFormulaEdit();
      (document.activeElement as HTMLElement | null)?.blur(); // the sheet takes the keyboard
      return { old: context?.source ?? null, result: window.__richText.commitFormulaEdit(source) };
    }, source);
  expect(await put(ROOT)).toEqual({ old: null, result: "applied" });
  await page.keyboard.type("!");
  await expect.poll(() => saved(page)).toBe("a{x2}b{y}!");
  await page.locator("#canvas math").first().dblclick();
  expect(await put(ROOT)).toEqual({ old: SQUARE, result: "applied" });
  await page.keyboard.type("?");
  await expect.poll(() => saved(page)).toBe("a{y}?b{y}!");
});
