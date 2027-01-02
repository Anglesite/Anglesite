import { Readability } from "@mozilla/readability";
import { mf2 } from "microformats-parser";
import { contentOf, textLength } from "./content.ts";
import { takeFormulas } from "./formulas.ts";
import { extractFragment, FRAGMENT_ATTRIBUTE, markdownOf } from "./fragment.ts";
import { type Form, formsOf, type Look, lookOf, type MenuLink, menuOf } from "./site.ts";

export interface ExtractionRecord {
  title: string | null;
  byline: string | null;
  publishedISO: string | null;
  lang: string | null;
  canonical: string | null;
  markdown: string;
  excerpt: string | null;
  images: string[];
  mf2JSON: string | null;
  feedLinks: string[];
}

/** Everything that the app takes from one page of a live website. */
export interface PageCapture {
  extraction: ExtractionRecord;
  /** The address of the page, after its scripts changed it. */
  address: string;
  /** The title in the window of a browser, which also has the name of the site. */
  documentTitle: string;
  /** The complete address of each link on the page. */
  links: string[];
  tags: string[];
  /** What the page says that it is: a post of a blog, a page, or a list of posts. */
  kind: Kind | null;
  /** Whether the page asks for a password in place of its content. */
  isLocked: boolean;
  menu: MenuLink[];
  look: Look;
  forms: Form[];
}

export type Kind = "post" | "page" | "list";

const FEED_TYPES = new Set([
  "application/rss+xml", "application/atom+xml", "application/feed+json", "application/json",
]);

const words = (text: string | null | undefined) => (text ?? "").replace(/\s+/g, " ").trim();

export function extractPage(doc: Document, url: string): ExtractionRecord {
  if (doc.body.hasAttribute(FRAGMENT_ATTRIBUTE)) {
    return {
      title: null, byline: null, publishedISO: null, lang: null, canonical: null, excerpt: null, mf2JSON: null,
      feedLinks: [], ...extractFragment(doc),
    };
  }
  const html = doc.documentElement.outerHTML;
  const canonical =
    doc.querySelector<HTMLLinkElement>('link[rel="canonical"]')?.href ?? null;
  const feedLinks = [...doc.querySelectorAll<HTMLLinkElement>('link[rel="alternate"]')]
    .filter((l) => FEED_TYPES.has(l.type))
    .map((l) => l.href);
  const data = structuredData(doc);

  const content = contentOf(doc, (page) => {
    // Readability takes the MathML of a formula out.
    const formulas = takeFormulas(page.body);
    const article = new Readability(page).parse();
    return article?.content ? formulas.inMarkup(article.content) : null;
  });
  const title = titleOf(doc, content);
  const excerpt = meta(doc, "description") ?? meta(doc, "og:description") ?? firstWords(content);
  if (kindOf(doc) === "post") mainPicture(doc, content);
  const { markdown, images } = markdownOf(content, false);

  let mf2JSON: string | null = null;
  try {
    const data = mf2(html, { baseUrl: url });
    // A list of posts has a part of each, and each has a page of its own with all of it.
    mf2JSON = entriesIn(data.items) === 1 ? JSON.stringify(data) : null;
  } catch {
    mf2JSON = null; // malformed markup: mf2 is an enhancement, not a requirement
  }

  return {
    title,
    byline: bylineOf(doc, data),
    publishedISO: meta(doc, "article:published_time") ?? text(data, "datePublished") ?? dateIn(doc),
    lang: doc.documentElement.lang || null,
    canonical,
    markdown,
    excerpt,
    images,
    mf2JSON,
    feedLinks,
  };
}

