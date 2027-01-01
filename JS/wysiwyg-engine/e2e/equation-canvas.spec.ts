import { readFileSync } from "node:fs";
import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

// The Equation sheet of the app draws its formula in a web view, with the page and the two scripts that
// are in this Swift file. No Mac test can look at where the caret is drawn, so this does it.

const swift = readFileSync(new URL("../../../Sources/AnglesiteApp/EquationCanvas.swift", import.meta.url), "utf8");
const constant = (name: string): string => {
  const found = new RegExp(`let ${name} = """\\n([\\s\\S]*?)\\n\\s*"""`).exec(swift);
  if (!found) throw new Error(`${name} isn't in EquationCanvas.swift`);
  return found[1]!;
};

/** `a+b/c` with an empty power on the c, as `MathFormula.editorMarkup` writes it. */
const MARKUP = `<math display="block"><mrow data-path=""><mi data-path="0">a</mi><mo data-path="1">+</mo><mfrac data-path="2"><mrow data-path="2.0"><mi data-path="2.0.0">b</mi></mrow><mrow data-path="2.1"><msup data-path="2.1.0"><mrow data-path="2.1.0.0"><mi data-path="2.1.0.0.0">c</mi></mrow><mrow data-path="2.1.0.1"><mi class="empty">\u25a1</mi></mrow></msup></mrow></mfrac></mrow></math>`;

/** Runs a script of the app with its arguments, as `callAsyncJavaScript` does. The page's own policy lets no
 *  script run. */
async function run<Result>(page: Page, script: string, names: string, ...values: unknown[]): Promise<Result> {
  const body = await page.evaluateHandle<(...values: unknown[]) => Promise<Result>>(`(async (${names}) => { ${constant(script)} })`);
  return body.evaluate((run, values) => run(...values), values);
}
const draw = (page: Page, path: string, offset: number) =>
  run<void>(page, "drawScript", "markup, path, offset, isFocused", MARKUP, path, offset, true);
const box = (page: Page, selector: string) => page.locator(selector).evaluate((el) => el.getBoundingClientRect().toJSON() as DOMRect);
const hit = (page: Page, x: number, y: number) => run<{ path: string; isAfter: boolean }>(page, "hitScript", "x, y", x, y);

test.beforeEach(async ({ page }) => {
  await page.setViewportSize({ width: 600, height: 130 });
  await page.setContent(constant("page"));
});

test("the caret is beside the part that it is after, or in the empty place", async ({ page }) => {
  await draw(page, "", 1);
  let [caret, part] = [await box(page, "#caret"), await box(page, '[data-path="0"]')];
  expect(Math.abs(caret.left + 1 - part.right)).toBeLessThan(1.5);
  expect(caret.height).toBeGreaterThanOrEqual(22);

  await draw(page, "2.0", 0);
  [caret, part] = [await box(page, "#caret"), await box(page, '[data-path="2.0.0"]')];
  expect(Math.abs(caret.left + 1 - part.left)).toBeLessThan(1.5);

  await draw(page, "2.1.0.1", 0);
  [caret, part] = [await box(page, "#caret"), await box(page, ".empty")];
  expect(caret.left).toBeGreaterThan(part.left);
  expect(caret.left).toBeLessThan(part.right);

  await draw(page, "", 3);
  [caret, part] = [await box(page, "#caret"), await box(page, '[data-path="2"]')];
  expect(Math.abs(caret.left + 1 - part.right)).toBeLessThan(1.5);
  expect(caret.height).toBeGreaterThan(30); // as high as the fraction
});

test("a click finds the part under it, and its half", async ({ page }) => {
  await draw(page, "", 3);
  const at = async (selector: string, share: number) => {
    const { left, top, width, height } = await box(page, selector);
    return hit(page, left + width * share, top + height / 2);
  };
  expect(await at('[data-path="0"]', 0.2)).toEqual({ path: "0", isAfter: false });
  expect(await at('[data-path="0"]', 0.8)).toEqual({ path: "0", isAfter: true });
  expect(await at('[data-path="2.0.0"]', 0.8)).toEqual({ path: "2.0.0", isAfter: true });
  expect((await at(".empty", 0.5)).path).toBe("2.1.0.1");
  expect(await hit(page, 590, 65)).toEqual({ path: "", isAfter: true });
  expect(await hit(page, 5, 65)).toEqual({ path: "", isAfter: false });
});
