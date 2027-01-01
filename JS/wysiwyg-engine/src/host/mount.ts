import { WysiwygEngine } from "../engine.js";
import { RichTextEditor } from "../rich-text.js";
import { QualityGateChips } from "../quality-gates.js";
import { KeyboardNavigation } from "../keyboard-nav.js";
import { TextNavigation } from "../text-navigation.js";
import { BlockTyping } from "../block-typing.js";
import { SlashMenu } from "../slash-menu.js";
import { CodeTyping } from "../code-typing.js";
import { TextLayout } from "../text-layout.js";
import type { TextLayoutState } from "../text-layout.js";
import { MarkdownTyping } from "../markdown-typing.js";
import { PasteHandler } from "../paste.js";
import type { SlashMenuItem, SlashMenuState } from "../slash-menu.js";
import { AccessibilityAnnotator } from "../accessibility.js";
import { SelectionToolbar } from "./selection-toolbar.js";
import type { TextBarState } from "./selection-toolbar.js";
import { NativeHostTransport } from "./native-host-transport.js";
import { SelfWriteAnnouncingTransport, postToDevServer } from "./self-write-transport.js";
import { markFormulas, unmarkFormulas } from "../formula.js";
import { clearBlockIds, countMarkable, refreshSourceLocs, renameBlockIds, snapshotSourceAnnotations, stampBlockIds } from "./block-stamping.js";
import { DragReorderController, computeDropTarget } from "../drag-drop.js";
import * as pageStyles from "./page-styles.js";
import type { StyleReport } from "./style-report.js";
import { renderHoverOutline } from "./hover-outline.js";
import { wireImageDrop } from "./image-drop.js";
import { bootPageBridge } from "./page-bridge.js";
import { ensureAnnouncer, showToast } from "./toast.js";
import { reportSelectedElement } from "./visible-elements.js";
import { setStrings, t } from "../strings.js";
import { computeHandleRect, findBlockElement } from "../selection.js";
import { BLOCK_ID_ATTR } from "../hit-test.js";
import { ROOT_PARENT_ID } from "../types.js";
import { DomExploder, createDomExploderApi } from "../dom-exploder/stage.js";
import type { DomExploderApi } from "../dom-exploder/stage.js";
import type { BlockId, BlockModel } from "../types.js";
import type { DropTarget } from "../drag-drop.js";

/**
 * The slot name the *native* side uses for the page root — `WYSIWYGCanvasController.locate`,
 * `insertBlock`, `duplicateSelectedBlock` and `deleteSelectedBlock` all spell it `"main"`, so any
 * target this module hands across the bridge must too. Deliberately not `computeDropTarget`'s own
 * `"default"` default, which is the fixture-host/in-canvas-reorder convention and never leaves JS.
 */
const NATIVE_ROOT_SLOT = "main";

declare global {
  interface Window {
    __anglesiteWysiwygEngine?: WysiwygEngine;
    __anglesiteWysiwygRichTextEditor?: RichTextEditor;
    __anglesiteWysiwygQualityGates?: QualityGateChips;
    /** The host calls its `perform` for a click in the native bar. */
    __anglesiteWysiwygSelectionToolbar?: SelectionToolbar;
    __anglesiteWysiwygKeyboardNav?: KeyboardNavigation;
    /** The host calls its `choose` when the owner clicks an item in the native list. */
    __anglesiteWysiwygSlashMenu?: SlashMenu;
    /** The host calls its `turnInto` for the text types in the Format menu, and its `indent` for
     *  Format ▸ Increase and Decrease List Level. */
    __anglesiteWysiwygBlockTyping?: BlockTyping;
    /** The host calls it for Format ▸ Text, Copy Style and Paste Style. */
    __anglesiteWysiwygTextLayout?: TextLayout;
    /** The host calls its `pasteText` for Paste and Match Style. */
    __anglesiteWysiwygPaste?: PasteHandler;
    __anglesiteWysiwygAccessibility?: AccessibilityAnnotator;
    __anglesiteWysiwygMount?: {
      mount: (initialModel: BlockModel, displayNames?: Record<string, string>, selectedBlockId?: BlockId | null, strings?: Record<string, string>, slashMenuItems?: SlashMenuItem[]) => WysiwygEngine;
      unmount: () => void;
      dropTargetAt: (x: number, y: number) => { parentId: string; slot: string; index: number };
      styleReport: (blockId: BlockId) => StyleReport | null;
      watchStyles: (blockId: BlockId | null) => void;
      previewStyle: (blockId: BlockId, property: string, value: string | null) => void;
    };
    __anglesiteDomExploder?: DomExploderApi;
  }
}

/**
 * Click-to-select (spec §8.1's engine hit-testing, this time driving native block selection
 * instead of a context menu) plus the engine → native half of the selection round-trip: whenever
 * `engine.selection` changes — from this click listener, or from any other future engine-internal
 * cause — post it to native so `WYSIWYGCanvasController.selectedBlockId` (the source the native
 * inspector/palette read) stays in sync. A `document`-level click listener, not scoped to the
 * mounted canvas root, matches the existing `contextmenu` listener below for the same reason:
 * `hitTest`'s `elementFromPoint` walks up from whatever's under the cursor to the nearest
 * block-id-bearing ancestor regardless of where the click started.
 */
