/**
 * Automatic typography (#2557) for an EmDash article: its Portable Text body, title and summary,
 * by the same rules and switches as a Markdown page (`typography.ts`).
 *
 * Rendering only, like the Markdown path: the article in EmDash's database keeps what its writer
 * typed. The article page passes the entry through here just before it renders it; the article
 * index, the feeds and the tag pages typeset titles and summaries only (see `typesetArticle`).
 *
 * A text block is typeset as one run of text, so a quote that opens in one span (say, bold) and
 * closes in the next still gets the right pair. polytypo reports its edits (`analyze`) rather than
 * returning new text, and each edit is applied to the span it falls in, so marks and links stay on
 * exactly the text they covered. An edit that would straddle two spans (an ellipsis typed half
 * bold) is left out. `code` spans are protected: polytypo sees them as opaque content and never
 * edits them. An inline object (anything in a block that isn't a span) stands in the joined text
 * as one protected U+FFFC, so the text on either side of it doesn't read as touching. Blocks that
 * aren't text (images, code blocks, raw HTML) are left as they are.
 */
import { analyze, type Change } from "polytypo/text";
import { typographyFor, type ResolvedTypography, type TypographyEntryFields } from "./typography";

interface Span {
  _type?: string;
  text?: unknown;
  marks?: unknown;
  [field: string]: unknown;
}

interface TextBlock {
  _type: "block";
  children: unknown[];
  [field: string]: unknown;
}

function isTextBlock(block: unknown): block is TextBlock {
  return (
    typeof block === "object" &&
    block !== null &&
    (block as { _type?: unknown })._type === "block" &&
    Array.isArray((block as { children?: unknown }).children)
  );
}

function isCode(span: Span): boolean {
  return Array.isArray(span.marks) && span.marks.includes("code");
}

/** A block child that isn't a span (a footnote reference, an inline image): it holds no text. */
function isInlineObject(child: Span): boolean {
  return typeof child._type === "string" && child._type !== "span";
}

/** What an inline object reads as in the joined text: one protected, opaque character. */
const OBJECT_REPLACEMENT = "\uFFFC";

/**
 * Punctuation that opens: Unicode's open (Ps) and initial-quote (Pi) classes, plus Spanish `¿` and
 * `¡`. A space inserted right after it (French `« `) belongs with it, not with the span that follows.
 */
const OPENING = /^[\p{Ps}\p{Pi}¿¡]$/u;

/**
 * One child's text as code points, and where it sits in the block's joined text. `locked` spans
 * (`code`, and inline objects' placeholders) are never edited.
 */
interface Segment {
  chars: string[];
  start: number;
  end: number;
  locked: boolean;
}

/**
 * The code point that will sit just before offset `at` once `changes` are applied: the last one a
 * replacement ending at `at` puts there, or else the text's own.
 */
function charBefore(at: number, text: string[], changes: Change[]): string | undefined {
  for (const change of changes) {
    if (change.start < change.end && change.end === at) {
      // A deletion leaves whatever came before it.
      return change.after === "" ? charBefore(change.start, text, changes) : Array.from(change.after).pop();
    }
  }
  return text[at - 1];
}

/**
 * The span an edit belongs to, or `-1` to leave the edit out. An edit inside one span belongs to
 * it; one that straddles two spans, or touches a locked span, is left out. An insertion at the
 * seam between two spans goes to the span after the seam (a no-break space before `!`), unless
 * what ends up just before the seam is opening punctuation (the space after a French `«`): then
 * it goes to the span before. Either way, when the preferred span is locked it goes to the other.
 */
function owner(change: Change, segments: Segment[], text: string[], changes: Change[]): number {
  const usable = (i: number) => (i >= 0 && !segments[i].locked ? i : -1);
  const filled = (s: Segment) => s.end > s.start;
  if (change.start === change.end) {
    const at = change.start;
    const inside = segments.findIndex((s) => s.start < at && at < s.end);
    if (inside >= 0) return usable(inside);
    const after = segments.findIndex((s) => filled(s) && s.start === at);
    let before = -1;
    for (let i = segments.length - 1; i >= 0; i--) {
      if (filled(segments[i]) && segments[i].end === at) {
        before = i;
        break;
      }
    }
    const opening = OPENING.test(charBefore(at, text, changes) ?? "");
    const [first, second] = opening ? [before, after] : [after, before];
    return usable(first) >= 0 ? first : usable(second);
  }
  return usable(segments.findIndex((s) => filled(s) && change.start >= s.start && change.end <= s.end));
}

