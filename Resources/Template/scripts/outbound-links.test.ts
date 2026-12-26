import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { NoBuiltPagesError } from "./broken-links.ts";
import { isPrivateAddress, linksOnPage, outboundLinks } from "./outbound-links.ts";
import { useSavedLinks } from "./saved-links.ts";

const own = new Set(["me.example", "www.me.example"]);
const page = (body: string, head = "") => `<!doctype html><html lang="en"><head>${head}</head><body>${body}</body></html>`;
const entry = (date: string, body: string) =>
  `<article class="h-entry"><a class="u-url" href="/x/"><time class="dt-published" datetime="${date}">D</time></a><div class="e-content">${body}</div></article>`;

function linksOf(files: Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), "anglesite-outbound-links-"));
  try {
    for (const [path, contents] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), contents);
    }
    return outboundLinks(root, own).links;
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("a link gets the date of its post", () => {
  assert.deepEqual(linksOnPage(page(entry("2024-03-12T08:00:00.000Z", '<a href="https://a.example/p?x=1&amp;y=2#part">A</a>')), own), [
    { url: "https://a.example/p?x=1&y=2", published: "2024-03-12" },
  ]);
});

test("on a list of posts each link gets the date of its own post, and a link outside gets none", () => {
  const html = page(
    `<ul>${entry("2024-03-12", '<a href="https://a.example/">A</a>')}${entry("2020-01-02", '<a href="https://b.example/">B</a>')}</ul>` +
      '<footer><a href="https://c.example/">C</a></footer>',
  );
  assert.deepEqual(linksOnPage(html, own), [
    { url: "https://a.example/", published: "2024-03-12" },
    { url: "https://b.example/", published: "2020-01-02" },
    { url: "https://c.example/", published: null },
  ]);
});

test("without a date in the post, the page's own date counts", () => {
  const html = page('<article class="h-entry"><a href="https://a.example/">A</a></article>', '<meta property="article:published_time" content="2021-05-06T00:00:00Z">');
  assert.deepEqual(linksOnPage(html, own), [{ url: "https://a.example/", published: "2021-05-06" }]);
});

test("the date of a reply below a post isn't the post's date, and visitors' links are left out", () => {
  const html = page(
    '<article class="h-entry"><a href="https://a.example/">A</a><ol><li class="p-comment h-cite">' +
      '<a class="u-author" href="https://visitor.example/" rel="nofollow ugc">V</a><time class="dt-published" datetime="2026-01-01">D</time></li></ol></article>',
  );
  assert.deepEqual(linksOnPage(html, own), [{ url: "https://a.example/", published: null }]);
});

test("a page that is hidden from search engines gives no links", () => {
  const body = '<a href="https://a.example/">A</a>';
  assert.deepEqual(linksOnPage(page(body, '<meta name="robots" content="noindex">'), own), []);
  assert.deepEqual(linksOnPage(page(body, '<meta name="ROBOTS" content="nofollow, NoIndex">'), own), []);
  assert.equal(linksOnPage(page(body, '<meta name="robots" content="max-image-preview:large">'), own).length, 1);
});

test("only pages on other sites count", () => {
  const html = page(
    '<a href="/own/">1</a><a href="https://www.me.example/x">2</a><a href="mailto:a@b.example">3</a><a href="#x">4</a><a>5</a>' +
      '<img src="https://pictures.example/a.jpg" alt=""><link rel="stylesheet" href="https://styles.example/a.css"><a href="//a.example/x">6</a>',
  );
  assert.deepEqual(linksOnPage(html, own).map((link) => link.url), ["https://a.example/x"]);
});

test("a link that leads to its saved copy is still listed by its own address", () => {
  const link = { url: "https://a.example/?x=1&y=2", savedURL: "https://web.archive.org/web/20240312/https://a.example/?x=1&y=2", savedOn: "2024-03-12" };
  const html = page('<a href="https://a.example/?x=1&amp;y=2">A</a><a class="u-like-of" href="https://a.example/?x=1&amp;y=2">B</a>');
  const changed = useSavedLinks(html, new Map([[link.url, link]]));
  assert.notEqual(changed, html);
  assert.deepEqual(new Set(linksOnPage(changed, own).map((l) => l.url)), new Set([link.url]));
});

test("addresses that let someone in, and addresses that aren't public, are private", () => {
  for (const address of [
    "https://user:pass@a.example/", "https://user@a.example/",
    "https://a.example/?token=x", "https://a.example/?access_token=x", "https://a.example/?accessToken=x", "https://a.example/?api-key=x",
    "https://a.example/?X-Amz-Signature=x", "https://a.example/?a=1&KEY=x", "https://a.example/cb?code=x",
    "https://docs.google.com/document/d/abc/edit", "https://www.dropbox.com/s/abc/x.pdf", "https://share.icloud.com/photos/abc", "https://acme.sharepoint.com/x",
    "https://us02web.zoom.us/j/123",
    "http://localhost:4321/", "http://printer/", "http://nas.local/", "http://192.168.1.1/", "http://93.184.216.34/", "http://[::1]/", "http://wiki.corp/",
    "https://web.archive.org/web/2024/https://a.example/", "https://archive.ph/abc",
    "https://example.com/post", "https://www.example.org/",
    "ftp://a.example/", "not an address",
  ]) assert.equal(isPrivateAddress(address), true, address);
});

test("ordinary addresses aren't private", () => {
  for (const address of [
    "https://a.example/", "http://a.example/2024/03/post.html?page=2&q=token", "https://www.youtube.com/watch?v=abc", "https://a.example/?monkey=1&keyword=x&author=y&barcode=1",
    "https://notdropbox.com/", "https://home.example/", "https://news.google.com/",
  ]) assert.equal(isPrivateAddress(address), false, address);
});

test("each link is listed once, with its earliest date, newest post first and undated last", () => {
  assert.deepEqual(
    linksOf({
      "index.html": page('<a href="https://a.example/">A</a><a href="https://z.example/">Z</a>'),
      "new/index.html": page(entry("2025-01-01", '<a href="https://a.example/">A</a><a href="https://n.example/">N</a>')),
      "old/index.html": page(entry("2019-01-01", '<a href="https://a.example/">A</a>')),
      "rss.xml": '<a href="https://feed.example/">F</a>',
    }),
    [
      { url: "https://n.example/", published: "2025-01-01" },
      { url: "https://a.example/", published: "2019-01-01" },
      { url: "https://z.example/", published: null },
    ],
  );
});

test("a site that isn't built has no list", () => {
  assert.throws(() => linksOf({}), NoBuiltPagesError);
});
