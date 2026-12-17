/**
 * The exploder's view state and key map (#1999, design doc §6–§7, §11 "key mapping and HUD state
 * as pure reducers"). No DOM here: `stage.ts` turns events into these calls and these results into
 * styles, so rotation clamps, flatten memory, zoom-about-the-pointer and fitting the document are
 * all testable in Node.
 */

/** Z distance per depth level when the view opens (§6). */
export const DEFAULT_SPACING = 24;
export const MAX_SPACING = 120;
/** How far one `[` / `]` press moves the spacing. */
export const SPACING_STEP = 8;
/** Rotation is clamped so the stage never flips over (§7). */
export const MAX_ROTATION = 80;
/** Degrees of rotation per pixel of drag. */
export const DEGREES_PER_PIXEL = 0.4;
export const MIN_ZOOM = 0.1;
export const MAX_ZOOM = 8;

export interface ViewState {
  /** Degrees about X (vertical drag). */
  rotateX: number;
  /** Degrees about Y (horizontal drag). */
  rotateY: number;
  zoom: number;
  panX: number;
  panY: number;
  /** Z distance per depth level, in px; 0 is the flat plan view. */
  spacing: number;
  /** The spacing `F` restores after flattening. */
  lastSpacing: number;
  /** Boxes deeper than this are hidden; `null` shows every level. */
  depthLimit: number | null;
  highlightStacking: boolean;
}

export interface Size {
  width: number;
  height: number;
}

const clamp = (value: number, min: number, max: number) => Math.min(max, Math.max(min, value));

/**
 * The "fit whole document" view (opening, and `0`): no rotation, and a zoom that shows the whole
 * document. A document that already fits the viewport stays at zoom 1 with no pan, so every box
 * sits exactly over its element and the flat view is an ordinary outline overlay (§6).
 */
export function fitView(doc: Size, viewport: Size): Pick<ViewState, "rotateX" | "rotateY" | "zoom" | "panX" | "panY"> {
  const fitsAlready = doc.width <= viewport.width && doc.height <= viewport.height;
  if (fitsAlready || doc.width <= 0 || doc.height <= 0) return { rotateX: 0, rotateY: 0, zoom: 1, panX: 0, panY: 0 };
  const zoom = clamp(Math.min(viewport.width / doc.width, viewport.height / doc.height), MIN_ZOOM, 1);
  return {
    rotateX: 0,
    rotateY: 0,
    zoom,
    panX: (viewport.width - doc.width * zoom) / 2,
    panY: (viewport.height - doc.height * zoom) / 2,
  };
}

export function initialViewState(doc: Size, viewport: Size): ViewState {
  return {
    ...fitView(doc, viewport),
    spacing: DEFAULT_SPACING,
    lastSpacing: DEFAULT_SPACING,
    depthLimit: null,
    highlightStacking: false,
  };
}

/** Drag: horizontal → `rotateY`, vertical → `rotateX` (dragging down tips the top away). */
export function rotateBy(state: ViewState, dx: number, dy: number): ViewState {
  return {
    ...state,
    rotateY: clamp(state.rotateY + dx * DEGREES_PER_PIXEL, -MAX_ROTATION, MAX_ROTATION),
    rotateX: clamp(state.rotateX - dy * DEGREES_PER_PIXEL, -MAX_ROTATION, MAX_ROTATION),
  };
}

/** ⇧/⌥ + drag. */
export function panBy(state: ViewState, dx: number, dy: number): ViewState {
  return { ...state, panX: state.panX + dx, panY: state.panY + dy };
}

/** Wheel / pinch: scales by `factor`, keeping the point under the pointer (viewport `x`, `y`)
 *  where it is. */
export function zoomAt(state: ViewState, factor: number, x: number, y: number): ViewState {
  const zoom = clamp(state.zoom * factor, MIN_ZOOM, MAX_ZOOM);
  const ratio = zoom / state.zoom;
  return { ...state, zoom, panX: x - (x - state.panX) * ratio, panY: y - (y - state.panY) * ratio };
}

