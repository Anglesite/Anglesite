/**
 * The static-asset manifest a publish uploads: each served file's path with the hash and size
 * Cloudflare keys it by (#2213, slice 1 of
 * docs/specs/2026-12-01-going-back-to-an-earlier-published-version.md § Asset manifests).
 *
 * Cloudflare doesn't report a version's asset manifest, so going back to an earlier version
 * depends on the app keeping its own copy. The app runs this script in the site's container just
 * before `wrangler deploy` and records the result once Cloudflare has confirmed it holds every
 * file. Run it as:
 *
 *     npx tsx scripts/asset-manifest.ts [assets-directory]
 *
 * It prints `{"version":1,"directory":…,"manifest":{"/path":{"hash","size"}}}` to stdout. With no
 * argument, the directory is the one the build pointed wrangler at: `dist/server/wrangler.json`'s
 * `assets.directory` for a server-rendered (EmDash) site, otherwise `dist`.
 *
 * It reproduces wrangler's own manifest (`buildAssetManifest` in wrangler 4.169.0, the version
 * the template pins exactly). A hash is the first 32 hex characters of BLAKE3 over the file's
 * base64 contents followed by its extension, through the same `hash-wasm` wrangler bundles. The
 * files wrangler leaves out are left out here: `.assetsignore`, `_headers`, `_redirects`,
 * directories and whatever `.assetsignore` lists. `asset-manifest.test.ts` checks the result
 * against what the pinned wrangler actually sends.
 *
 * `.assetsignore` uses gitignore patterns, matched without regard to case. Only patterns that
 * name paths outright are supported: plain names, optionally anchored with a leading `/` or
 * limited to directories with a trailing `/`. The EmDash build writes exactly that kind
 * (`wrangler.json`, `.dev.vars`). Anything else (wildcards, `!`, escapes) exits with status 2
 * rather than guessing, and the app records no manifest for that publish.
 *
 * Exit status: 0 with the manifest on stdout; 2 when the manifest can't be reproduced faithfully
 * (the reason on stderr); 1 when wrangler itself would refuse the deploy (an oversized file, or a
 * Pages `_worker.js` with no `.assetsignore`).
 */
