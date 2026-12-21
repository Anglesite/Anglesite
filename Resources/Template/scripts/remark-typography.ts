/**
 * Typesets a Markdown page's prose by the rules of its language (#2557): see `typography.ts` for
 * what is changed, the `anglesite.json` switches and the opt-out (blog posts and Markdown pages
 * only, for now).
 *
 * The work is done by `remark-polytypo`, which runs polytypo's Markdown mode over the page's own
 * source and copies only the changed prose back into the tree. Code, links, URLs, raw HTML and
 * image addresses are never touched. It matches nodes by their source position, so it must run
 * before any plugin that rewrites the tree (`remark-embeds`), and Astro's own SmartyPants must be
 * off (`smartypants: false` in astro.config.ts): text SmartyPants already changed no longer
 * matches the source, and polytypo would skip it.
 *
 * Never fails a build. A page polytypo cannot typeset safely is left as it was, with a warning.
 */
import remarkPolytypo from "remark-polytypo";
import { readAnglesiteConfig } from "./anglesite-config";
import { siteLang as readSiteLang } from "./config";
import { resolveTypography, type TypographySetting } from "./typography";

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

export interface RemarkTypographyOptions {
  /** The site root `anglesite.json` is read from. Defaults to the build's working directory. */
  cwd?: string;
  /** The site's language. Defaults to `.site-config`'s `LANG` (see `siteLang()`). */
  siteLang?: string;
  /** Settings to use instead of `anglesite.json`'s `typography` value (tests). */
  config?: TypographySetting;
  /** Where warnings go. Defaults to `console.warn`. */
  warn?: (message: string) => void;
}

export default function remarkTypography(this: unknown, options: RemarkTypographyOptions = {}): Transformer {
  const processor = this;
  const config = "config" in options ? options.config : readAnglesiteConfig(options.cwd ?? process.cwd()).typography;
  const defaultLang = options.siteLang ?? readSiteLang();
  const warn = options.warn ?? console.warn;
  // One remark-polytypo transformer per locale and dialect: its options are fixed when it is created.
  const transformers = new Map<string, Transformer>();

  return (tree, file) => {
    const resolved = resolveTypography(config, frontmatterOf(file), defaultLang);
    if (resolved === null) return;

    const dialect = dialectOf(file);
    const key = `${resolved.locale}|${dialect}`;
    let transformer = transformers.get(key);
    if (transformer === undefined) {
      transformer = (remarkPolytypo as unknown as (this: unknown, opts: object) => Transformer).call(processor, {
        locale: resolved.locale,
        dialect,
        rules: resolved.rules,
      });
      transformers.set(key, transformer);
    }

    const page = file.path ?? "a page";
    const messagesBefore = file.messages?.length ?? 0;
    try {
      transformer(tree, file);
    } catch (err) {
      // remark-polytypo fails a file whose typeset text would parse into a different document.
      // The tree is only written after every check passes, so the page is still as it was.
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
