import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { pageShareImage, shareImageIn } from "./share-image.ts";

/** The start of a GIF of the given size — all the size check reads. */
function gif(width: number, height: number): Uint8Array {
  const bytes = Buffer.alloc(10);
  bytes.write("GIF89a", "latin1");
  bytes.writeUInt16LE(width, 6);
  bytes.writeUInt16LE(height, 8);
  return bytes;
}

/** A site folder with pictures in `public/` and any `files` a test adds. */
function withSite<T>(body: (root: string) => T, files: Record<string, string> = {}): T {
  const root = mkdtempSync(join(tmpdir(), "anglesite-share-image-"));
  const all: Record<string, string | Uint8Array> = {
    "public/images/large.gif": gif(1200, 630),
    "public/images/other.gif": gif(2000, 1500),
    "public/images/small.gif": gif(800, 600),
    "public/images/my cat.gif": gif(1600, 900),
    "public/images/photo(1).gif": gif(1600, 900),
    "public/images/art.svg": "<svg/>",
    "secret.gif": gif(1600, 900),
    ...files,
  };
  try {
    for (const [path, contents] of Object.entries(all)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), contents);
    }
    return body(root);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const inMarkup = (source: string) => withSite((root) => shareImageIn(source, root));

test("the first picture big enough for a large card is the share image", () => {
  assert.equal(inMarkup("Hi\n\n![A cat](/images/large.gif)\n\n![Dog](/images/other.gif)"), "/images/large.gif");
  assert.equal(inMarkup("![](/images/small.gif) then ![](/images/other.gif)"), "/images/other.gif");
  assert.equal(inMarkup("![](/images/small.gif)"), undefined);
  assert.equal(inMarkup("Just words."), undefined);
  assert.equal(inMarkup(""), undefined);
  assert.equal(shareImageIn(undefined), undefined);
});

test("Markdown titles, links around a picture and HTML tags are all read", () => {
  assert.equal(inMarkup('![A](/images/large.gif "A title")'), "/images/large.gif");
  assert.equal(inMarkup("[![A](/images/large.gif)](https://example.com/)"), "/images/large.gif");
  assert.equal(inMarkup("![A](</images/large.gif>)"), "/images/large.gif");
  assert.equal(inMarkup('<img alt="a > b" class="hero"\n  src="/images/large.gif">'), "/images/large.gif");
  assert.equal(inMarkup("<img src='/images/large.gif' alt=''>"), "/images/large.gif");
  assert.equal(inMarkup('<img data-src="/images/large.gif" src="/images/other.gif">'), "/images/other.gif");
  assert.equal(inMarkup("<img src={hero}>"), undefined);
});

test("alt text with brackets, and paths with parentheses or spaces, are read (#2635 review)", () => {
  // The app's own importer escapes brackets in alt text (`PortableTextMarkdownConverter`).
  assert.equal(inMarkup("![a \\[b\\] c](/images/large.gif)"), "/images/large.gif");
  assert.equal(inMarkup("![a [b] c](/images/large.gif)"), "/images/large.gif");
  assert.equal(inMarkup("![x](/images/photo(1).gif)"), "/images/photo(1).gif");
  assert.equal(inMarkup("![x](</images/my cat.gif>)"), "/images/my cat.gif");
  assert.equal(inMarkup('<Image src="/images/large.gif" alt="" />'), "/images/large.gif");
});

test("the path is returned as written, with its escapes and its query", () => {
  assert.equal(inMarkup("![](/images/my%20cat.gif?v=2)"), "/images/my%20cat.gif?v=2");
  assert.equal(inMarkup("![](/images/%E0%A4%A.gif)"), undefined, "malformed escape");
});

test("only a picture of the site's own counts", () => {
  for (const path of ["https://cdn.example/large.gif", "//cdn.example/large.gif", "images/large.gif", "/gone.gif", "/images/art.svg", "/images", "/../secret.gif", "/%2e%2e/secret.gif"]) {
    assert.equal(inMarkup(`![](${path})`), undefined, path);
  }
});

test("a picture that is only quoted or commented out doesn't count", () => {
  assert.equal(inMarkup("```md\n![](/images/large.gif)\n```\n"), undefined);
  assert.equal(inMarkup("~~~\n![](/images/large.gif)\n"), undefined, "a fence left open");
  assert.equal(inMarkup("Write `![](/images/large.gif)` for a picture."), undefined);
  assert.equal(inMarkup("<!-- ![](/images/large.gif) -->"), undefined);
  assert.equal(inMarkup('{/* <img src="/images/large.gif"> */}'), undefined);
  assert.equal(inMarkup("A stray ` mark.\n\n![](/images/large.gif)\n\nAnd ` another."), "/images/large.gif");
  assert.equal(inMarkup("```foo``` bar\n\n![](/images/large.gif)"), "/images/large.gif", "a code span, not a fence");
  assert.equal(inMarkup("```\ncode\n```\n![](/images/large.gif)"), "/images/large.gif");
});

test("a page's share image comes from its own file, by route", () => {
  const picture = "![](/images/large.gif)";
  withSite(
    (root) => {
      const found = (path: string) => pageShareImage(path, root);
      for (const path of ["/", "/about/", "/about", "/about.html", "/team/", "/caf%C3%A9/"]) {
        assert.equal(found(path), "/images/large.gif", path);
      }
      for (const path of ["/blog/hello/", "/none/", "/../outside/", "/%zz/"]) {
        assert.equal(found(path), undefined, path);
      }
      assert.equal(found("/script/"), undefined, "a path in the component script isn't a shown picture");
      assert.equal(pageShareImage("/about/", root, [".astro"]), undefined);
      assert.equal(pageShareImage("/", root, [".astro"]), "/images/large.gif");
    },
    {
      "src/pages/index.astro": '---\nimport A from "a";\n---\n<A><img src="/images/large.gif" alt=""></A>',
      "src/pages/about.md": `---\ntitle: About\n---\n${picture}`,
      "src/pages/team/index.md": picture,
      "src/pages/café.md": picture,
      "src/pages/script.astro": "---\nconst html = '<img src=\"/images/large.gif\">';\n---\n<p>{html}</p>",
      "src/pages/blog/[...slug].astro": picture,
      "src/outside.md": picture,
    },
  );
});

test("with no site folder there is no share image", () => {
  assert.equal(pageShareImage("/about/", join(tmpdir(), "anglesite-no-such-site")), undefined);
  assert.equal(shareImageIn("![](/images/large.gif)", join(tmpdir(), "anglesite-no-such-site")), undefined);
});

test("a drawing gives its PNG copy, also one in the Drawing block", () => {
  const files = { "public/images/stand.svg": "<svg/>" };
  withSite((root) => {
    writeFileSync(join(root, "public/images/stand.svg.png"), gif(1600, 900));
    assert.equal(shareImageIn("![A stand](/images/stand.svg)", root), "/images/stand.svg.png");
    assert.equal(shareImageIn('<Drawing description="A > B" src="/images/stand.svg" />', root), "/images/stand.svg.png");
    assert.equal(shareImageIn("![Art](/images/art.svg) ![Large](/images/large.gif)", root), "/images/large.gif");
  }, files);
});
