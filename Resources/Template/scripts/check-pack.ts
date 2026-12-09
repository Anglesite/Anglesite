// Port-contract lint for theme packs (packs/<id>/), per
// docs/superpowers/specs/2026-07-31-curated-theme-ports-design.md §2.
//
// CLI: npx tsx scripts/check-pack.ts   (exit 1 on any violation; no packs = pass)
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { THEME_RECORDS, type ThemeRecord } from "./themes";
import { contrastRatio, oklchToRgb, parseOpaqueColor, rgbToOklch } from "./a11y-validate";

/** The 12 base custom properties every pack's global.css must declare in :root. */
export const REQUIRED_ROOT_VARS = [
  "--color-primary", "--color-accent", "--color-background", "--color-surface",
  "--color-text", "--color-text-muted", "--font-heading", "--font-body",
  "--spacing-unit", "--radius-sm", "--radius-md", "--radius-lg",
] as const;

/**
 * Optional status colours (#2267): the Callout block's tip and danger borders. A pack may leave them
 * out (the component falls back to the template's values); when it sets one, it must stand out from
 * the pack's surface by WCAG 1.4.11's 3:1 non-text contrast, in each palette that sets it.
 */
export const OPTIONAL_STATUS_VARS = ["--color-success", "--color-danger"] as const;

/** WCAG 1.4.11: non-text contrast for a border that marks something. */
const NON_TEXT_CONTRAST = 3;

/**
 * Each palette in a global.css — every `:root` rule (the base one, and those inside a dark-scheme
 * media query or under a `[data-theme]` selector) — with the custom properties in effect there.
 * A palette inherits whatever it doesn't declare from the first `:root` rule, as the cascade does:
 * so a status colour set only in the light palette is still checked against the dark surface it
 * also lands on.
 */
