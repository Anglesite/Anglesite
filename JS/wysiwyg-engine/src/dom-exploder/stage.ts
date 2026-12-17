import { BLOCK_ID_ATTR } from "../hit-test.js";
import type { BlockModel } from "../types.js";
import {
  APP_CHROME_ID_PREFIX,
  DEFAULT_NODE_CAP,
  buildLayerModel,
  formatElementPath,
  formatNodeLabel,
  readLayoutFlags,
  summarizeNode,
} from "./layer-model.js";
import type { ElementSummary, LayerModel, LayerNode, LayoutFlags } from "./layer-model.js";
import { ancestorChain, currentRoot, popRoot, pushRoot, walk } from "./tree-walk.js";
import type { RootStack } from "./tree-walk.js";
import {
  MAX_SPACING,
  commandForKey,
  depthHue,
  initialViewState,
  panBy,
  resetView,
  rotateBy,
  setDepthLimit,
  setSpacing,
  stageTransform,
  stepSpacing,
  toggleFlatten,
  toggleHighlightStacking,
  zoomAt,
} from "./controls.js";
import type { ExploderCommand, Size, ViewState } from "./controls.js";

/**
 * The 3D DOM exploder's renderer (#1999, design doc
 * `docs/superpowers/specs/2026-09-13-3d-dom-exploder-design.md` §6–§10): turns a `LayerModel` into
 * a CSS 3D stage of translucent boxes plus an in-page HUD, and handles the pointer and keyboard.
 * Everything it adds lives in one element appended to `<html>` — a sibling of `<body>`, so the
 * page's own DOM is never written and the mutation observer on `<body>` never sees the stage.
 */

/** The stage container's id. Starts with the app-chrome prefix, so the layer model skips it. */
export const EXPLODER_ID = `${APP_CHROME_ID_PREFIX}dom-exploder`;

/** Rebuild delay after a DOM mutation, resize or scroll (§9). */
export const REBUILD_DEBOUNCE_MS = 250;

/** How long opening animates the spacing from 0 (§6); 0 under `prefers-reduced-motion`. */
export const OPEN_ANIMATION_MS = 200;

/** A pointer that moves less than this between press and release is a click, not a drag. */
const DRAG_THRESHOLD_PX = 3;

/** Same accent as the editor's drop indicator and selection, so the two views agree (§6). */
const SELECTION_ACCENT = "#0a84ff";

/** Messages the exploder posts to the native host (§8). */
export type DomExploderMessage = { type: "state"; open: boolean } | { type: "pick"; summary: ElementSummary };

/** The slice of `WysiwygEngine` the exploder uses when the block editor is mounted (§7). */
export interface ExploderEngine {
  selection: { readonly current: string | null; select(blockId: string | null): void };
  modelSync?: { readonly current: BlockModel };
}

export interface DomExploderOptions {
  doc?: Document;
  /** The mounted block engine, if any — looked up on each use, since it mounts and unmounts. */
  engine?: () => ExploderEngine | undefined;
  /** Where state and pick messages go. Defaults to the `domExploder` script-message handler. */
  post?: (message: DomExploderMessage) => void;
  cap?: number;
  /** Visibility test for the layer model (jsdom has no `checkVisibility`). */
  isVisible?: (el: Element) => boolean;
  debounceMs?: number;
}

interface WebKitWindow {
  webkit?: { messageHandlers?: { domExploder?: { postMessage(body: unknown): void } } };
}

function defaultPost(doc: Document): (message: DomExploderMessage) => void {
  return (message) => {
    const view = doc.defaultView as (Window & WebKitWindow) | null;
    view?.webkit?.messageHandlers?.domExploder?.postMessage(message);
  };
}

