/** What a live page shows of the site that it is on: the menu, the look and the forms. */
import { textLength } from "./content.ts";

export interface MenuLink {
  label: string;
  url: string | null;
  links: MenuLink[];
}

/** Colors as `#rrggbb`, and the names of the fonts. */
export interface Look {
  background: string | null;
  text: string | null;
  /** The color of the buttons or the links. */
  accent: string | null;
  headingFont: string | null;
  bodyFont: string | null;
}

export interface FormField {
  label: string;
  /** The `type` of the input, or `textarea` or `select`. */
  type: string;
  isRequired: boolean;
  options: string[];
}

export interface Form {
  title: string | null;
  fields: FormField[];
}

const words = (text: string | null | undefined) => (text ?? "").replace(/\s+/g, " ").trim();

// MARK: The menu

/** The main menu of the site, or an empty list when the page has none. */
export function menuOf(doc: Document): MenuLink[] {
  const bars = [...doc.querySelectorAll<HTMLElement>("nav, [role=navigation], header ul, [class*=main-menu], [class*=primary-menu], #menu")];
  const rated = bars
    .filter((bar) => !bar.closest("main, [role=main], article, aside"))
    .map((bar) => {
      const name = `${bar.getAttribute("class") ?? ""} ${bar.id} ${bar.getAttribute("aria-label") ?? ""}`.toLowerCase();
      const links = linksIn(bar);
      let points = bar.closest("header, [role=banner]") ? 2 : 0;
      if (/main|primary|header|site-nav|top/.test(name)) points += 2;
      if (bar.closest("footer, [role=contentinfo]") || /foot|social|legal|bottom|breadcrumb|pagination|lang|skip/.test(name)) points -= 5;
      return { links, points, count: count(links) };
    })
    // A list of all posts isn't a menu.
    .filter((bar) => bar.count > 1 && bar.count <= 80);
  // A menu for phones often repeats the one for computers, so the longer one of two that are as good wins.
  rated.sort((a, b) => b.points - a.points || b.count - a.count);
  return rated[0] && rated[0].points > -3 ? rated[0].links : [];
}

function count(links: MenuLink[]): number {
  return links.reduce((sum, link) => sum + 1 + count(link.links), 0);
}

function linksIn(bar: Element): MenuLink[] {
  // The logo can be between two lists.
  const lists = bar.matches("ul, ol") ? [bar] : [...bar.querySelectorAll("ul, ol")].filter((list) => {
    const around = list.parentElement?.closest("ul, ol");
    return !around || !bar.contains(around);
  });
  const links = lists.flatMap(itemsOf);
  const plain = (within: Element) =>
    once([...within.querySelectorAll<HTMLAnchorElement>("a[href]")].map((link) => entry(link)).filter((link) => link !== null));
  // Some menus are links in a row, or have them next to a list for something else.
  const all = plain(bar);
  return count(links) * 2 >= all.length ? once(links) : all;
}

function itemsOf(list: Element): MenuLink[] {
  return [...list.children].flatMap((item) => {
    if (item.tagName !== "LI") return [];
    // A wide menu has more than one list, each in a column.
    const inner = [...item.querySelectorAll("ul, ol")].filter((other) => other.parentElement?.closest("li") === item);
    const isInner = (part: Element) => inner.some((list) => list.contains(part));
    const links = inner.flatMap(itemsOf);
    const own = [...item.querySelectorAll<HTMLAnchorElement>("a")].find((link) => !isInner(link));
    if (own) {
      const made = entry(own);
      return made ? [{ ...made, links }] : links;
    }
    // A title that only opens the links under it.
    const title = [...item.querySelectorAll("button, span, summary")].find((other) => !isInner(other) && words(other.textContent));
    return links.length > 0 && title ? [{ label: words(title.textContent), url: null, links }] : links;
  });
}

