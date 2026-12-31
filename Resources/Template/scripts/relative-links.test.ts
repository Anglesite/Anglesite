// Run: npx tsx --test scripts/relative-links.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { main, makeLinksRelative, rewriteCSS, rewriteHTML, rewriteManifest, rootPrefix } from "./relative-links.ts";

function withSite(files: Record<string, string>, check: (root: string, read: (path: string) => string) => void): void {
  const root = mkdtempSync(join(tmpdir(), "anglesite-relative-links-"));
  try {
    for (const [path, text] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), text);
    }
    check(root, (path) => readFileSync(join(root, path), "utf8"));
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("the prefix leads from a file to the site's root", () => {
  assert.equal(rootPrefix("index.html"), "./");
  assert.equal(rootPrefix("about/index.html"), "../");
  assert.equal(rootPrefix("blog/hello/index.html"), "../../");
});

test("each kind of address in a page becomes relative", () => {
  for (const [before, after] of [
    ['<a href="/">', '<a href="../">'],
    ["<a href='/about/#hours'>", "<a href='../about/#hours'>"],
    ["<a href=/about/>", "<a href=../about/>"],
    ['<a title="a > b" href="/x/">', '<a title="a > b" href="../x/">'],
    ['<img src="/a.png" srcset="/a.png 1x, /b.png 2x">', '<img src="../a.png" srcset="../a.png 1x, ../b.png 2x">'],
    ['<link rel="preload" imagesrcset="/a.png 1x" href="/a.png">', '<link rel="preload" imagesrcset="../a.png 1x" href="../a.png">'],
    ['<video poster="/p.jpg" src="/v.mp4"></video>', '<video poster="../p.jpg" src="../v.mp4"></video>'],
    ['<object data="/f.pdf"></object>', '<object data="../f.pdf"></object>'],
    ['<form action="/inbox"><button formaction="/other">', '<form action="../inbox"><button formaction="../other">'],
    ['<p style="background: url(&quot;/a.png&quot;)">', '<p style="background: url(&quot;../a.png&quot;)">'],
    ["<style>p { background: url('/a.png') }</style>", "<style>p { background: url('../a.png') }</style>"],
    ['<script type="module" src="/_astro/a.js"></script>', '<script type="module" src="../_astro/a.js"></script>'],
    ['<meta http-equiv="refresh" content="0;url=/new/">', '<meta http-equiv="refresh" content="0;url=../new/">'],
    ['<data class="u-url" value="/items/tea/">', '<data class="u-url" value="../items/tea/">'],
  ]) assert.equal(rewriteHTML(before, "../"), after);
});

test("what isn't an address from the root stays", () => {
  for (const markup of [
    '<link rel="canonical" href="https://example.com/about/">',
    '<a href="//example.com/x">', '<a href="#main">', '<a href="next/">', '<a href="mailto:a@example.com">',
    '<meta property="og:title" content="/about/">',
    '<data class="p-price" value="/3">', '<input value="/x">',
    '<!-- <a href="/x/"> -->',
    '<script>const tag = \'<a href="/x/">\';</script>',
    '<textarea><a href="/x/"></textarea>',
    '<p>Write href="/x/" in the link.</p>',
    '<img src="data:image/png;base64,/9j/4AAQ">',
  ]) assert.equal(rewriteHTML(markup, "../"), markup);
});

test("an address at the root of the site can't turn into one with a scheme", () => {
  assert.equal(rewriteHTML('<a href="/a:b">', "./"), '<a href="./a:b">');
});

test("search finds its index in a folder", () => {
  assert.equal(
    rewriteHTML("<pagefind-searchbox></pagefind-searchbox><pagefind-results></pagefind-results>", "../"),
    '<pagefind-config bundle-path="./"></pagefind-config><pagefind-searchbox></pagefind-searchbox><pagefind-results></pagefind-results>');
  assert.equal(
    rewriteHTML('<pagefind-config lang="nl" bundle-path="/pagefind/"></pagefind-config><pagefind-searchbox>', "../"),
    '<pagefind-config lang="nl" bundle-path="./"></pagefind-config><pagefind-searchbox>');
});

test("a stylesheet and a web app manifest", () => {
  assert.equal(
    rewriteCSS('@import "/a.css"; p { src: url(/f.woff2), url("https://x.test/g"), url(//x.test/h), url(#i) }', "../"),
    '@import "../a.css"; p { src: url(../f.woff2), url("https://x.test/g"), url(//x.test/h), url(#i) }');
  assert.equal(
    rewriteManifest('{ "id": "/", "name": "/me", "start_url": "/", "icons": [{ "src": "/i.png" }] }', "./"),
    '{"id":"/","name":"/me","start_url":"./","icons":[{"src":"./i.png"}]}');
  assert.equal(rewriteManifest("not JSON", "./"), "not JSON");
});

test("the 404 page needs the folder's address, and a second run changes nothing", () => {
  const files = {
    "index.html": '<a href="/about/">', "about/index.html": '<a href="/">', "404.html": '<a href="/">',
    "feed.json": '{"home_page_url":"/"}', "_astro/a.css": "p{background:url(/b.png)}",
  };
  withSite(files, (root, read) => {
    assert.equal(makeLinksRelative(root), 3);
    assert.equal(read("404.html"), '<a href="/">');
    assert.equal(read("feed.json"), files["feed.json"]);
    assert.equal(read("index.html"), '<a href="./about/">');
    assert.equal(read("about/index.html"), '<a href="../">');
    assert.equal(read("_astro/a.css"), "p{background:url(../b.png)}");
    assert.equal(makeLinksRelative(root), 0);
    assert.equal(makeLinksRelative(root, "/shop/"), 1);
    assert.equal(read("404.html"), '<a href="/shop/">');
  });
});

test("the command says what is wrong", (t) => {
  const errors = t.mock.method(console, "error", () => {});
  t.mock.method(console, "log", () => {});
  withSite({ "dist/index.html": '<a href="/a/">', "dist/404.html": '<a href="/">' }, (root, read) => {
    for (const base of ["shop", "/shop", '/"/', undefined]) {
      assert.equal(main(["--base", ...(base === undefined ? [] : [base])], root), 2);
    }
    assert.equal(main(["nowhere"], root), 2);
    assert.equal(errors.mock.callCount(), 5);
    assert.equal(read("dist/index.html"), '<a href="/a/">');
    assert.equal(main(["--base", "/shop/"], root), 0);
    assert.equal(read("dist/index.html"), '<a href="./a/">');
    assert.equal(read("dist/404.html"), '<a href="/shop/">');
  });
});
