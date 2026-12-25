// "Show the Page" on a blocked-publish finding (#2306): the app opens the page, then asks it to
// find the value the safety check reported, scroll to it, mark it, and say which block holds it.
//
// The scan never gives the app the value, only its kind and a masked excerpt (`jo…om`,
// `•••-••-••89`). So the page searches its own text with the scan's patterns and keeps the match
// whose mask equals the excerpt. The value stays in the page: the result names only a block.
//
// The patterns and masks mirror `Resources/Template/scripts/gate-checks.ts` (`PII_PATTERNS`, with
// what they leave out: fediverse handles and Unix times, #2676, and coordinates in a link address,
// #2775; `maskExcerpt`, `maskDigits`). The template is a separate package that this bundle can't import,
// so `test/host/reveal-finding.test.ts` pins the same examples as `gate-checks.test.ts`. Change
// both together.

import { blockIdForElement } from "../hit-test.js";

export type FindingKind = "email" | "phone" | "ssn";

export interface RevealResult {
  /** Whether a match is on the page (a value in an attribute or a script is not page text). */
  found: boolean;
  /** Whether a match's mask equals the excerpt. Only that match is marked: another value of the
   *  same kind may be a different number or address, so `found && !exact` marks nothing. */
  exact: boolean;
  /** The block that holds the exact match, when the block editor has stamped one. When the editor
   *  is mounted, that block is also selected, and the editor reports the selection to native by
   *  its normal path. */
  blockId: string | null;
}

export const FINDING_HIGHLIGHT_NAME = "anglesite-finding";
const STYLE_ID = "__anglesite-finding-highlight-style";

interface Match {
  index: number;
  value: string;
}

