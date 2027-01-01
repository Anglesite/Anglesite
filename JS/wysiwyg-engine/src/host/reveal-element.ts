// "Show on the Page" on an audit finding: the app opens the page, then asks it to scroll to the
// element that the accessibility check reported, and to mark it.

import { blockIdForElement } from "../hit-test.js";

export const ELEMENT_MARK_ID = "__anglesite-element-mark";

export interface RevealElementResult {
  found: boolean;
  exact: boolean;
  /** The block that holds the element, when the block editor has stamped one. It is then selected. */
  blockId: string | null;
}

/** Scrolls to the element, marks it, and selects its block. A page that has changed since the check
 *  may have no such element, and then nothing is marked. */
export function revealElement(selector: string, doc: Document = document): RevealElementResult {
  let element: Element | null = null;
  try {
    element = doc.querySelector(selector);
  } catch {
    // Not a selector that this browser knows.
  }
  if (!element) return { found: false, exact: false, blockId: null };
  element.scrollIntoView?.({ block: "center" });
  mark(element, doc);
  const blockId = blockIdForElement(element);
  if (blockId) {
    (doc.defaultView as unknown as EngineWindow | null)?.__anglesiteWysiwygEngine?.selection?.select?.(blockId);
  }
  return { found: true, exact: true, blockId };
}

/** Draws a frame over the element until the next click or key. It is an element of its own, so
 *  the page's markup, which the block editor saves, doesn't change. */
function mark(element: Element, doc: Document): void {
  doc.getElementById(ELEMENT_MARK_ID)?.remove();
  const box = element.getBoundingClientRect();
  const frame = doc.createElement("div");
  frame.id = ELEMENT_MARK_ID;
  frame.setAttribute("aria-hidden", "true");
  const space = 4;
  frame.style.cssText = [
    "all: initial",
    "position: absolute",
    "z-index: 2147483646",
    "pointer-events: none",
    "box-sizing: border-box",
    "border: 3px solid Highlight",
    "outline: 2px solid Canvas",
    "border-radius: 4px",
    `left: ${box.left + (doc.defaultView?.scrollX ?? 0) - space}px`,
    `top: ${box.top + (doc.defaultView?.scrollY ?? 0) - space}px`,
    // An image that is missing, or a link with nothing in it, has no size.
    `width: ${Math.max(box.width, 12) + 2 * space}px`,
    `height: ${Math.max(box.height, 12) + 2 * space}px`,
  ].join(";");
  doc.documentElement.append(frame);

  const events = ["pointerdown", "keydown", "input"] as const;
  const clear = () => {
    frame.remove();
    for (const type of events) doc.removeEventListener(type, clear, true);
  };
  for (const type of events) doc.addEventListener(type, clear, true);
}

/** The mounted block editor, as in `reveal-finding.ts`. */
interface EngineWindow {
  __anglesiteWysiwygEngine?: { selection?: { select?: (blockId: string) => void } };
}

/** Installs `window.anglesite._revealElement(selector)`, called only by native. */
export function installRevealElement(win: Window & typeof globalThis = window): void {
  const w = win as unknown as { anglesite?: { _revealElement?: (selector: string) => RevealElementResult } };
  w.anglesite = w.anglesite ?? {};
  w.anglesite._revealElement = (selector) => revealElement(selector, win.document);
}
