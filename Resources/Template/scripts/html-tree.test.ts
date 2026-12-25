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
  assert.equal(find(html, "b").parent?.tag, "body");
});

test("the first of a repeated attribute counts, and a bare one is empty", () => {
  const { attributes } = find(`<img SRC=/a.jpg src=/b.jpg data-no-webp>`, "img");
  assert.equal(attributes.get("src"), "/a.jpg");
  assert.equal(attributes.get("data-no-webp"), "");
});

test("a self-closed tag has no children inside SVG, and is an ordinary start tag outside", () => {
  const svg = `<svg><path d="M0 0"/><g></g></svg><img>`;
  assert.equal(find(svg, "g").parent?.tag, "svg");
  assert.equal(find(svg, "img").parent?.tag, "body");
  assert.equal(find(`<div/><img></div>`, "img").parent?.tag, "div");
});

/** The tags around the page's last `<img>`, innermost first. */
function around(html: string): string {
  const tags: string[] = [];
  for (let at = pageElements(html).findLast((element) => element.tag === "img")!.parent; at; at = at.parent) tags.push(at.tag);
  return tags.join(" ");
}

for (const [html, expected] of [
  ["<ul><li><img><li><img></ul>", "li ul body html"],
  ["<ul><li><p>x<ul><li>y</ul><img></ul>", "li ul body html"],
  ["<ul><li><ul><li>x</ul><img></li></ul>", "li ul body html"],
  ["<article><p>One<p><img></article>", "p article body html"],
  ["<p>One<div><img></div>", "div body html"],
  ["<p>One<button><div><img></div></button>", "div button p body html"],
  ["<dl><dt>x<dd><img></dl>", "dd dl body html"],
  ["<table><tr><td>x<td><img><tr></table>", "td tr tbody table body html"],
  ["<table><thead><tr><th>x<tbody><tr><td><img></table>", "td tr tbody table body html"],
  ["<html lang=en><head><title>x</title></head><main><img></main></html>", "main body html"],
  ["<html><head></head><body><img></body></html>", "body html"],
] as const) {
  test(`fills in the tags the page leaves out: ${html}`, () => assert.equal(around(html), expected));
}

test("an end tag for a paragraph that already closed is an empty paragraph", () => {
  assert.equal(find("<p>One<div></div></p><img>", "img").previous?.tag, "p");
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
