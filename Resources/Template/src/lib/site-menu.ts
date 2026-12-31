/**
 * The navigation menu: what `src/data/menu.json` may hold, and which entry is the current page.
 *
 * The file is a list in the order of the menu. An entry is a link, or a folder with links:
 *
 * ```json
 * [
 *   { "label": "News", "path": "/news/" },
 *   { "label": "Visit", "links": [{ "label": "Hours", "path": "/hours/" }] }
 * ]
 * ```
 *
 * A folder has no address of its own, and it holds links only.
 */

export interface MenuLink {
  label: string;
  /** A page of this site (`/hours/`), a place on the page (`#hours`), or a full address. */
  path: string;
}

export interface MenuFolder {
  label: string;
  links: MenuLink[];
}

export type MenuEntry = MenuLink | MenuFolder;

export function isFolder(entry: MenuEntry): entry is MenuFolder {
  return "links" in entry;
}

/** An address that a link in the menu can't have, such as one that starts with `javascript:`. */
const OTHER_SCHEME = /^(?!(?:https?|mailto|tel):)[a-z][a-z\d+.-]*:/i;

const text = (value: unknown): string => (typeof value === "string" ? value.trim() : "");

function links(value: unknown): MenuLink[] {
  return (Array.isArray(value) ? value : []).flatMap((item): MenuLink[] => {
    // The menu has one level, so a folder in a folder gives its links to the outer one.
    if (Array.isArray(item?.links)) return links(item.links);
    const label = text(item?.label);
    const path = text(item?.path);
    return label && path && !OTHER_SCHEME.test(path) ? [{ label, path }] : [];
  });
}

/**
 * The entries of a menu file, or `undefined` when it isn't a list. An entry with no label or with no
 * usable address, and a folder with no links, are left out, so that a half-finished menu never shows
 * a control that does nothing. An empty list is a menu with nothing in it, not a missing file.
 */
export function parseMenu(value: unknown): MenuEntry[] | undefined {
  if (!Array.isArray(value)) return undefined;
  return value.flatMap((item): MenuEntry[] => {
    if (!Array.isArray(item?.links)) return links([item]);
    const label = text(item.label);
    const inside = links(item.links);
    return label && inside.length > 0 ? [{ label, links: inside }] : [];
  });
}

/** The four links of the older `MENU_ITEM_1_LABEL` and `MENU_ITEM_1_PATH` settings in `.site-config`. */
export function settingsMenu(readSetting: (key: string) => string | undefined): MenuLink[] {
  return links([1, 2, 3, 4].map((n) => ({
    label: readSetting(`MENU_ITEM_${n}_LABEL`),
    path: readSetting(`MENU_ITEM_${n}_PATH`),
  })));
}

/**
 * The `aria-current` of a link: `page` for this page, `true` for the part of the site that this page
 * is in. `/blog` and `/blog/` are the same page. The home page is not a part that holds the others.
 */
export function currentState(path: string, here: string): "page" | "true" | undefined {
  if (!path.startsWith("/")) return undefined;
  const slash = (route: string): string => (route.endsWith("/") ? route : `${route}/`);
  if (slash(path) === slash(here)) return "page";
  return path !== "/" && here.startsWith(slash(path)) ? "true" : undefined;
}

/** Whether a phone shows one Menu button in place of the links. A short row of links fits as it is. */
export function collapses(entries: MenuEntry[]): boolean {
  return entries.length > 4 || entries.some(isFolder);
}
