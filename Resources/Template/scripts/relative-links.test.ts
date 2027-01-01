// Run: npx tsx --test scripts/relative-links.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { addFolder, main, makeLinksRelative, rewriteCSS, rewriteHTML, rewriteManifest, rootPrefix } from "./relative-links.ts";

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

test("whole addresses get the folder of SITE_URL, when they lead to a file of the site", () => {
  const pages = new Set(["/", "/about/", "/rss.xml"]);
  const add = (text: string): string => addFolder(text, new URL("https://owner.github.io/shop"), (path) => pages.has(path));
  for (const [before, after] of [
    ['href="https://owner.github.io/about/"', 'href="https://owner.github.io/shop/about/"'],
    ["<loc>https://owner.github.io/</loc>", "<loc>https://owner.github.io/shop/</loc>"],
    ['"https://owner.github.io"', '"https://owner.github.io/shop/"'],
    ["src=&quot;https://owner.github.io/rss.xml&quot;&gt;", "src=&quot;https://owner.github.io/shop/rss.xml&quot;&gt;"],
    ["https://owner.github.io/about/?a=1#b", "https://owner.github.io/shop/about/?a=1#b"],
    ["?url=https%3A%2F%2Fowner.github.io%2Fabout%2F&t=1", "?url=https%3A%2F%2Fowner.github.io%2Fshop%2Fabout%2F&t=1"],
  ]) {
    assert.equal(add(before), after);
    assert.equal(add(after), after, "a second run changes nothing");
  }
  for (const text of [
    "https://owner.github.io/other/", "https://owner.github.io.example.com/about/",
    "https://owner.github.io:8080/about/", "http://owner.github.io/about/", "?url=https%3A%2F%2Fowner.github.io%2Fother%2F",
  ]) assert.equal(add(text), text);
});

test("a stylesheet and a web app manifest", () => {
  assert.equal(
    rewriteCSS('@import "/a.css"; p { src: url(/f.woff2), url("https://x.test/g"), url(//x.test/h), url(#i) }', "../"),
    '@import "../a.css"; p { src: url(../f.woff2), url("https://x.test/g"), url(//x.test/h), url(#i) }');
  assert.equal(
    rewriteCSS("p { background: image-set('/a.png' type('image/png') 1x, \"/b.png\" 2x, url(/c.png) 3x) } q { content: '/x' }", "../"),
    "p { background: image-set('../a.png' type('image/png') 1x, \"../b.png\" 2x, url(../c.png) 3x) } q { content: '/x' }");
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

test("a site at the root of its own domain on GitHub Pages keeps its 404 page", () => {
  withSite({ "CNAME": "example.com\n", "index.html": '<a href="/a/">', "404.html": '<a href="/">' }, (root, read) => {
    assert.equal(makeLinksRelative(root, "/shop/"), 1);
    assert.equal(read("404.html"), '<a href="/">');
  });
});

test("the command takes the site's address from .site-config", (t) => {
  t.mock.method(console, "log", () => {});
  const page = '<link rel="canonical" href="https://owner.github.io/about/"><a href="/">';
  withSite({ "dist/index.html": "", "dist/about/index.html": page, "dist/404.html": page }, (root, read) => {
    const canonical = (path: string): string => read(path).split('"')[3];
    for (const [address, expected] of [
      ["https://owner.github.io/shop/", "https://owner.github.io/shop/about/"],
      ["https://owner.github.io", "https://owner.github.io/about/"],
      ["not an address", "https://owner.github.io/about/"],
    ]) {
      writeFileSync(join(root, "dist/about/index.html"), page);
      writeFileSync(join(root, ".site-config"), `SITE_URL=${address}\n`);
      assert.equal(main([], root), 0);
      assert.equal(canonical("dist/about/index.html"), expected, address);
    }
    // Without --base its links stay, but its canonical link names the site.
    assert.equal(read("dist/404.html").split('"')[5], "/");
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
