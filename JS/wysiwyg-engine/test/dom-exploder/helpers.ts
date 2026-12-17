/** Stubs `getBoundingClientRect` for the elements of a jsdom page, which has no layout. Every
 *  element not listed reports a 10×10 rect at its id-less default of (0, 0). */
export function stubRects(rects: Record<string, { x: number; y: number; width: number; height: number }>): void {
  for (const el of Array.from(document.querySelectorAll("*"))) {
    const r = (el.id && rects[el.id]) || { x: 0, y: 0, width: 10, height: 10 };
    el.getBoundingClientRect = () =>
      ({ x: r.x, y: r.y, left: r.x, top: r.y, width: r.width, height: r.height, right: r.x + r.width,
        bottom: r.y + r.height, toJSON: () => r }) as DOMRect;
  }
}

/** jsdom has no `checkVisibility`; this stand-in treats an inline `display: none` (and anything
 *  inside it) as hidden, which is all these fixtures use. */
export function inlineVisibility(el: Element): boolean {
  return (el as HTMLElement).style?.display !== "none";
}
