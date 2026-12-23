import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { NoBuiltPagesError } from "./broken-links";
import { exitCodeFor, formatReport, scan, unsharedPictureIn, type ScanOptions } from "./seo-audit";

function scanFiles(files: Record<string, string | Uint8Array>, options: ScanOptions = {}) {
  const root = mkdtempSync(join(tmpdir(), "anglesite-seo-audit-"));
  try {
    for (const [path, contents] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), contents);
    }
    return scan(root, options);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const TITLE = "<title>About Acme</title>";
const DESCRIPTION = '<meta name="description" content="A short, useful description.">';
const CANONICAL = '<link rel="canonical" href="https://example.com/about/">';
const page = (...head: string[]) => `<!doctype html><html><head>${head.join("\n")}</head><body></body></html>`;
const sharing = (image: string) =>
  page(TITLE, DESCRIPTION, CANONICAL, `<meta property="og:image" content="${image}">`);

/** The start of a GIF of the given size — all the size check reads. */
function gif(width: number, height: number): Uint8Array {
  const bytes = Buffer.alloc(10);
  bytes.write("GIF89a", "latin1");
  bytes.writeUInt16LE(width, 6);
  bytes.writeUInt16LE(height, 8);
  return bytes;
}

// ---------------------------------------------------------------------------
// Title, description, canonical (#2004)
// ---------------------------------------------------------------------------

test("complete pages have no problems", () => {
  const report = scanFiles({
    "index.html": page(TITLE, DESCRIPTION, CANONICAL),
    "about/index.html": page(TITLE, DESCRIPTION, CANONICAL),
  });
  assert.deepEqual(report, { version: 1, pagesScanned: 2, problems: [] });
  assert.equal(exitCodeFor(report), 0);
  assert.match(formatReport(report), /ready for search and sharing/);
});

test("each missing tag is one problem at the page's route, in a stable order", () => {
  const report = scanFiles({ "index.html": page(TITLE, DESCRIPTION, CANONICAL), "about/index.html": page(), "team.html": page() });
  assert.deepEqual(
    report.problems.map((p) => `${p.page} ${p.kind}`),
    [
      "/about/ missing-title", "/about/ missing-description", "/about/ missing-canonical",
      "/team missing-title", "/team missing-description", "/team missing-canonical",
    ],
  );
  assert.equal(exitCodeFor(report), 1);
});

test("an empty tag counts as missing, and doesn't hide a real one after it", () => {
  const empty = '<meta name="description" content="  ">';
  assert.deepEqual(
    scanFiles({ "index.html": page("<title> </title>", empty, '<link rel="canonical" href="">') }).problems.map((p) => p.kind),
    ["missing-title", "missing-description", "missing-canonical"],
  );
  assert.deepEqual(scanFiles({ "index.html": page(TITLE, empty, DESCRIPTION, CANONICAL) }).problems, []);
});

test("an inline icon's <title> doesn't stand in for the page's", () => {
  const icon = "<svg><title>Icon</title></svg>";
  const missing = (html: string) => scanFiles({ "index.html": html }).problems.map((p) => p.kind);
  const head = `${DESCRIPTION}${CANONICAL}`;
  assert.deepEqual(missing(`<!doctype html><html><head>${head}</head><body>${icon}</body></html>`), ["missing-title"]);
  // Optional tags left out: nothing marks the end of the head.
  assert.deepEqual(missing(`<!doctype html>${head}${icon}<p>Hi</p>`), ["missing-title"]);
  assert.deepEqual(missing(`<!doctype html>${head}${TITLE}${icon}<p>Hi</p>`), []);
});

test("a file that isn't an HTML document isn't a page", () => {
  const report = scanFiles({
    "index.html": page(TITLE, DESCRIPTION, CANONICAL),
    "google1234.html": "google-site-verification: google1234.html",
  });
  assert.deepEqual(report, { version: 1, pagesScanned: 1, problems: [] });
});

test("a noindex page isn't asked for a description or canonical, only a title", () => {
  for (const content of ["noindex", "noindex, nofollow", "none"]) {
    const report = scanFiles({ "thanks/index.html": page(`<meta name="robots" content="${content}">`) });
    assert.deepEqual(report.problems.map((p) => p.kind), ["missing-title"], content);
  }
  const indexed = scanFiles({ "index.html": page(TITLE, '<meta name="robots" content="index, max-image-preview:none">') });
  assert.deepEqual(indexed.problems.map((p) => p.kind), ["missing-description", "missing-canonical"]);
});

test("og:title and og:description don't stand in for the page's own tags", () => {
  const og = '<meta property="og:title" content="Acme"><meta property="og:description" content="Text">';
  assert.deepEqual(
    scanFiles({ "index.html": page(og, CANONICAL) }).problems.map((p) => p.kind),
    ["missing-title", "missing-description"],
  );
});

test("tags inside a comment or a script don't count", () => {
  const report = scanFiles({ "index.html": page(`<!-- ${TITLE} -->`, `<script>const s = '${DESCRIPTION}';</script>`, CANONICAL) });
  assert.deepEqual(report.problems.map((p) => p.kind), ["missing-title", "missing-description"]);
});

test("a `>` inside a description doesn't end the tag", () => {
  const report = scanFiles({ "index.html": page(TITLE, '<meta name="description" content="Tea > coffee">', CANONICAL) });
  assert.deepEqual(report.problems, []);
});

test("a description over 160 characters is advisory; an entity counts as one character", () => {
  const described = (text: string) =>
    scanFiles({ "index.html": page(TITLE, `<meta name="description" content="${text}">`, CANONICAL) });
  const long = described("a".repeat(161));
  assert.deepEqual(long.problems, [{ kind: "long-description", page: "/", length: 161 }]);
  assert.equal(exitCodeFor(long), 0);
  assert.deepEqual(described("a".repeat(159) + "&#39;").problems, []);
});

