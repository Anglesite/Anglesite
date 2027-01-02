/** The part of a live page that is its content, without what the site puts around it on each page. */

/** What a site has on its pages that isn't the content of one of them. */
const FRAME = [
  "nav", "[role=navigation]", "[role=contentinfo]", "aside.widget-area", "dialog", "[role=dialog]", "[role=alertdialog]", "[role=search]",
  "[role=complementary]", "template", "#comments", "#respond",
].join(",");

/** The same, for the names that the programs of websites give to these parts. Each is one class or the `id`. */
const FRAME_NAMES =
  /^(?!no-|has-|with-|without-)([\w-]*[_-])?(breadcrumbs?|sharedaddy|share-?(buttons?|links?|bar)|social-(share|icons?|links?)|addtoany|comments-area|comment-respond|jp-relatedposts|related-posts?|pagination|post-navigation|posts-navigation|nav-links|skip-link|screen-reader-text|visually-hidden|sr-only|sidebar|site-footer|blog-pager|post-footer|date-header)([_-][\w-]*)?$/i;

/** The box that asks about cookies. A bakery can have a page about cookies, so the word alone says nothing. */
const COOKIE_BOX =
  /^(cookies?|gdpr|consent|cky|cmplz|onetrust|cybot|cc)[\w-]*(banner|notice|bar|consent|dialog|popup|modal|overlay|container|law|message|window|sdk)[\w-]*$/i;

/** The top of the site or of a page. In the main part, only the names of a whole site count. */
const SITE_HEADERS = "[role=banner], #header, .site-header, .masthead, #masthead";
const HEADERS = `header, .header, ${SITE_HEADERS}`;

/** Names for a part that is the site's frame only when it has little more than links: a restaurant also has a
 * `menu`. */
const LINK_PARTS = ".menu, #menu, .nav, #nav, .navbar, #navbar, .navigation, #navigation";

/** An address or a phone number is for the visitor, and not a way through the site. */
const LINKS = 'a:not([href^="tel:"], [href^="mailto:"], [href^="sms:"])';

/**
 * A copy of the content of `doc`, with complete addresses. `doc` is the page after its scripts ran, as a
 * visitor sees it.
 */
export function contentOf(doc: Document, readable: (page: Document) => string | null): HTMLElement {
  const hidden = repeatedParts(doc);
  for (const part of hidden) part.setAttribute("data-anglesite-left", "");
  const page = doc.cloneNode(true) as Document;
  for (const part of hidden) part.removeAttribute("data-anglesite-left");
  completeAddresses(page, doc.baseURI);
  const main = page.querySelector<HTMLElement>("main, [role=main]");
  let root = main && textLength(main) > 0 ? main : page.body;
  const isMain = root !== page.body;
  for (const part of root.querySelectorAll(`${FRAME}, [data-anglesite-left]`)) part.remove();
  for (const part of root.querySelectorAll<HTMLElement>(`${isMain ? SITE_HEADERS : HEADERS}, ${LINK_PARTS}`)) {
    // The title of a post is often in a `header` too.
    if (part.closest("article") || part.querySelector("main, article")) continue;
    const own = ownText(part, `${LINKS}, h1, h2, h3, h4, h5, h6, form, button`);
    const links = [...part.querySelectorAll(LINKS)].reduce((sum, link) => sum + textLength(link), 0);
    // Above the main part, the logo and the line of the site have no links.
    if (own < 80 && (links > own || (!isMain && part.matches(HEADERS)))) part.remove();
  }
  const length = textLength(root);
  // A name such as "has-sidebar" can also be on the part around everything.
  const holdsContent = (part: Element) =>
    part.querySelector("main, article, h1") !== null || (length > 1000 && textLength(part) * 2 > length);
  for (const part of root.querySelectorAll<HTMLElement>("[class], [id]")) {
    if (/^H[1-6]$/.test(part.tagName)) continue;
    const names = [...part.classList, part.id].filter(Boolean);
    if (names.some((name) => FRAME_NAMES.test(name) || COOKIE_BOX.test(name)) && !holdsContent(part)) part.remove();
  }
  // Some programs put the whole page into one form.
  for (const form of root.querySelectorAll("form")) {
    if (!form.querySelector("main, article, h1, nav, table") && ownText(form, "label, legend, option, button, a") < 150) form.remove();
  }
  // The footer of a post has its tags, the one of a quotation has the name of its writer, and the one of the
  // page has the address of the shop.
  for (const footer of root.querySelectorAll("footer, .footer, #footer")) if (!footer.closest("article, blockquote")) footer.remove();
  if (root !== page.body) return root;

  // A page can have one `article` that is only a small part of it.
  const article = only(page, "article");
  if (article && textLength(article) > textLength(root) * 0.6) root = article;
  if (root !== page.body) return root;

  // Without a mark for the main part, Readability looks for it. It wants one long text, and a page with
  // many short parts loses most of them.
  const html = readable(page.cloneNode(true) as Document); // It changes the page that it reads.
  if (!html) return root;
  const found = doc.createElement("div");
  found.innerHTML = html;
  // It can take a short part for an ad, and a map has no text at all.
  const frames = (element: Element) => element.querySelectorAll("iframe, video, audio, object, embed").length;
  return textLength(found) >= textLength(root) * 0.9 && frames(found) >= frames(root) ? found : root;
}

