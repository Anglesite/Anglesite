import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

/**
 * The 3D DOM exploder in a real browser (#1999, design doc
 * `docs/superpowers/specs/2026-09-13-3d-dom-exploder-design.md` §11). jsdom has no layout, so
 * geometry, hit-testing through 3D transforms and the live-update observers are only provable
 * here. The fixture page (`fixture-page.ts`) builds the exploder as `window.__domExploder`, wired
 * to its own engine, and collects the native messages in `window.__exploderMessages`.
 */

const STAGE = "#__anglesite-dom-exploder";

async function open(page: Page): Promise<void> {
  await page.evaluate(() => window.__domExploder.open());
  await expect(page.locator(STAGE)).toHaveCount(1);
}

/** Every element the exploder should draw: the same walk as `buildLayerModel`, done by hand. */
async function expectedElementCount(page: Page): Promise<number> {
  return page.evaluate(() => {
    const skipped = new Set(["head", "script", "style", "template", "noscript", "astro-dev-toolbar"]);
    // Elements drawn below `el`; a display:contents wrapper draws nothing but its children do.
    const below = (el: Element): number => {
      let n = 0;
      for (const child of Array.from(el.children)) {
        if (skipped.has(child.localName) || child.id.startsWith("__anglesite-")) continue;
        if (child.checkVisibility()) n += 1 + below(child);
        else if (getComputedStyle(child).display === "contents") n += below(child);
      }
      return n;
    };
    return 1 + below(document.body);
  });
}

test.beforeEach(async ({ page }) => {
  // No open animation or transitions: geometry is read the moment a key is pressed.
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.goto("/fixture.html");
});

test("opening draws one box per rendered element, each over its element when flat", async ({ page }) => {
  const expected = await expectedElementCount(page);
  await open(page);
  await expect(page.locator(`${STAGE} .box`)).toHaveCount(expected);

  // The fixture fits the viewport, so the fitted view is zoom 1 with no pan, and a flat stage
  // lines every box up with its element.
  expect(await page.evaluate(() => window.__domExploder.view?.zoom)).toBe(1);
  await page.keyboard.press("f"); // flatten: the plan view is an outline overlay of the page
  const worst = await page.evaluate(() => {
    const model = window.__domExploder.model;
    if (!model) throw new Error("exploder has no model");
    let worstDelta = 0;
    for (const node of model.nodes) {
      if (node.rect.width === 0 || node.rect.height === 0) continue; // drawn as a marker, not a box
      const box = document.querySelector(`#__anglesite-dom-exploder .box[data-index="${node.index}"]`);
      if (!box) throw new Error(`no box for node ${node.index}`);
      const a = box.getBoundingClientRect();
      const b = node.element.getBoundingClientRect();
      worstDelta = Math.max(worstDelta, Math.abs(a.left - b.left), Math.abs(a.top - b.top),
        Math.abs(a.width - b.width), Math.abs(a.height - b.height));
    }
    return worstDelta;
  });
  expect(worst).toBeLessThanOrEqual(1);
});

test("a zero-size clipping wrapper gets a marker; a display:none subtree gets no box", async ({ page }) => {
  await open(page);
  const result = await page.evaluate(() => {
    const model = window.__domExploder.model;
    if (!model) throw new Error("exploder has no model");
    const wrapper = model.nodes.find((n) => n.id === "zero-wrapper");
    const hidden = model.nodes.filter((n) => n.element.closest("#hidden-subtree"));
    const box = wrapper
      ? document.querySelector(`#__anglesite-dom-exploder .box[data-index="${wrapper.index}"]`)
      : null;
    return { hasWrapper: !!wrapper, markerClass: box?.classList.contains("zero") ?? false, hidden: hidden.length };
  });
  expect(result).toEqual({ hasWrapper: true, markerClass: true, hidden: 0 });
});

test("a display:contents island draws no box of its own but its content does", async ({ page }) => {
  await open(page);
  const result = await page.evaluate(() => {
    const model = window.__domExploder.model;
    if (!model) throw new Error("exploder has no model");
    const child = model.nodes.find((n) => n.id === "island-child");
    return {
      islandDrawn: model.nodes.some((n) => n.tag === "astro-island"),
      childParentTag: child && child.parent !== null ? model.nodes[child.parent]?.tag : null,
      childDepth: child?.depth,
    };
  });
  expect(result).toEqual({ islandDrawn: false, childParentTag: "body", childDepth: 1 });
});

