import { BLOCK_ID_ATTR, blockIdForElement } from "../hit-test.js";

/**
 * The 3D DOM exploder's layer model (#1999, design doc
 * `docs/superpowers/specs/2026-09-13-3d-dom-exploder-design.md` §5): a renderer-independent,
 * breadth-first flattening of the page's element tree into depth-tagged rects. It only *reads*
 * the DOM, so the CSS-transform stage (`stage.ts`) can be swapped for a `<canvas>` projection
 * without touching it (§4, §9).
 */

/** Default node cap for the CSS 3D renderer: WebKit promotes every 3D-transformed box to its own
 *  compositing layer, and a few hundred layers is the realistic ceiling for a smooth rotate (§5). */
export const DEFAULT_NODE_CAP = 300;

/** Prefix every piece of app chrome on the page carries (the engine's drag handle, toolbar,
 *  hover style, the exploder's own stage) — never part of the owner's page, so never a box. */
export const APP_CHROME_ID_PREFIX = "__anglesite-";

/** How many class names a node keeps for its label; `classCount` carries the full number. */
export const MAX_CLASSES = 3;

const SKIPPED_TAGS = new Set(["head", "script", "style", "template", "noscript", "astro-dev-toolbar"]);

export interface LayerRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface LayerNode {
  /** Position in the flat array; stable within one build. */
  index: number;
  /** Index of the parent node; `null` for the root. */
  parent: number | null;
  /** DOM ancestor count from the root; the root is 0. */
  depth: number;
  /** Document coordinates (viewport rect plus scroll offset). */
  rect: LayerRect;
  /** Lowercased tag name. */
  tag: string;
  id?: string;
  /** The first `MAX_CLASSES` class names. */
  classes: string[];
  /** Total class count, so a label can say "+2 more". */
  classCount: number;
  /** Nearest block id at or above this element (the walk `hit-test.ts` does). */
  blockId?: string;
  /** Descendants folded into this node by the cap (0 = none). */
  collapsed: number;
  /** The element itself — for lazy style reads, re-rooting and selection. */
  element: Element;
}

export interface LayerModel {
  nodes: LayerNode[];
  root: Element;
  /** `true` when the cap dropped at least one element. */
  truncated: boolean;
  /** Every non-skipped element under the root, shown or not (`300 of 2,312 shown`). */
  total: number;
}

export interface BuildLayerModelOptions {
  /** Maximum number of nodes kept; breadth-first, so the deepest leaves go first. */
  cap?: number;
  /** Whether an element renders at all. Defaults to `Element.checkVisibility()`, which answers
   *  `display: none` / `content-visibility: hidden` without a style read per node. Injectable
   *  because jsdom implements neither it nor layout. */
  isVisible?: (el: Element) => boolean;
  /** Scroll offset added to every viewport rect. Defaults to the element's window. */
  scroll?: { x: number; y: number };
  /** Whether an element that `isVisible` rejects is a `display: contents` pass-through: it draws
   *  no box of its own but its children do (Astro's `astro-island` / `astro-slot`). Asked only for
   *  elements `isVisible` rejects, so the common case costs no style read. Injectable for jsdom. */
  isPassThrough?: (el: Element) => boolean;
}

/** Whether `el` is never drawn as a box, nor walked into: non-rendering tags, app chrome, and
 *  Astro's dev toolbar (live in `astro dev` previews). */
export function isSkippedElement(el: Element): boolean {
  if (SKIPPED_TAGS.has(el.localName)) return true;
  return el.id.startsWith(APP_CHROME_ID_PREFIX);
}

function defaultIsVisible(el: Element): boolean {
  // `checkVisibility` is in every engine this bundle runs in (WebKit 17.4+, Chromium 105+);
  // a missing one (jsdom, very old engines) means "assume visible" rather than "skip everything".
  const check = (el as Element & { checkVisibility?: () => boolean }).checkVisibility;
  return typeof check === "function" ? check.call(el) : true;
}

function defaultIsPassThrough(el: Element): boolean {
  const view = el.ownerDocument.defaultView;
  return view?.getComputedStyle(el).display === "contents";
}

