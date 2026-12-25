import { describe, expect, test } from "vitest";
import { extractMf2Url, imageMediaTypeForUrl, mf2ContentHTML } from "./render-utils.ts";

describe("imageMediaTypeForUrl (#1770)", () => {
  test.each([
    ["https://media.example/a.jpg", "image/jpeg"],
    ["https://media.example/a.jpeg", "image/jpeg"],
    ["https://media.example/a.png", "image/png"],
    ["https://media.example/a.gif", "image/gif"],
    ["https://media.example/a.webp", "image/webp"],
    ["https://media.example/a.avif", "image/avif"],
    ["https://media.example/a.heic", "image/heic"],
  ])("maps %s to %s", (url, mediaType) => {
    expect(imageMediaTypeForUrl(url)).toBe(mediaType);
  });

  test("matches the extension case-insensitively", () => {
    expect(imageMediaTypeForUrl("https://media.example/IMG_0001.JPG")).toBe("image/jpeg");
  });

  test("reads the extension from the path, ignoring query and fragment", () => {
    expect(imageMediaTypeForUrl("https://media.example/a.png?w=1200&fmt=.gif#frag.jpg")).toBe("image/png");
  });

  test("returns undefined for an unknown extension rather than guessing", () => {
    expect(imageMediaTypeForUrl("https://media.example/a.bmp")).toBeUndefined();
    expect(imageMediaTypeForUrl("https://media.example/a.tiff")).toBeUndefined();
  });

  test("returns undefined when the path has no extension", () => {
    expect(imageMediaTypeForUrl("https://media.example/opaque-id")).toBeUndefined();
    expect(imageMediaTypeForUrl("https://media.example/dir.with.dots/")).toBeUndefined();
  });

  test("tolerates a relative or otherwise unparsable URL by falling back to the raw string", () => {
    expect(imageMediaTypeForUrl("/media/a.webp")).toBe("image/webp");
    expect(imageMediaTypeForUrl("/media/a.webp?x=1")).toBe("image/webp");
    expect(imageMediaTypeForUrl("")).toBeUndefined();
  });
});

describe("mf2ContentHTML (#1241)", () => {
  test.each([
    ["one line", "<p>one line</p>"],
    ["a\r\nb\n \n\nc", "<p>a<br>b</p><p>c</p>"],
    ["<b>5 < 6</b> & \"so\"", "<p>&lt;b&gt;5 &lt; 6&lt;/b&gt; &amp; &quot;so&quot;</p>"],
    ["(https://a.example/x_(y).)", '<p>(<a href="https://a.example/x_(y)">https://a.example/x_(y)</a>.)</p>'],
    ["(see https://a.example/x)", '<p>(see <a href="https://a.example/x">https://a.example/x</a>)</p>'],
    ["https://a.example/Swift_(bird) now", '<p><a href="https://a.example/Swift_(bird)">https://a.example/Swift_(bird)</a> now</p>'],
    ["https://a.example/x(, https://...", '<p><a href="https://a.example/x">https://a.example/x</a>(, https://...</p>'],
    ["javascript:alert(1) https://", "<p>javascript:alert(1) https://</p>"],
    ["  \n ", ""],
  ])("text %j", (text, html) => {
    expect(mf2ContentHTML(text)).toBe(html);
    expect(mf2ContentHTML({ value: text })).toBe(html);
  });

  test("the author's own HTML passes through", () => {
    expect(mf2ContentHTML({ html: "<p>Hi <em>you</em></p>", value: "Hi you" })).toBe("<p>Hi <em>you</em></p>");
    expect(mf2ContentHTML({ html: " ", value: "Hi" })).toBe("<p>Hi</p>");
  });

  test("anything else is empty", () => {
    for (const raw of [undefined, null, 5, {}, { html: 5 }]) expect(mf2ContentHTML(raw)).toBe("");
  });
});

describe("extractMf2Url (#1241)", () => {
  test.each([
    ["https://a.example/1", "https://a.example/1"],
    [{ value: "https://a.example/2" }, "https://a.example/2"],
    [{ type: ["h-cite"], properties: { url: ["https://a.example/3"] } }, "https://a.example/3"],
    ["javascript:alert(1)", undefined],
    ["not a URL", undefined],
    [{ properties: { url: [] } }, undefined],
    [undefined, undefined],
  ])("%j", (raw, url) => {
    expect(extractMf2Url(raw)).toBe(url);
  });
});
