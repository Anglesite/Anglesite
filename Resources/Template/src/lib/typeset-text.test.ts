import test from "node:test";
import assert from "node:assert/strict";
import {
  createTypesetter,
  typesetFeedItem,
  typesetFields,
  type PolytypoTextModule,
  type Typesetter,
} from "./typeset-text.ts";
import { toFeedItem, type FeedEntry } from "./feeds.ts";

const TITLE = 'She said "it\'s -- fine..."';

/** A stand-in for polytypo that knows only English and marks what it changed. */
const fakePolytypo: PolytypoTextModule = {
  transform(input, options) {
    if (options.locale !== "en") {
      throw Object.assign(new Error(`no rules for ${options.locale}`), { code: "POLYTYPO_UNKNOWN_LOCALE" });
    }
    return input.replaceAll('"', "\u201D");
  },
};

/** Marks every text it typesets, so a test can see which fields went through it. */
const marked: Typesetter = (text) => (typeof text === "string" ? (`<${text}>` as typeof text) : text);

/** Whether this site has polytypo installed, as the build would find it. */
async function polytypoInstalled(): Promise<boolean> {
  try {
    await import(["polytypo", "text"].join("/"));
    return true;
  } catch {
    return false;
  }
}

test("without polytypo, every text is shown as written, with one warning (#2605)", async () => {
  const warnings: string[] = [];
  const missing = Object.assign(new Error("Cannot find package 'polytypo'"), { code: "ERR_MODULE_NOT_FOUND" });
  const typeset = await createTypesetter(() => Promise.reject(missing), (message) => warnings.push(message));
  assert.equal(typeset(TITLE, { lang: "en" }), TITLE);
  assert.equal(typeset(undefined, { lang: "en" }), undefined);
  assert.equal(warnings.length, 1);
  assert.match(warnings[0], /hasn't installed polytypo yet/);
});

test("a polytypo that fails to load in another way also leaves the text as written", async () => {
  const warnings: string[] = [];
  const typeset = await createTypesetter(
    () => Promise.resolve({} as PolytypoTextModule),
    (message) => warnings.push(message),
  );
  assert.equal(typeset(TITLE, { lang: "en" }), TITLE);
  assert.equal(warnings.length, 1);
  assert.match(warnings[0], /couldn't load/);
});

test("the loaded transform is used with the entry's language and opt-out", async () => {
  const typeset = await createTypesetter(() => Promise.resolve(fakePolytypo), () => assert.fail("no warning expected"));
  assert.equal(typeset('"Hi"', { lang: "en" }), "\u201DHi\u201D");
  assert.equal(typeset('"Hi"', { lang: "en", typography: false }), '"Hi"');
  // A language the transform has no rules for is left alone, never given English quotes.
  assert.equal(typeset('"Hi"', { lang: "ja" }), '"Hi"');
  assert.equal(typeset("", { lang: "en" }), "");
});

test("typesetFields changes only the title, summary and caption, and adds no fields", () => {
  const item = { id: "a", title: "T", summary: "S", link: "https://example.com/", tags: ["x"] };
  const result = typesetFields(item, { lang: "en" }, marked);
  assert.deepEqual(result, { id: "a", title: "<T>", summary: "<S>", link: "https://example.com/", tags: ["x"] });
  assert.deepEqual(item, { id: "a", title: "T", summary: "S", link: "https://example.com/", tags: ["x"] });
  const withCaption = typesetFields({ caption: "C", title: undefined }, undefined, marked);
  assert.deepEqual(withCaption, { caption: "<C>", title: undefined });
  assert.equal("summary" in withCaption, false);
});

/** A note whose body has an address, a Markdown link and the punctuation polytypo would change. */
const NOTE_BODY = 'Read https://example.com/a--b?q="z"... and [the "guide"](https://example.com/c--d...) -- it\'s good';

function feedItem(collection: string, data: Record<string, unknown>, body?: string) {
  const entry: FeedEntry = { id: "e", collection, data: { publishDate: new Date("2026-12-01"), ...data }, body };
  return toFeedItem(collection, entry, "https://site.example/", "");
}

test("a feed summary cut from the body is left as written, address and link included (#2605)", () => {
  const data = { lang: "en" };
  const item = feedItem("notes", data, NOTE_BODY);
  assert.equal(item.summary, NOTE_BODY, "the excerpt is the whole short body");
  const result = typesetFeedItem(item, data, marked);
  assert.equal(result.summary, NOTE_BODY);
  assert.equal(result.title, undefined);
});

test("a feed item's own summary or caption, and its title, are typeset", () => {
  const withSummary = { title: "T", summary: "S", lang: "en" };
  const article = typesetFeedItem(feedItem("articles", withSummary, NOTE_BODY), withSummary, marked);
  assert.equal(article.title, "<T>");
  assert.equal(article.summary, "<S>");
  const withCaption = { caption: "C", lang: "en" };
  const photo = typesetFeedItem(feedItem("photos", withCaption, NOTE_BODY), withCaption, marked);
  assert.equal(photo.summary, "<C>");
  // An empty summary the author set is still theirs: nothing is cut from the body for it.
  const empty = { summary: "", lang: "en" };
  assert.equal(typesetFeedItem(feedItem("notes", empty, NOTE_BODY), empty, marked).summary, "<>");
});

test("with polytypo installed, feed and list titles get the entry's language's punctuation", async (t) => {
  if (!(await polytypoInstalled())) {
    t.skip("polytypo isn't installed on this site yet");
    return;
  }
  const typeset = await createTypesetter();
  assert.equal(typeset(TITLE, { lang: "en" }), "She said \u201Cit\u2019s\u2014fine\u2026\u201D");
  assert.equal(typeset(TITLE, { lang: "de" }), "She said \u201Eit\u2019s \u2013 fine\u2026\u201C");
  assert.equal(typeset(TITLE, { lang: "en", typography: false }), TITLE);
});

test("with polytypo installed, a body excerpt in a feed keeps its addresses and links", async (t) => {
  if (!(await polytypoInstalled())) {
    t.skip("polytypo isn't installed on this site yet");
    return;
  }
  const typeset = await createTypesetter();
  const data = { lang: "en" };
  assert.equal(typesetFeedItem(feedItem("notes", data, NOTE_BODY), data, typeset).summary, NOTE_BODY);
  const own = { summary: TITLE, lang: "en" };
  assert.equal(
    typesetFeedItem(feedItem("notes", own, NOTE_BODY), own, typeset).summary,
    "She said \u201Cit\u2019s\u2014fine\u2026\u201D",
  );
});
