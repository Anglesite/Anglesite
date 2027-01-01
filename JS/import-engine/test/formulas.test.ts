import { describe, expect, it } from "vitest";
import { JSDOM } from "jsdom";
import { extractPage } from "../src/extract.ts";

const WIKIPEDIA =
  '<span class="mwe-math-element"><span class="mwe-math-mathml-a11y" style="display: none;"><math><semantics><msub><mi>x</mi><mn>1</mn></msub>' +
  '<annotation encoding="application/x-tex">{\\displaystyle x_{1}}</annotation></semantics></math></span><img src="https://e.example/x.svg" alt="x"></span>';
/** As it must be in a Markdown file: `_` and `{` are marks there, or in an Astro page. */
const IN_MARKDOWN =
  '<math><semantics><mrow><msub><mi>x</mi><mn>1</mn></msub></mrow><annotation encoding="application/x-tex">x&#95;&#123;1&#125;</annotation></semantics></math>';
const KATEX =
  '<span class="katex-display"><span class="katex"><span class="katex-mathml"><math display="block"><semantics><mrow><mi>a</mi><mo>*</mo></mrow>' +
  '<annotation encoding="application/x-tex">a*</annotation></semantics></math></span><span class="katex-html" aria-hidden="true">a∗</span></span></span>';

function extract(body: string, attributes = "") {
  const dom = new JSDOM(`<!doctype html><html><head><title>Proof</title></head><body${attributes}>${body}</body></html>`);
  return extractPage(dom.window.document, "https://e.example/proof");
}

describe("the formulas of an old website", () => {
  it("stay whole in the text of an export file", () => {
    const { markdown, images } = extract(`<p>So *${WIKIPEDIA}* is.</p>\n${KATEX}\n<p>End</p>`, " data-anglesite-fragment");
    expect(markdown).toBe(
      `So \\*${IN_MARKDOWN}\\* is.\n\n<math display="block"><semantics><mrow><mi>a</mi><mo>&#42;</mo></mrow><annotation encoding="application/x-tex">a&#42;</annotation></semantics></math>\n\nEnd`);
    expect(images).toEqual([]);
  });

  it("stay whole in a page, and are LaTeX in its summary", () => {
    const text = "<p>A paragraph about kilns, clay, glazes, and the people who come to the studio every week.</p>".repeat(6);
    const { markdown, excerpt } = extract(`<article><h1>Proof</h1><p>So ${WIKIPEDIA} is small, and that is all that this paragraph is about.</p>${text}</article>`);
    expect(markdown).toContain(`So ${IN_MARKDOWN} is small`);
    expect(excerpt).toContain("So $x_{1}$ is small");
  });
});
