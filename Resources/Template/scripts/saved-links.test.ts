import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { validateMarkupHtml } from "./markup-validate.ts";
import { applySavedLinks, readSavedLinks, savedCopyLabel, useSavedLinks, type SavedLink } from "./saved-links.ts";

const gone: SavedLink = {
  url: "https://gone.example/a?b=1&c=2",
  savedURL: "https://web.archive.org/web/20240312081500/https://gone.example/a?b=1&c=2",
  savedOn: "2024-03-12",
};
const links = new Map([[gone.url, gone]]);
const label = '<small class="saved-copy" data-pagefind-ignore>(saved copy, March 2024)</small>';
const attributes =
  'href="https://web.archive.org/web/20240312081500/https://gone.example/a?b=1&amp;c=2"' +
  ' data-originalurl="https://gone.example/a?b=1&amp;c=2" data-versiondate="2024-03-12"';
const page = (body: string, lang = "en") => `<!DOCTYPE html>\n<html lang="${lang}"><head><title>T</title></head><body>${body}</body></html>`;

/** A throwaway site: `files` under its root. */
function withSite(files: Record<string, string>, run: (root: string) => void): void {
  const root = mkdtempSync(join(tmpdir(), "anglesite-saved-links-"));
  try {
    for (const [path, contents] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), contents);
    }
    run(root);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("a dead link leads to its saved copy, says so, and keeps the original address", () => {
  const html = page('<p>Read <a class="x" href="https://gone.example/a?b=1&amp;c=2" rel="noopener">this <em>one</em></a>, please.</p>');
  assert.equal(
    useSavedLinks(html, links),
    page(`<p>Read <a class="x" ${attributes} rel="noopener">this <em>one</em> ${label}</a>, please.</p>`),
  );
});

test("every other byte of the page stays the same", () => {
  const html = page(
    '<!-- <a href="https://gone.example/a?b=1&c=2">old</a> --><a href="https://fine.example/">fine</a> <a>no address</a>' +
      '<script>const a = \'<a href="https://gone.example/a?b=1&c=2">x</a>\';</script><a href="/a?b=1&c=2">own</a>',
  );
  assert.equal(useSavedLinks(html, links), html);
  assert.equal(useSavedLinks(html, new Map()), html);
});

test("the address matches however the page writes it, with or without a fragment", () => {
  for (const href of ['"https://gone.example/a?b=1&c=2"', "'HTTPS://Gone.Example/a?b=1&#38;c=2#part'", '"//gone.example/a?b=1&amp;c=2"']) {
    const out = useSavedLinks(page(`<a href=${href}>x</a>`), links);
    assert.ok(out.includes(`<a ${attributes}>x ${label}</a>`), `${href}: ${out}`);
  }
});

test("the text of another attribute is never taken for the address", () => {
  const html = page(`<a title="see href=foo" data-href='x' HREF = https://gone.example/a?b=1&amp;c=2 class=x>y</a>`);
  const changed = useSavedLinks(html, links);
  assert.match(changed, /<a title="see href=foo" data-href='x' HREF = "https:\/\/web\.archive\.org\/[^"]*" data-originalurl="[^"]*" data-versiondate="2024-03-12" class=x>y /);
});

test("a longer or shorter address is a different page", () => {
  const html = page('<a href="https://gone.example/a">x</a><a href="https://gone.example/a?b=1&amp;c=2&amp;d=3">y</a>');
  assert.equal(useSavedLinks(html, links), html);
});

test("a link that a webmention receiver reads keeps its address, and the copy follows it", () => {
  for (const name of ["u-in-reply-to", "u-like-of", "u-repost-of", "u-bookmark-of", "u-syndication"]) {
    const link = `<a class="${name}" href="https://gone.example/a?b=1&amp;c=2">In reply to</a>`;
    assert.equal(
      useSavedLinks(page(`${link}<p>Hi</p>`), links),
      page(`${link} <small class="saved-copy" data-pagefind-ignore>(<a ${attributes}>saved copy, March 2024</a>)</small><p>Hi</p>`),
    );
  }
});