test("dragging rotates the stage, 0 resets it, and the wheel zooms", async ({ page }) => {
  await open(page);
  // An empty corner of the scrim, away from the HUD (top right) and the blocks (top left).
  await page.mouse.move(200, 600);
  await page.mouse.down();
  await page.mouse.move(260, 560, { steps: 6 });
  await page.mouse.up();
  const turned = await page.evaluate(() => window.__domExploder.view);
  expect(turned?.rotateY).toBeGreaterThan(0);
  expect(turned?.rotateX).toBeGreaterThan(0);
  await expect(page.locator(`${STAGE} .stage`)).toHaveAttribute("style", /rotateY\((?!0deg)/);

  await page.keyboard.press("0");
  const reset = await page.evaluate(() => window.__domExploder.view);
  expect(reset?.rotateX).toBe(0);
  expect(reset?.rotateY).toBe(0);

  await page.mouse.move(400, 400);
  await page.mouse.wheel(0, -300);
  await expect.poll(() => page.evaluate(() => window.__domExploder.view?.zoom ?? 0)).toBeGreaterThan(1);
});

test("clicking the box over a block selects it in the editor and logs the pick", async ({ page }) => {
  await open(page);
  const index = await page.evaluate(
    () => window.__domExploder.model?.nodes.find((n) => n.element.getAttribute("data-anglesite-block-id") === "b2")?.index,
  );
  expect(index).toBeDefined();
  // Dispatched on the box itself: a real click at its center lands on whichever child box is
  // nearest the camera, which is a different (though same-block) element.
  await page.locator(`${STAGE} .box[data-index="${index}"]`).dispatchEvent("click");

  await expect.poll(() => page.evaluate(() => window.__engine.selection.current)).toBe("b2");
  const pick = await page.evaluate(() => window.__exploderMessages.find((m) => m.type === "pick"));
  expect(pick).toMatchObject({ type: "pick", summary: { blockId: "b2", tag: "div" } });
  if (pick?.type === "pick") expect(pick.summary.line).toMatch(/^exploder: div#canvas > div:nth-child\(2\) \(depth 2, /);
});

test("Esc closes the stage and leaves the page exactly as it was", async ({ page }) => {
  const before = await page.evaluate(() => document.body.innerHTML);
  await open(page);
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("Escape");
  await expect(page.locator(STAGE)).toHaveCount(0);
  expect(await page.evaluate(() => document.body.innerHTML)).toBe(before);
  expect(await page.evaluate(() => window.__exploderMessages.map((m) => m.type === "state" && m.open))).toEqual([true, false]);
});

test("an element inserted while open gets a box after the debounce", async ({ page }) => {
  await open(page);
  const boxes = page.locator(`${STAGE} .box`);
  const before = await boxes.count();
  await page.evaluate(() => {
    const p = document.createElement("p");
    p.id = "late-arrival";
    p.textContent = "Added after opening";
    document.body.append(p);
  });
  await expect(boxes).toHaveCount(before + 1);
});

test("a 2,000-element page holds the 300-node cap, badges what it drops, and builds in budget", async ({ page }, testInfo) => {
  await page.evaluate(() => {
    const big = document.createElement("div");
    big.id = "big";
    for (let i = 0; i < 20; i++) {
      const section = document.createElement("section");
      for (let j = 0; j < 100; j++) {
        const span = document.createElement("span");
        span.textContent = `${i}.${j} `;
        section.append(span);
      }
      big.append(section);
    }
    document.body.append(big);
  });

  const timings = await page.evaluate(() => {
    const time = (cap?: number) => {
      const exploder = window.__createDomExploder(cap);
      const start = performance.now();
      exploder.open();
      const ms = performance.now() - start;
      const model = exploder.model;
      const result = { ms, nodes: model?.nodes.length ?? 0, total: model?.total ?? 0, truncated: model?.truncated ?? false,
        badges: document.querySelectorAll("#__anglesite-dom-exploder .badge").length };
      exploder.close();
      return result;
    };
    return { at300: time(), at600: time(600), at1500: time(1500) };
  });

  expect(timings.at300.nodes).toBe(300);
  expect(timings.at300.truncated).toBe(true);
  expect(timings.at300.total).toBeGreaterThan(2000);
  expect(timings.at300.badges).toBeGreaterThan(0);
  // §9's budget is 50ms per build at 300 nodes; CI runners get 4× headroom.
  expect(timings.at300.ms).toBeLessThan(200);
  // Recorded, not asserted (§9): these decide whether the cap can rise or a canvas renderer is needed.
  testInfo.annotations.push({
    type: "dom-exploder build ms",
    description: `300: ${timings.at300.ms.toFixed(1)}, 600: ${timings.at600.ms.toFixed(1)}, 1500: ${timings.at1500.ms.toFixed(1)}`,
  });
  console.log(`dom-exploder build ms — 300: ${timings.at300.ms.toFixed(1)}, 600: ${timings.at600.ms.toFixed(1)}, 1500: ${timings.at1500.ms.toFixed(1)}`);
});
