/**
 * An SVG file of the site → markup that can go into a page, so the drawing has the theme's colors, in
 * light and in dark, and its words can be found in a search.
 *
 * A file can come from another program, or into the site's folder without the app. In a page, an SVG can
 * run code, and its styles and ids are the page's. So only a drawing that is made of shapes and text goes
 * in: everything in it must be on the two lists below, and the markup is written new from what was read.
 * Any other file comes back with the reason, and the caller shows it with `<img>`, where a browser runs
 * nothing and keeps its styles apart.
 *
 * A part with a color of the theme has a class for it (`f-primary`, `s-text`), which the app's drawing
 * editor writes, and a plain color for every other program.
 */
import { readFileSync, statSync } from "node:fs";
import { join, sep } from "node:path";
import { escapeHTML } from "./embed-card.ts";

export interface PageDrawing {
  svg: string;
  /** Whether a part has a color of the theme. Only then does a page show it differently than `<img>`. */
  usesTheme: boolean;
  /** All of its words. */
  words: string;
}
export type DrawingResult = PageDrawing | { error: string };

/** A larger drawing is its own file, which a browser keeps for the next page. */
const MAX_BYTES = 200_000;

const ELEMENTS = new Set(["svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan"]);

const ATTRIBUTES = new Set([
  "viewBox", "preserveAspectRatio", "width", "height", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "dx", "dy",
  "d", "points", "pathLength", "transform", "rotate", "textLength", "lengthAdjust",
  "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap", "stroke-linejoin",
  "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "opacity", "color", "display", "visibility", "paint-order", "vector-effect",
  "font-family", "font-size", "font-weight", "font-style", "font-variant", "font-stretch", "letter-spacing", "word-spacing",
  "text-anchor", "text-decoration", "dominant-baseline", "baseline-shift", "alignment-baseline", "writing-mode", "text-rendering", "shape-rendering",
]);

/** They change nothing in a page: the class of a theme color is read before this. */
const LEFT_OUT = /^(?:xmlns|version|baseProfile|class|data-[\w.-]+|xml:space)$|^xmlns:|^(?:inkscape|sodipodi|sketch|serif):/;

