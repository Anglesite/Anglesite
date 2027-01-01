import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync } from "node:zlib";
import { prepareFormulasForSearch, prepareSearchOfFormulas } from "./formula-search.ts";

const ENERGY =
  '<math><semantics><mrow><mi>E</mi><mo>=</mo><mi>m</mi><msup><mi>c</mi><mn>2</mn></msup></mrow><annotation encoding="application/x-tex">E=mc^2</annotation></semantics></math>';

test("each annotation is left out once, and nothing else changes", () => {
  const prepared = prepareFormulasForSearch(`<p>${ENERGY}</p>`);
  assert.match(prepared, /<annotation data-pagefind-ignore encoding="application\/x-tex">E=mc\^2<\/annotation>/);
  assert.equal(prepareFormulasForSearch(prepared), prepared);
  assert.equal(prepareFormulasForSearch("<p>&lt;annotation> <annotation-x></p>"), "<p>&lt;annotation> <annotation-x></p>");
});

test("the site's search has the formula as a visitor sees it", (t) => {
  const dist = mkdtempSync(join(tmpdir(), "anglesite-formula-search-"));
  t.after(() => rmSync(dist, { recursive: true, force: true }));
  writeFileSync(join(dist, "index.html"), `<!doctype html><html lang="en"><head><title>A</title></head><body><main><p>So ${ENERGY} is right.</p></main></body></html>`);
  prepareSearchOfFormulas(dist);
  execFileSync("npx", ["pagefind", "--site", dist], { cwd: fileURLToPath(new URL("..", import.meta.url)), stdio: "pipe" });
  const fragments = join(dist, "pagefind/fragment");
  const fragment = gunzipSync(readFileSync(join(fragments, readdirSync(fragments)[0]))).toString("utf8");
  assert.match(fragment, /"content":"So E=mc2 is right\."/);
});
