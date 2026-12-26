#!/usr/bin/env npx tsx
/**
 * Finds the plain punctuation in a site's Markdown source that the build typesets (#2557):
 * straight quotes, `--`, `...` and the like, by the rules of each page's language. And, only for
 * the files named, changes the source itself.
 *
 * The build already fixes all of this in the published pages (`remark-typography.ts`), and the
 * source files are normally never changed. This is the one exception, and the owner has to ask
 * for it: the pre-deploy check reports these files only when `anglesite.json` has
 * `"typography": { "sourceCheck": true }` (`typography-source-gate.ts`), and the app's
 * "Fix Punctuation" button, or `npm run typography:fix`, rewrites one file at a time.
 *
 * It reads the same files the build typesets (Markdown and MDX under `src/content/` and
 * `src/pages/`), with the same per-entry rules (`resolveTypography`): an entry with
 * `typography: false`, a language polytypo has no rules for, or a site with typography off gets
 * no findings and no changes. polytypo's Markdown mode never touches code, links, addresses, raw
 * HTML or the frontmatter.
 *
 * Usage:
 *   npx tsx scripts/typography-check.ts [--json]
 *     Lists every file with something to fix.
 *   npx tsx scripts/typography-check.ts --fix <path>... [--json] [--print]
 *     Rewrites the named files (site-relative, under `src/`, `.md` or `.mdx`). Running it again
 *     changes nothing. With `--print`, the files are left alone and the JSON report carries each
 *     file's new text (`content`) and the SHA-256 of the file's bytes as read (`inputSha256`), so
 *     the app can write the file where the owner keeps it. A file that isn't UTF-8 text is never
 *     changed: its entry has `errorCode: "not-utf8"`.
 *
 * Exit code: 0 when every named file was handled (or, without `--fix`, always); 1 when a named
 * file was refused or could not be read.
 */
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { analyze, transform } from "polytypo/markdown";
import { readAnglesiteConfig } from "./anglesite-config";
import { readConfig, resolveLang } from "./config";
import { locateMatch, type Issue } from "./gate-checks";
import { resolveTypography, type ResolvedTypography, type TypographySetting } from "./typography";

/** The folders the build typesets Markdown in, relative to the site root. */
export const TYPOGRAPHY_SOURCE_DIRS = ["src/content", "src/pages"] as const;

const MARKDOWN_FILE = /\.(md|mdx)$/i;

/** Settings for one run. Each defaults to what the site at `root` says. */
export interface TypographyCheckOptions {
  /** The site root. Defaults to the working directory. */
  root?: string;
  /** `anglesite.json`'s `typography` value. */
  config?: TypographySetting;
  /** The site's language (`.site-config` `LANG`, else `en`). */
  siteLang?: string;
}

interface Settings {
  root: string;
  config: TypographySetting;
  siteLang: string;
}

function settingsFor(options: TypographyCheckOptions): Settings {
  const root = resolve(options.root ?? process.cwd());
  return {
    root,
    config: "config" in options ? options.config : readAnglesiteConfig(root).typography,
    siteLang: options.siteLang ?? resolveLang(readConfig("LANG", join(root, ".site-config"))),
  };
}

/** One file's plain punctuation, as polytypo reports it. */
export interface TypographyFileReport {
  /** Site-relative, POSIX-style. */
  file: string;
  /** How many marks polytypo would change. */
  changes: number;
  /** Where the first one is, with `before → after` as its excerpt. */
  location: { line: number; column: number; excerpt: string };
}

/**
 * The top-level `lang` and `typography` values of a Markdown file's YAML frontmatter, the two
 * fields that change how it is typeset. A deliberately small reader, so the check needs no YAML
 * package: one `key: value` per line, quotes and a trailing comment removed, `true`/`false` as
 * booleans. Anything it can't read is left out, and the entry is then typeset by the site's
 * settings, as the build would for a missing field. As in Astro, blank lines can come before the
 * first `---`, and the next line that starts with `---` ends the fields.
 */
