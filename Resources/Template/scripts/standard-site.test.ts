import assert from "node:assert/strict";
import { test } from "node:test";
import {
  fnv1a,
  isStandardSitePublicationURI,
  stableRkey,
  standardSiteDocumentRkey,
  standardSiteDocumentURI,
  standardSitePublicationRkey,
  standardSitePublicationURI,
} from "./standard-site.ts";

// The app makes the same keys (`ATProtoRecordKey.swift`). The values of the first three tests stand
// in `Tests/AnglesiteCorePortableTests/ATProtoRecordKeyTests.swift` too. When one side changes, only
// its own suite fails: make the other side the same again, and don't change the values. A key that
// changes gives every published post a second record.
const SITE = "11111111-2222-3333-4444-555555555555";
const TID = /^[234567a-j][234567a-z]{12}$/;

test("fnv1a matches the Swift POSSEStableKey.make fixture", () => {
  assert.equal(fnv1a(""), "cbf29ce484222325");
  assert.equal(fnv1a("a"), "af63dc4c8601ec8c");
  assert.equal(fnv1a(SITE), "5ff56bf05c1d58f9");
  assert.equal(fnv1a(`${SITE}\n/blog/hello-world/`), "2da1b8cd0c953401");
});

test("the rule for a date and a seed is the one of @dwk/standard-site", () => {
  assert.equal(stableRkey(new Date("2026-12-26T10:00:00.000Z"), "/posts/hello"), "3n5ku2ismwgze");
  assert.equal(stableRkey(new Date("2026-01-01T00:00:00Z"), "/notes/hello/"), "3mbd3542kc24t");
  assert.equal(stableRkey(new Date("2022-07-08T10:00:00.250Z"), "/blog/caf%C3%A9/"), "3j5d33ysb5iyq");
  assert.equal(stableRkey(new Date("1969-07-20T20:17:00Z"), "/moon/"), "2222222223jzg");
});

test("the publication's key is a part of each document's key", () => {
  const date = new Date("2026-01-01T00:00:00Z");
  assert.equal(standardSitePublicationRkey(SITE), "2xewzdeb5bjyt");
  assert.equal(standardSiteDocumentRkey(SITE, "/notes/hello/", date), "3mbd3542kroes");
  assert.equal(standardSiteDocumentRkey(SITE, "/events/hello-event/"), "2uukhox2e2spp");
  // The key of a record that the site had before it came to Anglesite.
  const earlier = "3lwafzkjqm25s";
  assert.equal(standardSitePublicationRkey(earlier), earlier);
  assert.equal(standardSiteDocumentRkey(earlier, "/notes/hello/", date), "3mbd3542knjsl");
  assert.equal(standardSiteDocumentRkey(earlier, "/events/hello-event/"), "236l3dlo7c7fm");
});

test("every key is a TID, and differs across paths, dates and sites", () => {
  const date = new Date("2026-01-01T00:00:00Z");
  const keys = [
    standardSitePublicationRkey("site-1"),
    standardSitePublicationRkey("site-2"),
    standardSiteDocumentRkey("site-1", "/notes/hello/"),
    standardSiteDocumentRkey("site-2", "/notes/hello/"),
    standardSiteDocumentRkey("site-1", "/notes/hello/", date),
    standardSiteDocumentRkey("site-2", "/notes/hello/", date),
    standardSiteDocumentRkey("site-1", "/notes/other/", date),
    standardSiteDocumentRkey("site-1", "/notes/hello/", new Date(date.getTime() + 1)),
    ...Array.from({ length: 2000 }, (_, i) => standardSiteDocumentRkey("site-1", `/events/${i}/`)),
  ];
  for (const key of keys) assert.match(key, TID);
  assert.equal(new Set(keys).size, keys.length);
});

test("the at-URIs carry the keys", () => {
  const did = "did:plc:owner";
  const date = new Date("2026-01-01T00:00:00Z");
  assert.equal(
    standardSitePublicationURI(did, "site-1"),
    `at://${did}/site.standard.publication/${standardSitePublicationRkey("site-1")}`,
  );
  assert.equal(
    standardSiteDocumentURI(did, "site-1", "/notes/hello/", date),
    `at://${did}/site.standard.document/${standardSiteDocumentRkey("site-1", "/notes/hello/", date)}`,
  );
});

test("isStandardSitePublicationURI recognizes the generated shape and rejects everything else", () => {
  assert.equal(isStandardSitePublicationURI("at://did:plc:owner/site.standard.publication/anglesite-abc123"), true);
  // Trailing newline (how the generator writes the file) still matches.
  assert.equal(isStandardSitePublicationURI("at://did:plc:owner/site.standard.publication/anglesite-abc123\n"), true);
  assert.equal(isStandardSitePublicationURI(null), false);
  assert.equal(isStandardSitePublicationURI(""), false);
  assert.equal(isStandardSitePublicationURI("hand-authored text"), false);
  // A document (not publication) at-URI must not be mistaken for the publication one.
  assert.equal(isStandardSitePublicationURI("at://did:plc:owner/site.standard.document/anglesite-abc123"), false);
});
