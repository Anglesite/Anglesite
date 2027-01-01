// Resources/Template/src/pages/_photos.build.test.ts
//
// Build-level test for what the pages say an image of a photo or an album shows: the owner's words,
// and no `alt` at all where there are none, which the accessibility audit then finds.
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { validateImageAlt } from "../../scripts/a11y-validate.ts";

// Resources/Template/ — two `..` up from src/pages/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

test("photos and albums say what their images show, and the audit finds those that don't", async () => {
  const site = await mkdtemp(join(tmpdir(), "anglesite-photos-fixture-"));
  try {
    await cp(TEMPLATE_ROOT, site, { recursive: true, filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)) });
    // A folder of its own, with a link to each package: Astro keeps its content cache in there.
    await mkdir(join(site, "node_modules"));
    for (const name of await readdir(join(TEMPLATE_ROOT, "node_modules"))) {
      if (name !== ".astro" && name !== ".vite") await symlink(join(TEMPLATE_ROOT, "node_modules", name), join(site, "node_modules", name));
    }
    const write = async (path: string, fields: string) => {
      const file = join(site, "src/content", path);
      await mkdir(dirname(file), { recursive: true });
      await writeFile(file, `---\n${fields}\npublishDate: 2026-02-04\n---\n`);
    };
    await write("photos/barn.md", 'image: "/images/barn.jpg"\nimageAlt: "A red barn in snow"\ncaption: "Home"');
    await write("photos/captioned.md", 'image: "/images/b.jpg"\ncaption: "Dusk"');
    await write("photos/bare.md", 'image: "/images/c.jpg"\nimageAlt: ""');
    await write("albums/trip.md", 'title: "Trip"\nimages: ["/images/1.jpg", "/images/2.jpg", "/images/3.jpg"]\nimageAlts: ["", "A lake"]');
    await write("bookmarks/card.md", 'bookmarkOf: "https://example.net/"\ntitle: "Card"\nimage: "/images/card.jpg"');
    await write("bookmarks/untitled.md", 'bookmarkOf: "https://example.org/"\nimage: "/images/untitled.jpg"');
    execFileSync(process.execPath, ["node_modules/astro/bin/astro.mjs", "build"], { cwd: site, stdio: "pipe" });

    const images = async (path: string) => {
      const html = await readFile(join(site, "dist", path, "index.html"), "utf8");
      return [...html.matchAll(/<img\b[^>]*class="u-photo"[^>]*>/g)].map(([tag]) => tag);
    };
    const alts = async (path: string) =>
      (await images(path)).map((tag) => tag.match(/\salt="([^"]*)"/)?.[1] ?? (/\salt\b/.test(tag) ? "" : "none"));
    assert.deepEqual(await alts("photos/barn"), ["A red barn in snow"]);
    assert.deepEqual(await alts("photos/captioned"), ["Dusk"]);
    assert.deepEqual(await alts("photos/bare"), ["none"]);
    assert.deepEqual(await alts("albums/trip"), ["none", "A lake", "none"]);
    // The picture on a link is the other site's, and the link has a title.
    assert.deepEqual(await alts("bookmarks/card"), [""]);
    assert.deepEqual(await alts("bookmarks/untitled"), [""]);
    assert.deepEqual(await alts("bookmarks"), ["", ""]);
    const inList = await alts("photos");
    for (const words of ["A red barn in snow", "Dusk", "none"]) assert.ok(inList.includes(words), words);

    assert.equal(validateImageAlt((await images("photos/barn")).join("")).length, 0);
    assert.equal(validateImageAlt((await images("albums/trip")).join("")).length, 2);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
