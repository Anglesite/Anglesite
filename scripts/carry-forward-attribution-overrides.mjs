#!/usr/bin/env node
// Carries license overrides forward to new versions of packages that ship no license file.
// Usage: node carry-forward-attribution-overrides.mjs <overrides.json> <node_modules-root>...
//
// generate-npm-attributions.mjs fails on any package with neither a license file nor an
// override keyed `name@version`. Packages like workerd, miniflare and wrangler ship no license
// file, so every version bump needs a new override. This script adds one only when:
//   - an override already exists for an earlier version of the same package, and
//   - the new version's package.json `license` field is identical to the one the npm registry
//     reports for that earlier version.
// It copies the earlier entry unchanged. Anything else stays unresolved, so the generator still
// fails loudly and a person writes the override. The Dependabot attributions workflow lists every
// carried entry in its commit message, where the reviewer confirms it before merge
// (docs/superpowers/specs/2026-07-31-oss-attributions-design.md ▸ "Overrides and failure mode").
import { readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { basename } from "node:path";
import { collectPackages, findLicenseText, loadOverrides } from "./generate-npm-attributions.mjs";

/** Normalizes a package.json license declaration (`license` or legacy `licenses`) for comparison. */
export function licenseDeclaration(pkg) {
  return JSON.stringify(pkg?.license ?? pkg?.licenses ?? null);
}

/** The override key for the highest earlier version of `name`, or null. */
export function latestPriorOverrideKey(overrides, name, version) {
  const prefix = `${name}@`;
  const versions = Object.keys(overrides)
    .filter((key) => key.startsWith(prefix))
    .map((key) => key.slice(prefix.length))
    .filter((v) => v !== version && !v.includes("@"))
    .sort((a, b) => a.localeCompare(b, "en", { numeric: true }));
  return versions.length ? `${prefix}${versions[versions.length - 1]}` : null;
}

/**
 * Decides which missing overrides can be carried forward.
 * `packages` is collectPackages' map; `priorPackageJSON(key)` returns the registry's package.json
 * fields for an earlier `name@version` (or null if it can't be fetched).
 */
export function planCarryForward(packages, overrides, priorPackageJSON, hasLicenseFile = findLicenseText) {
  const carried = [];
  const unresolved = [];
  for (const [key, { dir, pkg }] of packages) {
    if (overrides[key] || overrides[pkg.name] || hasLicenseFile(dir)) continue;
    const prior = latestPriorOverrideKey(overrides, pkg.name, pkg.version);
    if (!prior) {
      unresolved.push({ key, reason: "no override for an earlier version" });
      continue;
    }
    const priorPkg = priorPackageJSON(prior);
    if (!priorPkg) {
      unresolved.push({ key, reason: `could not read ${prior} from the registry` });
      continue;
    }
    const was = licenseDeclaration(priorPkg);
    const now = licenseDeclaration(pkg);
    if (was !== now) {
      unresolved.push({ key, reason: `license changed from ${was} (${prior}) to ${now}` });
      continue;
    }
    carried.push({ key, from: prior, license: now });
  }
  return { carried, unresolved };
}

function registryPackageJSON(key) {
  try {
    const out = execFileSync("npm", ["view", key, "license", "licenses", "--json"], { encoding: "utf8" });
    const parsed = out.trim() ? JSON.parse(out) : {};
    // `npm view` prints a bare value when only one of the requested fields exists.
    return typeof parsed === "object" && parsed !== null && !Array.isArray(parsed)
      ? parsed
      : { license: parsed };
  } catch {
    return null;
  }
}

/** Serializes like the committed file: two-space JSON, non-ASCII escaped, keys sorted. */
export function serializeOverrides(overrides) {
  const sorted = Object.fromEntries(Object.keys(overrides).sort().map((k) => [k, overrides[k]]));
  return JSON.stringify(sorted, null, 2)
    .replace(/[\u007f-￿]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`) + "\n";
}

function main() {
  const [, , overridesPath, ...roots] = process.argv;
  if (!overridesPath || roots.length === 0) {
    console.error("usage: carry-forward-attribution-overrides.mjs <overrides.json> <node_modules-root>...");
    process.exit(2);
  }
  const overrides = loadOverrides(overridesPath);
  const packages = new Map();
  for (const root of roots) for (const [k, v] of collectPackages(root)) packages.set(k, v);

  const { carried, unresolved } = planCarryForward(packages, overrides, registryPackageJSON);
  for (const { key, from } of carried) overrides[key] = overrides[from];
  if (carried.length) writeFileSync(overridesPath, serializeOverrides(overrides));

  for (const { key, from, license } of carried) console.log(`carried ${from} -> ${key} (license ${license})`);
  for (const { key, reason } of unresolved) console.error(`unresolved ${key}: ${reason}`);
}

if (process.argv[1] && basename(process.argv[1]) === "carry-forward-attribution-overrides.mjs") {
  main();
}
