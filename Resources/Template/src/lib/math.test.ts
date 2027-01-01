import { test } from "node:test";
import assert from "node:assert/strict";
import { excerpt } from "./feeds.ts";
import { htmlToPlainText } from "./html-to-plain-text.ts";
import { itemDescription } from "./items.ts";
import { formulasAsText } from "./math.ts";
import { buildSearchIndex, searchEntries } from "./mcp-search-entries.ts";

/** As the app writes it in a post: the marks of Markdown and the braces are character references. */
const FORMULA =
  '<math><semantics><mrow><msub><mi>x</mi><mn>1</mn></msub><mo>&lt;</mo><mfrac><mn>1</mn><mn>2</mn></mfrac></mrow><annotation encoding="application/x-tex">x&#95;1&lt;\\frac&#123;1&#125;&#123;2&#125;</annotation></semantics></math>'
    .replace("\\", "&#92;");
const LATEX = "$x_1<\\frac{1}{2}$";

test("a formula is its LaTeX once, or its letters and numbers when it has none", () => {
  assert.equal(formulasAsText(`So ${FORMULA}, and ${FORMULA}.`), `So ${LATEX}, and ${LATEX}.`);
  assert.equal(formulasAsText('<math display="block">\n <mi>sin</mi><mo>&#x2061;</mo><mi>x</mi>\n</math>'), "$sin x$");
  assert.equal(formulasAsText("No <mark>formula</mark>"), "No <mark>formula</mark>");
});

test("a summary, a description, a page as text and the search for assistants have it", () => {
  const body = `${FORMULA} is *small*.`;
  assert.equal(excerpt(body), `${LATEX} is *small*.`);
  assert.equal(itemDescription({ name: "A" }, body), `${LATEX} is small.`);
  assert.equal(htmlToPlainText(`<p>${FORMULA} is <em>small</em>.</p>`), `${LATEX} is small .`);
  const index = buildSearchIndex([{ collection: "notes", id: "a", data: { publishDate: new Date("2027-01-01") }, body }]);
  assert.equal(searchEntries(index, "\\frac").length, 1);
});
