// Run: npx tsx --test scripts/check-pack.test.ts
//
// Port-contract lint (spec §2, docs/superpowers/specs/2026-07-31-curated-theme-ports-design.md):
// markers, HomepageWriter sentinels, flat component dirs, the 12 base tokens, LICENSE,
// thumbnail, a complete catalog entry, and (#2038) <head>/Props lockstep with the chassis
// BaseLayout.
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { layoutParityErrors, validatePack, statusColorErrors, decorationColorErrors, palettes, resolveColor, REQUIRED_ROOT_VARS } from "./check-pack";
import { THEME_RECORDS, type ThemeRecord } from "./themes";
import { contrastRatio } from "./a11y-validate";

const here = dirname(fileURLToPath(import.meta.url));

const ENTRY: ThemeRecord = {
  id: "paper",
  displayName: "Paper",
  description: "Ported blog theme",
  bestFor: ["blog"],
  vars: { "color-primary": "#111111", "color-accent": "#ff5500" },
  category: "blog",
  pack: "paper",
  thumbnail: "packs/paper/thumbnail.png",
  credit: { name: "AstroPaper", url: "https://example.com", license: "MIT" },
};

const BASE_LAYOUT = `---
// anglesite:imports
---
<head><!-- anglesite:head-end --></head>
<body><!-- anglesite:nav --><main id="main"><slot /></main><!-- anglesite:body-end --></body>`;

const INDEX_PAGE = `---
// anglesite:imports
---
<BaseLayout title="Welcome — Your New Anglesite Business Website"
  description="Your business website is ready to set up in Anglesite.">
  <h1>Welcome</h1>
  <p>This site is ready to customize in Anglesite. Open the app to edit your pages, add content, and publish when you're ready.</p>
  <!-- anglesite:hero-cta -->
</BaseLayout>`;

const GLOBAL_CSS = `:root {
${REQUIRED_ROOT_VARS.map((name) => `  ${name}: initial;`).join("\n")}
}`;

function makePack(mutate?: (dir: string) => void): string {
  const dir = mkdtempSync(join(tmpdir(), "anglesite-pack-"));
  mkdirSync(join(dir, "src", "layouts"), { recursive: true });
  mkdirSync(join(dir, "src", "pages"), { recursive: true });
  mkdirSync(join(dir, "src", "components"), { recursive: true });
  mkdirSync(join(dir, "src", "styles"), { recursive: true });
  writeFileSync(join(dir, "LICENSE"), "MIT License");
  writeFileSync(join(dir, "thumbnail.png"), "png");
  writeFileSync(join(dir, "src", "layouts", "BaseLayout.astro"), BASE_LAYOUT);
  writeFileSync(join(dir, "src", "pages", "index.astro"), INDEX_PAGE);
  writeFileSync(join(dir, "src", "styles", "global.css"), GLOBAL_CSS);
  writeFileSync(join(dir, "src", "components", "PaperNav.astro"), "<nav><slot /></nav>");
  mutate?.(dir);
  return dir;
}

