import TurndownService from "turndown";
import { takeFormulas } from "./formulas.ts";

/** The attribute that the app puts on `<body>` when the document holds the text of one entry of an
 * export file, and not a page of a website. */
export const FRAGMENT_ATTRIBUTE = "data-anglesite-fragment";

export interface FragmentRecord {
  markdown: string;
  images: string[];
}

/**
 * The text of an entry as Markdown.
 *
 * All of it is the owner's own text, so nothing chooses the main part of it: Readability leaves out a
 * short section, which it takes for a part of a site's frame.
 */
export function extractFragment(doc: Document): FragmentRecord {
  return markdownOf(doc.body, true);
}

/**
 * All the text in `body` as Markdown, with its pictures. It changes `body`.
 *
 * `isTyped` says that the text is as its writer typed it, and not as a website shows it.
 */
export function markdownOf(body: Element, isTyped: boolean): FragmentRecord {
  const formulas = takeFormulas(body as HTMLElement);
  // What a browser without scripts shows: often the same picture a second time.
  for (const other of body.querySelectorAll("noscript")) other.remove();
  captions(body);
  // WordPress makes paragraphs from the empty lines of its classic editor only when it shows the
  // text, so the file has the text as it was typed. Its block editor writes the paragraphs itself.
  if (isTyped && !/<!--\s*wp:/.test(body.innerHTML)) paragraphs(body);
  openClosedSections(body);
  for (const image of body.querySelectorAll<HTMLImageElement>("img[data-src]")) {
    // The address of a picture that a script loads later. `src` has a small one until then, or nothing.
    if (image.dataset.src) image.setAttribute("src", image.dataset.src);
  }
  for (const frame of body.querySelectorAll("iframe")) frame.replaceWith(...linkTo(frame));
  for (const media of body.querySelectorAll("video, audio, embed, object")) media.replaceWith(...linkToMedia(media));

  for (const element of body.querySelectorAll("a[href], img[src]")) {
    // Markdown ends an address at a space.
    const name = element.tagName === "A" ? "href" : "src";
    element.setAttribute(name, element.getAttribute(name)!.trim().replace(/\s/g, "%20"));
  }

  const turndown = new TurndownService({ headingStyle: "atx", codeBlockStyle: "fenced" });
  turndown.remove(["script", "style", "button", "input", "select", "textarea"]);
  return {
    markdown: formulas.inMarkdown(turndown.turndown(body.innerHTML)),
    images: [...body.querySelectorAll<HTMLImageElement>("img[src]")].map((image) => image.src),
  };
}

const BLOCK =
  /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|DETAILS|DIV|DL|FIGURE|FOOTER|FORM|H[1-6]|HEADER|HR|IFRAME|MAIN|NAV|OL|P|PRE|SCRIPT|SECTION|STYLE|TABLE|UL|VIDEO)$/;

/** Puts the text that is directly in `container` into paragraphs: a new one after each empty line,
 * and a line break for each other line. */
function paragraphs(container: Element): void {
  const doc = container.ownerDocument;
  const content: Node[] = [];
  let paragraph: Element | undefined;
  let newLine = false;
  const add = (node: Node) => {
    if (!paragraph) content.push((paragraph = doc.createElement("p")));
    else if (newLine) paragraph.append(doc.createElement("br"));
    newLine = false;
    paragraph.append(node);
  };
  const nodes = [...container.childNodes]; // A copy, because `add` takes nodes out of the container.
  for (const node of nodes) {
    if (node.nodeType === node.TEXT_NODE) {
      (node.textContent ?? "").split(/\n\s*\n/).forEach((part, index) => {
        if (index > 0) paragraph = undefined;
        part.split("\n").forEach((line, number) => {
          // The next line can also start with a link or another element, after this text.
          if (number > 0) newLine = true;
          if (line.trim() || (paragraph && line && !newLine)) add(doc.createTextNode(line));
        });
      });
    } else if (BLOCK.test((node as Element).tagName ?? "")) {
      if (/^(BLOCKQUOTE|DIV)$/.test((node as Element).tagName)) paragraphs(node as Element);
      content.push(node);
      paragraph = undefined;
    } else if (node.nodeType === node.ELEMENT_NODE) {
      add(node);
    }
  }
  container.replaceChildren(...content);
}