import { readFileSync, readdirSync, statSync } from "node:fs";
import { extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { createBLAKE3 } from "hash-wasm";

export interface AssetManifestEntry {
  hash: string;
  size: number;
}

export type AssetManifest = Record<string, AssetManifestEntry>;

export interface AssetManifestOutput {
  version: 1;
  /** The assets directory, as given or resolved, relative to the working directory where possible. */
  directory: string;
  manifest: AssetManifest;
}

/** wrangler's per-file limit (25 MiB). */
export const MAX_ASSET_SIZE = 26_214_400;

/** The file names wrangler always leaves out, at the top of the assets directory. */
const ALWAYS_IGNORED = ["/.assetsignore", "/_redirects", "/_headers"];

/** The manifest can't be reproduced the way wrangler would build it. */
export class UnsupportedAssetsError extends Error {
  override name = "UnsupportedAssetsError";
}

/** wrangler itself would refuse these assets, so there is nothing to record. */
export class InvalidAssetsError extends Error {
  override name = "InvalidAssetsError";
}

interface Pattern {
  /** Path segments, lowercased (wrangler's matcher ignores case). */
  segments: string[];
  /** Leading `/` or a `/` between segments: matched from the top of the assets directory only. */
  anchored: boolean;
  /** Trailing `/`: matches directories only. */
  directoryOnly: boolean;
}

/**
 * Parses `.assetsignore` lines (plus the patterns wrangler always adds) into matchers, or throws
 * `UnsupportedAssetsError` for a pattern this script doesn't reproduce.
 */
export function parseIgnorePatterns(lines: string[]): Pattern[] {
  const patterns: Pattern[] = [];
  for (const raw of lines) {
    if (raw.includes("\r")) throw new UnsupportedAssetsError(`.assetsignore has Windows line endings`);
    const line = raw.replace(/ +$/, "");
    if (line === "" || line.startsWith("#")) continue;
    if (/[*?[\]!\\]/.test(line)) {
      throw new UnsupportedAssetsError(`.assetsignore pattern ${JSON.stringify(raw)} uses wildcards, negation or escapes`);
    }
    const directoryOnly = line.endsWith("/");
    const body = directoryOnly ? line.slice(0, -1) : line;
    const anchored = body.includes("/");
    const segments = body.replace(/^\//, "").toLowerCase().split("/");
    if (segments.some((segment) => segment === "" || segment === "." || segment === "..")) {
      throw new UnsupportedAssetsError(`.assetsignore pattern ${JSON.stringify(raw)} isn't a plain path`);
    }
    patterns.push({ segments, anchored, directoryOnly });
  }
  return patterns;
}

/** True when `path` (relative, `/`-separated, a file) or any directory above it matches a pattern. */
export function isIgnored(path: string, patterns: Pattern[]): boolean {
  const parts = path.toLowerCase().split("/");
  // Each prefix of the path is checked: proper prefixes are directories, the whole path is a file.
  for (let end = 1; end <= parts.length; end++) {
    const isDirectory = end < parts.length;
    for (const pattern of patterns) {
      if (pattern.directoryOnly && !isDirectory) continue;
      const { segments } = pattern;
      if (pattern.anchored) {
        if (end === segments.length && segments.every((segment, i) => segment === parts[i])) return true;
      } else if (segments[0] === parts[end - 1]) {
        return true;
      }
    }
  }
  return false;
}

/** wrangler's manifest key: the path from the assets directory, `/`-separated, with a leading `/`. */
function manifestKey(relativePath: string): string {
  if (isAbsolute(relativePath)) throw new Error("Expected relative path");
  return "/" + relativePath.split(sep).join("/");
}

/** Builds the manifest for `directory` exactly as wrangler 4.169.0 would. */
export async function buildAssetManifest(directory: string): Promise<AssetManifest> {
  let assetsIgnore: string | undefined;
  try {
    assetsIgnore = readFileSync(join(directory, ".assetsignore"), "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }
  if (assetsIgnore?.includes("\u0000") || assetsIgnore?.includes("�")) {
    throw new InvalidAssetsError(".assetsignore must be UTF-8 with no null characters");
  }
  const patterns = parseIgnorePatterns([...ALWAYS_IGNORED, ...(assetsIgnore?.split("\n") ?? [])]);

  const hasher = await createBLAKE3();
  const manifest: AssetManifest = {};
  for (const relativePath of readdirSync(directory, { recursive: true, encoding: "utf8" })) {
    const key = manifestKey(relativePath);
    if (isIgnored(key.slice(1), patterns)) continue;
    const path = join(directory, relativePath);
    // `stat`, like wrangler, follows links: a link to a file is uploaded as that file. The
    // listing is Node's, as wrangler's is, so it treats a link to a directory the same way too.
    const stats = statSync(path);
    if (stats.isDirectory()) continue;
    if (assetsIgnore === undefined && relativePath.startsWith("_worker.js")) {
      throw new InvalidAssetsError(`a Pages ${relativePath} would be uploaded as an asset`);
    }
    if (stats.size > MAX_ASSET_SIZE) {
      throw new InvalidAssetsError(`${key} is ${stats.size} bytes, over the ${MAX_ASSET_SIZE}-byte limit`);
    }
    const hash = hasher
      .init()
      .update(readFileSync(path).toString("base64"))
      .update(extname(path).substring(1))
      .digest("hex")
      .slice(0, 32);
    manifest[key] = { hash, size: stats.size };
  }
  return Object.fromEntries(Object.entries(manifest).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

/** The assets directory wrangler deploys from in `siteRoot` (see the header). */
export function resolveAssetsDirectory(siteRoot: string): string {
  const serverConfig = join(siteRoot, "dist/server/wrangler.json");
  let config: { assets?: { directory?: string } } | undefined;
  try {
    config = JSON.parse(readFileSync(serverConfig, "utf8"));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }
  if (config === undefined) return join(siteRoot, "dist");
  const directory = config.assets?.directory;
  if (!directory) throw new UnsupportedAssetsError("dist/server/wrangler.json names no assets directory");
  return resolve(siteRoot, "dist/server", directory);
}

async function main(args: string[]): Promise<number> {
  try {
    const directory = args[0] ? resolve(args[0]) : resolveAssetsDirectory(process.cwd());
    const output: AssetManifestOutput = {
      version: 1,
      directory: relative(process.cwd(), directory) || ".",
      manifest: await buildAssetManifest(directory),
    };
    process.stdout.write(JSON.stringify(output) + "\n");
    return 0;
  } catch (error) {
    const unsupported = error instanceof UnsupportedAssetsError;
    console.error(`asset-manifest: ${unsupported ? "not recorded: " : ""}${(error as Error).message}`);
    return unsupported ? 2 : 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}
