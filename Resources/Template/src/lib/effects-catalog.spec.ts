import { describe, it, expect } from "vitest";
import { existsSync, readFileSync } from "node:fs";
import { experimental_AstroContainer as AstroContainer } from "astro/container";
import { loadEffectsCatalog, legacyEntries } from "../../scripts/effects-catalog";
import { CALM_EFFECTS } from "../../scripts/calm-effects";

const catalog = loadEffectsCatalog();
const legacy = legacyEntries(catalog);

const packageSource = (component: string) =>
  readFileSync(`node_modules/@astroanimate/core/dist/components/${component}/${component}.astro`, "utf8");

/** Our file around a package component that would move without end (`scripts/calm-effects.ts`). */
const calmSource = (component: string) => {
  const path = `src/lib/effects/${component}.astro`;
  return existsSync(path) ? readFileSync(path, "utf8") : "";
};

const cssOf = (source: string) =>
  [...source.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)].map((match) => match[1]).join("\n");

describe("effects catalog (legacy)", () => {
  it("has at least one curated component", () => {
    expect(legacy.length).toBeGreaterThan(0);
  });

  it("never catalogs enhance=true (CSP: no inline scripts)", () => {
    for (const entry of legacy) {
      expect(entry.props["enhance"], entry.component).not.toBe(true);
      expect(entry.snippet).not.toContain("enhance={true}");
      expect(entry.snippet).not.toContain('enhance="true"');
    }
  });

  for (const entry of legacy) {
    describe(entry.component, () => {
      it("renders, is script-free, and guards reduced motion", async () => {
        const container = await AstroContainer.create();
        const mod = await import(
          /* @vite-ignore */ `@astroanimate/core/${entry.component}`
        );
        const html = await container.renderToString(mod.default, {
          props: entry.props,
          slots: { default: "Sample content" },
        });
        expect(html.length).toBeGreaterThan(0);
        // Astro preserves top-level template comments in the compiled output,
        // and several components' comments describe their conditional
        // <script> paths (e.g. "Script emitted ONLY when enhance=true") —
        // strip comments first so the check targets real <script> elements,
        // not comment prose that happens to mention the tag. Stripping loops
        // until stable so nested/overlapping "<!--" remnants can't survive a
        // single pass (CodeQL js/incomplete-multi-character-sanitization).
        let htmlWithoutComments = html;
        for (let previous = ""; previous !== htmlWithoutComments; ) {
          previous = htmlWithoutComments;
          htmlWithoutComments = htmlWithoutComments.replace(/<!--[\s\S]*?-->/g, "");
        }
        expect(htmlWithoutComments).not.toContain("<script");
        expect(packageSource(entry.component)).toContain("prefers-reduced-motion");
      });

      it("demo snapshot is fresh", async () => {
        const container = await AstroContainer.create();
        const mod = await import(
          /* @vite-ignore */ `@astroanimate/core/${entry.component}`
        );
        // Astro 7.3.5+ annotates dev-rendered markup with `data-astro-source-file` (the
        // absolute path of the component on *this* machine) and `data-astro-source-loc`.
        // Neither is portable across checkouts nor wanted in a shipped demo — strip them.
        const inner = (
          await container.renderToString(mod.default, {
            props: entry.props,
            slots: { default: `${entry.title} demo` },
          })
        ).replace(/\sdata-astro-source-(?:file|loc)="[^"]*"/g, "");
        // AstroContainer#renderToString only returns the component's own
        // markup (plus any define:vars inline styles) — it does not bundle
        // the component's scoped <style> block, since that extraction is
        // normally a Vite/build-time asset step the container API doesn't
        // run. Pull the component's real CSS straight from its source so
        // the demo actually animates offline, in a WKWebView, with no dev
        // server: every curated component's selectors are plain classes or
        // data-attributes (not Astro's :scope hash), so inlining the raw
        // rule set is safe for a page containing exactly one instance.
        const componentCss = cssOf(packageSource(entry.component)) + cssOf(calmSource(entry.component));
        // Some upstream component sources (e.g. ArticleCard) carry CRLF line
        // endings, which this pipeline would otherwise copy verbatim into the
        // page. Git's `eol=lf` normalization strips the CRs from the committed
        // snapshot blob, so a CI checkout could never match a fresh render —
        // normalize here so the snapshot is byte-stable on every platform.
        const page = [
          "<!doctype html>",
          `<html lang="en"><head><meta charset="utf-8"><title>${entry.title}</title>`,
          "<style>body{margin:0;display:grid;place-items:center;min-height:100vh;",
          "font-family:-apple-system,system-ui,sans-serif;background:Canvas;color:CanvasText;color-scheme:light dark}</style>",
          `<style>${componentCss}</style>`,
          "</head><body>",
          inner,
          "</body></html>",
          "",
        ].join("\n").replace(/\r\n/g, "\n");
        await expect(page).toMatchFileSnapshot(
          `../../integrations/effects-demos/${entry.component}.html`,
        );
      });
    });
  }

  it("no component moves without end, unless a visitor can stop it (#2753)", () => {
    // These move only under a pointer, or show a wait.
    const allowed = ["AnimatedButton", "Loader"];
    const endless = legacy
      .map((entry) => entry.component)
      .filter((component) => /\binfinite\b/.test(cssOf(packageSource(component))));
    expect(endless.filter((component) => !allowed.includes(component)).sort()).toEqual([...CALM_EFFECTS]);
  });

  it("no component runs a clock of its own, unless we turn it off (#2753)", async () => {
    const clocks = legacy.filter((entry) =>
      /setTimeout|setInterval|requestAnimationFrame/.test(packageSource(entry.component)),
    );
    // Both keep it behind `enhance`: our copy of TypewriterText refuses that, and CardStack goes
    // through its stack only when a visitor drags a card.
    expect(clocks.map((entry) => entry.component).sort()).toEqual(["CardStack", "TypewriterText"]);
    const container = await AstroContainer.create();
    const { default: Typewriter } = await import("@astroanimate/core/TypewriterText");
    const html = await container.renderToString(Typewriter, { props: { texts: ["Design."], enhance: true } });
    expect(html).toContain('data-enhance="false"');
    expect(html.replace(/<!--[\s\S]*?-->/g, "")).not.toContain("<script");
  });

  describe("our copies of package components (#2753)", () => {
    async function render(component: string, props: Record<string, unknown>): Promise<string> {
      const container = await AstroContainer.create();
      const mod = await import(/* @vite-ignore */ `@astroanimate/core/${component}`);
      return container.renderToString(mod.default, { props, slots: { default: "<b>Sample</b>" } });
    }

    it("a page that imports the package's marquee gets a pause button before the moving content", async () => {
      const html = await render("InfiniteMarquee", { speed: "12s", mainClassName: "mine" });
      expect(html).toMatch(/<input type="checkbox" class="calm-marquee-pause" aria-label="[^"]+"[^>]*>/);
      expect(html.indexOf("<input")).toBeLessThan(html.indexOf("marquee-container"));
      expect(html.match(/<input/g)).toHaveLength(1);
      // The props and the content still reach the package's component.
      expect(html).toContain("--speed: 12s");
      expect(html).toMatch(/class="[^"]*\bmine\b/);
      expect(html.match(/<b>Sample<\/b>/g)).toHaveLength(6);
      expect(html).not.toContain("calm-marquee--vertical");
      expect(await render("InfiniteMarquee", { direction: "up" })).toContain("calm-marquee--vertical");
    });

    it("the button stops the marquee with CSS alone", () => {
      expect(cssOf(calmSource("InfiniteMarquee"))).toMatch(
        /\.calm-marquee-pause:checked ~ \.marquee-container \.marquee-content \{\s*animation-play-state: paused;/,
      );
    });

    it("the package still has the elements that our rules name", async () => {
      expect(await render("InfiniteMarquee", {})).toMatch(/class="marquee-container [\s\S]*class="marquee-content"/);
      expect(await render("TypewriterText", { texts: ["Design."] })).toMatch(
        /class="typewriter-root"[^>]*data-typewriter[\s\S]*class="typewriter-cursor"/,
      );
      const dots = await render("GridDotsBackground", { animate: true });
      expect(dots).toMatch(/class="background-container"[^>]*data-animate="true"[\s\S]*class="pattern-wrapper"[^>]*>\s*<div class="pattern-layer"/);
      expect(dots).toContain("<b>Sample</b>");
    });

    it("the cursor and the dots stop in less than five seconds", () => {
      const blink = Number(cssOf(packageSource("TypewriterText")).match(/cursor-blink ([\d.]+)s/)?.[1]);
      const count = Number(cssOf(calmSource("TypewriterText")).match(/animation-iteration-count: (\d+)/)?.[1]);
      expect(blink * count).toBeLessThan(5);
      const dots = cssOf(calmSource("GridDotsBackground"));
      expect(dots).toContain("animation-iteration-count: 1;");
      expect(Number(dots.match(/animation-duration: ([\d.]+)s/)?.[1])).toBeLessThan(5);
    });
  });

  it("every curated component is documented", () => {
    const docs = readFileSync("integrations/docs/effects.md", "utf8");
    for (const entry of legacy) {
      expect(docs, entry.component).toContain(`## ${entry.component}`);
    }
  });
});

describe("effects catalog aliases (#2180)", () => {
  const JARGON = ["css", "javascript", "js", "keyframe", "svg", "webgl", "canvas"];

  for (const entry of catalog.components) {
    it(`${entry.component} has 3-8 owner-language aliases`, () => {
      const aliases = entry.aliases ?? [];
      expect(aliases.length).toBeGreaterThanOrEqual(3);
      expect(aliases.length).toBeLessThanOrEqual(8);
      const lowered = aliases.map((a) => a.trim().toLowerCase());
      for (const a of lowered) expect(a.length).toBeGreaterThan(0);
      expect(new Set(lowered).size).toBe(lowered.length);
      for (const a of lowered) {
        expect(a, "contains component name").not.toContain(entry.component.toLowerCase());
        const tokens = a.split(/[^a-z0-9]+/);
        for (const j of JARGON) expect(tokens, `jargon "${j}" in "${a}"`).not.toContain(j);
      }
    });
  }
});
