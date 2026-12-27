import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { originalOfCopy, writeWebpCopies, type Sharp, type WebpCopiesOptions } from "./webp-copies.ts";

// The encoder the site's build finds: Astro's own.
const require = createRequire(import.meta.url);
const sharp = createRequire(require.resolve("astro/package.json"))("sharp");

/** A picture with enough detail that its size depends on how it is encoded. */
function drawing(width = 400, height = 300) {
  const noise = { type: "gaussian", mean: 128, sigma: 40 };
  return sharp({ create: { width, height, channels: 3, noise } }).blur(2);
}
const JPEG: Buffer = await drawing().jpeg({ quality: 95 }).toBuffer();
const PNG: Buffer = await drawing().png().toBuffer();

const quiet = { info() {}, warn() {} };

/** Builds `files` into a throwaway `dist/`, makes the copies, and hands both to `check`. */
async function withCopies(
  files: Record<string, string | Uint8Array>,
  check: (site: { root: string; read(file: string): string; result: Awaited<ReturnType<typeof writeWebpCopies>> }) => void | Promise<void>,
  options: Partial<WebpCopiesOptions> = {},
): Promise<void> {
  const root = mkdtempSync(join(tmpdir(), "anglesite-webp-"));
  try {
    for (const [path, contents] of Object.entries(files)) {
      mkdirSync(dirname(join(root, "dist", path)), { recursive: true });
      writeFileSync(join(root, "dist", path), contents);
    }
    const result = await writeWebpCopies({ distDir: join(root, "dist"), cacheDir: join(root, "cache"), log: quiet, ...options });
    await check({ root: join(root, "dist"), read: (file) => readFileSync(join(root, "dist", file), "utf-8"), result });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const wrapped = (srcset: string, img: string) =>
  `<picture style="display:contents"><source srcset="${srcset}" type="image/webp">${img}</picture>`;

test("a JPEG and a PNG get a smaller WebP copy, and the page offers it beside the original", async () => {
  const jpg = `<img class="u-photo" src="/images/a.jpg" alt="a > b">`;
  const png = `<img src="../images/b.png" alt="">`;
  await withCopies(
    { "about/index.html": `<main>${jpg}<p>text</p>${png}</main>`, "images/a.jpg": JPEG, "images/b.png": PNG },
    async ({ root, read, result }) => {
      assert.equal(
        read("about/index.html"),
        `<main>${wrapped("/images/a.jpg.webp", jpg)}<p>text</p>${wrapped("../images/b.png.webp", png)}</main>`,
      );
      assert.deepEqual(result.copied, ["images/a.jpg", "images/b.png"]);
      assert.deepEqual(result.pages, ["about/index.html"]);
      for (const [file, original] of [["images/a.jpg", JPEG], ["images/b.png", PNG]] as const) {
        assert.deepEqual(readFileSync(join(root, file)), original);
        const copy = readFileSync(join(root, `${file}.webp`));
        assert.ok(copy.length < original.length * 0.9);
        const { format, width, height } = await sharp(copy).metadata();
        assert.deepEqual({ format, width, height }, { format: "webp", width: 400, height: 300 });
      }
      // The PNG's copy keeps every pixel.
      const pixels = (input: Uint8Array) => sharp(input).removeAlpha().raw().toBuffer();
      assert.deepEqual(await pixels(readFileSync(join(root, "images/b.png.webp"))), await pixels(PNG));
    },
  );
});

test("a picture whose copy wouldn't be smaller stays as it is", async () => {
  const small = await drawing(20, 20).jpeg().toBuffer();
  const squeezed = await drawing().jpeg({ quality: 5 }).toBuffer();
  const html = `<img src="/small.jpg"><img src="/squeezed.jpg">`;
  await withCopies({ "index.html": html, "small.jpg": small, "squeezed.jpg": squeezed }, ({ root, read, result }) => {
    assert.equal(read("index.html"), html);
    assert.deepEqual(result.copied, []);
    assert.deepEqual(readdirSync(root).sort(), ["index.html", "small.jpg", "squeezed.jpg"]);
  });
});

test("only an <img> the build can answer for is changed", async () => {
  const html = [
    `<img src="https://other.example/a.jpg">`,
    `<img src="/missing.jpg">`,
    `<img src="/a.jpg" srcset="/a.jpg 1x, /b.jpg 2x">`,
    `<picture><source srcset="/b.avif"><img src="/a.jpg"></picture>`,
    `<img src="/a.jpg" data-no-webp>`,
    `<img src="/drawing.svg"><img src="/anim.gif"><img src="/photo.webp"><img alt="none">`,
    `<!-- <img src="/a.jpg"> --><script>const x = '<img src="/a.jpg">';</script>`,
    `<p title='<img src="/a.jpg">'>x</p>`,
  ].join("\n");
  await withCopies(
    { "index.html": html, "a.jpg": JPEG, "b.jpg": JPEG, "drawing.svg": "<svg/>", "anim.gif": "GIF89a", "photo.webp": "RIFF" },
    ({ read, result }) => {
      assert.equal(read("index.html"), html);
      assert.deepEqual(result.copied, []);
    },
  );
});

test("an address with the site's own host, a space, a comma or a query still finds its picture", async () => {
  const html = `<img src="https://site.example/a.jpg"><img src="/my photo, 1.jpg"><img src="/a.jpg?v=2">`;
  await withCopies(
    { "index.html": html, "a.jpg": JPEG, "my photo, 1.jpg": JPEG },
    ({ read }) => {
      assert.deepEqual(
        [...read("index.html").matchAll(/srcset="([^"]*)"/g)].map((match) => match[1]),
        ["https://site.example/a.jpg.webp", "/my%20photo%2C%201.jpg.webp", "/a.jpg.webp?v=2"],
      );
    },
    { siteHosts: new Set(["site.example"]) },
  );
});

test("a picture that a stylesheet selects by its position keeps its place, on that page only", async () => {
  const figure = `<figure><img src="/a.jpg"></figure>`;
  await withCopies(
    {
      "linked.html": `<link rel="stylesheet" href="/s.css">${figure}`,
      "inline.html": `<style>figure>img{width:100%}</style>${figure}`,
      "plain.html": `<style>figure img{width:100%}</style>${figure}`,
      "s.css": "figure > img { width: 100% }",
      "a.jpg": JPEG,
    },
    ({ result }) => assert.deepEqual(result.pages, ["plain.html"]),
  );
});

test("a file of the owner's own with the copy's name is neither replaced nor offered", async () => {
  const html = `<img src="/a.jpg">`;
  await withCopies({ "index.html": html, "a.jpg": JPEG, "a.jpg.webp": "mine" }, ({ read }) => {
    assert.equal(read("a.jpg.webp"), "mine");
    assert.equal(read("index.html"), html);
  });
});

test("imported stylesheets count, also when they import each other", async () => {
  const figure = `<figure><img src="/a.jpg"></figure>`;
  await withCopies(
    {
      "linked.html": `<link rel="stylesheet" href="/css/m.css">${figure}`,
      "inline.html": `<style>@import url(/css/n.css) screen;</style>${figure}`,
      "other.html": `<style>@import "https://other.example/x.css";</style>${figure}`,
      "css/m.css": `@import "n.css";`,
      "css/n.css": `@import url("m.css"); figure > img { width: 100% }`,
      "a.jpg": JPEG,
    },
    ({ result }) => assert.deepEqual(result.pages, ["other.html"]),
  );
});

test("a page's microformats read the same with the copies as without", async () => {
  const require = createRequire(import.meta.url);
  const { mf2 } = require("microformats-parser") as typeof import("microformats-parser");
  const html = [
    `<p class="h-card"><img src="/a.jpg" alt="Jane"> <a href="/">Jane</a></p>`,
    `<a class="h-card" href="/"><img src="/a.jpg" alt="Jane"></a>`,
    `<div class="card h-card"><span><img src="/a.jpg" alt="Jane"></span></div>`,
    `<a class="h-card" href="/"><img class="u-photo" src="/a.jpg" alt="Jane"></a>`,
    `<article class="h-entry"><p class="p-name">Hi <img src="/a.jpg" alt="there"></p><img class="u-photo" src="/a.jpg" alt=""></article>`,
  ].join("");
  await withCopies({ "index.html": html, "a.jpg": JPEG }, ({ read }) => {
    const options = { baseUrl: "https://site.example/" };
    assert.deepEqual(mf2(read("index.html"), options), mf2(html, options));
    // The two with a `u-photo` can still have a copy.
    assert.equal(read("index.html").split("<picture").length - 1, 2);
  });
});

test("animated PNGs, 16-bit PNGs and HDR photos stay as they are", async () => {
  // An animation chunk where a real one sits: after the header, before the image data.
  const header = 8 + 25;
  const chunk = Buffer.concat([Buffer.from([0, 0, 0, 8]), Buffer.from("acTL"), Buffer.alloc(12)]);
  const animated = Buffer.concat([PNG.subarray(0, header), chunk, PNG.subarray(header)]);
  const deep: Buffer = await drawing().toColourspace("rgb16").png().toBuffer();
  assert.equal((await sharp(deep).metadata()).depth, "ushort");
  const hdr = Buffer.concat([JPEG, Buffer.from(`xmlns:hdrgm="…" hdrgm:Version="1.0"`)]);
  const iso = Buffer.concat([JPEG, Buffer.from("urn:iso:std:iso:ts:21496:-1\0")]);
  await withCopies(
    {
      "index.html": `<img src="/a.png"><img src="/deep.png"><img src="/hdr.jpg"><img src="/iso.jpg">`,
      "a.png": animated,
      "deep.png": deep,
      "hdr.jpg": hdr,
      "iso.jpg": iso,
    },
    ({ result }) => assert.deepEqual(result.copied, []),
  );
});

test("a copy is upright, and keeps the picture's colors and license but not its location", async () => {
  const xmp = (body: string) =>
    `<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmpRights="http://ns.adobe.com/xap/1.0/rights/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmpRights:WebStatement="https://example.com/license" ${body}/></rdf:RDF></x:xmpmeta>`;
  const photo = (body: string): Promise<Buffer> =>
    drawing().jpeg({ quality: 95 }).withMetadata({ orientation: 6 }).withIccProfile("p3").withXmp(xmp(body)).toBuffer();
  await withCopies(
    { "index.html": `<img src="/a.jpg"><img src="/b.jpg">`, "a.jpg": await photo(""), "b.jpg": await photo(`exif:GPSLatitude="37,21N"`) },
    async ({ root }) => {
      const licensed = await sharp(join(root, "a.jpg.webp")).metadata();
      assert.deepEqual([licensed.width, licensed.height], [300, 400]);
      assert.equal(licensed.orientation, undefined);
      assert.ok(licensed.icc);
      assert.match(String(licensed.xmp), /https:\/\/example\.com\/license/);
      const located = await sharp(join(root, "b.jpg.webp")).metadata();
      assert.equal(located.xmp, undefined);
      assert.equal(located.exif, undefined);
    },
  );
});

test("a CMYK photo's copy is in sRGB", async () => {
  const cmyk = await drawing().toColourspace("cmyk").jpeg({ quality: 95 }).toBuffer();
  await withCopies({ "index.html": `<img src="/a.jpg">`, "a.jpg": cmyk }, async ({ root }) => {
    const { space, icc } = await sharp(join(root, "a.jpg.webp")).metadata();
    assert.deepEqual([space, icc], ["srgb", undefined]);
  });
});

test("a picture is encoded once, and its cached copy goes when the site drops it", async () => {
  const root = mkdtempSync(join(tmpdir(), "anglesite-webp-cache-"));
  const cacheDir = join(root, "cache");
  let encoded = 0;
  const loadSharp = (): Sharp => (input) => {
    encoded += 1;
    return sharp(input);
  };
  try {
    const squeezed: Buffer = await drawing().jpeg({ quality: 5 }).toBuffer();
    const files = { "index.html": `<img src="/a.jpg"><img src="/b.jpg">`, "a.jpg": JPEG, "b.jpg": squeezed };
    await withCopies(files, ({ result }) => assert.deepEqual(result.copied, ["a.jpg"]), { cacheDir, loadSharp });
    assert.ok(encoded > 0);
    encoded = 0;
    // Under another name, and with the picture that is better left alone.
    const renamed = { "index.html": `<img src="/c.jpg"><img src="/b.jpg">`, "c.jpg": JPEG, "b.jpg": squeezed };
    await withCopies(renamed, ({ result }) => assert.deepEqual(result.copied, ["c.jpg"]), { cacheDir, loadSharp });
    assert.equal(encoded, 0);
    assert.equal(readdirSync(cacheDir).length, 2);
    await withCopies({ "index.html": `<img src="/a.png">`, "a.png": PNG }, () => {}, { cacheDir, loadSharp });
    assert.equal(readdirSync(cacheDir).length, 1);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("a missing encoder or a damaged picture is reported and changes nothing else", async () => {
  const warnings: string[] = [];
  const log = { info() {}, warn: (message: string) => void warnings.push(message) };
  const html = `<img src="/a.jpg">`;
  const loadSharp = () => {
    throw new Error("Cannot find module 'sharp'");
  };
  await withCopies({ "index.html": html, "a.jpg": JPEG }, ({ read }) => assert.equal(read("index.html"), html), { log, loadSharp });
  assert.match(warnings.join(), /sharp isn't installed/);

  warnings.length = 0;
  const damaged = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(5000)]);
  await withCopies(
    { "index.html": `<img src="/bad.jpg">${html}`, "bad.jpg": damaged, "a.jpg": JPEG },
    ({ read, result }) => {
      assert.equal(read("index.html"), `<img src="/bad.jpg">${wrapped("/a.jpg.webp", html)}`);
      assert.deepEqual(result.copied, ["a.jpg"]);
    },
    { log },
  );
  assert.equal(warnings.length, 1);
  assert.match(warnings[0], /^bad\.jpg has no WebP copy/);
});

test("a site without pictures never loads the encoder or makes a cache", async () => {
  const loadSharp = () => assert.fail("loaded");
  await withCopies({ "index.html": "<p>Hi</p>" }, ({ root }) => assert.equal(existsSync(join(root, "../cache")), false), { loadSharp });
});

test("originalOfCopy names the picture a copy was made from", () => {
  assert.equal(originalOfCopy("images/a.jpg.webp"), "images/a.jpg");
  assert.equal(originalOfCopy("images/a.PNG.webp"), "images/a.PNG");
  assert.equal(originalOfCopy("images/a.webp"), null);
  assert.equal(originalOfCopy("images/a.jpg"), null);
});
