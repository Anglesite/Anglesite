import type { BlockId, BlockModel, BlockNode, SourceLoc } from "../types.js";
import { BLOCK_ID_ATTR } from "../hit-test.js";

/**
 * Marks the live preview's DOM with block ids (#2239), so everything that finds a block by
 * `BLOCK_ID_ATTR` (hit-testing, the rich-text editor, the selection handle, scroll-into-view,
 * drag reorder) works on a real site, not only on the test fixtures, which render the attribute
 * themselves.
 *
 * The page is Astro's own render, so the mapping comes from what `astro dev` already stamps on
 * every element authored in an `.astro` file: `data-astro-source-file` (absolute path) and
 * `data-astro-source-loc` (`line:column` at about the end of the element's opening tag; measured
 * against `astro dev`, it can land one column past its first child's start). The page model
 * gives each node's start (`BlockNode.sourceLoc`). Within one file, an element's loc comes after
 * its own start, before the start of whatever follows it outside its subtree, and before every
 * one of its descendants' locs, so:
 *
 * - **An element written in the page** is the first stamped element of the page's file whose
 *   loc is at or after the block's start and before the next start outside the block's subtree,
 *   with the same tag name. An element that didn't render (a false conditional) matches nothing
 *   and stays unmarked, rather than taking a neighbour's element.
 * - **A manifest component** (`BlockNode.componentPath`) leaves no trace of where it was used,
 *   only its own file's elements. Its instances, in page order, pair with that file's top-level
 *   rendered elements, in DOM order — only when the counts match one-to-one. A component with
 *   several root elements, or one also rendered by a layout, is left unmarked. A component that
 *   wraps its markup in another component (`<Section><div>…</div></Section>`) is marked on its
 *   own outermost element (the `<div>`), not the wrapper's box around it, so the selection outline
 *   and drag handle can be drawn smaller than the block looks.
 *
 * Builds only render none of these attributes, so this marks nothing outside `astro dev`.
 *
 * Astro's own dev toolbar (its Audit app) copies both attributes into a private map and removes
 * them from the DOM on `DOMContentLoaded`, and Astro emits them only while the toolbar is on. The
 * template's `SOURCE_ANNOTATION_CAPTURE` (`scripts/anglesite-harness.ts`, inline in `<head>`)
 * copies them into `window.__anglesiteSourceAnnotations` first: its listener is registered before
 * the toolbar's. {@link snapshotSourceAnnotations} adds to the same map from the engine's injected
 * script, for anything still annotated by then. Neither depends on when WebKit runs the engine.
 */

const SOURCE_FILE_ATTR = "data-astro-source-file";
const SOURCE_LOC_ATTR = "data-astro-source-loc";

declare global {
  interface Window {
    /** Filled by the template's `SOURCE_ANNOTATION_CAPTURE` (`anglesite-harness.ts`), inline in
     *  `<head>` on every dev page, before Astro's dev toolbar strips the attributes. */
    __anglesiteSourceAnnotations?: WeakMap<Element, { file: string; loc: string }>;
  }
}

/** Each annotated element's `data-astro-source-*` values, captured before anything removes them.
 *  Shared with the template's head-inline capture, which runs before this script does. */
function snapshotMap(): WeakMap<Element, { file: string; loc: string }> {
  const host = globalThis as unknown as Window;
  return (host.__anglesiteSourceAnnotations ??= new WeakMap());
}

/** Copies every element's `data-astro-source-file`/`-loc` aside. Call as early as possible on a
 *  freshly loaded page; calling again picks up elements added since. */
export function snapshotSourceAnnotations(root: ParentNode): void {
  for (const el of Array.from(root.querySelectorAll(`[${SOURCE_FILE_ATTR}][${SOURCE_LOC_ATTR}]`))) {
    const file = el.getAttribute(SOURCE_FILE_ATTR);
    const loc = el.getAttribute(SOURCE_LOC_ATTR);
    if (file && loc) snapshotMap().set(el, { file, loc });
  }
}

/** The element's source annotations: live attributes when present, else the snapshot. */
function annotationsOf(el: Element): { file: string; loc: string } | undefined {
  const file = el.getAttribute(SOURCE_FILE_ATTR);
  const loc = el.getAttribute(SOURCE_LOC_ATTR);
  return file && loc ? { file, loc } : snapshotMap().get(el);
}

interface Located {
  el: Element;
  file: string;
  line: number;
  column: number;
}

