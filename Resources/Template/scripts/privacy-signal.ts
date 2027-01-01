/**
 * Global Privacy Control (https://www.w3.org/TR/gpc/): a visitor whose browser sends the signal gets
 * no analytics and no advertising tags, unless they allow them in the site's own consent banner.
 *
 * Most pages are static files that no server code sees, so the page itself must read the signal.
 * `holdTrackers` changes each analytics tag of a rendered page into one that the browser doesn't
 * run, and adds `PRIVACY_SIGNAL_SCRIPT_PATH`, which starts them for everybody else. It works on the
 * rendered page and not in the components, because the layout and the components belong to the site:
 * a change to them in the template never reaches a site that exists already, and this file does.
 *
 * What is an analytics tag: a script of a service in `ANALYTICS_HOSTS`, and every script with an
 * address in the block that Website Settings ▸ Analytics writes, where owners also paste the tags of
 * advertising services. An inline script stays as it is: the site's security policy doesn't run one.
 *
 * On a site whose consent banner asks about analytics, the tags wait for the banner
 * (`public/scripts/consent-banner.js`) for every visitor, because that is what it says it does. The
 * banner starts one tag when it allows analytics: `PRIVACY_SIGNAL_SCRIPT_PATH` once more, which then
 * starts the others. The banner's own script loses the order of the tags and the type of a module,
 * and a site that exists already keeps the copy that it has.
 *
 * It has no imports from Node, because an EmDash site runs it in the Worker.
 */
import { pageElements, type PageElement } from "./html-tree.ts";

/** Where the page's script is served. `anglesite-harness.ts` adds the route. */
export const PRIVACY_SIGNAL_SCRIPT_PATH = "/x/privacy-signal.js";

const ANALYTICS_HOSTS = new Set([
  "static.cloudflareinsights.com",
  "plausible.io",
  "cdn.usefathom.com",
  "www.googletagmanager.com",
  "www.google-analytics.com",
]);
/** The site's own loader for Google Analytics (`TrackingScript.astro`). */
const GA4_LOADER = "/scripts/ga4.js";

/** The markers that `WebsiteAnalyticsAsset` (Swift) puts around the owner's analytics. */
const BLOCK_START = "<!-- anglesite:analytics-start -->";
const BLOCK_END = "<!-- anglesite:analytics-end -->";

/** The address in a `src`, with the one character reference that addresses often have. */
function address(element: PageElement): string {
  return (element.attributes.get("src") ?? "").trim().replaceAll("&amp;", "&");
}

function isAnalytics(src: string): boolean {
  if (src === GA4_LOADER) return true;
  const host = /^(?:https?:)?\/\/([^/?#:]+)/i.exec(src)?.[1];
  return host !== undefined && ANALYTICS_HOSTS.has(host.toLowerCase());
}

/** Whether the browser runs `element` now. `text/plain` and the like are held back already. */
function runs(element: PageElement): boolean {
  const type = element.attributes.get("type")?.trim().toLowerCase();
  return !type || type === "module" || type === "text/javascript" || type === "application/javascript";
}

/** `html` with its analytics tags held back, or `html` itself when there is nothing to hold back. */
export function holdTrackers(html: string): string {
  if (html.includes(PRIVACY_SIGNAL_SCRIPT_PATH)) return html;
  const elements = pageElements(html);
  const blockStart = html.indexOf(BLOCK_START);
  const blockEnd = blockStart === -1 ? -1 : html.indexOf(BLOCK_END, blockStart);
  const inBlock = (element: PageElement) => element.start > blockStart && element.end <= blockEnd;
  const trackers = elements.filter((element) => {
    if (element.tag !== "script" || !runs(element)) return false;
    const src = address(element);
    return src !== "" && (inBlock(element) || isAnalytics(src));
  });
  const banner = elements.find((element) => element.attributes.get("id") === "consent-banner");
  const bannerScript = banner
    && elements.find((element) => element.tag === "script" && element.start > banner.start && address(element) === "/scripts/consent-banner.js");
  if (trackers.length === 0 && !bannerScript) return html;

  const edits = trackers.map((element) => {
    const module = element.attributes.get("type")?.trim().toLowerCase() === "module";
    const held = html.slice(element.start, element.end)
      .replace(/\stype\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+)/i, "")
      .replace(/^<script/i, `<script type="text/plain"${module ? ' data-type="module"' : ""} data-privacy-signal`);
    return { start: element.start, end: element.end, text: held };
  });
  const bannerAsks = bannerScript && (banner.attributes.get("data-consent-categories") ?? "").split(",").includes("analytics");
  const script = bannerAsks
    ? `<script src="${PRIVACY_SIGNAL_SCRIPT_PATH}" data-wait></script>`
      + `<script type="text/plain" data-consent="analytics" src="${PRIVACY_SIGNAL_SCRIPT_PATH}"></script>`
    : `<script src="${PRIVACY_SIGNAL_SCRIPT_PATH}"></script>`;
  // After everything that it reads, and before the banner's own script. Not `toLowerCase()` on the
  // page: it makes one letter (İ) longer, so every place after that letter would be wrong.
  const bodyEnd = Math.max(html.lastIndexOf("</body>"), html.lastIndexOf("</BODY>"));
  const at = bannerScript ? bannerScript.start : bodyEnd === -1 ? html.length : bodyEnd;
  edits.push({ start: at, end: at, text: script });

  let result = "";
  let position = 0;
  for (const edit of edits.sort((a, b) => a.start - b.start)) {
    result += html.slice(position, edit.start) + edit.text;
    position = edit.end;
  }
  return result + html.slice(position);
}