function wireSelection(engine: WysiwygEngine): () => void {
  const onClick = (event: MouseEvent) => {
    // The press put the caret in a text and selected it. A drag in that text can end anywhere.
    if (textNavigation?.pressIsInText) return;
    const blockId = engine.hitTest({ x: event.clientX, y: event.clientY });
    engine.selection.select(blockId);
  };
  // A button that opens a dialog would open it over the page that is being edited.
  const keepDialogsInPage = (event: MouseEvent) => {
    if ((event.target as Element | null)?.closest?.("button[command], button[popovertarget]")) event.preventDefault();
  };
  document.addEventListener("click", onClick);
  document.addEventListener("click", keepDialogsInPage);

  const unsubscribe = engine.onEvent((event) => {
    if (event.type !== "selection-changed") return;
    window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "selection-changed", blockId: event.blockId });
  });

  return () => {
    document.removeEventListener("click", onClick);
    document.removeEventListener("click", keepDialogsInPage);
    unsubscribe();
  };
}

/**
 * Scrolls the selected block's element into view on every selection change (#1700 — the scroll
 * half of #1697/#1698's native-initiated selection, deliberately left out of that fix pending its
 * own investigation into timing). `block: "nearest"`/`inline: "nearest"` makes this a no-op when
 * the element is already visible, so an ordinary click-to-select (the block is on-screen by
 * definition — the owner just clicked it) never fights the owner's existing scroll position; only
 * a selection that lands off-screen — a block inserted below the fold, or keyboard nav walking past
 * the viewport edge — actually moves the page. A missing element (selection cleared, or the DOM
 * hasn't caught up with a very recent insert yet) is a harmless no-op via the optional chain, same
 * as every other `findBlockElement` caller in this file.
 */
function wireScrollIntoView(engine: WysiwygEngine): () => void {
  return engine.onEvent((event) => {
    if (event.type !== "selection-changed" || !event.blockId) return;
    // Focus already scrolled to a text being edited. If a press started the edit, nothing may move
    // under the pointer.
    if (event.blockId === window.__anglesiteWysiwygRichTextEditor?.activeBlockId) return;
    // `?.` on the method itself, not just the element: jsdom (this file's own test environment)
    // has no layout engine and doesn't implement `Element.scrollIntoView` at all, unlike every
    // real browser engine (including WebKit/WKWebView, this code's actual runtime) — see
    // mount-scroll.test.ts's header comment for the confirmed jsdom gap.
    findBlockElement(event.blockId)?.scrollIntoView?.({ block: "nearest", inline: "nearest" });
  });
}

/**
 * Tells Siri's reporter which element is selected (`visible-elements.ts`), so that "make this shorter"
 * can mean it. An edit can change the element's words with no change of the selection, so an applied
 * op sends it again.
 */
function wireSelectedElement(engine: WysiwygEngine): () => void {
  const find = () => (engine.selection.current === null ? null : findBlockElement(engine.selection.current));
  reportSelectedElement(find);
  const unsubscribe = engine.onEvent((event) => {
    if (event.type === "selection-changed" || event.type === "applied") reportSelectedElement(find);
  });
  return () => {
    unsubscribe();
    reportSelectedElement(null);
  };
}

/** A press on the handle that moves less than this is a click. */
const DRAG_DISTANCE = 4;

/**
 * A small drag-handle element positioned over the selected block (via `computeHandleRect`). A click
 * on it opens the block's menu, the same one as a right-click on the block (#2831).
 * Dragging it starts an in-canvas reorder through `DragReorderController` (design doc §4/§5,
 * fixing "DragReorderController is currently one-per-document" for the single-document case this
 * slice mounts — see the plan's Global Constraints for why multi-frame support stays deferred).
 * A dedicated handle, not a raw pointerdown-anywhere-on-the-block listener, so dragging doesn't
 * fight with `RichTextEditor`'s own mouse handling for placing a text cursor/selecting text
 * inside an actively-edited block.
 */
