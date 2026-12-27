import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import {
  HEAVY_PAGE_BYTES,
  NoBuiltPagesError,
  OVERSIZED_IMAGE_BYTES,
  VERY_HEAVY_PAGE_BYTES,
  exitCodeFor,
  extractPageReferences,
  formatBytes,
  formatReport,
  pageWeights,
  scan,
  type ScanOptions,
} from "./page-weight";

const KB = 1024;

/** A throwaway `dist/` populated from `files` (relative path → contents, or a byte count of filler). */
function makeDist(files: Record<string, string | number>): string {
  const root = mkdtempSync(join(tmpdir(), "anglesite-page-weight-"));
  for (const [path, contents] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), typeof contents === "number" ? Buffer.alloc(contents) : contents);
  }
  return root;
}

function scanFiles(files: Record<string, string | number>, options: ScanOptions = {}) {
  const root = makeDist(files);
  try {
    return scan(root, options);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const img = (src: string) => `<img src="${src}" width="10" height="10" alt="">`;

// ---------------------------------------------------------------------------
// Clean site
// ---------------------------------------------------------------------------

test("a small site with dimensioned images has no problems", () => {
  const report = scanFiles({
    "index.html": `<link rel="stylesheet" href="/style.css">${img("/a.png")}`,
    "style.css": 2 * KB,
    "a.png": 10 * KB,
  });
  assert.deepEqual(report.problems, []);
  assert.equal(report.pagesScanned, 1);
  assert.equal(exitCodeFor(report), 0);
  assert.match(formatReport(report), /within its weight budget/);
});

// ---------------------------------------------------------------------------
// Page weight
// ---------------------------------------------------------------------------

test("page weight is the HTML plus every distinct same-site asset it references", () => {
  const html = `<link rel="stylesheet" href="/s.css"><link rel="stylesheet" href="s.css"><script src="/app.js"></script>${img("/a.png")}`;
  const report = scanFiles({ "index.html": html, "s.css": 1000, "app.js": 2000, "a.png": 3000 });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 1000 + 2000 + 3000);
});

test("a page over 1.5 MB is heavy, and one over 4 MB is very heavy", () => {
  const report = scanFiles({
    "index.html": `<script src="/big.js"></script>`,
    "big.js": HEAVY_PAGE_BYTES,
    "huge/index.html": `<script src="/huge.js"></script>`,
    "huge.js": VERY_HEAVY_PAGE_BYTES,
  });
  const kinds = report.problems.map((p) => [p.kind, p.page]);
  assert.deepEqual(kinds, [
    ["heavy-page", "/"],
    ["very-heavy-page", "/huge/"],
  ]);
  assert.equal(exitCodeFor(report), 1);
});

test("a shared asset counts toward every page that uses it", () => {
  const report = scanFiles({
    "index.html": `<script src="/big.js"></script>`,
    "about/index.html": `<script src="/big.js"></script>`,
    "big.js": HEAVY_PAGE_BYTES,
  });
  assert.deepEqual(report.problems.map((p) => p.page), ["/", "/about/"]);
});

test("a shared stylesheet counts once per page, however often the page links it", () => {
  const html = `<link rel="stylesheet" href="/s.css"><link rel="stylesheet" href="/s.css">`;
  const about = `<link rel="stylesheet" href="../s.css">`;
  const root = makeDist({ "index.html": html, "about/index.html": about, "s.css": 1000 });
  try {
    const report = scan(root);
    assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 1000);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
  const aboutOnly = scanFiles({ "index.html": "", "about/index.html": about, "s.css": 1000 });
  assert.equal(aboutOnly.heaviestPageBytes, Buffer.byteLength(about) + 1000);
});

test("with a srcset, the <img src> fallback isn't a candidate — but is still checked for size", () => {
  const html = `<img src="/fallback.jpg" srcset="/s.jpg 400w, /m.jpg 800w" width="1" height="1" alt="">`;
  const report = scanFiles({ "index.html": html, "fallback.jpg": OVERSIZED_IMAGE_BYTES + 1, "s.jpg": 100, "m.jpg": 200 });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 200);
  assert.deepEqual(report.problems.map((p) => [p.kind, p.asset]), [["oversized-image", "/fallback.jpg"]]);
});

