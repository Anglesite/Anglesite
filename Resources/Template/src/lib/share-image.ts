/**
 * The picture a page can offer as its share image (`og:image`) when it names none (#1995).
 *
 * A blog post or an article has no field for a share image, and an owner who puts a photo at the
 * top of a page expects to see that photo when someone shares the link. So the first picture of
 * the page's own that is big enough for a large link card is used. A smaller one is passed over:
 * networks blur it or crop it to a thumbnail, and `scripts/seo-audit.ts` would then ask the owner
 * to replace a picture they never chose for this.
 *
 * Only pictures written in the page itself and stored under `public/` count: a picture on another
 * site isn't the owner's to share, and one inside a component belongs to the component. The Drawing
 * block counts too, because its file is the owner's. Its PNG copy is what the networks get. Reads
 * files at build time only. Where there is no site folder (a page rendered on request) nothing is
 * found, and the page has no share image, as before.
 */
import { readFileSync } from "node:fs";
import { join, sep } from "node:path";
import { fillsShareCard, imageSize } from "../../scripts/image-size.ts";
import { pictureCopy } from "./drawing-copy.ts";

/** The kinds of file under `src/pages/` that hold a page of the owner's. */
export type PageExtension = ".astro" | ".md" | ".mdx";

/** Markup that is quoted or commented out: fenced code, inline code (within a paragraph), comments. */
const NOT_SHOWN =
  /^[ \t]*(`{3,}(?=[^`\n]*\n)|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]*\1[^\n]*$|(?![\s\S]))|(`+)(?!`)(?:(?!\n[ \t]*\n)[\s\S])*?[^`]\2(?!`)|<!--[\s\S]*?-->|\{\/\*[\s\S]*?\*\/\}/gm;
/** The frontmatter or component script, which isn't part of what the page shows. */
const FRONTMATTER = /^\uFEFF?\s*---[^\n]*\n[\s\S]*?\n---[ \t]*(?:\n|$)/;
/**
 * A Markdown image, or the `src` of an `<img>` (or Astro's `<Image>`) with a literal value. Alt
 * text may hold escaped or paired brackets, and a path paired parentheses or, inside `<>`, spaces.
 */
const PICTURE =
  /!\[(?:\\.|\[[^[\]]*\]|[^[\]\\])*\]\(\s*(?:<([^<>\n]+)>|((?:[^\s()<>]|\([^\s()]*\))+))|<(?:img|image|drawing)\b(?:[^>"']|"[^"]*"|'[^']*')*?\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)')/gi;

/**
 * The first picture in `source` (Markdown, HTML or Astro markup) that is big enough to share, as
 * the root-relative path it is written with. `undefined` when there is none.
 */
export function shareImageIn(source: string | undefined, siteRoot: string = process.cwd()): string | undefined {
  if (!source) return undefined;
  const shown = source.replace(FRONTMATTER, "").replace(NOT_SHOWN, " ");
  for (const match of shown.matchAll(PICTURE)) {
    const path = match[1] ?? match[2] ?? match[3] ?? match[4];
    const picture = path && pictureCopy(path, siteRoot);
    if (picture && isShareable(picture, siteRoot)) return picture;
  }
  return undefined;
}

/**
 * The share image for the page at `pathname` (`/about/`), from the page's own file under
 * `src/pages/`. `undefined` for a page made from a collection, which has no file of its own.
 */
export function pageShareImage(
  pathname: string,
  siteRoot: string = process.cwd(),
  extensions: readonly PageExtension[] = [".astro", ".md", ".mdx"],
): string | undefined {
  const pages = join(siteRoot, "src", "pages");
  const route = decoded(pathname)?.replace(/(?:\/index)?\.html$/, "").replace(/^\/+|\/+$/g, "");
  if (route === undefined) return undefined;
  for (const extension of extensions) {
    for (const name of route === "" ? ["index"] : [route, `${route}/index`]) {
      const file = join(pages, name + extension);
      const source = file.startsWith(pages + sep) ? contents(file) : undefined;
      if (source) return shareImageIn(source.toString("utf-8"), siteRoot);
    }
  }
  return undefined;
}

/** Whether `path` names a picture under `public/` that fills a large card. */
function isShareable(path: string, siteRoot: string): boolean {
  if (!path.startsWith("/") || path.startsWith("//")) return false;
  const name = decoded(path.replace(/[?#].*$/, ""));
  if (name === undefined) return false;
  const root = join(siteRoot, "public");
  const file = join(root, name);
  const bytes = file.startsWith(root + sep) ? contents(file) : undefined;
  const size = bytes ? imageSize(bytes) : null;
  return size !== null && fillsShareCard(size);
}

/** `path` without its percent escapes, or `undefined` when they are malformed. */
function decoded(path: string): string | undefined {
  try {
    return decodeURIComponent(path);
  } catch {
    return undefined;
  }
}

/** The file's bytes, or `undefined` when there is no such file (or no file system). */
function contents(file: string): Buffer | undefined {
  try {
    return readFileSync(file);
  } catch {
    return undefined;
  }
}
