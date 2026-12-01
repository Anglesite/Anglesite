/**
 * Mermaid source → a self-contained inline SVG, at build time (#2219). Uses `beautiful-mermaid`
 * (approved on #2219 for exactly this): pure TypeScript, no browser, no DOM, so a site build needs
 * no headless Chromium and visitors get no diagram JavaScript.
 *
 * The library's SVG is made safe to put inline in a page:
 * - Its `<style>` `@import`s Google Fonts. Those lines are removed, so a visitor's browser never
 *   contacts a third party (the site's CSP would block them anyway). Text uses the theme's
 *   `--font-body`, monospace text the system monospace font.
 * - Its rules use bare `svg` and `text` selectors, which an inline `<style>` would apply to the
 *   whole page. Every rule is nested under the diagram's own id, so it styles that diagram only.
 * - Colours come from the theme (`--color-background` / `--color-text`, and `--color-text-muted`
 *   for small labels, which the library would otherwise mix down to below AA contrast), so a
 *   diagram follows the theme and its light/dark switch with no second render.
 * - As a last guard, output whose markup holds anything that could run or fetch — a `<script>`, an
 *   `on…` attribute, `<foreignObject>`, an `@import` or an external URL — is refused rather than
 *   published. (Labels are escaped by the library; this catches a regression in a future version.)
 *
 * Only the diagram types the library supports render: flowchart, state, sequence, class, ER and
 * XY chart. Anything else (pie, Gantt, mindmap, …) or a syntax error comes back as an error, and
 * the caller shows the source instead.
 */
import { renderMermaidSVG } from "beautiful-mermaid";
import { checkInlineHandlers, checkInlineScripts, inlineAttributePolicy, inlineScriptPolicy } from "../../scripts/gate-checks.ts";

export type DiagramResult = { svg: string } | { error: string };

/** A policy that runs no inline script at all: the strictest a site can have. */
const NO_INLINE = "script-src 'self'";

/**
 * Why the rendered SVG can't go into a page, or `undefined` when it can. Markup is checked as
 * markup — label text is escaped by the library, and text that merely reads "onerror=" is harmless
 * — using the same quote-aware scans the deploy gate runs (#2228, #2232).
 */
export function unsafeDiagramMarkup(svg: string): string | undefined {
  if (checkInlineScripts(svg, "diagram", inlineScriptPolicy(NO_INLINE)).length > 0) return "a script";
  if (checkInlineHandlers(svg, "diagram", inlineAttributePolicy(NO_INLINE)).length > 0) return "an event handler";
  // Text can't hold a raw "<", so these only ever match real tags.
  if (/<foreignObject\b/i.test(svg)) return "a <foreignObject> element";
  if (/<[^<>]*\s(?:xlink:)?(?:href|src)\s*=\s*["']?(?!#)[a-z][a-z0-9+.-]*:/i.test(svg)) return "a link to another address";
  const styles = [
    ...[...svg.matchAll(/<style>([\s\S]*?)<\/style>/g)].map((m) => m[1]),
    ...[...svg.matchAll(/<[^<>]*\sstyle\s*=\s*"([^"]*)"/g)].map((m) => m[1]),
  ].join("\n");
  if (/@import\b/i.test(styles)) return "a stylesheet @import";
  if (/url\(\s*["']?(?!#)[a-z][a-z0-9+.-]*:/i.test(styles)) return "a url() to another address";
  return undefined;
}

/**
 * Renders `source` to an inline SVG whose root element has `id`, or explains why it can't.
 * `id` must be unique on the page: the diagram's styles are scoped to it.
 */
export function renderDiagram(source: string, id: string): DiagramResult {
  const code = source.trim();
  if (code === "") return { error: "The diagram is empty." };
  let raw: string;
  try {
    raw = renderMermaidSVG(code, {
      bg: "var(--color-background)",
      fg: "var(--color-text)",
      transparent: true,
    });
  } catch (error) {
    return { error: error instanceof Error ? error.message : String(error) };
  }

  const svg = prefixIds(raw, id)
    // Give the root <svg> the id the styles are scoped to.
    .replace(/<svg\b/, `<svg id="${id}"`)
    .replace(/<style>([\s\S]*?)<\/style>/g, (_, css: string) => `<style>${scopeStyles(css, id)}</style>`);

  const problem = unsafeDiagramMarkup(svg);
  if (problem) return { error: `The rendered diagram contained ${problem}, so it was not published.` };
  return { svg };
}

/**
 * Prefixes every id inside the SVG with the diagram's own `id`, and the references to them
 * (`url(#…)` in attributes and styles, `href`/`xlink:href="#…"`) to match. The library gives its
 * `<defs>` children fixed ids (`arrowhead`, `seq-arrow`, `cls-inherit`, …), so two diagrams of the
 * same kind on one page would repeat them — invalid HTML, and the second diagram's arrows would
 * point at the first one's markers.
 */
function prefixIds(svg: string, id: string): string {
  const ids = new Set([...svg.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]));
  if (ids.size === 0) return svg;
  const prefixed = (name: string) => (ids.has(name) ? `${id}-${name}` : name);
  return svg
    .replace(/(\sid=")([^"]+)"/g, (_, attr: string, name: string) => `${attr}${prefixed(name)}"`)
    .replace(/url\(\s*(["']?)#([^"')\s]+)\1\s*\)/g, (_, quote: string, name: string) => `url(${quote}#${prefixed(name)}${quote})`)
    .replace(/((?:xlink:)?href=")#([^"]+)"/g, (_, attr: string, name: string) => `${attr}#${prefixed(name)}"`);
}

/** The library's stylesheet with its font imports removed and every rule nested under `#id`. */
function scopeStyles(css: string, id: string): string {
  const body = css
    .replace(/@import\s+url\([^)]*\)\s*;?/g, "")
    // The root `svg { … }` rule becomes the scope's own rule.
    .replace(/(^|\n)(\s*)svg\s*\{/g, "$1$2& {");
  return `#${id} {${body}
  & { --muted: var(--color-text-muted); }
  text { font-family: var(--font-body, system-ui, sans-serif); }
  .mono { font-family: ui-monospace, monospace; }
}`;
}
