import { describe, expect, it } from "vitest";
import { JSDOM } from "jsdom";
import { extractPage } from "../src/extract.ts";

/** The Markdown of an entry's text, as `OffscreenHTMLConverter` asks for it. */
function convert(html: string) {
  const dom = new JSDOM(`<!doctype html><html><body data-anglesite-fragment>${html}</body></html>`);
  return extractPage(dom.window.document, "about:blank");
}

describe("the text of an entry in an export file", () => {
  it("keeps a short part that isn't the main one", () => {
    const long = "<p>A paragraph about clay, glazes, kilns, and the people who come to the studio every week.</p>".repeat(8);
    const { markdown } = convert(
      `<section>${long}</section><section class="footer-cta"><p>Call us today.</p></section><div class="sidebar"><p>Short note.</p></div>`);
    expect(markdown).toContain("Call us today.");
    expect(markdown).toContain("Short note.");
  });

  it("keeps the line breaks of the classic editor before and after a link or bold text", () => {
    const { markdown } = convert("line one\n<strong>two</strong>\nthree <em>four</em> five\n\n<a href=\"https://e.example/\">six</a>\n \nseven\n");
    expect(markdown).toBe("line one  \n**two**  \nthree _four_ five\n\n[six](https://e.example/)\n\nseven");
  });

  it("takes the address that a script loads later, and not the one that holds its place", () => {
    const { markdown, images } = convert(
      '<p><img src="data:image/gif;base64,R0lGOD" data-src="https://e.example/b.jpg" alt="B"></p>' +
      '<iframe src="about:blank" data-src="https://www.youtube.com/embed/abc" title="Kiln"></iframe>');
    expect(images).toEqual(["https://e.example/b.jpg"]);
    expect(markdown).toBe("![B](https://e.example/b.jpg)\n\n[Kiln](https://www.youtube.com/watch?v=abc)");
  });

  it("keeps the title and the text of each closed section", () => {
    const item = (n: number, question: string, answer: string) =>
      `<li class="accordion-item"><h4 role="heading" aria-level="3"><button aria-expanded="false" aria-controls="dropdown-${n}"><span>${question}</span><div aria-hidden="true"></div></button></h4>
      <div id="dropdown-${n}" role="region" hidden><div><p>${answer}</p></div></div></li>`;
    const { markdown } = convert(
      `<h2>Questions</h2><ul class="accordion">${item(1, "Do you ship?", "Yes, in a <strong>box</strong>.")}${item(2, "2 kilns?", "Yes.")}</ul>
      <details><summary>Parking</summary><p>Behind the shop.</p></details>
      <button aria-expanded="false">Menu</button><button>Buy</button>`);
    expect(markdown).toBe(
      "## Questions\n\n#### Do you ship?\n\nYes, in a **box**.\n\n#### 2 kilns?\n\nYes.\n\n### Parking\n\nBehind the shop.");
  });

  it("makes the paragraphs of WordPress's classic editor", () => {
    const { markdown, images } = convert(
      `First line\nsecond line with <em>words</em> and <a href="https://e.example/">a link</a>.\n\nNext paragraph.\n<h2>2024 in review</h2>\nAfter the heading.\n<blockquote>One.\n\nTwo.</blockquote>\n[caption id="a1" align="left" width="300"]<img src="https://e.example/a.jpg" alt="A pot" /> Fired twice[/caption]\n<ul>\n<li>A</li>\n<li>B</li>\n</ul>`);
    expect(markdown).toBe(
      "First line  \nsecond line with _words_ and [a link](https://e.example/).\n\nNext paragraph.\n\n## 2024 in review\n\nAfter the heading.\n\n> One.\n> \n> Two.\n\n![A pot](https://e.example/a.jpg) Fired twice\n\n*   A\n*   B");
    expect(images).toEqual(["https://e.example/a.jpg"]);
  });

  it("leaves the text of the block editor as it is", () => {
    const { markdown } = convert(`<!-- wp:paragraph -->\n<p>One\ntwo.</p>\n<!-- /wp:paragraph -->\n\n<!-- wp:html -->\nPlain\n\ntext\n<!-- /wp:html -->`);
    expect(markdown).toBe("One two.\n\nPlain text");
  });

  it("makes a link from a frame, and leaves code and forms out", () => {
    const { markdown } = convert(
      `<p>Watch:</p><iframe title="Our kiln" src="https://www.youtube.com/embed/abc_1-2?rel=0"></iframe><iframe src="//maps.example/x"></iframe><iframe src="javascript:alert(1)"></iframe>
      <style>.a{color:red}</style><script>var x = 1</script><form><label>Name</label><input value="v"><button>Send</button></form>`);
    expect(markdown).toBe("Watch:\n\n[Our kiln](https://www.youtube.com/watch?v=abc_1-2)\n\n[maps.example](https://maps.example/x)\n\nName");
  });

  it("finds a picture that a script loads later", () => {
    const { images, markdown } = convert(`<p>A</p><img data-src="https://e.example/b.jpg" alt="B"><noscript><img src="https://e.example/b.jpg"></noscript>`);
    expect(images).toEqual(["https://e.example/b.jpg"]);
    expect(markdown).toBe("A\n\n![B](https://e.example/b.jpg)");
  });

  it("keeps an address with a space in it whole", () => {
    expect(convert(`<p><a href=" /s/Spring Menu.pdf">Menu</a></p>`).markdown).toBe("[Menu](/s/Spring%20Menu.pdf)");
  });
});
