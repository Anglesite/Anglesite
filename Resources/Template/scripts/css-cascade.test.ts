// Run: npx tsx --test scripts/css-cascade.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { Cascade, parsePage, Stylesheet, walk, type CascadeNode, type Viewport } from "./css-cascade.ts";

const PHONE: Viewport = { width: 390, height: 844, touch: true };
const DESKTOP: Viewport = { width: 1280, height: 800, touch: false };
const BODY = '<div class="f x"><p>a</p><input id="t" class="i" type="text"></div>';

/** A length of the element with the id `t`. */
function length(css: string, property = "min-height", { body = BODY, view = PHONE } = {}): number | undefined {
  const page = parsePage(`<!doctype html><html lang="en"><head><title>t</title></head><body>${body}</body></html>`);
  assert.ok(page);
  const node = [...walk(page)].find((each: CascadeNode) => each.attributes.get("id") === "t");
  assert.ok(node);
  return new Cascade(new Stylesheet(css), view).length(node, property);
}

test("matches the selectors that the template and its themes use", () => {
  for (const selector of [
    ".i", "#t", "input", "*", "[type=text]", '[type="text"]', ".f > .i", ".f .i", "p + .i", "p ~ .i", ":where(.f > :is(input, select))",
    ":where(.q .z, .f > .i)", ":is(.f) .i", ".i:not([type=checkbox], [type=hidden])", ".f:has(.i) .i", ".f:has(> .i) > *:last-child",
    ".f > :nth-child(2)", ".f > :nth-child(even)", ".f > :nth-child(n + 2)", "input:only-of-type", ":root .i", "html body .i", ".i:not(:hover)", ".f:has(p + .i) .i",
  ]) assert.equal(length(`${selector} { min-height: 3px }`), 3, selector);
  for (const selector of [
    ".q", ".f + .i", ".i:hover", ".i:focus-visible", ".f:focus-within .i", ".i::before", ".i:before", ".i:first-child", ".f > :nth-child(odd)", ".f:has(> .q) .i", "a:popover-open .i", ".x:not(.f) .i",
  ]) assert.equal(length(`${selector} { min-height: 3px }`), undefined, selector);
});

test("reads nested rules, at-rules and layers", () => {
  assert.equal(length(".f { color: red; .i { min-height: 3px } }"), 3);
  assert.equal(length(".f { & > .i { min-height: 3px } }"), 3);
  assert.equal(length(".f { > .i { min-height: 3px } }"), 3);
  assert.equal(length(".i { @media (max-width: 500px) { min-height: 3px } }"), 3);
  assert.equal(length(".i { .f & { min-height: 3px } min-height: 1px }"), 3);
  assert.equal(length("@layer a { .f .i { min-height: 3px } } .i { min-height: 5px }"), 5);
  assert.equal(length("@layer b, a; @layer a { .i { min-height: 3px } } @layer b { .f .i { min-height: 5px } }"), 3);
  assert.equal(length("@supports (display: grid) { .i { min-height: 3px } }"), 3);
  assert.equal(length("@supports not (display: grid) { .i { min-height: 3px } }"), undefined);
  assert.equal(length("@keyframes x { from { min-height: 1px } } .i { min-height: 3px }"), 3);
  assert.equal(length('@import "x.css"; @charset "x"; .i { content: "}{;"; min-height: 3px }'), 3);
});

test("takes the strongest declaration", () => {
  assert.equal(length(".i { min-height: 5px } :where(.f) :where(.i) { min-height: 3px }"), 5);
  assert.equal(length(".i { min-height: 5px !important } #t { min-height: 3px }"), 5);
  assert.equal(length(".i { min-height: 5px } .i { min-height: 3px }"), 3);
  assert.equal(length(".i { min-height: 5px } input { min-height: 3px }"), 5);
  assert.equal(length(".i { min-height: 5px }", "min-height", { body: '<a id="t" class="i" style="min-height: 7px">x</a>' }), 7);
  const styled = (style: string) => ({ body: `<a id="t" class="i" style="min-height: ${style}">x</a>` });
  assert.equal(length(".i { min-height: 5px !important }", "min-height", styled("7px")), 5);
  assert.equal(length(".i { min-height: 5px !important }", "min-height", styled("7px !important")), 7);
});