function renderSelectionHandle(engine: WysiwygEngine, dragReorder: Pick<DragReorderController, "startDrag">): () => void {
  const handle = document.createElement("div");
  handle.id = "__anglesite-wysiwyg-drag-handle";
  // Deliberately opaque, bordered and glyph-bearing rather than the transparent hit-target this
  // started as: a drag affordance nobody can see is a feature nobody discovers. Colors are
  // hard-coded rather than inherited from the site's theme — this is host chrome overlaying an
  // arbitrary owner-authored page, so it has to stay legible against whatever that page paints.
  handle.setAttribute(
    "style",
    [
      "position: fixed",
      "width: 14px",
      "height: 14px",
      "margin-left: -18px",
      "cursor: grab",
      "z-index: 2147483647",
      "display: none",
      "box-sizing: border-box",
      "background: #ffffff",
      "border: 1px solid #6e6e73",
      "border-radius: 3px",
      "box-shadow: 0 1px 2px rgba(0, 0, 0, 0.3)",
      "color: #1c1c1e",
      "font: 10px/12px -apple-system, system-ui, sans-serif",
      "text-align: center",
      "user-select: none",
    ].join("; "),
  );
  handle.textContent = "⠿";
  handle.title = t("handle.hint");
  handle.setAttribute("aria-hidden", "true");
  document.body.appendChild(handle);

  const reposition = (blockId: BlockId | null) => {
    if (!blockId) {
      handle.style.display = "none";
      return;
    }
    const rect = computeHandleRect(blockId);
    if (!rect) {
      handle.style.display = "none";
      return;
    }
    handle.style.display = "block";
    handle.style.left = `${rect.x}px`;
    handle.style.top = `${rect.y}px`;
  };

  const onPointerDown = (event: PointerEvent) => {
    const blockId = engine.selection.current;
    dragged = false;
    if (!blockId || event.button !== 0 || event.ctrlKey) return; // a Control-click opens the menu
    event.preventDefault();
    pressedAt = { x: event.clientX, y: event.clientY };
    document.addEventListener("pointermove", onPointerMove);
    document.addEventListener("pointerup", endPress);
    document.addEventListener("pointercancel", endPress);
  };
  let pressedAt = { x: 0, y: 0 };
  let dragged = false;
  const onPointerMove = (event: PointerEvent) => {
    if (event.buttons === 0) return endPress(); // it was let go where the page couldn't see it
    if (Math.hypot(event.clientX - pressedAt.x, event.clientY - pressedAt.y) < DRAG_DISTANCE) return;
    endPress();
    dragged = true;
    // Read now: an edit that was saved since the press can have renamed the block.
    const blockId = engine.selection.current;
    if (blockId) dragReorder.startDrag(blockId);
  };
  const endPress = () => {
    document.removeEventListener("pointermove", onPointerMove);
    document.removeEventListener("pointerup", endPress);
    document.removeEventListener("pointercancel", endPress);
  };
  handle.addEventListener("pointerdown", onPointerDown);
  // The press must not take the focus from the text being edited: the menu that opens acts on it.
  const onMouseDown = (event: MouseEvent) => event.preventDefault();
  handle.addEventListener("mousedown", onMouseDown);

  // `preventDefault()` on `pointerdown` suppresses the compatibility *mouse* events but not
  // `click` (Pointer Events spec), so without this a click or a completed drag on the handle
  // bubbles to `wireSelection`'s document-level listener, whose `hitTest` walks up from the handle
  // to `document.body`, finds no block id, and clears the selection — hiding the very handle that
  // was just grabbed. Harmless while the handle was an invisible hit target nobody aimed at;
  // load-bearing now that it's a real affordance.
  const openMenu = () => {
    const blockId = engine.selection.current;
    if (!blockId) return;
    const { left, bottom } = handle.getBoundingClientRect();
    postContextMenu(blockId, { x: left, y: bottom });
  };
  const onClick = (event: MouseEvent) => {
    event.stopPropagation();
    if (!dragged && !event.ctrlKey) openMenu();
  };
  handle.addEventListener("click", onClick);
  // A right-click too. The document's own listener looks for a block under the pointer, and there is
  // none under the handle.
  const onContextMenu = (event: MouseEvent) => {
    event.preventDefault();
    event.stopPropagation();
    endPress();
    openMenu();
  };
  handle.addEventListener("contextmenu", onContextMenu);

  const unsubscribe = engine.onEvent((event) => {
    if (event.type === "selection-changed") reposition(event.blockId);
  });

  // `computeHandleRect` returns viewport coordinates and the handle is `position: fixed`, so a
  // rect computed at selection time goes stale the moment the page scrolls or the window resizes —
  // leaving a visible handle (and its hit target) parked over unrelated content. Capture-phase
  // `scroll` so scrolling inside a nested scroll container counts too: scroll events from an
  // element don't bubble to `window`, but they do reach it in the capture phase.
  const onViewportChange = () => reposition(engine.selection.current);
  window.addEventListener("scroll", onViewportChange, true);
  window.addEventListener("resize", onViewportChange);

  reposition(engine.selection.current);

  return () => {
    endPress();
    handle.removeEventListener("pointerdown", onPointerDown);
    handle.removeEventListener("mousedown", onMouseDown);
    handle.removeEventListener("click", onClick);
    handle.removeEventListener("contextmenu", onContextMenu);
    window.removeEventListener("scroll", onViewportChange, true);
    window.removeEventListener("resize", onViewportChange);
    unsubscribe();
    handle.remove();
  };
}

/**
 * The host half of `DragReorderController`'s `onIndicator` contract (design doc §5: the controller
 * computes a live `DropTarget` during a drag and leaves it to the host to draw). A thin rule laid
 * across the top edge of the block that would be pushed down by the drop — or the bottom edge of
 * the last block, for an append — so a reorder gesture shows where it will land instead of
 * committing blind. Same "host chrome over an arbitrary page" reasoning as the drag handle above:
 * fixed-position, own colors, `pointer-events: none` so it never eats the in-flight drag.
 */
