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
 * The build manifest (`anglesite-build-manifest.ts`) sits beside the server build, never inside a
 * directory that is served or uploaded: `dist/anglesite-build.json` for adapter-dist,
 * `.cloudflare/anglesite-build.json` for build-output-v1 (outside `.cloudflare/output/`, which the
 * plugin empties on every build and `cf` reads as the deploy).
 *
 * A site that moved from adapter 14 to 15 can still hold the other layout's files from an earlier
 * build, since neither build removes the other's. When both are present, the one whose marker
 * file was written last is this build's.
 */
import { readFileSync, statSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export type BuildLayout = "static" | "adapter-dist" | "build-output-v1";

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
}

/** The default Worker in Build Output v1, relative to the site root. */
export const BUILD_OUTPUT_V1_WORKER_DIR = ".cloudflare/output/v1/workers/default";
/** The build manifest's path for each server layout, relative to the site root. */
export const BUILD_MANIFEST_PATHS = {
  "adapter-dist": "dist/anglesite-build.json",
  "build-output-v1": ".cloudflare/anglesite-build.json",
} as const;

function modifiedAt(path: string): number | null {
  try {
    return statSync(path).mtimeMs;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return null;
    throw error;
  }
}

/** The newest modification time among `paths`, or `null` when none exists. */
function newest(paths: string[]): number | null {
  const times = paths.map(modifiedAt).filter((t): t is number => t !== null);
  return times.length === 0 ? null : Math.max(...times);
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

/** The layout `root`'s last build used, and where its files are. */
export function resolveBuildOutput(root: string): BuildOutput {
  const dist = join(root, "dist");
  const v1Worker = join(root, BUILD_OUTPUT_V1_WORKER_DIR);
  // Any file only a server build writes marks its layout, so a renamed or missing Worker entry
  // can't drop the build back to static mode. Bare dist/server/ or dist/client/ directories don't
  // count: a static site's own /server/ page builds to dist/server/index.html.
  const distMarked = newest([
    join(dist, "server", "entry.mjs"),
    join(dist, "server", "wrangler.json"),
    join(root, BUILD_MANIFEST_PATHS["adapter-dist"]),
  ]);
  const v1Marked = newest([
    join(v1Worker, "worker.config.json"),
    join(root, ".cloudflare/output/v1/config.json"),
    join(root, BUILD_MANIFEST_PATHS["build-output-v1"]),
  ]);
  if (v1Marked !== null && (distMarked === null || v1Marked >= distMarked)) {
    const serverDir = join(v1Worker, "bundle");
    return {
      layout: "build-output-v1",
      publicDir: join(v1Worker, "assets"),
      serverDir,
      serverEntry: join(serverDir, v1MainModule(v1Worker)),
      buildManifest: join(root, BUILD_MANIFEST_PATHS["build-output-v1"]),
    };
  }
  if (distMarked !== null) {
    const serverDir = join(dist, "server");
    return {
      layout: "adapter-dist",
      publicDir: join(dist, "client"),
      serverDir,
      serverEntry: join(serverDir, "entry.mjs"),
      buildManifest: join(root, BUILD_MANIFEST_PATHS["adapter-dist"]),
    };
  }
  return { layout: "static", publicDir: dist, serverDir: null, serverEntry: null, buildManifest: null };
}

/** The public directory of `root`'s last build, for scripts that take one as their argument. */
export function publicDirectory(root: string): string {
  return resolveBuildOutput(root).publicDir;
}

// Run as `npx tsx scripts/build-output.ts`: prints the last build's public directory, relative to
// the current directory, for commands that take it as an argument (`pagefind --site`).
if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  process.stdout.write((relative(process.cwd(), publicDirectory(process.cwd())) || ".") + "\n");
}
