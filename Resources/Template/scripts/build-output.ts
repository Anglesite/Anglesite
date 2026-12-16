/**
 * Where a site's build put its files (EmDash slice 3a of
 * docs/specs/2026-12-16-emdash-cloudflare-config-decision.md).
 *
 * A site builds to one of three layouts:
 *
 * - **static**: a plain site, no adapter. Every public file is in `dist/`.
 * - **adapter-dist**: a server-rendered (EmDash) site on `@astrojs/cloudflare` 14. Public files in
 *   `dist/client/`, the Worker in `dist/server/` (main module `entry.mjs`, beside the
 *   `wrangler.json` the adapter generates).
 * - **build-output-v1**: a server-rendered site on `@astrojs/cloudflare` 15, which builds through
 *   `@cloudflare/vite-plugin` 2 into Cloudflare's Build Output v1 and writes no `dist/` at all.
 *   Public files in `.cloudflare/output/v1/workers/default/assets/`, the Worker in
 *   `.cloudflare/output/v1/workers/default/bundle/`, its main module named by
 *   `workers/default/worker.config.json`'s `manifest.mainModule`. The root
 *   `.cloudflare/output` is fixed by `@cloudflare/build-output-utils` and can't be configured.
 *   `cf deploy --prebuilt` deploys that directory as built.
 *
 * **The layout comes from the adapter the site has installed**, the one that built it, never
 * from which files look newest: the deploy gate scans the tree this names, so it must be the tree
 * the deploy uploads. Only a site with no adapter installed (a plain site, or one whose
 * dependencies aren't installed) falls back to the files on disk.
 *
 * Anything the other adapter's build writes (a site that moved from adapter 14 to 15 keeps its
 * old `dist/server/` and `dist/client/`) is reported as `staleLayout`. The build manifest integration removes them after each
 * build, and the deploy gate refuses a build that still has them, so a deploy never ships a tree
 * the gate didn't scan.
 *
 * The build manifest (`anglesite-build-manifest.ts`) sits beside the server build, never inside a
 * directory that is served or uploaded: `dist/anglesite-build.json` for adapter-dist,
 * `.cloudflare/anglesite-build.json` for build-output-v1 (outside `.cloudflare/output/`, which the
 * plugin empties on every build and `cf` reads as the deploy).
 */
