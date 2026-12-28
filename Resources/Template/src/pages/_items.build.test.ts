// Resources/Template/src/pages/_items.build.test.ts
//
// Build-level test for the `items` collection: a real `astro build` makes the list and a page per
// item with their h-product properties, leaves a draft out of the site and the sitemap, and says
// nothing about files or folders to visitors when there is no item. Order and descriptions are
// covered in `src/lib/items.test.ts`.
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { mf2 } from "microformats-parser";

// Resources/Template/ — two `..` up from src/pages/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

test("items build as a price list and a page each, without the drafts", async () => {
  const site = await mkdtemp(join(tmpdir(), "anglesite-items-fixture-"));
  const page = (path: string) => readFile(join(site, "dist", path), "utf8");
  const build = () => execFileSync(process.execPath, ["node_modules/astro/bin/astro.mjs", "build"], { cwd: site, stdio: "pipe" });
  try {
    await cp(TEMPLATE_ROOT, site, { recursive: true, filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)) });
    // A folder of its own, with a link to each package: Astro keeps its content cache in there.
    await mkdir(join(site, "node_modules"));
    for (const name of await readdir(join(TEMPLATE_ROOT, "node_modules"))) {
      if (name !== ".astro" && name !== ".vite") await symlink(join(TEMPLATE_ROOT, "node_modules", name), join(site, "node_modules", name));
    }
    const items = join(site, "src/content/items");
    await rm(join(items, "hello-item.md"));
    await writeFile(join(items, "soup.md"), '---\nname: "Soup"\nprice: "$6"\nsection: "Starters"\norder: 1\nimage: "/images/soup.jpg"\nimageAlt: "A bowl of soup"\n---\n\nMade with *fresh* tomatoes.\n');
    // As the app writes a new item: every text field is there, and empty.
    await writeFile(join(items, "bread.md"), '---\nname: "Bread"\nprice: ""\nsection: ""\nimage: ""\nimageAlt: ""\ndraft: false\n---\n');
    await writeFile(join(items, "secret.md"), '---\nname: "Secret stew"\nprice: "$99"\nsection: "Mains"\ndraft: true\n---\n');
    build();

    const products = mf2(await page("items/index.html"), { baseUrl: "https://example.com" }).items;
    assert.deepEqual(
      products.map(({ type, properties: p }) => [type, p.name, p.price, p.category, p.url]),
      [
        [["h-product"], ["Bread"], undefined, undefined, ["https://example.com/items/bread/"]],
        [["h-product"], ["Soup"], ["$6"], ["Starters"], ["https://example.com/items/soup/"]],
      ],
    );

    const soup = await page("items/soup/index.html");
    const [product] = mf2(soup, { baseUrl: "https://example.com" }).items;
    assert.deepEqual(product.properties.price, ["$6"]);
    assert.deepEqual(product.properties.url, ["https://example.com/items/soup/"]);
    assert.deepEqual(product.properties.photo, [{ alt: "A bowl of soup", value: "https://example.com/images/soup.jpg" }]);
    assert.match(soup, /<meta name="description" content="Made with fresh tomatoes\."/);
    assert.doesNotMatch(await page("items/bread/index.html"), /<img/);

    assert.ok(!existsSync(join(site, "dist/items/secret/index.html")));
    for (const path of ["items/index.html", "sitemap.xml"]) assert.doesNotMatch(await page(path), /secret|Mains/i);
    assert.match(await page("sitemap.xml"), /\/items\/soup\//);

    await rm(items, { recursive: true });
    build();
    const empty = await page("items/index.html");
    assert.match(empty, /There is nothing here yet\./);
    assert.doesNotMatch(empty, /src\/content|New Item/);

    // A site with no items has neither the pages nor any sign of them in the sitemap.
    await rm(join(site, "src/pages/items"), { recursive: true });
    build();
    assert.doesNotMatch(await page("sitemap.xml"), /\/items\//);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
