/**
 * Typesets a Markdown page's prose by the rules of its language (#2557): see `typography.ts` for
 * what is changed, the `anglesite.json` switches and the per-entry `typography: false` opt-out.
 *
 * The work is done by `remark-polytypo`, which runs polytypo's Markdown mode over the page's own
 * source and copies only the changed prose back into the tree. Code, links, URLs, raw HTML and
 * image addresses are never touched. It matches nodes by their source position, so it must run
 * before any plugin that rewrites the tree (`remark-embeds`), and Astro's own SmartyPants must be
 * off (`smartypants: false` in astro.config.ts): text SmartyPants already changed no longer
 * matches the source, and polytypo would skip it.
 *
 * Never fails a build. A page polytypo cannot typeset safely is left as it was, with a warning.
 *
 * Builds without the packages too (#2605). An older Markdown site's Astro config is changed to
 * name this plugin as soon as `polytypo` and `remark-polytypo` are in its `package.json`, but some
 * builds (a deploy's or an audit's `npm run build`, a resumed preview) don't install first. So this
 * module imports neither package, nor `typography.ts` (which imports polytypo): it loads both when
 * the Astro config loads it, under names the bundler can't follow, as `src/lib/typeset-text.ts`
 * does. When they aren't installed yet, every page is left as typed, with one warning per build.
 */
import { readAnglesiteConfig } from "./anglesite-config";
import { siteLang as readSiteLang } from "./config";
import {
  resolveTypographyWith,
  typographyEnabled,
  type TextTransform,
  type TypographySetting,
} from "./typography-settings";

/** The parts of a VFile message this plugin reads. */
interface TypographyMessage {
  fatal?: boolean | null;
  source?: string | null;
  ruleId?: string | null;
  reason?: string;
}

/** The parts of a VFile this plugin reads. Declared locally: `vfile` is not a direct dependency. */
interface TypographyFile {
  path?: string;
  data?: unknown;
  messages?: TypographyMessage[];
}

/** remark-polytypo needs to know whether it reads CommonMark (plus GFM) or MDX. */
function dialectOf(file: TypographyFile): "commonmark" | "mdx" {
  return file.path?.toLowerCase().endsWith(".mdx") ? "mdx" : "commonmark";
}

/** The page's frontmatter, which Astro puts on the file as `data.astro.frontmatter`. */
function frontmatterOf(file: TypographyFile): Record<string, unknown> | undefined {
  const astro = (file.data as { astro?: { frontmatter?: unknown } } | undefined)?.astro;
  const frontmatter = astro?.frontmatter;
  return typeof frontmatter === "object" && frontmatter !== null ? (frontmatter as Record<string, unknown>) : undefined;
}

type Transformer = (tree: unknown, file: TypographyFile) => void;

/** remark-polytypo's attacher: called with the processor as `this`, it returns a transformer. */
export type RemarkPolytypo = (this: unknown, options: object) => Transformer;

/** What this plugin needs from the two packages. */
export interface TypographyPackages {
  /** `polytypo/text`'s `transform`, to tell which languages polytypo has rules for. */
  transform: TextTransform;
  /** `remark-polytypo`'s default export. */
  remarkPolytypo: RemarkPolytypo;
}

/**
 * Imports a package while the build runs. The name is put together by the caller so neither
 * TypeScript nor the bundler resolves it ahead of time: a site without the package must still
 * build. Node finds the package from the site, as for any other dependency.
 */
function importAtBuild(specifier: string): Promise<unknown> {
  return import(/* @vite-ignore */ specifier) as Promise<unknown>;
}

/** Loads `polytypo/text` and `remark-polytypo`, or rejects when either is missing or not as expected. */
export async function loadTypographyPackages(): Promise<TypographyPackages> {
  const [text, remark] = await Promise.all([
    importAtBuild(["polytypo", "text"].join("/")),
    importAtBuild(["remark", "polytypo"].join("-")),
  ]);
  const transform = (text as { transform?: unknown } | null)?.transform;
  const remarkPolytypo = (remark as { default?: unknown } | null)?.default;
  if (typeof transform !== "function") throw new Error("polytypo/text has no transform function");
  if (typeof remarkPolytypo !== "function") throw new Error("remark-polytypo has no default export");
  return { transform: transform as TextTransform, remarkPolytypo: remarkPolytypo as RemarkPolytypo };
}

/**
 * The packages, loaded while this module is evaluated, which is while Astro loads
 * `astro.config.ts`. It must be then: Astro loads the config through a Vite module runner, which
 * rewrites every `import()` in the config's modules to go through it, and closes it before any
 * page renders, so an `import()` from inside the transformer fails with "Vite module runner has
 * been closed". The top-level `await` holds the config's load until the imports have settled.
 * A failure is kept, not thrown, and reported on the first page that needs the packages.
 */
