#!/usr/bin/env npx tsx
/**
 * The links from the built site in `dist/` to pages on other sites (Anglesite #2807), for the app's
 * "Keep links to other sites working": it asks the Internet Archive to save these pages, and checks
 * each week that they are still there.
 *
 * It lists `<a href>` only: a picture, a stylesheet or a script from another site is not a page.
 * `dist/` holds only what visitors can open, so drafts, posts with a future date and posts for
 * selected readers are never in the list.
 *
 * The list goes to another organization, which keeps public copies, so these are left out too:
 *
 * - links on a page that is hidden from search engines (`noindex`);
 * - addresses with a name or password, or with a key in them (`isPrivateAddress`);
 * - shared files, for example on Google Drive, Dropbox or iCloud;
 * - addresses on a local or private network, and the example addresses in a new site's posts;
 * - pages that are already in a web archive;
 * - links that visitors made (`rel="ugc"`): the people who replied to a post, liked it or
 *   mentioned it.
 *
 * Each link comes with the date of the earliest post that has it, so the app can look for the copy
 * nearest to that date, and with the newest posts first.
 *
 * Usage:
 *   tsx scripts/outbound-links.ts          # one address on each line
 *   tsx scripts/outbound-links.ts --json   # one line of JSON (what the app reads)
 *
 * Exit codes: 0, or 2 when there are no built pages. No network.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { NoBuiltPagesError, classify, siteHostsFromDomain, walkFiles } from "./broken-links.ts";
import { publicDirectoryFor } from "./build-output.ts";
import { readConfig } from "./config.ts";
import { pageElements, type PageElement } from "./html-tree.ts";
import { classesOf, decodeAttribute } from "./saved-links.ts";

export interface OutboundLink {
  /** The address, without a fragment. */
  url: string;
  /** The date of the earliest post that has the link, `YYYY-MM-DD`, or `null` when no post does. */
  published: string | null;
}

export interface OutboundLinksReport {
  version: 1;
  /** Newest post first; links on no post are last. */
  links: OutboundLink[];
}

/** Names of query parameters that let whoever has the address in. */
const KEY_PARAMETERS =
  /^(?:.*[-_.])?(?:token|key|apikey|secret|signature|sig|password|passwd|pwd|pass|auth|authkey|code|otp|session|sessionid|sid|jwt|ticket|invite|credential|hmac|resourcekey|accesstoken|authtoken)$/i;

/** Hosts whose links open one shared file, folder or meeting, for whoever has the address. */
const SHARED_FILE_HOSTS = [
  "drive.google.com", "docs.google.com", "photos.app.goo.gl", "photos.google.com", "forms.gle",
  "dropbox.com", "db.tt", "icloud.com", "1drv.ms", "onedrive.live.com", "sharepoint.com", "box.com",
  "wetransfer.com", "we.tl", "mega.nz", "zoom.us", "meet.google.com", "teams.microsoft.com",
];

/** Web archives: their pages are copies already. */
const ARCHIVE_HOSTS = ["archive.org", "archive.today", "archive.ph", "archive.is", "archive.li", "archive.vn", "archive.md", "perma.cc", "webcitation.org", "ghostarchive.org"];

/** Names that belong to nobody, such as the links in a new site's first posts. */
const EXAMPLE_HOSTS = ["example.com", "example.net", "example.org"];

/** Names that only a local network answers to. */
const LOCAL_SUFFIXES = ["localhost", "local", "internal", "intranet", "lan", "home", "corp", "home.arpa", "test", "invalid", "onion"];

function isOn(host: string, domains: readonly string[]): boolean {
  return domains.some((domain) => host === domain || host.endsWith(`.${domain}`));
}