function renderDropIndicator(): { update: (target: DropTarget | null) => void; dispose: () => void } {
  const line = document.createElement("div");
  line.id = "__anglesite-wysiwyg-drop-indicator";
  line.setAttribute(
    "style",
    [
      "position: fixed",
      "height: 2px",
      "z-index: 2147483646",
      "display: none",
      "background: #0a84ff",
      "pointer-events: none",
    ].join("; "),
  );
  line.setAttribute("aria-hidden", "true");
  document.body.appendChild(line);

  const update = (target: DropTarget | null) => {
    if (!target) {
      line.style.display = "none";
      return;
    }
    // Same candidate set `computeDropTarget` measured the index against (drag-drop.ts), so the
    // indicator lands on the block the submitted op would actually insert before.
    const blocks = Array.from(document.body.children).filter((el) => el.hasAttribute(BLOCK_ID_ATTR));
    const atEnd = target.index >= blocks.length;
    const anchor = atEnd ? blocks[blocks.length - 1] : blocks[target.index];
    if (!anchor) {
      line.style.display = "none";
      return;
    }
    const rect = anchor.getBoundingClientRect();
    line.style.display = "block";
    line.style.left = `${rect.left}px`;
    line.style.width = `${rect.width}px`;
    line.style.top = `${(atEnd ? rect.bottom : rect.top) - 1}px`;
  };

  return { update, dispose: () => line.remove() };
}

// Test-only escape hatch (vitest imports this module directly rather than going through the
// window globals mount() sets) — mirrors no existing precedent in this file because mount.ts had
// no internal functions worth unit-testing before this task; kept to the functions that need it
// rather than exporting everything.
export const __testables = { wireSelection, wireSelectedElement, wireScrollIntoView, renderSelectionHandle, renderDropIndicator, wireTypingFailure };

let disposeStamping: (() => void) | null = null;
let disposeSetAside: (() => void) | null = null;
let disposeSelection: (() => void) | null = null;
let textNavigation: TextNavigation | null = null;
let codeTyping: CodeTyping | null = null;
let markdownTyping: MarkdownTyping | null = null;
let disposeTypingFailure: (() => void) | null = null;
let disposeScroll: (() => void) | null = null;
let disposeSelectedElement: (() => void) | null = null;
let disposeHandle: (() => void) | null = null;
let disposeHover: (() => void) | null = null;
let disposeImageDrop: (() => void) | null = null;
let dropIndicator: { update: (target: DropTarget | null) => void; dispose: () => void } | null = null;
let dragReorder: DragReorderController | null = null;

// Disposes whatever is currently mounted (if anything) and clears the globals — the shared body
// of `unmount()` below, factored out so `mount()` can call it too (#1225 final-review round 2,
// Finding B) rather than only being reachable from the native `unmountEngine()` call. Safe to call
// when nothing is mounted: all globals are `undefined` and the optional-chained calls no-op.
/** Whether an edit was still on its way when Edit Page went off. Its answer never comes to this page,
 *  so the page can't be paired with its blocks again, and the next mount loads it again (#2831). */
let isPageOutOfStep = false;

function disposeMounted(): void {
  pageStyles.watch(null);
  disposeStamping?.();
  disposeStamping = null;
  disposeSetAside?.();
  disposeSetAside = null;
  disposeSelection?.();
  disposeSelection = null;
  // While the text editor is still there, because it holds the menu's text back.
  window.__anglesiteWysiwygSlashMenu?.dispose();
  window.__anglesiteWysiwygSlashMenu = undefined;
  window.__anglesiteWysiwygSelectionToolbar?.dispose();
  window.__anglesiteWysiwygSelectionToolbar = undefined;
  textNavigation?.dispose();
  textNavigation = null;
  window.__anglesiteWysiwygBlockTyping?.dispose();
  window.__anglesiteWysiwygBlockTyping = undefined;
  codeTyping?.dispose();
  codeTyping = null;
  markdownTyping?.dispose();
  markdownTyping = null;
  window.__anglesiteWysiwygTextLayout?.dispose();
  window.__anglesiteWysiwygTextLayout = undefined;
  window.__anglesiteWysiwygPaste?.dispose();
  window.__anglesiteWysiwygPaste = undefined;
  disposeTypingFailure?.();
  disposeTypingFailure = null;
  disposeScroll?.();
  disposeScroll = null;
  disposeHandle?.();
  disposeHandle = null;
  disposeHover?.();
  disposeHover = null;
  disposeSelectedElement?.();
  disposeSelectedElement = null;
  disposeImageDrop?.();
  disposeImageDrop = null;
  // Tears down `dragReorder`'s own `pointermove`/`pointerup` document listeners (drag-drop.ts).
  // Without this, a drag in progress when the host unmounts/remounts (e.g. Edit Page toggled off
  // mid-drag) leaves those listeners attached and closing over the engine being disposed below —
  // a later `pointerup` would then call `submit()` on an already-disposed engine.
  dragReorder?.dispose();
  dragReorder = null;
  // After `dragReorder.dispose()` — that call fires `onIndicator(null)`, which reaches back into
  // this indicator, so removing the element first would leave the callback writing to a detached
  // node (harmless, but the ordering is load-bearing for the next reader).
  dropIndicator?.dispose();
  dropIndicator = null;
  window.__anglesiteWysiwygRichTextEditor?.dispose();
  window.__anglesiteWysiwygQualityGates?.dispose();
  window.__anglesiteWysiwygKeyboardNav?.dispose();
  window.__anglesiteWysiwygAccessibility?.dispose();
  if (window.__anglesiteWysiwygEngine?.opQueue.isWaiting) isPageOutOfStep = true;
  window.__anglesiteWysiwygEngine?.dispose();
  window.__anglesiteWysiwygRichTextEditor = undefined;
  window.__anglesiteWysiwygQualityGates = undefined;
  window.__anglesiteWysiwygKeyboardNav = undefined;
  window.__anglesiteWysiwygAccessibility = undefined;
  window.__anglesiteWysiwygEngine = undefined;
}

