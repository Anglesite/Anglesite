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
import { brotliDecompressSync } from "node:zlib";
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
  "cassette",
  "silicon",
  "coffeehouse",
  "oldweb",
  "foodcourt",
  "y2k",
  "mcbling",
  "aero",
  "matanero",
  "webcore",
  "solarpunk",
  "academia",
  "goth",
  "dreamcore",
  "weirdcore",
  "liminal",
  "cutecore",
  "femboy",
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

/** The value of a color in a style file: hex, black, white, a theme value, a mix in oklab, or a color from another one. */
function styleColor(text: string, vars: Record<string, string>): string {
  const value = text.trim();
  const reference = /^var\(--([\w-]+)\)$/.exec(value);
  if (reference) return styleColor(vars[reference[1]] ?? assert.fail(`no value for --${reference[1]}`), vars);
  const mix = /^color-mix\(in oklab, (.+?)(?: ([\d.]+)%)?, ([^,]+(?:\(.*\))?)\)$/.exec(value);
  if (mix) {
    const [a, b] = [oklab(styleColor(mix[1], vars)), oklab(styleColor(mix[3], vars))];
    const share = Number(mix[2] ?? 50) / 100;
    return hexFromOklab(a.map((part, i) => part * share + b[i] * (1 - share)));
  }
  const from = /^oklch\(from (var\(--[\w-]+\)) ([\d.]+) ([\d.]+) (?:h|calc\(h ([+-]) ([\d.]+)\))\)$/.exec(value);
  if (from) {
    const [, a, b] = oklab(styleColor(from[1], vars));
    const hue = Math.atan2(b, a) + ((Number(from[5] ?? 0) * Math.PI) / 180) * (from[4] === "-" ? -1 : 1);
    return hexFromOklab([Number(from[2]), Number(from[3]) * Math.cos(hue), Number(from[3]) * Math.sin(hue)]);
  }
  return { black: "#000000", white: "#ffffff" }[value] ?? value;
}

function oklab(hex: string): number[] {
  const color = parseOpaqueColor(hex) ?? assert.fail(`not a color: ${hex}`);
  const [lr, lg, lb] = color.map((c) => (c / 255 <= 0.04045 ? c / 255 / 12.92 : ((c / 255 + 0.055) / 1.055) ** 2.4));
  const l = Math.cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb);
  const m = Math.cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb);
  const s = Math.cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}

function hexFromOklab([L, a, b]: number[]): string {
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  const linear = [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
  ];
  const byte = (c: number) => {
    const part = c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055;
    return Math.round(Math.min(1, Math.max(0, part)) * 255).toString(16).padStart(2, "0");
  };
  return `#${linear.map(byte).join("")}`;
}

test("text and links are easy to read on the color that a style file mixes for its first screen", () => {
  let checked = 0;
  for (const theme of THEME_RECORDS.filter((t) => t.look && t.group)) {
    const css = readFileSync(join(TEMPLATE_ROOT, theme.look!), "utf8").replace(/\s+/g, " ").replace(/\( | \)/g, (gap) => gap.trim());
    // The first one is for light mode, and the one in the media query is for dark mode.
    const [light, dark] = css.split("@media (prefers-color-scheme: dark)", 2);
    const own = (part = "") =>
      Object.fromEntries([...part.matchAll(/--(look-[\w-]+): ([^;]+);/g)].map(([, name, value]) => [name, value]));
    if (!own(light)["look-field"]) continue;
    checked += 1;
    for (const mode of ["light", "dark"]) {
      const vars: Record<string, string> = { ...theme.vars, "color-link": theme.vars["color-primary"], ...own(light) };
      if (mode === "dark") {
        for (const [name, value] of Object.entries(theme.vars)) {
          if (name.startsWith("dark-")) vars[name.slice(5)] = value;
        }
        Object.assign(vars, { "color-link": theme.vars["color-link-dark"] }, own(dark));
      }
      const field = parseOpaqueColor(styleColor("var(--look-field)", vars))!;
      for (const text of ["color-text", "color-text-muted", "color-link", "color-accent"]) {
        const ratio = contrastRatio(parseOpaqueColor(styleColor(`var(--${text})`, vars))!, field);
        // There, the accent colors only a title, which is large.
        const needed = text === "color-accent" ? 3 : CONTRAST_AA;
        assert.ok(ratio >= needed, `${theme.id}, ${mode}: --${text} on --look-field is ${ratio.toFixed(2)}:1`);
      }
    }
  }
  assert.ok(checked >= 6);
});

