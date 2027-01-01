import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { validateHtml } from "./a11y-validate";
import { drawingForPage } from "../src/lib/drawing";
import { patchPages, withDrawings } from "./page-drawings";

const THEMED = `<svg viewBox="0 0 8 4"><path class="f-accent" fill="#f59e0b"/><text>Tea &amp; cake</text></svg>`;
const themed = drawingForPage(THEMED);
const markup = "svg" in themed ? themed.svg : "";
const SEARCH = 'data-pagefind-index-attrs="aria-label,data-words" data-words="Tea &amp; cake"';
const read = (src: string) => (src === "/a.svg" ? themed : drawingForPage(src === "/plain.svg" ? "<svg><path/></svg>" : ""));

test("a drawing with theme colors takes the place of its picture, with the same name", () => {
  assert.equal(
    withDrawings(`<p>See <img src="/a.svg" alt="Tea &#x26; &quot;cake&quot;" title='A "stand"' loading="lazy"/> here</p>`, read),
    `<p>See <span class="drawing" role="img" aria-label="Tea &#x26; &quot;cake&quot;" ${SEARCH} title="A &quot;stand&quot;">${markup}</span> here</p>`,
  );
  assert.equal(withDrawings(`<img alt="" src="/a.svg">`, read), `<span class="drawing" aria-hidden="true" ${SEARCH}>${markup}</span>`);
});

test("a drawing without words for people who can't see it is still an error", () => {
  const rules = (html: string) => validateHtml(withDrawings(html, read)).map((issue) => issue.rule);
  assert.deepEqual(rules(`<img src="/a.svg">`), ["image-name-missing"]);
  assert.deepEqual(rules(`<img src="/a.svg" alt="Image">`), ["img-alt-placeholder"]);
  assert.deepEqual(rules(`<img src="/a.svg" alt="A hill"><img src="/a.svg" alt="">`), []);
});

test("all else stays as it is", () => {
  const kept = [
    `<img src="/plain.svg" alt="x">`, `<img src="/none.svg" alt="x">`, `<img src="/a.png" alt="x">`, `<img src="https://example.com/a.svg" alt="x">`,
    `<img src="/a.svg?v=1" alt="x">`, `<img class="logo" src="/a.svg" alt="x">`, `<img data-src="/a.svg" alt="x">`,
    `<!-- <img src="/a.svg" alt="x"> -->`, `<script>"<img src='/a.svg'>"</script>`, `<template><img src="/a.svg"></template>`,
    `<code>&lt;img src="/a.svg"></code>`,
  ];
  for (const html of kept) assert.equal(withDrawings(html, read), html);
});

test("the build says why a drawing with theme colors stays a picture, once", (t) => {
  const warn = t.mock.method(console, "warn", () => {});
  const dist = mkdtempSync(join(tmpdir(), "page-drawings-"));
  try {
    writeFileSync(join(dist, "a.svg"), THEMED.replace("<path", '<path id="x"'));
    writeFileSync(join(dist, "logo.svg"), '<svg><path id="x"/></svg>');
    for (const page of ["one.html", "two.html"]) writeFileSync(join(dist, page), `<img src="/a.svg" alt="A"><img src="/logo.svg" alt="B">`);
    patchPages(dist);
    assert.deepEqual(warn.mock.calls.map((call) => call.arguments[0]), ["[page-drawings] /a.svg is shown as a picture, without the theme's colors (the attribute id)."]);
  } finally {
    rmSync(dist, { recursive: true, force: true });
  }
});

test("each page of a built site is changed, and a page without drawings isn't written", () => {
  const dist = mkdtempSync(join(tmpdir(), "page-drawings-"));
  try {
    mkdirSync(join(dist, "blog/one"), { recursive: true });
    writeFileSync(join(dist, "a.svg"), THEMED);
    writeFileSync(join(dist, "blog/one/index.html"), `<img src="/a.svg" alt="A">`);
    writeFileSync(join(dist, "feed.xml"), `<img src="/a.svg" alt="A">`);
    patchPages(dist);
    assert.match(readFileSync(join(dist, "blog/one/index.html"), "utf-8"), /^<span class="drawing" role="img" aria-label="A" data-pagefind-index-attrs="aria-label,data-words" data-words="Tea &amp; cake"><svg/);
    assert.equal(readFileSync(join(dist, "feed.xml"), "utf-8"), `<img src="/a.svg" alt="A">`);
  } finally {
    rmSync(dist, { recursive: true, force: true });
  }
});
