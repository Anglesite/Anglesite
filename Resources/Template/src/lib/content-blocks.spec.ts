import { describe, it, expect, vi, afterEach } from "vitest";
import { readFileSync } from "node:fs";
import { posix } from "node:path";
import { experimental_AstroContainer as AstroContainer } from "astro/container";
import { validateMarkupHtml } from "../../scripts/markup-validate";
import { validateHtml } from "../../scripts/a11y-validate";

// First-party content blocks (#2219): plain-HTML components the block editor inserts from
// blocks.manifest.json. These tests hold each one to the manifest entry that registers it, and
// render it through the same markup and accessibility validators the build runs on dist/.

interface ManifestModule {
  path: string;
  export: string;
  kind: string;
  name: string;
  propEditors: { prop: string; editor: string; options?: string[] }[];
  slots: string[];
}

const manifest = JSON.parse(readFileSync("blocks.manifest.json", "utf8")) as { modules: ManifestModule[] };

const BLOCKS = ["Callout", "Accordion", "Steps", "Tabs", "Tab", "Gallery", "GalleryImage", "MermaidDiagram", "AudioPlayer", "VideoPlayer", "Card", "CardGrid", "Badge", "FileTree"] as const;
/** Blocks that enhance themselves with a script; every other block ships no JavaScript. */
const SCRIPTED: ReadonlySet<Block> = new Set(["Tabs", "Gallery"]);
/** The module each scripted block's `<script>` runs (tested in content-blocks.dom.spec.ts). */
const ENHANCERS = {
  Tabs: { fn: "enhanceTabs", file: "tabs-enhance" },
  Gallery: { fn: "enhanceGalleries", file: "gallery-enhance" },
} as const;
/** The owner-facing manifest name, where it isn't the component name. */
const DISPLAY_NAMES: Partial<Record<Block, string>> = { GalleryImage: "Gallery Image", MermaidDiagram: "Diagram", AudioPlayer: "Audio Player", VideoPlayer: "Video Player", CardGrid: "Card Grid", FileTree: "File Tree" };
/** Blocks that take no child content. */
const SLOTLESS: ReadonlySet<Block> = new Set(["GalleryImage", "MermaidDiagram", "FileTree"]);
type Block = (typeof BLOCKS)[number];

const source = (block: Block) => readFileSync(`src/components/${block}.astro`, "utf8");

/** Every `<script…>` opening tag in a component's source, lower-cased, found by plain string
 *  search rather than an HTML regex (the source is the template's own file, not visitor input). */
function scriptOpeningTags(text: string): string[] {
  const lower = text.toLowerCase();
  const tags: string[] = [];
  for (let at = lower.indexOf("<script"); at !== -1; at = lower.indexOf("<script", at + 1)) {
    const end = lower.indexOf(">", at);
    tags.push(lower.slice(at, end === -1 ? undefined : end + 1));
  }
  return tags;
}

/** The body of a component's one `<script>` element. */
function scriptBody(text: string): string {
  const lower = text.toLowerCase();
  const open = lower.indexOf("<script>");
  const close = lower.indexOf("</script>", open);
  return open === -1 || close === -1 ? "" : text.slice(open + "<script>".length, close);
}

async function render(block: Block, props: Record<string, unknown>, body: string): Promise<string> {
  const container = await AstroContainer.create();
  const mod = await import(/* @vite-ignore */ `../components/${block}.astro`);
  return container.renderToString(mod.default, { props, slots: { default: body } });
}

/** The markup and accessibility findings for `html` placed in a minimal valid page. */
function findings(html: string): string[] {
  const page = `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Blocks</title></head><body><main><h1>Blocks</h1>${html}</main></body></html>`;
  return [...validateMarkupHtml(page, "block"), ...validateHtml(page).map((issue) => issue.message)];
}

describe("content blocks: manifest registration", () => {
  for (const block of BLOCKS) {
    describe(block, () => {
      const module = manifest.modules.find((m) => m.path === `src/components/${block}.astro`);

      it("has a blocks.manifest.json module named and exported as the component", () => {
        expect(module, `${block} missing from blocks.manifest.json`).toBeDefined();
        expect(module?.export).toBe(block);
        expect(module?.name).toBe(DISPLAY_NAMES[block] ?? block);
        expect(module?.kind).toBe("astro");
        if (SLOTLESS.has(block)) {
          expect(module?.slots).toEqual([]);
          expect(source(block)).not.toContain("<slot");
        } else {
          expect(module?.slots).toEqual(["default"]);
          // Either a plain <slot />, or the slot rendered once to a string and reused (the media
          // blocks test it for emptiness first). Never both: that would run its children twice.
          const plain = source(block).includes("<slot />");
          const rendered = source(block).includes('Astro.slots.render("default")');
          expect(plain !== rendered, `${block} renders its slot exactly one way`).toBe(true);
        }
      });

      it("only offers editors for props the component declares", () => {
        const props = source(block).match(/interface Props \{([\s\S]*?)\n\}/)?.[1] ?? "";
        for (const editor of module?.propEditors ?? []) {
          expect(props, `${block}.${editor.prop}`).toMatch(new RegExp(`\\b${editor.prop}\\??:`));
        }
      });

      if (SCRIPTED.has(block)) {
        it("ships its script as a file the CSP runs, never inline", () => {
          // An Astro-processed <script> is bundled into a file; `is:inline` would put the body in
          // the page, where `script-src 'self'` blocks it (#2228).
          const tags = scriptOpeningTags(source(block));
          // Bare `<script>` only: no is:inline, set:html or other attribute that changes how it ships.
          expect(tags.length).toBeGreaterThan(0);
          for (const tag of tags) expect(tag).toBe("<script>");
        });

        it("runs the module its behaviour is tested through", () => {
          // content-blocks.dom.spec.ts drives these modules in a DOM; the component must run the
          // same code, not a copy of it.
          const module = ENHANCERS[block as keyof typeof ENHANCERS];
          const script = scriptBody(source(block));
          expect(script).toContain(`import { ${module.fn} } from "../lib/${module.file}";`);
          expect(script).toContain(`${module.fn}(document);`);
        });
      } else {
        it("ships no JavaScript", () => {
          expect(scriptOpeningTags(source(block))).toEqual([]);
        });
      }
    });
  }

  it("Callout's variant editor offers exactly the variants the component knows", () => {
    const options = manifest.modules.find((m) => m.name === "Callout")?.propEditors.find((e) => e.prop === "variant")?.options;
    const union = source("Callout").match(/type CalloutVariant = ([^;]+);/)?.[1].match(/"([a-z]+)"/g)?.map((v) => v.slice(1, -1));
    expect(options).toEqual(union);
  });

  it("Badge's variant editor offers exactly the variants the component knows", () => {
    const options = manifest.modules.find((m) => m.name === "Badge")?.propEditors.find((e) => e.prop === "variant")?.options;
    const union = source("Badge").match(/type BadgeVariant = ([^;]+);/)?.[1].match(/"([a-z]+)"/g)?.map((v) => v.slice(1, -1));
    expect(options).toEqual(union);
  });
});

