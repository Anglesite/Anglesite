import { test } from "node:test";
import assert from "node:assert/strict";
import { articlePermalink, type EmDashArticleData } from "./emdash-articles.ts";
import {
  STANDARD_SITE_LISTING_VERSION,
  hasStandardSiteRecord,
  standardSiteArticle,
  standardSiteListing,
  standardSiteResponse,
} from "./standard-site-articles.ts";

const published = new Date("2026-10-01T09:00:00Z");
const updated = new Date("2026-10-02T10:00:00Z");
const paragraph = (text: string) => ({ _type: "block", style: "normal", children: [{ _type: "span", text }] });

function article(overrides: Partial<EmDashArticleData> = {}): EmDashArticleData {
  return {
    id: "01J",
    slug: "council-vote",
    title: "Council vote",
    summary: "How they voted",
    content: [paragraph("The council voted."), paragraph("It passed.")],
    publishedAt: published,
    updatedAt: updated,
    terms: { tag: [{ label: "Local Politics" }] },
    ...overrides,
  };
}
const nothingWithheld = () => false;

test("an article is listed with the fields its record takes", () => {
  assert.deepEqual(standardSiteArticle(article()), {
    path: "/articles/council-vote/",
    title: "Council vote",
    description: "How they voted",
    tags: ["Local Politics"],
    publishedAt: "2026-10-01T09:00:00.000Z",
    updatedAt: "2026-10-02T10:00:00.000Z",
    textContent: "The council voted.\nIt passed.",
  });
});

test("the listed path is the one the article page names, for any slug", () => {
  assert.equal(standardSiteArticle(article({ slug: "café-vote" }))?.path, articlePermalink("café-vote"));
});

test("an article with no slug or no publish date has no record", () => {
  assert.equal(standardSiteArticle(article({ slug: null })), null);
  assert.equal(standardSiteArticle(article({ publishedAt: null })), null);
});

test("an article not edited since it was published has no updatedAt", () => {
  assert.equal(standardSiteArticle(article({ updatedAt: published }))?.updatedAt, undefined);
});

test("a listing names its next page only when there is one", () => {
  const last = standardSiteListing([article()], nothingWithheld);
  assert.equal(last.version, STANDARD_SITE_LISTING_VERSION);
  assert.equal(last.articles.length, 1);
  assert.equal("next" in last, false);
  assert.equal(standardSiteListing([article()], nothingWithheld, "abc").next, "abc");
});

test("an article whose page would be withheld is left out, whichever field is at fault", () => {
  const secret = "SECRET-123";
  const isWithheld = (html: string) => html.includes(secret);
  const inLink = [{
    _type: "block",
    children: [{ _type: "span", text: "here", marks: ["a"] }],
    markDefs: [{ _key: "a", _type: "link", href: `https://example.com/?key=${secret}` }],
  }];
  for (const overrides of [
    { title: secret },
    { summary: secret },
    { content: [paragraph(secret)] },
    { content: inLink },
    { terms: { tag: [{ label: secret }] } },
  ]) {
    const { articles } = standardSiteListing([article(overrides), article({ slug: "fine" })], isWithheld);
    assert.deepEqual(articles.map((a) => a.path), ["/articles/fine/"], JSON.stringify(overrides));
  }
});

test("a failed query is an error, never a list with no articles", async () => {
  const failed = standardSiteResponse({ entries: [], error: new Error("D1_ERROR") }, nothingWithheld);
  assert.equal(failed.status, 503);
  assert.equal(failed.headers.get("Cache-Control"), "no-store");
  assert.equal(await failed.text(), "");
});

test("a site with no articles answers an empty list, and an empty page ends the listing", async () => {
  const empty = standardSiteResponse({ entries: [], nextCursor: "abc" }, nothingWithheld);
  assert.equal(empty.status, 200);
  assert.deepEqual(await empty.json(), { version: STANDARD_SITE_LISTING_VERSION, articles: [] });
});

test("a page of articles is served as uncached JSON with its next cursor", async () => {
  const page = standardSiteResponse({ entries: [{ data: article() }], nextCursor: "abc" }, nothingWithheld);
  assert.equal(page.status, 200);
  assert.match(page.headers.get("Content-Type") ?? "", /^application\/json/);
  assert.equal(page.headers.get("Cache-Control"), "no-store");
  assert.equal(((await page.json()) as { next?: string }).next, "abc");
});

test("a page links to its record only when the article was live at the build", () => {
  const builtAt = "2026-10-01T12:00:00.000Z";
  assert.equal(hasStandardSiteRecord(published, builtAt), true);
  assert.equal(hasStandardSiteRecord(new Date("2026-10-01T12:00:01Z"), builtAt), false);
  assert.equal(hasStandardSiteRecord(undefined, builtAt), false);
  assert.equal(hasStandardSiteRecord(published, undefined), false);
  assert.equal(hasStandardSiteRecord(published, "not a date"), false);
});
