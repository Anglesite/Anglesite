/**
 * Standard.site (Atmosphere) at-URI derivation — template side of increment 2
 * (docs/superpowers/specs/2026-08-04-atproto-standard-site-design.md §§2, 4, 9). Increment 1's
 * `StandardSitePublishCommand` (`Sources/AnglesiteCore/Design/StandardSitePublishCommand.swift`)
 * publishes `site.standard.publication`/`site.standard.document` records to the owner's PDS under
 * keys that are always the same for the same page, then persists the session DID and site UUID into
 * `.site-config` (`ATPROTO_DID`/`ATPROTO_SITE_ID`). So this module makes the same at-URIs at build
 * time with no network call and no publish-before-build ordering problem — the well-known generator
 * (`edge-artifacts.ts`) and the base layout's `<link>` tags both import it.
 *
 * The keys are TIDs (https://atproto.com/specs/tid), because the lexicons ask for one and a server
 * refuses any other key (#2819). `ATProtoRecordKey.swift` is the same code for the app. The two
 * must change together: they share the values in `standard-site.test.ts`.
 */

const FNV_OFFSET_BASIS = 14_695_981_039_346_656_037n;
const FNV_PRIME = 1_099_511_628_211n;
const MASK_64 = 0xffffffffffffffffn;

/**
 * 64-bit FNV-1a in hex, the same as `POSSEStableKey.make` in
 * `Sources/AnglesiteCore/Social/POSSEClients.swift` (`&*=` wraps to 64 bits there, and a `BigInt`
 * mask does here). It spreads keys; it protects nothing.
 */
export function fnv1a(value: string): string {
  let hash = FNV_OFFSET_BASIS;
  for (const byte of new TextEncoder().encode(value)) {
    hash ^= BigInt(byte);
    hash = (hash * FNV_PRIME) & MASK_64;
  }
  return hash.toString(16);
}

const TID_CHARACTERS = "234567abcdefghijklmnopqrstuvwxyz";

/** 32-bit FNV-1a. */
function fnv1a32(value: string): number {
  let hash = 0x811c9dc5;
  for (const byte of new TextEncoder().encode(value)) {
    hash = Math.imul(hash ^ byte, 0x01000193) >>> 0;
  }
  return hash;
}

/**
 * A TID that is always the same for the same `date` and `seed`: the date, with the parts that are
 * random in other TIDs taken from the seed. This is `stableRkey` of `@dwk/standard-site`
 * (https://github.com/davidwkeith/workers/pull/766), so an article keeps its record when its site
 * changes between that package and Anglesite. It must never change.
 */
export function stableRkey(date: Date, seed: string): string {
  const hash = fnv1a32(seed);
  const micros = BigInt(Math.max(0, date.getTime())) * 1000n + BigInt((hash >>> 10) % 1000);
  let value = micros * 1024n + BigInt(hash & 0x3ff);
  let key = "";
  for (let i = 0; i < 13; i++) {
    key = TID_CHARACTERS.charAt(Number(value & 31n)) + key;
    value >>= 5n;
  }
  return key;
}

/**
 * The key of a record that has no date of its own. Its date comes from the seed too, between 1970
 * and 2004: with one fixed date, 1,000 records would have a 40% chance of two equal keys.
 */
function undatedRkey(seed: string): string {
  return stableRkey(new Date(Number(BigInt(`0x${fnv1a(seed)}`) & 0xffffffffffn)), seed);
}

/**
 * The publication record's key. `siteID` is the value of `ATPROTO_SITE_ID`: the site's UUID, or the
 * key itself, for a site that had a publication record before it came to Anglesite.
 */
export function standardSitePublicationRkey(siteID: string): string {
  return /^[234567a-j][234567a-z]{12}$/.test(siteID) ? siteID : undatedRkey(siteID);
}

/**
 * The key of the document record for the page at `path`. `publishedAt` is the entry's date in its
 * frontmatter; leave it out only for an entry that has none, such as an event. The publication's key
 * is a part of it, so that two sites on one account can't replace each other's records.
 */
export function standardSiteDocumentRkey(siteID: string, path: string, publishedAt?: Date): string {
  const seed = `${standardSitePublicationRkey(siteID)}\n${path}`;
  return publishedAt ? stableRkey(publishedAt, seed) : undatedRkey(seed);
}

/** The publication record's at-URI, matching what `AtprotoPutRecordClient.putRecord` returns. */
export function standardSitePublicationURI(did: string, siteID: string): string {
  return `at://${did}/site.standard.publication/${standardSitePublicationRkey(siteID)}`;
}

/**
 * One document record's at-URI for the page at `path` (e.g. `/blog/hello-world/`), whose entry has
 * the date `publishedAt` (see `standardSiteDocumentRkey`).
 */
export function standardSiteDocumentURI(did: string, siteID: string, path: string, publishedAt?: Date): string {
  return `at://${did}/site.standard.document/${standardSiteDocumentRkey(siteID, path, publishedAt)}`;
}

/**
 * Shape check for "this `.well-known/site.standard.publication` content is Anglesite's own prior
 * output" — the ownership-detection role `isSecurityTxtMarkerOwned`/`isMTAStsMarkerOwned` play for
 * their generators. Unlike those two, the response body here must be *exactly* the at-URI (per
 * the design doc's verification contract), leaving no room for a separate marker line, so
 * ownership is inferred from shape instead — the same tradeoff `/.well-known/atproto-did` makes
 * for its bare-DID body. A reconnected Bluesky account (new DID/siteID) still matches this shape,
 * so the generator can overwrite its own prior output cleanly on redeploy.
 */
const STANDARD_SITE_PUBLICATION_URI_PATTERN = /^at:\/\/[^\s/]+\/site\.standard\.publication\/[^\s/]+$/;
export function isStandardSitePublicationURI(content: string | null): boolean {
  return content !== null && STANDARD_SITE_PUBLICATION_URI_PATTERN.test(content.trim());
}