test("lazy-loaded images don't count toward first-visit weight but are still checked", () => {
  const html = `<img src="/big.jpg" loading="lazy" width="1" height="1" alt=""><picture><source srcset="/p.webp"><img src="/p.jpg" loading="LAZY" width="1" height="1" alt=""></picture>`;
  const report = scanFiles({ "index.html": html, "big.jpg": OVERSIZED_IMAGE_BYTES + 1, "p.webp": 100, "p.jpg": 100 });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html));
  assert.deepEqual(report.problems.map((p) => p.kind), ["oversized-image"]);
});

test("srcset candidates count once, as the largest", () => {
  const html = `<img src="/s.jpg" srcset="/s.jpg 400w, /m.jpg 800w, /l.jpg 1600w" width="1" height="1" alt="">`;
  const report = scanFiles({ "index.html": html, "s.jpg": 100, "m.jpg": 200, "l.jpg": 300 });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 300);
});

test("a <picture> counts once, as its largest source", () => {
  const html = `<picture><source srcset="/a.avif" type="image/avif"><source srcset="/a.webp 1x, /a2.webp 2x"><img src="/a.jpg" width="1" height="1" alt=""></picture>`;
  const report = scanFiles({ "index.html": html, "a.avif": 100, "a.webp": 200, "a2.webp": 250, "a.jpg": 400 });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 400);
});

test("a picture with a WebP copy counts as the copy, and goes by its own name", () => {
  const page = (name: string) =>
    `<picture><source srcset="/${name}.webp" type="image/webp"><img src="/${name}" width="1" height="1" alt=""></picture>`;
  const html = page("a.jpg") + page("b.png");
  const big = OVERSIZED_IMAGE_BYTES + 1;
  const report = scanFiles({ "index.html": html, "a.jpg": big, "a.jpg.webp": 300, "b.png": big + 1000, "b.png.webp": big });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 300 + big);
  assert.deepEqual(report.problems.map((p) => [p.kind, p.asset, p.bytes]), [["oversized-image", "/b.png", big]]);
});

test("off-site references count as 0 and are reported as skipped", () => {
  const html = `<script src="https://cdn.example/x.js"></script><link rel="stylesheet" href="https://mysite.example/s.css">`;
  const report = scanFiles({ "index.html": html, "s.css": 500 }, { siteHosts: new Set(["mysite.example"]) });
  assert.equal(report.externalReferencesSkipped, 1);
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html) + 500);
});

test("a reference to a missing file counts as 0", () => {
  const html = `<script src="/gone.js"></script>`;
  const report = scanFiles({ "index.html": html });
  assert.equal(report.heaviestPageBytes, Buffer.byteLength(html));
});

test("commented-out and inline-script markup carries no weight", () => {
  const refs = extractPageReferences(
    `<!-- <script src="/old.js"></script> --><script>const s = '<link rel="stylesheet" href="/x.css">';</script>`,
  );
  assert.deepEqual(refs, { single: [], groups: [], images: [], shipsScript: true });
});

// ---------------------------------------------------------------------------
// Images
// ---------------------------------------------------------------------------

test("an image over 500 KB is reported once, grouped by asset, with the pages using it", () => {
  const report = scanFiles({
    "index.html": img("/hero.jpg"),
    "about/index.html": img("../hero.jpg"),
    "hero.jpg": OVERSIZED_IMAGE_BYTES + 1,
    "ok.jpg": OVERSIZED_IMAGE_BYTES,
  });
  assert.deepEqual(report.problems, [
    { kind: "oversized-image", asset: "/hero.jpg", bytes: OVERSIZED_IMAGE_BYTES + 1, pages: ["/", "/about/"] },
  ]);
});