/** One text block typeset, or the same block when nothing changes. */
function typesetBlock(block: TextBlock, resolved: ResolvedTypography): TextBlock {
  const segments: Segment[] = [];
  let offset = 0;
  for (const child of block.children) {
    const span = (child ?? {}) as Span;
    const object = isInlineObject(span);
    const chars = object ? [OBJECT_REPLACEMENT] : typeof span.text === "string" ? Array.from(span.text) : [];
    segments.push({ chars, start: offset, end: offset + chars.length, locked: object || isCode(span) });
    offset += chars.length;
  }
  if (segments.every((s) => s.locked || s.start === s.end)) return block;

  // Ascending, non-overlapping; touching locked spans merge into one range.
  const protect: Array<{ start: number; end: number }> = [];
  for (const s of segments) {
    if (!s.locked || s.start === s.end) continue;
    const last = protect[protect.length - 1];
    if (last && last.end === s.start) last.end = s.end;
    else protect.push({ start: s.start, end: s.end });
  }

  const codePoints = segments.flatMap((s) => s.chars);
  const changes = analyze(codePoints.join(""), { locale: resolved.locale, rules: resolved.rules, protect });
  if (changes.length === 0) return block;

  const perSpan = new Map<number, Change[]>();
  for (const change of changes) {
    const i = owner(change, segments, codePoints, changes);
    if (i < 0) continue;
    const list = perSpan.get(i) ?? [];
    list.push(change);
    perSpan.set(i, list);
  }
  if (perSpan.size === 0) return block;

  const children = block.children.map((child, i) => {
    const edits = perSpan.get(i);
    if (!edits) return child;
    const segment = segments[i];
    const chars = segment.chars.slice();
    // Last edit first, so earlier offsets stay right. At one offset the replacement goes first
    // and an insertion there after it, so the insertion lands before the replaced text.
    for (const edit of [...edits].sort((a, b) => b.start - a.start || b.end - a.end)) {
      chars.splice(edit.start - segment.start, edit.end - edit.start, ...Array.from(edit.after));
    }
    return { ...(child as Span), text: chars.join("") };
  });
  return { ...block, children };
}

/**
 * Portable Text typeset with `resolved`, or the same value when `resolved` is `null` (typography
 * off, the entry opted out, or a language polytypo has no rules for) or the value isn't an array
 * of blocks. Only blocks that change are copied; the input is never modified.
 */
export function typesetPortableText<T>(value: T, resolved: ResolvedTypography | null): T {
  if (resolved === null || !Array.isArray(value)) return value;
  let changed = false;
  const blocks = value.map((block: unknown) => {
    if (!isTextBlock(block)) return block;
    const next = typesetBlock(block, resolved);
    if (next !== block) changed = true;
    return next;
  });
  return (changed ? blocks : value) as T;
}

/** The fields of an EmDash article this module typesets, plus whatever else the entry carries. */
export interface TypesettableArticle extends TypographyEntryFields {
  title?: unknown;
  summary?: unknown;
  content?: unknown;
}

/** How `typesetArticle` works on one article. */
export interface ArticleTypesetOptions {
  /** The rules to use; by default this site's, for the article's language. */
  resolved?: ResolvedTypography | null;
  /**
   * Whether to typeset the body as well as the title and summary (default `true`). A listing that
   * shows only titles and summaries, or a feed of many articles, passes `false`: a 1,000-word body
   * takes polytypo about 2 ms, and a Worker on Cloudflare's free plan gets 10 ms of CPU a request.
   */
  body?: boolean;
}

/**
 * An EmDash article's data with its title, summary and (unless `body: false`) body typeset for
 * this site, ready to render. Pass the result on in place of the original. Bylines, tags and
 * image text are left as written.
 */
export function typesetArticle<T extends TypesettableArticle>(
  data: T,
  { resolved = typographyFor(data), body = true }: ArticleTypesetOptions = {},
): T {
  if (resolved === null) return data;
  const next: TypesettableArticle = { ...data };
  if (typeof data.title === "string" && data.title !== "") next.title = typesetText(data.title, resolved);
  if (typeof data.summary === "string" && data.summary !== "") next.summary = typesetText(data.summary, resolved);
  if (body && data.content !== undefined) next.content = typesetPortableText(data.content, resolved);
  return next as T;
}

/** A plain string typeset with `resolved`, through the same `analyze` the body uses. */
function typesetText(text: string, resolved: ResolvedTypography): string {
  const block: TextBlock = { _type: "block", children: [{ _type: "span", text }] };
  const span = typesetBlock(block, resolved).children[0] as Span;
  return span.text as string;
}
