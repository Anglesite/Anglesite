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
