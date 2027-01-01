import type { BlockId } from "./types.js";
import type { WysiwygEngine, EngineEvent } from "./engine.js";
import { BLOCK_ID_ATTR } from "./hit-test.js";
import { findBlockElement } from "./selection.js";

/** Elements with nothing to say about themselves. */
const CONTAINERS = new Set([
  "article", "aside", "blockquote", "details", "div", "dl", "fieldset", "figure", "footer", "form",
  "header", "hgroup", "main", "nav", "ol", "search", "section", "table", "ul",
]);

/**
 * Makes the selected block the one that VoiceOver is on, and gives a name to the blocks that have none
 * (design doc §8.6: "VoiceOver navigates blocks by their owner-facing manifest names").
 *
 * Only a container gets its block's name as `aria-label`, and only when the page gives it no name. A
 * label takes the place of what an element says itself: a picture would lose its description, and a
 * heading its words. Each element's own role stays as it is, so the rotor works in the editor too.
 *
 * `aria-current`, and not `aria-selected`, because it is valid on any role. Never renders DOM itself:
 * it annotates the elements that the page has, and takes the annotations off when it is done.
 */
export class AccessibilityAnnotator {
  #engine: WysiwygEngine;
  #displayNames: Record<string, string>;
  #root: ParentNode;
  #labeled = new Set<Element>();
  /** The selected element, or the last one, and the `tabindex` that the page gave it. */
  #focusable: { element: HTMLElement; tabindex: string | null } | null = null;
  #unsubscribeEngine: () => void;
  #unsubscribeSelection: () => void;

  constructor(engine: WysiwygEngine, displayNames: Record<string, string>, root: ParentNode = document) {
    this.#engine = engine;
    this.#displayNames = displayNames;
    this.#root = root;
    this.#label();
    this.#mark(engine.selection.current);
    this.#unsubscribeEngine = engine.onEvent((event) => this.#onEngineEvent(event));
    this.#unsubscribeSelection = engine.selection.onChange((id) => this.#mark(id)?.focus({ preventScroll: true }));
  }

  /** The name VoiceOver announces for `componentName` — the name that the app's menus have for
   *  it (`WYSIWYGBlockPalette`), or the raw component name for one that isn't in them. */
  displayName(componentName: string): string {
    return this.#displayNames[componentName] ?? componentName;
  }

  dispose(): void {
    this.#unsubscribeEngine();
    this.#unsubscribeSelection();
    this.#unmark();
    for (const element of this.#labeled) element.removeAttribute("aria-label");
    this.#labeled.clear();
  }

  #onEngineEvent(event: EngineEvent): void {
    const rerenders =
      event.type === "model-updated" || event.type === "applied" || (event.type === "rejected" && event.model !== undefined);
    if (!rerenders) return;
    this.#label();
    this.#mark(this.#engine.selection.current);
  }

  /** Marks the selected element. Returns it when the focus has to go there: not while the owner types
   *  in it or in something inside it. */
  #mark(selected: BlockId | null): HTMLElement | null {
    const element = selected === null ? null : (findBlockElement(selected, this.#root) as HTMLElement | null);
    if (element !== this.#focusable?.element) {
      // With nothing selected, the focus stays where it is, so VoiceOver doesn't go back to the top.
      if (element === null) this.#focusable?.element.removeAttribute("aria-current");
      else this.#unmark();
    }
    if (element === null) return null;
    this.#focusable ??= { element, tabindex: element.getAttribute("tabindex") };
    element.setAttribute("aria-current", "true");
    element.tabIndex = 0;
    const focused = element.ownerDocument.activeElement as HTMLElement | null;
    return focused?.isContentEditable && element.contains(focused) ? null : element;
  }

  #unmark(): void {
    if (!this.#focusable) return;
    const { element, tabindex } = this.#focusable;
    this.#focusable = null;
    element.removeAttribute("aria-current");
    if (tabindex === null) element.removeAttribute("tabindex");
    else element.setAttribute("tabindex", tabindex);
  }

  #label(): void {
    const { blocks } = this.#engine.modelSync.current;
    for (const element of Array.from(this.#root.querySelectorAll(`[${BLOCK_ID_ATTR}]`))) {
      const node = blocks[element.getAttribute(BLOCK_ID_ATTR) ?? ""];
      if (!node || !CONTAINERS.has(element.localName)) continue;
      if (!this.#labeled.has(element) && (element.hasAttribute("aria-label") || element.hasAttribute("aria-labelledby"))) continue;
      element.setAttribute("aria-label", node.manifestName ?? this.displayName(node.componentName));
      this.#labeled.add(element);
    }
  }
}