/** WordPress's `[caption]` around a picture: the picture and its words stay, the brackets go. */
function captions(body: Element): void {
  if (body.innerHTML.includes("[caption")) {
    body.innerHTML = body.innerHTML.replace(/\[caption[^\]]*\](.*?)\[\/caption\]/gs, "\n\n$1\n\n");
  }
}

/**
 * Shows each section that a visitor opens with a click, such as a question and its answer. Its title
 * becomes a heading: it is in a `<button>` or a `<summary>`, which Markdown doesn't have.
 */
function openClosedSections(body: Element): void {
  // Older scripts say only with a class that the next part belongs to the button.
  for (const title of body.querySelectorAll("button:not([aria-controls])")) {
    const names = [title, title.parentElement, title.parentElement?.parentElement].map((part) => part?.getAttribute("class") ?? "").join(" ");
    const panel = title.nextElementSibling ?? (title.parentElement !== body ? title.parentElement?.nextElementSibling : null);
    if (!/accordion|faq|collaps|toggle|question/i.test(names) || !title.textContent?.trim() || !panel?.textContent?.trim()) continue;
    if (title.closest("h1, h2, h3, h4, h5, h6")) title.replaceWith(title.textContent.trim());
    else {
      const made = body.ownerDocument.createElement("h3");
      made.textContent = title.textContent.trim();
      title.replaceWith(made);
    }
  }
  for (const title of body.querySelectorAll("summary, button[aria-controls], button[aria-expanded]")) {
    const text = title.textContent?.trim();
    const panel = body.querySelector(`[id="${CSS.escape(title.getAttribute("aria-controls") ?? "")}"]`);
    // A menu button also opens something, but what it opens isn't a section with a title.
    if (!text || (title.tagName === "BUTTON" && !panel)) continue;
    for (const closed of [panel, ...(panel?.querySelectorAll("[hidden]") ?? [])]) closed?.removeAttribute("hidden");
    const heading = title.closest("h1, h2, h3, h4, h5, h6");
    if (heading) {
      title.replaceWith(text);
    } else {
      const made = body.ownerDocument.createElement("h3");
      made.textContent = text;
      title.replaceWith(made);
    }
  }
  // In a list, each title and its text would be an item of the list.
  for (const list of body.querySelectorAll("ul, ol")) {
    const items = [...list.children];
    if (items.length > 0 && items.every((item) => /^H[1-6]$/.test(item.firstElementChild?.tagName ?? ""))) {
      list.replaceWith(...items.flatMap((item) => [...item.childNodes]));
    }
  }
}

/** A link in place of a film, sound or a document that the page shows, which Markdown doesn't have. */
function linkToMedia(media: Element): Node[] {
  const address = media.getAttribute(media.tagName === "OBJECT" ? "data" : "src") || media.querySelector("source[src]")?.getAttribute("src") || "";
  if (!/^https?:\/\//i.test(address)) return media.tagName === "OBJECT" ? [...media.childNodes] : [];
  const link = media.ownerDocument.createElement("a");
  link.setAttribute("href", address);
  const name = address.split(/[?#]/)[0]!.split("/").at(-1)!;
  link.textContent = media.getAttribute("aria-label")?.trim() || media.getAttribute("title")?.trim() || name || address;
  const paragraph = media.ownerDocument.createElement("p");
  paragraph.append(link);
  return [paragraph];
}

/** A link in place of a video, a map or another page in a frame. */
function linkTo(frame: HTMLIFrameElement): Node[] {
  let address: URL;
  try {
    address = new URL(frame.dataset.src || (frame.getAttribute("src") ?? ""), "https://invalid.example");
  } catch {
    return [];
  }
  if (!/^https?:$/.test(address.protocol) || address.hostname === "invalid.example") return [];
  const video = /(^|\.)youtube(-nocookie)?\.com$/.test(address.hostname) && /^\/embed\/([\w-]+)/.exec(address.pathname);
  const link = frame.ownerDocument.createElement("a");
  link.href = video ? `https://www.youtube.com/watch?v=${video[1]}` : address.href;
  link.textContent = frame.title.trim() || address.hostname.replace(/^www\./, "");
  const paragraph = frame.ownerDocument.createElement("p");
  paragraph.append(link);
  return [paragraph];
}