export function palettes(css: string): Map<string, string>[] {
  const blocks: Map<string, string>[] = [];
  for (const rule of css.replace(/\/\*[\s\S]*?\*\//g, "").matchAll(/([^{}]*)\{([^{}]*)\}/g)) {
    if (!rule[1].includes(":root")) continue;
    const vars = new Map<string, string>();
    // Split on ";" rather than matching "…;", since a rule's last declaration may omit it.
    for (const declaration of rule[2].split(";")) {
      const match = /^\s*(--[\w-]+)\s*:\s*([\s\S]+?)\s*$/.exec(declaration);
      if (match) vars.set(match[1], match[2]);
    }
    if (vars.size > 0) blocks.push(vars);
  }
  const [base] = blocks;
  for (const vars of blocks.slice(1)) {
    for (const [name, value] of base) if (!vars.has(name)) vars.set(name, value);
  }
  return blocks;
}

/** Errors for optional status colours a pack sets but that don't contrast with its surface. */
export function statusColorErrors(css: string): string[] {
  const errors: string[] = [];
  for (const vars of palettes(css)) {
    const surface = parseOpaqueColor(vars.get("--color-surface") ?? "");
    for (const name of OPTIONAL_STATUS_VARS) {
      const value = vars.get(name);
      if (value === undefined) continue;
      const color = parseOpaqueColor(value);
      if (!color || !surface) {
        errors.push(`src/styles/global.css: ${name} (${value}) must be an opaque colour the check can read`);
        continue;
      }
      const ratio = contrastRatio(color, surface);
      if (ratio < NON_TEXT_CONTRAST) {
        errors.push(`src/styles/global.css: ${name} ${value} has ${ratio.toFixed(2)}:1 against --color-surface ${vars.get("--color-surface")}; it needs ${NON_TEXT_CONTRAST}:1`);
      }
    }
  }
  return errors;
}

/**
 * The colours content blocks draw decoration in (#2432) — Steps' circles and line, the note and
 * warning borders of Callout and Badge, the selected tab's bar — each with the brand colour a block
 * falls back to when a site's global.css doesn't set it.
 */
export const DECORATION_VARS = [
  ["--color-primary-ui", "--color-primary"],
  ["--color-accent-ui", "--color-accent"],
] as const;

/** `oklch(from <colour> min(l, N) c h)` or `max(…)`: a colour with its OKLCH lightness clamped. */
const CLAMPED_LIGHTNESS = /^oklch\(\s*from\s+([\s\S]+?)\s+(min|max)\(\s*l\s*,\s*([\d.]+)\s*\)\s+c\s+h\s*\)$/i;

/**
 * A palette value as an opaque colour: a colour `parseOpaqueColor` reads, a `var()` of another of
 * the palette's custom properties, or a clamped-lightness relative colour of either. `undefined`
 * for anything else.
 */
export function resolveColor(vars: Map<string, string>, value: string, depth = 0): ReturnType<typeof parseOpaqueColor> {
  if (depth > 5) return undefined;
  const v = value.trim();
  const ref = /^var\(\s*(--[\w-]+)\s*(?:,\s*([\s\S]*))?\)$/.exec(v);
  if (ref) {
    const next = vars.get(ref[1]) ?? ref[2];
    return next === undefined ? undefined : resolveColor(vars, next, depth + 1);
  }
  const clamp = CLAMPED_LIGHTNESS.exec(v);
  if (clamp) {
    const origin = resolveColor(vars, clamp[1], depth + 1);
    if (!origin) return undefined;
    const [l, c, h] = rgbToOklch(origin);
    const bound = Number(clamp[3]);
    return oklchToRgb(clamp[2].toLowerCase() === "min" ? Math.min(l, bound) : Math.max(l, bound), c, h);
  }
  return parseOpaqueColor(v);
}

/**
 * Errors for block decoration that would fall under 3:1 on the page or a surface in any of a
 * global.css's palettes. A decoration colour the palette doesn't set is its brand colour, as the
 * blocks fall back to; a palette whose colours can't be read is left to the other checks.
 */
export function decorationColorErrors(css: string): string[] {
  const errors = new Set<string>();
  for (const vars of palettes(css)) {
    for (const [name, brand] of DECORATION_VARS) {
      const value = vars.get(name);
      const color = resolveColor(vars, value ?? `var(${brand})`);
      if (!color) {
        if (value !== undefined) errors.add(`src/styles/global.css: ${name} (${value}) must be a colour the check can read`);
        continue;
      }
      const shown = value === undefined ? `${name} (unset, so ${brand} ${vars.get(brand)})` : `${name} (from ${brand} ${vars.get(brand)})`;
      for (const ground of ["--color-background", "--color-surface"]) {
        const fill = resolveColor(vars, vars.get(ground) ?? "");
        if (!fill) continue;
        const ratio = contrastRatio(color, fill);
        if (ratio < NON_TEXT_CONTRAST) {
          errors.add(`src/styles/global.css: ${shown} has ${ratio.toFixed(2)}:1 against ${ground} ${vars.get(ground)}; block decoration needs ${NON_TEXT_CONTRAST}:1`);
        }
      }
    }
  }
  return [...errors];
}

/** Marker anchors required per file, when the pack overrides that file. */
const REQUIRED_MARKERS: Record<string, string[]> = {
  "src/layouts/BaseLayout.astro": [
    "// anglesite:imports", "<!-- anglesite:head-end -->",
    "<!-- anglesite:nav -->", "<!-- anglesite:body-end -->",
  ],
  "src/pages/index.astro": ["// anglesite:imports", "<!-- anglesite:hero-cta -->"],
  "src/layouts/BlogPost.astro": ["// anglesite:imports"],
};

/** HomepageWriter's exact sentinels (Sources/AnglesiteCore/HomepageWriter.swift). */
const HOMEPAGE_SENTINELS = [
  'title="Welcome — Your New Anglesite Business Website"',
  'description="Your business website is ready to set up in Anglesite."',
  "<h1>Welcome</h1>",
  "<p>This site is ready to customize in Anglesite. Open the app to edit your pages, add content, and publish when you're ready.</p>",
];

/** Chassis files a pack forks wholesale and must keep in lockstep, checked by
 * {@link layoutParityErrors} (#2038). */
const LOCKSTEP_LAYOUT = "src/layouts/BaseLayout.astro";

/** The `<head>` … `<!-- anglesite:head-end -->` run of a layout, one trimmed non-blank line per
 * entry, or `undefined` when the layout has no such run. */
export function headLines(layout: string): string[] | undefined {
  // Skip the frontmatter: its doc comments mention `<head>` in prose.
  const template = layout.replace(/^---\n[\s\S]*?\n---\n/, "");
  const start = template.indexOf("<head>");
  const end = template.indexOf("<!-- anglesite:head-end -->");
  if (start < 0 || end < start) return undefined;
  return template
    .slice(start, end)
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line.length > 0);
}

/** The prop names declared in a layout's `interface Props { … }`, or `undefined` without one. */
export function propNames(layout: string): string[] | undefined {
  const block = layout.match(/interface Props \{([\s\S]*?)\n\}/)?.[1];
  if (block === undefined) return undefined;
  return [...block.matchAll(/^ {2}(\w+)\??:/gm)].map((m) => m[1]);
}

/**
 * Lockstep check for a pack's forked BaseLayout (#2038): its `<head>` run must match the
 * chassis's line for line, and it must declare every chassis prop. Body chrome is deliberately
 * not compared — packs wrap `anglesite:nav`, `Hcard` and `Rights` in their own components.
 * Without this, a head-only chassis change (e.g. #2003's Open Graph tags) passes CI while every
 * site on a theme pack silently keeps the old `<head>`.
 */