const STYLES = `
#${EXPLODER_ID} { position: fixed; inset: 0; z-index: 2147483647; perspective: 1800px;
  perspective-origin: 50% 50%; overflow: hidden; pointer-events: auto; touch-action: none;
  cursor: grab; font: 12px/1.4 -apple-system, system-ui, sans-serif; color: #f2f2f7;
  user-select: none; -webkit-user-select: none; }
#${EXPLODER_ID}.dragging { cursor: grabbing; }
#${EXPLODER_ID} .scrim { position: absolute; inset: 0; background: rgba(0, 0, 0, 0.55); }
#${EXPLODER_ID} .stage { position: absolute; left: 0; top: 0; transform-style: preserve-3d;
  transform-origin: 0 0; }
#${EXPLODER_ID} .box { position: absolute; box-sizing: border-box;
  border: 1px solid hsla(var(--hue), 70%, 55%, 0.8); background: hsla(var(--hue), 70%, 55%, 0.18);
  transition: transform ${OPEN_ANIMATION_MS}ms ease-out; }
#${EXPLODER_ID}.reduced-motion .box { transition: none; }
#${EXPLODER_ID} .box.zero { width: 8px !important; height: 8px !important; margin: -4px 0 0 -4px;
  background: transparent; border-width: 2px; }
#${EXPLODER_ID} .box.hovered { background: hsla(var(--hue), 70%, 55%, 0.4); }
#${EXPLODER_ID} .box.stacking { box-shadow: inset 0 0 0 2px #ffd60a; }
#${EXPLODER_ID} .box.selected { border: 2px solid ${SELECTION_ACCENT}; }
#${EXPLODER_ID} .box.focused { outline: 2px solid #ffffff; outline-offset: 1px; }
#${EXPLODER_ID} .box.hidden-by-depth { display: none; }
#${EXPLODER_ID} .badge { position: absolute; right: 0; top: 0; padding: 0 4px; border-radius: 3px;
  background: #1c1c1e; color: #f2f2f7; font-size: 10px; line-height: 14px; }
#${EXPLODER_ID} .label { position: absolute; display: none; padding: 2px 6px; border-radius: 4px;
  background: #1c1c1e; color: #f2f2f7; white-space: nowrap; pointer-events: none; }
#${EXPLODER_ID} .hud { position: absolute; top: 12px; right: 12px; width: 300px; max-height: calc(100% - 24px);
  overflow: auto; box-sizing: border-box; padding: 10px 12px; border-radius: 8px; background: #1c1c1e;
  border: 1px solid #3a3a3c; box-shadow: 0 4px 16px rgba(0, 0, 0, 0.4); cursor: default;
  user-select: text; -webkit-user-select: text; }
#${EXPLODER_ID} .hud h2 { margin: 0 0 6px; font-size: 13px; font-weight: 600; }
#${EXPLODER_ID} .hud ol { list-style: none; margin: 0 0 6px; padding: 0; display: flex; flex-wrap: wrap; gap: 2px; }
#${EXPLODER_ID} .hud ol li + li::before { content: "›"; padding: 0 2px; color: #8e8e93; }
#${EXPLODER_ID} .hud button { font: inherit; color: #f2f2f7; background: #2c2c2e; border: 1px solid #48484a;
  border-radius: 4px; padding: 1px 6px; cursor: pointer; }
#${EXPLODER_ID} .hud button[aria-current="true"] { border-color: ${SELECTION_ACCENT}; }
#${EXPLODER_ID} .hud dl { display: grid; grid-template-columns: auto 1fr; gap: 2px 8px; margin: 0 0 8px; }
#${EXPLODER_ID} .hud dt { color: #8e8e93; }
#${EXPLODER_ID} .hud dd { margin: 0; word-break: break-all; }
#${EXPLODER_ID} .hud .controls { display: grid; gap: 4px; }
#${EXPLODER_ID} .hud .controls label { display: flex; align-items: center; gap: 6px; }
#${EXPLODER_ID} .hud .controls input[type="range"] { flex: 1; }
#${EXPLODER_ID} .hud .hint { color: #8e8e93; margin: 6px 0 0; }
#${EXPLODER_ID} .hud .footer { display: flex; justify-content: space-between; align-items: center; margin-top: 6px; }
#${EXPLODER_ID} .visually-hidden { position: absolute; width: 1px; height: 1px; overflow: hidden;
  clip: rect(0 0 0 0); white-space: nowrap; }
`;

/** Events the stage swallows so the page's own document-level listeners (the editor's click-to-
 *  select, hover outline, keyboard navigation, context menu) never see gestures meant for it. */
const SWALLOWED_EVENTS = ["click", "dblclick", "pointerdown", "pointerup", "mousedown", "mouseup", "mouseover",
  "mouseout", "contextmenu", "keydown", "keyup", "wheel"] as const;

interface DragState {
  pointerId: number;
  startX: number;
  startY: number;
  lastX: number;
  lastY: number;
  pan: boolean;
  moved: boolean;
}

export class DomExploder {
  readonly #doc: Document;
  readonly #engine: () => ExploderEngine | undefined;
  readonly #post: (message: DomExploderMessage) => void;
  readonly #cap: number;
  readonly #isVisible: ((el: Element) => boolean) | undefined;
  readonly #debounceMs: number;

  #container: HTMLElement | null = null;
  #stage: HTMLElement | null = null;
  #label: HTMLElement | null = null;
  #hud: HudElements | null = null;
  #boxes = new WeakMap<Element, HTMLElement>();
  #liveBoxes = new Set<HTMLElement>();
  #model: LayerModel | null = null;
  #roots: RootStack = [];
  #focused = 0;
  #hovered: number | null = null;
  #view: ViewState | null = null;
  #docSize: Size = { width: 0, height: 0 };
  #flags = new Map<Element, LayoutFlags>();
  #drag: DragState | null = null;
  #suppressClick = false;
  #rebuildTimer: ReturnType<typeof setTimeout> | null = null;
  #rebuildPending = false;
  #mutationObserver: MutationObserver | null = null;
  #resizeObserver: ResizeObserver | null = null;
  #restoreFocus: Element | null = null;
  #reducedMotion = false;
  #disposers: (() => void)[] = [];

