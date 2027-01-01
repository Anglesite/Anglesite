import { test } from "node:test";
import assert from "node:assert/strict";
import { bracketReadings, rubyAsText } from "./ruby.ts";

test("bracketReadings puts brackets around each reading, once", () => {
  const html = "<p><ruby>東京<rt>とうきょう</rt></ruby>と<ruby>取<rt>と</rt>り<rt></rt></ruby></p>";
  const bracketed =
    "<p><ruby>東京<rp>(</rp><rt>とうきょう</rt><rp>)</rp></ruby>と<ruby>取<rp>(</rp><rt>と</rt><rp>)</rp>り<rt></rt></ruby></p>";
  assert.equal(bracketReadings(html), bracketed);
  assert.equal(bracketReadings(bracketed), bracketed);
  assert.equal(bracketReadings("<p>No ruby, <code>&lt;rt&gt;</code></p>"), "<p>No ruby, <code>&lt;rt&gt;</code></p>");
});

test("bracketReadings keeps the post's own brackets", () => {
  const html = `<ruby lang="ja">漢<rp>（</rp><rt>かん</rt><rp>）</rp></ruby>`;
  assert.equal(bracketReadings(html), html);
});

test("rubyAsText shows a reading after its text, and one for all the characters of a word", () => {
  assert.equal(rubyAsText("**<ruby>東京<rt>とうきょう</rt></ruby>** and <em>more</em>"), "**東京(とうきょう)** and <em>more</em>");
  assert.equal(rubyAsText("<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>は<ruby>漢<rt>kan</rt>字<rt>ji</rt></ruby>"), "東京(とうきょう)は漢字(kanji)");
  assert.equal(rubyAsText("<ruby>漢<rp>（</rp><rt>かん</rt><rp>）</rp>字<rp>（</rp><rt>じ</rt><rp>）</rp></ruby>"), "漢字（かんじ）");
  assert.equal(rubyAsText("<ruby>取<rt>と</rt>り<rt></rt>引<rt>ひ</rt>き<rt></rt></ruby>"), "取り引き(とりひき)");
  assert.equal(rubyAsText("<ruby>食<rt>た</rt>べる</ruby>"), "食べる(たべる)");
  assert.equal(rubyAsText("<ruby>東京</ruby>"), "東京");
});