/** How much text a part has that isn't in one of the elements in `without`. */
export function ownText(part: Element, without: string): number {
  const copy = part.cloneNode(true) as Element;
  for (const other of copy.querySelectorAll(without)) other.remove();
  return textLength(copy);
}

/**
 * The parts that no visitor sees and that repeat what another part says, such as a second menu for phones
 * or a slide that a script copied. Hidden text that is nowhere else stays: it can be a closed section.
 */
function repeatedParts(doc: Document): Element[] {
  const view = doc.defaultView;
  if (!view) return [];
  const parts: Element[] = [];
  const walk = (element: Element) => {
    for (const child of element.children) {
      if (/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|svg)$/.test(child.tagName)) continue;
      if (view.getComputedStyle(child).display === "none") parts.push(child);
      else walk(child);
    }
  };
  walk(doc.body);
  if (parts.length === 0) return [];
  const words = (text: string | null) => (text ?? "").replace(/\s+/g, " ").trim();
  const isHidden = new Set(parts);
  const seen: string[] = [];
  const read = (node: Node) => {
    if (node.nodeType === node.TEXT_NODE) seen.push(node.textContent ?? "");
    else if (!isHidden.has(node as Element)) for (const child of node.childNodes) read(child);
  };
  read(doc.body);
  const shown = words(seen.join(" "));
  const opens = new Set([...doc.querySelectorAll("[aria-controls]")].map((title) => title.getAttribute("aria-controls")));
  return parts.filter((part) => {
    const text = words(part.textContent);
    // A short answer such as "Yes" can also be in another sentence.
    return text ? text.length >= 30 && shown.includes(text) && !opens.has(part.id) : !part.querySelector("img, iframe, video, audio, object, embed");
  });
}

/** The only element that fits, or `null` when there is none or more than one. */
function only(page: Document, selector: string): HTMLElement | null {
  const all = page.querySelectorAll<HTMLElement>(selector);
  return all.length === 1 ? all[0]! : null;
}

/** How much text a visitor can read in a part. `textContent` also has the scripts. */
export function textLength(element: Element): number {
  let part = element;
  if (part.querySelector(UNREAD)) {
    part = part.cloneNode(true) as Element;
    for (const other of part.querySelectorAll(UNREAD)) other.remove();
  }
  return (part.textContent ?? "").replace(/\s+/g, " ").trim().length;
}

const UNREAD = "script, style, noscript, template";

/** Gives each link and picture its complete address, and each picture the one that is large enough. */
function completeAddresses(page: Document, base: string): void {
  const complete = (address: string, kinds: string[]) => {
    try {
      const url = new URL(address, base);
      return kinds.includes(url.protocol) ? url.href : null;
    } catch {
      return null;
    }
  };
  const web = ["http:", "https:"];
  for (const link of page.querySelectorAll("a[href]")) {
    const address = complete(link.getAttribute("href")!, [...web, "mailto:", "tel:", "sms:"]);
    // A link that runs a script does nothing in the new site.
    if (address) link.setAttribute("href", address);
    else link.removeAttribute("href");
  }
  for (const frame of page.querySelectorAll("iframe[src]")) {
    const address = complete(frame.getAttribute("src") || "about:blank", web);
    if (address) frame.setAttribute("src", address);
    else frame.removeAttribute("src");
  }
  for (const media of page.querySelectorAll("video[src], audio[src], source[src], embed[src], object[data]")) {
    const name = media.tagName === "OBJECT" ? "data" : "src";
    const address = complete(media.getAttribute(name) || "about:blank", web);
    if (address) media.setAttribute(name, address);
    else media.removeAttribute(name);
  }
  for (const image of page.querySelectorAll("img")) {
    const address = complete(pictureAddress(image) || "data:", web);
    image.removeAttribute("srcset");
    image.removeAttribute("data-src");
    if (address) image.setAttribute("src", address);
    else image.remove();
  }
  // A picture behind the text of a part.
  for (const part of page.querySelectorAll<HTMLElement>('[style*="background"]')) {
    const found = /background(?:-image)?\s*:[^;]*url\(\s*(["']?)(.*?)\1\s*\)/i.exec(part.getAttribute("style") ?? "")?.[2];
    const address = found ? complete(found, web) : null;
    if (!address || part.querySelector("img")) continue;
    const image = page.createElement("img");
    image.setAttribute("src", address);
    image.setAttribute("alt", part.getAttribute("aria-label") ?? "");
    part.prepend(image);
  }
}

/** The most pixels that the new site uses of the width of a picture. */
const WIDTH = 2560;

/** The address of a picture: the largest one that the page has of it, up to the width that the new site uses. */
function pictureAddress(image: Element): string | null {
  const sizes = (image.getAttribute("srcset") || image.getAttribute("data-srcset") || image.getAttribute("data-lazy-srcset") || "")
    .split(/,\s+/)
    .map((part) => /^(\S+)\s+(\d+)w$/.exec(part.trim()))
    .filter((match) => match !== null)
    .map((match) => ({ address: match[1]!, width: Number(match[2]) }))
    .sort((a, b) => a.width - b.width);
  const best = sizes.find((size) => size.width >= WIDTH) ?? sizes.at(-1);
  if (best) return best.address;
  // Until a script loads it, `src` has a small one, or nothing.
  return image.getAttribute("data-src") || image.getAttribute("data-lazy-src") || image.getAttribute("data-original") || image.getAttribute("src");
}
