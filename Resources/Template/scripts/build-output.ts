/**
 * Where a site's build put its files (EmDash slice 3a of
 * docs/specs/2026-12-16-emdash-cloudflare-config-decision.md).
 *
 * A site builds to one of two layouts:
 *
 * - **static**: a plain site, no adapter. Every public file is in `dist/`.
 * - **build-output-v1**: a server-rendered (EmDash) site on `@astrojs/cloudflare`, which builds
 *   through `@cloudflare/vite-plugin` into Cloudflare's Build Output v1 and writes no `dist/` at
 *   all. Public files in `.cloudflare/output/v1/workers/default/assets/`, the Worker in
 *   `.cloudflare/output/v1/workers/default/bundle/`, its main module named by
 *   `workers/default/worker.config.json`'s `manifest.mainModule`. The root
 *   `.cloudflare/output` is fixed by `@cloudflare/build-output-utils` and can't be configured.
 *   `cf deploy --prebuilt` deploys that directory as built.
 *
 * **The layout comes from whether the site has the adapter installed**, never from which files
 * look newest: the deploy gate scans the tree this names, so it must be the tree the deploy
 * uploads. A `dist/` that an earlier build of a server-rendered site left behind is not uploaded,
 * so nothing reads it. Only a site with no adapter installed (a plain site, or one whose
 * dependencies aren't installed) falls back to the files on disk.
 *
 * The build manifest (`anglesite-build-manifest.ts`) sits beside the server build, never inside a
 * directory that is served or uploaded: `.cloudflare/anglesite-build.json`, outside
 * `.cloudflare/output/`, which the plugin empties on every build and `cf` reads as the deploy.
 */
import { existsSync, readFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export type BuildLayout = "static" | "build-output-v1";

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
/** The build manifest's path, relative to the site root. */
export const BUILD_MANIFEST_PATH = ".cloudflare/anglesite-build.json";

/** Files only a server-rendered build writes, relative to the site root. */
const BUILD_OUTPUT_V1_MARKERS = [
  `${BUILD_OUTPUT_V1_WORKER_DIR}/worker.config.json`,
  ".cloudflare/output/v1/config.json",
  BUILD_MANIFEST_PATH,
];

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

/** The layout `root` builds to, and where its files are (see the header). */
export function resolveBuildOutput(root: string): BuildOutput {
  const serverRendered = existsSync(join(root, "node_modules/@astrojs/cloudflare/package.json"))
    || BUILD_OUTPUT_V1_MARKERS.some((path) => existsSync(join(root, path)));
  if (!serverRendered) {
    return { layout: "static", publicDir: join(root, "dist"), serverDir: null, serverEntry: null, buildManifest: null };
  }
  const worker = join(root, BUILD_OUTPUT_V1_WORKER_DIR);
  const serverDir = join(worker, "bundle");
  return {
    layout: "build-output-v1",
    publicDir: join(worker, "assets"),
    serverDir,
    serverEntry: join(serverDir, v1MainModule(worker)),
    buildManifest: join(root, BUILD_MANIFEST_PATH),
  };
}

/**
 * The public directory for a script's optional directory argument. With none, the build's own.
 * An older EmDash site's package.json may pass `dist/client`, where its builds used to put those
 * files; it means the same thing.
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
