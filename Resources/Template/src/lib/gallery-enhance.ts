/**
 * The script behind `Gallery.astro` (#2219): a click on a thumbnail opens the picture in a larger
 * view on the same page — a native `<dialog>`, so focus is kept inside it while it is open, Escape
 * closes it, and focus goes back to the thumbnail. Previous and next buttons (and Left/Right,
 * flipped when the gallery reads right to left) step through the gallery. A click with a modifier key (open in
 * a new tab, and so on) is left to the browser.
 *
 * It lives here rather than inline in the component so its behaviour can be tested against a DOM
 * (`content-blocks.dom.spec.ts`). It takes the document it works on, rather than reaching for the
 * globals, for the same reason.
 */

/** The one shared larger view per document, built the first time a picture is opened. */
const viewers = new WeakMap<Document, HTMLDialogElement>();

function viewer(doc: Document): HTMLDialogElement {
  const existing = viewers.get(doc);
  if (existing) return existing;
  const dialog = doc.createElement("dialog");
  dialog.className = "gallery-dialog";
  dialog.setAttribute("aria-label", "Picture");
  // The padding lives on this inner box, not the dialog, so a click on the dialog element itself
  // can only be a click on the backdrop around it.
  const body = doc.createElement("div");
  body.className = "gallery-dialog-body";
  const figure = doc.createElement("figure");
  const image = doc.createElement("img");
  image.className = "gallery-dialog-image";
  const caption = doc.createElement("figcaption");
  caption.className = "gallery-dialog-caption";
  figure.appendChild(image);
  figure.appendChild(caption);
  const controls = doc.createElement("div");
  controls.className = "gallery-dialog-controls";
  for (const [action, text] of [["previous", "Previous"], ["next", "Next"], ["close", "Close"]]) {
    const button = doc.createElement("button");
    button.type = "button";
    button.dataset.action = action;
    button.textContent = text;
    controls.appendChild(button);
  }
  body.appendChild(figure);
  body.appendChild(controls);
  dialog.appendChild(body);
  doc.body.appendChild(dialog);
  // A click on the backdrop closes it; the dialog has no padding of its own (see above).
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
  viewers.set(doc, dialog);
  return dialog;
}

function open(links: HTMLAnchorElement[], start: number): void {
  const view = viewer(links[start].ownerDocument);
  const win = view.ownerDocument.defaultView!;
  let index = start;
  const image = view.querySelector<HTMLImageElement>(".gallery-dialog-image")!;
  const caption = view.querySelector<HTMLElement>(".gallery-dialog-caption")!;
  const show = (i: number) => {
    index = (i + links.length) % links.length;
    const link = links[index];
    const thumbnail = link.querySelector("img");
    // Reserve the picture's shape before it loads (from GalleryImage's width/height), so the
    // view doesn't jump; without them it sizes to the picture once it arrives.
    const w = Number(thumbnail?.getAttribute("width"));
    const h = Number(thumbnail?.getAttribute("height"));
    if (w > 0 && h > 0) {
      image.style.aspectRatio = `${w} / ${h}`;
      image.style.inlineSize = `min(100%, ${w}px, calc(75vh * ${w} / ${h}))`;
    } else {
      image.style.removeProperty("aspect-ratio");
      image.style.removeProperty("inline-size");
    }
    // The thumbnail may have loaded the picture's WebP copy (`scripts/webp-copies.ts`): show that
    // file rather than download the original too.
    image.src = (thumbnail?.src === link.href && thumbnail.currentSrc) || link.href;
    // Missing alt stays missing here too, rather than becoming "" (see GalleryImage).
    if (thumbnail?.hasAttribute("alt")) image.alt = thumbnail.alt;
    else image.removeAttribute("alt");
    const text = link.closest("figure")?.querySelector("figcaption")?.textContent ?? "";
    view.setAttribute("aria-label", thumbnail?.alt || text || `Picture ${index + 1} of ${links.length}`);
    caption.textContent = text;
    caption.hidden = text === "";
    const single = links.length < 2;
    for (const button of view.querySelectorAll<HTMLButtonElement>("[data-action=previous], [data-action=next]")) {
      button.hidden = single;
    }
  };
  const onClick = (event: MouseEvent) => {
    const action = (event.target as Element).closest?.("[data-action]")?.getAttribute("data-action");
    if (action === "previous") show(index - 1);
    else if (action === "next") show(index + 1);
    else if (action === "close") view.close();
  };
  // The view is appended to <body>, so it would take the page's direction; give it the gallery's,
  // so a gallery in a right-to-left section lays out and steps the way its own text reads.
  const rtl = win.getComputedStyle(links[start]).direction === "rtl";
  view.dir = rtl ? "rtl" : "ltr";
  const onKey = (event: KeyboardEvent) => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (event.key === "ArrowRight") show(rtl ? index - 1 : index + 1);
    else if (event.key === "ArrowLeft") show(rtl ? index + 1 : index - 1);
    else return;
    event.preventDefault();
  };
  view.addEventListener("click", onClick);
  view.addEventListener("keydown", onKey);
  view.addEventListener(
    "close",
    () => {
      view.removeEventListener("click", onClick);
      view.removeEventListener("keydown", onKey);
      links[index].focus();
    },
    { once: true },
  );
  show(start);
  view.showModal();
  view.querySelector<HTMLButtonElement>("[data-action=close]")!.focus();
}

/** Enhances every not-yet-enhanced gallery in `doc`. */
export function enhanceGalleries(doc: Document): void {
  for (const gallery of doc.querySelectorAll<HTMLElement>("[data-gallery]:not([data-gallery-enhanced])")) {
    gallery.dataset.galleryEnhanced = "";
    const links = [...gallery.querySelectorAll<HTMLAnchorElement>(".gallery-link")];
    links.forEach((link, index) => {
      link.addEventListener("click", (event) => {
        // A middle click, or a click with a modifier, means "open it elsewhere": leave it be.
        if (event.button !== 0 || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
        event.preventDefault();
        open(links, index);
      });
    });
  }
}
