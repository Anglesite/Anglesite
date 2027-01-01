#!/usr/bin/env node
// Makes Resources/CSSProperties/properties.json, the app's list of CSS properties.
//
//   npm run generate   writes the file
//   npm run check      fails when the file is not what the script makes (CI)
import { readFileSync, writeFileSync } from "node:fs";
import { buildCatalog, serialize } from "./generate.mjs";

const OUTPUT = new URL("../../Resources/CSSProperties/properties.json", import.meta.url);
const json = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), "utf8"));

const text = serialize(
  buildCatalog({
    css: json("node_modules/@webref/css/css.json"),
    features: json("node_modules/web-features/data.json").features,
    snapshot: json("snapshot.json"),
    modules: json("modules.json"),
  }),
);
if (process.argv.includes("--check")) {
  if (readFileSync(OUTPUT, "utf8") !== text) {
    console.error("Resources/CSSProperties/properties.json is stale. Run `npm run generate` in JS/css-properties and commit the file.");
    process.exit(1);
  }
} else {
  writeFileSync(OUTPUT, text);
}