export function frontmatterFields(text: string): { lang?: string; typography?: unknown } {
  const match = /^(?:\uFEFF?|\s*\n)---[ \t]*\r?\n(?:([\s\S]*?)\r?\n)??---/.exec(text);
  if (match?.[1] === undefined) return {};
  const fields: { lang?: string; typography?: unknown } = {};
  for (const line of match[1].split(/\r?\n/)) {
    const field = /^(lang|typography)[ \t]*:[ \t]*(.*)$/.exec(line);
    if (field === null) continue;
    let value = field[2].trim();
    const quoted = /^(["'])(.*)\1$/.exec(value);
    if (quoted !== null) {
      value = quoted[2];
    } else {
      value = value.replace(/[ \t]+#.*$/, "").trim();
    }
    if (field[1] === "lang") {
      fields.lang = value;
    } else if (quoted === null && /^(true|false)$/i.test(value)) {
      fields.typography = value.toLowerCase() === "true";
    } else {
      fields.typography = value;
    }
  }
  return fields;
}

function dialectOf(file: string): "commonmark" | "mdx" {
  return file.toLowerCase().endsWith(".mdx") ? "mdx" : "commonmark";
}

/** How the build typesets `text`, or `null` when it leaves it alone. */
function resolvedFor(text: string, settings: Settings): ResolvedTypography | null {
  return resolveTypography(settings.config, frontmatterFields(text), settings.siteLang);
}

/** The UTF-16 index (as JavaScript strings count) of code point `offset` in `text`. */
function utf16Index(text: string, offset: number): number {
  let index = 0;
  for (let seen = 0; seen < offset && index < text.length; seen += 1) {
    const code = text.codePointAt(index)!;
    index += code > 0xffff ? 2 : 1;
  }
  return index;
}

/**
 * The length of the blank lines above the first `---`. polytypo takes the fields below them for
 * text, so it gets the file without them.
 */
function blankStart(text: string): number {
  return /^\s*\n(?=---)/.exec(text)?.[0].length ?? 0;
}

/**
 * What polytypo would change in one file's text, or `null` when nothing would change (or the
 * build leaves the file alone). `file` is the site-relative path, used for the dialect.
 */
export function analyzeTypography(
  text: string,
  file: string,
  options: TypographyCheckOptions = {},
): TypographyFileReport | null {
  const settings = settingsFor(options);
  const resolved = resolvedFor(text, settings);
  if (resolved === null) return null;
  const blank = blankStart(text);
  const changes = analyze(text.slice(blank), { locale: resolved.locale, dialect: dialectOf(file), rules: resolved.rules });
  if (changes.length === 0) return null;
  const first = changes[0];
  const start = utf16Index(text, blank + first.start);
  const end = utf16Index(text, blank + first.end);
  const location = locateMatch(text, start, end - start, () => `${first.before} → ${first.after}`);
  return { file, changes: changes.length, location };
}

/** Every Markdown file the build typesets, site-relative and POSIX-style, in a stable order. */
export function typographySourceFiles(root: string): string[] {
  const files: string[] = [];
  function walk(dir: string): void {
    let entries;
    try {
      entries = readdirSync(dir, { withFileTypes: true });
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === "ENOENT") return;
      throw e;
    }
    for (const entry of entries.sort((a, b) => a.name.localeCompare(b.name))) {
      const full = join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name === "node_modules" || entry.name.startsWith(".")) continue;
        walk(full);
      } else if (entry.isFile() && MARKDOWN_FILE.test(entry.name)) {
        files.push(relative(root, full).split(sep).join("/"));
      }
    }
  }
  for (const dir of TYPOGRAPHY_SOURCE_DIRS) walk(join(root, dir));
  return files;
}

/**
 * Every Markdown file with punctuation to fix. A file polytypo can't read (MDX that doesn't
 * parse) is skipped with a warning, as the build skips it.
 */
export function checkTypography(
  options: TypographyCheckOptions = {},
  warn: (message: string) => void = console.warn,
): TypographyFileReport[] {
  const settings = settingsFor(options);
  const reports: TypographyFileReport[] = [];
  for (const file of typographySourceFiles(settings.root)) {
    const text = readFileSync(join(settings.root, file), "utf-8");
    try {
      const report = analyzeTypography(text, file, settings);
      if (report !== null) reports.push(report);
    } catch (err) {
      warn(`[typography] Skipped ${file}: ${err instanceof Error ? err.message : String(err)}`);
    }
  }
  return reports;
}

/** The fix command for one file, as the remediation names it. */
export function typographyFixCommand(file: string): string {
  return `npm run typography:fix -- ${file}`;
}

/**
 * The pre-deploy check's finding for one file: a warning, never a blocker, because visitors
 * already see the fixed punctuation. `fix: "typeset-source"` lets the app offer its button.
 */
export function typographyIssue(report: TypographyFileReport): Issue {
  const count = report.changes === 1 ? "1 punctuation mark" : `${report.changes} punctuation marks`;
  return {
    severity: "warning",
    category: "typography-source",
    message: `${report.file} has ${count} the build fixes when it publishes, starting at line ${report.location.line} (${report.location.excerpt}).`,
    file: report.file,
    remediation: `Run ${typographyFixCommand(report.file)} to fix the file itself. Visitors already see the fixed punctuation.`,
    location: report.location,
    fix: "typeset-source",
  };
}

/** The pre-deploy check's findings: one warning per file with punctuation to fix. */
export function typographySourceIssues(
  options: TypographyCheckOptions = {},
  warn: (message: string) => void = console.warn,
): Issue[] {
  return checkTypography(options, warn).map(typographyIssue);
}

/** What `--fix` did with one named file. */
export interface TypographyFixResult {
  file: string;
  /** How many marks changed: 0 when the file was already right or the build leaves it alone. */
  changes?: number;
  /** SHA-256 (hex) of the file's bytes as read, so the app can compare its own copy byte for byte. */
  inputSha256?: string;
  /** The new text, only with `print`. */
  content?: string;
  /** Why the file was refused or couldn't be read. */
  error?: string;
  /** Set with `error` for a refusal the app words for the owner itself. */
  errorCode?: typeof NOT_UTF8;
}

