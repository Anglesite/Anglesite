/**
 * What an entry's picture shows, for people who can't see it: the owner's description, else the
 * caption. `undefined` with neither, so that the `<img>` gets no `alt` and the accessibility checks
 * find it.
 */
export function pictureAlt(data: { imageAlt?: unknown; caption?: unknown }): string | undefined {
  for (const words of [data.imageAlt, data.caption]) {
    if (typeof words === "string" && words.trim()) return words.trim();
  }
  return undefined;
}
