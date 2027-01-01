import { expect, test, type Page } from "@playwright/test";
import type { StyleReport } from "../src/host/style-report.js";

// What only a real browser knows: container queries, layout, and how it splits nested rules. The
// rest is in test/host/style-report.test.ts.

async function reportFor(page: Page, selector: string): Promise<StyleReport> {
  await page.goto("/_anglesite/component/Card");
  await page.click(selector);
  return page.evaluate(() => {
    const { __posts } = window as unknown as { __posts: ({ type: string } & StyleReport)[] };
    return __posts.filter((post) => post.type === "anglesite:matched-styles").at(-1)!;
  });
}

function rulesOn(report: StyleReport) {
  return report.elements[0]!.matches.map((match) => {
    const { selector, index, layerName, layer, declarations, atRules } = report.rules[match.rule]!;
    return { selector, index, layerName, layer, atRules, declarations: declarations.map((d) => `${d.property}: ${d.value}`), match };
  });
}

test("tests a container query for each element", async ({ page }) => {
  const inContainer = (report: StyleReport) => rulesOn(report).find((rule) => rule.atRules[0]?.name === "container")!;
  const wide = inContainer(await reportFor(page, "#text"));
  expect(wide.atRules[0]!.prelude.replace(/\s+/g, " ")).toBe("box (width > 300px)");
  expect(wide.match).not.toHaveProperty("container");
  expect(inContainer(await reportFor(page, "#small")).match.container).toBe("false");
  // The sheet that asks is not there any more.
  expect(await page.evaluate(() => document.adoptedStyleSheets.length)).toBe(0);
});

test("gives nested rules the number that they have in the source", async ({ page }) => {
  const report = await reportFor(page, "#text");
  const card = rulesOn(report).filter((rule) => rule.layer === null);
  expect(card.map((rule) => [rule.selector.replace(/^& /, ""), rule.index, rule.declarations])).toEqual([
    [".text", 3, ["top: 1px"]],
    [".text", 4, ["left: 1px"]],
    ["&:hover", 5, ["left: 2px"]],
    ["&", 6, ["left: 3px"]],
    ["&", 8, ["left: 5px"]],
    [".text", 4, ["right: 1px"]],
    [".text", 9, ["margin: var(--space)"]],
  ]);
  expect(card[2]!.match.states).toEqual(["hover"]);
  expect(card[3]!.atRules[0]!.applies).toBe(true);
  expect(card[4]!.atRules[0]!.applies).toBe(false);
});

test("gives the layers in the order of their statement", async ({ page }) => {
  const report = await reportFor(page, "#text");
  const layers = rulesOn(report).filter((rule) => rule.layer !== null);
  expect(layers.map(({ layerName, layer, match }) => [layerName, layer, match.specificity])).toEqual([
    ["theme", 1, [0, 0, 1]],
    ["base", 0, [1, 0, 0]],
  ]);
  // The browser agrees: the weaker selector in the stronger layer wins.
  expect(await page.evaluate(() => getComputedStyle(document.getElementById("text")!).color)).toBe("rgb(1, 1, 1)");
  expect(report.elements.map((element) => element.tag)).toEqual(["p", "div", "body", "html"]);
});
