// Makes the app's list of CSS properties from the data of the W3C. cli.mjs writes the file.
import { singleValues } from "./grammar.mjs";

/**
 * Types that webref has from a draft, where browsers have another one.
 * `<paint>` in fill-stroke-3 has no color. This is https://www.w3.org/TR/SVG2/painting.html#SpecifyingPaint.
 */
export const TYPES = { paint: "none | <color> | <url> [ none | <color> ]? | context-fill | context-stroke" };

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
 * - `standard`: in all current browsers, and either in the CSS Snapshot or there for 30 months (Baseline
 *   "widely available").
 * - `new`: in all current browsers, but not for that long.
 * - `draft`: the rest. The Snapshot has properties that no browser knows, such as `voice-family`, and
 *   old ones that have a better property now, such as `clip`.
 */
export function levelOf(name, snapshot, baseline) {
  const status = baseline.get(name);
  if (status === "high" || (status === "low" && snapshot.has(name))) return "standard";
  return status === "low" ? "new" : "draft";
}

export function buildCatalog({ css, features, snapshot, modules }) {
  const inSnapshot = new Set(snapshot.properties);
  const baseline = baselineStatuses(features);
  const types = new Map([...css.types.map((type) => [type.name, type.syntax]), ...Object.entries(TYPES)]);
  const syntaxes = new Map(css.properties.map((property) => [property.name, property.syntax]));
  const byName = new Map(css.properties.map((property) => [property.name, property]));
  // For a shorthand, webref says "see individual properties".
  const isInherited = ({ inherited, longhands }) =>
    /^see individual/i.test(inherited ?? "")
      ? Boolean(longhands?.length) && longhands.every((longhand) => isInherited(byName.get(longhand) ?? {}))
      : /^yes/i.test(inherited ?? "");
  const definitionOf = (kind, name) => (kind === "type" ? types : syntaxes).get(name);

  const properties = css.properties
    .toSorted((a, b) => (a.name < b.name ? -1 : 1))
    .map((property) => {
      const { name, href, syntax, initial, longhands, legacyAliasOf } = property;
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
        // Some have a sentence here. A test finds the next one.
        ...(initial && !/^(see individual|not defined|depends on|n\/a|TBD)/i.test(initial) ? { initial } : {}),
        ...(isInherited(property) ? { inherited: true } : {}),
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
