import { test, expect } from "@playwright/test";

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__richText.enter("t1"));
  await page.keyboard.press("ControlOrMeta+A");
});

test("a reading is over the text, and typing goes on after it", async ({ page }) => {
  await page.evaluate(() => {
    window.__richText.beginValueEdit("ruby");
    window.__richText.commitValueEdit("ruby", "say it");
  });
  await expect(page.locator("#canvas ruby > rt")).toHaveText("say it");
  await page.keyboard.type(" more");
  await expect(page.locator("#canvas ruby > rt")).toHaveText("say it");
  await expect.poll(() => page.evaluate(() => {
    const runs = window.__engine.modelSync.getBlock("t1")?.richText ?? [];
    return [runs[0]?.kind, runs[0]?.value, runs.slice(1).map((run) => run.text).join("")];
  })).toEqual(["ruby", "say it", " more"]);
});

test("a date goes on the selected text, which stays selected", async ({ page }) => {
  await page.evaluate(() => {
    window.__richText.beginValueEdit("time");
    window.__richText.commitValueEdit("time", "2027-01-01");
  });
  await expect(page.locator("#canvas time")).toHaveAttribute("datetime", "2027-01-01");
  expect(await page.evaluate(() => getSelection()!.toString())).toBe("Edit me");
});
