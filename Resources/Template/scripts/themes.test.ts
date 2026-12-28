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
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { CONTRAST_AA, contrastRatio, parseOpaqueColor } from "./a11y-validate";
import { palettes } from "./check-pack";

const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");

const EXPECTED_IDS = [
  "neon",
  "glass",
  "formal",
  "structured",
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

const REQUIRED_VARS = ["color-primary", "color-accent", "dark-color-accent", "font-heading", "font-body"];

test("THEMES exposes the 12 built-in themes and the ported packs under their expected ids", () => {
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
