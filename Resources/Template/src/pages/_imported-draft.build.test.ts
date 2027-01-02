// Resources/Template/src/pages/_imported-draft.build.test.ts
//
// Build-level test for a post that had a password on the site it was imported from. The app writes it
// as a draft (`ImportPasswordTests.swift` has the same file), so a real `astro build` must put nothing
// of it in the published site: no page, list, feed, sitemap or search entry. Pagefind reads the built
// pages, so it can't find it either. Such a page isn't imported, because a page can't be a draft.
//
// The same build has what an open post and a home page bring with them (#1615): a writer, tags, a
// heading that starts with a digit, and a home page in Markdown in place of the template's.
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { validateDist } from "../../scripts/markup-validate.ts";

// Resources/Template/ — two `..` up from src/pages/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

const START = `---
import BaseLayout from "../layouts/BaseLayout.astro";
import IndexEntry from "../components/IndexEntry.astro";
import { getRecentIndexItems } from "../lib/collection-index-astro.ts";
// anglesite:imports — integration component imports are injected here on setup

const posts = await getRecentIndexItems("blog", 10);
---

<BaseLayout
  title="Pots & {co}"
  description="The latest from Pots & {co}."
>
  <section class="hero">
    <h1>Pots &amp; &#123;co&#125;</h1>
    <!-- anglesite:hero-cta -->
  </section>
  {posts.length > 0 && (
    <section>
      <h2>Latest posts</h2>
      <ul>{posts.map((item) => <IndexEntry item={item} />)}</ul>
      <p><a href="/blog/">All posts</a></p>
    </section>
  )}
</BaseLayout>
`;

test("an import: an open post is complete, and a post that had a password is nowhere", async () => {
  const site = await mkdtemp(join(tmpdir(), "anglesite-imported-draft-fixture-"));
  try {
    await cp(TEMPLATE_ROOT, site, { recursive: true, filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)) });
    // A folder of its own, with a link to each package: Astro keeps its content cache in there.
    await mkdir(join(site, "node_modules"));
    for (const name of await readdir(join(TEMPLATE_ROOT, "node_modules"))) {
      if (name !== ".astro" && name !== ".vite") await symlink(join(TEMPLATE_ROOT, "node_modules", name), join(site, "node_modules", name));
    }
    // Also with the search index for assistants, which a site has only when this is on.
    await writeFile(join(site, "anglesite.json"), JSON.stringify({ version: 1, experimental: { mcp: true } }));
    const post = (title: string, draft: boolean, text: string) => `---\ntitle: "${title}"\npubDate: 2024-05-01\ndraft: ${draft}\n---\n\n${text}`;
    await writeFile(join(site, "src/content/blog/party.md"), post("Private party", true, "Bring cake."));
    await writeFile(join(site, "src/content/blog/hello.md"), post("Open house", false, "Everyone is welcome.\n\n## 2024 in review\n\nA good year.")
      .replace("draft:", 'author: "Ada Example"\ntags: ["Clay & kilns"]\ndraft:'));
    await rm(join(site, "src/pages/index.astro"));
    await writeFile(join(site, "src/pages/index.md"), `---\nlayout: ../layouts/BaseLayout.astro\ntitle: "Harbor Lane"\n---\n\n# Pots for every day`);
    // The home page of a blog whose old site has no page for it (`ImportHomePageTests.swift` has the same one).
    await writeFile(join(site, "src/pages/start.astro"), START);
    execFileSync(process.execPath, ["node_modules/astro/bin/astro.mjs", "build"], { cwd: site, stdio: "pipe" });

    const withOpenPost: string[] = [];
    for (const file of await readdir(join(site, "dist"), { recursive: true, withFileTypes: true })) {
      if (!file.isFile()) continue;
      const path = join(file.parentPath, file.name).slice(join(site, "dist").length + 1);
      const text = await readFile(join(site, "dist", path), "utf8");
      assert.doesNotMatch(path, /blog.party/, "the draft has a file");
      assert.doesNotMatch(text, /Private party|Bring cake|blog\/party/, `the draft is in ${path}`);
      if (/Open house|blog\/hello\b(?!-)/.test(text)) withOpenPost.push(path);
    }
    // The open post is in each of these, so the test looks at the right places.
    for (const path of ["blog/hello/index.html", "blog/index.html", "blog/rss.xml", "sitemap.xml", "mcp-search-index.json"]) {
      assert.ok(withOpenPost.includes(path), `the open post isn't in ${path}, only in ${withOpenPost.join(", ")}`);
    }

    const page = (path: string) => readFile(join(site, "dist", path), "utf8");
    const start = await page("start/index.html");
    assert.match(start, /<h1>Pots &amp; (\{|&#123;)co(\}|&#125;)<\/h1>/);
    assert.match(start, /<h2>Latest posts<\/h2>[\s\S]*href="\/blog\/hello\/"/);
    const open = await page("blog/hello/index.html");
    assert.match(open, /<span class="p-author h-card">Ada Example<\/span>/);
    assert.match(open, /<a class="p-category" href="\/tags\/clay-kilns\/">Clay &(amp|#38);? kilns<\/a>/);
    assert.match(open, /<h2 id="2024-in-review">/);
    assert.match(await page("tags/clay-kilns/index.html"), /href="\/blog\/hello\/"/);
    assert.match(await page("index.html"), /<title>Harbor Lane<\/title>[\s\S]*Pots for every day/);
    assert.deepEqual(validateDist(join(site, "dist")), []);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
