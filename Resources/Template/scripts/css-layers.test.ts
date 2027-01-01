// Run: npx tsx --test scripts/css-layers.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import cssLayers, { inBlockLayer, LAYER_ORDER } from "./css-layers.ts";

const styles = join(dirname(fileURLToPath(import.meta.url)), "../src/styles/global.css");
const style = (path: string) => `${path}?astro&type=style&index=0&lang.css`;

test("a part of the page is in the block layer, and the owner's rule for one element is in none", () => {
  assert.equal(
    inBlockLayer(`
.card { color: red; }
/* } */ .card::after { content: "}"; }
.ang-1a2b3c[data-astro-cid-x] { color: blue; }
@media (width > 1px) { .ang-1a2b3c { color: navy } }
@media (width > 1px) { .card { top: 0 } }
.ang-banner { top: 0 }`),
    `${LAYER_ORDER}
@layer block {
.card { color: red; }
/* } */ .card::after { content: "}"; }
}
.ang-1a2b3c[data-astro-cid-x] { color: blue; }
@media (width > 1px) { .ang-1a2b3c { color: navy } }
@layer block {
@media (width > 1px) { .card { top: 0 } }
.ang-banner { top: 0 }
}`);
});

test("a rule that names its layer stays as it is, and so does an import", () => {
  assert.equal(
    inBlockLayer(`@import "./a.css"; @layer utility { .center { text-align: center } } .a { top: 0 }`),
    `${LAYER_ORDER}\n@import "./a.css";\n@layer utility { .center { text-align: center } }\n@layer block {\n.a { top: 0 }\n}`);
});

test("only the .astro files of a site with layers change", () => {
  const root = mkdtempSync(join(tmpdir(), "anglesite-layers-"));
  try {
    mkdirSync(join(root, "src/styles"), { recursive: true });
    const plugin = cssLayers();
    plugin.configResolved({ root });
    const change = (id: string) => plugin.transform(".a{}", id)?.code;

    // No stylesheet, and a site from before the layers.
    assert.equal(change(style(`${root}/src/components/A.astro`)), undefined);
    writeFileSync(join(root, "src/styles/global.css"), `/* ${LAYER_ORDER} */\n:root {}`);
    assert.equal(change(style(`${root}/src/components/A.astro`)), undefined);

    writeFileSync(join(root, "src/styles/global.css"), readFileSync(styles));
    assert.match(change(style(`${root}/src/components/A.astro`))!, /@layer block \{\n\.a\{\}\n\}$/);
    assert.equal(change(`${root}/src/styles/global.css`), undefined);
    assert.equal(change(`${root}/src/components/A.astro?astro&type=script&index=0&lang.ts`), undefined);
    assert.equal(change(style(`${root}/node_modules/b/B.astro`)), undefined);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
