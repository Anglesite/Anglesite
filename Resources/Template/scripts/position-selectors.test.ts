import test from "node:test";
import assert from "node:assert/strict";
import { pageElements } from "./html-tree.ts";
import { positionSelectors, styledByPosition } from "./position-selectors.ts";

/** Whether `css` reaches the page's `<img>` by its position. */
function reaches(css: string, html: string): boolean {
  const img = pageElements(html).find((element) => element.tag === "img")!;
  return styledByPosition(img, positionSelectors(css));
}

const FIGURE = `<main><figure class="hero"><img class="u-photo" src="/a.jpg"><figcaption>x</figcaption></figure></main>`;
const LIST = `<ul class="g"><li>One<li><img src="/a.jpg"></ul>`;
const SECOND = `<div class="body"><p>One</p><img src="/a.jpg"><p>Two</p></div>`;

for (const [css, html] of [
  ["figure > img { width: 100% }", FIGURE],
  [".hero>.u-photo{width:100%}", FIGURE],
  ["main > figure > *", FIGURE],
  ["img + figcaption", FIGURE],
  ["figure > * ~ figcaption", FIGURE],
  ["img:first-child", FIGURE],
  ["img:not(:last-child)", FIGURE],
  [".hero :nth-child(1)", FIGURE],
  [":is(figure, aside) > img", FIGURE],
  [":where(.hero > img)", FIGURE],
  ["figure:has(> img)", FIGURE],
  [".body > * + *", SECOND],
  ["p + img", SECOND],
  ["p ~ *", SECOND],
  ["ul.g > li > img", LIST],
  ["body > figure > img", `<figure><img src="/a.jpg"></figure>`],
  // Naming the wrapper: nothing to match in the preview, but it is there on the published page.
  ["picture img", FIGURE],
  [".hero picture", FIGURE],
  ["picture + figcaption", FIGURE],
  [":is(picture, video) img", FIGURE],
  ["figure:has(picture)", FIGURE],
  ["figure:has(source)", FIGURE],
  ["img:not(picture img)", FIGURE],
  ["picture { color: red }", FIGURE],
  ["picture { display: block !important }", FIGURE],
  // Wrapped in at-rules, nested, after a comment, in a list.
  ["@media (width > 40rem) { @supports (display: grid) { figure > img { width: 1px } } }", FIGURE],
  [".hero { color: red; > img { width: 1px } }", FIGURE],
  [".hero { & > img { width: 1px } }", FIGURE],
  ["/* } */ a, figure > img:hover { width: 1px }", FIGURE],
] as const) {
  test(`reaches the image: ${css}`, () => {
    assert.equal(reaches(css.includes("{") ? css : `${css} { color: red }`, html), true);
  });
}

for (const [css, html] of [
  ["img { max-width: 100% }", FIGURE],
  ["figure img", FIGURE],
  [".hero .u-photo", FIGURE],
  ["figure > figcaption", FIGURE],
  ["main > img", FIGURE],
  ["main > p > img", FIGURE],
  ["aside > *", FIGURE],
  [".other > img", FIGURE],
  ["#hero > img", FIGURE],
  ["figure[data-astro-cid-abc] > img", FIGURE],
  ["figcaption:first-child", FIGURE],
  ["figure > p + img", FIGURE],
  ["figure:has(img)", FIGURE],
  ["img:not(.wide)", FIGURE],
  // A reset sets only the wrapper's own box, and it has none.
  ["img, picture, video, svg { display: block; max-width: 100% }", FIGURE],
  [".other picture img", FIGURE],
  ["aside picture { color: red }", FIGURE],
  ["video source", FIGURE],
  ["figure:has(> figcaption)", FIGURE],
  ["figure > img::before-x, a", `<p><img></p>`],
  ["p + p", SECOND],
  [`a[title="figure > img"]`, FIGURE],
  [`p::before { content: "} figure > img {" }`, FIGURE],
  ["@keyframes x { from { width: 1px } 50% { width: 2px } }", FIGURE],
] as const) {
  test(`leaves the image alone: ${css}`, () => {
    assert.equal(reaches(css.includes("{") ? css : `${css} { color: red }`, html), false);
  });
}

test("only the selectors that wrapping an image can change on position are kept", () => {
  assert.equal(positionSelectors("img{} .a .b{} .a>.b{} li:last-child{}").length, 2);
});
