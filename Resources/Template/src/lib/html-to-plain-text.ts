import { decodeEntities } from "./entities.ts";
import { withoutFormulas } from "./math.ts";
import { rubyAsText } from "./ruby.ts";

/**
 * Deliberately simple HTML→plain-text extraction for the MCP `fetch_page_content` tool's
 * static-page fallback (#1576) — not a markdown-negotiation-conformant conversion, which is
 * #1247's separate job. Strips `<script>`/`<style>`/`<nav>`/`<header>`/`<footer>` elements
 * (including their content), HTML comments, then every remaining tag, decodes a small set of
 * named/numeric HTML entities, and collapses whitespace.
 */
export function htmlToPlainText(html: string): string {
  const source = withoutFormulas(rubyAsText(html));
  let text = source.text;
  for (const tag of ["script", "style", "nav", "header", "footer"]) {
    text = text.replace(new RegExp(`<${tag}\\b[^>]*>[\\s\\S]*?<\\/${tag}>`, "gi"), " ");
  }
  text = text.replace(/<!--[\s\S]*?-->/g, " ");
  text = text.replace(/<[^>]+>/g, " ");
  text = decodeEntities(text);
  const plain = text
    .replace(/[ \t\f\v]+/g, " ")
    .replace(/\n\s*\n+/g, "\n\n")
    .trim();
  return source.withWords(plain);
}