test("a second pass changes nothing", () => {
  const once = useSavedLinks(page('<a href="https://gone.example/a?b=1&amp;c=2">x</a>'), links);
  assert.equal(useSavedLinks(once, links), once);
});

test("on a page in another language the label says that it is English", () => {
  const out = useSavedLinks(page('<a href="https://gone.example/a?b=1&amp;c=2">x</a>', "fr-CA"), links);
  assert.ok(out.includes('data-pagefind-ignore lang="en">(saved copy, March 2024)'), out);
});

test("a link that isn't closed, and a link in an SVG, stay as they are", () => {
  for (const body of [
    '<p><a href="https://gone.example/a?b=1&amp;c=2">x</p>',
    '<svg><a href="https://gone.example/a?b=1&amp;c=2"><text>x</text></a></svg>',
  ]) assert.equal(useSavedLinks(page(body), links), page(body));
});

test("the changed page is valid HTML", () => {
  const html = page(
    '<main><h1>T</h1><p><a href="https://gone.example/a?b=1&amp;c=2">x</a> and' +
      ' <a class="u-like-of" href="https://gone.example/a?b=1&amp;c=2">Liked this</a></p></main>',
  );
  assert.deepEqual(validateMarkupHtml(useSavedLinks(html, links), "page"), []);
});

test("the label names the month of the copy", () => {
  assert.equal(savedCopyLabel({ ...gone, savedOn: "2009-12-31" }), "saved copy, December 2009");
});

// ---------------------------------------------------------------------------
// saved-links.json
// ---------------------------------------------------------------------------

test("without a file there are no saved links, and nothing is said", () => {
  withSite({}, (root) => {
    const warnings: string[] = [];
    assert.equal(readSavedLinks(root, (m) => warnings.push(m)).size, 0);
    assert.deepEqual(warnings, []);
  });
});

test("a broken file or entry is skipped with a warning", () => {
  for (const contents of ["{", "null", "[]", '{"links":"x"}']) {
    withSite({ "saved-links.json": contents }, (root) => {
      const warnings: string[] = [];
      assert.equal(readSavedLinks(root, (m) => warnings.push(m)).size, 0);
      assert.equal(warnings.length, 1, contents);
    });
  }
  const bad = [
    { ...gone, savedURL: "https://evil.example/web/20240312/x" },
    { ...gone, savedURL: "https://web.archive.org.evil.example/web/20240312/x" },
    { ...gone, savedURL: "javascript:alert(1)" },
    { ...gone, savedOn: "2024-13-12" },
    { ...gone, url: "ftp://gone.example/" },
    null,
  ];
  withSite({ "saved-links.json": JSON.stringify({ version: 1, links: [...bad, gone] }) }, (root) => {
    const warnings: string[] = [];
    assert.deepEqual([...readSavedLinks(root, (m) => warnings.push(m)).values()], [gone]);
    assert.deepEqual(warnings, ["6 entries in saved-links.json can't be read and are skipped."]);
  });
});

test("a build changes only the pages that have a dead link", () => {
  const dead = page('<a href="https://gone.example/a?b=1&amp;c=2">x</a>');
  const fine = page('<a href="https://fine.example/">x</a>');
  withSite(
    { "saved-links.json": JSON.stringify({ version: 1, links: [gone] }), "dist/index.html": dead, "dist/b/index.html": fine, "dist/rss.xml": dead },
    (root) => {
      const log = { info() {}, warn(message: string) { assert.fail(message); } };
      assert.deepEqual(applySavedLinks({ distDir: join(root, "dist"), siteRoot: root, log }), ["index.html"]);
      assert.equal(readFileSync(join(root, "dist/index.html"), "utf-8"), useSavedLinks(dead, links));
      assert.equal(readFileSync(join(root, "dist/b/index.html"), "utf-8"), fine);
      assert.equal(readFileSync(join(root, "dist/rss.xml"), "utf-8"), dead);
    },
  );
});
