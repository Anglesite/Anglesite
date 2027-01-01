// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { resolveNesting, specificity, styleReport, withoutStates } from "../../src/host/style-report.js";

const CARD = "/site/src/components/Card.astro?astro&type=style&index=";

function page(body: string, ...sheets: [id: string, css: string][]): Element {
  document.head.innerHTML = "";
  for (const [id, css] of sheets) {
    const style = document.createElement("style");
    if (id) style.dataset.viteDevId = id;
    style.textContent = css;
    document.head.append(style);
  }
  document.body.innerHTML = body;
  return document.getElementById("it")!;
}

const report = (el: Element) => styleReport(el, () => null);
const selectorsFor = (el: Element) => {
  const { rules, elements } = report(el);
  return elements[0]!.matches.map((match) => rules[match.rule]!.selector);
};

afterEach(() => vi.unstubAllGlobals());

describe("styleReport", () => {
  it("gives the rules that match the element and its ancestors, in the order of the page", () => {
    const el = page(`<section class="box"><p id="it" class="lead">x</p></section>`,
      ["/site/src/styles/global.css", ".lead { color: red } .other { top: 0 } .box { font-size: 2rem }"],
      [`${CARD}0&lang.css`, "p[data-astro-cid-x], .lead { color: green; margin: 1px 2px !important }"]);
    const { rules, elements } = report(el);
    expect(rules.map(({ selector, file, index, of }) => [selector, file, index, of])).toEqual([
      [".lead", "/site/src/styles/global.css", 0, 3],
      [".box", "/site/src/styles/global.css", 2, 3],
      ["p[data-astro-cid-x], .lead", "/site/src/components/Card.astro", 0, 1],
    ]);
    expect(rules[2]!.declarations).toEqual([
      { property: "color", value: "green" },
      { property: "margin-top", value: "1px", important: true },
      { property: "margin-right", value: "2px", important: true },
      { property: "margin-bottom", value: "1px", important: true },
      { property: "margin-left", value: "2px", important: true },
    ]);
    expect(elements.map(({ tag, matches }) => [tag, matches.map((m) => m.rule)])).toEqual([
      ["p", [0, 2]], ["section", [1]], ["body", []], ["html", []],
    ]);
  });

  it("numbers the rules of a file over all its style elements, as the source lists them", () => {
    const el = page(`<p id="it" class="a"><i></i></p>`,
      [`${CARD}0&lang.css`, ".a { top: 0; &:hover { top: 1px } @media (min-width: 1px) { left: 0; & { right: 0 } } bottom: 0 }"],
      [`${CARD}1&lang.css`, ".a { left: 1px }"]);
    vi.stubGlobal("matchMedia", () => ({ matches: true }));
    const { rules } = report(el);
    expect(rules.map(({ selector, index, of, declarations }) => [selector, index, of, declarations.map((d) => d.property)])).toEqual([
      [".a", 0, 5, ["top"]],
      ["&:hover", 1, 5, ["top"]],
      ["&", 2, 5, ["left"]],
      ["&", 3, 5, ["right"]],
      // The browser puts it after the nested rules. In the source it is one rule with `top`.
      [".a", 0, 5, ["bottom"]],
      [".a", 4, 5, ["left"]],
    ]);
  });

  it("gives the conditions around a rule, and whether they are true now", () => {
    const el = page(`<p id="it" class="a">x</p>`,
      ["", "@media print { .a { top: 0 } } @supports (display: nonsense) { .a { top: 1px } } @container box (width > 1px) { .a { top: 2px } }"]);
    vi.stubGlobal("matchMedia", (query: string) => ({ matches: query !== "print" }));
    vi.stubGlobal("CSS", { supports: () => false });
    const { rules, elements } = report(el);
    expect(rules.map((rule) => rule.atRules)).toEqual([
      [{ name: "media", prelude: "print", applies: false }],
      [{ name: "supports", prelude: "(display: nonsense)", applies: false }],
      [{ name: "container", prelude: "box (width > 1px)", applies: null }],
    ]);
    expect(rules[0]!.file).toBeNull();
    // jsdom has no layout, so a container query is never true in it. See e2e/style-report.spec.ts.
    expect(elements[0]!.matches[2]).toHaveProperty("container", "false");
    expect(document.adoptedStyleSheets).toHaveLength(0);
  });

  it("numbers the layers from weak to strong, and a rule in no layer has none", () => {
    const el = page(`<p id="it" class="a">x</p>`,
      ["", "@layer base, block; @media print { @layer first { .a { top: 9px } } }"],
      ["", "@layer theme { .a { top: 0 } } @layer block { .a { top: 1px } @layer inner { .a { top: 2px } } } @layer base { .a { top: 3px } } @layer { .a { top: 4px } } .a { top: 5px }"]);
    vi.stubGlobal("matchMedia", () => ({ matches: false }));
    const layers = report(el).rules.map(({ layerName, layer }) => [layerName, layer]);
    expect(layers).toEqual([
      ["first", null], ["theme", 3], ["block", 2], ["block.inner", 1], ["base", 0], ["", 4], [null, null],
    ]);
  });

  it("gives the rules for a state or a part of the element, and says which", () => {
    const el = page(`<p id="it" class="a">x</p>`, ["", `
      .a:hover, .a { top: 0 }
      .a:not(:hover) { top: 1px }
      .a::before, ::after { top: 2px }
      body:focus-within > :hover { top: 3px }`]);
    const { elements } = report(el);
    expect(elements[0]!.matches).toEqual([
      { rule: 0, specificity: [0, 2, 0], states: ["hover"] },
      { rule: 0, specificity: [0, 1, 0] },
      { rule: 1, specificity: [0, 2, 0] },
      { rule: 2, specificity: [0, 1, 1], pseudoElement: "::before" },
      { rule: 2, specificity: [0, 0, 1], pseudoElement: "::after" },
      { rule: 3, specificity: [0, 2, 1], states: ["focus-within", "hover"] },
    ]);
  });

  it("gives a shorthand with a variable as it is written, and the style attribute", () => {
    const el = page(`<p id="it" class="a" style="color: red; padding: var(--b)">x</p>`, ["", ".a { margin: var(--space); top: 0; --c: ';' }"]);
    const { rules, elements } = report(el);
    expect(rules[0]!.declarations).toEqual(expect.arrayContaining([
      { property: "top", value: "0px" }, { property: "margin", value: "var(--space)" }]));
    expect(rules[0]!.declarations).toHaveLength(3);
    expect(elements[0]!.inline).toEqual([{ property: "color", value: "red" }, { property: "padding", value: "var(--b)" }]);
  });

  it("leaves out the editor's own sheets, and gives where each element is in the source", () => {
    const el = page(`<p id="it" class="a">x</p>`, ["", ".a { top: 0 }"], ["", ".a { top: 1px }"], ["", ".a { top: 2px }"]);
    document.head.children[1]!.id = "__anglesite-wysiwyg-hover-style";
    document.head.children[2]!.toggleAttribute("data-anglesite-toast");
    const { rules, elements } = styleReport(
      el, (at) => (at === el ? { file: "/src/A.astro", line: 3, column: 9 } : null));
    expect(rules).toHaveLength(1);
    expect(elements[0]).toMatchObject({ tag: "p", id: "it", classes: ["a"], file: "/src/A.astro", line: 3, column: 9 });
    expect(elements[1]).toMatchObject({ tag: "body", file: null, line: null });
  });

  it("finds a nested rule through the rules around it", () => {
    const el = page(`<section class="card"><p id="it" class="a">x</p></section>`, ["", ".card { .a { top: 0 } > p { top: 1px } .b & { top: 2px } p& { top: 3px } }"]);
    expect(selectorsFor(el)).toHaveLength(2);
  });
});