test("knows the window", () => {
  const wide = { view: DESKTOP };
  for (const query of ["(min-width: 48rem)", "(width >= 48rem)", "(48rem <= width < 100rem)", "screen and (min-width: 48rem)", "not print", "print, (hover: hover)"]) {
    assert.equal(length(`@media ${query} { .i { min-height: 3px } }`, "min-height", wide), 3, query);
  }
  for (const query of ["(max-width: 47.99rem)", "(width < 48rem)", "print", "(pointer: coarse)", "(prefers-reduced-motion: reduce)", "(prefers-color-scheme: dark)", "(forced-colors: active)"]) {
    assert.equal(length(`@media ${query} { .i { min-height: 3px } }`, "min-height", wide), undefined, query);
  }
});

test("calculates lengths, and says when it can't", () => {
  for (const [value, pixels] of [
    ["2rem", 32], ["0", 0], ["calc(0.25rem * 11)", 44], ["calc(1rem + 2 * (3px - 1px))", 20], ["max(2rem, 10px)", 32],
    ["clamp(1rem, 50vw, 5rem)", 80], ["100dvh", 844], ["var(--s)", 8], ["calc(var(--s) * 3)", 24], ["var(--none, 9px)", 9], ["var(--none, var(--s))", 8], ["-4px", -4],
  ] as const) assert.equal(length(`:root { --s: 0.5rem } .i { min-height: ${value} }`), pixels, value);
  for (const value of ["50%", "auto", "max-content", "min(100%, 20px)", "var(--none)", "calc(1px +", "2q"]) {
    assert.equal(length(`.i { min-height: ${value} }`), undefined, value);
  }
});

test("writes shorthands and logical properties as physical ones", () => {
  assert.equal(length(".i { min-block-size: 24px }"), 24);
  assert.equal(length(".i { padding: 1px 2px 3px }", "padding-left"), 2);
  assert.equal(length(".i { padding: 1px 2px 3px }", "padding-bottom"), 3);
  assert.equal(length(".i { padding-block: 4px 5px }", "padding-bottom"), 5);
  assert.equal(length(".i { border: 2px solid red; border-top: none }", "border-top-width"), 0);
  assert.equal(length(".i { border: 2px solid red }", "border-bottom-width"), 2);
  assert.equal(length(".i { inset-block-start: 1rem }", "top"), 16);
  assert.equal(length(".i { inset: 0 auto auto 1px }", "left"), 1);
  assert.equal(length(".i { gap: 2px 3px }", "column-gap"), 3);
});

test("inherits the font as a browser does", () => {
  const style = (css: string, body = BODY) => {
    const page = parsePage(`<html><body>${body}</body></html>`)!;
    const node = [...walk(page)].find((each) => each.attributes.get("id") === "t")!;
    const { fontSize, lineHeight } = new Cascade(new Stylesheet(css), PHONE).style(node);
    return [Math.round(fontSize * 10) / 10, Math.round(lineHeight * 10) / 10];
  };
  const link = '<div class="f"><a id="t">x</a></div>';
  assert.deepEqual(style("body { line-height: 1.6 } .f { font-size: 0.8rem }", link), [12.8, 20.5]);
  assert.deepEqual(style("body { line-height: 24px } .f { font-size: 0.8rem }", link), [12.8, 24]);
  assert.deepEqual(style(".f { font: 600 0.5em/2 x }", link), [8, 16]);
  // A button has the browser's own font until the page gives it another.
  const button = '<button id="t">x</button>';
  assert.deepEqual(style("body { line-height: 2 }", button), [13.3, 16]);
  assert.deepEqual(style("body { line-height: 2 } button { font: inherit }", button), [16, 32]);
  assert.deepEqual(style("html { font-size: 20px } a { font-size: 0.5rem }", link), [10, 12]);
});

test("a page that can't be read is no page", () => {
  assert.equal(parsePage("<p>no html element</p>"), null);
});
