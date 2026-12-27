// Resources/Template/src/layouts/social-meta.build.test.ts
//
// Build-level test for BaseLayout's Open Graph / Twitter Card tags (#2003): a page shared to
// Mastodon, Bluesky, Slack, iMessage or LinkedIn must carry a title, description and card type
// that match the page's own <title> and <meta name="description">, and must never carry an
// empty `content=""` tag for a value the page doesn't have.
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, cp, writeFile, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { standardSiteDocumentURI } from "../../scripts/standard-site.ts";

// Resources/Template/ — two `..` up from src/layouts/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");

const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

/** The `content` of the first `<meta>` whose `property` or `name` is `key`, or `undefined` when
 * the page has no such tag. Attribute order is deliberately not assumed. */
function meta(html: string, key: string): string | undefined {
  for (const [tag] of html.matchAll(/<meta\b[^>]*>/g)) {
    const attr = tag.match(/\b(?:property|name)="([^"]+)"/)?.[1];
    if (attr === key) return tag.match(/\bcontent="([^"]*)"/)?.[1];
  }
  return undefined;
}

/** The `href` of each `<link rel="me">`, in page order. */
function headRelMe(html: string): (string | undefined)[] {
  return [...html.matchAll(/<link\b[^>]*\brel="me"[^>]*>/g)].map(([tag]) => tag.match(/\bhref="([^"]*)"/)?.[1]);
}