test("BMP, TIFF and HEIC files are critical wherever they sit in dist/, referenced or not", () => {
  const report = scanFiles({
    "index.html": img("/photo.heic"),
    "photo.heic": 10,
    "scan.tiff": 10,
    "old.BMP": 10,
  });
  assert.deepEqual(
    report.problems.map((p) => [p.kind, p.asset, p.pages]),
    [
      ["non-web-image-format", "/old.BMP", []],
      ["non-web-image-format", "/photo.heic", ["/"]],
      ["non-web-image-format", "/scan.tiff", []],
    ],
  );
});

test("an oversized non-web image is reported only as a non-web format", () => {
  const report = scanFiles({ "index.html": img("/big.bmp"), "big.bmp": OVERSIZED_IMAGE_BYTES * 2 });
  assert.deepEqual(report.problems.map((p) => p.kind), ["non-web-image-format"]);
});

test("images without width or height are one problem per page, with up to three examples", () => {
  const report = scanFiles({
    "index.html": ["/1.png", "/2.png", "/3.png", "/4.png"].map((src) => `<img src="${src}" alt="">`).join("") + img("/ok.png"),
    "about/index.html": `<img src="/5.png" style="aspect-ratio: 4 / 3" alt="">`,
  });
  assert.deepEqual(report.problems, [
    { kind: "img-missing-dimensions", page: "/", count: 4, examples: ["/1.png", "/2.png", "/3.png"] },
  ]);
});

test("width or height alone doesn't reserve the image's space", () => {
  const report = scanFiles({ "index.html": `<img src="/a.png" width="10" alt=""><img src="/b.png" height="10" alt="">` });
  assert.deepEqual(report.problems, [
    { kind: "img-missing-dimensions", page: "/", count: 2, examples: ["/a.png", "/b.png"] },
  ]);
});

test("an <img> without src still counts but leaves no empty example", () => {
  const report = scanFiles({ "index.html": `<img alt=""><img src="/a.png" alt="">` });
  assert.deepEqual(report.problems, [{ kind: "img-missing-dimensions", page: "/", count: 2, examples: ["/a.png"] }]);
});

test("advisory-only problems exit 0; anything else exits 1", () => {
  const advisory = scanFiles({ "index.html": `<img src="/a.png" alt="">` });
  assert.equal(advisory.problems.length, 1);
  assert.equal(exitCodeFor(advisory), 0);
  const warning = scanFiles({ "index.html": img("/a.png"), "a.png": OVERSIZED_IMAGE_BYTES + 1 });
  assert.equal(exitCodeFor(warning), 1);
});

test("page problems come first, sorted by page, then asset problems by asset", () => {
  const report = scanFiles({
    "z/index.html": `<img src="/b.png" alt="">`,
    "index.html": `<img src="/a.png" alt="">`,
    "b.png": OVERSIZED_IMAGE_BYTES + 1,
    "a.png": OVERSIZED_IMAGE_BYTES + 1,
  });
  assert.deepEqual(
    report.problems.map((p) => p.page ?? p.asset),
    ["/", "/z/", "/a.png", "/b.png"],
  );
});

// ---------------------------------------------------------------------------
// Every page's weight (#2170)
// ---------------------------------------------------------------------------