/** What a walk does with one child: skip it (and its subtree), draw it, or — for a
 *  `display: contents` element, which `checkVisibility()` reports as invisible because it has no
 *  box — draw nothing for it but walk straight into its children. */
type ChildKind = "skip" | "draw" | "pass-through";

function classifyChild(el: Element, isVisible: (el: Element) => boolean, isPassThrough: (el: Element) => boolean): ChildKind {
  if (isSkippedElement(el)) return "skip";
  if (isVisible(el)) return "draw";
  return isPassThrough(el) ? "pass-through" : "skip";
}

function documentRect(el: Element, scroll: { x: number; y: number }): LayerRect {
  const r = el.getBoundingClientRect();
  return { x: r.left + scroll.x, y: r.top + scroll.y, width: r.width, height: r.height };
}

/**
 * Walks `root` breadth-first into a flat `LayerModel` (§5). Every rect is read in this one pass
 * and nothing is written, so a build costs one layout. Zero-size elements are kept (they are often
 * the culprit — a collapsed `overflow: hidden` wrapper); invisible ones are dropped with their
 * subtree. When the cap is hit, each remaining subtree is counted onto its nearest kept ancestor's
 * `collapsed`.
 */
export function buildLayerModel(root: Element, options: BuildLayerModelOptions = {}): LayerModel {
  const cap = Math.max(1, options.cap ?? DEFAULT_NODE_CAP);
  const isVisible = options.isVisible ?? defaultIsVisible;
  const isPassThrough = options.isPassThrough ?? defaultIsPassThrough;
  const view = root.ownerDocument.defaultView;
  const scroll = options.scroll ?? { x: view?.scrollX ?? 0, y: view?.scrollY ?? 0 };

  const nodes: LayerNode[] = [];
  let truncated = false;
  let total = 0;
  // `blockId` is what the entry inherits: its parent node's, or a pass-through wrapper's own.
  const queue: { el: Element; parent: number | null; depth: number; blockId: string | undefined }[] = [
    { el: root, parent: null, depth: 0, blockId: blockIdForElement(root) ?? undefined },
  ];
  // Queues `el`'s children under `parent`, walking through any `display: contents` wrappers.
  const enqueueChildren = (el: Element, parent: number, depth: number, blockId: string | undefined) => {
    for (const child of Array.from(el.children)) {
      const kind = classifyChild(child, isVisible, isPassThrough);
      if (kind === "draw") queue.push({ el: child, parent, depth, blockId });
      else if (kind === "pass-through") {
        enqueueChildren(child, parent, depth, child.getAttribute(BLOCK_ID_ATTR) || blockId);
      }
    }
  };

  // Index-walked rather than `shift()`ed: shift is O(n) per call, which turns a 2,000-node page
  // into millions of moves.
  for (let head = 0; head < queue.length; head++) {
    const item = queue[head]!;
    if (nodes.length >= cap && item.parent !== null) {
      const dropped = countSubtree(item.el, isVisible, isPassThrough);
      nodes[item.parent]!.collapsed += dropped;
      total += dropped;
      truncated = true;
      continue;
    }
    const el = item.el;
    const ownBlockId = el.getAttribute(BLOCK_ID_ATTR) || undefined;
    const classes = Array.from(el.classList);
    const index = nodes.length;
    const node: LayerNode = {
      index,
      parent: item.parent,
      depth: item.depth,
      rect: documentRect(el, scroll),
      tag: el.localName,
      classes: classes.slice(0, MAX_CLASSES),
      classCount: classes.length,
      collapsed: 0,
      element: el,
    };
    if (el.id) node.id = el.id;
    const blockId = ownBlockId ?? item.blockId;
    if (blockId) node.blockId = blockId;
    nodes.push(node);
    total += 1;
    enqueueChildren(el, index, item.depth + 1, blockId);
  }
  return { nodes, root, truncated, total };
}

/** Counts `el` and every node a build would draw below it — the same rules as the build, so a
 *  pass-through wrapper adds its children but not itself. */
