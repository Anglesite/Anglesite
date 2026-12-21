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