/**
 * Marks the page's elements with block ids now and after each host model push (`model-updated`,
 * e.g. #2215's refresh after an outside edit). After an applied op the elements are the same ones,
 * so they only get their blocks' new ids: the sidecar numbers nodes in tree order. When those can't
 * be worked out, `SelfWriteAnnouncingTransport` lets the page reload and mount afresh.
 *
 * Each pass is logged to the debug pane, as a warning when a page with blocks gets none marked,
 * the failure mode #2239 was.
 */
/** Sends a line to the app's debug pane (`WYSIWYGOpsDispatcher`'s `log` message). */
function postLog(message: string, isWarning = false): void {
  window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "log", level: isWarning ? "warning" : "info", message });
}

/** Has the host open the block's menu at `point`, in the page's viewport. */
function postContextMenu(blockId: BlockId, point: { x: number; y: number }): void {
  window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "context-menu", blockId, ...point });
}

/** Has the host open its Equation sheet: for a formula that is a block, or with `null` for the place in the
 *  text being edited. */
function postEditFormula(blockId: BlockId | null): void {
  window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "edit-formula", blockId });
}

let lastRevision = 0;
/** The host handles messages in no fixed order, so each one says how new it is. The clock keeps the
 *  numbers rising when the page loads again. */
function nextRevision(): number {
  return (lastRevision = Math.max(lastRevision + 1, Date.now()));
}

/** Says what a native control over the page, or the Format menu, shows. */
function postNative(type: "slash-menu" | "text-bar" | "text-layout", state: SlashMenuState | TextBarState | TextLayoutState | null): void {
  window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type, revision: nextRevision(), state });
}

const SET_ASIDE_NOTICE_KEY = "anglesite-wysiwyg-set-aside-notice";
const SET_ASIDE_NOTICE_MS = 10_000;
/** Longer than most: the owner is looking at what was pasted, not at the corner. */
const PASTE_NOTICE_MS = 8000;

/**
 * Tells the owner when an edit couldn't be saved because the same file also changed in another
 * app (#2251). The host phrases the message about their pages (not saved, a copy kept, the page
 * put back). Putting the page back reloads it, which would wipe the toast, so the notice is also
 * kept in `sessionStorage` briefly and shown again by the next mount.
 */
function wireSetAsideNotice(engine: WysiwygEngine): () => void {
  const pending = readStoredNotice();
  if (pending) showToast(pending, SET_ASIDE_NOTICE_MS);
  return engine.onEvent((event) => {
    if (event.type !== "rejected" || event.reason !== "set-aside" || !event.message) return;
    showLastingNotice(event.message);
  });
}

/** Shows `message` now, and again after the reload that is about to happen. */
function showLastingNotice(message: string): void {
  showToast(message, SET_ASIDE_NOTICE_MS);
  try {
    sessionStorage.setItem(SET_ASIDE_NOTICE_KEY,
      JSON.stringify({ message, until: Date.now() + SET_ASIDE_NOTICE_MS }));
  } catch {
    // Storage unavailable: the toast above is all the owner gets, until the reload.
  }
}

/** Typing splits and joins blocks on the page before the write is confirmed (`BlockTyping`). When
 *  the host doesn't confirm it, the page may show something that isn't saved, so it loads again. So it
 *  does when the host has other blocks than the page, or the next edit could go to the wrong one. The
 *  notice doesn't say which: a write can land and still fail afterwards (#2831). */
function wireTypingFailure(engine: WysiwygEngine, richText: RichTextEditor, reload: () => void): () => void {
  let reloading = false;
  return engine.onEvent((event) => {
    const isRefused = event.type === "rejected" && event.op.kind === "replaceBlocks";
    const isOutOfStep = event.type === "applied" && event.outOfStep === true;
    if ((!isRefused && !isOutOfStep) || reloading) return;
    reloading = true;
    postLog(isRefused
      ? `a new or joined paragraph was not saved (${event.reason}): ${event.message ?? "no detail"}`
      : "the page and its source have other blocks after an edit", true);
    richText.abandon();
    engine.selection.clear(); // it can name the new block, which the page won't have
    if (!isRefused || event.reason !== "set-aside") showLastingNotice(t("typing.reloaded"));
    reload();
  });
}