/** The slider, and `[` / `]` via `stepSpacing`. A non-zero spacing is remembered for `F`. */
export function setSpacing(state: ViewState, spacing: number): ViewState {
  const next = clamp(Math.round(spacing), 0, MAX_SPACING);
  return { ...state, spacing: next, lastSpacing: next > 0 ? next : state.lastSpacing };
}

export function stepSpacing(state: ViewState, direction: 1 | -1): ViewState {
  return setSpacing(state, state.spacing + direction * SPACING_STEP);
}

/** `F`: flat ↔ the last non-zero spacing. */
export function toggleFlatten(state: ViewState): ViewState {
  return state.spacing === 0
    ? { ...state, spacing: state.lastSpacing > 0 ? state.lastSpacing : DEFAULT_SPACING }
    : { ...state, spacing: 0, lastSpacing: state.spacing };
}

/** `0`: rotation, zoom and pan back to the fitted view; spacing and filters stay. */
export function resetView(state: ViewState, doc: Size, viewport: Size): ViewState {
  return { ...state, ...fitView(doc, viewport) };
}

/** The depth slider. At or above the deepest level it means "show everything". */
export function setDepthLimit(state: ViewState, limit: number, maxDepth: number): ViewState {
  return { ...state, depthLimit: limit >= maxDepth ? null : Math.max(0, Math.round(limit)) };
}

export function toggleHighlightStacking(state: ViewState): ViewState {
  return { ...state, highlightStacking: !state.highlightStacking };
}

/**
 * The stage's CSS transform. Rotation and zoom pivot on the document's center (translate in, turn,
 * translate out) so a turn spins the page in place rather than about its top-left corner.
 */
export function stageTransform(state: ViewState, doc: Size): string {
  const cx = doc.width / 2;
  const cy = doc.height / 2;
  return [
    `translate(${state.panX}px, ${state.panY}px)`,
    `scale(${state.zoom})`,
    `translate(${cx}px, ${cy}px)`,
    `rotateX(${state.rotateX}deg)`,
    `rotateY(${state.rotateY}deg)`,
    `translate(${-cx}px, ${-cy}px)`,
  ].join(" ");
}

/** Every keyboard action the HUD handles (§7). */
export type ExploderCommand =
  | { kind: "walk"; direction: "parent" | "child" | "previous" | "next" }
  | { kind: "select" }
  | { kind: "spacing"; direction: 1 | -1 }
  | { kind: "flatten" }
  | { kind: "reset" }
  | { kind: "reroot" }
  | { kind: "pop-root" }
  | { kind: "copy-path" }
  | { kind: "close" };

export interface KeyLike {
  key: string;
  metaKey?: boolean;
  ctrlKey?: boolean;
  altKey?: boolean;
  shiftKey?: boolean;
}

/** Maps a key press to a command, or `null` to let it through (Tab, typing in a slider, …). */
export function commandForKey(event: KeyLike): ExploderCommand | null {
  const key = event.key;
  if ((event.metaKey || event.ctrlKey) && !event.altKey) {
    return key.toLowerCase() === "c" ? { kind: "copy-path" } : null;
  }
  if (event.metaKey || event.ctrlKey || event.altKey) return null;
  switch (key) {
    case "ArrowLeft":
      return { kind: "walk", direction: "parent" };
    case "ArrowRight":
      return { kind: "walk", direction: "child" };
    case "ArrowUp":
      return { kind: "walk", direction: "previous" };
    case "ArrowDown":
      return { kind: "walk", direction: "next" };
    case "Enter":
      return { kind: "select" };
    case "[":
      return { kind: "spacing", direction: -1 };
    case "]":
      return { kind: "spacing", direction: 1 };
    case "f":
    case "F":
      return { kind: "flatten" };
    case "0":
      return { kind: "reset" };
    case "d":
    case "D":
      return { kind: "reroot" };
    case "Backspace":
      return { kind: "pop-root" };
    case "Escape":
      return { kind: "close" };
    default:
      return null;
  }
}

/** The depth tint (§6): a hue ramp, 25° per level. */
export function depthHue(depth: number): number {
  return (depth * 25) % 360;
}