function countSubtree(el: Element, isVisible: (el: Element) => boolean, isPassThrough: (el: Element) => boolean): number {
  return 1 + countChildren(el, isVisible, isPassThrough);
}

function countChildren(el: Element, isVisible: (el: Element) => boolean, isPassThrough: (el: Element) => boolean): number {
  let count = 0;
  for (const child of Array.from(el.children)) {
    const kind = classifyChild(child, isVisible, isPassThrough);
    if (kind === "draw") count += countSubtree(child, isVisible, isPassThrough);
    else if (kind === "pass-through") count += countChildren(child, isVisible, isPassThrough);
  }
  return count;
}

/** One path segment: `tag#id`, else `tag.firstClass`, plus `:nth-child(n)` when a sibling would
 *  match the same segment. */
function pathSegment(el: Element): string {
  if (el.id) return `${el.localName}#${cssIdent(el.id)}`;
  const firstClass = el.classList[0];
  const base = firstClass ? `${el.localName}.${cssIdent(firstClass)}` : el.localName;
  const parent = el.parentElement;
  if (!parent) return base;
  const siblings = Array.from(parent.children);
  const ambiguous = siblings.some((s) => s !== el && s.localName === el.localName && (!firstClass || s.classList.contains(firstClass)));
  return ambiguous ? `${base}:nth-child(${siblings.indexOf(el) + 1})` : base;
}

function cssIdent(value: string): string {
  const escape = (globalThis as { CSS?: { escape?: (v: string) => string } }).CSS?.escape;
  return escape ? escape(value) : value.replace(/[^\w-]/g, (c) => `\\${c}`);
}

/**
 * The element's path below `<body>` (`main > section:nth-child(2) > div.card`) — the one formatter
 * the HUD breadcrumb, the ⌘C copy and the native pick log share (§7, §8), so they cannot drift.
 * An element with an id starts the path there, since the id already pins it.
 */
export function formatElementPath(el: Element): string {
  const body = el.ownerDocument.body;
  if (el === body) return "body";
  if (el === el.ownerDocument.documentElement) return "html";
  const segments: string[] = [];
  let node: Element | null = el;
  while (node && node !== body && node !== node.ownerDocument.documentElement) {
    segments.unshift(pathSegment(node));
    if (node.id) break;
    node = node.parentElement;
  }
  return segments.join(" > ");
}

/** The short label a box shows on hover: `div#hero.card.wide +1`. */
export function formatNodeLabel(node: Pick<LayerNode, "tag" | "id" | "classes" | "classCount">): string {
  const id = node.id ? `#${node.id}` : "";
  const classes = node.classes.map((c) => `.${c}`).join("");
  const more = node.classCount > node.classes.length ? ` +${node.classCount - node.classes.length}` : "";
  return `${node.tag}${id}${classes}${more}`;
}

/** The layout facts that usually explain a nesting surprise (§5) — read lazily, one element at a
 *  time, never for the whole model up front. */
export interface LayoutFlags {
  position: string;
  overflow: string;
  display: string;
  zIndex: string;
  transform: string;
  contain: string;
  isolation: string;
  /** `overflow` is anything but `visible` on either axis. */
  clips: boolean;
  startsStackingContext: boolean;
}

/** Reads one element's computed style into `LayoutFlags`. */
export function readLayoutFlags(el: Element): LayoutFlags {
  const view = el.ownerDocument.defaultView;
  const style = view?.getComputedStyle(el);
  const get = (prop: string) => style?.getPropertyValue(prop).trim() ?? "";
  const overflowX = get("overflow-x") || "visible";
  const overflowY = get("overflow-y") || "visible";
  const overflow = overflowX === overflowY ? overflowX : `${overflowX} ${overflowY}`;
  const parent = el.parentElement;
  const parentDisplay = parent ? view?.getComputedStyle(parent).getPropertyValue("display").trim() ?? "" : "";
  const values: StackingInputs = {
    isRoot: el === el.ownerDocument.documentElement,
    position: get("position") || "static",
    zIndex: get("z-index") || "auto",
    opacity: get("opacity") || "1",
    transform: get("transform") || "none",
    filter: get("filter") || "none",
    backdropFilter: get("backdrop-filter") || get("-webkit-backdrop-filter") || "none",
    perspective: get("perspective") || "none",
    clipPath: get("clip-path") || "none",
    mask: get("mask-image") || get("-webkit-mask-image") || "none",
    mixBlendMode: get("mix-blend-mode") || "normal",
    isolation: get("isolation") || "auto",
    contain: get("contain") || "none",
    willChange: get("will-change") || "auto",
    containerType: get("container-type") || "normal",
    parentDisplay,
  };
  return {
    position: values.position,
    overflow,
    display: get("display"),
    zIndex: values.zIndex,
    transform: values.transform,
    contain: values.contain,
    isolation: values.isolation,
    clips: overflowX !== "visible" || overflowY !== "visible",
    startsStackingContext: startsStackingContext(values),
  };
}