import { existsSync, readFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export type BuildLayout = "static" | "adapter-dist" | "build-output-v1";
export type ServerLayout = Exclude<BuildLayout, "static">;

export interface BuildOutput {
  layout: BuildLayout;
  /** The public files, served as built. */
  publicDir: string;
  /** The Worker's directory, or `null` for a static site. */
  serverDir: string | null;
  /** The Worker's main module, or `null` for a static site. */
  serverEntry: string | null;
  /** Where the build manifest is, or `null` for a static site. */
  buildManifest: string | null;
  /** The other server layout, when files of it are on disk too; otherwise `null`. */
  staleLayout: ServerLayout | null;
}

/** The default Worker in Build Output v1, relative to the site root. */
export const BUILD_OUTPUT_V1_WORKER_DIR = ".cloudflare/output/v1/workers/default";
/** The build manifest's path for each server layout, relative to the site root. */
export const BUILD_MANIFEST_PATHS = {
  "adapter-dist": "dist/anglesite-build.json",
  "build-output-v1": ".cloudflare/anglesite-build.json",
} as const;

/**
 * Files only each server layout's build writes, relative to the site root. Bare `dist/server/` or
 * `dist/client/` directories don't count: a static site's own /server/ page builds to
 * `dist/server/index.html`.
 */
export const LAYOUT_MARKERS: Record<ServerLayout, readonly string[]> = {
  "adapter-dist": ["dist/server/entry.mjs", "dist/server/wrangler.json", BUILD_MANIFEST_PATHS["adapter-dist"]],
  "build-output-v1": [
    `${BUILD_OUTPUT_V1_WORKER_DIR}/worker.config.json`,
    ".cloudflare/output/v1/config.json",
    BUILD_MANIFEST_PATHS["build-output-v1"],
  ],
};

/** What each server layout's build writes, relative to the site root: removed when stale. */
export const LAYOUT_OUTPUTS: Record<ServerLayout, readonly string[]> = {
  "adapter-dist": ["dist/server", "dist/client", BUILD_MANIFEST_PATHS["adapter-dist"]],
  "build-output-v1": [".cloudflare/output", BUILD_MANIFEST_PATHS["build-output-v1"]],
};

/** The major version of `@astrojs/cloudflare` installed in `root`, or `null` when none is. */
export function installedAdapterMajor(root: string): number | null {
  let manifest: { version?: unknown };
  try {
    manifest = JSON.parse(readFileSync(join(root, "node_modules/@astrojs/cloudflare/package.json"), "utf8"));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return null;
    throw error;
  }
  const major = typeof manifest.version === "string" ? Number.parseInt(manifest.version, 10) : NaN;
  if (!Number.isInteger(major)) throw new Error("node_modules/@astrojs/cloudflare/package.json has no usable version");
  return major;
}

function marked(root: string, layout: ServerLayout): boolean {
  return LAYOUT_MARKERS[layout].some((path) => existsSync(join(root, path)));
}

/** Whether anything `layout`'s build writes is on disk: broader than its markers, for stale files. */
function leftBehind(root: string, layout: ServerLayout): boolean {
  return LAYOUT_OUTPUTS[layout].some((path) => existsSync(join(root, path)));
}

/** The Build Output v1 Worker's main module name, `entry.mjs` when its config doesn't say. */
function v1MainModule(workerDir: string): string {
  try {
    const config = JSON.parse(readFileSync(join(workerDir, "worker.config.json"), "utf8"));
    const main = config?.manifest?.mainModule;
    if (typeof main === "string" && main.length > 0 && !main.includes("..")) return main;
  } catch {
    // Missing or unreadable: the deploy scan reports the absent entry itself.
  }
  return "entry.mjs";
}

function serverOutput(root: string, layout: ServerLayout, staleLayout: ServerLayout | null): BuildOutput {
  if (layout === "build-output-v1") {
    const worker = join(root, BUILD_OUTPUT_V1_WORKER_DIR);
    const serverDir = join(worker, "bundle");
    return {
      layout,
      publicDir: join(worker, "assets"),
      serverDir,
      serverEntry: join(serverDir, v1MainModule(worker)),
      buildManifest: join(root, BUILD_MANIFEST_PATHS[layout]),
      staleLayout,
    };
  }
  const serverDir = join(root, "dist", "server");
  return {
    layout,
    publicDir: join(root, "dist", "client"),
    serverDir,
    serverEntry: join(serverDir, "entry.mjs"),
    buildManifest: join(root, BUILD_MANIFEST_PATHS[layout]),
    staleLayout,
  };
}

/** The layout `root` builds to, and where its files are (see the header). */
export function resolveBuildOutput(root: string): BuildOutput {
  const major = installedAdapterMajor(root);
  if (major !== null) {
    const layout: ServerLayout = major >= 15 ? "build-output-v1" : "adapter-dist";
    const other: ServerLayout = layout === "adapter-dist" ? "build-output-v1" : "adapter-dist";
    return serverOutput(root, layout, leftBehind(root, other) ? other : null);
  }
  const dist = marked(root, "adapter-dist");
  const v1 = marked(root, "build-output-v1");
  // No adapter installed: go by the files. Both layouts on disk can't be told apart, so the
  // result names the other as stale and the deploy gate refuses the build.
  if (dist) return serverOutput(root, "adapter-dist", v1 ? "build-output-v1" : null);
  if (v1) return serverOutput(root, "build-output-v1", null);
  const publicDir = join(root, "dist");
  return { layout: "static", publicDir, serverDir: null, serverEntry: null, buildManifest: null, staleLayout: null };
}

/**
 * The public directory for a script's optional directory argument. With none, the build's own.
 * An EmDash site's package.json may pass `dist/client`, which adapter 15 no longer writes; on
 * that adapter it means the same thing.
 */
export function publicDirectoryFor(argument: string | undefined, root: string): string {
  const output = resolveBuildOutput(root);
  if (argument === undefined) return output.publicDir;
  if (argument === "dist/client" && output.layout === "build-output-v1") return output.publicDir;
  return argument;
}

// Run as `npx tsx scripts/build-output.ts`: prints the build's public directory, relative to the
// current directory, for commands that take it as an argument (`pagefind --site`).
if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  process.stdout.write((relative(process.cwd(), publicDirectoryFor(undefined, process.cwd())) || ".") + "\n");
}