function weighFiles(files: Record<string, string | number>) {
  const root = makeDist(files);
  try {
    return pageWeights(root).pages;
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("pageWeights lists every page by route, at the audit's own total and thresholds", () => {
  const files = {
    "index.html": `<link rel="stylesheet" href="/s.css">`,
    "s.css": 1000,
    "huge/index.html": `<script src="/huge.js"></script>`,
    "huge.js": VERY_HEAVY_PAGE_BYTES,
    "heavy/index.html": `<script src="/heavy.js"></script>`,
    "heavy.js": HEAVY_PAGE_BYTES,
  };
  const pages = weighFiles(files);
  assert.deepEqual(
    pages.map((p) => [p.page, p.level, p.shipsScript]),
    [["/", "ok", false], ["/heavy/", "heavy", true], ["/huge/", "very-heavy", true]],
  );
  assert.equal(pages[0].bytes, Buffer.byteLength(files["index.html"]) + 1000);
  const report = scanFiles(files);
  assert.equal(Math.max(...pages.map((p) => p.bytes)), report.heaviestPageBytes);
  assert.deepEqual(
    pages.filter((p) => p.level !== "ok").map((p) => [p.page, p.bytes]),
    report.problems.map((p) => [p.page, p.bytes]),
  );
});

test("a page ships script when any <script> runs: inline, module, or off-site", () => {
  const ships = (html: string) => weighFiles({ "index.html": html })[0].shipsScript;
  assert.equal(ships(`<script>go()</script>`), true);
  assert.equal(ships(`<script type="module">go()</script>`), true);
  assert.equal(ships(`<script type="Text/JavaScript">go()</script>`), true);
  assert.equal(ships(`<script async src="https://cdn.example.net/x.js"></script>`), true);
});

test("data blocks and commented-out scripts don't count as script", () => {
  const html = [
    `<script type="application/ld+json">{"@type":"Person"}</script>`,
    `<script type="speculationrules">{}</script>`,
    `<script type="importmap">{}</script>`,
    `<!-- <script src="/old.js"></script> -->`,
  ].join("");
  assert.equal(weighFiles({ "index.html": html })[0].shipsScript, false);
});

// ---------------------------------------------------------------------------
// Reporting and CLI
// ---------------------------------------------------------------------------

test("formatBytes uses KB under a megabyte and one decimal of MB above", () => {
  assert.equal(formatBytes(512 * KB), "512 KB");
  assert.equal(formatBytes(1.5 * 1024 * KB), "1.5 MB");
});

test("a dist/ with no HTML throws NoBuiltPagesError", () => {
  assert.throws(() => scanFiles({ "style.css": "x" }), NoBuiltPagesError);
});

/** Runs the script the way the app does, from a site folder whose `dist/` holds `files`. */
function runPages(files?: Record<string, string | number>) {
  const site = mkdtempSync(join(tmpdir(), "anglesite-page-weight-site-"));
  for (const [path, contents] of Object.entries(files ?? {})) {
    mkdirSync(dirname(join(site, "dist", path)), { recursive: true });
    writeFileSync(join(site, "dist", path), typeof contents === "number" ? Buffer.alloc(contents) : contents);
  }
  try {
    return spawnSync(process.execPath, ["--import", import.meta.resolve("tsx"), join(import.meta.dirname, "page-weight.ts"), "--pages"], {
      cwd: site,
      encoding: "utf-8",
      maxBuffer: 64 * 1024 * KB,
    });
  } finally {
    rmSync(site, { recursive: true, force: true });
  }
}

test("--pages prints one line of JSON and exits 0 even when a page is heavy", () => {
  const result = runPages({ "index.html": `<script src="/big.js"></script>`, "big.js": HEAVY_PAGE_BYTES });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trimEnd().split("\n").length, 1);
  const list = JSON.parse(result.stdout);
  assert.equal(list.version, 1);
  assert.deepEqual(list.pages.map((p: { page: string; level: string }) => [p.page, p.level]), [["/", "heavy"]]);
});

test("--pages prints a large site's list whole through a pipe", () => {
  const files = Object.fromEntries(Array.from({ length: 2500 }, (_, i) => [`posts/a-longer-page-name-${i}/index.html`, "x"]));
  const result = runPages(files);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(JSON.parse(result.stdout).pages.length, 2500);
});

test("--pages exits 2 with no dist/", () => {
  const result = runPages();
  assert.equal(result.status, 2);
  assert.equal(result.stdout, "");
});
