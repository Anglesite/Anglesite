/**
 * The owner's profiles on other services, from `fediverse.links` in `anglesite.json`, as the
 * `<link rel="me">` addresses of the home page (#2695). Services such as Gravatar read these to see
 * that a site and a profile belong to the same person.
 *
 * Each address stays as the owner typed it. Only the site's own root gets its final slash, the one
 * form that the site has everywhere (#2667). A value that isn't a web address, such as pronouns, is
 * left out, and so is an address with a password in it.
 *
 * Reads `anglesite.json` at build time only: every home page is made then, on EmDash sites too.
 */
import { readAnglesiteConfig } from "../../scripts/anglesite-config.ts";
import { readConfig } from "../../scripts/config.ts";
import { profileAddress } from "./profile-address.ts";

/** The addresses for the page at `pathname`: none on any page but the home page. */
export function relMeLinks(pathname: string, siteRoot: string = process.cwd()): string[] {
  if (pathname !== "/") return [];
  return profileLinkAddresses(readAnglesiteConfig(siteRoot).fediverse?.links, readConfig("SITE_URL"));
}

/** The web addresses in `links`, each once and in the owner's order. `links` is hand-editable. */
export function profileLinkAddresses(links: unknown, siteUrl?: string): string[] {
  const ownHost = siteUrl && URL.canParse(siteUrl) ? new URL(siteUrl).host : undefined;
  const addresses = (Array.isArray(links) ? links : []).flatMap((link: { value?: unknown } | null) => {
    const typed = typeof link?.value === "string" ? link.value.trim() : "";
    if (!/^https?:\/\//i.test(typed) || !URL.canParse(typed)) return [];
    const { host, username, password } = new URL(typed);
    if (username || password) return [];
    return [host === ownHost ? profileAddress(typed) : typed];
  });
  return [...new Set(addresses)];
}
