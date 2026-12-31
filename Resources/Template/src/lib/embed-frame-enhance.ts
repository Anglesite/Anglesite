/**
 * The script behind `Embed.astro` (#2944): puts the service's frame on the page when the visitor
 * scrolls to it. Until then the page holds only the service's address, so a visitor who doesn't
 * reach the block sends nothing to the service. A `loading="lazy"` frame isn't enough for that:
 * browsers start one long before it is in view.
 *
 * The visitor gets a button first, and nothing loads without it, when:
 * - the owner chose that for the block (`load="button"`);
 * - the site's consent banner has the Embeds category and doesn't allow it for this visitor. The
 *   frame loads without the button once they allow it;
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

/**
 * Whether the site's consent banner allows embeds for this visitor, or `undefined` when the site
 * doesn't ask. The visitor's own answer is in the banner's cookie. Without one, the site's policy
 * decides: `public/scripts/consent-banner.js` runs before this and says on the banner what it
 * allows. A policy isn't an answer, so Global Privacy Control counts for more.
 */
function embedConsent(doc: Document, optedOut: boolean): boolean | undefined {
  const banner = doc.getElementById("consent-banner");
  if (!banner || !(banner.dataset.consentCategories ?? "").split(",").includes("embeds")) return undefined;
  const saved = /(?:^|;\s*)consent=([^;]*)/.exec(doc.cookie)?.[1];
  try {
    const { version, grants } = JSON.parse(decodeURIComponent(saved ?? ""));
    if (version === banner.dataset.consentVersion) return grants?.embeds === true;
  } catch {
    // No answer, or one that this banner didn't write.
  }
  return !optedOut && (banner.dataset.consentGrants ?? "").split(",").includes("embeds");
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
  const optedOut = (view.navigator as Navigator & { globalPrivacyControl?: boolean }).globalPrivacyControl === true;
  const consent = embedConsent(doc, optedOut);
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
      if (embedConsent(doc, optedOut)) showInView();
    }, 0);
  });
}

/** Enhances every not-yet-enhanced embed in `doc`. */
export function enhanceEmbeds(doc: Document): void {
  for (const embed of doc.querySelectorAll<HTMLElement>("[data-embed-src]:not([data-embed-enhanced])")) enhance(embed);
}