/** An empty paragraph has no height, so the owner couldn't click it. What a visitor has to open, such as
 *  a dialog, has no place on the page. Only the editor shows them. */
function showWhatIsHidden(): void {
  const id = "__anglesite-wysiwyg-hidden-blocks";
  if (document.getElementById(id)) return;
  const style = document.createElement("style");
  style.id = id;
  style.textContent =
    `[${BLOCK_ID_ATTR}]:is(p, h1, h2, h3, h4, h5, h6, li, dt, dd, th, td, pre, address, button, figcaption, label, summary):empty::before,
    [${BLOCK_ID_ATTR}]:is(pre) > code:only-child:empty::before { content: "\\200b"; }
    dialog[${BLOCK_ID_ATTR}] { display: block; position: static; }
    details[${BLOCK_ID_ATTR}]::details-content { content-visibility: visible; display: block; block-size: auto; opacity: 1; }`;
  document.head.appendChild(style);
}

/** The set-aside notice left by the page before a reload, if still fresh; cleared once read. */
function readStoredNotice(): string | undefined {
  try {
    const raw = sessionStorage.getItem(SET_ASIDE_NOTICE_KEY);
    if (!raw) return undefined;
    sessionStorage.removeItem(SET_ASIDE_NOTICE_KEY);
    const parsed = JSON.parse(raw) as { message?: unknown; until?: unknown };
    return typeof parsed.message === "string" && typeof parsed.until === "number" && parsed.until > Date.now()
      ? parsed.message : undefined;
  } catch {
    return undefined;
  }
}

function wireBlockStamping(engine: WysiwygEngine): () => void {
  const stamp = (model: BlockModel) => {
    const marked = stampBlockIds(model, document).length;
    markFormulas(model, document);
    const markable = countMarkable(model);
    const message = `marked ${marked} of ${markable} blocks on ${model.path}`;
    postLog(markable > 0 && marked === 0 ? `${message} — the page has no Astro source annotations to match` : message,
      markable > 0 && marked === 0);
  };
  stamp(engine.modelSync.current);
  const unsubscribe = engine.onEvent((event) => {
    if (event.type === "model-updated") stamp(event.model);
    if (event.type !== "applied") return;
    if (event.renamed) renameBlockIds(document, event.renamed);
    // With an edit still on its way, the page is ahead of what the host answered.
    if (!engine.opQueue.isWaiting) refreshSourceLocs(event.model, document);
  });
  return () => {
    unsubscribe();
    clearBlockIds(document);
    unmarkFormulas(document);
  };
}

// The always-on page reporters — Siri's visible-elements feed, the Effects/experiment pick
// modes, or the Component Editor's harness canvas — install at injection time, independent of
// the block engine below (#1957; formerly the edit-overlay bundle's own entry point).
bootPageBridge();
// Adds whatever is still annotated to the template's head-inline capture (#2239). The capture is
// what reliably beats Astro's dev toolbar to the attributes; this only fills in after it.
snapshotSourceAnnotations(document);

// The 3D DOM exploder (#1999, design doc 2026-09-13 §4): its own global, separate from the
// engine's `mount()`, so the debug view works with edit mode off. Inert until the native View
// menu calls `toggle()` — nothing is observed or walked while it is closed. When the engine *is*
// mounted, a pick selects the block through it, and `wireSelection` relays that to native.
window.__anglesiteDomExploder ??= createDomExploderApi(
  new DomExploder({ engine: () => window.__anglesiteWysiwygEngine }),
);