describe("selectors", () => {
  it.each([
    ["*", 0, 0, 0], ["p", 0, 0, 1], ["#a .b > p:first-child::before", 1, 2, 2], ["a[href='#x.y']:before", 0, 1, 2],
    [":is(#a, .b) p", 1, 0, 1], [":where(#a) .b", 0, 1, 0], [".a:not(.b, p i)", 0, 2, 0], [":nth-child(2n + 1 of .a, #b)", 1, 1, 0],
    [".sm\\:top p + i", 0, 1, 2], [":root:root:root body .a", 0, 4, 1],
  ] as [string, number, number, number][])("%s has the specificity %i %i %i", (selector, a, b, c) => {
    expect(specificity(selector)).toEqual([a, b, c]);
  });

  it("puts the rules around a nested rule in place of &", () => {
    expect(resolveNesting([".a, .b", "& .c", "&:hover, > i"])).toEqual([
      ":is(:is(.a, .b) .c):hover", ":is(:is(.a, .b) .c) > i"]);
    expect(resolveNesting(["a[href='&']"])).toEqual(["a[href='&']"]);
  });

  it("takes the states out, but not in :not()", () => {
    expect(withoutStates(".a:hover > :focus-visible")).toEqual({ rest: ".a > *", states: ["hover", "focus-visible"] });
    expect(withoutStates(":is(:hover, .b):not(:focus)")).toEqual({ rest: ":is(*, .b):not(:focus)", states: ["hover"] });
    expect(withoutStates("[title=':hover'] .hover\\:x")).toEqual({ rest: "[title=':hover'] .hover\\:x", states: [] });
  });
});
