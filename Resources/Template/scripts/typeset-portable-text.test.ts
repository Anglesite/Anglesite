import test from "node:test";
import assert from "node:assert/strict";
import { transform } from "polytypo/text";
import { resolveTypography, bundledTypography } from "./typography";
import { typesetArticle, typesetPortableText } from "./typeset-portable-text";

const en = resolveTypography(undefined, undefined, "en")!;
const fr = resolveTypography(undefined, undefined, "fr")!;

function span(text: string, marks: string[] = []) {
  return { _type: "span", _key: `k${text.length}`, text, marks };
}

function block(...children: ReturnType<typeof span>[]) {
  return { _type: "block", _key: "b1", style: "normal", markDefs: [], children };
}

const texts = (value: unknown) =>
  (value as Array<{ children: Array<{ text: string }> }>).map((b) => b.children.map((c) => c.text));

test("a quote that opens in one span and closes in the next gets the right pair", () => {
  const value = [block(span('She said "hello'), span(' there"', ["strong"]), span(" and left."))];
  assert.deepEqual(texts(typesetPortableText(value, en)), [["She said “hello", " there”", " and left."]]);
});

test("the joined text matches what polytypo gives the same plain text", () => {
  const value = [block(span("It's 1990-1995 -- don't..."), span(' "ok"'))];
  const joined = texts(typesetPortableText(value, en))[0].join("");
  assert.equal(joined, transform("It's 1990-1995 -- don't... \"ok\"", { locale: "en" }));
});

test("code spans are never edited, and quotes around them still pair", () => {
  const value = [block(span('Type "'), span('print("hi")', ["code"]), span('" to run it.'))];
  assert.deepEqual(texts(typesetPortableText(value, en)), [["Type “", 'print("hi")', "” to run it."]]);
});

test("marks, mark definitions and keys stay where they were", () => {
  const link = { _key: "l1", _type: "link", href: "https://example.com/" };
  const value = [
    { ...block(span("Read "), span('"the guide"', ["l1"]), span("...")), markDefs: [link] },
  ];
  const [out] = typesetPortableText(value, en) as typeof value;
  assert.deepEqual(out.markDefs, [link]);
  assert.deepEqual(out.children.map((c) => c.marks), [[], ["l1"], []]);
  assert.deepEqual(out.children.map((c) => c._key), value[0].children.map((c) => c._key));
  assert.deepEqual(out.children.map((c) => c.text), ["Read ", "“the guide”", "…"]);
});

test("French gets guillemets and no-break spaces", () => {
  const value = [block(span('Il a dit "bonjour" ! Vraiment ?'))];
  assert.deepEqual(texts(typesetPortableText(value, fr)), [[transform('Il a dit "bonjour" ! Vraiment ?', { locale: "fr" })]]);
  assert.match(texts(typesetPortableText(value, fr))[0][0], /«/);
});

test("a link directly inside French guillemets keeps its text; the no-break spaces stay outside", () => {
  const link = { _key: "l1", _type: "link", href: "https://example.com/" };
  const value = [{ ...block(span('Lisez "'), span("le guide", ["l1"]), span('".')), markDefs: [link] }];
  const [out] = texts(typesetPortableText(value, fr));
  assert.equal(out[1], "le guide");
  assert.match(out[0], /«\s$/u);
  assert.match(out[2], /^\s»/u);
  assert.equal(out.join(""), transform('Lisez "le guide".', { locale: "fr" }));
});

test("guillemets typed as such hold their no-break spaces too, not the link inside them", () => {
  const value = [block(span("Lisez «"), span("le guide", ["l1"]), span("» ici."))];
  const [out] = texts(typesetPortableText(value, fr));
  assert.equal(out[1], "le guide");
  assert.equal(out.join(""), transform("Lisez «le guide» ici.", { locale: "fr" }));
});

test("an insertion at the start of a replacement lands before the replaced text", () => {
  // polytypo reports the ellipsis (5–8) and a no-break space at 5 after `«`.
  const text = "Il dit «...»";
  assert.deepEqual(texts(typesetPortableText([block(span(text))], fr)), [[transform(text, { locale: "fr" })]]);
  assert.match(texts(typesetPortableText([block(span(text))], fr))[0][0], /«\s…/u);
});

