import { existsSync, readdirSync } from "node:fs";
import { join } from "node:path";

/**
 * Which pages this site has, for a link to a page that a site can be without. A new site starts
 * with a few pages, and Anglesite adds the others when the site has content for them
 * (`docs/specs/2026-12-28-new-site-default-pages-decision.md`), so a layout or a theme that links
 * to one of those asks here first.
 */

const EXTENSIONS = ["astro", "md", "mdx", "html", "ts", "js"];

/**
 * The site's pages as they were when the server bundle was built, one route to a line: a Worker
 * that renders on request has no site files to look at. An EmDash site's Astro config defines it,
 * like `__ANGLESITE_SITE_CONFIG__` (`scripts/config.ts`); anywhere else it is undefined.
 */
declare const __ANGLESITE_PAGES__: string | undefined;

/** Whether the site has a page at `route`, for example `/tags/` or `/blogroll.opml`. */
export function hasPage(route: string, root: string = process.cwd()): boolean {
  const name = route.replace(/^\/+|\/+$/g, "");
  const pages = join(root, "src", "pages");
  if (!existsSync(pages)) {
    return typeof __ANGLESITE_PAGES__ === "string" && __ANGLESITE_PAGES__.split("\n").includes(name);
  }
  return EXTENSIONS.some((ext) => existsSync(join(pages, `${name}.${ext}`)) || existsSync(join(pages, name, `index.${ext}`)));
}

/** Every page at the top of the site and in its first level of folders, as {@link hasPage} names them. */
export function sitePageNames(root: string = process.cwd()): string[] {
  const pages = join(root, "src", "pages");
  if (!existsSync(pages)) return [];
  const names = new Set<string>();
  for (const entry of readdirSync(pages, { withFileTypes: true })) {
    if (entry.name.startsWith("_") || entry.name.startsWith("[")) continue;
    const name = entry.isDirectory() ? entry.name : entry.name.replace(/\.[^.]+$/, "");
    if (hasPage(name, root)) names.add(name);
  }
  return [...names].sort();
}
