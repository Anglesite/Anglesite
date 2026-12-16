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
 * argument, the directory is the one the build pointed the deploy at: Build Output v1's
 * `workers/default/assets` for an EmDash site on adapter 15 (`build-output.ts`; `cf` hashes its
 * assets the same way), `dist/server/wrangler.json`'s `assets.directory` for one on adapter 14,
 * otherwise `dist`.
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
 * (`wrangler.json`, `.dev.vars`). Anything else (wildcards, `!`, escapes, leading whitespace)
 * exits with status 2 rather than guessing, and the app records no manifest for that publish.
 *
 * Exit status:
 * - 0: the manifest is on stdout.
 * - 1: wrangler will refuse these assets, for one of the reasons it checks per file or in
 *   `.assetsignore` (a file over 25 MiB, a Pages `_worker.js` with no `.assetsignore`, an
 *   `.assetsignore` that isn't UTF-8 or contains a null character). The script doesn't check
 *   wrangler's limit on the number of files, which depends on the account's plan, so a deploy can
 *   still fail after a 0.
 * - 2: no manifest was recorded, for any other reason: a pattern it can't reproduce, no assets
 *   directory, an unreadable file, `hash-wasm` not installed (a site whose dependencies predate
 *   the script). The reason is on stderr.
 *
 * A caller treats any other status, or a crash, the same as 2.
 */
import { readFileSync, readdirSync, statSync } from "node:fs";
import { extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { resolveBuildOutput } from "./build-output.ts";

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

/** wrangler will refuse these assets, so there is nothing to record. */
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
    // wrangler's matcher drops trailing whitespace, which includes the `\r` of a CRLF line.
    const line = raw.replace(/\s+$/, "");
    if (line === "" || line.startsWith("#")) continue;
    if (/^\s/.test(line)) {
      throw new UnsupportedAssetsError(`.assetsignore pattern ${JSON.stringify(raw)} starts with whitespace`);
    }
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
  let bytes: Buffer | undefined;
  try {
    bytes = readFileSync(join(directory, ".assetsignore"));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }
  if (bytes) {
    // As wrangler reads it: strict UTF-8 (a malformed byte is an error, not U+FFFD), no NUL.
    try {
      assetsIgnore = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    } catch {
      throw new InvalidAssetsError(".assetsignore isn't UTF-8");
    }
    if (assetsIgnore.includes("\0")) throw new InvalidAssetsError(".assetsignore contains a null character");
  }
  const patterns = parseIgnorePatterns([...ALWAYS_IGNORED, ...(assetsIgnore?.split("\n") ?? [])]);

  // Loaded here rather than at the top, so a site without `hash-wasm` installed exits 2 ("not
  // recorded") from `main` instead of failing to load the script at all.
  const { createBLAKE3 } = await import("hash-wasm");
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
  const output = resolveBuildOutput(siteRoot);
  if (output.layout === "build-output-v1") return output.publicDir;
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
    if (error instanceof InvalidAssetsError) {
      console.error(`asset-manifest: wrangler will refuse these assets: ${error.message}`);
      return 1;
    }
    console.error(`asset-manifest: not recorded: ${(error as Error).message}`);
    return 2;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  void main(process.argv.slice(2)).then((code) => {
    process.exitCode = code;
  });
}
