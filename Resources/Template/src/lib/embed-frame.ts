/**
 * The rules for `Embed.astro` (#2944), the block that shows another company's live service, such as
 * a calendar or a map, in a frame. An embed card (`embed-card.ts`) is the other choice, and the
 * better one for a post or a video: it shows a saved copy and makes no request to the platform.
 *
 * The owner allows each service by its host name, in `FRAME_ALLOW` in `.site-config`. That list goes
 * to `frame-src` only (`scripts/csp.ts`). It is apart from `SCRIPT_ALLOW`, which also lets a service
 * run its code on the page. `Embed.astro` shows a link in place of a frame whose host isn't in the
 * list, so a visitor never sees a frame that the browser blocked.
 */

/** A DNS name with a top-level domain: no IP address, port, wildcard or `localhost`. */
const HOST = /^(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])$/;

/**
 * The hosts in a `FRAME_ALLOW` value: lower case, sorted, each one once. Anything else in the value
 * is left out, because a host goes into the site's security policy, where a space or a `;` would
 * start something new.
 */
export function parseFrameHosts(value: string | undefined): string[] {
  const hosts = (value ?? "").split(",").map((host) => host.trim().toLowerCase());
  return [...new Set(hosts.filter((host) => HOST.test(host)))].sort();
}

export interface FrameAddress {
  href: string;
  host: string;
}

/**
 * The address to show in a frame, or `undefined` for one that can't be: only `https:`, on the usual
 * port, with no user name in it.
 *
 * A page of this site is refused too. The frame is sandboxed with both `allow-scripts` and
 * `allow-same-origin`, and a page from the same origin could then take its own sandbox off
 * (https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/iframe#sandbox).
 */
export function frameAddress(value: unknown, siteHost?: string): FrameAddress | undefined {
  if (typeof value !== "string") return undefined;
  const text = value.trim();
  if (/[\\\u0000-\u0020\u007f]/.test(text) || !/^(?:https:)?\/\/[^/]/i.test(text)) return undefined;
  let url: URL;
  try {
    url = new URL(text, "https://site.invalid");
  } catch {
    return undefined;
  }
  if (url.protocol !== "https:" || url.port || url.username || url.password) return undefined;
  if (!HOST.test(url.hostname) || url.hostname === siteHost?.toLowerCase()) return undefined;
  return { href: url.href, host: url.hostname };
}

/** The height of a frame in pixels: what the owner gave, in limits that fit a page. */
export function frameHeight(value: unknown): number {
  const height = Math.round(Number(value));
  return Number.isFinite(height) && height > 0 ? Math.min(Math.max(height, 120), 2000) : 480;
}
