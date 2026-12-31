#!/usr/bin/env npx tsx
/**
 * Makes a built site work in a folder of a domain, such as `https://owner.github.io/shop/`.
 *
 * The template's addresses start at the domain's root (`/about/`, `/_astro/look.css`), so in a
 * folder they lead out of the site. This rewrites them in `dist/` relative to the file that has
 * them: on the page `/about/`, `/blog/` becomes `../blog/`. The same files then work at a domain's
 * root and in every folder.
 *
 * A build for a domain's root doesn't run it, and stays as it is. One of its files can be served at
 * the address of another (a variant of an A/B test, the page for a visitor with no connection), and
 * there a relative address is wrong.
 *
 * It rewrites the addresses in HTML (attributes, inline styles, the page that forwards an old
 * address), in stylesheets and in the web app manifest. These stay as they are:
 *
 * - Whole addresses: canonical links, share pictures, feeds and the sitemap name the published site.
 * - Addresses in scripts. Those of the template need the site's Worker (`/inbox`), which only a
 *   domain's root has. Search is the exception: its own setting tells it where its index is.
 *
 * A host shows `404.html` at whatever address the visitor asked for, so nothing can be relative to
 * it. Its links need the folder's own address, which `--base` gives. Without it they stay.
 *
 * Usage, after `npm run build`:
 *   tsx scripts/relative-links.ts [--base /folder/] [dist]
 *
 * Exit codes: 0 done, 2 no built pages or a wrong argument.
 */

import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { walkFiles } from "./broken-links";
import { publicDirectoryFor } from "./build-output";

/** Attributes whose value is one address, on any element. */
const ADDRESS_ATTRIBUTES = new Set(["href", "src", "action", "formaction", "poster", "cite", "xlink:href"]);
const SRCSET_ATTRIBUTES = new Set(["srcset", "imagesrcset"]);
/** Members of a web app manifest whose value is an address. */
const MANIFEST_MEMBERS = new Set(["start_url", "scope", "src", "url", "action"]);

