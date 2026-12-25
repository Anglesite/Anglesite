import test from "node:test";
import assert from "node:assert/strict";
import { closestTag, pageElements } from "./html-tree.ts";

const find = (html: string, tag: string) => pageElements(html).find((element) => element.tag === tag)!;

test("an element knows its parent, the element before it, and its place in the page", () => {
  const html = `<main><h1>Hi</h1> text <img src="/a.jpg"><p>x</p></main>`;
  const img = find(html, "img");
  assert.equal(img.parent?.tag, "main");
  assert.equal(img.previous?.tag, "h1");
  assert.equal(html.slice(img.start, img.end), `<img src="/a.jpg">`);
  assert.equal(find(html, "p").previous?.tag, "img");
  assert.equal(find(html, "h1").previous, null);
});

test("a `>` inside a quoted attribute doesn't end the tag", () => {
  const html = `<img alt="a > b" src='/a.jpg'><p title="<img src=/no.jpg>">x</p>`;
  const elements = pageElements(html);
  assert.deepEqual(elements.map((element) => element.tag), ["img", "p"]);
  assert.equal(elements[0].attributes.get("src"), "/a.jpg");
  assert.equal(elements[0].attributes.get("alt"), "a > b");
});

test("comments, scripts, styles and text areas hold no elements", () => {
  const html = `<!-- <img> --><script>"<img>"</script><style>a::before{content:"<img>"}</style><textarea><img></textarea><b></b>`;
  assert.deepEqual(pageElements(html).map((element) => element.tag), ["script", "style", "textarea", "b"]);
  assert.equal(find(html, "b").parent, null);
});

test("the first of a repeated attribute counts, and a bare one is empty", () => {
  const { attributes } = find(`<img SRC=/a.jpg src=/b.jpg data-no-webp>`, "img");
  assert.equal(attributes.get("src"), "/a.jpg");
  assert.equal(attributes.get("data-no-webp"), "");
});

test("a self-closed tag has no children inside SVG, and is an ordinary start tag outside", () => {
  const svg = `<svg><path d="M0 0"/><g></g></svg><img>`;
  assert.equal(find(svg, "g").parent?.tag, "svg");
  assert.equal(find(svg, "img").parent, null);
  assert.equal(find(`<div/><img></div>`, "img").parent?.tag, "div");
});

test("closestTag looks at the element and everything around it", () => {
  const img = find(`<picture><img></picture>`, "img");
  assert.equal(closestTag(img, "picture"), true);
  assert.equal(closestTag(img, "img"), true);
  assert.equal(closestTag(img, "svg"), false);
});

test("a page cut off inside a script still gives what came before", () => {
  assert.deepEqual(pageElements(`<p></p><script>x`).map((element) => element.tag), ["p", "script"]);
});