/** The characters that a WOFF2 file has (the `cmap` table, which WOFF2 never transforms), and whether its weight can change. */
function readFont(file: string): { characters: Set<number>; variable: boolean } {
  const data = readFileSync(file);
  let at = 48;
  const length = () => {
    let value = 0;
    let byte: number;
    do {
      byte = data[at++];
      value = value * 128 + (byte & 127);
    } while (byte & 128);
    return value;
  };
  let offset = 0;
  let cmap = -1;
  let variable = false;
  for (let i = 0; i < data.readUInt16BE(12); i++) {
    const flags = data[at++];
    const tag = flags & 63;
    if (tag === 63) at += 4;
    const plain = length();
    // glyf (10) and loca (11) are transformed unless the version is 3; the others only when it isn't 0.
    const transformed = tag === 10 || tag === 11 ? flags >> 6 !== 3 : flags >> 6 !== 0;
    if (tag === 0) cmap = offset;
    if (tag === 47) variable = true; // fvar
    offset += transformed ? length() : plain;
  }
  assert.ok(cmap >= 0, `${file} has no cmap`);
  const table = brotliDecompressSync(data.subarray(at, at + data.readUInt32BE(20))).subarray(cmap);
  const found = new Set<number>();
  for (let i = 0; i < table.readUInt16BE(2); i++) {
    const sub = table.readUInt32BE(8 + i * 8);
    if (table.readUInt16BE(sub) !== 4) continue;
    const size = table.readUInt16BE(sub + 6);
    for (let segment = 0; segment < size; segment += 2) {
      const [end, start, delta, range] = [14, 16 + size, 16 + 2 * size, 16 + 3 * size].map((part) =>
        table.readUInt16BE(sub + part + segment));
      for (let code = start; code <= end && code < 0xffff; code++) {
        const glyph = range
          ? table.readUInt16BE(sub + 16 + 3 * size + segment + range + 2 * (code - start))
          : (code + delta) & 0xffff;
        if (glyph) found.add(code);
      }
    }
  }
  return { characters: found, variable };
}

test("each font of a theme has the letters with accents and the curly quotes, so a word has one font", () => {
  const letters = "ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÑÒÓÔÕÖØÙÚÛÜßàáâãäåæçèéêëìíîïñòóôõöøùúûüÿ’‘“”–—";
  const files = new Set(THEME_RECORDS.flatMap((theme) => theme.fonts ?? []).map((font) => font.file));
  assert.ok(files.size > 10);
  for (const file of files) {
    const { characters } = readFont(join(TEMPLATE_ROOT, file));
    const missing = [...letters].filter((letter) => !characters.has(letter.codePointAt(0)!));
    assert.equal(missing.join(""), "", file);
  }
});

test("bold text looks bold: a body font with one weight doesn't claim to have the others", () => {
  for (const theme of THEME_RECORDS) {
    const family = theme.vars["font-body"]?.split(",")[0].replace(/['"]/g, "");
    for (const font of (theme.fonts ?? []).filter((f) => f.family === family)) {
      const [from, to = from] = font.weight.split(" ").map(Number);
      const both = from < 600 && to > 600;
      assert.ok(!both || readFont(join(TEMPLATE_ROOT, font.file)).variable, `${theme.id}: ${font.file} has ${font.weight}`);
    }
  }
});

test("a theme's rules for the menu also reach a folder's title, and not the links in its card", () => {
  const folder = join(TEMPLATE_ROOT, "looks");
  for (const file of readdirSync(folder).filter((name) => name.endsWith(".css"))) {
    // A rule for `nav a` alone gives each link in an open folder the look of the menu (#2945).
    assert.doesNotMatch(readFileSync(join(folder, file), "utf8"), /\bnav (?:> )?a\s*[,{]/, file);
  }
});

test("a theme with the menu at the side keeps a row for the links to a page's translations", () => {
  const folder = join(TEMPLATE_ROOT, "looks");
  let sideMenus = 0;
  for (const file of readdirSync(folder).filter((name) => name.endsWith(".css"))) {
    const css = readFileSync(join(folder, file), "utf8").replace(/\s+/g, " ");
    // The menu's column is as high as the page: the page itself, the owner's card and the rights line.
    if (!/> \.site-header \{ grid-column: 1; grid-row: 1 \/ 4;/.test(css)) continue;
    sideMenus += 1;
    // Without it, the links take the row that stretches, and the menu's column ends too soon (#2947).
    assert.match(
      css,
      /&:has\(> \.language-links\) \{ grid-template-rows: auto 1fr auto auto; > \.site-header \{ grid-row-end: 5;/,
      file,
    );
  }
  assert.ok(sideMenus > 0, "no theme has the menu at the side: remove this test");
});
