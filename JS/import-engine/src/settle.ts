import { textLength } from "./content.ts";

/** Waits until a page has all of its parts: many sites load a part only when a visitor scrolls to it. */
export async function settle(view: Window, limit = 8000, quiet = 1000): Promise<void> {
  const doc = view.document;
  const start = Date.now();
  let changed = start;
  const observer = new (view as Window & typeof globalThis).MutationObserver(() => (changed = Date.now()));
  observer.observe(doc, { childList: true, subtree: true });
  const wait = (time: number) => new Promise((done) => view.setTimeout(done, time));
  const step = Math.max(view.innerHeight, 400);
  // A page that gets longer with each step never ends.
  for (let top = 0; top < Math.min(doc.documentElement.scrollHeight, step * 40) && Date.now() - start < limit / 2; top += step) {
    view.scrollTo(0, top);
    await wait(30);
  }
  view.scrollTo(0, 0);
  // A part that the page still gets from a server can come after a quiet second.
  let loaded = 0;
  const isShort = () => textLength(doc.querySelector("main, [role=main]") ?? doc.body) < 100;
  while (Date.now() - start < limit) {
    const entries = view.performance?.getEntriesByType?.("resource").length ?? 0;
    if (entries !== loaded) [loaded, changed] = [entries, Date.now()];
    if (Date.now() - changed >= (isShort() ? quiet * 3 : quiet)) break;
    await wait(50);
  }
  observer.disconnect();
}