/** The one style that the drawing editor writes: the theme's dark colors, for `<img>`. */
const EDITOR_STYLE = /^@media \(prefers-color-scheme:dark\)\{(?:\.[fs]-[a-z]+\{(?:fill|stroke):#[0-9a-f]{6}\})*\}$/;

const ROLES = new Set(["text", "primary", "accent", "surface", "background"]);

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };

/** The text without its entities, or `undefined` for one that XML doesn't know. */
function plain(text: string): string | undefined {
  let known = true;
  const result = text.replace(/&([^;&]*)(;?)/g, (_, name: string, end: string) => {
    const code = /^#x[0-9a-f]{1,6}$/i.test(name) ? parseInt(name.slice(2), 16) : /^#\d{1,7}$/.test(name) ? Number(name.slice(1)) : undefined;
    const character = code === undefined ? (Object.hasOwn(ENTITIES, name) ? ENTITIES[name] : undefined) : code >= 0x20 && code <= 0x10ffff ? String.fromCodePoint(code) : code === 9 || code === 10 || code === 13 ? " " : undefined;
    if (end === "" || character === undefined) known = false;
    return character ?? "";
  });
  return known ? result : undefined;
}

/** The markup for a page, from a file's text. */
export function drawingForPage(source: string): DrawingResult {
  const opened: string[] = [];
  let svg = "";
  let usesTheme = false;
  let finished = false;
  const lines: string[] = [];
  // What is in these isn't drawn: the description is the caller's `aria-label`.
  let skipped: { name: string; text: string } | undefined;
  const text = source.replace(/^\uFEFF/, "");
  const refuse = (error: string): DrawingResult => ({ error });

  // One piece at a time, each from where the last one ended: text that no rule fits ends the reading.
  const piece = /<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<!DOCTYPE[^[\]<>]*>|<!\[CDATA\[(?<data>[\s\S]*?)\]\]>|<\/(?<end>[\w:.-]+)\s*>|<(?<start>[A-Za-z][\w:.-]*)(?<attributes>(?:\s+[A-Za-z_][\w:.-]*\s*=\s*(?:"[^"<]*"|'[^'<]*'))*)\s*(?<closed>\/?)>|(?<text>[^<]+)/gy;
  while (piece.lastIndex < text.length) {
    const match = piece.exec(text);
    if (!match) return refuse("a mistake in the file");
    const { data, end, start, attributes = "", closed } = match.groups ?? {};
    if (data !== undefined || match.groups?.text !== undefined) {
      const words = data ?? plain(match.groups?.text ?? "");
      if (words === undefined) return refuse("a mistake in the file");
      if (skipped) skipped.text += words;
      else if (opened.length > 0) {
        svg += escapeHTML(words);
        lines.push(words);
      }
      else if (words.trim() !== "") return refuse("a mistake in the file");
      continue;
    }
    if (end !== undefined) {
      if (opened.pop() !== end) return refuse("a mistake in the file");
      if (skipped === undefined) svg += `</${end}>`;
      else if (skipped.name === end) {
        if (end === "style" && !EDITOR_STYLE.test(skipped.text.trim())) return refuse("styles of its own");
        skipped = undefined;
      }
      if (opened.length === 0) finished = true;
      continue;
    }
    if (start === undefined) continue; // a comment, the XML declaration or the DOCTYPE
    if (finished || (opened.length === 0) !== (start === "svg")) return refuse(finished ? "a mistake in the file" : opened.length === 0 ? "no <svg>" : "an <svg> in it");
    if (skipped) return refuse(`<${start}> in <${skipped.name}>`);
    if (start === "title" || start === "desc" || start === "style") {
      if (start === "style" && attributes.trim() !== "") return refuse("styles of its own");
      if (!closed) {
        opened.push(start);
        skipped = { name: start, text: "" };
      }
      continue;
    }
    if (!ELEMENTS.has(start)) return refuse(`<${start}>`);

    const values = new Map<string, string>();
    for (const [, name, quoted] of attributes.matchAll(/([\w:.-]+)\s*=\s*("[^"]*"|'[^']*')/g)) {
      const value = plain(quoted.slice(1, -1));
      if (value === undefined || values.has(name)) return refuse("a mistake in the file");
      values.set(name, value);
    }
    for (const name of (values.get("class") ?? "").split(/\s+/)) {
      const role = name.slice(2);
      if (!/^[fs]-/.test(name) || !ROLES.has(role)) continue;
      const use = name.startsWith("f-") ? "fill" : "stroke";
      const fixed = values.get(use);
      // A browser puts the theme's color in an attribute too, so the drawing needs no style in the page.
      values.set(use, `var(--color-${role}${fixed && /^#[0-9a-f]{3,8}$/i.test(fixed) ? `, ${fixed}` : ""})`);
      usesTheme = true;
    }
    if (start === "svg") {
      // Some programs give only a size in pixels, and then a narrow screen would show a part of the drawing.
      const size = [values.get("width"), values.get("height")].map((side) => /^\s*([\d.]+)(?:px)?\s*$/.exec(side ?? "")?.[1]);
      if (!values.has("viewBox") && size[0] && size[1]) values.set("viewBox", `0 0 ${size[0]} ${size[1]}`);
    }
    svg += `<${start}`;
    for (const [name, value] of values) {
      if (LEFT_OUT.test(name)) continue;
      if (!ATTRIBUTES.has(name)) return refuse(`the attribute ${name}`);
      if (/url\s*\(|\\|@/i.test(value)) return refuse("a part that is somewhere else");
      svg += ` ${name}="${escapeHTML(value)}"`;
    }
    if (start === "svg") svg += ' style="max-inline-size:100%;block-size:auto"';
    svg += closed ? "/>" : ">";
    if (!closed) opened.push(start);
    else if (opened.length === 0) finished = true;
  }
  return finished ? { svg, usesTheme, words: lines.join(" ").replace(/\s+/g, " ").trim() } : refuse("a mistake in the file");
}

/**
 * What the site's own search reads of a drawing. Pagefind leaves out what is in an `<svg>`, so the words are
 * in an attribute too, and the description comes from its label.
 */
export function searchAttributes(drawing: PageDrawing): Record<string, string> {
  return drawing.words === "" ? { "data-pagefind-index-attrs": "aria-label" } : { "data-pagefind-index-attrs": "aria-label,data-words", "data-words": drawing.words };
}

/** The markup for a page, from the address of a file in the site's `public/` folder. */
export function readDrawing(src: string, publicRoot = join(process.cwd(), "public")): DrawingResult {
  const path = src.replace(/[?#].*$/, "");
  if (!/^\/(?!\/)[^\\\u0000-\u001f]*\.svg$/i.test(path)) return { error: "not an SVG file of this site" };
  try {
    const file = join(publicRoot, decodeURIComponent(path));
    if (!file.startsWith(publicRoot + sep)) return { error: "not an SVG file of this site" };
    if (statSync(file).size > MAX_BYTES) return { error: "a large file" };
    return drawingForPage(readFileSync(file, "utf-8"));
  } catch {
    return { error: "no file with this name" };
  }
}
