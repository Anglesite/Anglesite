// Build-level test for Global Privacy Control (`privacy-signal.ts`): a real build of a site with the
// analytics that the app adds must hold every analytics tag back, and serve the script that starts
// them. The layout is changed here as the app changes it (`WebsiteAnalyticsAsset`,
// `IntegrationCatalog.tracking`).
import test from "node:test";
import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { pageElements } from "./html-tree.ts";

const TEMPLATE_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const EXCLUDED = /(^|\/)(node_modules|dist|\.astro|\.cloudflare)(\/|$)/;

test("a built site holds its analytics back and serves the script that starts them", async () => {
  const site = await mkdtemp(join(tmpdir(), "anglesite-privacy-signal-"));
  try {
    await cp(TEMPLATE_ROOT, site, { recursive: true, filter: (src) => !EXCLUDED.test(src.slice(TEMPLATE_ROOT.length)) });
    await symlink(join(TEMPLATE_ROOT, "node_modules"), join(site, "node_modules"));
    await cp(join(site, "integrations/components/TrackingScript.astro"), join(site, "src/components/TrackingScript.astro"));
    const layoutPath = join(site, "src/layouts/BaseLayout.astro");
    const layout = await readFile(layoutPath, "utf8");
    await writeFile(layoutPath, layout
      .replace("// anglesite:imports", 'import TrackingScript from "../components/TrackingScript.astro";\n// anglesite:imports')
      .replace("    <!-- anglesite:head-end -->", '<TrackingScript provider="ga4" measurementId="G-TEST" />\n    <!-- anglesite:head-end -->')
      .replace("  </head>", `<!-- anglesite:analytics-start -->
<script defer src="https://static.cloudflareinsights.com/beacon.min.js" data-cf-beacon='{"token":"t"}'></script>
<!-- anglesite:custom-analytics-start -->
<script async src="https://ads.example/pixel.js"></script>
<!-- anglesite:custom-analytics-end -->
<!-- anglesite:analytics-end -->
  </head>`));
    execFileSync("npx", ["astro", "build"], { cwd: site, stdio: "inherit" });

    for (const page of ["index.html", "blog/index.html"]) {
      const html = await readFile(join(site, "dist", page), "utf8");
      for (const src of ["static.cloudflareinsights.com/beacon.min.js", "ads.example/pixel.js", "googletagmanager.com/gtag/js", "/scripts/ga4.js"]) {
        const tag = pageElements(html).find((element) => element.tag === "script" && element.attributes.get("src")?.includes(src));
        assert.equal(tag?.attributes.get("type"), "text/plain", `${page}: ${src}`);
        assert.ok(tag?.attributes.has("data-privacy-signal"), `${page}: ${src}`);
      }
      assert.match(html, /<script src="\/x\/privacy-signal\.js"><\/script><\/body>/, page);
    }
    assert.match(await readFile(join(site, "dist/x/privacy-signal.js"), "utf8"), /globalPrivacyControl/);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});
