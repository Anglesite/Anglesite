// Resources/Template/src/lib/localization.build.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, cp, writeFile, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

function htmlLangOf(html: string): string | undefined {
  return html.match(/<html lang="([^"]*)"/)?.[1];
}

test("site language: the site default, a per-entry override and connected translations all reach the page", async () => {
  const fixtureDir = await mkdtemp(join(tmpdir(), "anglesite-lang-fixture-"));
  try {
    await cp(TEMPLATE_ROOT, fixtureDir, {
      recursive: true,
      filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)),
    });

    await writeFile(join(fixtureDir, ".site-config"), "LANG=fr-CA\n", "utf8");

    await writeFile(
      join(fixtureDir, "src/content/blog/lang-override.md"),
      '---\ntitle: "English post on a French site"\npubDate: 2026-01-01\nlang: en\n---\n\nBody.\n',
      "utf8",
    );
    await writeFile(
      join(fixtureDir, "src/content/notes/no-override.md"),
      "---\npublishDate: 2026-01-01\n---\n\nBody.\n",
      "utf8",
    );
    await writeFile(
      join(fixtureDir, "src/content/reviews/blank-override.md"),
      '---\nitemReviewed: "A Thing"\nrating: 5\npublishDate: 2026-01-01\nlang: ""\n---\n\nBody.\n',
      "utf8",
    );
    await writeFile(
      join(fixtureDir, "src/pages/plain-lang.md"),
      '---\nlayout: ../layouts/BaseLayout.astro\ntitle: "Plain Page With Override"\nlang: "de"\n---\n\nBody.\n',
      "utf8",
    );

    await writeFile(
      join(fixtureDir, "src/pages/shalom.md"),
      '---\nlayout: ../layouts/BaseLayout.astro\ntitle: "שלום"\nlang: "he"\n---\n\nשלום. `npm test;`\n\n```\nnpm test;\n```\n',
      "utf8",
    );

    // #2947: an .astro page can't state its language, so the connection to its translation does.
    await mkdir(join(fixtureDir, "src/pages/es"), { recursive: true });
    await writeFile(
      join(fixtureDir, "src/pages/es/hola.astro"),
      '---\nimport BaseLayout from "../../layouts/BaseLayout.astro";\n---\n<BaseLayout title="Hola"><h1>Hola</h1></BaseLayout>\n',
      "utf8",
    );
    // A translation that was added as a draft post: nothing of the site can show it before its Publish.
    await writeFile(
      join(fixtureDir, "src/content/blog/lang-override-es.md"),
      '---\ntitle: "Borrador"\npubDate: 2026-01-01\ntags: [borrador]\nlang: es\ndraft: true\n---\n\nBorrador.\n',
      "utf8",
    );
    await writeFile(
      join(fixtureDir, "src/data/translations.json"),
      JSON.stringify({ groups: [[
        { path: "/", file: "src/pages/index.astro" },
        { path: "/plain-lang/", file: "src/pages/plain-lang.md" },
        { path: "/es/hola/", file: "src/pages/es/hola.astro", lang: "es" },
      ], [
        { path: "/blog/lang-override/", file: "src/content/blog/lang-override.md" },
        { path: "/blog/lang-override-es/", file: "src/content/blog/lang-override-es.md" },
      ]] }),
      "utf8",
    );

    execFileSync("npm", ["install", "--no-audit", "--no-fund", "--prefer-offline"], {
      cwd: fixtureDir,
      stdio: "inherit",
    });
    execFileSync("npx", ["astro", "build"], { cwd: fixtureDir, stdio: "inherit" });

    {
      const html = await readFile(join(fixtureDir, "dist/index.html"), "utf8");
      assert.equal(htmlLangOf(html), "fr-CA", "the homepage must render the site default LANG");
    }
    {
      const html = await readFile(join(fixtureDir, "dist/blog/lang-override/index.html"), "utf8");
      assert.equal(htmlLangOf(html), "en", "a blog post with an explicit lang override must render that language");
    }
    {
      const html = await readFile(join(fixtureDir, "dist/notes/no-override/index.html"), "utf8");
      assert.equal(htmlLangOf(html), "fr-CA", "a note with no lang frontmatter key must inherit the site default");
    }
    {
      const html = await readFile(join(fixtureDir, "dist/reviews/blank-override/index.html"), "utf8");
      assert.equal(
        htmlLangOf(html), "fr-CA",
        'an explicit empty-string lang override must inherit the site default, not render lang=""',
      );
    }
    {
      const html = await readFile(join(fixtureDir, "dist/plain-lang/index.html"), "utf8");
      assert.equal(
        htmlLangOf(html), "de",
        "a plain Markdown page using the layout: frontmatter mechanism must render its lang override " +
          "(frontmatter is passed as Astro.props.frontmatter, not spread at the top level)",
      );
      assert.match(html, /<html lang="de">/, "a page that goes from left to right needs no dir");
    }
    {
      const html = await readFile(join(fixtureDir, "dist/shalom/index.html"), "utf8");
      assert.match(html, /<html lang="he" dir="rtl">/, "a page in Hebrew must go from right to left");
      const files = [...html.matchAll(/<link rel="stylesheet" href="(\/[^"]+\.css)"/g)].map((link) => link[1]);
      const css = [html, ...await Promise.all(files.map((file) => readFile(join(fixtureDir, "dist", file), "utf8")))].join("\n");
      assert.match(
        css, /\[dir="?rtl"?\] :is\(pre, ?code, ?kbd, ?samp\) ?\{\s*direction: ?ltr;\s*unicode-bidi: ?isolate/,
        "code on a page in Hebrew must still go from left to right",
      );
    }
    {
      const alternates = [
        ["fr-CA", "https://example.com/"], ["de", "https://example.com/plain-lang/"],
        ["es", "https://example.com/es/hola/"], ["x-default", "https://example.com/"],
      ];
      for (const page of ["index.html", "plain-lang/index.html", "es/hola/index.html"]) {
        const html = await readFile(join(fixtureDir, "dist", page), "utf8");
        const links = [...html.matchAll(/<link rel="alternate" hreflang="([^"]+)" href="([^"]+)"/g)].map((link) => link.slice(1));
        assert.deepEqual(links, alternates, `${page} must have the links of its whole group, itself included`);
        assert.equal(html.match(/<nav class="language-links"/g)?.length, 1, `${page} must show its languages once`);
        assert.equal(html.match(/<a [^>]*aria-current="page"[^>]*>(Français|Deutsch|Español)<\/a>/g)?.length, 1, page);
      }
      const spanish = await readFile(join(fixtureDir, "dist/es/hola/index.html"), "utf8");
      assert.equal(htmlLangOf(spanish), "es", "the connection must give an .astro page its language");
      const other = await readFile(join(fixtureDir, "dist/blog/lang-override/index.html"), "utf8");
      assert.equal(/<link [^>]*hreflang=|<nav class="language-links"/.test(other), false, "a page whose only translation is a draft must have no language links");
      const sitemap = await readFile(join(fixtureDir, "dist/sitemap.xml"), "utf8");
      assert.equal(sitemap.match(/<xhtml:link /g)?.length, 12, "the site map must have the four links of each of the three pages");
    }
    for (const file of await readdir(join(fixtureDir, "dist"), { recursive: true, withFileTypes: true })) {
      const path = join(file.parentPath, file.name);
      assert.doesNotMatch(path, /lang-override-es|borrador/i, "a draft must have no page, feed or tag");
      if (file.isFile()) assert.doesNotMatch(await readFile(path, "latin1"), /lang-override-es|borrador/i, `${path} must not name a draft`);
    }
  } finally {
    await rm(fixtureDir, { recursive: true, force: true });
  }
});
