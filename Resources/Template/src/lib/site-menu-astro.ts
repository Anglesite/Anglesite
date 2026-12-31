/** Where the entries of the navigation menu come from. The rules are in `site-menu.ts`. */
import { getCollection, type CollectionKey } from "astro:content";
import { readConfig } from "../../scripts/config";
import { parseMenu, settingsMenu, type MenuEntry } from "./site-menu.ts";
import { hasPage } from "./site-pages.ts";

// Each file is optional: a site gets `menu.json` when its owner changes the menu, and a site from an
// earlier version of Anglesite has no `first-links.json`.
const files = import.meta.glob<{ default: unknown }>("../data/{menu,first-links}.json", { eager: true });

/** The menu that the owner made (`src/data/menu.json`), or `undefined`. */
export const ownMenu: MenuEntry[] | undefined = parseMenu(files["../data/menu.json"]?.default);

interface FirstLink {
  path: string;
  label: string;
  needs?: CollectionKey;
}

/** Whether the header of the page asks for the menu. An older site's header doesn't know the file. */
let headerHasMenu = false;

/**
 * The menu in the page header: the owner's own, or the links to the site's first pages
 * (`src/data/first-links.json`; an EmDash site and a theme pack have their own). Only a first page
 * that the site has gets its link: the timeline comes with the first notes and photos, and the owner
 * can delete each page. A link that `needs` a collection comes with its first published entry.
 *
 * A site with the older `MENU_ITEM_` settings gets nothing here, because `Nav.astro` shows those.
 */
export async function headerMenu(own: MenuEntry[] | undefined = ownMenu): Promise<MenuEntry[]> {
  headerHasMenu = true;
  if (own) return own;
  if (settingsMenu(readConfig).length > 0) return [];
  const links: MenuEntry[] = [];
  for (const { path, label, needs } of (files["../data/first-links.json"]?.default ?? []) as FirstLink[]) {
    if (!hasPage(path)) continue;
    if (needs && (await getCollection(needs, ({ data }) => !("draft" in data && data.draft))).length === 0) continue;
    links.push({ path, label });
  }
  return links;
}

/**
 * The menu at the place where the older settings' menu is (`Nav.astro`): the links of the settings, or
 * the owner's own menu when the header doesn't show it. The header runs first, because this place is in it.
 */
export function navMenu(settings: MenuEntry[], own: MenuEntry[] | undefined = ownMenu): MenuEntry[] {
  if (!own) return settings;
  return headerHasMenu ? [] : own;
}