/** Whether an address must not be sent to the archive. See the list at the top of this file. */
export function isPrivateAddress(address: string): boolean {
  let url: URL;
  try {
    url = new URL(address);
  } catch {
    return true;
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") return true;
  if (url.username !== "" || url.password !== "") return true;
  const host = url.hostname.toLowerCase().replace(/\.$/, "");
  // A public page has a name with a dot in it. An IP address is a device, not a site.
  if (!host.includes(".") || host.startsWith("[") || /^[\d.]+$/.test(host) || isOn(host, LOCAL_SUFFIXES)) return true;
  if (isOn(host, SHARED_FILE_HOSTS) || isOn(host, ARCHIVE_HOSTS) || isOn(host, EXAMPLE_HOSTS)) return true;
  // `X-Amz-Signature` and `accessToken` are keys too.
  return [...url.searchParams.keys()].some((name) => KEY_PARAMETERS.test(name.replace(/([a-z])([A-Z])/g, "$1-$2")));
}

function closestEntry(element: PageElement): PageElement | null {
  for (let at: PageElement | null = element; at; at = at.parent) if (classesOf(at).includes("h-entry")) return at;
  return null;
}

/** `YYYY-MM-DD` of a date in the page, or `null` when it isn't one. */
function day(value: string | undefined): string | null {
  return /^\d{4}-\d{2}-\d{2}(?!\d)/.exec((value ?? "").trim())?.[0] ?? null;
}

/** The links of one built page, with the date of the post each one is in. */
export function linksOnPage(html: string, siteHosts: Set<string>): OutboundLink[] {
  const elements = pageElements(html);
  const meta = (name: string) =>
    elements.find((e) => e.tag === "meta" && (e.attributes.get("name") ?? e.attributes.get("property"))?.toLowerCase() === name)
      ?.attributes.get("content");
  if (/\b(?:noindex|none)\b/i.test(meta("robots") ?? "")) return [];

  // The date of each post on the page. A reply shown under a post has a date of its own (`h-cite`).
  const dates = new Map<PageElement, string>();
  for (const element of elements) {
    if (!classesOf(element).includes("dt-published")) continue;
    let cited = false;
    for (let at = element.parent; at; at = at.parent) cited ||= classesOf(at).includes("h-cite");
    const entry = closestEntry(element);
    const date = day(element.attributes.get("datetime"));
    if (!cited && entry && date && !dates.has(entry)) dates.set(entry, date);
  }
  const pageDate = day(meta("article:published_time"));

  const links: OutboundLink[] = [];
  for (const element of elements) {
    if (element.tag !== "a") continue;
    // A link that already leads to its saved copy still counts as the original.
    const href = element.attributes.get("data-originalurl") ?? element.attributes.get("href");
    if (href === undefined || (element.attributes.get("rel") ?? "").toLowerCase().split(/\s+/).includes("ugc")) continue;
    const target = classify(decodeAttribute(href), siteHosts);
    if (target.kind !== "external" || isPrivateAddress(target.url)) continue;
    const entry = closestEntry(element);
    links.push({ url: target.url, published: (entry && dates.get(entry)) ?? pageDate });
  }
  return links;
}

/** Every link of the built site once, with its earliest date. */
export function outboundLinks(distDir: string, siteHosts: Set<string> = new Set()): OutboundLinksReport {
  const pages = walkFiles(distDir).filter((file) => file.endsWith(".html")).sort();
  if (pages.length === 0) throw new NoBuiltPagesError(distDir);
  const earliest = new Map<string, string | null>();
  for (const page of pages) {
    for (const { url, published } of linksOnPage(readFileSync(join(distDir, page), "utf-8"), siteHosts)) {
      const known = earliest.get(url);
      if (known === undefined || known === null || (published !== null && published < known)) earliest.set(url, published ?? known ?? null);
    }
  }
  const links = [...earliest].map(([url, published]) => ({ url, published }));
  links.sort((a, b) => compare(b.published ?? "", a.published ?? "") || compare(a.url, b.url));
  return { version: 1, links };
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** The hosts of this site: its domain, and the address Cloudflare gave it. */
function siteHosts(): Set<string> {
  return new Set([...siteHostsFromDomain(readConfig("DOMAIN")), ...siteHostsFromDomain(readConfig("SITE_URL"))]);
}

if (process.argv[1]?.endsWith("outbound-links.ts")) {
  try {
    const report = outboundLinks(publicDirectoryFor(undefined, process.cwd()), siteHosts());
    console.log(process.argv.includes("--json") ? JSON.stringify(report) : report.links.map((link) => link.url).join("\n"));
  } catch (err) {
    if (!(err instanceof NoBuiltPagesError)) throw err;
    console.error(err.message);
    process.exitCode = 2;
  }
}