describe("every block can be added to a site made before it", () => {
  // When a site opens, the app adds each template block its manifest lacks by copying only the
  // block's own file (BlockManifestSync). Everything else a block needs must reach the site some
  // other way: `src/lib/` and `scripts/` are app-owned and kept current on every open
  // (TemplateScriptsManifest), and the template's packages are added to the site's package.json
  // (DependencySyncChecker). A block that imports anything else — another component, say — would
  // arrive without it, and the site's `astro check` would fail even with no page using the block.
  const pkg = JSON.parse(readFileSync("package.json", "utf8")) as { dependencies?: Record<string, string>; devDependencies?: Record<string, string> };
  const packages = new Set([...Object.keys(pkg.dependencies ?? {}), ...Object.keys(pkg.devDependencies ?? {})]);
  const APP_OWNED = ["src/lib/", "scripts/"];

  /** Every module specifier a file imports, statically or for side effects. */
  function specifiers(text: string): string[] {
    return [...text.matchAll(/\bimport\s+(?:[^"'`;]*?\sfrom\s+)?["']([^"']+)["']/g)].map((m) => m[1]);
  }

  /** The package a bare specifier names: "@scope/name" or "name", without a subpath. */
  function packageName(specifier: string): string {
    const parts = specifier.split("/");
    return specifier.startsWith("@") ? parts.slice(0, 2).join("/") : parts[0];
  }

  for (const module of manifest.modules) {
    it(`${module.export} imports only app-owned files and template packages`, () => {
      const text = readFileSync(module.path, "utf8");
      const imports = specifiers(text);
      for (const specifier of imports) {
        if (specifier.startsWith(".")) {
          const target = posix.normalize(posix.join(posix.dirname(module.path), specifier));
          expect(APP_OWNED.some((dir) => target.startsWith(dir)), `${module.path} imports ${target}`).toBe(true);
        } else if (!specifier.startsWith("astro:") && !specifier.startsWith("node:")) {
          expect(packages.has(packageName(specifier)), `${module.path} imports the package ${specifier}`).toBe(true);
        }
      }
    });
  }

  it("finds the imports it checks", () => {
    // Guards the parser above: these blocks are known to import app-owned helpers.
    expect(specifiers(readFileSync("src/components/Tabs.astro", "utf8"))).toContain("../lib/tabs-enhance");
    expect(specifiers(readFileSync("src/components/AudioPlayer.astro", "utf8"))).toContain("../lib/site-path");
    expect(specifiers('import X from "./X.astro";\nimport "./side.css";\nimport { a, b } from "pkg/sub";')).toEqual(["./X.astro", "./side.css", "pkg/sub"]);
  });
});

describe("every block follows the theme's colours, light and dark", () => {
  // A block takes its colours from the theme's `--color-*` tokens, so a theme's dark palette
  // reaches it with no dark-mode CSS of its own (#2348). Two limits shape what a block may do:
  //
  // - Only `--color-background`, `--color-surface`, `--color-text` and `--color-text-muted` change
  //   in dark mode in every theme. The theme packs keep `--color-primary` and `--color-accent` at
  //   their light values in dark mode (ThemeApplier rewrites those declarations file-wide) and switch
  //   a pack-private link colour instead, so on a dark page they can drop to 1.05:1 (Starfolio). A
  //   block never uses them for something a visitor must see: text (checked by `validateContrast`)
  //   or a focus ring (checked below). Decoration (a border, a circle, a bar) uses their decoration
  //   shades, `--color-primary-ui` / `--color-accent-ui` (#2432), which every global.css sets with
  //   their lightness clamped per scheme, so they stay 3:1 on the page (checked, palette by palette,
  //   in scripts/check-pack.test.ts). The one form a block writes is `var(--color-primary-ui,
  //   var(--color-primary))`: the fallback serves a site whose global.css predates the tokens.
  // - A colour written into a block stays the same in dark mode. The one allowed form is the
  //   fallback of an optional token (`--color-success`, `--color-danger`), which the template's
  //   global.css sets and a pack may not; the block must then give a dark fallback too, for both the
  //   system's dark scheme and an explicit `data-theme="dark"`, as Callout and Badge do.
  //
  // The scan reads a block's `<style>` only. A colour in a `style="…"` attribute, an SVG attribute
  // or a script (`gallery-enhance.ts`, `mermaid-svg.ts`) is outside it; no block has one today, and
  // `mermaid-svg.test.ts` checks the diagram's colours on its own.
  //
  // Why block styles are not in a low-priority `@layer` (#2348): every site's own global.css (the
  // template's and each pack's) has an unlayered reset, `*, *::before, *::after { margin: 0;
  // padding: 0 }`. Unlayered styles beat layered ones, whatever their specificity, so a layered
  // block would lose all its margins and padding. Global.css is the site's own file, which the app
  // does not update, and a new block reaches a site made before it (see above), so layering the
  // blocks would break every existing site that receives one. The cost of staying unlayered: Astro
  // scopes a block's `.card` to `.card[data-astro-cid-…]`, (0,2,0), so a site's own rule must be at
  // least that specific (`.site .card`, say) to change a block. "The site's CSS always wins" is
  // not a goal these blocks meet.

  /** Optional theme tokens: a block may give these a written fallback. */
  const OPTIONAL = new Set(["--color-success", "--color-danger"]);
  /** Tokens that do not change in a theme pack's dark mode. */
  const PINNED = ["--color-primary", "--color-accent"];
  /** Each pinned token's decoration shade, written with the pinned token as its fallback. */
  const DECORATION: Record<string, string> = { "--color-primary-ui": "var(--color-primary)", "--color-accent-ui": "var(--color-accent)" };
  /** Whole values a block may write, each with the reason. */
  const ALLOWED: Partial<Record<Block, string[]>> = {
    // The dimmed page behind the enlarged picture: dark in both modes, as a backdrop should be.
    Gallery: ["rgb(0 0 0 / 0.75)"],
  };
  /** Properties that can hold a colour; custom properties can hold anything. */
  const COLOURED = /color|background|border|outline|shadow|fill|stroke|^--/;
  /** Words a coloured value may hold besides tokens: styles, sizes and colour-free keywords. */
  const KEYWORDS = new Set(["none", "solid", "dashed", "dotted", "double", "inset", "transparent", "currentcolor", "inherit", "initial", "unset", "revert", "auto", "calc", "min", "max", "clamp", "color-mix", "in", "srgb", "oklab", "oklch", "*", "/", "+", "-"]);
  const NUMBER = /^[-+]?(?:\d*\.)?\d+(?:[a-z]+|%)?$/i;

  interface Declaration { context: string[]; property: string; value: string }

  /** Every declaration in a component's `<style>` elements, with the selectors and at-rules round it. */
  function declarations(text: string): Declaration[] {
    const css = [...text.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/gi)].map((m) => m[1]).join("\n").replace(/\/\*[\s\S]*?\*\//g, "");
    const found: Declaration[] = [];
    const context: string[] = [];
    let buffer = "";
    const flush = () => {
      const at = buffer.indexOf(":");
      if (context.length > 0 && at > 0) found.push({ context: [...context], property: buffer.slice(0, at).trim().toLowerCase(), value: buffer.slice(at + 1).trim() });
      buffer = "";
    };
    for (const char of css) {
      if (char === "{") { context.push(buffer.trim()); buffer = ""; }
      else if (char === "}") { flush(); context.pop(); }
      else if (char === ";") flush();
      else buffer += char;
    }
    return found;
  }

  /** `var(name, fallback)` groups in a value, found with their own parentheses balanced. */
  function vars(value: string): { name: string; fallback?: string; start: number; end: number }[] {
    const groups = [];
    for (let at = value.indexOf("var("); at !== -1; at = value.indexOf("var(", at + 1)) {
      let depth = 0;
      let end = at + 3;
      for (; end < value.length; end++) {
        if (value[end] === "(") depth++;
        else if (value[end] === ")" && --depth === 0) break;
      }
      const inner = value.slice(at + 4, end);
      const comma = inner.indexOf(",");
      groups.push({ name: (comma === -1 ? inner : inner.slice(0, comma)).trim(), fallback: comma === -1 ? undefined : inner.slice(comma + 1).trim(), start: at, end: end + 1 });
      at = end;
    }
    return groups;
  }

  /** What is wrong with one coloured value: written colours outside an optional token's fallback. */
  function problems(value: string): string[] {
    const found: string[] = [];
    let rest = "";
    let from = 0;
    for (const group of vars(value)) {
      rest += value.slice(from, group.start) + " ";
      from = group.end;
      if (group.fallback === undefined) continue;
      if (group.name.startsWith("--color-")) {
        if (DECORATION[group.name] === group.fallback) continue;
        if (!OPTIONAL.has(group.name)) found.push(`a written fallback for ${group.name}, which every theme sets`);
      } else {
        found.push(...problems(group.fallback));
      }
    }
    rest += value.slice(from);
    for (const word of rest.toLowerCase().split(/[\s,()]+/).filter(Boolean)) {
      if (!KEYWORDS.has(word) && !NUMBER.test(word)) found.push(word);
    }
    return found;
  }

  /** The problems in a component's coloured declarations, besides the values allowed for it. */
  function colourProblems(text: string, allowed: string[] = []): string[] {
    return declarations(text)
      .filter((d) => COLOURED.test(d.property) && !allowed.includes(d.value))
      .flatMap((d) => problems(d.value).map((problem) => `${d.property}: ${d.value} (${problem})`));
  }

  /** The optional tokens a component gives a fallback, and whether it does so for each dark rule. */
  function darkFallbacks(text: string): Map<string, { system: boolean; chosen: boolean }> {
    const tokens = new Map<string, { system: boolean; chosen: boolean }>();
    for (const d of declarations(text)) {
      for (const group of vars(d.value)) {
        if (!OPTIONAL.has(group.name) || group.fallback === undefined) continue;
        const entry = tokens.get(group.name) ?? { system: false, chosen: false };
        if (d.context.some((c) => /prefers-color-scheme:\s*dark/.test(c))) entry.system = true;
        else if (d.context.some((c) => c.includes('[data-theme="dark"]'))) entry.chosen = true;
        tokens.set(group.name, entry);
      }
    }
    return tokens;
  }

  for (const block of BLOCKS) {
    it(`${block} writes no colour of its own`, () => {
      expect(colourProblems(source(block), ALLOWED[block]), `${block} writes a colour that would not change in dark mode`).toEqual([]);
    });

    it(`${block} gives every optional token a dark fallback`, () => {
      for (const [token, dark] of darkFallbacks(source(block))) {
        expect(dark, `${block}'s fallback for ${token} needs a dark value for the system's dark scheme and for data-theme="dark"`).toEqual({ system: true, chosen: true });
      }
    });

    it(`${block} draws decoration in the decoration shades, not a colour a theme keeps light in dark mode`, () => {
      const shades = Object.entries(DECORATION).map(([token, fallback]) => `var(${token}, ${fallback})`);
      const bare = declarations(source(block)).filter((d) => {
        const rest = shades.reduce((value, shade) => value.split(shade).join(""), d.value);
        return COLOURED.test(d.property) && PINNED.some((token) => rest.includes(token));
      });
      expect(bare, `${block} draws with a colour that fades on a theme pack's dark page; use its -ui shade`).toEqual([]);
    });

    it(`${block} draws no focus ring in a colour a theme keeps light in dark mode`, () => {
      const rings = declarations(source(block)).filter((d) => d.property.startsWith("outline") && PINNED.some((token) => d.value.includes(token)));
      expect(rings, `${block}'s focus ring would vanish on a theme pack's dark page`).toEqual([]);
    });
  }

  it("finds the colours and dark fallbacks it checks", () => {
    // Guards the scanner above: selectors, comments and `white-space` are not colours, but any
    // written colour in a value is, named or not.
    const sample = `<style>
      /* #2348: white */
      .red, #fade { color: crimson; background: var(--color-surface); white-space: nowrap; }
      .a { border: 1px solid #fff; box-shadow: inset 0 3px 0 var(--color-primary); }
      .b { color: var(--color-text, #333); --x: var(--color-success, rgb(0 128 0)); outline-color: whitesmoke; }
      .c { border-inline-start: 2px solid color-mix(in srgb, var(--color-primary) 40%, transparent); }
      .d { border-color: var(--color-accent-ui, var(--color-accent)); outline-color: var(--color-primary-ui, #00f); }
    </style>`;
    expect(colourProblems(sample)).toEqual([
      "color: crimson (crimson)",
      "border: 1px solid #fff (#fff)",
      "color: var(--color-text, #333) (a written fallback for --color-text, which every theme sets)",
      "outline-color: whitesmoke (whitesmoke)",
      "outline-color: var(--color-primary-ui, #00f) (a written fallback for --color-primary-ui, which every theme sets)",
    ]);
    expect(colourProblems(source("Gallery"))).not.toEqual([]);
    expect(colourProblems(source("Gallery"), ALLOWED.Gallery)).toEqual([]);
    expect(darkFallbacks(source("Callout"))).toEqual(new Map([["--color-success", { system: true, chosen: true }], ["--color-danger", { system: true, chosen: true }]]));
    const lightOnly = source("Badge").replace(/@media \(prefers-color-scheme: dark\)/, "@media print");
    expect(darkFallbacks(lightOnly).get("--color-success")).toEqual({ system: false, chosen: true });
  });
});

describe("Callout", () => {
  it("is a note labelled with its variant, holding the slotted text", async () => {
    for (const [variant, label] of [["note", "Note"], ["tip", "Tip"], ["warning", "Warning"], ["danger", "Danger"]]) {
      const html = await render("Callout", { variant }, "<p>Check the oven.</p>");
      expect(html).toContain('role="note"');
      expect(html).toContain(`callout--${variant}`);
      expect(html).toMatch(new RegExp(`class="callout-title"[^>]*>${label}</p>`));
      expect(html).toContain("<p>Check the oven.</p>");
      expect(findings(html), variant).toEqual([]);
    }
  });

  it("uses a given title, and treats an unknown variant as a note", async () => {
    const titled = await render("Callout", { variant: "tip", title: "Before you start" }, "x");
    expect(titled).toMatch(/class="callout-title"[^>]*>Before you start<\/p>/);
    // "constructor" is inherited by every object, so an `in` check would let it through.
    for (const variant of ["warn", "constructor", "toString", "__proto__"]) {
      const unknown = await render("Callout", { variant }, "x");
      expect(unknown, variant).toContain("callout--note");
      expect(unknown, variant).toMatch(/class="callout-title"[^>]*>Note<\/p>/);
    }
  });
});

describe("Accordion", () => {
  it("is a native <details> with its summary, closed and ungrouped by default", async () => {
    const html = await render("Accordion", { summary: "Do you deliver?" }, "<p>Within 5 miles.</p>");
    expect(html).toMatch(/<details class="accordion[^"]*"[^>]*>\s*<summary[^>]*>Do you deliver\?<\/summary>/);
    expect(html).not.toMatch(/<details[^>]*\sopen/);
    expect(html).not.toMatch(/<details[^>]*\sname=/);
    expect(html).toContain("<p>Within 5 miles.</p>");
    expect(findings(html)).toEqual([]);
  });

  it("has an accessible name before its summary is typed", async () => {
    for (const props of [{}, { summary: "" }, { summary: "   " }]) {
      const html = await render("Accordion", props, "<p>x</p>");
      expect(html, JSON.stringify(props)).toMatch(/<summary[^>]*>Details<\/summary>/);
      expect(findings(html)).toEqual([]);
    }
  });

  it("starts open, and joins a group through the name attribute", async () => {
    const html = await render("Accordion", { summary: "Hours", open: true, group: "faq" }, "9–5");
    expect(html).toMatch(/<details[^>]*\sopen/);
    expect(html).toMatch(/<details[^>]*\sname="faq"/);
    expect(findings(html)).toEqual([]);
  });
});

describe("Steps", () => {
  const items = "<li><p>Preheat the oven.</p></li><li><p>Mix the batter.</p></li>";

  it("is an ordered list that keeps its list role, holding the slotted steps", async () => {
    const html = await render("Steps", {}, items);
    expect(html).toMatch(/<ol class="steps[^"]*"[^>]*role="list"/);
    expect(html).not.toMatch(/<ol[^>]*\sstart=/);
    expect(html).toContain(items);
    expect(findings(html)).toEqual([]);
  });

  it("continues from a later number only when start is a whole number above 1", async () => {
    expect(await render("Steps", { start: 4 }, items)).toMatch(/<ol[^>]*\sstart="4"/);
    for (const start of [1, 0, -2, 2.5]) {
      expect(await render("Steps", { start }, items), String(start)).not.toMatch(/<ol[^>]*\sstart=/);
    }
  });
});

describe("Tab", () => {
  it("is a section labelled by its tab name, readable on its own", async () => {
    const html = await render("Tab", { label: "Large" }, "<p>Serves 6.</p>");
    expect(html).toMatch(/<section class="tab-panel[^"]*"[^>]*aria-label="Large"[^>]*data-tab-label="Large"/);
    expect(html).toMatch(/class="tab-panel-label"[^>]*>Large<\/p>/);
    expect(html).toContain("<p>Serves 6.</p>");
    expect(findings(html)).toEqual([]);
  });

  it("has a label before one is typed, and leaves numbering it to Tabs", async () => {
    for (const props of [{}, { label: "" }, { label: "  " }]) {
      const html = await render("Tab", props, "x");
      expect(html, JSON.stringify(props)).toMatch(/aria-label="Tab"/);
      expect(html, JSON.stringify(props)).toMatch(/class="tab-panel-label"[^>]*>Tab<\/p>/);
      // No data-tab-label, so the Tabs script numbers it ("Tab 2") instead of repeating "Tab".
      expect(html, JSON.stringify(props)).not.toContain("data-tab-label");
    }
  });
});

describe("Tabs", () => {
  it("shows every panel without JavaScript, under its own label", async () => {
    const container = await AstroContainer.create();
    const tab = (await import("../components/Tab.astro")).default;
    const tabs = (await import("../components/Tabs.astro")).default;
    const panels = await Promise.all(
      ["Small", "Large"].map((label) => container.renderToString(tab, { props: { label }, slots: { default: `<p>${label} body</p>` } })),
    );
    const html = await container.renderToString(tabs, { props: { label: "Sizes" }, slots: { default: panels.join("") } });
    expect(html).toMatch(/<div class="tabs[^"]*"[^>]*data-tabs[^>]*data-tabs-label="Sizes"/);
    for (const label of ["Small", "Large"]) {
      expect(html).toContain(`>${label}</p>`);
      expect(html).toContain(`<p>${label} body</p>`);
    }
    // Nothing is hidden or turned into tabs until the script runs in a browser.
    expect(html).not.toMatch(/\shidden[\s>=]|role="tab/);
    expect(findings(html)).toEqual([]);
  });

  it("leaves the label off when none is given", async () => {
    expect(await render("Tabs", { label: "  " }, "")).not.toContain("data-tabs-label");
  });
});

describe("GalleryImage", () => {
  it("is a figure whose thumbnail links to the full picture, lazy-loaded", async () => {
    const html = await render("GalleryImage", { src: "/images/kitchen.jpg", alt: "The new kitchen", caption: "After", width: 1200, height: 900 }, "");
    expect(html).toMatch(/<figure class="gallery-item[^"]*"/);
    expect(html).toMatch(/<a class="gallery-link[^"]*"[^>]*href="\/images\/kitchen\.jpg"/);
    for (const attr of ['src="/images/kitchen.jpg"', 'alt="The new kitchen"', 'width="1200"', 'height="900"', 'loading="lazy"', 'decoding="async"']) {
      expect(html, attr).toContain(attr);
    }
    expect(html).toMatch(/<figcaption class="gallery-caption[^"]*"[^>]*>After<\/figcaption>/);
    expect(findings(html)).toEqual([]);
  });

  it("leaves alt off entirely when it isn't written, so the accessibility checks flag it", async () => {
    for (const alt of [undefined, "", "  "]) {
      const html = await render("GalleryImage", { src: "/images/a.jpg", alt }, "");
      expect(html, JSON.stringify(alt)).not.toMatch(/\salt=/);
      expect(findings(html).join(" "), JSON.stringify(alt)).toMatch(/alt/i);
    }
  });

  it("renders nothing for a source that isn't this site or http(s)", async () => {
    for (const src of [
      "javascript:alert(1)", "JavaScript:alert(1)", "//evil.example/a.jpg", "data:image/png;base64,AAAA", "", undefined,
      // The URL parser reads "\\" as "/" and drops tabs and newlines: each of these is another site.
      "/\\evil.example/a.jpg", "\\\\evil.example/a.jpg", "/\t/evil.example/a.jpg", "/\n/evil.example/a.jpg",
    ]) {
      expect((await render("GalleryImage", { src, alt: "x" }, "")).trim(), String(src)).toBe("");
    }
    expect(await render("GalleryImage", { src: "https://cdn.example/a.jpg", alt: "x" }, "")).toContain('href="https://cdn.example/a.jpg"');
  });

  it("drops sizes that aren't whole positive numbers, and an empty caption", async () => {
    const html = await render("GalleryImage", { src: "/a.jpg", alt: "x", width: 0, height: 2.5, caption: " " }, "");
    expect(html).not.toMatch(/\s(width|height)=/);
    expect(html).not.toContain("<figcaption");
  });
});

describe("Gallery", () => {
  it("is a grid holding its pictures, named only when given a label", async () => {
    const container = await AstroContainer.create();
    const image = (await import("../components/GalleryImage.astro")).default;
    const gallery = (await import("../components/Gallery.astro")).default;
    const items = await Promise.all(
      ["a", "b"].map((n) => container.renderToString(image, { props: { src: `/images/${n}.jpg`, alt: `Picture ${n}` } })),
    );
    const named = await container.renderToString(gallery, { props: { label: "Kitchen remodel" }, slots: { default: items.join("") } });
    expect(named).toMatch(/<div class="gallery[^"]*"[^>]*data-gallery[^>]*role="group"[^>]*aria-label="Kitchen remodel"/);
    expect(named.match(/class="gallery-item/g)?.length).toBe(2);
    expect(findings(named)).toEqual([]);
    const unnamed = await container.renderToString(gallery, { props: {}, slots: { default: items.join("") } });
    expect(unnamed).not.toMatch(/role="group"|aria-label=/);
  });
});

describe("MermaidDiagram", () => {
  const FLOW = "graph TD\n  A[Order placed] --> B{In stock?}\n  B -->|Yes| C[Ship]";

  it("draws the diagram inline as a named image, with its caption", async () => {
    const html = await render("MermaidDiagram", { code: FLOW, description: "How an order ships", caption: "Fulfilment" }, "");
    expect(html).toMatch(/<figure class="mermaid-diagram[^"]*"/);
    expect(html).toMatch(/<div class="mermaid-diagram-image[^"]*"[^>]*role="img"[^>]*aria-label="How an order ships"/);
    expect(html).toMatch(/<svg id="mermaid-diagram-1"/);
    expect(html).toMatch(/<figcaption class="mermaid-diagram-caption[^"]*"[^>]*>Fulfilment<\/figcaption>/);
    expect(html).not.toMatch(/googleapis|@import/);
    expect(findings(html)).toEqual([]);
  });

  it("leaves the image unnamed without a description, so the accessibility checks flag it", async () => {
    for (const description of [undefined, "", "  "]) {
      const html = await render("MermaidDiagram", { code: FLOW, description }, "");
      expect(html, JSON.stringify(description)).not.toContain("aria-label");
    }
  });

  it("shows the source as code for a type it can't draw, or a mistake", async () => {
    for (const code of ['pie title Pets\n  "Dogs" : 386', "graph TD\n  A -->", ""]) {
      const html = await render("MermaidDiagram", { code, description: "x" }, "");
      if (code === "graph TD\n  A -->" && html.includes("<svg")) continue; // the renderer tolerates a dangling edge
      expect(html, JSON.stringify(code)).toMatch(/<pre class="mermaid-diagram-source[^"]*"[^>]*data-mermaid-error/);
      // The parser's message stays in the build log, not the published page.
      expect(html, JSON.stringify(code)).not.toMatch(/data-mermaid-error="|Invalid mermaid header/);
      expect(html, JSON.stringify(code)).not.toContain("<svg");
      expect(findings(html)).toEqual([]);
    }
  });
});

describe("MermaidDiagram", () => {
  const FLOW = "graph TD\n  A[Order placed] --> B{In stock?}\n  B -->|Yes| C[Ship]";

  it("draws the diagram inline as a named image, with its caption", async () => {
    const html = await render("MermaidDiagram", { code: FLOW, description: "How an order ships", caption: "Fulfilment" }, "");
    expect(html).toMatch(/<figure class="mermaid-diagram[^"]*"/);
    expect(html).toMatch(/<div class="mermaid-diagram-image[^"]*"[^>]*role="img"[^>]*aria-label="How an order ships"/);
    expect(html).toMatch(/<svg id="mermaid-diagram-1"/);
    expect(html).toMatch(/<figcaption class="mermaid-diagram-caption[^"]*"[^>]*>Fulfilment<\/figcaption>/);
    expect(html).not.toMatch(/googleapis|@import/);
    expect(findings(html)).toEqual([]);
  });

  it("leaves the image unnamed without a description, so the accessibility checks flag it", async () => {
    for (const description of [undefined, "", "  "]) {
      const html = await render("MermaidDiagram", { code: FLOW, description }, "");
      expect(html, JSON.stringify(description)).not.toContain("aria-label");
    }
  });

  it("shows the source as code for a type it can't draw, or a mistake", async () => {
    for (const code of ['pie title Pets\n  "Dogs" : 386', "graph TD\n  A -->", ""]) {
      const html = await render("MermaidDiagram", { code, description: "x" }, "");
      if (code === "graph TD\n  A -->" && html.includes("<svg")) continue; // the renderer tolerates a dangling edge
      expect(html, JSON.stringify(code)).toMatch(/<pre class="mermaid-diagram-source[^"]*"[^>]*data-mermaid-error/);
      // The parser's message stays in the build log, not the published page.
      expect(html, JSON.stringify(code)).not.toMatch(/data-mermaid-error="|Invalid mermaid header/);
      expect(html, JSON.stringify(code)).not.toContain("<svg");
      expect(findings(html)).toEqual([]);
    }
  });
});

/** Renders with `import.meta.env.DEV` set as on the published site (false) or in the edit preview
 *  (true, which is also vitest's default). */
function publishedSite(): void {
  vi.stubEnv("DEV", false);
}

describe("AudioPlayer", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("is a figure holding the browser's own player, named by its title", async () => {
    const html = await render("AudioPlayer", { src: "/audio/episode-1.mp3", title: "Episode 1: Opening day" }, "");
    expect(html).toMatch(/<figure class="audio-player[^"]*"/);
    expect(html).toMatch(/<figcaption class="audio-player-title[^"]*"[^>]*>Episode 1: Opening day<\/figcaption>/);
    expect(html).toMatch(/<audio class="audio-player-audio u-audio[^"]*"[^>]*src="\/audio\/episode-1\.mp3"[^>]*controls[^>]*preload="metadata"/);
    // No autoplay: a page never starts making sound by itself.
    expect(html).not.toMatch(/autoplay/i);
    expect(html).not.toContain("<details");
    expect(html).not.toMatch(/\sdownload[\s>=]/);
    expect(findings(html)).toEqual([]);
  });

  it("shows the transcript in a closed disclosure", async () => {
    const html = await render("AudioPlayer", { src: "/audio/a.mp3", title: "Interview" }, "<p>Welcome to the show.</p>");
    expect(html).toMatch(/<details class="audio-player-transcript[^"]*"[^>]*>\s*<summary[^>]*>Transcript<\/summary>/);
    expect(html).not.toMatch(/<details[^>]*\sopen/);
    expect(html).toContain("<p>Welcome to the show.</p>");
    expect(findings(html)).toEqual([]);
  });

  it("leaves out the title and transcript when they aren't written", async () => {
    for (const title of [undefined, "", "  "]) {
      const html = await render("AudioPlayer", { src: "/audio/a.mp3", title }, "  ");
      expect(html, JSON.stringify(title)).not.toContain("<figcaption");
      expect(html, JSON.stringify(title)).not.toContain("<details");
      expect(findings(html)).toEqual([]);
    }
  });

  it("adds a download link only when asked, named by the title", async () => {
    const html = await render("AudioPlayer", { src: "/audio/a.mp3", title: "Interview", download: true }, "");
    expect(html).toMatch(/<a href="\/audio\/a\.mp3" download[^>]*>Download<span class="visually-hidden[^"]*"[^>]*> Interview<\/span><\/a>/);
    expect(findings(html)).toEqual([]);
    const untitled = await render("AudioPlayer", { src: "/audio/a.mp3", download: true }, "");
    expect(untitled).toMatch(/download[^>]*>Download<\/a>/);
  });

  it("renders the transcript once", async () => {
    const html = await render("AudioPlayer", { src: "/audio/a.mp3" }, "<p>Only once.</p>");
    expect(html.split("Only once.").length - 1).toBe(1);
  });

  it("on the published site, renders nothing for a file that isn't on this site", async () => {
    publishedSite();
    for (const src of [
      // Another site: the CSP (default-src 'self') would block it with no visible error.
      "https://cdn.example/a.mp3", "http://cdn.example/a.mp3", "//evil.example/a.mp3",
      "javascript:alert(1)", "data:audio/mpeg;base64,AAAA", "audio/a.mp3", "", undefined,
      // The URL parser reads "\\" as "/" and drops tabs and newlines: each of these is another site.
      "/\\evil.example/a.mp3", "/\t/evil.example/a.mp3", "/\n/evil.example/a.mp3",
    ]) {
      expect((await render("AudioPlayer", { src, title: "x" }, "")).trim(), String(src)).toBe("");
    }
  });

  it("in the edit preview, says what to change in place of the player", async () => {
    for (const src of ["https://cdn.example/a.mp3", "", undefined]) {
      const html = await render("AudioPlayer", { src, title: "x" }, "<p>Transcript</p>");
      expect(html, String(src)).toMatch(/<p class="media-notice[^"]*"[^>]*>This audio player shows once its file is a sound file on this site, such as \/audio\/episode-1\.mp3\.<\/p>/);
      // Still no player, link or transcript pointing at the refused address.
      expect(html, String(src)).not.toMatch(/<audio|<a |<details|cdn\.example/);
      expect(findings(html)).toEqual([]);
    }
    expect(await render("AudioPlayer", { src: "/audio/a.mp3" }, "")).not.toContain("media-notice");
  });
});

describe("VideoPlayer", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("is a figure holding the browser's own player, which never plays by itself", async () => {
    const html = await render("VideoPlayer", { src: "/video/tour.mp4", title: "A tour of the shop", poster: "/images/tour.jpg", width: 1280, height: 720 }, "");
    expect(html).toMatch(/<figure class="video-player[^"]*"/);
    expect(html).toMatch(/<figcaption class="video-player-title[^"]*"[^>]*>A tour of the shop<\/figcaption>/);
    expect(html).toMatch(/<video class="video-player-video u-video[^"]*"/);
    for (const attr of ['src="/video/tour.mp4"', 'poster="/images/tour.jpg"', 'width="1280"', 'height="720"', "controls", "playsinline", 'preload="metadata"']) {
      expect(html, attr).toContain(attr);
    }
    // Nothing moves or makes sound until the visitor presses play.
    expect(html).not.toMatch(/autoplay|\sloop|\smuted/i);
    expect(html).not.toContain("<track");
    expect(html).not.toContain("<details");
    expect(findings(html)).toEqual([]);
  });

  it("adds captions in the site's language, or the one given", async () => {
    const site = await render("VideoPlayer", { src: "/video/tour.mp4", captions: "/video/tour.vtt" }, "");
    expect(site).toMatch(/<track kind="captions" src="\/video\/tour\.vtt" srclang="en" label="Captions" default/);
    expect(findings(site)).toEqual([]);
    const spanish = await render("VideoPlayer", { src: "/video/tour.mp4", captions: "/video/tour.es.vtt", captionsLanguage: " es-MX " }, "");
    expect(spanish).toMatch(/<track[^>]*srclang="es-MX"/);
    const blank = await render("VideoPlayer", { src: "/video/tour.mp4", captions: "/video/tour.vtt", captionsLanguage: "  " }, "");
    expect(blank).toMatch(/<track[^>]*srclang="en"/);
  });

  it("shows the transcript in a closed disclosure, and leaves out what isn't written", async () => {
    const html = await render("VideoPlayer", { src: "/video/tour.mp4", title: "Tour" }, "<p>We open at nine.</p>");
    expect(html).toMatch(/<details class="video-player-transcript[^"]*"[^>]*>\s*<summary[^>]*>Transcript<\/summary>/);
    expect(html).not.toMatch(/<details[^>]*\sopen/);
    expect(html).toContain("<p>We open at nine.</p>");
    expect(findings(html)).toEqual([]);
    for (const title of [undefined, "", "  "]) {
      const bare = await render("VideoPlayer", { src: "/video/tour.mp4", title }, "  ");
      expect(bare, JSON.stringify(title)).not.toContain("<figcaption");
      expect(bare, JSON.stringify(title)).not.toContain("<details");
    }
  });

  it("drops sizes that aren't whole positive numbers", async () => {
    const html = await render("VideoPlayer", { src: "/video/tour.mp4", width: 0, height: 2.5 }, "");
    expect(html).not.toMatch(/\s(width|height)=/);
  });

  it("renders the transcript once", async () => {
    const html = await render("VideoPlayer", { src: "/video/a.mp4" }, "<p>Only once.</p>");
    expect(html.split("Only once.").length - 1).toBe(1);
  });

  it("on the published site, renders nothing for a video that isn't on this site, and drops a poster or captions that aren't", async () => {
    publishedSite();
    for (const src of [
      // Another site: the CSP (default-src 'self') would block it with no visible error.
      "https://cdn.example/a.mp4", "//evil.example/a.mp4", "javascript:alert(1)", "data:video/mp4;base64,AAAA",
      "video/a.mp4", "", undefined, "/\\evil.example/a.mp4", "/\t/evil.example/a.mp4",
    ]) {
      expect((await render("VideoPlayer", { src, title: "x" }, "")).trim(), String(src)).toBe("");
    }
    const html = await render("VideoPlayer", { src: "/video/a.mp4", poster: "https://cdn.example/a.jpg", captions: "//evil.example/a.vtt" }, "");
    expect(html).toContain('src="/video/a.mp4"');
    expect(html).not.toMatch(/poster=|<track|media-notice/);
  });

  it("in the edit preview, says what it left out and why", async () => {
    const missing = await render("VideoPlayer", { src: "https://cdn.example/a.mp4" }, "");
    expect(missing).toMatch(/<p class="media-notice[^"]*"[^>]*>This video player shows once its file is a video on this site, such as \/video\/tour\.mp4\.<\/p>/);
    expect(missing).not.toMatch(/<video|cdn\.example/);
    expect(findings(missing)).toEqual([]);

    const dropped = await render("VideoPlayer", { src: "/video/a.mp4", poster: "https://cdn.example/a.jpg", captions: "//evil.example/a.vtt" }, "");
    expect(dropped).toContain("The poster picture is left out");
    expect(dropped).toContain("The captions are left out");
    expect(dropped).toMatch(/<video/);
    expect(dropped).not.toMatch(/cdn\.example|evil\.example/);
    expect(findings(dropped)).toEqual([]);

    // Nothing to say when every file is on the site, or a poster or captions aren't given.
    for (const extra of [{}, { poster: "", captions: "  " }, { poster: "/images/a.jpg", captions: "/video/a.vtt" }]) {
      expect(await render("VideoPlayer", { src: "/video/a.mp4", ...extra }, ""), JSON.stringify(extra)).not.toContain("media-notice");
    }
  });
});

describe("Card", () => {
  it("is a box with a plain-text title (not a heading) and the slotted text", async () => {
    const html = await render("Card", { title: "Wedding cakes" }, "<p>Three tiers, any flavour.</p>");
    expect(html).toMatch(/<div class="card[^"]*"/);
    expect(html).toMatch(/<p class="card-title[^"]*"[^>]*>Wedding cakes<\/p>/);
    expect(html).not.toMatch(/<h[1-6]/);
    expect(html).not.toContain("<a ");
    expect(html).toContain("<p>Three tiers, any flavour.</p>");
    expect(findings(html)).toEqual([]);
  });

  it("with href, makes the title one link named by the title", async () => {
    for (const href of ["/cakes/", "https://example.com/menu"]) {
      const html = await render("Card", { title: "Wedding cakes", href }, "<p>x</p>");
      expect(html, href).toMatch(/<div class="card card--link[^"]*"/);
      expect(html, href).toMatch(/<p class="card-title[^"]*"[^>]*><a class="card-link[^"]*"[^>]*>Wedding cakes<\/a><\/p>/);
      expect(html, href).toContain(`href="${href}"`);
      expect(html.match(/<a /g)?.length, href).toBe(1);
      expect(findings(html)).toEqual([]);
    }
  });

  it("gives a link a name before the title is written, and leaves the title out otherwise", async () => {
    for (const title of [undefined, "", "  "]) {
      expect(await render("Card", { title, href: "/cakes/" }, "x"), JSON.stringify(title)).toMatch(/<a class="card-link[^"]*"[^>]*>Learn more<\/a>/);
      expect(await render("Card", { title }, "x"), JSON.stringify(title)).not.toContain("card-title");
    }
  });

  it("drops a link that isn't this site or http(s)", async () => {
    for (const href of [
      "javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,x", "//evil.example/", "/\\evil.example/", "/\t/evil.example/",
      "https:///x", "ftp://example.com/", "cakes/", "", "  ", undefined,
    ]) {
      const html = await render("Card", { title: "x", href }, "y");
      expect(html, String(href)).not.toContain("<a ");
      expect(html, String(href)).not.toContain("card--link");
    }
  });

  it("shows a picture from this site, lazy-loaded, and leaves alt off when it isn't written", async () => {
    const html = await render("Card", { title: "Cakes", image: "/images/cake.jpg", imageAlt: "A three-tier cake" }, "x");
    for (const attr of ['class="card-image', 'src="/images/cake.jpg"', 'alt="A three-tier cake"', 'loading="lazy"', 'decoding="async"']) {
      expect(html, attr).toContain(attr);
    }
    expect(findings(html)).toEqual([]);
    for (const imageAlt of [undefined, "", "  "]) {
      const bare = await render("Card", { title: "Cakes", image: "/images/cake.jpg", imageAlt }, "x");
      expect(bare, JSON.stringify(imageAlt)).not.toMatch(/\salt=/);
      expect(findings(bare).join(" "), JSON.stringify(imageAlt)).toMatch(/alt/i);
    }
    // Another site's picture would be blocked by the CSP (img-src 'self'), so it is left out.
    for (const image of ["https://cdn.example/a.jpg", "javascript:alert(1)", "//evil.example/a.jpg"]) {
      expect(await render("Card", { title: "x", image, imageAlt: "x" }, "y"), image).not.toContain("<img");
    }
  });
});

describe("CardGrid", () => {
  it("is a grid holding its cards, named only when given a label", async () => {
    const container = await AstroContainer.create();
    const card = (await import("../components/Card.astro")).default;
    const grid = (await import("../components/CardGrid.astro")).default;
    const cards = await Promise.all(
      ["Cakes", "Bread"].map((title) => container.renderToString(card, { props: { title, href: `/${title.toLowerCase()}/` }, slots: { default: `<p>${title} body</p>` } })),
    );
    const named = await container.renderToString(grid, { props: { label: "Our baking" }, slots: { default: cards.join("") } });
    expect(named).toMatch(/<div class="card-grid[^"]*"[^>]*role="group"[^>]*aria-label="Our baking"/);
    expect(named.match(/class="card card--link/g)?.length).toBe(2);
    expect(findings(named)).toEqual([]);
    for (const label of [undefined, "", "  "]) {
      const unnamed = await container.renderToString(grid, { props: { label }, slots: { default: cards.join("") } });
      expect(unnamed, JSON.stringify(label)).not.toMatch(/role="group"|aria-label=/);
    }
  });
});

describe("Badge", () => {
  it("is an inline label holding the slotted text, marked with its variant", async () => {
    for (const variant of ["neutral", "success", "warning", "danger"]) {
      const html = await render("Badge", { variant }, "Sold out");
      expect(html, variant).toMatch(new RegExp(`<span class="badge badge--${variant}[^"]*"[^>]*>Sold out</span>`));
      expect(findings(`<p>Lemon cake ${html}</p>`), variant).toEqual([]);
    }
    expect(await render("Badge", {}, "New")).toContain("badge--neutral");
  });

  it("treats an unknown variant as neutral", async () => {
    for (const variant of ["red", "constructor", "toString", "__proto__"]) {
      expect(await render("Badge", { variant }, "x"), variant).toContain("badge--neutral");
    }
  });

  it("renders nothing when it has no text, and its text once", async () => {
    for (const body of ["", "   "]) {
      expect((await render("Badge", {}, body)).trim(), JSON.stringify(body)).toBe("");
    }
    const html = await render("Badge", {}, "<em>Only once</em>");
    expect(html.split("Only once").length - 1).toBe(1);
  });
});

describe("FileTree", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  const TREE = "public/\n  audio/\n    episode-1.mp3  # the first show\n  favicon.ico\nREADME.md";

  it("draws nested lists, with folders that fold away natively", async () => {
    const html = await render("FileTree", { tree: TREE, caption: "What the site holds" }, "");
    expect(html).toMatch(/<figure class="file-tree[^"]*"/);
    expect(html.match(/<ul class="file-tree-list[^"]*"[^>]*role="list"/g)?.length).toBe(3);
    expect(html.match(/<details open/g)?.length).toBe(2);
    expect(html).toMatch(/<summary[^>]*>\s*<span class="file-tree-name[^"]*"[^>]*>public\/<\/span>/);
    expect(html).toMatch(/<li class="file-tree-item file-tree-file[^"]*"[^>]*>\s*<span class="file-tree-name[^"]*"[^>]*>episode-1\.mp3<\/span>\s*<span class="file-tree-note[^"]*"[^>]*>the first show<\/span>/);
    expect(html).toMatch(/<figcaption class="file-tree-caption[^"]*"[^>]*>What the site holds<\/figcaption>/);
    expect(html).not.toMatch(/<script/);
    expect(findings(html)).toEqual([]);
  });

  it("escapes names and notes as text", async () => {
    const html = await render("FileTree", { tree: "<img src=x onerror=alert(1)>  # <b>bold</b>" }, "");
    expect(html).not.toMatch(/<img|<b>/);
    expect(html).toContain("&lt;img");
    expect(findings(html)).toEqual([]);
  });

  it("on the published site, renders nothing for an empty tree", async () => {
    vi.stubEnv("DEV", false);
    for (const tree of ["", "   \n", " # only a note", undefined, 42]) {
      expect((await render("FileTree", { tree }, "")).trim(), String(tree)).toBe("");
    }
  });

  it("in the edit preview, says what to write in place of an empty tree", async () => {
    const html = await render("FileTree", { tree: "" }, "");
    expect(html).toMatch(/<p class="file-tree-notice[^"]*"[^>]*>This file tree shows once it has one file or folder per line/);
    expect(html).not.toContain("<figure");
    expect(findings(html)).toEqual([]);
    expect(await render("FileTree", { tree: TREE }, "")).not.toContain("file-tree-notice");
  });
});