// Injected as a WKUserScript (Task 6); the engine can't self-construct at injection time because
// WysiwygEngine needs an initialModel, which is only known once the native host has fetched one —
// so this just exposes a `mount()` entry point the Swift host calls via `evaluateJavaScript`.
window.__anglesiteWysiwygMount = {
  mount(
    initialModel: BlockModel,
    displayNames: Record<string, string> = {},
    selectedBlockId: BlockId | null = null,
    strings: Record<string, string> = {},
    slashMenuItems: SlashMenuItem[] = [],
  ): WysiwygEngine {
    // The app's translations of the engine's own text (#2408), installed before anything below
    // can render a label or a notice.
    setStrings(strings);
    // Idempotent: dispose any already-mounted engine/RichTextEditor/QualityGateChips first (#1225
    // final-review round 2, Finding B) — see the original comment on this behavior for why.
    disposeMounted();
    // Before any notice can show, so VoiceOver reads the first one too.
    ensureAnnouncer();
    const transport = new NativeHostTransport();
    // Only the ops path is wrapped: it tells the dev server which writes are the editor's own, so
    // a text edit no longer reloads the page and replaces this engine (#2214).
    // `currentModel` lets the wrapper see the tree an edit started from, to check that the page
    // shows what was written.
    let mounted: WysiwygEngine | null = null;
    const engine = new WysiwygEngine(
      initialModel,
      new SelfWriteAnnouncingTransport(transport, initialModel.path, postToDevServer, () => mounted?.modelSync.confirmed ?? initialModel),
    );
    mounted = engine;
    // First, before anything below looks an element up by block id: on a real site nothing else
    // puts those ids on the page (#2239). Subscribed first, too, so a host model push re-marks the
    // page before the other listeners react to it.
    disposeStamping = wireBlockStamping(engine);
    disposeSetAside = wireSetAsideNotice(engine);
    window.__anglesiteWysiwygEngine = engine;
    // The host gates its block Cut/Paste on this (#2316): while a text session is open, Edit ▸
    // Cut/Paste act on the text, as the owner expects, not on the whole block.
    window.__anglesiteWysiwygRichTextEditor = new RichTextEditor(engine, {
      onEditingChange: (editing) => {
        window.webkit?.messageHandlers?.wysiwyg?.postMessage(
          { type: "text-editing-changed", revision: nextRevision(), editing });
        window.__anglesiteWysiwygSlashMenu?.refresh();
        window.__anglesiteWysiwygSelectionToolbar?.refresh();
      },
      onEditFormula: () => postEditFormula(null),
    });
    // Same `transport` instance passed to both — `NativeHostTransport` implements both
    // `HostTransport` and `QualityGateTransport` (#1226 Task 12), so one object owns the whole
    // `window.__anglesiteWysiwygHost` bridge.
    window.__anglesiteWysiwygQualityGates = new QualityGateChips(engine, transport);
    // Same `transport` instance again — `NativeHostTransport` also implements
    // `WritingHelpTransport` (#1227 PR 2, Task 3's `requestWritingHelp`).
    window.__anglesiteWysiwygSelectionToolbar = new SelectionToolbar(
      window.__anglesiteWysiwygRichTextEditor, transport, (state) => postNative("text-bar", state), document);
    window.__anglesiteWysiwygKeyboardNav = new KeyboardNavigation(
      engine,
      window.__anglesiteWysiwygRichTextEditor,
      document,
      // Tab-walks-props (#1616): the actual focus move is native-side (WKWebView → the SwiftUI
      // inspector), so this just relays the request across the bridge, same shape as this
      // function's own `context-menu`/`selection-changed` posts. `blockId` rides along rather
      // than trusting native's own `selectedBlockId` mirror to already be caught up — that
      // mirror updates from the separate `selection-changed` message above, posted and
      // dispatched independently, so a fast select-then-Tab could otherwise land the focus
      // request against native's still-stale prior selection.
      (direction, blockId) => window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "focus-inspector", direction, blockId }),
      () => showToast(t("keyboard.lockedText")),
      postEditFormula,
    );
    // One click in a text block edits it, and the arrow keys go from block to block (#2831).
    textNavigation = new TextNavigation(
      engine, window.__anglesiteWysiwygRichTextEditor, document, () => showToast(t("keyboard.lockedText")), postEditFormula);
    // Return starts a new paragraph, Backspace joins two (#2831).
    const typing = new BlockTyping(engine, window.__anglesiteWysiwygRichTextEditor);
    // Return and Tab have another meaning in code, so its keys come first (#2831).
    codeTyping = new CodeTyping(window.__anglesiteWysiwygRichTextEditor, typing);
    // `/` opens a list of blocks (#2831), before `BlockTyping` so that its keys come first. Only for
    // a host that has a native list to show it in.
    if (slashMenuItems.length > 0) {
      window.__anglesiteWysiwygSlashMenu = new SlashMenu(
        window.__anglesiteWysiwygRichTextEditor, typing, slashMenuItems, (state) => postNative("slash-menu", state));
    }
    typing.listen();
    window.__anglesiteWysiwygBlockTyping = typing;
    // `##` and a space make a heading (#2831).
    markdownTyping = new MarkdownTyping(window.__anglesiteWysiwygRichTextEditor, typing);
    window.__anglesiteWysiwygTextLayout = new TextLayout(
      engine, window.__anglesiteWysiwygRichTextEditor, (state) => postNative("text-layout", state));
    window.__anglesiteWysiwygPaste = new PasteHandler(window.__anglesiteWysiwygRichTextEditor, typing, (lost) =>
      showToast(Array.from(lost, (kind) => t(`paste.${kind}`)).join(" "), PASTE_NOTICE_MS));
    disposeTypingFailure = wireTypingFailure(
      engine, window.__anglesiteWysiwygRichTextEditor, () => window.location.reload());
    showWhatIsHidden();
    if (isPageOutOfStep) {
      postLog("an edit was on its way when Edit Page went off, so the page loads again", true);
      window.location.reload(); // the host mounts again on the new page
    }
    window.__anglesiteWysiwygAccessibility = new AccessibilityAnnotator(engine, displayNames);
    // `wireSelection` below posts every `"selection-changed"` engine event to native regardless of
    // cause — clicks (its own hit-test listener), keyboard nav (`KeyboardNavigation` calling
    // `engine.selection.select(...)`), or anything else — since `WysiwygEngine`'s constructor
    // already forwards every `selection.onChange` into its own `onEvent("selection-changed")`
    // stream. A second, keyboard-specific posting subscription here would just double-post on
    // every keyboard-driven selection change; keeping one funnel is both simpler and correct.
    disposeSelection = wireSelection(engine);
    disposeScroll = wireScrollIntoView(engine);
    dropIndicator = renderDropIndicator();
    // Real callback, not a no-op: `DragReorderController` already computes the live drop target on
    // every `pointermove` and hands it to `onIndicator` precisely so a host can draw it.
    dragReorder = new DragReorderController(engine, (target) => dropIndicator?.update(target), document);
    disposeHandle = renderSelectionHandle(engine, dragReorder);
    // Hover outline on the live page (#1957 parity item 1 — the retired click-to-edit overlay's
    // `attachHover`, at block granularity).
    disposeHover = renderHoverOutline(engine);
    // After the outline, whose class on the element must be gone when the element is described.
    disposeSelectedElement = wireSelectedElement(engine);
    // Finder file dropped onto an existing `<img>` replaces it (#1957 parity item 2 — the retired
    // overlay's `attachImageDrop`). Same `transport` instance again: `NativeHostTransport` also
    // implements `ImageReplaceTransport`. A drop anywhere else stays with the native drop target
    // (`SiteWindow.previewPane`'s `.onDrop`), which inserts a new image block.
    disposeImageDrop = wireImageDrop(transport);
    // Restores native's own selection (`WYSIWYGCanvasController.selectedBlockId`) into this *new*
    // engine's fresh `SelectionState`, now that every selection-reacting listener above is already
    // wired — a real navigation (an HMR reload, ⌘R, a route change) discards the previous engine
    // entirely, so without this every one of those listeners (the drag handle, `AccessibilityAnnotator`,
    // `wireScrollIntoView` above) would silently sit on an unselected canvas even though native still
    // thinks a block is selected. Safe to call unconditionally: `initialModel` is native's own current
    // model, captured after the op that set `selectedBlockId` already applied
    // (`WYSIWYGCanvasController.mountScript(for:displayNames:selectedBlockId:)`'s doc comment), so a
    // non-null `selectedBlockId` is guaranteed to name a block this model actually has.
    engine.selection.select(selectedBlockId);
    window.__anglesiteWysiwygTextLayout.refresh(); // also with nothing selected: the page before this one had a text
    return engine;
  },
  // The counterpart to `mount` — called by `WYSIWYGCanvasController.unmountEngine()` (#1225
  // final-review fix wave, Findings 1/6) when Site ▸ Edit Page toggles off, or `PreviewView`'s
  // `updateNSView` observes the mounted controller change out from under an already-loaded page.
  unmount(): void {
    disposeMounted();
  },
  // Exposed so Task 11's native drop handler can compute an insertion index without a new bridge
  // message type — the "native pulls via `evaluateJavaScript`" pattern
  // `ComponentEditorCanvasPane.performCanvasDrop` already uses for
  // `window.anglesiteCanvas?.dropTargetAt?.(x, y)`.
  dropTargetAt(x: number, y: number) {
    // `parentId`/`slot` passed explicitly rather than leaning on `computeDropTarget`'s own
    // defaults: this is the one place a JS-computed target crosses into the *native* op stream
    // (`resolveWYSIWYGDropTarget` → `insertBlock`), and every native path — `locate`,
    // `insertBlock`, `duplicateSelectedBlock`, `deleteSelectedBlock` in
    // `WYSIWYGCanvasController` — names the page-root slot `"main"`. Inheriting the JS-side
    // `"default"` here would file drop-inserted blocks under a slot name nothing else on the
    // native side ever writes, which is inert only while the stub transport ignores `slot` at
    // the root.
    return computeDropTarget({ x, y }, document.body, ROOT_PARENT_ID, NATIVE_ROOT_SLOT);
  },
  styleReport: pageStyles.report,
  watchStyles: pageStyles.watch,
  previewStyle: pageStyles.preview,
};