const settledAtLoad: { packages: TypographyPackages } | { error: unknown } = await loadTypographyPackages().then(
  (packages) => ({ packages }),
  (error: unknown) => ({ error }),
);

/** The loader the plugin uses unless a test passes its own: the packages loaded with this module. */
const loadedWithModule = (): Promise<TypographyPackages> =>
  "packages" in settledAtLoad ? Promise.resolve(settledAtLoad.packages) : Promise.reject(settledAtLoad.error);

/**
 * One load per loader, shared by every processor the build makes, so a site without the packages
 * gets one warning, not one per processor or per page. `null` means "leave every page as typed".
 */
const loads = new WeakMap<() => Promise<TypographyPackages>, Promise<TypographyPackages | null>>();

function packagesFrom(
  load: () => Promise<TypographyPackages>,
  warn: (message: string) => void,
): Promise<TypographyPackages | null> {
  let loading = loads.get(load);
  if (loading === undefined) {
    loading = load().then(
      (packages) => packages,
      (err: unknown) => {
        const code = (err as { code?: string } | null)?.code;
        warn(
          code === "ERR_MODULE_NOT_FOUND"
            ? "[typography] This site hasn't installed polytypo and remark-polytypo yet, so Markdown pages are shown as typed."
            : `[typography] Markdown pages are shown as typed, because polytypo couldn't load: ${err instanceof Error ? err.message : String(err)}`,
        );
        return null;
      },
    );
    loads.set(load, loading);
  }
  return loading;
}

export interface RemarkTypographyOptions {
  /** The site root `anglesite.json` is read from. Defaults to the build's working directory. */
  cwd?: string;
  /** The site's language. Defaults to `.site-config`'s `LANG` (see `siteLang()`). */
  siteLang?: string;
  /** Settings to use instead of `anglesite.json`'s `typography` value (tests). */
  config?: TypographySetting;
  /** Where warnings go. Defaults to `console.warn`. */
  warn?: (message: string) => void;
  /** Loads the two packages. Defaults to the ones imported when this module loaded (tests). */
  load?: () => Promise<TypographyPackages>;
}

export default function remarkTypography(
  this: unknown,
  options: RemarkTypographyOptions = {},
): (tree: unknown, file: TypographyFile) => Promise<void> {
  const processor = this;
  const config = "config" in options ? options.config : readAnglesiteConfig(options.cwd ?? process.cwd()).typography;
  const defaultLang = options.siteLang ?? readSiteLang();
  const warn = options.warn ?? console.warn;
  const load = options.load ?? loadedWithModule;
  // One remark-polytypo transformer per locale and dialect: its options are fixed when it is created.
  const transformers = new Map<string, Transformer>();

  // Async, because a loader returns a promise: unified's `process()`, which Astro's Markdown and
  // MDX processors call, waits for a transformer's promise.
  return async (tree, file) => {
    // A site or page with typography off needs neither package, and gets no warning.
    const frontmatter = frontmatterOf(file);
    if (!typographyEnabled(config) || frontmatter?.typography === false) return;
    const packages = await packagesFrom(load, warn);
    if (packages === null) return;

    const resolved = resolveTypographyWith(packages.transform, config, frontmatter, defaultLang);
    if (resolved === null) return;

    const dialect = dialectOf(file);
    const key = `${resolved.locale}|${dialect}`;
    const page = file.path ?? "a page";
    const messagesBefore = file.messages?.length ?? 0;
    try {
      let transformer = transformers.get(key);
      if (transformer === undefined) {
        transformer = packages.remarkPolytypo.call(processor, {
          locale: resolved.locale,
          dialect,
          rules: resolved.rules,
        });
        transformers.set(key, transformer);
      }
      transformer(tree, file);
    } catch (err) {
      // remark-polytypo fails a file whose typeset text would parse into a different document.
      // The tree is only written after every check passes, so the page is still as it was. A
      // version of it that refuses these options fails here too, and the page is left the same way.
      const reason = err instanceof Error ? err.message : String(err);
      warn(`[typography] Left ${page} as written: ${reason}`);
    }
    // A part of a page remark-polytypo could not typeset safely (a list, a quote, a paragraph)
    // is left as written with a message on the file, not a throw. Pass those on, so a skipped
    // part is visible; `unmatched-edit` means a plugin now runs before this one.
    for (const message of file.messages?.slice(messagesBefore) ?? []) {
      // A fatal message is the one the catch above already reported.
      if (message.source !== "remark-polytypo" || message.fatal === true) continue;
      warn(`[typography] ${page}: ${message.reason ?? "part of the page was left as written"} (${message.ruleId ?? "remark-polytypo"})`);
    }
  };
}
