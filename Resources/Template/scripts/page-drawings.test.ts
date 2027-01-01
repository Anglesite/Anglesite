import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { drawingForPage } from "../src/lib/drawing";
import { patchPages, withDrawings } from "./page-drawings";

const THEMED = `<svg viewBox="0 0 8 4"><path class="f-accent" fill="#f59e0b"/></svg>`;
const themed = drawingForPage(THEMED);
const markup = "svg" in themed ? themed.svg : "";
const read = (src: string) => (src === "/a.svg" ? themed : drawingForPage(src === "/plain.svg" ? "<svg><path/></svg>" : ""));

test("a drawing with theme colors takes the place of its picture, with the same name", () => {
  assert.equal(
    withDrawings(`<p>See <img src="/a.svg" alt="Tea &#x26; &quot;cake&quot;" title='A "stand"' loading="lazy"/> here</p>`, read),
    `<p>See <span class="drawing" role="img" aria-label="Tea &#x26; &quot;cake&quot;" title="A &quot;stand&quot;">${markup}</span> here</p>`,
  );
  assert.equal(withDrawings(`<img alt="" src="/a.svg">`, read), `<span class="drawing" aria-hidden="true">${markup}</span>`);
  // Without an `alt` it has no name, so the accessibility checks still flag it.
  assert.equal(withDrawings(`<img src="/a.svg">`, read), `<span class="drawing" role="img">${markup}</span>`);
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

test("each page of a built site is changed, and a page without drawings isn't written", () => {
  const dist = mkdtempSync(join(tmpdir(), "page-drawings-"));
  try {
    mkdirSync(join(dist, "blog/one"), { recursive: true });
    writeFileSync(join(dist, "a.svg"), THEMED);
    writeFileSync(join(dist, "blog/one/index.html"), `<img src="/a.svg" alt="A">`);
    writeFileSync(join(dist, "feed.xml"), `<img src="/a.svg" alt="A">`);
    patchPages(dist);
    assert.match(readFileSync(join(dist, "blog/one/index.html"), "utf-8"), /^<span class="drawing" role="img" aria-label="A"><svg/);
    assert.equal(readFileSync(join(dist, "feed.xml"), "utf-8"), `<img src="/a.svg" alt="A">`);
  } finally {
    rmSync(dist, { recursive: true, force: true });
  }
});
