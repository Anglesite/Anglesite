/**
 * A path on this site only (`/audio/a.mp3`), for media blocks (#2348): never another site and
 * never a `javascript:` URL. The site's Content-Security-Policy has no `media-src`, so
 * `default-src 'self'` applies to `<audio>`, `<video>` and `<track>`, and the browser blocks a file
 * from another site with no visible error. Refusing it here makes the block show nothing in the
 * preview instead.
 *
 * Backslashes and control characters are refused outright, since the URL parser reads `\` as `/`
 * and drops tabs and newlines (so `/\host/…` would be another site), and the path must still
 * resolve to the same origin.
 */
export function sitePath(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  const path = value.trim();
  if (!path.startsWith("/") || /[\\\u0000-\u001f\u007f]/.test(path)) return undefined;
  const base = "https://site.invalid";
  try {
    return new URL(path, base).origin === base ? path : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Where a link may go: a path on this site (as {@link sitePath}) or an `http(s)://` address on
 * another site. A link is navigation, not a file the page loads, so the CSP doesn't limit it; but it
 * must never be a `javascript:` URL, and a site path must stay on the site.
 */
export function linkAddress(value: unknown): string | undefined {
  const path = sitePath(value);
  if (path !== undefined || typeof value !== "string") return path;
  const address = value.trim();
  if (/[\\\u0000-\u001f\u007f\s]/.test(address) || !/^https?:\/\/[^/]/i.test(address)) return undefined;
  try {
    return new URL(address).protocol.startsWith("http") ? address : undefined;
  } catch {
    return undefined;
  }
}