/** A comment, an element whose content isn't markup, or a tag. Only the last two have addresses. */
const MARKUP = /<!--[\s\S]*?-->|(<(script|style|textarea|title)\b(?:"[^"]*"|'[^']*'|[^'">])*>)([\s\S]*?)(<\/\2\s*>)|<[a-zA-Z](?:"[^"]*"|'[^']*'|[^'">])*>/gi;
const TAG_NAME = /^<([^\s/>]+)/;
const ATTRIBUTE = /(\s)([^\s"'<>/=]+)(\s*=\s*)("[^"]*"|'[^']*'|[^\s"'=<>`]+)/g;
const CSS_ADDRESS = /(url\(\s*(?:["']|&quot;|&#3[49];)?|@import\s+["'])\/(?!\/)/gi;

/**
 * What replaces the `/` at the start of an address in the file at `path`, which is relative to the
 * built site: `./` for a file at its root, `../../` two folders down. Never an empty text, because
 * `/a:b` would become `a:b`, an address with the scheme `a`.
 */
export function rootPrefix(path: string): string {
  return "../".repeat(path.split("/").length - 1) || "./";
}

/** `address` with `prefix` in place of its first `/`. Any address that isn't from the root stays. */
function rebase(address: string, prefix: string): string {
  return /^\/(?!\/)/.test(address) ? prefix + address.slice(1) : address;
}

/** The stylesheet `css` with each address from the root starting with `prefix`. */
export function rewriteCSS(css: string, prefix: string): string {
  return css.replace(CSS_ADDRESS, `$1${prefix}`);
}

function rewriteTag(tag: string, prefix: string): string {
  const element = TAG_NAME.exec(tag)?.[1].toLowerCase() ?? "";
  return tag.replace(ATTRIBUTE, (all: string, space: string, name: string, equals: string, quoted: string) => {
    const quote = /^["']/.test(quoted) ? quoted[0] : "";
    const value = quote ? quoted.slice(1, -1) : quoted;
    const attribute = name.toLowerCase();
    let rewritten = value;
    if (ADDRESS_ATTRIBUTES.has(attribute) || (element === "object" && attribute === "data")) {
      rewritten = rebase(value, prefix);
    } else if (SRCSET_ATTRIBUTES.has(attribute)) {
      rewritten = value.replace(/(^\s*|,\s*)\/(?!\/)/g, `$1${prefix}`);
    } else if (attribute === "style") {
      rewritten = rewriteCSS(value, prefix);
    } else if (element === "meta" && attribute === "content") {
      rewritten = value.replace(/^(\s*\d+\s*;\s*url=\s*)\/(?!\/)/i, `$1${prefix}`);
    } else if (element === "data" && attribute === "value" && /\sclass\s*=\s*["'](?:[^"']*\s)?u-/i.test(tag)) {
      // A microformats address that no visitor sees.
      rewritten = rebase(value, prefix);
    } else if (element === "pagefind-config" && attribute === "bundle-path") {
      rewritten = value === "/pagefind/" ? "./" : value;
    }
    return rewritten === value ? all : `${space}${name}${equals}${quote}${rewritten}${quote}`;
  });
}

/** The page `html` with each address from the root starting with `prefix`. */
export function rewriteHTML(html: string, prefix: string): string {
  // Pagefind looks for its index in `/pagefind/` unless a page says where it is. Its script loads
  // the index relative to itself, and both are in the same folder.
  let needsSearchPath = !/<pagefind-config\b/i.test(html);
  return html.replace(MARKUP, (markup: string, opening?: string, name?: string, content?: string, closing?: string) => {
    if (markup.startsWith("<!--")) return markup;
    if (opening !== undefined) {
      const isStyle = name?.toLowerCase() === "style";
      return rewriteTag(opening, prefix) + (isStyle ? rewriteCSS(content ?? "", prefix) : content) + closing;
    }
    const tag = rewriteTag(markup, prefix);
    if (!needsSearchPath || !/^<pagefind-/i.test(tag)) return tag;
    needsSearchPath = false;
    return `<pagefind-config bundle-path="./"></pagefind-config>${tag}`;
  });
}

/** The web app manifest `text` with each address from the root starting with `prefix`. */
export function rewriteManifest(text: string, prefix: string): string {
  try {
    return JSON.stringify(JSON.parse(text, (key, value: unknown) =>
      typeof value === "string" && MANIFEST_MEMBERS.has(key) ? rebase(value, prefix) : value));
  } catch {
    // Not JSON. No browser reads it either.
    return text;
  }
}

/**
 * Rewrites the built site in `directory`.
 *
 * @param base The folder's own address, `/shop/`, for the page that says an address isn't there.
 * @returns How many files changed.
 */
export function makeLinksRelative(directory: string, base?: string): number {
  let changed = 0;
  for (const path of walkFiles(directory)) {
    const prefix = path === "404.html" ? base : rootPrefix(path);
    if (prefix === undefined) continue;
    const rewrite = path.endsWith(".html") ? rewriteHTML
      : path.endsWith(".css") ? rewriteCSS
      : path.endsWith(".webmanifest") ? rewriteManifest
      : undefined;
    if (!rewrite) continue;
    const file = join(directory, path);
    const text = readFileSync(file, "utf8");
    const rewritten = rewrite(text, prefix);
    if (rewritten === text) continue;
    writeFileSync(file, rewritten);
    changed += 1;
  }
  return changed;
}

/** Runs the command line `args`, and returns its exit code. */
export function main(args: string[], root: string): number {
  const rest = [...args];
  let base: string | undefined;
  const flag = rest.indexOf("--base");
  if (flag !== -1) {
    base = rest.splice(flag, 2)[1];
    // It goes into an attribute as it is, so only the characters of a plain folder name.
    if (!base || !/^\/(?:[\w.~-]+\/)*$/.test(base)) {
      console.error("relative-links: --base needs the folder's address, with a / at both ends, such as /shop/");
      return 2;
    }
  }
  const directory = resolve(root, publicDirectoryFor(rest[0], root));
  if (!existsSync(join(directory, "index.html"))) {
    console.error(`relative-links: no built pages in ${directory}. Run \`npm run build\` first.`);
    return 2;
  }
  console.log(`relative-links: ${makeLinksRelative(directory, base)} files changed`);
  return 0;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  process.exitCode = main(process.argv.slice(2), process.cwd());
}