/** The computed values the stacking-context rule looks at (CSS 2.1 Appendix E plus the properties
 *  that have joined since). Split out so the rule is testable without a layout engine. */
export interface StackingInputs {
  isRoot: boolean;
  position: string;
  zIndex: string;
  opacity: string;
  transform: string;
  filter: string;
  backdropFilter: string;
  perspective: string;
  clipPath: string;
  mask: string;
  mixBlendMode: string;
  isolation: string;
  contain: string;
  willChange: string;
  containerType: string;
  parentDisplay: string;
}

const STACKING_WILL_CHANGE = ["opacity", "transform", "translate", "rotate", "scale", "filter", "backdrop-filter",
  "perspective", "clip-path", "mask", "mix-blend-mode", "isolation", "z-index", "position"];

/** Whether an element with these computed values starts a new stacking context (MDN's list). */
export function startsStackingContext(v: StackingInputs): boolean {
  if (v.isRoot) return true;
  const hasZ = v.zIndex !== "auto";
  if (v.position === "fixed" || v.position === "sticky") return true;
  if ((v.position === "absolute" || v.position === "relative") && hasZ) return true;
  if (hasZ && /(^|-)(flex|grid)$/.test(v.parentDisplay)) return true;
  if (Number.parseFloat(v.opacity) < 1) return true;
  if (v.transform !== "none" || v.filter !== "none" || v.backdropFilter !== "none") return true;
  if (v.perspective !== "none" || v.clipPath !== "none" || v.mask !== "none") return true;
  if (v.mixBlendMode !== "normal" || v.isolation === "isolate") return true;
  if (/\b(layout|paint|strict|content)\b/.test(v.contain)) return true;
  if (v.containerType === "size" || v.containerType === "inline-size") return true;
  const willChange = v.willChange.split(",").map((s) => s.trim());
  return willChange.some((p) => STACKING_WILL_CHANGE.includes(p));
}

/** What a pick sends to the native Debug Pane (§8): enough to name the element in one line. */
export interface ElementSummary {
  path: string;
  tag: string;
  id?: string;
  classes: string[];
  blockId?: string;
  depth: number;
  width: number;
  height: number;
  flags: LayoutFlags;
  /** The finished Debug Pane line, so native logs it as-is. */
  line: string;
}

/** Summarizes one node for a pick, reading its layout flags now. */
export function summarizeNode(node: LayerNode, flags: LayoutFlags = readLayoutFlags(node.element)): ElementSummary {
  const path = formatElementPath(node.element);
  const width = Math.round(node.rect.width);
  const height = Math.round(node.rect.height);
  const facts = [`depth ${node.depth}`, `${width}×${height}`];
  if (flags.clips) facts.push(`overflow:${flags.overflow}`);
  if (flags.position !== "static") facts.push(`position:${flags.position}`);
  if (flags.startsStackingContext) facts.push("stacking context");
  const summary: ElementSummary = {
    path,
    tag: node.tag,
    classes: node.classes,
    depth: node.depth,
    width,
    height,
    flags,
    line: `exploder: ${path} (${facts.join(", ")})`,
  };
  if (node.id) summary.id = node.id;
  if (node.blockId) summary.blockId = node.blockId;
  return summary;
}