test("a missing description is reported only where the owner can add one", () => {
  const bare = page(TITLE, CANONICAL);
  const paths = ["notes/hi/index.html", "likes/hi/index.html", "events/party/index.html", "notes/index.html", "articles/hi/index.html", "blog/hi/index.html"];
  const report = scanFiles(Object.fromEntries(paths.map((path) => [path, bare])));
  assert.deepEqual(report.problems.map((p) => p.page), ["/articles/hi/", "/blog/hi/", "/notes/"]);
});

test("404.html is skipped", () => {
  assert.deepEqual(scanFiles({ "404.html": page() }), { version: 1, pagesScanned: 0, problems: [] });
});

test("no dist/ or no pages throws, so it can't read as a clean site", () => {
  assert.throws(() => scan(join(tmpdir(), "anglesite-seo-audit-does-not-exist")), NoBuiltPagesError);
  assert.throws(() => scanFiles({ "style.css": "" }), NoBuiltPagesError);
});

// ---------------------------------------------------------------------------
// Share images (#1995)
// ---------------------------------------------------------------------------

test("a share image under 1200×630 is one problem, listing every page that shares it", () => {
  const report = scanFiles({
    "b/index.html": sharing("https://example.com/images/small.gif"),
    "a/index.html": sharing("https://example.com/images/small.gif"),
    "images/small.gif": gif(800, 600),
  });
  assert.deepEqual(report.problems, [
    { kind: "small-share-image", asset: "/images/small.gif", width: 800, height: 600, pages: ["/a/", "/b/"] },
  ]);
  assert.equal(exitCodeFor(report), 1);
  assert.match(formatReport(report), /800×600, under 1200×630, shared by 2 page\(s\)/);
});

test("both sides must be big enough", () => {
  const kinds = (width: number, height: number) =>
    scanFiles({ "index.html": sharing("/share.gif"), "share.gif": gif(width, height) }).problems.map((p) => p.kind);
  assert.deepEqual(kinds(1200, 630), []);
  assert.deepEqual(kinds(1199, 630), ["small-share-image"]);
  assert.deepEqual(kinds(1200, 629), ["small-share-image"]);
});

test("the image is found by DOMAIN, by the canonical host, by a relative path, and through escapes", () => {
  const found = (image: string, file: string, options?: ScanOptions) =>
    scanFiles({ "blog/post/index.html": sharing(image), [file]: gif(10, 10) }, options).problems.map((p) => p.asset);
  assert.deepEqual(found("https://acme.test/s.gif", "s.gif", { siteHosts: new Set(["acme.test"]) }), ["/s.gif"]);
  assert.deepEqual(found("https://example.com/s.gif?v=2", "s.gif"), ["/s.gif"]);
  assert.deepEqual(found("s.gif", "blog/post/s.gif"), ["/blog/post/s.gif"]);
  assert.deepEqual(found("https://example.com/my%20cat%20&amp;%20dog.gif", "my cat & dog.gif"), ["/my cat & dog.gif"]);
});

test("nothing is said about an image that can't be measured", () => {
  const problems = (image: string, files: Record<string, string | Uint8Array> = {}) =>
    scanFiles({ "index.html": sharing(image), ...files }).problems;
  assert.deepEqual(problems("https://cdn.other.test/s.gif", { "s.gif": gif(10, 10) }), [], "another host");
  assert.deepEqual(problems("/gone.gif"), [], "not in dist/");
  assert.deepEqual(problems("/art.svg", { "art.svg": "<svg/>" }), [], "no pixel size");
  assert.deepEqual(problems("data:image/gif;base64,R0lGODlh"), [], "not a file");
});

test("a page with no share image is told of its own large picture, unless it is out of search", () => {
  const options: ScanOptions = { unsharedPicture: (route) => (route === "/list/" ? undefined : "/images/hero.gif") };
  const plain = page(TITLE, DESCRIPTION, CANONICAL);
  const report = scanFiles(
    {
      "about/index.html": plain,
      "list/index.html": plain,
      "shared/index.html": sharing("https://cdn.other.test/s.gif"),
      "thanks/index.html": page(TITLE, '<meta name="robots" content="noindex">'),
    },
    options,
  );
  assert.deepEqual(report.problems, [{ kind: "unshared-picture", page: "/about/", asset: "/images/hero.gif" }]);
  assert.equal(exitCodeFor(report), 1);
  assert.match(formatReport(report), /\/about\/: has no og:image, but its picture \/images\/hero\.gif/);
  assert.deepEqual(scanFiles({ "index.html": plain }).problems, [], "nothing without the option");
});

test("a picture is offered only for an .astro page, on a site whose layout takes a share image", () => {
  const root = mkdtempSync(join(tmpdir(), "anglesite-seo-audit-site-"));
  const write = (path: string, contents: string | Uint8Array) => {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), contents);
  };
  try {
    write("public/hero.gif", gif(1600, 900));
    write("src/pages/team.astro", '<Base><img src="/hero.gif" alt=""></Base>');
    write("src/pages/about.md", "![](/hero.gif)");
    assert.equal(unsharedPictureIn(root)("/team/"), undefined, "no layout");
    write("src/layouts/BaseLayout.astro", "---\ninterface Props {\n  title: string;\n}\n---\n");
    assert.equal(unsharedPictureIn(root)("/team/"), undefined, "a layout with no share image");
    write("src/layouts/BaseLayout.astro", "---\ninterface Props {\n  image?: string;\n}\n---\n");
    assert.equal(unsharedPictureIn(root)("/team/"), "/hero.gif");
    assert.equal(unsharedPictureIn(root)("/about/"), undefined);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