/** Orders two positions; negative when `a` comes first. */
function compare(a: SourceLoc, b: SourceLoc): number {
  return a.line - b.line || a.column - b.column;
}

function parseLoc(value: string | null): SourceLoc | null {
  const match = /^(\d+):(\d+)$/.exec(value ?? "");
  return match ? { line: Number(match[1]), column: Number(match[2]) } : null;
}

/** Whether Astro's absolute `file` is the project-relative `path`. Tolerates Windows separators. */
export function sameSourceFile(file: string, path: string): boolean {
  const normalized = file.replaceAll("\\", "/");
  const relative = path.replaceAll("\\", "/").replace(/^\.\//, "");
  return normalized === relative || normalized.endsWith(`/${relative}`);
}

/** HTML or custom-element tag names; component names (`BaseLayout`) start upper-case. */
const ELEMENT_TAG = /^[a-z][a-z0-9-]*$/;

function locatedElements(root: ParentNode): Located[] {
  snapshotSourceAnnotations(root); // anything still annotated now, e.g. added since the first snapshot
  const located: Located[] = [];
  for (const el of Array.from(root.querySelectorAll("*"))) {
    const annotations = annotationsOf(el);
    const loc = annotations && parseLoc(annotations.loc);
    if (annotations && loc) located.push({ el, file: annotations.file, ...loc });
  }
  return located;
}

/** Elements this module marked, per root — so clearing never touches a block id the page
 *  rendered itself (the e2e fixtures do, and a future server-side mapping might). */
const marked = new WeakMap<ParentNode, Set<Element>>();

function mark(root: ParentNode, el: Element, id: BlockId): boolean {
  if (el.hasAttribute(BLOCK_ID_ATTR)) return false;
  el.setAttribute(BLOCK_ID_ATTR, id);
  let set = marked.get(root);
  if (!set) marked.set(root, (set = new Set()));
  set.add(el);
  return true;
}

/** Removes the block ids this module set on `root`, and only those. */
export function clearBlockIds(root: ParentNode): void {
  for (const el of marked.get(root) ?? []) el.removeAttribute(BLOCK_ID_ATTR);
  marked.delete(root);
}

/** Gives each marked element its block's new id, after an op that renumbered them (#2831). */
export function renameBlockIds(root: ParentNode, ids: ReadonlyMap<BlockId, BlockId>): void {
  let set = marked.get(root);
  if (!set) marked.set(root, (set = new Set()));
  for (const el of Array.from(root.querySelectorAll(`[${BLOCK_ID_ATTR}]`))) {
    const id = ids.get(el.getAttribute(BLOCK_ID_ATTR) ?? "");
    if (id === undefined) continue;
    el.setAttribute(BLOCK_ID_ATTR, id);
    set.add(el); // a new paragraph, which this module didn't mark, is cleared with the others
  }
}

/**
 * Re-marks `root` for `model`: clears this module's old marks, then sets `BLOCK_ID_ATTR` on each
 * block's element as described above. An element that already carries a block id it didn't set
 * is left alone. Returns the ids it marked, for logging and tests.
 */
export function stampBlockIds(model: BlockModel, root: ParentNode): BlockId[] {
  clearBlockIds(root);
  const located = locatedElements(root);
  const stamped: BlockId[] = [];
  const blocks = Object.values(model.blocks);

  // Page-authored elements.
  const pageElements = located.filter((l) => sameSourceFile(l.file, model.path)).sort(compare);
  // In source order, so a parent claims its own loc before a child whose start that loc can
  // land just past (the one-column quirk above) looks at it.
  const claimed = new Set<Element>();
  const pageBlocks = blocks
    .filter(isPageElement)
    .sort((a, b) => compare(a.sourceLoc as SourceLoc, b.sourceLoc as SourceLoc));
  for (const block of pageBlocks) {
    const start = block.sourceLoc as SourceLoc;
    const next = nextStartOutside(block, model, blocks);
    const match = pageElements.find(
      (l) => !claimed.has(l.el) && compare(l, start) >= 0 && (!next || compare(l, next) < 0),
    );
    if (!match) continue;
    if (match.el.tagName.toLowerCase() !== block.componentName.toLowerCase()) continue;
    claimed.add(match.el);
    if (mark(root, match.el, block.id)) stamped.push(block.id);
  }

  // Manifest components, one-to-one by order.
  const byPath = new Map<string, BlockNode[]>();
  for (const block of blocks) {
    if (!block.componentPath || !block.sourceLoc) continue;
    byPath.set(block.componentPath, [...(byPath.get(block.componentPath) ?? []), block]);
  }
  for (const [path, instances] of byPath) {
    const roots = located
      .filter((l) => sameSourceFile(l.file, path) && !insideSameFile(l.el, l.file))
      .map((l) => l.el);
    if (roots.length !== instances.length) continue;
    instances.sort((a, b) => compare(a.sourceLoc as SourceLoc, b.sourceLoc as SourceLoc));
    instances.forEach((block, index) => {
      const el = roots[index];
      if (el && mark(root, el, block.id)) stamped.push(block.id);
    });
  }
  return stamped;
}

/**
 * Gives each marked element of the page its block's place in `model` as its source position. An edit
 * that the page shows without a reload (#2831) moves what comes after it in the source, and the page
 * still has the positions of its render. Without this, the next `stampBlockIds` on the same page (Edit
 * Page off and on again) would mark a paragraph as the block of another one.
 */
export function refreshSourceLocs(model: BlockModel, root: ParentNode): void {
  const located = locatedElements(root).filter((l) => sameSourceFile(l.file, model.path));
  const file = located[0]?.file;
  if (file === undefined) return;
  const places = new Map<Element, string>();
  for (const el of Array.from(root.querySelectorAll(`[${BLOCK_ID_ATTR}]`))) {
    const block = model.blocks[el.getAttribute(BLOCK_ID_ATTR) ?? ""];
    if (block && isPageElement(block)) places.set(el, `${block.sourceLoc!.line}:${block.sourceLoc!.column}`);
  }
  // Not a block, or one that isn't known: its old place could now be another block's.
  for (const { el } of located) if (!places.has(el)) setAnnotations(el, null);
  for (const [el, loc] of places) setAnnotations(el, { file, loc });
}

function setAnnotations(el: Element, annotations: { file: string; loc: string } | null): void {
  el.removeAttribute(SOURCE_FILE_ATTR);
  el.removeAttribute(SOURCE_LOC_ATTR);
  if (annotations) snapshotMap().set(el, annotations);
  else snapshotMap().delete(el);
}

/** The earliest start after `block`'s own that isn't inside `block`'s subtree, or `undefined` if
 *  nothing follows it. Text starts count too: a following text node still ends the element. */
function nextStartOutside(block: BlockNode, model: BlockModel, blocks: BlockNode[]): SourceLoc | undefined {
  const start = block.sourceLoc as SourceLoc;
  const inside = new Set<string>([block.id]);
  const pending = [block];
  for (let current = pending.pop(); current; current = pending.pop()) {
    for (const childIds of Object.values(current.slots)) {
      for (const childId of childIds) {
        const child = model.blocks[childId];
        if (child && !inside.has(childId)) {
          inside.add(childId);
          pending.push(child);
        }
      }
    }
  }
  let next: SourceLoc | undefined;
  for (const other of blocks) {
    if (inside.has(other.id) || !other.sourceLoc || compare(other.sourceLoc, start) <= 0) continue;
    if (!next || compare(other.sourceLoc, next) < 0) next = other.sourceLoc;
  }
  return next;
}

/** How many of `model`'s blocks stamping could mark: page elements and manifest components with a
 *  source position. Some legitimately don't render (an empty-state branch), so it's an upper
 *  bound, used to tell "some unmarked" from "none marked at all". */
export function countMarkable(model: BlockModel): number {
  return Object.values(model.blocks).filter((b) => isPageElement(b) || (b.componentPath && b.sourceLoc)).length;
}

/** A text block counts when it names its element (`<p>`, #2393). A bare text node has no
 *  element of its own; its empty `componentName` fails the tag test below. */
function isPageElement(block: BlockNode): boolean {
  return (
    block.kind !== "fragment" &&
    block.componentPath === undefined &&
    block.sourceLoc !== undefined &&
    ELEMENT_TAG.test(block.componentName)
  );
}

/** Whether `el` sits inside another element rendered from `file` — i.e. it isn't a root of that
 *  file's render. */
function insideSameFile(el: Element, file: string): boolean {
  for (let parent = el.parentElement; parent; parent = parent.parentElement) {
    const parentFile = annotationsOf(parent)?.file;
    if (parentFile !== undefined) return parentFile === file;
  }
  return false;
}
