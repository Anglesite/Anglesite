/**
 * Pure helpers for the `items` collection: a product, a dish, a service or a plan, with a price.
 * `ItemList.astro` and the item's own page use them. No `astro:content` import, so plain
 * `node:test` can run them (same reason as `tags.ts`).
 */
import { withoutFormulas } from "./math.ts";
import { rubyAsText } from "./ruby.ts";

/** What these helpers read from an entry's frontmatter (`content.config.ts` has all of it). */
export interface ItemData {
  name: string;
  price?: string;
  section?: string;
  order?: number;
}

/** The items under one heading. No `name` for the items that have no section. */
export interface ItemSection<T> {
  name?: string;
  items: T[];
}

/** An item's place in the list. One with no `order`, or with 0, comes after the numbered ones. */
function rank(data: ItemData): number {
  return data.order || Number.MAX_SAFE_INTEGER;
}

function byName(a: string, b: string): number {
  return a.localeCompare(b, "en", { numeric: true, sensitivity: "base" });
}

/**
 * `entries` in the order that a visitor reads them, under their section headings.
 *
 * `order` counts through the whole list, not in each section again: a section stands where its
 * first item does. So a menu numbered 1, 2, 3 for starters and 4, 5 for mains shows the starters
 * first. Items and sections with nothing to tell them apart go by name. Items with no section come
 * first, with no heading. `sections` names the sections that must come first, in that order.
 */
export function groupItems<T extends { data: ItemData }>(
  entries: readonly T[],
  sections: readonly string[] = [],
): ItemSection<T>[] {
  const groups = new Map<string, T[]>();
  const sorted = [...entries].sort((a, b) => rank(a.data) - rank(b.data) || byName(a.data.name, b.data.name));
  for (const entry of sorted) {
    const name = entry.data.section?.trim() ?? "";
    groups.set(name, [...(groups.get(name) ?? []), entry]);
  }
  const place = (name: string) => {
    if (name === "") return -1;
    const index = sections.indexOf(name);
    return index < 0 ? sections.length : index;
  };
  return [...groups]
    .sort(([a, aItems], [b, bItems]) =>
      place(a) - place(b) || rank(aItems[0].data) - rank(bItems[0].data) || byName(a, b))
    .map(([name, items]) => ({ name: name || undefined, items }));
}

/**
 * The description of an item's page, for search results and link cards: the first paragraph of the
 * item's text, else its name and price. An item has no `description` field, so without this the
 * owner would get a warning that they can't correct.
 */
export function itemDescription(data: ItemData, body = "", max = 155): string {
  const source = withoutFormulas(rubyAsText(body));
  const paragraph = source.text
    .replace(/<!--[\s\S]*?-->/g, " ")
    .split(/\n\s*\n/)
    .map((text) => text.trim())
    .find((text) => text !== "" && !/^(#|!\[|<|```|[-*_]{3,}$)/.test(text));
  const plain = (paragraph ?? "")
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/^\s*(?:[-*+>]|\d+\.)\s+/gm, "")
    .replace(/[*_`]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  const text = source.withWords(plain);
  if (text === "") return [data.name, data.price?.trim()].filter(Boolean).join(", ");
  if (text.length <= max) return text;
  const cut = text.slice(0, max);
  return `${cut.slice(0, cut.lastIndexOf(" ") > 0 ? cut.lastIndexOf(" ") : max)}…`;
}