const EMAIL_LOCAL_CHAR = /[a-zA-Z0-9._%+-]/;
const EMAIL_DOMAIN_AT = /[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/y;

/** Every email in `text`, in linear time — the same per-`@` walk as `findEmail` in
 *  gate-checks.ts, because the plain regex is quadratic on a long run of address characters. */
function* emails(text: string): Generator<Match> {
  for (let at = text.indexOf("@"); at !== -1; at = text.indexOf("@", at + 1)) {
    if (at === 0 || !EMAIL_LOCAL_CHAR.test(text.charAt(at - 1))) continue;
    EMAIL_DOMAIN_AT.lastIndex = at + 1;
    if (!EMAIL_DOMAIN_AT.test(text)) continue;
    let start = at - 1;
    while (start > 0 && EMAIL_LOCAL_CHAR.test(text.charAt(start - 1))) start -= 1;
    if (startsHandle(text, start - 1)) continue;
    yield { index: start, value: text.slice(start, EMAIL_DOMAIN_AT.lastIndex) };
  }
}

/** Mirrors `startsHandle` in gate-checks.ts: the first `@` of a fediverse handle, `@user@host`. */
function startsHandle(text: string, index: number): boolean {
  return text.charAt(index) === "@" && (index === 0 || !EMAIL_LOCAL_CHAR.test(text.charAt(index - 1)));
}

function regexMatches(pattern: RegExp): (text: string) => Generator<Match> {
  return function* (text) {
    for (const m of text.matchAll(pattern)) yield { index: m.index ?? 0, value: m[0] };
  };
}

/** Mirrors `blankLinkCoordinates` in gate-checks.ts, for an address that is page text. */
const LINK_ADDRESS = /(?:https?:\/\/|\bgeo:)[^\s"'<>\\]*/gi;
const LINK_COORDINATE = /(?<![\d.]|(?<!,|%2C)(?:\+|%2B))\d+\.\d{10}\b|\b[01]\d{2}\.\d{7}\b/gi;
const COUNTRY_CODE_PHONE = /^1\.[2-9]\d{9}$/;
const LINK_DECIMAL = /(?<![\d.])\d{1,3}\.\d{3,}(?![\d.])/g;

function blankLinkCoordinates(text: string): string {
  return text.replace(LINK_ADDRESS, (address) => {
    let hasOther: boolean | undefined;
    return address.replace(LINK_COORDINATE, (coordinate) => {
      if (COUNTRY_CODE_PHONE.test(coordinate)) {
        hasOther ??= (address.match(LINK_DECIMAL) ?? []).some((other) => !COUNTRY_CODE_PHONE.test(other));
        if (!hasOther) return coordinate;
      }
      return " ".repeat(coordinate.length);
    });
  });
}

const phones = regexMatches(/\b(?!(?<!tel:)1\d{9}\b)\d{3}[-.]?\d{3}[-.]?\d{4}\b/gi);

const FINDERS: Record<FindingKind, (text: string) => Iterable<Match>> = {
  email: emails,
  phone: (text) => phones(blankLinkCoordinates(text)),
  ssn: regexMatches(/\b\d{3}-\d{2}-\d{4}\b/g),
};

/** Mirrors `maskExcerpt` in gate-checks.ts. */
export function maskExcerpt(value: string): string {
  const chars = Array.from(value);
  if (chars.length >= 8) return `${chars.slice(0, 2).join("")}…${chars.slice(-2).join("")}`;
  return chars.length > 0 ? `${chars[0]}…` : "…";
}

/** Mirrors `maskDigits` in gate-checks.ts. */
export function maskDigits(value: string): string {
  const digitCount = (value.match(/\d/g) ?? []).length;
  let seen = 0;
  return value.replace(/\d/g, (digit) => (++seen > digitCount - 2 ? digit : "•"));
}

function mask(kind: FindingKind, value: string): string {
  return kind === "email" ? maskExcerpt(value) : maskDigits(value);
}

const SKIPPED_PARENTS = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE"]);

/** Finds the first match of `kind` whose mask equals `excerpt`, scrolls it into view, marks it,
 *  and reports its block. With no exact match it marks nothing: the scan reads the built HTML, so
 *  its value can be in an attribute, JSON-LD or split across elements, and the first other match
 *  of the kind may be a different value the owner shouldn't be pointed at (#2328 review). Never
 *  returns the value. */
export function revealFinding(kind: FindingKind, excerpt: string, doc: Document = document): RevealResult {
  const { found, exact: range } = findMatch(kind, excerpt, doc);
  if (!range) return { found, exact: false, blockId: null };
  const element = range.startContainer.parentElement;
  element?.scrollIntoView?.({ block: "center", behavior: "smooth" });
  mark(range, doc);
  const blockId = blockIdForElement(element);
  if (blockId) {
    const engineWin = doc.defaultView as unknown as EngineWindow | null;
    engineWin?.__anglesiteWysiwygEngine?.selection?.select?.(blockId);
  }
  return { found: true, exact: true, blockId };
}

/** Whether page text holds any match of `kind`, and the first one whose mask equals `excerpt`. */
function findMatch(kind: FindingKind, excerpt: string, doc: Document): { found: boolean; exact: Range | null } {
  const find = FINDERS[kind];
  if (!find || !doc.body) return { found: false, exact: null };

  let found = false;
  let exact: Range | null = null;
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node && !exact; node = walker.nextNode()) {
    const parent = node.parentElement;
    if (!parent || SKIPPED_PARENTS.has(parent.tagName)) continue;
    for (const m of find(node.nodeValue ?? "")) {
      found = true;
      if (mask(kind, m.value) === excerpt) {
        exact = doc.createRange();
        exact.setStart(node, m.index);
        exact.setEnd(node, m.index + m.value.length);
        break;
      }
    }
  }

  return { found, exact };
}

export type LinkFindingResult =
  | { linked: true; blockId: string }
  | { linked: false; reason: "not-found" | "already-linked" | "not-editable" | "not-applied"; blockId: string | null };

/** "Make It a Link" on a blocked-publish email finding (#2306): turns the address whose mask
 *  equals `excerpt` into a `mailto:` link through the block editor, so the change is an ordinary
 *  edit — saved to the page's source and undoable like one. Only the exact match is linked, never
 *  a guess. The safety check accepts a link whose text is its own address. Never returns the
 *  address. */
export function linkFinding(excerpt: string, doc: Document = document): LinkFindingResult {
  const range = findMatch("email", excerpt, doc).exact;
  if (!range) return { linked: false, reason: "not-found", blockId: null };
  const element = range.startContainer.parentElement;
  const blockId = blockIdForElement(element);
  if (element?.closest("a")) return { linked: false, reason: "already-linked", blockId };
  const editor = (doc.defaultView as unknown as EngineWindow | null)?.__anglesiteWysiwygRichTextEditor;
  if (!blockId || !editor) return { linked: false, reason: "not-editable", blockId };

  const address = range.toString();
  editor.enter(blockId, doc);
  if (editor.activeBlockId !== blockId) return { linked: false, reason: "not-editable", blockId };
  // Found again after `enter`: entering may re-render or normalize the block, which would leave
  // the first range on detached nodes (#2336 review). It must still be in the same block.
  const current = findMatch("email", excerpt, doc).exact;
  if (!current || blockIdForElement(current.startContainer.parentElement) !== blockId) {
    editor.exit();
    return { linked: false, reason: "not-found", blockId };
  }
  const selection = doc.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(current);
  editor.setLink(`mailto:${address}`);
  editor.exit();
  // Report success only when a mailto link to the address now holds it.
  const linkedRange = findMatch("email", excerpt, doc).exact;
  const anchor = linkedRange?.startContainer.parentElement?.closest("a");
  if (anchor?.getAttribute("href")?.toLowerCase() !== `mailto:${address}`.toLowerCase()) {
    return { linked: false, reason: "not-applied", blockId };
  }
  anchor.scrollIntoView?.({ block: "center", behavior: "smooth" });
  return { linked: true, blockId };
}

/** Marks `range` with the CSS Custom Highlight API, which changes no DOM (so the block editor's
 *  model never sees an edit). Where that API is missing, selects the range instead. */
function mark(range: Range, doc: Document): void {
  const win = doc.defaultView as
    | (Window & typeof globalThis & { Highlight?: new (...ranges: Range[]) => unknown })
    | null;
  const highlights = (win?.CSS as { highlights?: Map<string, unknown> } | undefined)?.highlights;
  if (win?.Highlight && highlights) {
    installStyles(doc);
    highlights.set(FINDING_HIGHLIGHT_NAME, new win.Highlight(range));
    clearOnInteraction(doc, () => highlights.delete(FINDING_HIGHLIGHT_NAME));
    return;
  }
  const selection = win?.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(range);
}

/** Removes the mark the first time the owner clicks, types or edits, so it never stays next to
 *  text they have already changed (#2328 review). A selection mark (no Highlight API) goes away by
 *  itself on the same actions. */
function clearOnInteraction(doc: Document, clear: () => void): void {
  const events = ["pointerdown", "keydown", "input"] as const;
  const handler = () => {
    clear();
    for (const type of events) doc.removeEventListener(type, handler, true);
  };
  for (const type of events) doc.addEventListener(type, handler, true);
}

function installStyles(doc: Document): void {
  if (doc.getElementById(STYLE_ID)) return;
  const style = doc.createElement("style");
  style.id = STYLE_ID;
  style.textContent = `::highlight(${FINDING_HIGHLIGHT_NAME}) { background-color: Mark; color: MarkText; }`;
  doc.head.appendChild(style);
}

/** The mounted block editor, reached through its window global so this always-on bridge doesn't
 *  import the engine (`mount.ts` sets it). */
interface EngineWindow {
  __anglesiteWysiwygEngine?: { selection?: { select?: (blockId: string) => void } };
  __anglesiteWysiwygRichTextEditor?: {
    readonly activeBlockId: string | null;
    enter(blockId: string, root?: ParentNode): void;
    setLink(href: string): void;
    exit(): void;
  };
}

interface RevealWindow {
  anglesite?: {
    _revealFinding?: (kind: FindingKind, excerpt: string) => RevealResult;
    _linkFinding?: (excerpt: string) => LinkFindingResult;
  };
}

/** Installs `window.anglesite._revealFinding(kind, excerpt)` and `_linkFinding(excerpt)`, called
 *  only by native. */
export function installRevealFinding(win: Window & typeof globalThis = window): void {
  const w = win as unknown as RevealWindow;
  w.anglesite = w.anglesite ?? {};
  w.anglesite._revealFinding = (kind, excerpt) => revealFinding(kind, excerpt, win.document);
  w.anglesite._linkFinding = (excerpt) => linkFinding(excerpt, win.document);
}