  constructor(options: DomExploderOptions = {}) {
    this.#doc = options.doc ?? document;
    this.#engine = options.engine ?? (() => undefined);
    this.#post = options.post ?? defaultPost(this.#doc);
    this.#cap = options.cap ?? DEFAULT_NODE_CAP;
    this.#isVisible = options.isVisible;
    this.#debounceMs = options.debounceMs ?? REBUILD_DEBOUNCE_MS;
  }

  get isOpen(): boolean {
    return this.#container !== null;
  }

  /** The current layer model, for tests and the native pick log. */
  get model(): LayerModel | null {
    return this.#model;
  }

  get focusedIndex(): number {
    return this.#focused;
  }

  get view(): ViewState | null {
    return this.#view;
  }

  /** Opens the view over `root` (default `<body>`). Opening an open exploder does nothing. */
  open(root: Element | null = this.#doc.body): void {
    if (this.#container || !root) return;
    const view = this.#doc.defaultView;
    this.#reducedMotion = view?.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false;
    this.#restoreFocus = this.#doc.activeElement;
    this.#roots = [root];
    this.#focused = 0;
    this.#hovered = null;
    this.#flags.clear();

    // Read first (§5 "one read pass"), then build the chrome.
    this.#model = this.#buildModel(root);
    this.#docSize = this.#readDocSize();
    this.#view = initialViewState(this.#docSize, this.#viewportSize());

    this.#createChrome();
    this.#syncBoxes();
    this.#applyView({ animateOpen: !this.#reducedMotion });
    this.#renderHud();
    this.#observe();
    this.#hud?.dialog.focus({ preventScroll: true });
    this.#post({ type: "state", open: true });
  }

  /** Removes the stage and every listener; the page is left exactly as it was. */
  close(): void {
    if (!this.#container) return;
    for (const dispose of this.#disposers.splice(0)) dispose();
    this.#mutationObserver?.disconnect();
    this.#mutationObserver = null;
    this.#resizeObserver?.disconnect();
    this.#resizeObserver = null;
    if (this.#rebuildTimer) clearTimeout(this.#rebuildTimer);
    this.#rebuildTimer = null;
    this.#rebuildPending = false;
    this.#container.remove();
    this.#container = null;
    this.#stage = null;
    this.#label = null;
    this.#hud = null;
    this.#boxes = new WeakMap();
    this.#liveBoxes.clear();
    this.#flags.clear();
    this.#model = null;
    this.#view = null;
    this.#drag = null;
    this.#roots = [];
    const restore = this.#restoreFocus as HTMLElement | null;
    this.#restoreFocus = null;
    if (restore?.isConnected && typeof restore.focus === "function") restore.focus({ preventScroll: true });
    this.#post({ type: "state", open: false });
  }

  /** Opens or closes; returns whether it is open afterwards (what the native menu mirrors). */
  toggle(): boolean {
    if (this.isOpen) this.close();
    else this.open();
    return this.isOpen;
  }

  /** Runs one keyboard command, as the HUD's key handler does. Public for tests and the host. */
  run(command: ExploderCommand): void {
    const model = this.#model;
    const view = this.#view;
    if (!model || !view) return;
    switch (command.kind) {
      case "walk":
        this.#focus(walk(model, this.#focused, command.direction), { announce: true });
        return;
      case "select":
        this.#pick(this.#focused);
        return;
      case "spacing":
        this.#setView(stepSpacing(view, command.direction));
        return;
      case "flatten":
        this.#setView(toggleFlatten(view));
        return;
      case "reset":
        this.#setView(resetView(view, this.#docSize, this.#viewportSize()));
        return;
      case "reroot": {
        const node = model.nodes[this.#focused];
        if (node) this.#reroot(pushRoot(this.#roots, node.element), null);
        return;
      }
      case "pop-root": {
        const leaving = currentRoot(this.#roots) ?? null;
        this.#reroot(popRoot(this.#roots), leaving);
        return;
      }
      case "copy-path":
        this.#copyPath();
        return;
      case "close":
        this.close();
        return;
    }
  }

  /** Rebuilds now rather than after the debounce (tests, and after re-rooting). */
  rebuild(): void {
    if (!this.#container) return;
    if (this.#rebuildTimer) clearTimeout(this.#rebuildTimer);
    this.#rebuildTimer = null;
    this.#rebuildPending = false;
    // A re-rooted element that the page has since removed (HMR, a route change) pops away.
    while (this.#roots.length > 1 && !currentRoot(this.#roots)?.isConnected) this.#roots = popRoot(this.#roots);
    const root = currentRoot(this.#roots);
    if (!root) return;
    const focusedElement = this.#model?.nodes[this.#focused]?.element;
    this.#model = this.#buildModel(root);
    this.#docSize = this.#readDocSize();
    this.#flags.clear();
    const kept = focusedElement ? this.#model.nodes.find((n) => n.element === focusedElement) : undefined;
    this.#focused = kept?.index ?? 0;
    this.#hovered = null;
    this.#syncBoxes();
    this.#applyView({ animateOpen: false });
    this.#renderHud();
  }

  // MARK: - Model

  #buildModel(root: Element): LayerModel {
    const options: Parameters<typeof buildLayerModel>[1] = { cap: this.#cap };
    if (this.#isVisible) options.isVisible = this.#isVisible;
    return buildLayerModel(root, options);
  }

  #readDocSize(): Size {
    const el = this.#doc.documentElement;
    return { width: el.scrollWidth, height: el.scrollHeight };
  }

  #viewportSize(): Size {
    const view = this.#doc.defaultView;
    return { width: view?.innerWidth ?? 0, height: view?.innerHeight ?? 0 };
  }

  #flagsFor(node: LayerNode): LayoutFlags {
    let flags = this.#flags.get(node.element);
    if (!flags) {
      flags = readLayoutFlags(node.element);
      this.#flags.set(node.element, flags);
    }
    return flags;
  }

  // MARK: - Chrome

  #createChrome(): void {
    const doc = this.#doc;
    const container = doc.createElement("div");
    container.id = EXPLODER_ID;
    if (this.#reducedMotion) container.classList.add("reduced-motion");

    const style = doc.createElement("style");
    style.textContent = STYLES;
    container.append(style);

    const scrim = doc.createElement("div");
    scrim.className = "scrim";
    scrim.setAttribute("aria-hidden", "true");

    const stage = doc.createElement("div");
    stage.className = "stage";
    stage.setAttribute("aria-hidden", "true");

    const label = doc.createElement("div");
    label.className = "label";
    label.setAttribute("aria-hidden", "true");

    const hud = buildHud(doc);
    container.append(scrim, stage, label, hud.dialog);
    // On <html>, not <body>: the page's DOM is never written, and the <body> observer (§9) never
    // fires for the stage's own changes.
    doc.documentElement.append(container);

    this.#container = container;
    this.#stage = stage;
    this.#label = label;
    this.#hud = hud;
    this.#wireEvents(container, hud);
  }

  #syncBoxes(): void {
    const stage = this.#stage;
    const model = this.#model;
    if (!stage || !model) return;
    const live = new Set<HTMLElement>();
    for (const node of model.nodes) {
      let box = this.#boxes.get(node.element);
      if (!box) {
        box = this.#doc.createElement("div");
        box.className = "box";
        this.#boxes.set(node.element, box);
        stage.append(box);
      }
      live.add(box);
      box.dataset.index = String(node.index);
      box.dataset.depth = String(node.depth);
      box.style.setProperty("--hue", String(depthHue(node.depth)));
      box.style.left = `${node.rect.x}px`;
      box.style.top = `${node.rect.y}px`;
      box.style.width = `${node.rect.width}px`;
      box.style.height = `${node.rect.height}px`;
      box.classList.toggle("zero", node.rect.width === 0 || node.rect.height === 0);
      this.#renderBadge(box, node.collapsed);
    }
    for (const box of this.#liveBoxes) if (!live.has(box)) box.remove();
    this.#liveBoxes = live;
    stage.style.width = `${this.#docSize.width}px`;
    stage.style.height = `${this.#docSize.height}px`;
    this.#renderBoxStates();
  }

  #renderBadge(box: HTMLElement, collapsed: number): void {
    let badge = box.querySelector<HTMLElement>(":scope > .badge");
    if (collapsed <= 0) {
      badge?.remove();
      return;
    }
    if (!badge) {
      badge = this.#doc.createElement("span");
      badge.className = "badge";
      box.append(badge);
    }
    badge.textContent = `+${collapsed.toLocaleString("en-US")}`;
  }

  /** Classes that depend on focus, hover, selection, the depth limit and the stacking toggle. */
  #renderBoxStates(): void {
    const model = this.#model;
    const view = this.#view;
    if (!model || !view) return;
    const selected = this.#engine()?.selection.current ?? null;
    for (const node of model.nodes) {
      const box = this.#boxes.get(node.element);
      if (!box) continue;
      box.classList.toggle("focused", node.index === this.#focused);
      box.classList.toggle("hovered", node.index === this.#hovered);
      box.classList.toggle("selected", selected !== null && node.element.getAttribute(BLOCK_ID_ATTR) === selected);
      box.classList.toggle("hidden-by-depth", view.depthLimit !== null && node.depth > view.depthLimit);
      box.classList.toggle("stacking", view.highlightStacking && this.#flagsFor(node).startsStackingContext);
    }
  }

  #applyView({ animateOpen }: { animateOpen: boolean }): void {
    const view = this.#view;
    const stage = this.#stage;
    if (!view || !stage) return;
    stage.style.transform = stageTransform(view, this.#docSize);
    if (!animateOpen) {
      this.#applySpacing(view.spacing);
      return;
    }
    // §6: open flat, then spread over 200ms, so the eye tracks which box came from where.
    this.#applySpacing(0);
    const win = this.#doc.defaultView;
    const raf = win?.requestAnimationFrame?.bind(win) ?? ((cb: FrameRequestCallback) => setTimeout(() => cb(0), 16));
    raf(() => raf(() => {
      if (this.#view && this.#stage === stage) this.#applySpacing(this.#view.spacing);
    }));
  }

  #applySpacing(spacing: number): void {
    const model = this.#model;
    if (!model) return;
    for (const node of model.nodes) {
      const box = this.#boxes.get(node.element);
      if (!box) continue;
      const zero = node.rect.width === 0 || node.rect.height === 0;
      box.style.transform = `translateZ(${node.depth * spacing}px)${zero ? " rotate(45deg)" : ""}`;
    }
  }

  #setView(next: ViewState): void {
    const previous = this.#view;
    this.#view = next;
    if (!this.#stage) return;
    this.#stage.style.transform = stageTransform(next, this.#docSize);
    if (previous?.spacing !== next.spacing) this.#applySpacing(next.spacing);
    if (previous?.depthLimit !== next.depthLimit || previous?.highlightStacking !== next.highlightStacking) {
      this.#renderBoxStates();
    }
    this.#renderControls();
  }

  // MARK: - HUD

  #renderHud(): void {
    this.#renderDetail();
    this.#renderControls();
  }

  #renderDetail(): void {
    const hud = this.#hud;
    const model = this.#model;
    const node = model?.nodes[this.#focused];
    if (!hud || !model || !node) return;
    const doc = this.#doc;

    hud.breadcrumb.replaceChildren();
    if (this.#roots.length > 1) {
      const back = doc.createElement("li");
      const button = doc.createElement("button");
      button.type = "button";
      button.textContent = "↩ Previous root";
      button.addEventListener("click", () => this.run({ kind: "pop-root" }));
      back.append(button);
      hud.breadcrumb.append(back);
    }
    for (const index of ancestorChain(model, node.index)) {
      const crumbNode = model.nodes[index];
      if (!crumbNode) continue;
      const item = doc.createElement("li");
      const button = doc.createElement("button");
      button.type = "button";
      button.textContent = formatNodeLabel(crumbNode);
      if (index === node.index) button.setAttribute("aria-current", "true");
      button.addEventListener("click", () => this.#focus(index, { announce: true }));
      item.append(button);
      hud.breadcrumb.append(item);
    }

    const flags = this.#flagsFor(node);
    const rows: [string, string][] = [
      ["Element", formatNodeLabel(node)],
      ["Path", formatElementPath(node.element)],
    ];
    if (node.blockId) {
      const component = this.#engine()?.modelSync?.current.blocks[node.blockId]?.componentName;
      rows.push(["Block", component ? `${node.blockId} (${component})` : node.blockId]);
    }
    const r = node.rect;
    rows.push(
      ["Size", `${Math.round(r.width)}×${Math.round(r.height)} at ${Math.round(r.x)}, ${Math.round(r.y)}`],
      ["Depth", String(node.depth)],
      ["Clips", flags.clips ? `Yes, it clips its content (overflow: ${flags.overflow})` : "No (overflow: visible)"],
      ["Stacking", flags.startsStackingContext ? "Yes, it starts a stacking context" : "No"],
      ["Position", flags.position],
      ["Display", flags.display],
      ["z-index", flags.zIndex],
      ["Transform", flags.transform],
      ["Contain", flags.contain],
      ["Isolation", flags.isolation],
    );
    if (node.collapsed > 0) {
      rows.push(["Hidden", `${node.collapsed.toLocaleString("en-US")} deeper elements. Press D or double-click to explore them.`]);
    }
    hud.detail.replaceChildren(...rows.flatMap(([term, value]) => {
      const dt = doc.createElement("dt");
      dt.textContent = term;
      const dd = doc.createElement("dd");
      dd.textContent = value;
      return [dt, dd];
    }));
  }

  #renderControls(): void {
    const hud = this.#hud;
    const view = this.#view;
    const model = this.#model;
    if (!hud || !view || !model) return;
    const maxDepth = model.nodes.reduce((max, n) => Math.max(max, n.depth), 0);
    hud.spacing.max = String(MAX_SPACING);
    hud.spacing.value = String(view.spacing);
    hud.spacingValue.textContent = `${view.spacing}px`;
    hud.depth.max = String(maxDepth);
    hud.depth.value = String(view.depthLimit ?? maxDepth);
    hud.depthValue.textContent = view.depthLimit === null ? "All" : String(view.depthLimit);
    hud.stacking.checked = view.highlightStacking;
    const shown = model.nodes.length.toLocaleString("en-US");
    hud.count.textContent = model.truncated
      ? `${shown} of ${model.total.toLocaleString("en-US")} shown`
      : `${shown} elements`;
  }

  #focus(index: number, { announce }: { announce: boolean }): void {
    const node = this.#model?.nodes[index];
    if (!node) return;
    this.#focused = index;
    this.#renderBoxStates();
    this.#renderDetail();
    if (announce && this.#hud) {
      const r = node.rect;
      this.#hud.live.textContent =
        `${formatNodeLabel(node)}, depth ${node.depth}, ${Math.round(r.width)} by ${Math.round(r.height)}`;
    }
  }

  /** Click / ⏎: focus the box, select its block when the editor is mounted, log the pick (§7–§8). */
  #pick(index: number): void {
    const node = this.#model?.nodes[index];
    if (!node) return;
    if (index !== this.#focused) this.#focus(index, { announce: true });
    const engine = this.#engine();
    if (engine && node.blockId) engine.selection.select(node.blockId);
    this.#renderBoxStates();
    this.#post({ type: "pick", summary: summarizeNode(node, this.#flagsFor(node)) });
  }

  #reroot(stack: RootStack, focusElement: Element | null): void {
    if (stack === this.#roots) return;
    this.#roots = stack;
    this.#model = null;
    this.rebuild();
    const model = this.#model as LayerModel | null;
    const target = focusElement ? model?.nodes.find((n) => n.element === focusElement) : undefined;
    this.#focus(target?.index ?? 0, { announce: true });
  }

  #copyPath(): void {
    const node = this.#model?.nodes[this.#focused];
    if (!node) return;
    const path = formatElementPath(node.element);
    const clipboard = this.#doc.defaultView?.navigator.clipboard;
    const announce = (text: string) => {
      if (this.#hud) this.#hud.live.textContent = text;
    };
    if (!clipboard) {
      announce(`Couldn't copy. Path: ${path}`);
      return;
    }
    clipboard.writeText(path).then(() => announce(`Copied ${path}`), () => announce(`Couldn't copy. Path: ${path}`));
  }

  // MARK: - Events

  #listen<K extends keyof HTMLElementEventMap>(
    target: HTMLElement,
    type: K,
    handler: (event: HTMLElementEventMap[K]) => void,
    options?: AddEventListenerOptions,
  ): void {
    target.addEventListener(type, handler, options);
    this.#disposers.push(() => target.removeEventListener(type, handler, options));
  }

  #wireEvents(container: HTMLElement, hud: HudElements): void {
    // Bubble phase on the container: by then the stage's own handlers below have run.
    for (const type of SWALLOWED_EVENTS) this.#listen(container, type, (event) => event.stopPropagation());

    this.#listen(container, "keydown", (event) => this.#onKeyDown(event, hud), { capture: true });
    // Pressing on the stage must not take focus out of the HUD, or the keyboard stops working.
    this.#listen(container, "mousedown", (event) => {
      if (!isInside(event.target, hud.dialog)) event.preventDefault();
    });
    // A modal dialog (§10): focus that lands anywhere else while open comes back to the HUD.
    const onFocusIn = (event: FocusEvent) => {
      if (!isInside(event.target, container)) hud.dialog.focus({ preventScroll: true });
    };
    this.#doc.addEventListener("focusin", onFocusIn);
    this.#disposers.push(() => this.#doc.removeEventListener("focusin", onFocusIn));
    this.#listen(container, "pointerdown", (event) => this.#onPointerDown(event));
    this.#listen(container, "pointermove", (event) => this.#onPointerMove(event));
    this.#listen(container, "pointerup", (event) => this.#onPointerUp(event));
    this.#listen(container, "pointercancel", (event) => this.#onPointerUp(event));
    this.#listen(container, "pointerleave", () => this.#setHover(null, null));
    this.#listen(container, "click", (event) => {
      if (this.#suppressClick) {
        this.#suppressClick = false;
        return;
      }
      // A double-click's second click (`detail` 2) is the re-root gesture, not a second pick: one
      // double-click must log one pick, not two.
      if (event.detail > 1) return;
      const index = this.#boxIndex(event.target);
      if (index !== null) this.#pick(index);
    });
    this.#listen(container, "dblclick", (event) => {
      const index = this.#boxIndex(event.target);
      const node = index === null ? undefined : this.#model?.nodes[index];
      if (node) this.#reroot(pushRoot(this.#roots, node.element), null);
    });
    this.#listen(container, "wheel", (event) => {
      if (isInside(event.target, hud.dialog)) return;
      event.preventDefault();
      if (!this.#view) return;
      // Trackpad pinch arrives as a ctrl-wheel with small deltas; scale it up to feel the same.
      const delta = event.ctrlKey ? event.deltaY * 8 : event.deltaY;
      this.#setView(zoomAt(this.#view, Math.exp(-delta * 0.0015), event.clientX, event.clientY));
    }, { passive: false });

    hud.done.addEventListener("click", () => this.close());
    hud.spacing.addEventListener("input", () => {
      if (this.#view) this.#setView(setSpacing(this.#view, Number(hud.spacing.value)));
    });
    hud.depth.addEventListener("input", () => {
      if (!this.#view || !this.#model) return;
      this.#setView(setDepthLimit(this.#view, Number(hud.depth.value), Number(hud.depth.max)));
    });
    hud.stacking.addEventListener("change", () => {
      if (this.#view) this.#setView(toggleHighlightStacking(this.#view));
    });
  }

  #onKeyDown(event: KeyboardEvent, hud: HudElements): void {
    if (event.key === "Tab") {
      trapTab(event, hud.dialog);
      return;
    }
    const target = event.target as Element | null;
    const tag = target?.localName;
    // Sliders and buttons keep their own arrows / Enter / Space, as a keyboard user expects.
    if ((tag === "input" || tag === "button") && /^(Arrow|Enter$| $|Home$|End$|PageUp$|PageDown$)/.test(event.key)) return;
    const command = commandForKey(event);
    if (!command) return;
    event.preventDefault();
    this.run(command);
  }

  #onPointerDown(event: PointerEvent): void {
    if (event.button !== 0 || isInside(event.target, this.#hud?.dialog ?? null)) return;
    this.#drag = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      lastX: event.clientX,
      lastY: event.clientY,
      pan: event.shiftKey || event.altKey,
      moved: false,
    };
    this.#suppressClick = false;
  }

  #onPointerMove(event: PointerEvent): void {
    const drag = this.#drag;
    if (!drag || drag.pointerId !== event.pointerId) {
      if (!isInside(event.target, this.#hud?.dialog ?? null)) {
        this.#setHover(this.#boxIndex(event.target), event);
      }
      return;
    }
    if (!drag.moved && Math.hypot(event.clientX - drag.startX, event.clientY - drag.startY) < DRAG_THRESHOLD_PX) return;
    if (!drag.moved) {
      drag.moved = true;
      this.#container?.classList.add("dragging");
      this.#setHover(null, null);
      try {
        this.#container?.setPointerCapture(event.pointerId);
      } catch {
        // A synthetic pointer (tests) has no capture to take; the drag still works without it.
      }
    }
    const dx = event.clientX - drag.lastX;
    const dy = event.clientY - drag.lastY;
    drag.lastX = event.clientX;
    drag.lastY = event.clientY;
    if (this.#view) this.#setView(drag.pan ? panBy(this.#view, dx, dy) : rotateBy(this.#view, dx, dy));
  }

  #onPointerUp(event: PointerEvent): void {
    const drag = this.#drag;
    if (!drag || drag.pointerId !== event.pointerId) return;
    this.#drag = null;
    this.#container?.classList.remove("dragging");
    // A drag ends with a click on whatever is under the pointer; that click is not a pick.
    if (drag.moved) this.#suppressClick = true;
  }

  #setHover(index: number | null, event: PointerEvent | null): void {
    const label = this.#label;
    if (index !== this.#hovered) {
      this.#hovered = index;
      this.#renderBoxStates();
    }
    const node = index === null ? undefined : this.#model?.nodes[index];
    if (!label) return;
    if (!node || !event) {
      label.style.display = "none";
      return;
    }
    const r = node.rect;
    label.textContent = `${formatNodeLabel(node)} · depth ${node.depth} · ${Math.round(r.width)}×${Math.round(r.height)}`;
    label.style.display = "block";
    label.style.left = `${event.clientX + 12}px`;
    label.style.top = `${event.clientY + 12}px`;
  }

  #boxIndex(target: EventTarget | null): number | null {
    const box = target instanceof Element ? target.closest<HTMLElement>(".box") : null;
    if (!box || !this.#stage?.contains(box)) return null;
    const index = Number(box.dataset.index);
    return Number.isInteger(index) ? index : null;
  }

  // MARK: - Live updates (§9)

  #observe(): void {
    const view = this.#doc.defaultView;
    const schedule = () => this.#scheduleRebuild();
    if (typeof MutationObserver !== "undefined" && this.#doc.body) {
      this.#mutationObserver = new MutationObserver((records) => {
        if (records.some((r) => !isAppChrome(r.target))) schedule();
      });
      this.#mutationObserver.observe(this.#doc.body, { childList: true, subtree: true, attributes: true });
    }
    if (typeof ResizeObserver !== "undefined") {
      this.#resizeObserver = new ResizeObserver(schedule);
      this.#resizeObserver.observe(this.#doc.documentElement);
    }
    if (view) {
      view.addEventListener("resize", schedule);
      view.addEventListener("scroll", schedule, { passive: true });
      this.#disposers.push(() => {
        view.removeEventListener("resize", schedule);
        view.removeEventListener("scroll", schedule);
      });
    }
    const onVisibility = () => {
      if (!this.#doc.hidden && this.#rebuildPending) this.#scheduleRebuild();
    };
    this.#doc.addEventListener("visibilitychange", onVisibility);
    this.#disposers.push(() => this.#doc.removeEventListener("visibilitychange", onVisibility));
  }

  #scheduleRebuild(): void {
    if (!this.#container) return;
    this.#rebuildPending = true;
    if (this.#doc.hidden) return;
    if (this.#rebuildTimer) clearTimeout(this.#rebuildTimer);
    this.#rebuildTimer = setTimeout(() => {
      this.#rebuildTimer = null;
      if (this.#doc.hidden) return;
      this.rebuild();
    }, this.#debounceMs);
  }
}

// MARK: - HUD construction

interface HudElements {
  dialog: HTMLElement;
  breadcrumb: HTMLOListElement;
  detail: HTMLDListElement;
  spacing: HTMLInputElement;
  spacingValue: HTMLElement;
  depth: HTMLInputElement;
  depthValue: HTMLElement;
  stacking: HTMLInputElement;
  count: HTMLElement;
  done: HTMLButtonElement;
  live: HTMLElement;
}

function buildHud(doc: Document): HudElements {
  const dialog = doc.createElement("div");
  dialog.className = "hud";
  dialog.setAttribute("role", "dialog");
  dialog.setAttribute("aria-modal", "true");
  dialog.setAttribute("aria-labelledby", `${EXPLODER_ID}-title`);
  dialog.tabIndex = -1;

  const title = doc.createElement("h2");
  title.id = `${EXPLODER_ID}-title`;
  title.textContent = "DOM exploder";

  const nav = doc.createElement("nav");
  nav.setAttribute("aria-label", "Ancestors");
  const breadcrumb = doc.createElement("ol");
  nav.append(breadcrumb);

  const detail = doc.createElement("dl");

  const controls = doc.createElement("div");
  controls.className = "controls";
  const slider = (text: string) => {
    const label = doc.createElement("label");
    const name = doc.createElement("span");
    name.textContent = text;
    const input = doc.createElement("input");
    input.type = "range";
    input.min = "0";
    input.step = "1";
    const value = doc.createElement("span");
    label.append(name, input, value);
    controls.append(label);
    return { input, value };
  };
  const spacing = slider("Spacing");
  const depth = slider("Depth");
  const stackingLabel = doc.createElement("label");
  const stacking = doc.createElement("input");
  stacking.type = "checkbox";
  stackingLabel.append(stacking, doc.createTextNode("Highlight stacking contexts"));
  controls.append(stackingLabel);

  const footer = doc.createElement("div");
  footer.className = "footer";
  const count = doc.createElement("span");
  const done = doc.createElement("button");
  done.type = "button";
  done.textContent = "Done";
  footer.append(count, done);

  const hint = doc.createElement("p");
  hint.className = "hint";
  hint.textContent =
    "Drag to turn, Shift-drag to move, scroll to zoom. Arrows walk the tree, Return selects, " +
    "[ and ] change spacing, F flattens, 0 resets, D explores a box, Delete goes back, ⌘C copies the path, Esc closes.";

  const live = doc.createElement("div");
  live.className = "visually-hidden";
  live.setAttribute("aria-live", "polite");

  dialog.append(title, nav, detail, controls, footer, hint, live);
  return {
    dialog,
    breadcrumb,
    detail,
    spacing: spacing.input,
    spacingValue: spacing.value,
    depth: depth.input,
    depthValue: depth.value,
    stacking,
    count,
    done,
    live,
  };
}

/** Keeps Tab inside the HUD while the exploder is open (§10). */
function trapTab(event: KeyboardEvent, dialog: HTMLElement): void {
  const focusable = Array.from(dialog.querySelectorAll<HTMLElement>("button, input"));
  if (focusable.length === 0) {
    event.preventDefault();
    return;
  }
  const active = dialog.ownerDocument.activeElement;
  const at = focusable.indexOf(active as HTMLElement);
  const next = event.shiftKey
    ? (at <= 0 ? focusable.length - 1 : at - 1)
    : (at === -1 || at === focusable.length - 1 ? 0 : at + 1);
  event.preventDefault();
  focusable[next]?.focus();
}

function isInside(target: EventTarget | null, container: Element | null): boolean {
  return !!container && target instanceof Node && container.contains(target);
}

/** Whether a mutation happened inside app chrome (the editor's handle, toolbar, outline style),
 *  which is never part of the model and must not trigger a rebuild. */
function isAppChrome(node: Node): boolean {
  let el: Element | null = node instanceof Element ? node : node.parentElement;
  while (el) {
    if (el.id.startsWith(APP_CHROME_ID_PREFIX)) return true;
    el = el.parentElement;
  }
  return false;
}

/** The `window.__anglesiteDomExploder` surface the native host calls (§4, §8). */
export interface DomExploderApi {
  open(): void;
  close(): void;
  toggle(): boolean;
  isOpen(): boolean;
}

export function createDomExploderApi(exploder: DomExploder): DomExploderApi {
  return {
    open: () => exploder.open(),
    close: () => exploder.close(),
    toggle: () => exploder.toggle(),
    isOpen: () => exploder.isOpen,
  };
}
