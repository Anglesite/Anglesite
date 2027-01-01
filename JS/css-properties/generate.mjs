#!/usr/bin/env node
// Makes Resources/CSSProperties/properties.json, the app's list of CSS properties.
//
//   npm run generate   writes the file
//   npm run check      fails when the file is not what the script makes (CI)
import { readFileSync, writeFileSync } from "node:fs";
import { singleValues } from "./grammar.mjs";

const OUTPUT = new URL("../../Resources/CSSProperties/properties.json", import.meta.url);
const json = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), "utf8"));

/** The module that defines a property: `css-box` for `https://drafts.csswg.org/css-box-4/#propdef-padding`. */
export function moduleOf(href) {
  const url = new URL(href);
  if (/\/svgwg\/|^\/svg/.test(url.pathname) || url.hostname === "svgwg.org") return "svg";
  const page = url.pathname.split("/").findLast(Boolean) ?? url.hostname;
  return page.replace(/-\d+$/, "").toLowerCase();
}

/** The Baseline status of each property: `"high"`, `"low"` or `false`. */
export function baselineStatuses(features) {
  const statuses = new Map();
  for (const { status } of Object.values(features)) {
    for (const [key, { baseline }] of Object.entries(status?.by_compat_key ?? {})) {
      const name = /^css\.properties\.([a-z-]+)$/.exec(key)?.[1];
      if (name) statuses.set(name, baseline);
    }
  }
  return statuses;
}

/**
 * - `standard`: in the CSS Snapshot, or in all current browsers for 30 months (Baseline "widely available").
 * - `new`: in all current browsers, but not for that long.
 * - `draft`: the rest.
 */
export function levelOf(name, snapshot, baseline) {
  if (snapshot.has(name) || baseline.get(name) === "high") return "standard";
  return baseline.get(name) === "low" ? "new" : "draft";
}

export function buildCatalog({ css, features, snapshot, modules }) {
  const inSnapshot = new Set(snapshot.properties);
  const baseline = baselineStatuses(features);
  const types = new Map(css.types.map((type) => [type.name, type.syntax]));
  const syntaxes = new Map(css.properties.map((property) => [property.name, property.syntax]));
  const definitionOf = (kind, name) => (kind === "type" ? types : syntaxes).get(name);

  const properties = css.properties
    .toSorted((a, b) => (a.name < b.name ? -1 : 1))
    .map(({ name, href, syntax, initial, inherited, longhands, legacyAliasOf }) => {
      const module = moduleOf(href);
      if (!modules[module]) throw new Error(`modules.json has no title for "${module}", which defines ${name}. Add the title of ${href}`);
      if (legacyAliasOf) return { name, module, href, aliasOf: legacyAliasOf };
      const { keywords = [], kinds = [], min } = syntax ? singleValues(syntax, definitionOf) : {};
      return {
        name,
        module,
        href,
        level: levelOf(name, inSnapshot, baseline),
        ...(syntax ? { syntax } : {}),
        // Some shorthands have a sentence here, such as "see individual properties".
        ...(initial && !/^(see individual|not defined)/i.test(initial) ? { initial } : {}),
        ...(/^yes/i.test(inherited ?? "") ? { inherited: true } : {}),
        ...(longhands?.length ? { longhands } : {}),
        ...(keywords.length ? { keywords } : {}),
        ...(kinds.length ? { kinds } : {}),
        ...(min !== undefined ? { min } : {}),
      };
    });
  return { snapshot: snapshot.snapshot, modules, properties };
}

/** One property on each line, so that an update of the data has a diff that a person can read. */
export function serialize({ snapshot, modules, properties }) {
  const lines = (items) => items.map((item) => `    ${item}`).join(",\n");
  return `{
  "snapshot": ${JSON.stringify(snapshot)},
  "modules": {
${lines(Object.entries(modules).map(([id, title]) => `${JSON.stringify(id)}: ${JSON.stringify(title)}`))}
  },
  "properties": [
${lines(properties.map((property) => JSON.stringify(property)))}
  ]
}
`;
}

if (import.meta.main) {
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
}
