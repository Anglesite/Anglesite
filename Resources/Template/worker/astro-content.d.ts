/**
 * What the Worker's type check (`tsconfig.json` beside this file) needs of Astro's `astro:content`,
 * which `src/lib/collections.ts` takes a type from. Astro generates the real module for the site's
 * own type check, and this program doesn't read it.
 */
declare module "astro:content" {
  export type CollectionKey = string;
}