test("an inline object keeps the text on either side of it apart, and passes through untouched", () => {
  const footnote = { _type: "footnoteRef", _key: "f1", ref: "n1" };
  const value = [{ ...block(), children: [span("x"), footnote, span('"hi" -- ok')] }];
  const [out] = typesetPortableText(value, en) as typeof value;
  assert.equal(out.children[1], footnote);
  // Read as touching, `x"hi"` would keep its straight quotes.
  assert.deepEqual(out.children.map((c) => (c as { text?: string }).text), ["x", undefined, "“hi”—ok"]);
  assert.ok(!JSON.stringify(out).includes("\uFFFC"));
  // Only inline objects and code: nothing to typeset.
  const onlyObjects = [{ ...block(), children: [footnote, span('"x"', ["code"])] }];
  assert.equal(typesetPortableText(onlyObjects, en), onlyObjects);
});

test("an edit that would straddle two spans is left out", () => {
  const value = [block(span("Wait.."), span(".", ["em"]))];
  assert.deepEqual(texts(typesetPortableText(value, en)), [["Wait..", "."]]);
});

test("no settings, an unsupported language or typography off leave the value as it is", () => {
  const value = [block(span('"hi"'))];
  assert.equal(typesetPortableText(value, null), value);
  assert.equal(resolveTypography(undefined, undefined, "ja"), null);
  assert.equal(resolveTypography(false, undefined, "en"), null);
  assert.equal(resolveTypography({ enabled: false }, undefined, "en"), null);
});

test("non-text blocks and non-arrays pass through untouched", () => {
  const image = { _type: "image", alt: '"x"', caption: '"y"' };
  const code = { _type: "code", code: 'a = "b"' };
  const value = [image, code];
  assert.equal(typesetPortableText(value, en), value);
  assert.equal(typesetPortableText("plain", en), "plain");
  assert.equal(typesetPortableText(undefined, en), undefined);
});

test("typesetting is idempotent and never modifies its input", () => {
  const value = [block(span('"one" -- two...'))];
  const before = JSON.stringify(value);
  const once = typesetPortableText(value, en);
  assert.equal(JSON.stringify(value), before);
  assert.deepEqual(typesetPortableText(once, en), once);
  assert.equal(typesetPortableText(once, en), once);
});

test("rule switches reach the body", () => {
  const noQuotes = resolveTypography({ rules: { quotes: false } }, undefined, "en")!;
  const out = texts(typesetPortableText([block(span('"a" -- b'))], noQuotes))[0][0];
  assert.equal(out, transform('"a" -- b', { locale: "en", rules: { quotes: false } }));
  assert.match(out, /^"a"/);
});

test("an article's title, summary and body are typeset; other fields are left as written", () => {
  const data = {
    id: "1",
    slug: "a",
    title: 'The "best" one',
    summary: "Short... and sweet",
    content: [block(span("It's here."))],
    bylines: [{ byline: { displayName: "Pat O'Brien" } }],
  };
  const out = typesetArticle(data, { resolved: en });
  assert.equal(out.title, "The “best” one");
  assert.equal(out.summary, "Short… and sweet");
  assert.deepEqual(texts(out.content), [["It’s here."]]);
  assert.equal(out.bylines, data.bylines);
  assert.equal(typesetArticle(data, { resolved: null }), data);
  const listing = typesetArticle(data, { resolved: en, body: false });
  assert.equal(listing.title, "The “best” one");
  assert.equal(listing.content, data.content);
});

test("the bundled typography setting parses, and bad JSON counts as none", () => {
  assert.equal(bundledTypography(undefined), undefined);
  assert.equal(bundledTypography("false"), false);
  assert.deepEqual(bundledTypography('{"rules":{"dashes":false}}'), { rules: { dashes: false } });
  assert.equal(bundledTypography("{not json"), undefined);
});

test("the stand-in for a missing polytypo reports no rules for any language", async () => {
  const fallback = await import("./polytypo-text-fallback");
  for (const call of [() => fallback.transform("", { locale: "en" }), () => fallback.analyze("", { locale: "fr" })]) {
    assert.throws(call, (err: { code?: string }) => err.code === "POLYTYPO_UNKNOWN_LOCALE");
  }
});
