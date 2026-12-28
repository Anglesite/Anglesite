// Run: npx tsx --test scripts/themes.test.ts
//
// Guards the themes.json → THEMES re-export (themes.ts). The app side has its own
// drift guard (AnglesiteCoreTests/ThemeCatalogTests decodes the same JSON); this is
// the template-side counterpart so a themes.json edit that breaks the JS shape is
// caught here rather than relying on astro check's structural typing alone.
import test from "node:test";
import assert from "node:assert/strict";
import { THEMES, THEME_RECORDS } from "./themes";
import themesData from "./themes.json";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { CONTRAST_AA, contrastRatio, parseOpaqueColor } from "./a11y-validate";
import { palettes } from "./check-pack";

const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");

const EXPECTED_IDS = [
  "neon",
  "memphis",
  "glass",
  "formal",
  "structured",
  "friendly",
  "playful",
  "blank-css",
  "craftsman",
  "raygun",
  "atompunk",
  "spaceage",
  "hippie",
  "brutalism",
  "classic",
  "elegant",
  "warm",
  "bold",
  "community",
  "studio",
  "coastal",
  "minimal",
  "astrowind",
  "starfolio",
  "cactus",
  "astropaper",
  "astroplate",
];

// The headings of the chooser: each case of `Theme.Group` in the app.
const THEME_GROUPS = ["digital", "clear", "warm", "century", "nineties", "millennium", "moods"];

const REQUIRED_VARS = ["color-primary", "color-accent", "dark-color-accent", "font-heading", "font-body"];

test("THEMES exposes the built-in themes and the ported packs under their expected ids", () => {
  assert.deepEqual(Object.keys(THEMES), EXPECTED_IDS);
});

test("themes.json ids are unique (a duplicate would silently collide in Object.fromEntries)", () => {
  const ids = themesData.map((theme) => theme.id);
  assert.equal(new Set(ids).size, ids.length, `duplicate id in themes.json: ${ids.join(", ")}`);
  // And the derived record kept every entry — nothing was swallowed by a key collision.
  assert.equal(Object.keys(THEMES).length, themesData.length);
});

test("every theme is complete: displayName, description, bestFor, and required vars", () => {
  for (const [id, theme] of Object.entries(THEMES)) {
    assert.ok(theme.displayName.length > 0, `${id}: empty displayName`);
    assert.ok(theme.description.length > 0, `${id}: empty description`);
    assert.ok(theme.bestFor.length > 0, `${id}: empty bestFor`);
    for (const tag of theme.bestFor) {
      assert.ok(tag.length > 0, `${id}: empty bestFor entry`);
    }
    for (const key of REQUIRED_VARS) {
      const value = theme.vars[key];
      assert.ok(value !== undefined && value.length > 0, `${id}: missing or empty --${key}`);
    }
  }
});

// Every site follows its visitor's light or dark setting, so a theme needs an accent for each: one
// that is dark enough for a white page is hard to read on a dark one.
test("every theme's accent is easy to read in light mode and in dark mode", () => {
  for (const theme of THEME_RECORDS) {
    const root = theme.pack ? join(TEMPLATE_ROOT, "packs", theme.pack) : TEMPLATE_ROOT;
    const [light, ...dark] = palettes(readFileSync(join(root, "src/styles/global.css"), "utf8"));
    assert.ok(dark.length > 0, `${theme.id}: no dark palette`);
    for (const [key, modes] of [["color-accent", [light]], ["dark-color-accent", dark]] as const) {
      const accent = parseOpaqueColor(theme.vars[key]);
      assert.ok(accent, `${theme.id}: ${key} ${theme.vars[key]} is not a color`);
      for (const palette of modes) {
        for (const ground of ["--color-background", "--color-surface"]) {
          const ratio = contrastRatio(accent, parseOpaqueColor(palette.get(ground)!)!);
          assert.ok(ratio >= CONTRAST_AA, `${theme.id}: ${key} has ${ratio.toFixed(2)}:1 on ${ground}`);
        }
        // A pack's own stylesheet has the same accent, so that applying its theme changes nothing.
        if (theme.pack) assert.equal(palette.get("--color-accent"), theme.vars[key], `${theme.id}: ${key}`);
      }
    }
  }
});

const ALLOWED_CATEGORIES = ["business", "personal", "blog", "portfolio", "organization"];

test("pack entries are complete: category, thumbnail, and credit are all present", () => {
  for (const theme of THEME_RECORDS) {
    if (theme.category !== undefined) {
      assert.ok(ALLOWED_CATEGORIES.includes(theme.category),
        `${theme.id}: unknown category "${theme.category}"`);
    }
    if (theme.pack !== undefined) {
      assert.ok(theme.category, `${theme.id}: pack entry missing category`);
      assert.ok(theme.thumbnail, `${theme.id}: pack entry missing thumbnail`);
      assert.ok(theme.credit?.name && theme.credit?.url && theme.credit?.license,
        `${theme.id}: pack entry missing credit name/url/license`);
    }
  }
});

test("each theme that the chooser offers has a group and a picture for light and for dark", () => {
  const plain = THEME_RECORDS.filter((theme) => !theme.pack);
  for (const theme of plain) {
    if (theme.retired) {
      assert.equal(theme.look, undefined, `${theme.id}: a retired theme has no style file`);
      continue;
    }
    assert.ok(THEME_GROUPS.includes(theme.group ?? ""), `${theme.id}: group "${theme.group}"`);
    for (const file of [theme.thumbnail, theme.thumbnailDark]) {
      assert.ok(file && existsSync(join(TEMPLATE_ROOT, file)), `${theme.id}: picture "${file}"`);
    }
  }
  assert.ok(!THEME_RECORDS[0]!.retired, "the default theme is one that the chooser offers");
});

// A theme's primary can be light in dark mode, so white words on it are not always easy to read.
test("the words on a button that is filled with the primary follow the primary", () => {
  const css = readFileSync(join(TEMPLATE_ROOT, "src/styles/global.css"), "utf8");
  const limit = Number(/clamp\(0, \(([\d.]+) - y\) \* \d+, 1\)/.exec(css)?.[1]);
  // At the limit, where both are at their worst: white on it, and black on it.
  assert.ok(1.05 / (limit + 0.05) >= CONTRAST_AA, `white on a luminance of ${limit}`);
  assert.ok((limit + 0.05) / 0.05 >= CONTRAST_AA, `black on a luminance of ${limit}`);

  const folder = join(TEMPLATE_ROOT, "integrations/components");
  const filled = readdirSync(folder, { recursive: true, encoding: "utf8" })
    .filter((name) => name.endsWith(".astro"))
    .flatMap((name) =>
      [...readFileSync(join(folder, name), "utf8").matchAll(/\{([^{}]*background(?:-color)?:\s*var\(--color-primary[^{}]*)\}/g)].map(
        ([, rule]) => ({ name, rule }),
      ),
    );
  assert.ok(filled.length >= 8, `${filled.length} filled buttons`);
  for (const { name, rule } of filled) {
    assert.match(rule!, /[\s;]color:\s*var\(--color-on-primary, #fff\)/, name);
  }
});
