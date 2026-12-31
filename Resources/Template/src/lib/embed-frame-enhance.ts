/**
 * The script behind `Embed.astro` (#2944): puts the service's frame on the page when the visitor
 * scrolls to it. Until then the page holds only the service's address, so a visitor who doesn't
 * reach the block sends nothing to the service. A `loading="lazy"` frame isn't enough for that:
 * browsers start one long before it is in view.
 *
 * The visitor gets a button first, and nothing loads without it, when:
 * - the owner chose that for the block (`load="button"`);
 * - the site's consent banner has the Embeds category and the visitor hasn't allowed it. The frame
 *   loads without the button once they do;
 * - the site has no such category and the browser sends Global Privacy Control
 *   (https://globalprivacycontrol.org/);
 * - the browser can't tell when the block is in view.
 *
 * It lives here rather than inline in the component so its behaviour can be tested against a DOM
 * (`content-blocks.dom.spec.ts`). It takes the document it works on, rather than reaching for the
 * globals, for the same reason.
 */

/**
 * What the frame may do. It runs its own code and forms, and opens links in a new tab. It can't send
 * the visitor's tab to another page, start a download or show an alert. `allow-same-origin` lets the
 * service use its own cookies and storage, which most services need. It gives no access to this
 * page, because the frame is always from another host (`frameAddress`).
 */
export const FRAME_SANDBOX = "allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox";

/** Whether the visitor allowed embeds in the site's consent banner, or `undefined` when the site
 *  doesn't ask. Reads what `public/scripts/consent-banner.js` saved. */
function embedConsent(doc: Document): boolean | undefined {
  const banner = doc.getElementById("consent-banner");
  if (!banner || !(banner.dataset.consentCategories ?? "").split(",").includes("embeds")) return undefined;
  const saved = /(?:^|;\s*)consent=([^;]*)/.exec(doc.cookie)?.[1];
  if (!saved) return false;
  try {
    const { version, grants } = JSON.parse(decodeURIComponent(saved));
    return version === banner.dataset.consentVersion && grants?.embeds === true;
  } catch {
    return false;
  }
}

function enhance(embed: HTMLElement): void {
  const doc = embed.ownerDocument;
  const view = doc.defaultView!;
  const box = embed.querySelector<HTMLElement>(".embed-box");
  const button = embed.querySelector<HTMLButtonElement>(".embed-show");
  const notice = embed.querySelector<HTMLElement>(".embed-notice");
  const src = embed.dataset.embedSrc;
  if (!box || !button || !src) return;
  embed.dataset.embedEnhanced = "";

  let shown = false;
  const show = (focus: boolean): void => {
    if (shown) return;
    shown = true;
    const frame = doc.createElement("iframe");
    frame.className = "embed-frame";
    frame.title = embed.dataset.embedTitle ?? "";
    frame.setAttribute("sandbox", FRAME_SANDBOX);
    frame.setAttribute("allow", "fullscreen");
    // The service learns which site it is on, which some of them check, and not which page.
    frame.referrerPolicy = "strict-origin";
    // The words behind the frame go when it has loaded: a frame can be see-through.
    frame.addEventListener("load", () => box.querySelector(".embed-wait")?.remove(), { once: true });
    frame.src = src;
    box.appendChild(frame);
    button.hidden = true;
    if (notice) notice.hidden = true;
    if (focus) frame.focus();
  };

  let watching = false;
  const showInView = (): void => {
    if (shown || watching) return;
    watching = true;
    const observer = new view.IntersectionObserver((entries) => {
      if (!entries.some((entry) => entry.isIntersecting)) return;
      observer.disconnect();
      show(false);
    });
    observer.observe(box);
  };

  button.addEventListener("click", () => show(true));
  const canWatch = typeof view.IntersectionObserver === "function" && embed.dataset.embedLoad !== "button";
  const consent = embedConsent(doc);
  const optedOut = (view.navigator as Navigator & { globalPrivacyControl?: boolean }).globalPrivacyControl === true;
  if (canWatch && (consent ?? !optedOut)) {
    showInView();
    return;
  }
  button.hidden = false;
  if (notice) notice.hidden = false;
  if (!canWatch || consent === undefined) return;
  doc.addEventListener("click", (event) => {
    if (!(event.target as Element | null)?.closest?.("[data-consent-action]")) return;
    // After the banner's own listener has saved the choice.
    view.setTimeout(() => {
      if (embedConsent(doc)) showInView();
    }, 0);
  });
}

/** Enhances every not-yet-enhanced embed in `doc`. */
export function enhanceEmbeds(doc: Document): void {
  for (const embed of doc.querySelectorAll<HTMLElement>("[data-embed-src]:not([data-embed-enhanced])")) enhance(embed);
}
