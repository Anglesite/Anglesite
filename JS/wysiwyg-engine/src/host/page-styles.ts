/** What the Style tab needs from a page that is open for editing. Native calls it through
 *  `window.__anglesiteWysiwygMount`. */
import { findBlockElement } from "../selection.js";
import type { BlockId } from "../types.js";
import { styleReport, watchSiteStyles } from "./style-report.js";
import type { StyleReport } from "./style-report.js";

let watched: BlockId | null = null;
let observer: MutationObserver | null = null;
let endPreview: (() => void) | null = null;

/** The styles that a block has now, without the value that `preview` shows. */
export function report(blockId: BlockId): StyleReport | null {
  preview(blockId, "", null);
  const element = findBlockElement(blockId);
  // Astro's toolbar has taken the source positions off the page, and native knows the block already.
  return element && styleReport(element, () => null);
}

/** Posts the styles of a block now, and again at each change of the site's styles. `null` stops it. */
export function watch(blockId: BlockId | null): void {
  watched = blockId;
  if (blockId === null) {
    observer?.disconnect();
    observer = null;
    preview("", "", null);
    return;
  }
  observer ??= watchSiteStyles(postReport);
  postReport();
}

/** Shows a value on a block without writing it. `null` takes it off again. */
export function preview(blockId: BlockId, property: string, value: string | null): void {
  endPreview?.();
  endPreview = null;
  const element = value === null ? null : findBlockElement(blockId);
  if (!(element instanceof HTMLElement || element instanceof SVGElement)) return;
  const had = element.getAttribute("style");
  // Stronger than each rule, as the written one will be.
  element.style.setProperty(property, value, "important");
  endPreview = () => (had === null ? element.removeAttribute("style") : element.setAttribute("style", had));
}

function postReport(): void {
  const found = watched === null ? null : report(watched);
  if (found) window.webkit?.messageHandlers?.wysiwyg?.postMessage({ type: "anglesite:matched-styles", block: watched, ...found });
}
