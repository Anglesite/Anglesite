/**
 * The PNG copy of a drawing, for the places that take no SVG: link previews, the Fediverse, and some feed
 * readers. Anglesite writes the copy of `/images/stand.svg` as `/images/stand.svg.png` before each publish,
 * in the site's light colors (`DrawingCopies.swift`).
 */
import { existsSync } from "node:fs";
import { join, sep } from "node:path";

/** The address of the drawing's copy, and `path` itself for every other picture, or when there is no copy. */
export function pictureCopy(path: string, siteRoot: string = process.cwd()): string {
  if (!/^\/(?!\/)[^?#\\]+\.svg$/i.test(path)) return path;
  const root = join(siteRoot, "public");
  try {
    const file = join(root, `${decodeURIComponent(path)}.png`);
    return file.startsWith(root + sep) && existsSync(file) ? `${path}.png` : path;
  } catch {
    return path; // a malformed escape
  }
}

/** HTML for a feed, in which each drawing that has a copy is a PNG picture. */
export function withPictureCopies(html: string, siteRoot?: string): string {
  return html.replace(/(<img\b(?:[^>"']|"[^"]*"|'[^']*')*?\ssrc=")([^"]+)"/gi, (_, start: string, src: string) => `${start}${pictureCopy(src, siteRoot)}"`);
}
