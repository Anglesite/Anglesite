/**
 * Puts the drawings of the built pages into the page itself, so they have the theme's colors.
 *
 * In a post a drawing is a usual picture, `![What it shows](/images/stand.svg)`, and Astro makes an
 * `<img>` of it. That is right in a feed and in every other program. In a page, this step writes the SVG
 * in its place, when the drawing has a color of the theme. All other pictures stay as they are.
 *
 * It works on the finished pages and not in the Markdown, because Astro keeps the HTML of a post until
 * the post changes: a drawing that the owner changed would stay the old one.
 */
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import type { AstroIntegration } from "astro";
import { type DrawingResult, readDrawing } from "../src/lib/drawing.ts";

/** What an `<img>` can have and still be replaced. Another one could be there for the site's own CSS. */
const REPLACED = new Set(["src", "alt", "title", "loading", "decoding"]);

/** A page with its theme-colored drawings as markup. `read` gives the drawing at an address. */
export function withDrawings(html: string, read: (src: string) => DrawingResult): string {
  // A tag in a comment, a script or a code sample isn't a picture, so these are passed over whole.
  return html.replace(/<!--[\s\S]*?-->|<(script|style|textarea|template)\b[\s\S]*?<\/\1\s*>|<img((?:\s+[\w:-]+(?:\s*=\s*(?:"[^"]*"|'[^']*'))?)*)\s*\/?>/gi, (tag: string, _: string | undefined, attributes: string | undefined) => {
    if (attributes === undefined) return tag;
    const values = new Map([...attributes.matchAll(/([\w:-]+)(?:\s*=\s*("[^"]*"|'[^']*'))?/g)].map(([, name, value = '""']) => [name.toLowerCase(), value.slice(1, -1)]));
    const src = values.get("src") ?? "";
    if (!/^\/[^&?#]+\.svg$/i.test(src) || [...values.keys()].some((name) => !REPLACED.has(name))) return tag;
    const drawing = read(src);
    if ("error" in drawing || !drawing.usesTheme) return tag;
    // These are HTML already. Only a quotation mark that the tag had in single quotes can end them.
    const attribute = (name: string, value: string) => ` ${name}="${value.replaceAll('"', "&quot;")}"`;
    const alt = values.get("alt");
    const name = alt === undefined ? ' role="img"' : alt.trim() === "" ? ' aria-hidden="true"' : ` role="img"${attribute("aria-label", alt)}`;
    return `<span class="drawing"${name}${values.get("title") ? attribute("title", values.get("title") ?? "") : ""}>${drawing.svg}</span>`;
  });
}

/** Changes each page in `dist`. A page that can't be read or written keeps its pictures. */
export function patchPages(dist: string): void {
  // The files that were built, and not the ones in `public/`, which could be newer.
  const drawings = new Map<string, DrawingResult>();
  const read = (src: string) => {
    const drawing = drawings.get(src) ?? readDrawing(src, dist);
    drawings.set(src, drawing);
    return drawing;
  };
  for (const entry of readdirSync(dist, { withFileTypes: true, recursive: true })) {
    if (!entry.isFile() || !entry.name.endsWith(".html")) continue;
    const file = join(entry.parentPath, entry.name);
    try {
      const html = readFileSync(file, "utf-8");
      if (!html.includes(".svg")) continue;
      const patched = withDrawings(html, read);
      if (patched !== html) writeFileSync(file, patched);
    } catch (error) {
      console.warn(`[page-drawings] ${file} keeps its drawings as pictures: ${error}`);
    }
  }
}

export default function pageDrawings(): AstroIntegration {
  return {
    name: "anglesite-page-drawings",
    hooks: { "astro:build:done": ({ dir }) => patchPages(fileURLToPath(dir).replace(/[\\/]$/, "")) },
  };
}