/** Decodes the handful of HTML entities Astro emits in attribute and text content. */
function decode(value: string): string {
  return value
    .replace(/&#39;|&#x27;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

// Fixture pages: one with no description, one with a social image. The default scaffold has
// neither (every shipped page sets a description; no BaseLayout page passes `image`).
const NO_DESCRIPTION_PAGE = `---
import BaseLayout from "../layouts/BaseLayout.astro";
---
<BaseLayout title="No Description"><p>Nothing to describe.</p></BaseLayout>
`;
const WITH_IMAGE_PAGE = `---
import BaseLayout from "../layouts/BaseLayout.astro";
---
<BaseLayout title="With Image" description="A page with a picture." image="/images/share.jpg"><p>Picture.</p></BaseLayout>
`;

/** The start of a GIF of the given size — all the share image check reads. */
function gif(width: number, height: number): Uint8Array {
  const bytes = Buffer.alloc(10);
  bytes.write("GIF89a", "latin1");
  bytes.writeUInt16LE(width, 6);
  bytes.writeUInt16LE(height, 8);
  return bytes;
}
// Pages that name no share image but show a picture of their own (#1995).
const OWN_PICTURE_PAGE = `---
layout: ../layouts/BaseLayout.astro
title: Own Picture
---
![Too small to share](/images/small.gif)

![Our shop](/images/shop.gif)
`;
const PICTURE_POST = `---
title: Picture Post
pubDate: 2026-01-04
---
![Our shop](/images/shop.gif)
`;
const PICTURE_ARTICLE = `---
title: Picture Article
publishDate: 2026-01-05
---
![Our shop](/images/shop.gif)
`;

const UPDATED_POST = `---
title: Updated Post
pubDate: 2026-01-02
updated: 2026-06-07
---
Changed after publishing.
`;
const UPDATED_ARTICLE = `---
title: Updated Article
publishDate: 2026-01-03
updated: 2026-06-08
---
Changed after publishing.
`;

function build(fixtureDir: string): void {
  execFileSync("npx", ["astro", "build"], { cwd: fixtureDir, stdio: "inherit" });
}

async function page(fixtureDir: string, path: string): Promise<string> {
  return readFile(join(fixtureDir, "dist", path, "index.html"), "utf8");
}

test("BaseLayout emits Open Graph and Twitter Card tags", async (t) => {
  const fixtureDir = await mkdtemp(join(tmpdir(), "anglesite-social-meta-fixture-"));
  try {
    await cp(TEMPLATE_ROOT, fixtureDir, {
      recursive: true,
      filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)),
    });
    await writeFile(join(fixtureDir, "src/pages/social-no-description.astro"), NO_DESCRIPTION_PAGE, "utf8");
    await writeFile(join(fixtureDir, "src/pages/social-with-image.astro"), WITH_IMAGE_PAGE, "utf8");
    await writeFile(join(fixtureDir, "src/content/blog/updated-post.md"), UPDATED_POST, "utf8");
    await writeFile(join(fixtureDir, "src/content/articles/updated-article.md"), UPDATED_ARTICLE, "utf8");
    await writeFile(join(fixtureDir, "src/pages/own-picture.md"), OWN_PICTURE_PAGE, "utf8");
    await writeFile(join(fixtureDir, "src/content/blog/picture-post.md"), PICTURE_POST, "utf8");
    await writeFile(join(fixtureDir, "src/content/articles/picture-article.md"), PICTURE_ARTICLE, "utf8");
    await mkdir(join(fixtureDir, "public/images"), { recursive: true });
    await writeFile(join(fixtureDir, "public/images/small.gif"), gif(800, 600));
    await writeFile(join(fixtureDir, "public/images/shop.gif"), gif(1600, 900));
    await writeFile(join(fixtureDir, ".site-config"), "SITE_NAME=Fixture Bakery\nLANG=en-US\nATPROTO_DID=did:plc:bakery\nATPROTO_SITE_ID=site-1\n", "utf8");
    // Typed without the final slash (#2667).
    const profile = { name: "Fixture Bakery", url: "https://bakery.example" };
    await writeFile(join(fixtureDir, "src/data/profile.json"), JSON.stringify(profile), "utf8");
    const links = [
      { name: "Gravatar", value: "https://gravatar.com/bakery" },
      { name: "Mastodon", value: "https://mastodon.example/@bakery" },
      { name: "Open", value: "every day" },
    ];
    await writeFile(join(fixtureDir, "anglesite.json"), JSON.stringify({ version: 1, fediverse: { links } }), "utf8");

    execFileSync("npm", ["install", "--no-audit", "--no-fund", "--prefer-offline"], {
      cwd: fixtureDir,
      stdio: "inherit",
    });
    build(fixtureDir);

    await t.test("the home page's tags match its <title> and description", async () => {
      const html = await page(fixtureDir, "");
      const title = decode(html.match(/<title>([^<]*)<\/title>/)?.[1] ?? "");
      const description = meta(html, "description");
      assert.ok(title, "the home page must have a <title>");
      assert.ok(description, "the home page must have a description");
      assert.equal(decode(meta(html, "og:title") ?? ""), title);
      assert.equal(meta(html, "og:description"), description);
      assert.equal(decode(meta(html, "twitter:title") ?? ""), title);
      assert.equal(meta(html, "twitter:description"), description);
      assert.equal(meta(html, "og:locale"), "en-US", "og:locale is the BCP-47 tag verbatim");
      assert.equal(meta(html, "twitter:card"), "summary");
    });

    await t.test("a page with no description emits no description tags at all", async () => {
      const html = await page(fixtureDir, "social-no-description");
      assert.equal(meta(html, "og:title"), "No Description");
      assert.equal(meta(html, "og:description"), undefined);
      assert.equal(meta(html, "twitter:description"), undefined);
      assert.doesNotMatch(html, /content=""/, "no tag may carry an empty content attribute");
    });

    await t.test("a page with an image gets a large-image card", async () => {
      const html = await page(fixtureDir, "social-with-image");
      assert.match(meta(html, "og:image") ?? "", /\/images\/share\.jpg$/);
      assert.equal(meta(html, "twitter:card"), "summary_large_image");
    });

    await t.test("a page, post or article shares its own large picture when it names none (#1995)", async () => {
      for (const path of ["own-picture", "blog/picture-post", "articles/picture-article"]) {
        const html = await page(fixtureDir, path);
        assert.match(meta(html, "og:image") ?? "", /\/images\/shop\.gif$/, path);
        assert.equal(meta(html, "twitter:card"), "summary_large_image", path);
      }
      assert.equal(meta(await page(fixtureDir, ""), "og:image"), undefined);
    });

    await t.test("a blog post carries article:published_time; other pages carry no article: tag", async () => {
      const post = await page(fixtureDir, "blog/welcome-to-your-blog");
      assert.equal(meta(post, "article:published_time"), "2026-01-01T00:00:00.000Z");
      const home = await page(fixtureDir, "");
      assert.doesNotMatch(home, /property="article:/);
    });

    await t.test("a post or article with an `updated` date carries article:modified_time (#1995)", async () => {
      const post = await page(fixtureDir, "blog/updated-post");
      assert.equal(meta(post, "article:published_time"), "2026-01-02T00:00:00.000Z");
      assert.equal(meta(post, "article:modified_time"), "2026-06-07T00:00:00.000Z");
      const article = await page(fixtureDir, "articles/updated-article");
      assert.equal(meta(article, "og:type"), "article");
      assert.equal(meta(article, "article:published_time"), "2026-01-03T00:00:00.000Z");
      assert.equal(meta(article, "article:modified_time"), "2026-06-08T00:00:00.000Z");
      const neverUpdated = await page(fixtureDir, "blog/welcome-to-your-blog");
      assert.equal(meta(neverUpdated, "article:modified_time"), undefined);
    });

    await t.test("a page names the Standard.site record that the app writes for its entry (#2819)", async () => {
      const record = async (path: string) =>
        (await page(fixtureDir, path)).match(/<link\b[^>]*\brel="site\.standard\.document"[^>]*\bhref="([^"]*)"/)?.[1];
      const uri = (path: string, date?: Date) => standardSiteDocumentURI("did:plc:bakery", "site-1", path, date);
      // One for each layout: BlogPost, Hentry, Hreview and Hevent.
      assert.equal(await record("blog/updated-post"), uri("/blog/updated-post/", new Date("2026-01-02")));
      assert.equal(await record("articles/updated-article"), uri("/articles/updated-article/", new Date("2026-01-03")));
      assert.equal(await record("reviews/hello-review"), uri("/reviews/hello-review/", new Date("2026-01-01")));
      assert.equal(await record("events/hello-event"), uri("/events/hello-event/"));
      assert.equal(await record("."), undefined);
    });

    await t.test("the footer links the owner's address as the Fediverse profile has it (#2667)", async () => {
      // `url` on the actor is the site's origin and "/" (worker.test.ts), and peers compare as text.
      const links = [...(await page(fixtureDir, "")).matchAll(/<a\b[^>]*\brel="me"[^>]*>/g)].map(([tag]) => tag);
      assert.equal(links.length, 1);
      assert.match(links[0], /\bhref="https:\/\/bakery\.example\/"/);
    });

    await t.test("the home page's <head>, and no other, links the owner's profiles (#2695)", async () => {
      assert.deepEqual(headRelMe(await page(fixtureDir, "")), [
        "https://gravatar.com/bakery",
        "https://mastodon.example/@bakery",
      ]);
      assert.deepEqual(headRelMe(await page(fixtureDir, "about")), []);
    });

    await t.test("og:site_name is SITE_NAME when set", async () => {
      assert.equal(meta(await page(fixtureDir, ""), "og:site_name"), "Fixture Bakery");
    });

    await t.test("og:site_name is absent when SITE_NAME is unset", async () => {
      await writeFile(join(fixtureDir, ".site-config"), "LANG=en-US\n", "utf8");
      await rm(join(fixtureDir, "anglesite.json"));
      build(fixtureDir);
      const html = await page(fixtureDir, "");
      assert.deepEqual(headRelMe(html), [], "a site with no profile links has no new markup (#2695)");
      assert.equal(meta(html, "og:site_name"), undefined);
      assert.doesNotMatch(html, /og:site_name/);
    });
  } finally {
    await rm(fixtureDir, { recursive: true, force: true });
  }
});