// Never a web context menu (spec §8.1: "the engine hit-tests and reports the block under the
// cursor; the host builds the menu"). The engine resolves the right-clicked point to a block id
// via hit-test; the native host (`WYSIWYGScriptHandler`/`WYSIWYGBlockContextMenu`) builds and pops
// up a real NSMenu there. A `document`-level listener (rather than scoping to the mounted canvas
// root) matches `hitTest`'s own `doc.elementFromPoint` — it walks up from whatever's under the
// cursor to the nearest block-id-bearing ancestor, so it doesn't matter which element the event
// started on. No engine mounted yet, or the point misses every block (chrome, empty page margin):
// fall through to the platform's default context menu instead of showing an empty one.
document.addEventListener("contextmenu", (event) => {
  const engine = window.__anglesiteWysiwygEngine;
  if (!engine) return;
  const blockId = engine.hitTest({ x: event.clientX, y: event.clientY });
  if (!blockId) return;
  event.preventDefault();
  // Keep the engine's own selection in sync with the right-clicked block (#1589 final review):
  // without this, right-click acted on a block that keyboard navigation and AccessibilityAnnotator
  // never learned was selected, so a subsequent arrow press could silently relocate the user's
  // selection instead of moving from the block they just right-clicked.
  engine.selection.select(blockId);
  postContextMenu(blockId, { x: event.clientX, y: event.clientY });
});