export function layoutParityErrors(chassis: string, pack: string): string[] {
  const errors: string[] = [];
  const chassisHead = headLines(chassis);
  const packHead = headLines(pack);
  if (chassisHead && packHead) {
    const missing = chassisHead.filter((line) => !packHead.includes(line));
    const extra = packHead.filter((line) => !chassisHead.includes(line));
    for (const line of missing) errors.push(`${LOCKSTEP_LAYOUT}: <head> is missing chassis line ${line}`);
    for (const line of extra) errors.push(`${LOCKSTEP_LAYOUT}: <head> has a line the chassis doesn't: ${line}`);
    if (missing.length === 0 && extra.length === 0 && chassisHead.join("\n") !== packHead.join("\n")) {
      errors.push(`${LOCKSTEP_LAYOUT}: <head> lines are out of order relative to the chassis`);
    }
  }
  const chassisProps = propNames(chassis) ?? [];
  const packProps = propNames(pack) ?? [];
  for (const name of chassisProps.filter((prop) => !packProps.includes(prop))) {
    errors.push(`${LOCKSTEP_LAYOUT}: Props is missing chassis prop ${name}`);
  }
  return errors;
}

/** Dirs that must stay flat (component-canvas resolver assumption). */
const FLAT_DIRS = ["src/components", "src/layouts"];

/** Validate one pack directory against the port contract. Empty array = compliant.
 * `chassisDir` is the template root whose files the pack overrides; when given, a forked
 * BaseLayout is also checked for lockstep with it ({@link layoutParityErrors}). */
export function validatePack(packDir: string, entry: ThemeRecord | undefined, chassisDir?: string): string[] {
  const errors: string[] = [];

  if (!entry) {
    errors.push(`no catalog entry in themes.json has pack="${join(packDir).split("/").pop()}"`);
  } else {
    if (!entry.category) errors.push(`${entry.id}: catalog entry missing category`);
    if (!entry.thumbnail) errors.push(`${entry.id}: catalog entry missing thumbnail`);
    if (!entry.credit?.name || !entry.credit?.url || !entry.credit?.license) {
      errors.push(`${entry.id}: catalog entry missing credit name/url/license`);
    }
  }

  if (!existsSync(join(packDir, "LICENSE"))) errors.push("missing LICENSE");
  if (!existsSync(join(packDir, "thumbnail.png"))) errors.push("missing thumbnail.png");

  for (const [file, markers] of Object.entries(REQUIRED_MARKERS)) {
    const path = join(packDir, file);
    if (!existsSync(path)) continue; // not overridden — base chassis file survives
    const text = readFileSync(path, "utf8");
    for (const marker of markers) {
      if (!text.includes(marker)) errors.push(`${file}: missing marker ${marker}`);
    }
  }

  const packLayout = join(packDir, LOCKSTEP_LAYOUT);
  const chassisLayout = chassisDir ? join(chassisDir, LOCKSTEP_LAYOUT) : undefined;
  if (chassisLayout && existsSync(packLayout) && existsSync(chassisLayout)) {
    errors.push(...layoutParityErrors(readFileSync(chassisLayout, "utf8"), readFileSync(packLayout, "utf8")));
  }

  const indexPath = join(packDir, "src/pages/index.astro");
  if (existsSync(indexPath)) {
    const text = readFileSync(indexPath, "utf8");
    for (const sentinel of HOMEPAGE_SENTINELS) {
      if (!text.includes(sentinel)) {
        errors.push(`src/pages/index.astro: missing HomepageWriter sentinel ${sentinel}`);
      }
    }
  }

  for (const dir of FLAT_DIRS) {
    const path = join(packDir, dir);
    if (!existsSync(path)) continue;
    for (const name of readdirSync(path)) {
      if (statSync(join(path, name)).isDirectory()) {
        errors.push(`${dir}/${name}: subdirectories not allowed (component-canvas resolver assumes flat dirs)`);
      }
    }
  }

  const cssPath = join(packDir, "src/styles/global.css");
  if (existsSync(cssPath)) {
    const css = readFileSync(cssPath, "utf8");
    for (const name of REQUIRED_ROOT_VARS) {
      if (!css.includes(`${name}:`)) errors.push(`src/styles/global.css: missing ${name}`);
    }
    errors.push(...statusColorErrors(css));
    errors.push(...decorationColorErrors(css));
  }

  return errors;
}

// CLI entry: validate every pack in the template's packs/ directory.
if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const templateRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
  const packsRoot = join(templateRoot, "packs");
  if (!existsSync(packsRoot)) {
    console.log("check-pack: no packs/ directory — nothing to check.");
    process.exit(0);
  }
  const packs = readdirSync(packsRoot).filter((name) =>
    statSync(join(packsRoot, name)).isDirectory());
  let failed = false;
  for (const pack of packs) {
    const entry = THEME_RECORDS.find((theme) => theme.pack === pack);
    const errors = validatePack(join(packsRoot, pack), entry, templateRoot);
    if (errors.length > 0) {
      failed = true;
      console.error(`✗ ${pack}`);
      for (const error of errors) console.error(`    ${error}`);
    } else {
      console.log(`✓ ${pack}`);
    }
  }
  // Reverse check: catalog entries pointing at packs that don't exist.
  for (const theme of THEME_RECORDS) {
    if (theme.pack && !packs.includes(theme.pack)) {
      failed = true;
      console.error(`✗ ${theme.id}: catalog pack "${theme.pack}" has no packs/${theme.pack}/ directory`);
    }
  }
  process.exit(failed ? 1 : 0);
}
