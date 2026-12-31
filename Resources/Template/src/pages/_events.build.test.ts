// Resources/Template/src/pages/_events.build.test.ts
//
// Build-level test for the events list and the visit block: a real `astro build` puts the coming
// events before the past ones, says each time in the site's time zone, leaves a draft out, and
// shows the business details of the About page. A site with nothing filled in says one short true
// line. Order, times and details are covered in `src/lib/events.test.ts` and `visit.test.ts`.
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { mf2 } from "microformats-parser";

// Resources/Template/ — two `..` up from src/pages/
const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

test("events and business details build for visitors, with nothing made up", async () => {
  const site = await mkdtemp(join(tmpdir(), "anglesite-events-fixture-"));
  const page = (path: string) => readFile(join(site, "dist", path), "utf8");
  const build = () => execFileSync(process.execPath, ["node_modules/astro/bin/astro.mjs", "build"], { cwd: site, stdio: "pipe" });
  try {
    await cp(TEMPLATE_ROOT, site, { recursive: true, filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)) });
    // A folder of its own, with a link to each package: Astro keeps its content cache in there.
    await mkdir(join(site, "node_modules"));
    for (const name of await readdir(join(TEMPLATE_ROOT, "node_modules"))) {
      if (name !== ".astro" && name !== ".vite") await symlink(join(TEMPLATE_ROOT, "node_modules", name), join(site, "node_modules", name));
    }
    const events = join(site, "src/content/events");
    await rm(join(events, "hello-event.md"));
    await writeFile(join(events, "market.md"), '---\nname: "Market"\nstart: 2999-01-10T02:00:00.000Z\nend: 2999-01-10T04:00:00.000Z\nlocation: "Main hall"\n---\n\nCome by.\n');
    await writeFile(join(events, "old.md"), '---\nname: "Old fair"\nstart: 2020-01-10T02:00:00.000Z\n---\n');
    await writeFile(join(events, "fair.md"), '---\nname: "Fair"\nstart: 2999-02-10\n---\n');
    await writeFile(join(events, "secret.md"), '---\nname: "Secret party"\nstart: 2999-01-01T02:00:00.000Z\ndraft: true\n---\n');
    await writeFile(join(site, ".site-config"), "SITE_NAME=Test\nTIME_ZONE=America/Los_Angeles\n");
    await writeFile(join(site, "src/pages/visit.astro"), '---\nimport BaseLayout from "../layouts/BaseLayout.astro";\nimport VisitDetails from "../components/VisitDetails.astro";\n---\n<BaseLayout title="Visit" description="Hours and directions."><h1>Visit</h1><VisitDetails /></BaseLayout>\n');
    build();

    const list = await page("events/index.html");
    const found = mf2(list, { baseUrl: "https://example.com" }).items.filter(({ type }) => type?.includes("h-event"));
    assert.deepEqual(found.map(({ properties: p }) => [p.name, p.url, p.location]), [
      [["Market"], ["https://example.com/events/market/"], ["Main hall"]],
      [["Fair"], ["https://example.com/events/fair/"], undefined],
      [["Old fair"], ["https://example.com/events/old/"], undefined],
    ]);
    for (const html of [list, await page("events/market/index.html")]) {
      assert.match(html, /9, 2999 at 6:00 PM PST/);
      assert.match(html, />8:00 PM PST</);
    }
    assert.match(list, /PST<\/time> to <time/);
    const fair = await page("events/fair/index.html");
    assert.match(fair, /datetime="2999-02-10">[^<]*February 10, 2999</);
    assert.match(fair, /"startDate":"2999-02-10"/);
    assert.match(fair, /href="\/events\/">All events</);
    for (const path of ["events/index.html", "sitemap.xml"]) assert.doesNotMatch(await page(path), /secret/i);
    assert.match(await page("sitemap.xml"), /\/events\/</);

    assert.match(await page("visit/index.html"), /Our hours and address will be here soon\./);
    assert.doesNotMatch(await page("visit/index.html"), /Website Settings|Only you/);
    assert.doesNotMatch(await page("visit/index.html"), /LocalBusiness/);

    await mkdir(join(site, "src/data"), { recursive: true });
    await writeFile(join(site, "src/data/profile.json"), JSON.stringify({
      type: "businessProfile", name: "Juniper Table", streetAddress: "12 Example Street", hours: ["Saturday, 9 AM to 1 PM"],
    }));
    await rm(events, { recursive: true });
    build();
    const visit = await page("visit/index.html");
    assert.match(visit, /Saturday, 9 AM to 1 PM/);
    assert.match(visit, /href="https:\/\/maps\.apple\.com\/\?daddr=12%20Example%20Street"/);
    assert.doesNotMatch(visit, /here soon|Phone/);
    assert.match(visit, /"@type":"LocalBusiness","name":"Juniper Table"/);
    assert.match(visit, /"openingHours":\["Sa 09:00-13:00"\]/);
    const empty = await page("events/index.html");
    assert.match(empty, /Nothing is planned right now\./);
    assert.doesNotMatch(empty, /src\/content|Collections|Past events/);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
