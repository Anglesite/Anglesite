// @vitest-environment jsdom
import { beforeEach, describe, expect, it } from "vitest";
import { foreignFormulas, markupOf } from "../src/foreign-formula.js";
import { formulaSource } from "../src/formula.js";
import { cleanHtml } from "../src/paste-cleaner.js";

const MATH = 'xmlns="http://www.w3.org/1998/Math/MathML"';
const SQUARE = '<math><semantics><mrow><msup><mi>x</mi><mn>2</mn></msup></mrow><annotation encoding="application/x-tex">x^2</annotation></semantics></math>';
const BLOCK = SQUARE.replace("<math>", '<math display="block">');

/** What each of them writes, without the parts that only repeat. */
const KATEX =
  `<span class="katex"><span class="katex-mathml"><math ${MATH}><semantics><mrow><msup><mi>x</mi><mn>2</mn></msup></mrow><annotation encoding="application/x-tex">x^2</annotation></semantics></math></span>` +
  '<span class="katex-html" aria-hidden="true"><span class="base"><span class="mord"><span class="mord mathnormal">x</span><span class="msupsub"><span class="mord mtight">2</span></span></span></span></span></span>';
const MATHJAX = (attributes: string, math: string): string =>
  `<mjx-container class="MathJax CtxtMenu_Attached_0" jax="CHTML" ${attributes}><mjx-math class="MJX-TEX" aria-hidden="true"><mjx-mi><mjx-c class="mjx-c1D465"></mjx-c></mjx-mi></mjx-math>` +
  `<mjx-assistive-mml unselectable="on">${math}</mjx-assistive-mml></mjx-container>`;
const WIKIPEDIA =
  `<span class="mwe-math-element"><span class="mwe-math-mathml-inline mwe-math-mathml-a11y" style="display: none;"><math ${MATH} alttext="{\\displaystyle x^{2}}"><semantics><mrow class="MJX-TeXAtom-ORD">` +
  '<mstyle displaystyle="true" scriptlevel="0"><msup><mi>x</mi><mrow class="MJX-TeXAtom-ORD"><mn>2</mn></mrow></msup></mstyle></mrow><annotation encoding="application/x-tex">{\\displaystyle x^{2}}</annotation></semantics></math></span>' +
  '<img src="https://wikimedia.example/x.svg" class="mwe-math-fallback-image-inline" alt="{\\displaystyle x^{2}}"></span>';

function sources(html: string): string[] {
  const { body } = document.implementation.createHTMLDocument("");
  body.innerHTML = html;
  return foreignFormulas(body, document).map(({ math }) => markupOf(math));
}

describe("formulas of other websites", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
  });

  it.each([
    ["KaTeX", KATEX, SQUARE],
    ["KaTeX on its own line", `<span class="katex-display">${KATEX}</span>`, BLOCK],
    ["MathJax 3", MATHJAX('display="true"', `<math ${MATH} display="block"><msup data-mjx-texclass="ORD"><mi>x</mi><mn>2</mn></msup></math>`),
      '<math display="block"><mrow><msup><mi>x</mi><mn>2</mn></msup></mrow></math>'],
    ["MathJax 2",
      `<span class="MathJax_Preview"></span><div class="MathJax_Display"><span class="MathJax" data-mathml="&lt;math&gt;…"><nobr aria-hidden="true"><span class="math">x2</span></nobr><span class="MJX_Assistive_MathML" role="presentation"><math><msup><mi>x</mi><mn>2</mn></msup></math></span></span></div><script type="math/tex; mode=display">x^2 % power</script>`,
      BLOCK],
    ["Wikipedia", WIKIPEDIA,
      '<math><semantics><mrow><mstyle displaystyle="true" scriptlevel="0"><msup><mi>x</mi><mrow><mn>2</mn></mrow></msup></mstyle></mrow><annotation encoding="application/x-tex">x^&#123;2&#125;</annotation></semantics></math>'],
    ["WordPress", '<div class="wp-block-math"><math display="block"><semantics><msup><mi>x</mi><mn>2</mn></msup><annotation encoding="application/x-tex">x^2</annotation></semantics></math></div>',
      '<math display="block"><semantics><mrow><msup><mi>x</mi><mn>2</mn></msup></mrow><annotation encoding="application/x-tex">x^2</annotation></semantics></math>'],
    ["a copy from Safari", `<math style="font: 12px Math; color: red" class="a"><mi style="color: red" id="b">x</mi>\n <mo mathvariant="bold" stretchy="false">(</mo></math>`,
      '<math><mrow><mi>x</mi><mo mathvariant="bold">(</mo></mrow></math>'],
    ["MathType", "<math><semantics><mi>x</mi><annotation encoding='MathType-MTEF'><!-- MathType@MTEF@5@5@+= --></annotation></semantics><!-- x --></math>", "<math><mrow><mi>x</mi></mrow></math>"],
  ])("reads the one of %s once", (_, html, expected) => {
    expect(sources(`<p>So ${html} is.</p>`)).toEqual([expected]);
  });

  it("takes nothing that loads or runs, and leaves an example in code", () => {
    expect(sources('<math href="javascript:a()" onclick="a()"><mtext><a href="https://e.example">so</a><img src="x" onerror="a()"><script>a()</script> x &lt;b></mtext><mi style="background:url(x)">{</mi></math>'))
      .toEqual(["<math><mrow><mtext>so x &lt;b&gt;</mtext><mi>&#123;</mi></mrow></math>"]);
    expect(sources("<pre><math><mi>x</mi></math></pre><code><math><mi>x</mi></math></code>")).toEqual([]);
    expect(sources(`<span class="katex">x</span><math>x</math><span class="MathJax">${SQUARE}${SQUARE}</span>`)).toEqual([SQUARE, SQUARE]);
  });

  it("is one formula in a paste, and not its letters twice or a picture", () => {
    for (const html of [KATEX, WIKIPEDIA]) {
      const { blocks, lost } = cleanHtml(`<p>So <b>${html}</b> is.</p>`, document);
      expect([...lost]).toEqual([]);
      const math = blocks[0]!.querySelectorAll("strong > math");
      expect(math).toHaveLength(1);
      expect(formulaSource(math[0]!)).toBe(sources(html)[0]);
      math[0]!.remove();
      expect(blocks[0]!.textContent).toBe("So  is.");
    }
  });
});
