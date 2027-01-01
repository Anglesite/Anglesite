import test from "node:test";
import assert from "node:assert/strict";
import { decodeHTML } from "./html-text";

/** One byte for each character, which is right up to U+00FF. */
const bytes = (text: string) => Uint8Array.from(text, (character) => character.charCodeAt(0));
const utf8 = (text: string) => new TextEncoder().encode(text);

test("decodeHTML: the page's own name for its encoding counts", () => {
  for (const head of [
    '<meta charset="iso-8859-1">',
    "<META CHARSET=ISO-8859-1>",
    '<meta http-equiv="Content-Type" content="text/html; charset=iso-8859-1">',
    "<meta content='text/html; charset=iso-8859-1' http-equiv=content-type>",
    '<!-- <meta charset="utf-8"> --><meta charset="latin1"/>',
    '<meta name="description" content="about charset=utf-8"><meta charset="windows-1252">',
    '<meta charset="nonsense"><meta charset="windows-1252">',
    '<?xml version="1.0" encoding="iso-8859-1"?><html>',
  ]) {
    // 0xC3 0xA9 is "é" in UTF-8, so only the name makes this windows-1252.
    assert.ok(decodeHTML(bytes(`${head}\u00C3\u00A9`), "text/html").endsWith("Ã©"), head);
  }
});

test("decodeHTML: the header counts for more than the page, and the byte order mark for more than both", () => {
  const page = bytes('<meta charset="iso-8859-2">\u00B1');
  assert.ok(decodeHTML(page, null).endsWith("ą"));
  assert.ok(decodeHTML(page, 'text/html; Charset="windows-1252"').endsWith("±"));
  assert.ok(decodeHTML(page, "text/html; charset=nonsense").endsWith("ą"));
  assert.equal(decodeHTML(utf8("\uFEFFé"), "text/html; charset=windows-1252"), "é");
  assert.ok(decodeHTML(utf8("<meta charset=utf-16>é"), null).endsWith("é"));
});

test("decodeHTML: a page that names nothing is UTF-8 if it can be, and windows-1252 if not", () => {
  assert.equal(decodeHTML(utf8("<p>“é”"), null), "<p>“é”");
  assert.equal(decodeHTML(bytes("<p>\u0093caf\u00E9\u0094"), "text/html"), "<p>“café”");
  assert.equal(decodeHTML(new Uint8Array(), null), "");
  assert.ok(decodeHTML(bytes("\u00B1<!-- <meta charset=iso-8859-2>"), null).startsWith("±"));
});

test("decodeHTML: the name also counts after the first 1024 bytes, but only in the head", () => {
  const style = `<style>${"a{}".repeat(400)}</style>`;
  const meta = "<meta charset=iso-8859-2>";
  assert.ok(decodeHTML(bytes(`<head>${style}${meta}</head>\u00B1`), null).endsWith("ą"));
  assert.ok(decodeHTML(bytes(`<head>${style}</head><body>${meta}\u00B1`), null).endsWith("±"));
});