test("a compliant pack passes", () => {
  const dir = makePack();
  try { assert.deepEqual(validatePack(dir, ENTRY), []); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("missing catalog entry is reported", () => {
  const dir = makePack();
  try { assert.ok(validatePack(dir, undefined).some((e) => e.includes("catalog"))); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a missing marker in an overridden BaseLayout is reported", () => {
  const dir = makePack((d) =>
    writeFileSync(join(d, "src", "layouts", "BaseLayout.astro"),
      BASE_LAYOUT.replace("<!-- anglesite:nav -->", "")));
  try { assert.ok(validatePack(dir, ENTRY).some((e) => e.includes("anglesite:nav"))); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a missing HomepageWriter sentinel in an overridden index is reported", () => {
  const dir = makePack((d) =>
    writeFileSync(join(d, "src", "pages", "index.astro"),
      INDEX_PAGE.replace("<h1>Welcome</h1>", "<h1>Hello</h1>")));
  try { assert.ok(validatePack(dir, ENTRY).some((e) => e.includes("<h1>Welcome</h1>"))); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("nested component directories are reported", () => {
  const dir = makePack((d) => {
    mkdirSync(join(d, "src", "components", "hero"), { recursive: true });
    writeFileSync(join(d, "src", "components", "hero", "Hero.astro"), "<div/>");
  });
  try { assert.ok(validatePack(dir, ENTRY).some((e) => e.includes("subdirector"))); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a global.css missing a base token is reported", () => {
  const dir = makePack((d) =>
    writeFileSync(join(d, "src", "styles", "global.css"),
      GLOBAL_CSS.replace("--radius-lg: initial;", "")));
  try { assert.ok(validatePack(dir, ENTRY).some((e) => e.includes("--radius-lg"))); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

test("missing LICENSE and thumbnail are reported", () => {
  const dir = makePack((d) => {
    rmSync(join(d, "LICENSE"));
    rmSync(join(d, "thumbnail.png"));
  });
  try {
    const errors = validatePack(dir, ENTRY);
    assert.ok(errors.some((e) => e.includes("LICENSE")));
    assert.ok(errors.some((e) => e.includes("thumbnail")));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a pack that overrides nothing structural still needs LICENSE + entry only", () => {
  // Styles-only pack: no layouts/pages overridden → no marker/sentinel requirements.
  const dir = mkdtempSync(join(tmpdir(), "anglesite-pack-"));
  mkdirSync(join(dir, "src", "styles"), { recursive: true });
  writeFileSync(join(dir, "LICENSE"), "MIT License");
  writeFileSync(join(dir, "thumbnail.png"), "png");
  writeFileSync(join(dir, "src", "styles", "global.css"), GLOBAL_CSS);
  try { assert.deepEqual(validatePack(dir, ENTRY), []); }
  finally { rmSync(dir, { recursive: true, force: true }); }
});

// #2038: a forked BaseLayout must keep the chassis <head> and Props in lockstep. The chassis
// fixture carries a doc comment mentioning <head> in its frontmatter, like the real one does.
const CHASSIS_LAYOUT = `---
// anglesite:imports
interface Props {
  title: string;
  /** Advertised in <head>. */
  description?: string;
}
---
<html>
  <head>
    <title>{title}</title>
    <meta property="og:title" content={title} />
    <!-- anglesite:head-end -->
  </head>
  <body><!-- anglesite:nav --><main id="main"><slot /></main><!-- anglesite:body-end --></body>
</html>`;

function makeChassis(layout = CHASSIS_LAYOUT): string {
  const dir = mkdtempSync(join(tmpdir(), "anglesite-chassis-"));
  mkdirSync(join(dir, "src", "layouts"), { recursive: true });
  writeFileSync(join(dir, "src", "layouts", "BaseLayout.astro"), layout);
  return dir;
}

test("a forked BaseLayout matching the chassis head and Props passes, whatever its body chrome", () => {
  const pack = CHASSIS_LAYOUT.replace("<!-- anglesite:nav -->", "<PaperNav><!-- anglesite:nav --></PaperNav>");
  assert.deepEqual(layoutParityErrors(CHASSIS_LAYOUT, pack), []);
  const chassis = makeChassis();
  const dir = makePack((d) => writeFileSync(join(d, "src", "layouts", "BaseLayout.astro"), pack));
  try { assert.deepEqual(validatePack(dir, ENTRY, chassis), []); }
  finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(chassis, { recursive: true, force: true });
  }
});

test("a forked BaseLayout missing a chassis <head> line is reported", () => {
  const pack = CHASSIS_LAYOUT.replace('    <meta property="og:title" content={title} />\n', "");
  const errors = layoutParityErrors(CHASSIS_LAYOUT, pack);
  assert.equal(errors.length, 1);
  assert.match(errors[0], /<head> is missing chassis line <meta property="og:title"/);
});

test("a forked BaseLayout with an extra or reordered <head> line is reported", () => {
  const extra = CHASSIS_LAYOUT.replace("<!-- anglesite:head-end -->", '<meta name="x" content="y" />\n    <!-- anglesite:head-end -->');
  assert.ok(layoutParityErrors(CHASSIS_LAYOUT, extra).some((e) => e.includes("a line the chassis doesn't")));
  const reordered = CHASSIS_LAYOUT.replace(
    '    <title>{title}</title>\n    <meta property="og:title" content={title} />',
    '    <meta property="og:title" content={title} />\n    <title>{title}</title>',
  );
  assert.ok(layoutParityErrors(CHASSIS_LAYOUT, reordered).some((e) => e.includes("out of order")));
});

test("a forked BaseLayout missing a chassis prop is reported", () => {
  const pack = CHASSIS_LAYOUT.replace("  /** Advertised in <head>. */\n  description?: string;\n", "");
  assert.deepEqual(layoutParityErrors(CHASSIS_LAYOUT, pack), [
    "src/layouts/BaseLayout.astro: Props is missing chassis prop description",
  ]);
});

test("validatePack checks parity only when given a chassis directory", () => {
  const chassis = makeChassis();
  const dir = makePack(); // BASE_LAYOUT has none of the chassis head lines
  try {
    assert.deepEqual(validatePack(dir, ENTRY), []);
    assert.ok(validatePack(dir, ENTRY, chassis).some((e) => e.includes("missing chassis line")));
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(chassis, { recursive: true, force: true });
  }
});

// --- Optional status colours (#2267) ------------------------------------------------------------

test("status colours are optional: a pack without them passes", () => {
  assert.deepEqual(statusColorErrors(":root { --color-surface: #ffffff; --color-text: #111111; }"), []);
});

test("status colours a pack sets must reach 3:1 against its surface, per palette", () => {
  const css = `:root { --color-surface: #f1f2ef; --color-success: #15803d; --color-danger: #b91c1c; }
@media (prefers-color-scheme: dark) { :root { --color-surface: #182029; --color-success: #4ade80; --color-danger: #f87171; } }`;
  assert.deepEqual(statusColorErrors(css), []);
  // The dark palette's success colour on the light surface: the #2241 review's 1.6:1 case.
  const bad = ":root { --color-surface: #f1f2ef; --color-success: #4ade80; }";
  const [error] = statusColorErrors(bad);
  assert.match(error, /--color-success #4ade80 has 1\.\d\d:1 against --color-surface #f1f2ef; it needs 3:1/);
  // A dark block without its own surface is checked against the base one.
  assert.equal(statusColorErrors(":root { --color-surface: #ffffff; } :root[data-theme=dark] { --color-danger: #ffeeee; }").length, 1);
});

test("a status colour set only in the light palette is checked against the dark surface too", () => {
  // The #2269 review's case: ~10:1 on the light surface, ~1.6:1 on the dark one it's inherited into.
  const css = `:root { --color-surface: #ffffff; --color-danger: #7f1d1d; }
@media (prefers-color-scheme: dark) { :root { --color-surface: #182029; } }`;
  const errors = statusColorErrors(css);
  assert.equal(errors.length, 1);
  assert.match(errors[0], /--color-danger #7f1d1d has 1\.\d\d:1 against --color-surface #182029/);
});

test("a last declaration without its semicolon is still read", () => {
  assert.equal(statusColorErrors(":root { --color-surface: #fff; --color-danger: #fee }").length, 1);
  const [error] = statusColorErrors(":root { --color-surface: #fff; --color-danger: oops }");
  assert.match(error, /--color-danger \(oops\) must be an opaque colour/);
});

test("only :root rules are palettes, not component rules that set custom properties", () => {
  assert.deepEqual(statusColorErrors(":root { --color-surface: #ffffff; } .card { --color-danger: #ffeeee; }"), []);
});

test("a status colour the check can't read is reported, not skipped", () => {
  const [error] = statusColorErrors(":root { --color-surface: #ffffff; --color-danger: var(--brand-red); }");
  assert.match(error, /--color-danger \(var\(--brand-red\)\) must be an opaque colour/);
});

test("the template's own global.css defines both status colours and passes the check", () => {
  const css = readFileSync(join(here, "..", "src", "styles", "global.css"), "utf8");
  for (const name of ["--color-success", "--color-danger"]) assert.ok(css.includes(`${name}:`), name);
  assert.deepEqual(statusColorErrors(css), []);
});

// --- Block decoration in the brand colours (#2432) ----------------------------------------------

const TEMPLATE_CSS = readFileSync(join(here, "..", "src", "styles", "global.css"), "utf8");

/** What ThemeApplier does to a global.css: each `--<key>:` declaration, in every palette, takes the
 * theme's value (Sources/AnglesiteCore/Design/ThemeApplier.swift). */
function applyTheme(css: string, theme: ThemeRecord): string {
  let out = css;
  for (const [key, value] of Object.entries(theme.vars)) {
    out = out.replace(new RegExp(`(--${key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}:)[^;\n]*;`, "g"), `$1 ${value};`);
  }
  return out;
}

test("block decoration reaches 3:1 in the template's palettes under every built-in theme, light and dark", () => {
  assert.deepEqual(decorationColorErrors(TEMPLATE_CSS), []);
  const themes = THEME_RECORDS.filter((theme) => !theme.pack);
  assert.ok(themes.length >= 8, "fixture must include the built-in themes");
  for (const theme of themes) {
    const css = applyTheme(TEMPLATE_CSS, theme);
    assert.ok(css.includes(`--color-primary: ${theme.vars["color-primary"]};`), theme.id);
    assert.deepEqual(decorationColorErrors(css), [], theme.id);
  }
});

test("block decoration reaches 3:1 in every shipped pack's palettes, light and dark", () => {
  for (const theme of THEME_RECORDS.filter((t) => t.pack)) {
    const css = readFileSync(join(here, "..", "packs", theme.pack!, "src", "styles", "global.css"), "utf8");
    // Each palette (cactus has two dark ones, for the toggle) sets both decoration colours.
    for (const vars of palettes(css)) for (const name of ["--color-primary-ui", "--color-accent-ui"]) assert.ok(vars.has(name), `${theme.pack} ${name}`);
    assert.deepEqual(decorationColorErrors(applyTheme(css, theme)), [], theme.pack);
  }
});

test("the lightness clamp holds for any brand colour, not only the built-in themes", () => {
  // An owner's own design can pick any primary or accent, and ThemeApplier writes it into the dark
  // palette too. Every colour on a 6×6×6 grid of sRGB must clear 3:1 in the template's palettes.
  const steps = ["00", "33", "66", "99", "cc", "ff"];
  for (const r of steps) for (const g of steps) for (const b of steps) {
    const brand = `#${r}${g}${b}`;
    const theme = { vars: { "color-primary": brand, "color-accent": brand } } as unknown as ThemeRecord;
    assert.deepEqual(decorationColorErrors(applyTheme(TEMPLATE_CSS, theme)), [], brand);
  }
});

test("a decoration colour is the brand colour with its OKLCH lightness clamped", () => {
  const vars = new Map([["--color-primary", "#2563eb"], ["--white", "#ffffff"]]);
  // Already dark enough: unchanged (to rounding).
  const kept = resolveColor(vars, "oklch(from var(--color-primary) min(l, 0.6) c h)")!;
  assert.deepEqual(kept.map(Math.round), [37, 99, 235]);
  // White held at lightness 0.6 is a mid grey, 4:1 or so on white.
  const grey = resolveColor(vars, "oklch(from var(--white) min(l, 0.6) c h)")!;
  assert.ok(Math.abs(grey[0] - grey[2]) < 1, "stays achromatic");
  assert.ok(contrastRatio(grey, [255, 255, 255]) > 3.5 && contrastRatio(grey, [255, 255, 255]) < 4.5);
  // `max` lifts a dark colour, `var()` fallbacks resolve, and anything else is unreadable.
  assert.ok(contrastRatio(resolveColor(vars, "oklch(from #111111 max(l, 0.7) c h)")!, [17, 17, 17]) > 5);
  assert.deepEqual(resolveColor(vars, "var(--missing, #ff0000)"), [255, 0, 0]);
  assert.equal(resolveColor(vars, "color-mix(in srgb, red, blue)"), undefined);
});

test("decoration that fades on a dark page is reported, per palette", () => {
  // Starfolio before #2432: no decoration colours, so blocks drew with the near-black primary.
  const unset = `:root { --color-primary: #171717; --color-accent: #737373; --color-background: #ffffff; --color-surface: #f5f5f5; }
@media (prefers-color-scheme: dark) { :root { --color-background: #111111; --color-surface: #1c1c1c; } }`;
  const errors = decorationColorErrors(unset);
  assert.ok(errors.some((e) => /--color-primary-ui \(unset, so --color-primary #171717\) has 1\.\d\d:1 against --color-background #111111/.test(e)), errors.join("\n"));
  // The light clamp alone, inherited into the dark palette, still fails there.
  const lightOnly = unset.replace("--color-surface: #f5f5f5;", "--color-surface: #f5f5f5; --color-primary-ui: oklch(from var(--color-primary) min(l, 0.6) c h); --color-accent-ui: oklch(from var(--color-accent) min(l, 0.6) c h);");
  assert.ok(decorationColorErrors(lightOnly).some((e) => e.includes("--color-primary-ui (from --color-primary #171717)")));
  // With the dark clamp too, it passes.
  const both = lightOnly.replace("--color-surface: #1c1c1c;", "--color-surface: #1c1c1c; --color-primary-ui: oklch(from var(--color-primary) max(l, 0.7) c h); --color-accent-ui: oklch(from var(--color-accent) max(l, 0.7) c h);");
  assert.deepEqual(decorationColorErrors(both), []);
  // A decoration colour the check can't read is reported, not skipped.
  assert.match(decorationColorErrors(":root { --color-primary-ui: color-mix(in srgb, red, blue); }")[0], /--color-primary-ui \(color-mix\(in srgb, red, blue\)\) must be a colour the check can read/);
});
