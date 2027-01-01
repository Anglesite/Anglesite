import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { prepareRubyForSearch, prepareSearchOfRuby } from "./ruby-search.ts";

const page = (body: string, lang = "ja") =>
  `<!doctype html><html lang="${lang}"><head><title>A</title></head><body><main><h1>Page</h1>${body}</main><footer>x</footer></body></html>`;

test("the readings leave the text, and are metadata of the page once each", () => {
  const html = page(`<p><ruby>東<rt>とう</rt>京<rp>(</rp><rt lang="ja">きょう</rt><rp>)</rp></ruby>と<ruby>東京<rt>とうきょう</rt></ruby>。<ruby>日<rt>に</rt></ruby><ruby>本<rt>"ほん"</rt></ruby></p>`);
  const prepared = prepareRubyForSearch(html);
  assert.match(prepared, /京<rp data-pagefind-ignore>\(<\/rp><rt data-pagefind-ignore lang="ja">きょう/);
  assert.match(prepared, /<span hidden data-pagefind-meta="readings\[data-readings\]" data-readings="とう きょう, に ほん"><\/span><\/main>/);
  assert.equal(prepareRubyForSearch(prepared), prepared);
  // A visitor's words on an English page are split at spaces only.
  assert.match(prepareRubyForSearch(page(`<ruby>東京<rt>"Tōkyō" to</rt></ruby>`, "en")), /data-readings="&quot;Tōkyō&quot; to"/);
  // Markup in a reading isn't a word of it.
  assert.match(prepareRubyForSearch(page(`<ruby>漢字<rt><em class="a">かんじ</em></rt></ruby>`)), /data-readings="かん じ"/);
  assert.match(prepareRubyForSearch(page(`<ruby>a<rt>x &lt; y &amp; z</rt></ruby>`, "en")), /data-readings="x &lt; y &amp; z"/);
});

test("a page with no readings stays as it is, and so does code about them", () => {
  for (const html of [page("<p>x</p>"), page("<ruby>漢</ruby>"), page(`<script>const a = "<ruby>漢<rt>かん</rt></ruby>";</script>`)]) {
    assert.equal(prepareRubyForSearch(html), html);
  }
});

test("the site's search finds the text and its reading", async (t) => {
  const dist = mkdtempSync(join(tmpdir(), "anglesite-ruby-search-"));
  t.after(() => rmSync(dist, { recursive: true, force: true }));
  const pages = {
    word: "<p>昨日、<ruby>東京<rt>とうきょう</rt></ruby>に行きました。</p>",
    characters: "<p>そして<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>タワーを見た。</p>",
    ending: "<p>よく<ruby>食<rt>た</rt>べる</ruby>人。</p>",
    other: "<p><ruby>京都<rt>きょうと</rt></ruby>は関係ない。</p>",
  };
  for (const [name, body] of Object.entries(pages)) {
    mkdirSync(join(dist, name));
    writeFileSync(join(dist, name, "index.html"), page(body));
  }
  prepareSearchOfRuby(dist);
  execFileSync("npx", ["pagefind", "--site", dist], { cwd: fileURLToPath(new URL("..", import.meta.url)), stdio: "pipe" });

  // Pagefind's own script, as a browser runs it.
  const server = createServer((request, response) => {
    try {
      response.end(readFileSync(join(dist, new URL(request.url!, "http://x").pathname)));
    } catch {
      response.writeHead(404).end();
    }
  }).listen(0, "127.0.0.1");
  await new Promise((resolve) => server.once("listening", resolve));
  const script = join(dist, "pagefind.mjs");
  writeFileSync(script, readFileSync(join(dist, "pagefind/pagefind.js")));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}/pagefind/`;
  const globals = globalThis as Record<string, unknown>;
  const { fetch } = globalThis;
  const before = { window: globals.window, document: globals.document, location: globals.location, fetch };
  t.after(() => {
    server.close();
    Object.assign(globals, before);
  });
  Object.assign(globals, {
    window: globals, location: new URL(base), fetch: (url: string, init?: RequestInit) => fetch(new URL(url, base), init),
    document: { querySelector: () => ({ getAttribute: () => "ja" }), documentElement: { lang: "ja" } },
  });
  const pagefind = await import(pathToFileURL(script).href);
  await pagefind.options({ basePath: base, baseUrl: "/", noWorker: true });
  await pagefind.init("ja");
  const excerpts: Record<string, string> = {};
  const find = async (words: string) => {
    const { results } = await pagefind.search(words);
    type Found = { url: string; excerpt: string };
    const found: Found[] = await Promise.all(results.map((result: { data(): Promise<Found> }) => result.data()));
    for (const { url, excerpt } of found) excerpts[url] = excerpt;
    return found.map(({ url }) => url).sort();
  };
  assert.deepEqual(await find("東京"), ["/characters/", "/word/"]);
  assert.deepEqual(await find("とうきょう"), ["/characters/", "/word/"]);
  assert.equal(excerpts["/word/"], "Page. 昨日、東京に行きました。", "the results show the text of the page only");
  assert.deepEqual(await find("たべる"), ["/ending/"]);
  assert.deepEqual(await find("京都"), ["/other/"]);
  await pagefind.destroy();
});
