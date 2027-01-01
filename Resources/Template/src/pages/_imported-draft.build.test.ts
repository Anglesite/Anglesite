// Resources/Template/src/pages/_imported-draft.build.test.ts
//
// Build-level test for a post that had a password on the site it was imported from. The app writes it
// as a draft (`ImportPasswordTests.swift` has the same file), so a real `astro build` must put nothing
// of it in the published site: no page, list, feed, sitemap or search entry. Pagefind reads the built
// pages, so it can't find it either. Such a page isn't imported, because a page can't be a draft.
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

// Resources/Template/ — two `..` up from src/pages/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

test("an imported post that had a password is nowhere in the published site", async () => {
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
    await writeFile(join(site, "src/content/blog/hello.md"), post("Open house", false, "Everyone is welcome."));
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
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
