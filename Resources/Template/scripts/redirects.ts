import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { AstroIntegration } from "astro";

export interface RedirectEntry {
  source: string;
  destination: string;
  code: 301 | 302;
}

/// Returns `true` if `entry` has the shape `readRedirects` requires: `source`/`destination` are
/// non-empty strings, `source` starts with `/`, and `code` is exactly `301` or `302`.
function isValidRedirectEntry(entry: unknown): entry is RedirectEntry {
  if (typeof entry !== "object" || entry === null) return false;
  const e = entry as Record<string, unknown>;
  return (
    typeof e.source === "string" &&
    e.source.length > 0 &&
    e.source.startsWith("/") &&
    typeof e.destination === "string" &&
    e.destination.length > 0 &&
    (e.code === 301 || e.code === 302)
  );
}

/// Reads `redirects.json` from the site root. Returns `[]` if the file is missing entirely — a
/// site with no redirects yet is the normal, silent case. If the file is present but fails to
/// parse (hand-edited, or left mid-merge-conflict), or if it parses but individual entries are
/// malformed, this warns via `console.warn` (surfaced in Astro's build/dev logs) so the site
/// owner notices, while still returning a best-effort result so the build never hard-fails —
/// malformed individual entries are dropped rather than propagated to Astro's own `redirects`
/// config, which throws on an invalid entry shape.
export function readRedirects(siteRoot: string): RedirectEntry[] {
  const path = resolve(siteRoot, "redirects.json");
  let raw: string;
  try {
    raw = readFileSync(path, "utf-8");
  } catch {
    return [];
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    console.warn(`[anglesite-redirects] redirects.json exists but is not valid JSON: ${err}`);
    return [];
  }

  if (!Array.isArray(parsed)) {
    console.warn("[anglesite-redirects] redirects.json must contain a JSON array; ignoring its contents.");
    return [];
  }

  const valid = parsed.filter(isValidRedirectEntry);
  const droppedCount = parsed.length - valid.length;
  if (droppedCount > 0) {
    console.warn(
      `[anglesite-redirects] dropped ${droppedCount} malformed redirect ${droppedCount === 1 ? "entry" : "entries"} from redirects.json.`,
    );
  }
  return valid;
}

/// The most rules Cloudflare takes in one `_redirects` file: single addresses, and patterns.
/// See https://developers.cloudflare.com/workers/static-assets/redirects/
const MAX_SINGLE_RULES = 2000;
const MAX_PATTERN_RULES = 100;

/// Returns `true` when `source` stands for more than one address, with `*` or a `:name`.
export function isPattern(source: string): boolean {
  return /\*|:[A-Za-z]/.test(source);
}

/// The addresses that `source` stands for, with and without the last slash. A `*` is any text, and a
/// `:name` is one part of the address.
export function addressesOf(source: string): RegExp {
  const parts = source.replace(/\/$/, "").split(/(\*|:[A-Za-z]\w*)/);
  const text = parts.map((part, i) => (i % 2 === 0 ? part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") : part === "*" ? ".*" : "[^/]+"));
  return new RegExp(`^${text.join("")}/?$`);
}

/// Cloudflare's `_redirects` plain-text format: one `source destination code` line per
/// entry, trailing newline. Single addresses go first, because Cloudflare counts each line after a
/// pattern as a pattern. Cloudflare matches the last slash exactly, so a pattern has a line with and
/// one without. A single address that a pattern fits too has both lines as well, or the pattern would
/// take the other form to the wrong page. Those go before the rest: over the limit, only an address
/// that no pattern fits still has the page that Astro writes for it.
export function buildCloudflareRedirectsFile(entries: RedirectEntry[]): string {
  const line = (source: string, e: RedirectEntry) => `${source} ${e.destination} ${e.code}`;
  const bothForms = (e: RedirectEntry) => [line(e.source.replace(/\/?$/, "/"), e), line(e.source.replace(/\/$/, ""), e)];
  const singleEntries = entries.filter((e) => !isPattern(e.source));
  const patternEntries = entries.filter((e) => isPattern(e.source));
  const expressions = patternEntries.map((e) => addressesOf(e.source));
  const sources = new Set(singleEntries.map((e) => e.source));
  const inPattern: string[] = [];
  const others: string[] = [];
  for (const e of singleEntries) {
    const otherForm = e.source.endsWith("/") ? e.source.slice(0, -1) : `${e.source}/`;
    if (!expressions.some((expression) => expression.test(e.source))) others.push(line(e.source, e));
    else if (e.source === "/" || sources.has(otherForm)) inPattern.push(line(e.source, e));
    else inPattern.push(...bothForms(e));
  }
  const single = [...inPattern, ...others];
  const patterns = patternEntries.flatMap((e) => (e.source.endsWith("*") ? [line(e.source, e)] : bothForms(e)));
  if (patterns.length > MAX_PATTERN_RULES) {
    console.warn(
      `[anglesite-redirects] Cloudflare takes ${MAX_PATTERN_RULES} patterns, and redirects.json has ${patterns.length}. The last ones have no effect.`,
    );
  }
  const lines = [...single.slice(0, MAX_SINGLE_RULES), ...patterns.slice(0, MAX_PATTERN_RULES)];
  return lines.length === 0 ? "" : lines.join("\n") + "\n";
}

/// Astro's `redirects` config shape: a map of source path to `{ status, destination }`. Astro can't
/// write a page for a pattern.
export function toAstroRedirectsConfig(entries: RedirectEntry[]): Record<string, { status: 301 | 302; destination: string }> {
  const config: Record<string, { status: 301 | 302; destination: string }> = {};
  for (const e of entries) {
    if (isPattern(e.source)) continue;
    config[e.source] = { status: e.code, destination: e.destination };
  }
  return config;
}

/// Wires `redirects.json` into both the dev-server preview (Astro's own `redirects` config, via
/// `astro:config:setup`) and the production Cloudflare Pages output (a generated `dist/_redirects`
/// file, via `astro:build:done` — Astro's static output has no adapter here, so its own
/// `redirects` config only emits HTML meta-refresh pages, not real HTTP redirects; `_redirects`
/// is what Cloudflare Pages actually serves).
export default function redirects(): AstroIntegration {
  // Captured from `astro:config:setup`, which Astro guarantees runs before `astro:build:done`.
  // Reused there instead of re-deriving the site root from the output `dir` (fragile: it assumed
  // `outDir` always ends in a literal "dist").
  let siteRoot: string | undefined;

  return {
    name: "anglesite-redirects",
    hooks: {
      "astro:config:setup": ({ config, updateConfig }) => {
        siteRoot = fileURLToPath(config.root);
        const entries = readRedirects(siteRoot);
        if (entries.length === 0) return;
        updateConfig({ redirects: toAstroRedirectsConfig(entries) });
      },
      "astro:build:done": ({ dir }) => {
        if (!siteRoot) return;
        const entries = readRedirects(siteRoot);
        if (entries.length === 0) return;
        writeFileSync(resolve(fileURLToPath(dir), "_redirects"), buildCloudflareRedirectsFile(entries));
      },
    },
  };
}
