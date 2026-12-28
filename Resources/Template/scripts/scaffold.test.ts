// Run: npx tsx --test scripts/scaffold.test.ts
//
// Hermetic guard for scaffold.sh's rsync exclude list: packs/, scaffold
// infrastructure, and gitignored build output (dist/, .astro/, .cloudflare/,
// reports/ — #1955) must never ship inside a scaffolded site.
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const realScaffold = join(dirname(fileURLToPath(import.meta.url)), "scaffold.sh");

test("scaffold.sh copies the site tree but excludes packs/, scaffold infrastructure, and build output", () => {
  const base = mkdtempSync(join(tmpdir(), "anglesite-scaffold-test-"));
  try {
    const template = join(base, "template");
    mkdirSync(join(template, "scripts"), { recursive: true });
    mkdirSync(join(template, "src", "pages"), { recursive: true });
    mkdirSync(join(template, "packs", "demo", "src"), { recursive: true });
    copyFileSync(realScaffold, join(template, "scripts", "scaffold.sh"));
    writeFileSync(join(template, "scripts", "themes.json"), "[]");
    writeFileSync(join(template, "scripts", "check-pack.ts"), "export {};");
    writeFileSync(join(template, "scripts", "build-packs.sh"), "#!/usr/bin/env zsh\n");
    writeFileSync(join(template, "src", "pages", "index.astro"), "<h1>Welcome</h1>");
    writeFileSync(join(template, "packs", "demo", "src", "x.css"), ":root {}");
    for (const dir of ["looks", join("public", "fonts")]) {
      mkdirSync(join(template, dir), { recursive: true });
      writeFileSync(join(template, dir, "demo"), "of one theme");
    }
    // Gitignored build output the template tree carries after a local `astro build` / `cf`
    // run. Nested dist/.prerender/ mirrors the exact path the #1955 CI failure tripped on.
    for (const dir of [join("dist", ".prerender", "chunks"), ".astro", ".cloudflare", "reports"]) {
      mkdirSync(join(template, dir), { recursive: true });
      writeFileSync(join(template, dir, "marker.txt"), "stale");
    }

    const target = join(base, "site");
    execFileSync("/bin/zsh", [join(template, "scripts", "scaffold.sh"), "--yes", target], { stdio: "pipe" });

    assert.ok(existsSync(join(target, "src", "pages", "index.astro")), "site tree copied");
    assert.ok(existsSync(join(target, ".site-config")), ".site-config written");
    assert.ok(!existsSync(join(target, "packs")), "packs/ must not ship in sites");
    assert.ok(!existsSync(join(target, "looks")), "the app copies the style file of the site's theme");
    assert.ok(!existsSync(join(target, "public", "fonts")), "the app copies the fonts of the site's theme");
    assert.ok(!existsSync(join(target, "scripts", "scaffold.sh")), "scaffold.sh excluded");
    assert.ok(!existsSync(join(target, "scripts", "themes.json")), "themes.json excluded");
    assert.ok(!existsSync(join(target, "scripts", "check-pack.ts")), "check-pack.ts excluded");
    assert.ok(!existsSync(join(target, "scripts", "build-packs.sh")), "build-packs.sh excluded");
    for (const dir of ["dist", ".astro", ".cloudflare", "reports"]) {
      assert.ok(!existsSync(join(target, dir)), `gitignored build output ${dir}/ must not ship in sites`);
    }
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});

test("a new site has four pages, one post, and a folder for each collection", () => {
  const base = mkdtempSync(join(tmpdir(), "anglesite-scaffold-test-"));
  try {
    const target = join(base, "site");
    execFileSync("/bin/zsh", [realScaffold, "--yes", target], { stdio: "pipe" });

    const pages = readdirSync(join(target, "src", "pages"), { recursive: true, encoding: "utf8" })
      .filter((path) => /\.(astro|md)$/.test(path) && !path.includes("["))
      .map((path) => path.replace(/\.\w+$/, ""))
      .sort();
    // The not-found page isn't one of the owner's pages.
    assert.deepEqual(pages, ["404", "about", "blog/index", "index", "indiemark"]);

    const template = join(dirname(realScaffold), "..");
    const collections = readdirSync(join(target, "src", "content"));
    for (const collection of readdirSync(join(template, "src", "content"))) {
      assert.ok(collections.includes(collection), `${collection}/ keeps its folder`);
    }
    for (const collection of collections) {
      const expected = collection === "blog" ? ["make-this-site-yours.md"] : [".gitkeep"];
      assert.deepEqual(readdirSync(join(target, "src", "content", collection)), expected, collection);
    }
    assert.match(readFileSync(join(target, ".site-config"), "utf8"), /^PAGE_SETS=blog$/m);
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});