export function capturePage(doc: Document, url: string): PageCapture {
  const tags = [
    ...[...doc.querySelectorAll('a[rel~="tag"]')].map((tag) => words(tag.textContent)),
    ...[...doc.querySelectorAll('meta[property="article:tag"]')].map((tag) => words(tag.getAttribute("content"))),
  ].map((tag) => tag.replace(/^#/, "")).filter((tag) => tag && tag.length <= 60 && tag.toLowerCase() !== "uncategorized");
  const kind = kindOf(doc);
  const lock = doc.querySelector("form input[type=password]")?.closest("form");
  return {
    extraction: extractPage(doc, url),
    address: url,
    documentTitle: words(doc.title),
    links: [...new Set([...doc.querySelectorAll<HTMLAnchorElement>("a[href], area[href], link[rel=next]")].map((link) => link.href))],
    // A list of posts has the tags of all of them.
    tags: kind === "post" ? [...new Set(tags)].slice(0, 30) : [],
    kind,
    isLocked: !!lock && isLockedBy(lock, doc),
    menu: menuOf(doc),
    look: lookOf(doc),
    forms: formsOf(doc),
  };
}

/** The date that a page shows. Also the last change and the next class can have one. */
function dateIn(doc: Document): string | null {
  const marks = [
    ["abbr.published[title]", "title"], ["[itemprop=datePublished][content]", "content"], ["[itemprop=datePublished][datetime]", "datetime"],
    ...["article time.published", "article time:not(.updated)", "main time:not(.updated)", "time:not(.updated)", "time"].map((mark) => [`${mark}[datetime]`, "datetime"]),
  ] as [string, string][];
  // One after the other: a list of selectors finds the first one on the page.
  for (const [mark, name] of marks) {
    const date = words(doc.querySelector(mark)?.getAttribute(name));
    if (date) return date;
  }
  return null;
}

/** Whether the form for a password is all that the page has. Many sites have a small one at the top of each page. */
function isLockedBy(form: Element, doc: Document): boolean {
  if (form.matches(".post-password-form")) return true;
  const main = doc.querySelector("main, [role=main]");
  if (main && !main.contains(form)) return textLength(main) === 0;
  const body = main ?? doc.body;
  // The words around a form for a password explain it, and the rest of such a page is its frame.
  const copy = body.cloneNode(true) as Element;
  for (const other of copy.querySelectorAll("nav, header, footer, a, script, style, form")) other.remove();
  return textLength(copy) < 120;
}

// MARK: What a page says about itself

function meta(doc: Document, name: string): string | null {
  return words(doc.querySelector(`meta[property="${name}"], meta[name="${name}"]`)?.getAttribute("content")) || null;
}

type Data = Record<string, unknown>;

const POSTS = ["Article", "BlogPosting", "NewsArticle"];

/** The post that the page describes for search engines in JSON-LD, or `null`. */
function structuredData(doc: Document): Data | null {
  const found: Data[] = [];
  const read = (value: unknown) => {
    if (Array.isArray(value)) value.forEach(read);
    else if (value && typeof value === "object") {
      const data = value as Data;
      if ([data["@type"]].flat().some((type) => POSTS.includes(String(type)))) found.push(data);
      read(data["@graph"]);
    }
  };
  for (const script of doc.querySelectorAll('script[type="application/ld+json"]')) {
    try {
      read(JSON.parse(script.textContent ?? ""));
    } catch {
      // Another part of the page can still say it.
    }
  }
  // A list of posts has one for each.
  return found.length === 1 ? found[0]! : null;
}

function text(data: Data | null, name: string): string | null {
  const value = data?.[name];
  return typeof value === "string" ? words(value) || null : null;
}

function kindOf(doc: Document): Kind | null {
  // WordPress says it in the classes of the body.
  const body = doc.body.classList;
  if (body.contains("single-post")) return "post";
  if (["blog", "archive", "category", "tag", "author", "search"].some((name) => body.contains(name))) return "list";
  if (body.contains("page")) return "page";
  if (structuredData(doc) || meta(doc, "article:published_time")) return "post";
  const marked = doc.querySelectorAll("[itemtype$='/BlogPosting'], [itemtype$='/NewsArticle']");
  if (marked.length > 0) return marked.length === 1 ? "post" : "list";
  // Each part of a list has a title that opens its post. A post can have a few of them at its end, and a page
  // can have some under its own text.
  const parts = [...doc.querySelectorAll("article, .h-entry, .hentry")]
    .filter((part) => !part.parentElement?.closest("article, .h-entry, .hentry"))
    .filter((part) => part.querySelector(":is(h1, h2, h3, h4) a[href], a[href] :is(h1, h2, h3, h4)") || part.closest("a[href]"));
  const length = textLength(doc.querySelector("main, [role=main]") ?? doc.body);
  return parts.length > 1 && parts.reduce((sum, part) => sum + textLength(part), 0) * 2 > length ? "list" : null;
}

type Item = { type?: string[]; children?: unknown };

function entriesIn(items: unknown): number {
  return (Array.isArray(items) ? (items as Item[]) : []).reduce(
    (sum, item) => sum + (item.type?.includes("h-entry") ? 1 : item.type?.includes("h-feed") ? entriesIn(item.children) : 0), 0);
}

function bylineOf(doc: Document, data: Data | null): string | null {
  const graph = [data?.["author"]].flat()[0];
  const name = typeof graph === "string" ? graph : graph && typeof graph === "object" ? (graph as Data)["name"] : null;
  const names = [
    typeof name === "string" ? name : null, doc.querySelector(".h-entry .p-author .p-name, .h-entry .p-author, [rel~=author]")?.textContent,
    meta(doc, "author"), meta(doc, "article:author"),
  ];
  // An email address or a link isn't for readers.
  return names.map((other) => words(other).replace(/^by\s+/i, "")).find((other) => other && other.length <= 100 && !/@|:\/\//.test(other)) ?? null;
}

/** The title of the page. Its heading leaves `content`, because the new site shows the title itself. */
function titleOf(doc: Document, content: HTMLElement): string | null {
  const formulas = takeFormulas(content);
  // Many sites have their own name in an `h1` at the top of each page.
  const site = meta(doc, "og:site_name");
  const parts = words(doc.title).split(/\s+[—|–-]\s+/);
  const isSiteName = (heading: Element) => {
    const name = words(heading.textContent);
    if (name === site || heading.closest(".site-title, .blog-title")) return true;
    if ([...heading.querySelectorAll("a")].some((link) => link.pathname === "/" && link.host === new URL(doc.baseURI).host)) return true;
    if (heading.closest("main, [role=main], article") || !heading.closest("#header, .header, .site-header, [role=banner]")) return false;
    // The title of the window can have the name of the site at its end or at its start.
    return name !== parts[0] || parts.length > 1 && [...doc.querySelectorAll("h1, h2")].some((other) => words(other.textContent) === parts.at(-1));
  };
  let own = [...doc.querySelectorAll("h1")].filter((heading) => !isSiteName(heading));
  // With more than one left, the title of the window can say which one is the name of the site.
  if (own.length > 1) {
    own = own.filter((heading) =>
      heading.closest("main, [role=main], article") || words(heading.textContent) === parts[0] || !words(doc.title).endsWith(` ${words(heading.textContent)}`));
  }
  const all = [...content.querySelectorAll("h1")];
  const headings = all.filter((heading) => own.some((other) => words(other.textContent) === words(heading.textContent)));
  for (const heading of all) if (!headings.includes(heading)) heading.remove();
  // Readability makes an `h2` of it.
  const heading = headings.length === 1 ? headings[0]
    : headings.length === 0 && own.length === 1 && [...content.querySelectorAll("h2")].find((other) => words(other.textContent) === words(own[0]!.textContent));
  const title = heading ? formulas.inText(words(heading.textContent)) : own.length === 1 ? words(own[0]!.textContent) : null;
  if (heading && title) heading.remove();
  content.innerHTML = formulas.inMarkup(content.innerHTML);
  return title || withoutSiteName(meta(doc, "og:title"), site, false) || withoutSiteName(words(doc.title), site, true) || null;
}

/** A title without the name of the site at its end or its start. `isWindowTitle` says that it most likely has one. */
function withoutSiteName(title: string | null, site: string | null, isWindowTitle: boolean): string | null {
  if (!title) return null;
  const parts = title.split(/(\s+[—|–-]\s+)/);
  if (parts.length < 3) return title;
  if (parts.at(-1) === site) return parts.slice(0, -2).join("");
  if (parts[0] === site) return parts.slice(2).join("");
  return isWindowTitle && !site ? parts.slice(0, -2).join("") : title;
}

/** The first paragraph, which says what a page without a description is about. */
function firstWords(content: Element): string | null {
  for (const paragraph of content.querySelectorAll("p")) {
    const copy = paragraph.cloneNode(true) as HTMLElement;
    const formulas = takeFormulas(copy);
    const found = words(copy.textContent);
    if (found) return formulas.inText(found);
  }
  return null;
}

/** Puts the picture that a post has above its text into `content`. */
function mainPicture(doc: Document, content: Element): void {
  const address = meta(doc, "og:image");
  if (!address) return;
  const name = (url: string) => url.split(/[?#]/)[0]!.split("/").at(-1)!.replace(/-(\d+x\d+|scaled)(?=\.\w+$)/, "").toLowerCase();
  const isSame = (image: Element) => name(image.getAttribute("src") ?? "") === name(address);
  // For many posts this is only the logo of the site, which the page doesn't show as a picture.
  const shown = [...doc.querySelectorAll("img")].find((image) => isSame(image) && !image.closest("nav, body > header, footer, [role=banner]"));
  if (!shown || [...content.querySelectorAll("img")].some(isSame)) return;
  const paragraph = doc.createElement("p");
  const image = doc.createElement("img");
  image.setAttribute("src", address);
  image.setAttribute("alt", shown.getAttribute("alt") ?? "");
  paragraph.append(image);
  content.prepend(paragraph);
}
