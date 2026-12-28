import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { glob, isEmptyCollectionMessage } from "./content-glob.ts";

/** Loads `src/content/<name>` of a site with these files, and gives what was logged and stored. */
async function load(files: string[], name = "notes") {
  const root = mkdtempSync(join(tmpdir(), "anglesite-content-glob-"));
  try {
    mkdirSync(join(root, "src", "content", "notes"), { recursive: true });
    for (const file of files) writeFileSync(join(root, "src", "content", "notes", file), "");
    const warnings: string[] = [];
    const entries = new Map<string, unknown>();
    let written = false;
    const store = {
      keys: () => [...entries.keys()],
      set: (entry: { id: string }) => { written = true; entries.set(entry.id, entry); return true; },
      delete: (id: string) => entries.delete(id),
      get: (id: string) => entries.get(id),
    };
    const loader = glob({ pattern: "**/*.md", base: `./src/content/${name}` });
    await loader.load({
      collection: name, store, meta: new Map(), parseData: async ({ data }: { data: unknown }) => data,
      logger: { warn: (message: string) => warnings.push(message), info() {}, error() {}, debug() {} },
      config: { root: pathToFileURL(`${root}/`), srcDir: pathToFileURL(`${root}/src/`) },
      generateDigest: () => "d", entryTypes: new Map(),
    } as unknown as Parameters<typeof loader.load>[0]);
    return { warnings, ids: store.keys(), written };
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("an empty collection, or one with no folder yet, is stored with no entries and no warning", async () => {
  assert.deepEqual(await load([".gitkeep"]), { warnings: [], ids: [], written: true });
  assert.deepEqual(await load([], "blogroll"), { warnings: [], ids: [], written: true });
});

test("Astro's other warnings still show", async () => {
  // No entry type is registered here, which is one of the loader's own complaints.
  const { warnings } = await load(["hello.md"]);
  assert.equal(warnings.length, 1);
  assert.match(warnings[0], /No entry type found for hello\.md/);
});

test("the messages that Astro's loader gives for an empty collection are the ones left out", () => {
  assert.ok(isEmptyCollectionMessage('No files found matching "**/*.md" in directory "src/content/notes"'));
  assert.ok(isEmptyCollectionMessage('The base directory "/site/src/content/blogroll/" does not exist.'));
  assert.ok(!isEmptyCollectionMessage("Duplicate id \"a\" found in b.md."));
});
