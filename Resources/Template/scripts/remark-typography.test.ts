import test from "node:test";
import assert from "node:assert/strict";
import { createMarkdownProcessor } from "@astrojs/markdown-remark";
import remarkTypography, { type RemarkTypographyOptions } from "./remark-typography";

/** Renders Markdown the way the template's astro.config.ts does: SmartyPants off, this plugin first. */
async function render(markdown: string, options: RemarkTypographyOptions, frontmatter: Record<string, unknown> = {}) {
  const processor = await createMarkdownProcessor({
    smartypants: false,
    syntaxHighlight: false,
    remarkPlugins: [[remarkTypography, { warn: () => {}, ...options }]],
  });
  return (await processor.render(markdown, { frontmatter })).code;
}

test("prose gets the site language's quotes, dashes and ellipses", async () => {
  const html = await render('She said "it\'s -- fine..."', { siteLang: "en", config: undefined });
  assert.match(html, /She said \u201Cit\u2019s\u2014fine\u2026\u201D/);
});

test("an entry's lang wins over the site language", async () => {
  const html = await render('Sie sagte "gut"', { siteLang: "en", config: undefined }, { lang: "de" });
  assert.match(html, /Sie sagte \u201Egut\u201C/);
});

test("French gets no-break spaces inside guillemets", async () => {
  const html = await render('Il a dit "oui"', { siteLang: "fr", config: undefined });
  assert.match(html, /\u00AB[\u00A0\u202F]oui[\u00A0\u202F]\u00BB/);
});

test("code, code blocks and link addresses are left as written", async () => {
  const markdown = [
    'Use `"quotes" -- here` and [a "link"](https://example.com/a--b...c).',
    "",
    "```",
    'const s = "x" -- y...;',
    "```",
  ].join("\n");
  const html = await render(markdown, { siteLang: "en", config: undefined });
  assert.match(html, /<code>"quotes" -- here<\/code>/);
  assert.match(html, /href="https:\/\/example.com\/a--b...c"/);
  assert.match(html, />a \u201Clink\u201D</);
  assert.ok(html.includes('const s = "x" -- y...;'), html);
});

test("an entry with typography: false is left as written", async () => {
  const html = await render('She said "hi"', { siteLang: "en", config: undefined }, { typography: false });
  assert.ok(html.includes('She said "hi"'), html);
  assert.doesNotMatch(html, /\u201C/);
});

test("turning typography off in anglesite.json leaves every page as written", async () => {
  const html = await render('She said "hi" -- ok', { siteLang: "en", config: { enabled: false } });
  assert.doesNotMatch(html, /[\u201C\u2014]/);
});

test("a language polytypo has no rules for is left as written, not given English quotes", async () => {
  const html = await render('\u5F7C\u306F "hi" \u3068\u8A00\u3063\u305F', { siteLang: "ja", config: undefined });
  assert.doesNotMatch(html, /\u201C/);
});

test("a rule switched off in anglesite.json is not applied", async () => {
  const html = await render('"hi" -- ok', { siteLang: "en", config: { rules: { dashes: false } } });
  assert.match(html, /\u201Chi\u201D/);
  assert.doesNotMatch(html, /\u2014/);
});

/** A loader for packages that aren't installed: Node's own "not found" error, as on an older site. */
const notInstalled = () =>
  import(/* @vite-ignore */ ["no-such-package", "2605"].join("-")) as Promise<never>;

test("without the packages, pages are left as typed, with one warning per build (#2605)", async () => {
  const warnings: string[] = [];
  const processor = await createMarkdownProcessor({
    smartypants: false,
    syntaxHighlight: false,
    remarkPlugins: [[remarkTypography, { siteLang: "en", config: undefined, warn: (m: string) => warnings.push(m), load: notInstalled }]],
  });
  const first = (await processor.render('She said "it\'s -- fine..."', { frontmatter: {} })).code;
  const second = (await processor.render('"Again" -- here', { frontmatter: { lang: "de" } })).code;
  assert.equal(first, '<p>She said "it\'s -- fine..."</p>');
  assert.equal(second, '<p>"Again" -- here</p>');
  assert.equal(warnings.length, 1, warnings.join("\n"));
  assert.match(warnings[0], /hasn't installed polytypo and remark-polytypo yet/);
});

test("a site or page with typography off doesn't load the packages", async () => {
  let loads = 0;
  const load = () => {
    loads += 1;
    return notInstalled();
  };
  const html = await render('"hi" -- ok', { siteLang: "en", config: { enabled: false }, load });
  const optedOut = await render('"hi" -- ok', { siteLang: "en", config: undefined, load }, { typography: false });
  assert.equal(loads, 0);
  assert.doesNotMatch(html + optedOut, /[\u201C\u2014]/);
});

test("a formula in a post is left as it was written, with no Markdown in it", async () => {
  const formula = `<math><mn>1</mn><mo>/</mo><mn>2</mn><mo>-</mo><mo>-</mo><mo>&#42;</mo><mi>a</mi><mo>'</mo><mo>&#42;</mo><mtext> "if"... 3x4 </mtext></math>`;
  const html = await render(`"So" ${formula} -- and\n\n${formula}\n\n| A |\n| --- |\n| ${formula} |\n`, { siteLang: "en", config: undefined });
  const shown = formula.replaceAll("&#42;", "*");
  assert.ok(html.includes(`<p>\u201CSo\u201D ${shown}\u2014and</p>`), html);
  assert.ok(html.includes(`<p>${shown}</p>`), html);
  assert.ok(html.includes(`<td>${shown}</td>`), html);
});
