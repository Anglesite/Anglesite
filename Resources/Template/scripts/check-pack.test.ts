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
import { layoutParityErrors, validatePack, statusColorErrors, decorationColorErrors, decorationBounds, schemedPalettes, clampLightness, resolveColor, themeSwitchErrors, REQUIRED_ROOT_VARS } from "./check-pack";
import { THEME_RECORDS, type ThemeRecord } from "./themes";
import { contrastRatio } from "./a11y-validate";
import { inventedClaims } from "./check-pack";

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

test("placeholder copy that states a figure, a year or a quotation as fact is reported", () => {
  assert.deepEqual(inventedClaims(`<dl><dd>500+</dd><dt>Happy customers</dt><dd>4.9★</dd><dd>98%</dd><dd>1,200</dd><dd>500</dd></dl>
<blockquote>I give <em>every</em> year.</blockquote><p>Since 2021</p><p>10 years in business, 10k customers</p>
<p>“They came the same day and fixed it.”</p>`), [
    'a quotation, "I give every year."',
    'a figure, "500+"', 'a figure, "4.9★"', 'a figure, "98%"', 'a figure, "1,200"', 'a figure, "500"',
    'a year, "2021"', 'a figure, "10 years"', 'a figure, "10k"',
    'a quotation, "They came the same day and fixed it."',
  ]);
  const dir = makePack((d) => writeFileSync(join(d, "src", "components", "HomeStats.astro"), "<p>1,200+ projects</p>"));
  try {
    assert.deepEqual(validatePack(dir, ENTRY), ['src/components/HomeStats.astro: placeholder copy states a figure, "1,200+" as fact']);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("claims kept as data are reported too: in the frontmatter, an expression or a component's props", () => {
  assert.deepEqual(inventedClaims(`---
const stats = [{ value: "500+", label: "Happy customers" }]; // since 2020
---
{stats.map((s) => <dd>{s.value}</dd>)}<p>{"Since 2021"}</p><Stat value="4.9★" label="Rating" />`), [
    'a figure, "500+"', 'a year, "2021"', 'a figure, "4.9★"',
  ]);
});

test("copy that tells the owner what to write, and the site's own content, are not claims", () => {
  assert.deepEqual(inventedClaims(`---
// Since 2021, 500+
const limit = 100;
---
<!-- 4.9★ --><p>Tell visitors how long you have been in business.</p>
<li data-year="2024">Step 1 of 3</li><img width="100%" alt="" />
{posts.map((post) => <time>{post.date.getFullYear()}</time>)}
<blockquote>{quote.text}</blockquote>
<style>p { width: 98%; }</style>`), []);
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

/** What ThemeApplier does to a global.css: each `--<key>:` declaration, in every palette, takes the
 * theme's value (Sources/AnglesiteCore/Design/ThemeApplier.swift). */
function applyTheme(css: string, theme: ThemeRecord): string {
  let out = css;
  for (const [key, value] of Object.entries(theme.vars)) {
    out = out.replace(new RegExp(`(--${key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}:)[^;\n]*;`, "g"), `$1 ${value};`);
  }
  return out;
}

test("the decoration bounds are read from src/lib/block-colors.css", () => {
  const bounds = decorationBounds();
  assert.deepEqual(bounds.light, [0, 0.55]);
  assert.equal(bounds.dark, 0.72);
  assert.throws(() => decorationBounds(":root { --color-primary-ui: var(--color-primary); }"), /can't find the decoration clamp/);
});

test("block decoration reaches 3:1 in every shipped pack's palettes, light and dark", () => {
  const packs = THEME_RECORDS.filter((t) => t.pack);
  assert.ok(packs.length >= 5, "fixture must include the shipped packs");
  for (const theme of packs) {
    const css = readFileSync(join(here, "..", "packs", theme.pack!, "src", "styles", "global.css"), "utf8");
    assert.ok(schemedPalettes(css).some((p) => p.dark), `${theme.pack} has a dark palette`);
    assert.deepEqual(decorationColorErrors(applyTheme(css, theme)), [], theme.pack);
  }
});

test("a palette is dark where block-colors.css applies its dark rule", () => {
  const css = `:root { --a: #fff; }
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) { --a: #000; } }
:root[data-theme="dark"] { --a: #111; }
:root[data-theme="light"] { --a: #eee; }`;
  assert.deepEqual(schemedPalettes(css).map((p) => [p.vars.get("--a"), p.dark]), [["#fff", false], ["#000", true], ["#111", true], ["#eee", false]]);
});

test("clampLightness keeps hue and chroma and moves only lightness", () => {
  // #2563eb sits at OKLCH lightness ~0.55; widen the range so it is inside and must come back as is.
  assert.deepEqual(clampLightness([37, 99, 235], 0, 0.6).map((rgb) => rgb.map(Math.round)), [[37, 99, 235], [37, 99, 235]]);
  const [grey] = clampLightness([255, 255, 255], 0, 0.55);
  assert.ok(Math.abs(grey[0] - grey[2]) < 1, "white stays achromatic");
  assert.ok(contrastRatio(grey, [255, 255, 255]) > 4, "white held at 0.55 contrasts with white");
  assert.ok(contrastRatio(clampLightness([17, 17, 17], 0.72, 1)[0], [17, 17, 17]) > 6, "near-black lifted to 0.72");
  assert.deepEqual(resolveColor(new Map(), "var(--missing, #ff0000)"), [255, 0, 0]);
  assert.equal(resolveColor(new Map(), "color-mix(in srgb, red, blue)"), undefined);
});

test("decoration that can't reach 3:1 after the clamp is reported, per palette", () => {
  // A mid-grey page: no lightness in the light range clears 3:1 on it.
  const grey = `:root { --color-primary: #2563eb; --color-accent: #2563eb; --color-background: #777777; --color-surface: #777777; }`;
  assert.match(decorationColorErrors(grey)[0], /block decoration from --color-primary #2563eb \(lightness clamped to 0–0\.55\) has \d\.\d\d:1 against --color-background #777777/);
  // A dark page in a palette block-colors.css treats as light: the light clamp pulls toward it…
  const darkAsLight = `:root { --color-primary: #ff66ff; --color-accent: #ff66ff; --color-background: #2c232c; --color-surface: #2c232c; }`;
  assert.ok(decorationColorErrors(darkAsLight).length > 0);
  // …unless the palette sets the range DesignTokenWriter writes for a dark page.
  assert.deepEqual(decorationColorErrors(darkAsLight.replace(" }", " --ui-lightness-min: 0.72; --ui-lightness-max: 1; }")), []);
  // The same dark page under the dark selector gets the dark floor.
  const media = `:root { --color-primary: #171717; --color-accent: #171717; --color-background: #ffffff; --color-surface: #f5f5f5; }
@media (prefers-color-scheme: dark) { :root { --color-background: #111111; --color-surface: #1c1c1c; } }`;
  assert.deepEqual(decorationColorErrors(media), []);
});

test("decoration is held to 3:1 however the browser maps an out-of-gamut colour", () => {
  // Pure blue lifted to 0.72 leaves sRGB, and the two mappings land on different luminances. On a
  // page between the two limits only one of them clears 3:1, so the pack must fail.
  const [mapped, clipped] = clampLightness([0, 0, 255], 0.72, 1);
  const grey = (n: number): [number, number, number] => [n, n, n];
  const page = [...Array(256).keys()].find((n) =>
    (contrastRatio(mapped, grey(n)) < 3) !== (contrastRatio(clipped, grey(n)) < 3));
  assert.ok(page !== undefined, "a page where the two mappings disagree");
  const hex = `#${page.toString(16).padStart(2, "0").repeat(3)}`;
  const css = `:root { --color-primary: #0000ff; --color-accent: #0000ff; --color-background: ${hex}; --color-surface: ${hex}; --ui-lightness-min: 0.72; --ui-lightness-max: 1; }`;
  assert.ok(decorationColorErrors(css).length > 0);
});

test("a pack that puts a light/dark switch on the site, or fixes its mode, is flagged", () => {
  for (const code of [
    '<script>document.documentElement.dataset.theme = "dark";</script>',
    '<script>root.dataset["theme"] = "dark";</script>',
    '<script>root.dataset.theme ??= "dark";</script>',
    "<script>root.setAttribute('data-theme', next);</script>",
    '<script>root.toggleAttribute("data-theme");</script>',
    '<html lang="en" data-theme="dark">',
    '<html\n  lang={lang}\n  data-theme={mode}>',
  ]) {
    const dir = makePack((d) => writeFileSync(join(d, "src", "components", "Switch.astro"), code));
    try {
      const errors = validatePack(dir, ENTRY);
      assert.equal(errors.length, 1, code);
      assert.match(errors[0]!, /^src\/components\/Switch\.astro: sets data-theme/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
});

test("reading data-theme is fine, in CSS and in a script", () => {
  const dir = makePack((d) => {
    writeFileSync(join(d, "src", "components", "Reader.astro"),
      '<script>if (root.dataset.theme === "dark") draw(); watch({ attributeFilter: ["data-theme"] });</script>\n<html lang="en"><div data-theme="light"></div>\n<style>:root[data-theme="dark"] { color: red; }</style>');
  });
  try {
    assert.deepEqual(validatePack(dir, ENTRY), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("neither the chassis nor any pack has a light/dark switch", () => {
  const templateRoot = join(here, "..");
  assert.deepEqual(themeSwitchErrors(templateRoot), []);
  for (const { pack } of THEME_RECORDS) {
    if (pack) assert.deepEqual(themeSwitchErrors(join(templateRoot, "packs", pack)), [], pack);
  }
});