function entry(link: HTMLAnchorElement): MenuLink | null {
  const label = words(link.textContent) || words(link.getAttribute("aria-label"));
  const address = link.getAttribute("href")?.trim() ?? "";
  if (!label || label.length > 80 || /^javascript:/i.test(address)) return null;
  // The link that goes past the menu, for people who use a keyboard.
  if (/^#./.test(address) && /skip/i.test(label)) return null;
  return { label, url: address && address !== "#" ? link.href : null, links: [] };
}

function once(links: MenuLink[]): MenuLink[] {
  const seen = new Set<string>();
  return links.filter((link) => {
    const key = `${link.label}\n${link.url}`;
    return !seen.has(key) && seen.add(key);
  });
}

// MARK: The look

export function lookOf(doc: Document): Look {
  const view = doc.defaultView;
  const style = (element: Element | null | undefined) => (element && view ? view.getComputedStyle(element) : null);
  const main = doc.querySelector("main, [role=main], article") ?? doc.body;
  const paragraph = [...main.querySelectorAll("p")].find((p) => textLength(p) > 20);
  const heading = main.querySelector("h1, h2") ?? doc.querySelector("h1, h2");
  const text = style(paragraph ?? main);

  // The color that a visitor sees behind the text is the one of the nearest part that has one.
  let background: string | null = null;
  for (let element: Element | null = paragraph ?? main; element && !background; element = element.parentElement) {
    background = hex(style(element)?.backgroundColor);
  }
  const button = [...doc.querySelectorAll("a[class*=button], a[class*=btn], button[type=submit], input[type=submit], .wp-block-button__link")]
    .map((element) => hex(style(element)?.backgroundColor))
    .find((color) => color && isColorful(color));
  const link = hex(style([...main.querySelectorAll("p a[href]")][0])?.color);
  return {
    background: background ?? "#ffffff",
    text: hex(text?.color),
    accent: button ?? (link && isColorful(link) ? link : null),
    headingFont: font(style(heading)?.fontFamily),
    bodyFont: font(text?.fontFamily),
  };
}

/** `rgb(…)` as `#rrggbb`, or `null` for a color that lets most of the other one through. */
export function hex(color: string | null | undefined): string | null {
  const found = /^rgba?\(\s*([\d.]+)[\s,]+([\d.]+)[\s,]+([\d.]+)(?:[\s,/]+([\d.]+)(%?))?\s*\)$/.exec(color ?? "");
  if (!found) return null;
  const opacity = found[4] === undefined ? 1 : Number(found[4]) / (found[5] ? 100 : 1);
  if (opacity < 0.5) return null;
  return "#" + [found[1], found[2], found[3]].map((part) => Math.round(Number(part)).toString(16).padStart(2, "0")).join("");
}

function isColorful(color: string): boolean {
  const parts = [1, 3, 5].map((start) => parseInt(color.slice(start, start + 2), 16));
  return Math.max(...parts) - Math.min(...parts) > 40;
}

function font(family: string | null | undefined): string | null {
  const first = family?.split(",")[0]?.trim().replace(/^["']|["']$/g, "") ?? "";
  // A name such as -apple-system or sans-serif isn't a font.
  return first && !/^-|^(system-ui|ui-.*|sans-serif|serif|monospace|cursive|inherit|BlinkMacSystemFont)$/i.test(first) ? first : null;
}

// MARK: The forms

/** The forms that visitors fill in, such as a contact form, without a search or a sign-in. */
export function formsOf(doc: Document): Form[] {
  return [...doc.querySelectorAll("form")].flatMap((form) => {
    if (form.matches("[role=search]") || form.closest("[role=search]")) return [];
    if (form.querySelector("input[type=password], input[type=search], input[name=s], input[name=q]")) return [];
    // The form for a comment comes with the comments, which stay behind.
    if (/comment/i.test(`${form.id} ${form.getAttribute("class") ?? ""}`)) return [];
    const fields = fieldsOf(form);
    if (fields.length === 0) return [];
    const title = form.getAttribute("aria-label") || form.querySelector("h1, h2, h3, h4")?.textContent || headingBefore(form);
    return [{ title: words(title) || null, fields }];
  });
}

function headingBefore(form: Element): string | null {
  const headings = [...form.ownerDocument.querySelectorAll("h1, h2, h3, h4")]
    .filter((heading) => heading.compareDocumentPosition(form) & 4 /* the form comes after it */);
  return headings.at(-1)?.textContent ?? null;
}

function fieldsOf(form: HTMLFormElement): FormField[] {
  const fields: FormField[] = [];
  const groups = new Set<string>();
  for (const input of form.querySelectorAll<HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement>("input, textarea, select")) {
    const type = input.tagName === "INPUT" ? (input.getAttribute("type") ?? "text").toLowerCase() : input.tagName.toLowerCase();
    if (["hidden", "submit", "button", "image", "reset"].includes(type)) continue;
    // A field that no visitor sees is a trap for programs.
    if (input.getAttribute("aria-hidden") === "true" || input.tabIndex < 0 && !input.labels?.length) continue;
    const isChoice = type === "radio" || type === "checkbox";
    const group = isChoice && input.name ? input.closest("fieldset, [role=group], [role=radiogroup]") ?? form : null;
    if (group) {
      if (groups.has(input.name)) continue;
      const all = [...group.querySelectorAll<HTMLInputElement>("input")].filter((other) => other.name === input.name);
      if (all.length > 1) {
        groups.add(input.name);
        const named = group.getAttribute("aria-labelledby");
        const label = (group === form ? null : group.querySelector("legend"))?.textContent ?? (named && form.ownerDocument.getElementById(named)?.textContent);
        fields.push({ label: clean(label) || input.name, type, isRequired: all.some((other) => other.required), options: all.map((other) => labelOf(other)) });
        continue;
      }
    }
    const options = input.tagName === "SELECT"
      ? [...(input as HTMLSelectElement).options].filter((option) => option.value).map((option) => words(option.textContent)) : [];
    fields.push({ label: labelOf(input), type, isRequired: input.required || input.getAttribute("aria-required") === "true", options });
  }
  return fields;
}

function labelOf(input: HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement): string {
  const named = input.getAttribute("aria-labelledby")?.split(/\s+/).map((id) => input.ownerDocument.getElementById(id)?.textContent ?? "").join(" ");
  // A label can be around its field, whose choices are text too.
  const label = input.labels?.[0]?.cloneNode(true) as Element | undefined;
  for (const field of label?.querySelectorAll("select, textarea, option, button") ?? []) field.remove();
  return clean(label?.textContent) || clean(input.getAttribute("aria-label")) || clean(named)
    || clean(input.getAttribute("placeholder")) || input.name;
}

/** A label without the mark for a field that must have an answer. */
function clean(label: string | null | undefined): string {
  return words(label).replace(/\s*(\*|\(required\))$/i, "");
}
