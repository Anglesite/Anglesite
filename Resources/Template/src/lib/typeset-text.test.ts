import test from "node:test";
import assert from "node:assert/strict";
import { createTypesetter, typesetFields, type PolytypoTextModule, type Typesetter } from "./typeset-text.ts";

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
  const marked: Typesetter = (text) => (typeof text === "string" ? (`<${text}>` as typeof text) : text);
  const item = { id: "a", title: "T", summary: "S", link: "https://example.com/", tags: ["x"] };
  const result = typesetFields(item, { lang: "en" }, marked);
  assert.deepEqual(result, { id: "a", title: "<T>", summary: "<S>", link: "https://example.com/", tags: ["x"] });
  assert.deepEqual(item, { id: "a", title: "T", summary: "S", link: "https://example.com/", tags: ["x"] });
  const withCaption = typesetFields({ caption: "C", title: undefined }, undefined, marked);
  assert.deepEqual(withCaption, { caption: "<C>", title: undefined });
  assert.equal("summary" in withCaption, false);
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