/** `errorCode` for a file whose bytes aren't UTF-8 text. */
export const NOT_UTF8 = "not-utf8";

/**
 * `path` as a site-relative POSIX path, when it names an existing Markdown file inside `src/`
 * under `root`, or an error. Symlinks are resolved first, so a link can't reach outside.
 */
export function validatedFixPath(root: string, path: string): { file: string } | { error: string } {
  const normalized = path.split("\\").join("/");
  if (isAbsolute(normalized) || normalized.split("/").includes("..")) {
    return { error: "Only a path inside the site's src/ folder can be fixed." };
  }
  const rel = normalized.replace(/^(\.\/)+/, "");
  if (!rel.startsWith("src/") || !MARKDOWN_FILE.test(rel)) {
    return { error: "Only a Markdown (.md or .mdx) file inside the site's src/ folder can be fixed." };
  }
  const full = join(root, rel);
  if (!existsSync(full) || !statSync(full).isFile()) return { error: "There is no such file." };
  const realRoot = realpathSync(join(root, "src"));
  const realFile = realpathSync(full);
  if (!realFile.startsWith(realRoot + sep)) {
    return { error: "Only a path inside the site's src/ folder can be fixed." };
  }
  return { file: rel };
}

/**
 * Typesets the named files' source with polytypo's Markdown mode, by each file's own settings.
 * Writes each changed file, unless `print`, which leaves the files alone and returns the new text.
 * Idempotent: a second run finds nothing to change.
 */
export function fixTypography(
  paths: string[],
  options: TypographyCheckOptions & { print?: boolean } = {},
): TypographyFixResult[] {
  const settings = settingsFor(options);
  return paths.map((path) => {
    const valid = validatedFixPath(settings.root, path);
    if ("error" in valid) return { file: path, error: valid.error };
    const full = join(settings.root, valid.file);
    let bytes: Buffer;
    try {
      bytes = readFileSync(full);
    } catch (err) {
      return { file: valid.file, error: `Couldn't read the file: ${err instanceof Error ? err.message : String(err)}` };
    }
    // The hash is of the bytes, as the app hashes its copy; hashing the decoded text would never
    // match a file with bytes that aren't UTF-8.
    const inputSha256 = createHash("sha256").update(bytes).digest("hex");
    const text = bytes.toString("utf8");
    // Decoding turns bytes that aren't UTF-8 into U+FFFD, and writing that back would lose them,
    // so such a file is refused rather than typeset.
    if (!Buffer.from(text, "utf8").equals(bytes)) {
      return {
        file: valid.file,
        inputSha256,
        error: "The file isn't UTF-8 text, so it wasn't changed. Save it as UTF-8, or change the punctuation by hand.",
        errorCode: NOT_UTF8,
      };
    }
    const resolved = resolvedFor(text, settings);
    let next = text;
    let changes = 0;
    if (resolved !== null) {
      const opts = { locale: resolved.locale, dialect: dialectOf(valid.file), rules: resolved.rules };
      try {
        const blank = blankStart(text);
        const source = text.slice(blank);
        changes = analyze(source, opts).length;
        if (changes > 0) next = text.slice(0, blank) + transform(source, opts);
      } catch (err) {
        return { file: valid.file, error: `polytypo couldn't read the file: ${err instanceof Error ? err.message : String(err)}` };
      }
    }
    if (options.print) return { file: valid.file, changes, inputSha256, content: next };
    if (next !== text) writeFileSync(full, next, "utf-8");
    return { file: valid.file, changes, inputSha256 };
  });
}

function main(argv: string[]): number {
  const json = argv.includes("--json");
  const print = argv.includes("--print");
  const fixAt = argv.indexOf("--fix");
  if (fixAt === -1) {
    const reports = checkTypography({}, (message) => console.error(message));
    if (json) {
      process.stdout.write(JSON.stringify({ version: 1, findings: reports.map(typographyIssue) }) + "\n");
    } else if (reports.length === 0) {
      console.log("No plain punctuation to fix in the site's Markdown.");
    } else {
      for (const report of reports) {
        console.log(`${report.file}:${report.location.line}:${report.location.column} ${report.changes} to fix (first: ${report.location.excerpt})`);
      }
      console.log(`\nVisitors already see the fixed punctuation. To change a file itself: ${typographyFixCommand("<file>")}`);
    }
    return 0;
  }
  const paths = argv.slice(fixAt + 1).filter((arg) => !arg.startsWith("--"));
  if (paths.length === 0) {
    console.error("Name the files to fix: --fix src/content/blog/post.md");
    return 1;
  }
  const results = fixTypography(paths, { print });
  if (json || print) {
    process.stdout.write(JSON.stringify({ version: 1, files: results }) + "\n");
  } else {
    for (const result of results) {
      if (result.error !== undefined) console.log(`${result.file}: not changed. ${result.error}`);
      else if (result.changes === 0) console.log(`${result.file}: nothing to fix.`);
      else console.log(`${result.file}: fixed ${result.changes} punctuation mark${result.changes === 1 ? "" : "s"}.`);
    }
  }
  return results.some((result) => result.error !== undefined) ? 1 : 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main(process.argv.slice(2)));
}
