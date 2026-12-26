import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

const LONG = "This paragraph has enough words in it to need more than one line in a narrow window. ".repeat(4).trim();

/** Blocks 0 and 1 are components, 2 is "Edit **me**", and the rest are these texts. */
async function open(page: Page, texts: string[]): Promise<void> {
  await page.setViewportSize({ width: 400, height: 800 });
  await page.goto("/fixture.html");
  await page.evaluate((t) => window.__enableTextNavigation(t), texts);
}

const block = (page: Page, index: number) => page.locator("#canvas > div").nth(index);

/** The caret as [block index, characters before it]. */
const caret = (page: Page) =>
  page.evaluate(() => {
    const range = window.getSelection()!.getRangeAt(0);
    const blocks = Array.from(document.querySelectorAll("#canvas > div"));
    const index = blocks.findIndex((b) => b.contains(range.startContainer));
    const before = document.createRange();
    before.setStart(blocks[index]!, 0);
    before.setEnd(range.startContainer, range.startOffset);
    return [index, before.toString().length];
  });

test("one click puts the caret at the place clicked, and typing goes there", async ({ page }) => {
  await open(page, ["0123456789"]);
  const at = await block(page, 3).evaluate((el) => {
    const range = document.createRange();
    range.setStart(el.firstChild!, 5);
    range.setEnd(el.firstChild!, 6);
    const rect = range.getBoundingClientRect();
    return { x: rect.left + 1, y: rect.top + rect.height / 2 };
  });
  await page.mouse.click(at.x, at.y);
  expect(await caret(page)).toEqual([3, 5]);
  await page.keyboard.type("ab");
  await expect(block(page, 3)).toHaveText("01234ab56789");
});

test("a double click selects a word", async ({ page }) => {
  await open(page, ["word"]);
  await block(page, 3).dblclick({ position: { x: 20, y: 18 } });
  expect(await page.evaluate(() => window.getSelection()!.toString())).toBe("word");
});

test("a click on a component starts no edit", async ({ page }) => {
  await open(page, []);
  await block(page, 0).click();
  expect(await page.evaluate(() => window.__richText.activeBlockId)).toBeNull();
  expect(await page.evaluate(() => window.__engine.selection.current)).toBe("b1");
});

test("arrow keys go to the next and the previous text at its edges only", async ({ page }) => {
  await open(page, ["One", LONG, "Last"]);
  await block(page, 3).click({ position: { x: 12, y: 18 } });
  await page.keyboard.press("End");
  await page.keyboard.press("ArrowRight");
  expect(await caret(page)).toEqual([4, 0]);
  await page.keyboard.press("ArrowLeft");
  expect(await caret(page)).toEqual([3, 3]);

  await page.keyboard.press("ArrowDown");
  expect((await caret(page))[0]).toBe(4);
  // The long paragraph has several lines: the next press stays in it.
  await page.keyboard.press("ArrowDown");
  expect((await caret(page))[0]).toBe(4);
  for (let i = 0; i < 40 && (await caret(page))[0] === 4; i++) await page.keyboard.press("ArrowDown");
  expect((await caret(page))[0]).toBe(5);
  await page.keyboard.press("ArrowDown");
  expect((await caret(page))[0]).toBe(5);
  await page.keyboard.press("ArrowUp");
  const [index, offset] = await caret(page);
  expect(index).toBe(4);
  expect(offset).toBeGreaterThan(LONG.length / 2); // on its last line
  expect(await page.evaluate(() => window.__engine.selection.current)).toBe(
    await block(page, 4).getAttribute("data-anglesite-block-id"),
  );
});

test("arrow keys go past text in a closed disclosure, and past a line wrap in the source", async ({ page }) => {
  await open(page, ["One", "Hidden", "Last"]);
  await page.evaluate(() => {
    const blocks = document.querySelectorAll("#canvas > div");
    const details = document.createElement("details");
    blocks[4]!.before(details);
    details.append(document.createElement("summary"), blocks[4]!);
    blocks[3]!.textContent = "\n  One\n  ";
  });
  await page.locator("#canvas > div", { hasText: "One" }).click({ position: { x: 12, y: 18 } });
  await page.keyboard.press("End");
  await page.keyboard.press("ArrowRight");
  expect(await page.evaluate(() => window.__richText.activeElement?.textContent)).toBe("Last");
  await page.keyboard.press("ArrowLeft");
  expect(await page.evaluate(() => window.__richText.activeElement?.textContent)).toContain("One");
});
