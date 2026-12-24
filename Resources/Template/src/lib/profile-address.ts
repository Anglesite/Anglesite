/**
 * The owner's own address as every page links to it: the root of a site always with its final slash
 * (#2667). `https://example.com` and `https://example.com/` are one address, but Mastodon compares
 * a `rel="me"` link with the profile's address as text, and the profile has the slash.
 *
 * Any other address stays exactly as the owner typed it: with a path, the forms with and without
 * the slash can be two pages, and only the site that has them knows.
 */
export function profileAddress(typed: string): string {
  if (!URL.canParse(typed)) return typed;
  const url = new URL(typed);
  const isRoot = /^https?:$/.test(url.protocol) && url.pathname === "/" && !url.search && !url.hash;
  return isRoot ? url.href : typed;
}
