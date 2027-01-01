import { test } from "node:test";
import assert from "node:assert/strict";
import { createMarkdownProcessor } from "@astrojs/markdown-remark";
import remarkEmbeds from "../../scripts/remark-embeds.ts";
import remarkTypography from "../../scripts/remark-typography.ts";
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

test("a post's page shows it as it was written: no typography and no Markdown in it", async () => {
  const processor = await createMarkdownProcessor({
    smartypants: false, syntaxHighlight: false,
    remarkPlugins: [[remarkTypography, { warn: () => {}, siteLang: "en", config: undefined }], remarkEmbeds],
  });
  const formula = `<math><mn>1</mn><mo>/</mo><mn>2</mn><mo>-</mo><mo>-</mo><mo>&#42;</mo><mi>a</mi><mo>'</mo><mo>&#42;</mo><mtext> "if"... 3x4 </mtext></math>`;
  const { code } = await processor.render(`"So" ${formula} -- and\n\n${formula}\n\n| A |\n| --- |\n| ${formula} |\n`, { frontmatter: {} });
  const shown = formula.replaceAll("&#42;", "*");
  assert.ok(code.includes(`<p>\u201CSo\u201D ${shown}\u2014and</p>`), code);
  assert.ok(code.includes(`<p>${shown}</p>`), code);
  assert.ok(code.includes(`<td>${shown}</td>`), code);
});
