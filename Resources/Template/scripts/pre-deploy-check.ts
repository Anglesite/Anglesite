#!/usr/bin/env npx tsx
/**
 * Pre-deploy security scan. Runs from the scaffolded site directory (not the template).
 *
 * Checks:
 * - No PII patterns (emails, phone numbers) in generated output
 * - No exposed API tokens or secrets, and no values in `.env.schema` (#2374)
 * - No third-party tracking scripts
 * - No Keystatic admin routes in production output
 * - No inline <script> bodies the site's own CSP would block (#2228)
 * - No inline event handlers or javascript: URLs the site's own CSP would block (#2232)
 * - `anglesite.json` (if present) parses, is a JSON object, and declares a recognized schema
 *   version (#1173) — structural only; stays network-free, no declared-vs-live comparison here
 * - Only when `anglesite.json` opts in (`"typography": { "sourceCheck": true }`, #2557): plain
 *   punctuation in the Markdown source that the build fixes, one warning per file
 *   (`typography-source-gate.ts`). Runs with and without `--source`.
 *
 * Usage: npx tsx scripts/pre-deploy-check.ts [--json] [--strict] [--source]
 *
 * With --source: runs only the source-tree subset — the checks that need no `dist/`
 * (anglesite.json, restricted content in `src/content/`) plus a secret/dotenv sweep of the whole
 * source tree — so the app can gate a push of `Source/` off-device (Publish to GitHub, backups)
 * with the same script that gates a deploy (#1959, owner decision D5). Never reads `dist/`.
 *
 * Exit code 0: all clear. Exit code 1: issues found.
 * With --json: prints the versioned {version, ok, failures, warnings} envelope (#742).
 * With --strict: warnings are promoted into `failures` (both in the --json envelope and for
 * exit-code purposes) — used by `npm run build:ci`, the single entry point for non-interactive
 * runners (#799), where a warning-only issue must still block an automated bake/deploy. The
 * opt-in plain-punctuation advisory (`typography-source`) is the exception and stays a warning
 * (`STRICT_EXEMPT_CATEGORIES`).
 *
 * A server-rendered (EmDash) build puts its public files and its Worker in Cloudflare's Build
 * Output v1 under `.cloudflare/output/v1/` (`build-output.ts`; #2055 slice 2, the deploy layer of
 * the re-scoped gate). The public files get
 * every check above, reported under the same `dist/…` paths a static site uses, since that is
 * where they are served from. The server bundle gets the secrets check, and must contain the
 * site's pinned publish gate (`checkServerBuild`). See `anglesite-build-manifest.ts`.
 */

import { createHash } from "node:crypto";
import { readdir, readFile, stat } from "node:fs/promises";
import { join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseAllowedDomains } from "./csp";
import { readConfigFromString } from "./config";
import { isMTAStsMarkerOwned, isSecurityTxtMarkerOwned, normalizeMTAStsMX, readLicensingPolicy, resolveMTAStsMode, resolveSecurityTxtMode } from "./edge-artifacts";
import { ANGLESITE_CONFIG_RECOGNIZED_VERSIONS } from "./anglesite-config";
import { rslActive, rslFileUrl } from "../src/lib/rsl.ts";
import { GOAL_BEACON_SCRIPT_PATH } from "./experiments-paths.ts";
import { REQUIRED_GATE_MODULES, sha256 } from "./anglesite-build-manifest.ts";
import { BUILD_MANIFEST_PATH, resolveBuildOutput, type BuildOutput } from "./build-output.ts";
import type { Issue, PublishedContacts } from "./gate-checks";
import { checkTypographySource } from "./typography-source-gate.ts";
import {
  checkSecrets,
  checkBlockedScripts,
  checkBlockedRoutes,
  checkPII,
  checkEmbedMedia,
  checkMixedContent,
  checkSRI,
  checkExternalLinkRel,
  checkInlineScripts,
  inlineScriptPolicy,
  checkInlineHandlers,
  inlineAttributePolicy,
  checkNoRestrictedContentInSource,
  checkNoRestrictedContentInDist,
} from "./gate-checks";

// Re-exported so existing callers and `pre-deploy-check.test.ts` keep importing from here.
export {
  checkSecrets,
  checkBlockedScripts,
  checkBlockedRoutes,
  checkPII,
  checkEmbedMedia,
  checkMixedContent,
  checkSRI,
  checkExternalLinkRel,
  checkInlineScripts,
  inlineScriptPolicy,
  checkInlineHandlers,
  inlineAttributePolicy,
  checkNoRestrictedContentInSource,
  checkNoRestrictedContentInDist,
};

interface ScanReport {
  version: 1;
  ok: boolean;
  failures: Issue[];
  warnings: Issue[];
}

const JSON_MODE = process.argv.includes("--json");
const STRICT_MODE = process.argv.includes("--strict");
const SOURCE_MODE = process.argv.includes("--source");
const DIST_DIR = join(process.cwd(), "dist");
const CONFIG_FILE = join(process.cwd(), ".site-config");
const ANGLESITE_CONFIG_FILE = join(process.cwd(), "anglesite.json");
/** The site's identity, which `Hcard.astro` shows in the footer (`src/lib/profile.ts`). */
const PROFILE_PATH = "src/data/profile.json";
/** The About page, with the owner's business details in its frontmatter: the app's form for them. */
const ABOUT_PATH = "src/pages/about.md";
const SOURCE_CONTENT_DIR = join(process.cwd(), "src", "content");

async function* walk(dir: string): AsyncGenerator<string> {
  const entries = await readdir(dir, { withFileTypes: true });
  for (const entry of entries) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) yield* walk(full);
    else yield full;
  }
}

/** `.env` and `.env.<anything>` — the same rule the app's publish preflight applies before staging. */
export function isDotenvFile(name: string): boolean {
  return name === ".env" || name.startsWith(".env.");
}

/** The one dotenv file a site commits (#2374): it names the secrets and settings the Worker reads,
 * and holds no values. Only the file at the site's root counts. */
export const ENV_SCHEMA_FILE = ".env.schema";

/**
 * The first line of an `.env.schema` that holds, or could hold, a value (1-based), or `null` when
 * the file holds names only. Anything but a blank line, a comment or a bare `NAME=` counts. In a
 * comment, a commented-out assignment counts, and so do `NAME=value` and `SOME_NAME: value`
 * anywhere in it and an example value (`@example`, `@placeholder`). A value written as plain prose
 * isn't found. (`NAME: value` needs an underscore in the name, so "NOTE: …" is fine.) The app
 * applies the same rule in `EnvSchemaFile.firstValueLine` (Swift); keep the two and their tests in
 * step.
 */
export function envSchemaValueLine(content: string): number | null {
  const lines = content.split(/\r\n|[\n\v\f\r\x85\u2028\u2029]/);
  for (const [index, raw] of lines.entries()) {
    const line = raw.trim();
    const allowed = line.startsWith("#")
      ? !/^[#\s]*(export\s+)?[A-Za-z_][\w.-]*\s*=\s*\S/.test(line)
        && !/\b[A-Z][A-Z0-9_]*\s*=\s*\S|\b[A-Z][A-Z0-9]*_[A-Z0-9_]*\s*:\s*\S/.test(line)
        && !/@(example|placeholder)\b/i.test(line)
      : /^((export\s+)?[A-Za-z_][\w.-]*\s*=)?$/.test(line);
    if (!allowed) return index + 1;
  }
  return null;
}

/** Blocks an `.env.schema` that holds a value, or a secret-shaped string in a comment. Names the
 * line, never what's on it. */
export function checkEnvSchema(content: string): Issue[] {
  const line = envSchemaValueLine(content);
  if (line === null) return checkSecrets(content, ENV_SCHEMA_FILE);
  return [
    {
      severity: "error",
      category: "exposed-token",
      message: `${ENV_SCHEMA_FILE} holds a value on line ${line}. It may only list names.`,
      file: ENV_SCHEMA_FILE,
      remediation: `Remove the value from ${ENV_SCHEMA_FILE} before publishing. If it was a real password or key, change it.`,
      fix: "ignore-file",
    },
  ];
}

/** Directories the `--source` sweep never descends into: build output and dependency/tool caches
 * (`dist/` is covered by the deploy scan; the rest never ships in a push), and `.git` itself.
 * `.wrangler/` is an imported project's, or left from before the site used `cf`. */
export const SOURCE_SCAN_SKIP_DIRS = new Set(["node_modules", "dist", ".git", ".astro", ".wrangler", ".cloudflare", ".cache"]);

/** Text files the `--source` sweep reads for secrets. Anything else (images, fonts, archives) is
 * skipped by extension rather than sniffed. */
export const SOURCE_SCAN_TEXT_FILES = /\.(md|mdx|json|ts|tsx|js|mjs|cjs|astro|toml|ya?ml|txt|html?|css|xml|opml|svg)$/i;

/** App-owned paths the sweep skips: the app verifies these against its own copy before trusting
 * this scan at all (#1958). */
const SOURCE_SCAN_APP_OWNED = /^(scripts|src\/lib)\//;

/** Test files and test-runner configs the sweep skips: their fixtures legitimately carry
 * secret-shaped strings (the template's own `vitest.config.ts` embeds a throwaway ActivityPub
 * signing key for the Worker tests), none of it ships in a build, and flagging them would block
 * every push of an untouched site. */
export const SOURCE_SCAN_TEST_FILES = /(^|\/)(vitest(\.[\w-]+)?\.config\.[cm]?[jt]s|[^/]+\.test\.[cm]?[jt]sx?)$/i;

/**
 * The `--source` sweep (#1959): walks the site source tree under `root` and reports every dotenv
 * file (it would be pushed verbatim — `.gitignore` is the fix) and every text file carrying a
 * secret-shaped string. The root `.env.schema` is reported only when it holds a value (#2374). Paths are reported relative to `root`, POSIX-style.
 *
 * `contentDir`, when given, folds `checkNoRestrictedContentInSource` into this same walk for
 * `.md`/`.mdx`/`.json` files under it, reusing the content this walk already read instead of a
 * second, separate `walk(SOURCE_CONTENT_DIR)` pass re-reading the same files (PR #1981 review —
 * every push-gate check used to read every `src/content/*.md|mdx|json` file twice, once in
 * `scan()`'s own loop and again here).
 */
export async function scanSourceTree(root: string, options: { contentDir?: string } = {}): Promise<Issue[]> {
  const issues: Issue[] = [];
  async function* walkSource(dir: string): AsyncGenerator<string> {
    const entries = await readdir(dir, { withFileTypes: true });
    for (const entry of entries) {
      if (entry.isDirectory()) {
        if (SOURCE_SCAN_SKIP_DIRS.has(entry.name)) continue;
        yield* walkSource(join(dir, entry.name));
      } else {
        yield join(dir, entry.name);
      }
    }
  }
  for await (const file of walkSource(root)) {
    const rel = relative(root, file).split("\\").join("/");
    const name = rel.slice(rel.lastIndexOf("/") + 1);
    if (rel === ENV_SCHEMA_FILE) {
      issues.push(...checkEnvSchema(await readFile(file, "utf-8")));
      continue;
    }
    if (isDotenvFile(name)) {
      issues.push({
        severity: "error",
        category: "exposed-token",
        message: `Environment file would be published: ${rel}`,
        file: rel,
        remediation: `Add ${rel} to .gitignore (and move any secrets it holds to Cloudflare secrets) before publishing.`,
        fix: "ignore-file",
      });
      continue;
    }
    if (SOURCE_SCAN_APP_OWNED.test(rel) || SOURCE_SCAN_TEST_FILES.test(rel)) continue;

    const isUnderContentDir =
      options.contentDir !== undefined && !relative(options.contentDir, file).startsWith("..");
    const isContentFile = isUnderContentDir && /\.(md|mdx|json)$/i.test(name);
    const isTextFile = SOURCE_SCAN_TEXT_FILES.test(name);
    if (!isContentFile && !isTextFile) continue;

    const content = await readFile(file, "utf-8");
    if (isContentFile) issues.push(...checkNoRestrictedContentInSource(rel, content));
    if (isTextFile) issues.push(...checkSecrets(content, rel));
  }
  return issues;
}

/** The first `Content-Security-Policy:` line in a `_headers` file, trimmed, or `undefined`. */
function cspHeaderLine(headersContent: string): string | undefined {
  return headersContent
    .split("\n")
    .map((l) => l.trim())
    .find((l) => l.startsWith("Content-Security-Policy:"));
}

/** The CSP value `_headers` serves (the first policy line, without its name), or `null` when there
 * is no `_headers` or no policy in it — the input `inlineScriptPolicy` takes. */
export function cspFromHeaders(headersContent: string | null): string | null {
  const line = headersContent === null ? undefined : cspHeaderLine(headersContent);
  return line === undefined ? null : line.replace(/^Content-Security-Policy:/, "").trim();
}

/** Base64 digest of an inline script's exact text, the form a CSP hash source carries. */
export function cspScriptHash(algorithm: "sha256" | "sha384" | "sha512", body: string): string {
  return createHash(algorithm).update(body, "utf8").digest("base64");
}

/**
 * Validate the generated CSP. Returns one error Issue per problem:
 * missing _headers, no CSP directive, or a configured SCRIPT_ALLOW domain
 * absent from the CSP.
 */
export function checkHeaders(headersContent: string | null, configContent: string): Issue[] {
  const issues: Issue[] = [];
  if (headersContent === null) {
    issues.push({ severity: "error", category: "csp-misconfigured", message: "No dist/_headers — CSP is not enforced.", file: "_headers" });
    return issues;
  }
  const cspLine = cspHeaderLine(headersContent);
  if (!cspLine) {
    issues.push({ severity: "error", category: "csp-misconfigured", message: "dist/_headers has no Content-Security-Policy.", file: "_headers" });
    return issues;
  }
  const cspTokens = new Set(
    cspLine
      .replace(/^Content-Security-Policy:/, "")
      .split(/[\s;]+/)
      .filter((t) => t.length > 0),
  );
  const allow = parseAllowedDomains(configContent);
  for (const domain of allow) {
    if (!cspTokens.has(domain)) {
      issues.push({
        severity: "error",
        category: "csp-misconfigured",
        message: `Configured integration domain "${domain}" is missing from the CSP.`,
        file: "_headers",
      });
    }
  }
  return issues;
}

/**
 * Warn when expected security artifacts are absent from the built output.
 * `scripts/edge-artifacts.ts` (C1) always generates robots.txt at build. security.txt's
 * lifecycle is mode-aware (`SECURITY_TXT_MODE`) and is checked separately by
 * `checkSecurityTxt`, since presence alone is not conformance for that file.
 */
export function checkArtifactPresence(relPaths: string[]): Issue[] {
  const set = new Set(relPaths.map((p) => p.replace(/\\/g, "/")));
  const required = ["dist/robots.txt"];
  const issues: Issue[] = [];
  for (const path of required) {
    if (!set.has(path)) {
      issues.push({
        severity: "warning",
        category: "missing-security-artifact",
        message: `Missing security artifact: ${path.replace(/^dist\//, "")}`,
        file: path,
      });
    }
  }
  return issues;
}

interface SecurityTxtFields {
  contactCount: number;
  expiresValues: string[];
  canonicalValues: string[];
  hasFinalNewline: boolean;
  hasReplacementChar: boolean;
}

function parseSecurityTxtFields(content: string): SecurityTxtFields {
  const lines = content.split("\n");
  const fieldValues = (name: string) =>
    lines
      .filter((l) => new RegExp(`^${name}:`, "i").test(l.trim()))
      .map((l) => l.trim().replace(new RegExp(`^${name}:\\s*`, "i"), ""));
  return {
    contactCount: fieldValues("Contact").length,
    expiresValues: fieldValues("Expires"),
    canonicalValues: fieldValues("Canonical"),
    hasFinalNewline: content.endsWith("\n"),
    hasReplacementChar: content.includes("�"),
  };
}

/**
 * State-aware security.txt check (#743): validates against the resolved `SECURITY_TXT_MODE`
 * rather than requiring unconditional presence. disabled-and-absent is silent; a mode/file
 * contradiction (disabled-but-published, generated-but-not-Anglesite's-own-output) is one
 * finding; otherwise the published content is parsed for RFC 9116 conformance — Contact present,
 * exactly one (non-expired) Expires, at most one Canonical (matching `SITE_URL`'s origin when
 * both are set), and a final newline.
 */
const RECOGNIZED_SECURITY_TXT_MODES = new Set(["generated", "manual", "disabled"]);

export function checkSecurityTxt(content: string | null, configContent: string, now: Date): Issue[] {
  const file = "dist/.well-known/security.txt";
  const rawMode = readConfigFromString(configContent, "SECURITY_TXT_MODE");
  const mode = resolveSecurityTxtMode(rawMode, readConfigFromString(configContent, "SECURITY_CONTACT"));

  // An unset key legitimately falls back to inference (see resolveSecurityTxtMode's own doc
  // comment) — but a non-empty, unrecognized value (e.g. a typo like "Generated") silently gets
  // the same fallback with no signal that the key was ignored. Surface that distinctly, then keep
  // evaluating with the inferred mode rather than short-circuiting on it.
  const modeIssues: Issue[] =
    rawMode !== undefined && rawMode.trim().length > 0 && !RECOGNIZED_SECURITY_TXT_MODES.has(rawMode)
      ? [
          {
            severity: "warning",
            category: "security-txt-issue",
            message: `SECURITY_TXT_MODE="${rawMode}" is not a recognized value (generated|manual|disabled) — falling back to inferring from SECURITY_CONTACT.`,
            file,
          },
        ]
      : [];

  if (mode === "disabled") {
    if (content === null) return modeIssues;
    return [
      ...modeIssues,
      {
        severity: "warning",
        category: "security-txt-issue",
        message: "SECURITY_TXT_MODE=disabled but dist/.well-known/security.txt was published.",
        file,
      },
    ];
  }

  if (mode === "generated" && content !== null && !isSecurityTxtMarkerOwned(content)) {
    return [
      ...modeIssues,
      {
        severity: "warning",
        category: "security-txt-issue",
        message: "SECURITY_TXT_MODE=generated but the published security.txt wasn't generated by Anglesite.",
        file,
      },
    ];
  }

  if (content === null) {
    return [
      ...modeIssues,
      {
        severity: "warning",
        category: "security-txt-issue",
        message:
          mode === "generated"
            ? "SECURITY_TXT_MODE=generated but dist/.well-known/security.txt is missing — check SECURITY_CONTACT is set to a usable contact."
            : "SECURITY_TXT_MODE=manual but dist/.well-known/security.txt is missing.",
        file,
      },
    ];
  }

  const issues: Issue[] = [...modeIssues];
  const fields = parseSecurityTxtFields(content);

  if (fields.contactCount === 0) {
    issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt has no Contact field.", file });
  }

  if (fields.expiresValues.length !== 1) {
    issues.push({
      severity: "warning",
      category: "security-txt-issue",
      message: `security.txt must have exactly one Expires field (found ${fields.expiresValues.length}).`,
      file,
    });
  } else {
    const expires = new Date(fields.expiresValues[0]);
    if (Number.isNaN(expires.getTime())) {
      issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt Expires value is not a valid date.", file });
    } else if (expires.getTime() < now.getTime()) {
      issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt Expires date has passed (stale).", file });
    }
  }

  if (fields.canonicalValues.length > 1) {
    issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt has more than one Canonical field.", file });
  } else if (fields.canonicalValues.length === 1) {
    let canonicalOrigin: string | null = null;
    try {
      const parsed = new URL(fields.canonicalValues[0]);
      canonicalOrigin = parsed.protocol === "https:" ? parsed.origin : null;
    } catch {
      canonicalOrigin = null;
    }
    if (canonicalOrigin === null) {
      issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt Canonical must be a valid HTTPS URL.", file });
    } else {
      const siteUrl = readConfigFromString(configContent, "SITE_URL");
      let siteOrigin: string | null = null;
      if (siteUrl) {
        try {
          siteOrigin = new URL(siteUrl).origin;
        } catch {
          siteOrigin = null;
        }
      }
      if (siteOrigin && siteOrigin !== canonicalOrigin) {
        issues.push({
          severity: "warning",
          category: "security-txt-issue",
          message: `security.txt Canonical origin (${canonicalOrigin}) does not match SITE_URL (${siteOrigin}).`,
          file,
        });
      }
    }
  }

  if (!fields.hasFinalNewline) {
    issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt does not end with a final newline.", file });
  }
  if (fields.hasReplacementChar) {
    issues.push({ severity: "warning", category: "security-txt-issue", message: "security.txt contains invalid UTF-8 (replacement character found).", file });
  }

  return issues;
}

/**
 * RFC 8461 MTA-STS policy check. A disabled site must not accidentally publish a policy; enabled
 * modes require an Anglesite-owned policy with exactly one version/mode/max_age, at least one MX,
 * and a max_age within the RFC's one-year upper bound. DNS is checked by the Domain settings
 * workflow because a static build has no authority to inspect the authoritative zone.
 */
export function checkMTAStsPolicy(content: string | null, configContent: string): Issue[] {
  const file = "dist/.well-known/mta-sts.txt";
  const rawMode = readConfigFromString(configContent, "MTA_STS_MODE");
  const mode = resolveMTAStsMode(rawMode);
  const issues: Issue[] = [];
  if (rawMode !== undefined && rawMode.trim().length > 0 && !["disabled", "testing", "enforce"].includes(rawMode)) {
    issues.push({ severity: "warning", category: "mta-sts-issue", message: `MTA_STS_MODE=\"${rawMode}\" is not a recognized value (disabled|testing|enforce).`, file });
  }
  if (mode === "disabled") {
    if (content !== null) issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA_STS_MODE=disabled but dist/.well-known/mta-sts.txt was published.", file });
    return issues;
  }
  if (normalizeMTAStsMX(readConfigFromString(configContent, "MTA_STS_MX")).length === 0) {
    issues.push({ severity: "warning", category: "mta-sts-issue", message: `MTA_STS_MODE=${mode} but MTA_STS_MX has no valid MX host.`, file });
  }
  if (content === null) {
    issues.push({ severity: "warning", category: "mta-sts-issue", message: `MTA_STS_MODE=${mode} but dist/.well-known/mta-sts.txt is missing.`, file });
    return issues;
  }
  if (!isMTAStsMarkerOwned(content)) {
    issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA_STS_MODE is enabled but the published MTA-STS policy was not generated by Anglesite.", file });
  }
  const values = (field: string) => content.split("\n")
    .filter((line) => new RegExp(`^${field}:`, "i").test(line.trim()))
    .map((line) => line.trim().replace(new RegExp(`^${field}:\\s*`, "i"), ""));
  const version = values("version");
  const policyMode = values("mode");
  const mx = values("mx");
  const maxAge = values("max_age");
  const normalizedMX = mx.map((host) => normalizeMTAStsMX(host));
  const mxHosts = normalizedMX.flat();
  if (version.length !== 1 || version[0] !== "STSv1") issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA-STS policy must contain exactly one version: STSv1 field.", file });
  if (policyMode.length !== 1 || policyMode[0] !== mode) issues.push({ severity: "warning", category: "mta-sts-issue", message: `MTA-STS policy mode must match MTA_STS_MODE=${mode}.`, file });
  if (mx.length === 0 || normalizedMX.some((hosts) => hosts.length !== 1) || new Set(mxHosts).size !== mxHosts.length) issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA-STS policy needs one valid, unique mx field per permitted MX host.", file });
  if (maxAge.length !== 1 || !/^\d{1,10}$/.test(maxAge[0]) || Number(maxAge[0]) > 31_557_600) issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA-STS policy must contain one max_age from 0 through 31557600.", file });
  if (!content.endsWith("\n")) issues.push({ severity: "warning", category: "mta-sts-issue", message: "MTA-STS policy does not end with a final newline.", file });
  return issues;
}

/**
 * RSL conformance check (#992). Unlike security.txt/MTA-STS, there's no lifecycle mode to
 * validate against — `rslActive` is a pure function of `publishRSL` and `SITE_URL`, so this only
 * checks that the four projections (`rsl.xml`, robots.txt `License:`, the `Link:` header, and —
 * implicitly — the pointer they all share) actually agree with each other and with that gate.
 * `BaseLayout.astro`'s `<link>` isn't checked here: it's per-page HTML, not a single build
 * artifact, and `licensing.build.test.ts` already asserts it end-to-end against a real build.
 */
export function checkRSL(
  rslActiveNow: boolean,
  expectedRslUrl: string | null,
  rslXmlContent: string | null,
  robotsContent: string,
  headersContent: string | null,
): Issue[] {
  const issues: Issue[] = [];
  const file = "dist/rsl.xml";
  const licenseDirective = robotsContent
    .split("\n")
    .find((line) => /^License:/i.test(line.trim()))
    ?.replace(/^License:\s*/i, "")
    .trim();
  const rslLinkHeader = headersContent?.includes('rel="license"; type="application/rsl+xml"')
    ? headersContent.match(/Link:\s*<([^>]+)>;\s*rel="license";\s*type="application\/rsl\+xml"/)?.[1]
    : undefined;

  if (!rslActiveNow) {
    if (rslXmlContent !== null) {
      issues.push({
        severity: "warning",
        category: "rsl-issue",
        message: "dist/rsl.xml was published, but RSL isn't active (publishRSL is off, or SITE_URL isn't a usable https URL).",
        file,
      });
    }
    if (licenseDirective) {
      issues.push({
        severity: "warning",
        category: "rsl-issue",
        message: "robots.txt has a License: directive, but RSL isn't active.",
        file: "dist/robots.txt",
      });
    }
    return issues;
  }

  if (rslXmlContent === null) {
    issues.push({
      severity: "warning",
      category: "rsl-issue",
      message: "publishRSL is on but dist/rsl.xml is missing — the policy may have nothing to declare (no default license and no stated usage preference).",
      file,
    });
  } else if (!/<rsl\s[^>]*xmlns="https:\/\/rslstandard\.org\/rsl"/.test(rslXmlContent)) {
    issues.push({
      severity: "error",
      category: "rsl-issue",
      message: "dist/rsl.xml doesn't declare the RSL namespace (xmlns=\"https://rslstandard.org/rsl\") on its root element.",
      file,
    });
  }

  if (!licenseDirective) {
    issues.push({
      severity: "warning",
      category: "rsl-issue",
      message: "RSL is active but robots.txt has no License: directive.",
      file: "dist/robots.txt",
    });
  } else if (expectedRslUrl && licenseDirective !== expectedRslUrl) {
    issues.push({
      severity: "error",
      category: "rsl-issue",
      message: `robots.txt License: (${licenseDirective}) doesn't match the site's rsl.xml URL (${expectedRslUrl}).`,
      file: "dist/robots.txt",
    });
  }

  if (!rslLinkHeader) {
    issues.push({
      severity: "warning",
      category: "rsl-issue",
      message: 'RSL is active but dist/_headers has no Link: rel="license" header.',
      file: "dist/_headers",
    });
  } else if (expectedRslUrl && rslLinkHeader !== expectedRslUrl) {
    issues.push({
      severity: "error",
      category: "rsl-issue",
      message: `dist/_headers Link: header (${rslLinkHeader}) doesn't match the site's rsl.xml URL (${expectedRslUrl}).`,
      file: "dist/_headers",
    });
  }

  return issues;
}

/**
 * Structural validation of `Source/anglesite.json` (#1173): the file parses as JSON, is a JSON
 * object, and declares a recognized schema version. Deliberately shallow — per-section field
 * validation is `DomainConfigStore`'s job (Swift-side, #1169) and the #1171 drift audit's; this
 * check exists only to fail loudly on a hand-edit that broke the file outright, since
 * `readAnglesiteConfig`'s tolerant reader would otherwise silently fall back to defaults and the
 * owner's declarations would vanish with no signal. `raw` is `null` when the file doesn't exist
 * — the normal "no declarations yet" case, not an issue. Returns at most one issue: each
 * structural problem is a prerequisite for checking the next (can't validate a version that
 * didn't parse), so there's nothing to gain from accumulating more than one.
 */
export function checkAnglesiteConfig(raw: string | null): Issue[] {
  const file = "anglesite.json";
  if (raw === null) return [];

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    return [{
      severity: "error",
      category: "anglesite-config-invalid",
      message: `anglesite.json is not valid JSON: ${err instanceof Error ? err.message : String(err)}`,
      file,
      remediation: "Fix the JSON syntax, or delete the file to reset your domain configuration declarations.",
    }];
  }

  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return [{
      severity: "error",
      category: "anglesite-config-invalid",
      message: "anglesite.json must contain a JSON object.",
      file,
      remediation: "Wrap the file's contents in a single JSON object (\"{ ... }\"), or delete it to reset your domain configuration declarations.",
    }];
  }

  const config = parsed as Record<string, unknown>;
  if ("version" in config && typeof config.version !== "number") {
    return [{
      severity: "error",
      category: "anglesite-config-invalid",
      message: `anglesite.json's "version" must be a number (found ${typeof config.version}).`,
      file,
      remediation: "Fix the \"version\" field, or remove it to default to the current schema version.",
    }];
  }

  const version = typeof config.version === "number" ? config.version : 1;
  if (!ANGLESITE_CONFIG_RECOGNIZED_VERSIONS.has(version)) {
    return [{
      severity: "error",
      category: "anglesite-config-invalid",
      message: `anglesite.json declares version ${version}, which this build doesn't recognize (supported: ${[...ANGLESITE_CONFIG_RECOGNIZED_VERSIONS].join(", ")}).`,
      file,
      remediation: "Update Anglesite to a version that supports this schema, or hand-edit \"version\" back to a supported value.",
    }];
  }

  return [];
}

/**
 * Validates `anglesite.json`'s `experimental.mcp` field when present (#1576): the flag gates a
 * real unauthenticated request-handling surface (the site's MCP server), so a malformed value
 * should fail loudly rather than the tolerant reader silently treating it as falsy. Mirrors
 * `checkAnglesiteConfig`'s shallow-validation shape; only runs meaningfully once that check has
 * already confirmed the document is well-formed JSON.
 */
export function checkExperimentalSection(raw: string | null): Issue[] {
  if (raw === null) return [];

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return []; // checkAnglesiteConfig already reports invalid JSON.
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return [];

  const experimental = (parsed as Record<string, unknown>).experimental;
  if (experimental === undefined) return [];
  if (typeof experimental !== "object" || experimental === null || Array.isArray(experimental)) {
    return [
      {
        severity: "error",
        category: "experimental-invalid",
        message: 'anglesite.json\'s "experimental" must be an object.',
        file: "anglesite.json",
        remediation: 'Wrap experimental flags in an object, e.g. "experimental": { "mcp": true }.',
      },
    ];
  }

  const mcp = (experimental as Record<string, unknown>).mcp;
  if (mcp !== undefined && typeof mcp !== "boolean") {
    return [
      {
        severity: "error",
        category: "experimental-invalid",
        message: `anglesite.json's "experimental.mcp" must be a boolean (found ${typeof mcp}).`,
        file: "anglesite.json",
        remediation: 'Set "experimental.mcp" to true or false, or remove it to leave the feature off.',
      },
    ];
  }

  return [];
}

const EXPERIMENT_ID_PATTERN = /^[A-Za-z0-9-]+$/;
const KNOWN_GOAL_KINDS = new Set(["pageview", "route", "scroll", "visible"]);
const CLIENT_GOAL_KINDS = new Set(["scroll", "visible"]);
const GOAL_BEACON_SCRIPT_DIST_PATH = `dist${GOAL_BEACON_SCRIPT_PATH}`;
const GOAL_BEACON_SCRIPT_TAG_PATTERN = new RegExp(
  `<script\\b[^>]*\\bsrc\\s*=\\s*["']${escapeRegExp(GOAL_BEACON_SCRIPT_PATH)}["'][^>]*>`,
  "i",
);

/**
 * `requireTrailingSlash` covers page routes: this template's Astro build emits directory-format
 * output (`distPathFor` maps both "/pricing" and "/pricing/" to the same
 * `dist/pricing/index.html`), so the gate's dist-file check passes either way — but at the edge,
 * `worker.ts` and `matchesGoal` do an exact `pathname ===` match against the *runtime* request
 * path, which Cloudflare's default trailing-slash canonicalization always gives a trailing slash
 * for a directory-format route. A page/variant.page/pageview-goal path missing the slash passes
 * this gate today but the experiment silently never fires at the edge. Route-kind goal paths
 * (API/action endpoints like "/api/contact") are a different shape — this codebase's convention
 * for them has no trailing slash (see worker.ts's ROUTES table) — so callers must NOT set this for
 * those.
 */
function experimentPathProblem(path: unknown, opts?: { requireTrailingSlash?: boolean }): string | null {
  if (typeof path !== "string" || path.length === 0) return "must be a non-empty string";
  if (!path.startsWith("/")) return 'must start with "/"';
  if (path.includes("..")) return 'must not contain ".."';
  if (path.includes("%")) return "must not contain percent-encoding";
  if (opts?.requireTrailingSlash && !path.endsWith("/")) {
    return 'must end with "/" (page routes build to a directory\'s index.html, and the runtime request path is canonicalized to match)';
  }
  return null;
}

function distPathFor(routePath: string): string {
  const withTrailingSlash = routePath.endsWith("/") ? routePath : `${routePath}/`;
  return withTrailingSlash === "/" ? "dist/index.html" : `dist${withTrailingSlash}index.html`;
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function tryParsePathname(href: string): string | null {
  try {
    return new URL(href, "https://experiments.invalid").pathname;
  } catch {
    return null;
  }
}

// Isolates each whole tag first, then tests attributes independently within it — same idiom as
// checkSRI/checkExternalLinkRel above — so a single regex spanning two attributes never depends
// on which one appears first in the source markup.
function findCanonicalHref(html: string): string | null {
  const tagPattern = /<link\b[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = tagPattern.exec(html)) !== null) {
    const tag = m[0];
    if (!/\brel\s*=\s*["']canonical["']/i.test(tag)) continue;
    const hrefMatch = tag.match(/\bhref\s*=\s*["']([^"']+)["']/i);
    if (hrefMatch) return hrefMatch[1];
  }
  return null;
}

function hasNoindexRobotsMeta(html: string): boolean {
  const tagPattern = /<meta\b[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = tagPattern.exec(html)) !== null) {
    const tag = m[0];
    if (!/\bname\s*=\s*["']robots["']/i.test(tag)) continue;
    const contentMatch = tag.match(/\bcontent\s*=\s*["']([^"']*)["']/i);
    if (contentMatch && /\bnoindex\b/i.test(contentMatch[1])) return true;
  }
  return false;
}

// Leaf (last, target) simple-selector shapes GoalSelectorBuilder's Swift-side picker can produce.
// A trailing `:nth-child(n)` structural pseudo-class carries no attribute/content signal a regex
// can verify, so it's stripped before matching and falls through to the bare-tag check below.
const LEAF_PSEUDO_SUFFIX_PATTERN = /:nth-child\(\d+\)$/;
const LEAF_ATTR_PATTERN = /^\[([\w-]+)="([^"]*)"\]$/;
const LEAF_ID_PATTERN = /^#([\w-]+)$/;
const LEAF_ROLE_ARIA_PATTERN = /^\[role="([^"]*)"\]\[aria-label="([^"]*)"\]$/;
const LEAF_TAG_CLASSES_PATTERN = /^([a-z0-9]+)((?:\.[\w-]+)*)$/;

/**
 * Best-effort check that `selector`'s LAST (leaf) simple-selector component resolves against
 * `html` — same regex-tag-isolation idiom as `findCanonicalHref`/`hasNoindexRobotsMeta` above,
 * deliberately not a full CSS selector engine (no new dependency; see CONTRIBUTING.md's
 * no-new-dependencies rule). This only verifies the target element's own attributes/id/classes/tag
 * name appear somewhere in the built HTML — it does not verify the combinator chain's ancestor
 * relationships (e.g. a "ul > li.item" selector only confirms an `li.item` exists *somewhere*, not
 * that it's a child of a `ul`). That's an intentional, documented simplification: the beacon's
 * `document.querySelector` needs the leaf element to exist at all for the goal to ever have a
 * chance of firing, which is the failure class this check guards against.
 */
function selectorLikelyMatchesHtml(html: string, selector: string): boolean {
  const leaf = (selector.split(" > ").pop() ?? selector).replace(LEAF_PSEUDO_SUFFIX_PATTERN, "");
  const tagPattern = /<[a-zA-Z][^>]*>/g;
  let m: RegExpExecArray | null;

  const attrMatch = leaf.match(LEAF_ATTR_PATTERN);
  const idMatch = leaf.match(LEAF_ID_PATTERN);
  const roleAriaMatch = leaf.match(LEAF_ROLE_ARIA_PATTERN);
  const tagClassesMatch = leaf.match(LEAF_TAG_CLASSES_PATTERN);

  while ((m = tagPattern.exec(html)) !== null) {
    const tag = m[0];
    if (attrMatch && new RegExp(`\\b${attrMatch[1]}\\s*=\\s*["']${escapeRegExp(attrMatch[2])}["']`).test(tag)) return true;
    if (idMatch && new RegExp(`\\bid\\s*=\\s*["']${escapeRegExp(idMatch[1])}["']`).test(tag)) return true;
    if (
      roleAriaMatch &&
      new RegExp(`\\brole\\s*=\\s*["']${escapeRegExp(roleAriaMatch[1])}["']`).test(tag) &&
      new RegExp(`\\baria-label\\s*=\\s*["']${escapeRegExp(roleAriaMatch[2])}["']`).test(tag)
    )
      return true;
    if (tagClassesMatch) {
      const [, tagName, dotClasses] = tagClassesMatch;
      const classes = dotClasses.split(".").filter(Boolean);
      const tagMatches = new RegExp(`^<${tagName}\\b`, "i").test(tag);
      const classMatch = tag.match(/\bclass\s*=\s*["']([^"']*)["']/i);
      const tagClasses = classMatch ? classMatch[1].split(/\s+/) : [];
      if (tagMatches && classes.every((c) => tagClasses.includes(c))) return true;
      if (tagMatches && classes.length === 0) return true; // bare tag / tag:nth-child(n) fallback
    }
  }
  return false;
}

/**
 * Parses just enough of `anglesiteConfigRaw` to find the one well-formed running experiment's
 * `page`/`variant.page` pair, or `null` on ANY problem (missing, malformed JSON, no experiments,
 * zero or multiple running, malformed page/variant/variant.page, etc.) — a cheap, best-effort
 * lookup for `scan()` to decide what dist files are worth reading, not a second validator. Full
 * validation of the config, including of `page`/`variant.page` themselves, still happens in
 * `checkExperiments`. Shared by `runningExperimentControlDistPath`/`runningExperimentVariantDistPath`
 * below so both resolve the same running experiment.
 */
function parseSingleRunningExperiment(anglesiteConfigRaw: string | null): { page: string; variantPage: string } | null {
  if (anglesiteConfigRaw === null) return null;
  try {
    const parsed: unknown = JSON.parse(anglesiteConfigRaw);
    if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return null;

    const experimentsSection = (parsed as Record<string, unknown>).experiments;
    if (typeof experimentsSection !== "object" || experimentsSection === null) return null;

    const active = (experimentsSection as Record<string, unknown>).active;
    if (!Array.isArray(active)) return null;

    const runningEntries = active.filter(
      (entry): entry is Record<string, unknown> =>
        typeof entry === "object" && entry !== null && !Array.isArray(entry) && entry.status === "running",
    );
    if (runningEntries.length !== 1) return null;

    const running = runningEntries[0];
    const page = running.page;
    if (typeof page !== "string" || page.length === 0) return null;

    const variant = running.variant;
    if (typeof variant !== "object" || variant === null || Array.isArray(variant)) return null;

    const variantPage = (variant as Record<string, unknown>).page;
    if (typeof variantPage !== "string" || variantPage.length === 0) return null;

    return { page, variantPage };
  } catch {
    return null;
  }
}

/** The built dist path of the running experiment's own (control) page — see
 *  `parseSingleRunningExperiment`'s doc comment for the resolution/error contract. */
export function runningExperimentControlDistPath(anglesiteConfigRaw: string | null): string | null {
  const running = parseSingleRunningExperiment(anglesiteConfigRaw);
  return running ? distPathFor(running.page) : null;
}

/** The built dist path of the running experiment's variant page — see
 *  `parseSingleRunningExperiment`'s doc comment for the resolution/error contract. */
export function runningExperimentVariantDistPath(anglesiteConfigRaw: string | null): string | null {
  const running = parseSingleRunningExperiment(anglesiteConfigRaw);
  return running ? distPathFor(running.variantPage) : null;
}

/**
 * Validates the `experiments` section of `anglesite.json` (#1270 slices 1-2) and, for the one
 * running experiment (if any), that its edge machinery is actually built and wired — a page,
 * variant, or pageview-goal path that doesn't exist in `dist/`, a variant missing its
 * canonical/noindex/sitemap-exclusion, or (for a "scroll"/"visible" goal) either arm missing the
 * goal beacon script/tag, is exactly the class of misconfiguration that burns real traffic
 * silently for a week before anyone notices (design doc §6). Runs after `checkAnglesiteConfig` has
 * already confirmed the document parses as a JSON object with a recognized version — this function
 * re-parses defensively but returns no issues of its own for a document `checkAnglesiteConfig`
 * already flagged, so the two never double-report the same root cause.
 */
export function checkExperiments(
  anglesiteConfigRaw: string | null,
  distFiles: Set<string>,
  variantHtmlContent: string | null,
  sitemapContent: string | null,
  controlHtmlContent: string | null = null,
): Issue[] {
  if (anglesiteConfigRaw === null) return [];

  let parsed: unknown;
  try {
    parsed = JSON.parse(anglesiteConfigRaw);
  } catch {
    return []; // checkAnglesiteConfig already reports invalid JSON.
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return [];

  const config = parsed as Record<string, unknown>;
  const experimentsSection = config.experiments;
  if (typeof experimentsSection !== "object" || experimentsSection === null) return [];

  const active = (experimentsSection as Record<string, unknown>).active;
  if (active === undefined) return [];
  if (!Array.isArray(active)) {
    return [
      {
        severity: "error",
        category: "experiments-invalid",
        message: 'anglesite.json\'s "experiments.active" must be an array.',
        file: "anglesite.json",
        remediation: 'Wrap the experiment entries in an array, or remove "experiments" to disable A/B testing.',
      },
    ];
  }

  const issues: Issue[] = [];
  const runningExperiments: Record<string, unknown>[] = [];

  active.forEach((rawEntry, index) => {
    const label = `experiments.active[${index}]`;
    if (typeof rawEntry !== "object" || rawEntry === null || Array.isArray(rawEntry)) {
      issues.push({ severity: "error", category: "experiments-invalid", message: `${label} must be an object.`, file: "anglesite.json" });
      return;
    }
    const entry = rawEntry as Record<string, unknown>;

    if (typeof entry.id !== "string" || !EXPERIMENT_ID_PATTERN.test(entry.id)) {
      issues.push({
        severity: "error",
        category: "experiments-invalid",
        message: `${label}.id must match ${EXPERIMENT_ID_PATTERN} (found ${JSON.stringify(entry.id)}).`,
        file: "anglesite.json",
      });
    }

    const pageProblem = experimentPathProblem(entry.page, { requireTrailingSlash: true });
    if (pageProblem) {
      issues.push({ severity: "error", category: "experiments-invalid", message: `${label}.page ${pageProblem}.`, file: "anglesite.json" });
    }

    const variant = entry.variant as Record<string, unknown> | undefined;
    if (typeof variant !== "object" || variant === null) {
      issues.push({ severity: "error", category: "experiments-invalid", message: `${label}.variant must be an object.`, file: "anglesite.json" });
    } else {
      if (typeof variant.id !== "string" || !EXPERIMENT_ID_PATTERN.test(variant.id)) {
        issues.push({
          severity: "error",
          category: "experiments-invalid",
          message: `${label}.variant.id must match ${EXPERIMENT_ID_PATTERN} (found ${JSON.stringify(variant.id)}).`,
          file: "anglesite.json",
        });
      } else if (variant.id === "control") {
        issues.push({
          severity: "error",
          category: "experiments-invalid",
          message: `${label}.variant.id must not be "control" — "control" is reserved for the unmodified page. A variant sharing that id is indistinguishable from control once assigned, silently breaking assignment stickiness.`,
          file: "anglesite.json",
        });
      }
      const variantPageProblem = experimentPathProblem(variant.page, { requireTrailingSlash: true });
      if (variantPageProblem) {
        issues.push({
          severity: "error",
          category: "experiments-invalid",
          message: `${label}.variant.page ${variantPageProblem}.`,
          file: "anglesite.json",
        });
      }
    }

    if (typeof entry.split !== "number" || entry.split <= 0 || entry.split >= 1) {
      issues.push({
        severity: "error",
        category: "experiments-invalid",
        message: `${label}.split must be a number strictly between 0 and 1 (found ${JSON.stringify(entry.split)}).`,
        file: "anglesite.json",
      });
    }

    if (entry.status !== "draft" && entry.status !== "running") {
      issues.push({
        severity: "error",
        category: "experiments-invalid",
        message: `${label}.status must be "draft" or "running" (found ${JSON.stringify(entry.status)}).`,
        file: "anglesite.json",
      });
    }

    const goal = entry.goal as Record<string, unknown> | undefined;
    if (typeof goal !== "object" || goal === null) {
      issues.push({ severity: "error", category: "experiments-invalid", message: `${label}.goal must be an object.`, file: "anglesite.json" });
    } else if (!KNOWN_GOAL_KINDS.has(goal.kind as string)) {
      issues.push({
        severity: "error",
        category: "experiments-invalid",
        message: `${label}.goal.kind must be one of pageview, route, scroll, visible (found ${JSON.stringify(goal.kind)}).`,
        file: "anglesite.json",
      });
    } else if (goal.kind === "pageview" || goal.kind === "route") {
      // Only "pageview" goals are page routes (Astro directory-format output); "route" goals are
      // API/action endpoints, which this codebase never gives a trailing slash (see worker.ts's
      // ROUTES table) — see experimentPathProblem's doc comment.
      const goalPathProblem = experimentPathProblem(goal.path, { requireTrailingSlash: goal.kind === "pageview" });
      if (goalPathProblem) {
        issues.push({ severity: "error", category: "experiments-invalid", message: `${label}.goal.path ${goalPathProblem}.`, file: "anglesite.json" });
      }
    } else if (goal.kind === "scroll") {
      if (typeof goal.depth !== "number" || goal.depth < 1 || goal.depth > 100) {
        issues.push({
          severity: "error",
          category: "experiments-invalid",
          message: `${label}.goal.depth must be a number between 1 and 100 (found ${JSON.stringify(goal.depth)}).`,
          file: "anglesite.json",
        });
      }
    } else {
      // goal.kind === "visible"
      if (typeof goal.selector !== "string" || goal.selector.trim().length === 0) {
        issues.push({
          severity: "error",
          category: "experiments-invalid",
          message: `${label}.goal.selector must be a non-empty string (found ${JSON.stringify(goal.selector)}).`,
          file: "anglesite.json",
        });
      }
    }

    if (entry.status === "running") runningExperiments.push(entry);
  });

  if (runningExperiments.length > 1) {
    issues.push({
      severity: "error",
      category: "experiments-invalid",
      message: `Only one experiment may be "running" at a time (found ${runningExperiments.length}).`,
      file: "anglesite.json",
      remediation: "Conclude or pause the other running experiments before starting a new one.",
    });
  }

  const running = runningExperiments[0];
  if (!running || issues.some((issue) => issue.severity === "error")) return issues;

  // Below here, `running`'s own fields are already known well-formed (no error pushed for it
  // above), so it's safe to build dist-file checks against them.
  const page = running.page as string;
  const variant = running.variant as Record<string, unknown>;
  const variantPage = variant.page as string;
  const goal = running.goal as Record<string, unknown>;

  for (const [routePath, roleLabel] of [
    [page, "page"],
    [variantPage, "variant.page"],
  ] as const) {
    const distPath = distPathFor(routePath);
    if (!distFiles.has(distPath)) {
      issues.push({
        severity: "error",
        category: "experiments-not-built",
        message: `Running experiment's ${roleLabel} ("${routePath}") has no built page at ${distPath}.`,
        file: distPath,
        remediation: "Build the site before deploying, or check the route matches an actual page.",
      });
    }
  }

  if (goal.kind === "pageview") {
    const goalPath = goal.path as string;
    const goalDistPath = distPathFor(goalPath);
    if (!distFiles.has(goalDistPath)) {
      issues.push({
        severity: "error",
        category: "experiments-not-built",
        message: `Running experiment's pageview goal ("${goalPath}") has no built page at ${goalDistPath}.`,
        file: goalDistPath,
        remediation: "Build the site before deploying, or check the goal path matches an actual page.",
      });
    }
  }

  if (variantHtmlContent !== null) {
    const canonicalHref = findCanonicalHref(variantHtmlContent);
    const canonicalPath = canonicalHref ? tryParsePathname(canonicalHref) : null;
    if (canonicalPath !== page) {
      issues.push({
        severity: "error",
        category: "experiments-variant-seo",
        message: `Variant page ("${variantPage}") must carry rel="canonical" pointing at the control page ("${page}").`,
        file: distPathFor(variantPage),
        remediation: 'Add <link rel="canonical"> to the variant page pointing at the control page.',
      });
    }
    if (!hasNoindexRobotsMeta(variantHtmlContent)) {
      issues.push({
        severity: "error",
        category: "experiments-variant-seo",
        message: `Variant page ("${variantPage}") must carry a noindex robots meta tag.`,
        file: distPathFor(variantPage),
        remediation: 'Add <meta name="robots" content="noindex"> to the variant page.',
      });
    }
  }

  if (sitemapContent !== null && new RegExp(escapeRegExp(variantPage)).test(sitemapContent)) {
    issues.push({
      severity: "error",
      category: "experiments-variant-seo",
      message: `Variant page ("${variantPage}") must be excluded from the sitemap.`,
      file: "dist/sitemap.xml",
      remediation: "Exclude the variant route from sitemap generation.",
    });
  }

  // Client-side goals (#1270 slice 2) can never fire without the beacon script actually built and
  // referenced from both arms — a variant/control page missing the tag is the same class of
  // silent-traffic-burn misconfiguration the checks above guard against for edge-visible goals.
  if (CLIENT_GOAL_KINDS.has(goal.kind as string)) {
    if (!distFiles.has(GOAL_BEACON_SCRIPT_DIST_PATH)) {
      issues.push({
        severity: "error",
        category: "experiments-goal-beacon",
        message: `Running experiment's "${goal.kind}" goal needs the goal beacon script, but no built file exists at ${GOAL_BEACON_SCRIPT_DIST_PATH}.`,
        file: GOAL_BEACON_SCRIPT_DIST_PATH,
        remediation: "Confirm public/x/goal-beacon.js ships with the site and rebuild.",
      });
    }

    for (const [html, roleLabel, distPath] of [
      [controlHtmlContent, "control page", distPathFor(page)],
      [variantHtmlContent, "variant page", distPathFor(variantPage)],
    ] as const) {
      if (html !== null && !GOAL_BEACON_SCRIPT_TAG_PATTERN.test(html)) {
        issues.push({
          severity: "error",
          category: "experiments-goal-beacon",
          message: `Running experiment's ${roleLabel} ("${roleLabel === "control page" ? page : variantPage}") must include the goal beacon <script src="${GOAL_BEACON_SCRIPT_PATH}"> tag — its "${goal.kind}" goal can never fire without it.`,
          file: distPath,
          remediation: "Confirm the page renders through BaseLayout, so the beacon is injected for a running client-side-goal experiment.",
        });
      }
    }
  }

  // A "visible" goal's selector must actually resolve against BOTH built pages — the owner picks
  // it against the dev-server preview (Anglesite app, #1270 slice 5), which is not guaranteed to
  // match the production build's DOM 1:1 (Astro's dev-time scoped-class hashes, in particular). A
  // selector that only ever matched the preview is a goal that silently never fires — the same
  // failure class the beacon-tag check above guards against.
  if (goal.kind === "visible" && typeof goal.selector === "string") {
    const selector = goal.selector;
    for (const [html, roleLabel, distPath] of [
      [controlHtmlContent, "control page", distPathFor(page)],
      [variantHtmlContent, "variant page", distPathFor(variantPage)],
    ] as const) {
      if (html !== null && !selectorLikelyMatchesHtml(html, selector)) {
        issues.push({
          severity: "error",
          category: "experiments-goal-beacon",
          message: `Running experiment's "visible" goal selector (${JSON.stringify(selector)}) doesn't match anything in the built ${roleLabel} ("${roleLabel === "control page" ? page : variantPage}") — this goal can never fire.`,
          file: distPath,
          remediation: "Re-pick the element in the app, or hand-edit the selector to match markup that exists in the built page.",
        });
      }
    }
  }

  return issues;
}

/** The checks a public file in a vendored chunk skips: its bytes are a dependency's, not the owner's. */
const VENDORED_PII_CATEGORIES = new Set(["pii-email", "pii-phone"]);

/**
 * `checkPII` for one public file, with the vendored relaxation applied: a chunk the build manifest
 * lists as wholly dependency code (EmDash's admin UI) skips the email and phone patterns, which
 * match its placeholder addresses and minified numeric constants. Its SSN check, and every other
 * check, still run. `published` is what `publishedContacts` read from the site.
 */
export function checkPublicPII(content: string, rel: string, vendored: boolean, published?: PublishedContacts): Issue[] {
  const issues = checkPII(content, rel, published);
  if (vendored) return issues.filter((i) => !VENDORED_PII_CATEGORIES.has(i.category));
  return issues.map((i) => (PUBLIC_CONTACT_REMEDIATIONS[i.category] ? { ...i, remediation: PUBLIC_CONTACT_REMEDIATIONS[i.category] } : i));
}

/** How the owner says an address or a number is meant to be public. */
const PUBLIC_CONTACT_REMEDIATIONS: Record<string, string | undefined> = {
  "pii-email": `If you want everyone to see this address, set it as "email" in ${PROFILE_PATH}.`,
  "pii-phone": `If you want everyone to see this number, open your About page in Anglesite and enter it as the business's telephone.`,
};

/**
 * What the owner put on the site to be public: the email and phone number in its profile
 * (`src/data/profile.json`), which `Hcard.astro` shows on every page, and the phone number in the
 * business details of its About page (`src/pages/about.md`), which `VisitDetails.astro` shows. So the
 * PII check accepts those wherever they appear, such as a feed's `<author><email>` (#2676), and
 * stops at every other one.
 */
export function publishedContacts(profileRaw: string | null, aboutRaw: string | null): PublishedContacts {
  const profile = profileContacts(profileRaw);
  const about = profileContacts(JSON.stringify({ telephone: businessTelephone(aboutRaw) }));
  return { emails: profile.emails, phones: new Set([...profile.phones, ...about.phones]) };
}

/**
 * The phone number in the About page's frontmatter, or nothing. Only a page that says it has the
 * business's details (`type: businessProfile`) counts, and only this field, never the page's text.
 * This script runs without the site's packages, so it reads the two lines as the app writes them:
 * plain or in quotes.
 */
function businessTelephone(aboutRaw: string | null): string {
  const frontmatter = aboutRaw?.match(/^\uFEFF?---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/)?.[1] ?? "";
  const field = (name: string) => {
    const value = frontmatter.match(new RegExp(`^${name}:[ \\t]*(.*)$`, "m"))?.[1].trim() ?? "";
    return value.match(/^(["'])(.*)\1(?:\s+#.*)?$/)?.[2] ?? value.replace(/\s+#.*$/, "");
  };
  return field("type") === "businessProfile" ? field("telephone") : "";
}

/**
 * The email and phone number in a profile. A phone number is compared by its last ten digits,
 * without an extension, so its separators and country code don't matter. A file that is missing or
 * doesn't parse publishes nothing.
 */
export function profileContacts(profileRaw: string | null): PublishedContacts {
  let profile: { email?: unknown; telephone?: unknown } | null = null;
  try {
    profile = profileRaw === null ? null : JSON.parse(profileRaw);
  } catch {
    // Not JSON: nothing is published.
  }
  const email = typeof profile?.email === "string" ? profile.email.trim().toLowerCase() : "";
  const telephone = ["string", "number"].includes(typeof profile?.telephone) ? String(profile?.telephone) : "";
  const digits = telephone.replace(/(?:x|ext|#).*$/i, "").replace(/\D/g, "");
  return { emails: new Set(email === "" ? [] : [email]), phones: new Set(digits.length < 10 ? [] : [digits.slice(-10)]) };
}

/**
 * The deploy layer's checks on a server-rendered build (#2055 slice 2). The publish gate is the
 * site's real gate (ADR § Gate, layer 2), so a Worker that doesn't run it must not deploy:
 *
 * - The build manifest must exist and parse (it's written by the pinned
 *   `anglesite-build-manifest.ts` integration, which the site's config registers).
 * - Every `REQUIRED_GATE_MODULES` source must be in the server bundle, built from exactly the
 *   file the site has now. `currentHashes` holds the SHA-256 of each on disk (null: missing). The
 *   app's D5 hash pin holds those files to the app's own copies.
 * - The manifest must record `gateRegistered: true`: the build saw EmDash's generated plugin list
 *   register the `anglesite-gate` descriptor, not merely a bundled plugin module.
 */
export function checkServerBuild(
  manifestRaw: string | null,
  currentHashes: Record<string, string | null>,
  file: string = BUILD_MANIFEST_PATH,
): Issue[] {
  const issues: Issue[] = [];
  let manifest: { version?: unknown; gateModules?: unknown; gateRegistered?: unknown } | null = null;
  if (manifestRaw !== null) {
    try {
      manifest = JSON.parse(manifestRaw);
    } catch {
      manifest = null;
    }
  }
  const gateModules =
    manifest && manifest.version === 1 && manifest.gateModules && typeof manifest.gateModules === "object"
      ? (manifest.gateModules as Record<string, unknown>)
      : null;
  if (gateModules === null) {
    issues.push({
      severity: "error",
      category: "publish-gate-missing",
      message: manifestRaw === null
        ? "The server build has no build manifest, so it can't show that the publishing safety check is built in."
        : "The server build's manifest is unreadable, so it can't show that the publishing safety check is built in.",
      file,
      remediation: "Rebuild the site with its astro.config.ts registering anglesite-build-manifest.",
    });
    return issues;
  }
  for (const path of REQUIRED_GATE_MODULES) {
    const built = gateModules[path];
    const current = currentHashes[path] ?? null;
    if (typeof built !== "string") {
      issues.push({
        severity: "error",
        category: "publish-gate-missing",
        message: `The server bundle doesn't include ${path}, so articles could be published without the safety check.`,
        file,
        remediation: "Register anglesite-gate in astro.config.ts from ./scripts/emdash-gate/plugin.ts and rebuild.",
      });
    } else if (current === null || built !== current) {
      issues.push({
        severity: "error",
        category: "publish-gate-mismatch",
        message: `The server bundle was built from a different ${path} than the site has now.`,
        file,
        remediation: "Rebuild the site so the Worker runs the pinned safety check.",
      });
    }
  }
  if (manifest?.gateRegistered !== true) {
    issues.push({
      severity: "error",
      category: "publish-gate-missing",
      message: "The server bundle doesn't register the anglesite-gate plugin, so articles could be published without the safety check.",
      file,
      remediation: "Register anglesite-gate in astro.config.ts's EmDash plugins and rebuild.",
    });
  }
  return issues;
}

async function readOrNull(path: string): Promise<string | null> {
  return readFile(path, "utf-8").catch((e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? null : Promise.reject(e)));
}

/** The server bundle's share of the scan: secrets in every module, and the publish gate. */
async function scanServerBuild(output: BuildOutput): Promise<Issue[]> {
  const issues: Issue[] = [];
  const serverDir = output.serverDir!;
  const serverFiles = await stat(serverDir).then(() => walk(serverDir), () => null);
  for await (const file of serverFiles ?? []) {
    if (!/\.(m?js|json)$/i.test(file)) continue;
    issues.push(...checkSecrets(await readFile(file, "utf-8"), relative(process.cwd(), file)));
  }
  const currentHashes: Record<string, string | null> = {};
  for (const path of REQUIRED_GATE_MODULES) {
    // Raw bytes, as the build manifest hashes them.
    const bytes = await readFile(join(process.cwd(), path)).catch((e: NodeJS.ErrnoException) =>
      e.code === "ENOENT" ? null : Promise.reject(e),
    );
    currentHashes[path] = bytes === null ? null : sha256(bytes);
  }
  const manifestRaw = await readOrNull(output.buildManifest!);
  issues.push(...checkServerBuild(manifestRaw, currentHashes, relative(process.cwd(), output.buildManifest!)));
  return issues;
}

/** Vendored public chunks from the build manifest, as `dist/…` paths. Empty for a static site. */
function vendoredPublicPaths(manifestRaw: string | null): Set<string> {
  try {
    const chunks = manifestRaw === null ? [] : JSON.parse(manifestRaw).vendoredClientChunks;
    return new Set(Array.isArray(chunks) ? chunks.filter((c): c is string => typeof c === "string").map((c) => `dist/${c}`) : []);
  } catch {
    return new Set();
  }
}

async function scan(): Promise<Issue[]> {
  const issues: Issue[] = [];

  // Independent of dist/ — anglesite.json lives at the site root, so this runs even when
  // there's nothing built yet to scan below.
  const anglesiteConfigContent = await readFile(ANGLESITE_CONFIG_FILE, "utf-8").catch(
    (e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? null : Promise.reject(e)),
  );
  issues.push(...checkAnglesiteConfig(anglesiteConfigContent));
  issues.push(...checkExperimentalSection(anglesiteConfigContent));
  // The opt-in punctuation check (#2557) reads the Markdown source, so it runs in both modes,
  // before either walks anything. Advisory only, and it reports nothing where it can't run.
  issues.push(...(await checkTypographySource(process.cwd())));

  if (SOURCE_MODE) {
    // The push-gate subset (#1959): `scanSourceTree` covers both restricted-content-in-
    // src/content (folded in via `contentDir`) and the whole-tree dotenv/secret sweep in one
    // walk — no separate `walk(SOURCE_CONTENT_DIR)` pass re-reading the same files a second time
    // (PR #1981 review). Nothing here needs a build.
    issues.push(...(await scanSourceTree(process.cwd(), { contentDir: SOURCE_CONTENT_DIR })));
    return issues;
  }

  // `--source` reads it in its own walk, above.
  const envSchema = await readOrNull(join(process.cwd(), ENV_SCHEMA_FILE));
  if (envSchema !== null) issues.push(...checkEnvSchema(envSchema));

  try {
    for await (const file of walk(SOURCE_CONTENT_DIR)) {
      if (!/\.(md|mdx|json)$/i.test(file)) continue;
      const content = await readFile(file, "utf-8");
      issues.push(...checkNoRestrictedContentInSource(relative(process.cwd(), file), content));
    }
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== "ENOENT") throw e;
  }

  // Server-rendered: the static checks read the public files in Build Output v1's assets/, and
  // report them under the dist/… paths they're served
  // at, so every check below applies unchanged. `resolveBuildOutput` takes the layout from the
  // installed adapter, or else from any file only a server build writes, so a renamed or missing
  // Worker entry can't drop the build back to static mode (and past the publish-gate checks); it
  // is a failure of its own.
  const output = resolveBuildOutput(process.cwd());
  const serverRendered = output.layout !== "static";
  if (!serverRendered) {
    try {
      await stat(DIST_DIR);
    } catch {
      issues.push({ severity: "warning", category: "missing-security-artifact", message: "No dist/ directory found — nothing to scan." });
      return issues;
    }
  }
  const exists = (path: string) => stat(path).then(() => true, () => false);
  if (output.serverEntry !== null && !(await exists(output.serverEntry))) {
    const entry = relative(process.cwd(), output.serverEntry);
    issues.push({
      severity: "error",
      category: "server-build-incomplete",
      message: `The build is server-rendered but has no Worker entry at ${entry}.`,
      file: entry,
      remediation: "Rebuild the site; if the adapter now names its entry differently, update build-output.ts.",
    });
  }
  const publicDir = output.publicDir;
  if (serverRendered && !(await exists(publicDir))) {
    const dir = relative(process.cwd(), publicDir);
    issues.push({
      severity: "error",
      category: "server-build-incomplete",
      message: `The build is server-rendered but has no public files at ${dir}.`,
      file: dir,
      remediation: "Rebuild the site.",
    });
    return issues;
  }
  const publicRel = (file: string) => (serverRendered ? join("dist", relative(publicDir, file)) : relative(process.cwd(), file));
  const vendored = serverRendered ? vendoredPublicPaths(await readOrNull(output.buildManifest!)) : new Set<string>();
  if (serverRendered) issues.push(...(await scanServerBuild(output)));

  const headersContent = await readFile(join(publicDir, "_headers"), "utf-8").catch((e: NodeJS.ErrnoException) =>
    e.code === "ENOENT" ? null : Promise.reject(e),
  );
  const configContent = await readFile(CONFIG_FILE, "utf-8").catch((e: NodeJS.ErrnoException) =>
    e.code === "ENOENT" ? "" : Promise.reject(e),
  );
  issues.push(...checkHeaders(headersContent, configContent));
  const scriptPolicy = inlineScriptPolicy(cspFromHeaders(headersContent));
  const attributePolicy = inlineAttributePolicy(cspFromHeaders(headersContent));

  const securityTxtContent = await readFile(join(publicDir, ".well-known", "security.txt"), "utf-8").catch(
    (e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? null : Promise.reject(e)),
  );
  issues.push(...checkSecurityTxt(securityTxtContent, configContent, new Date()));
  const mtaStsContent = await readFile(join(publicDir, ".well-known", "mta-sts.txt"), "utf-8").catch(
    (e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? null : Promise.reject(e)),
  );
  issues.push(...checkMTAStsPolicy(mtaStsContent, configContent));

  const robotsContent = await readFile(join(publicDir, "robots.txt"), "utf-8").catch(
    (e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? "" : Promise.reject(e)),
  );
  const rslXmlContent = await readFile(join(publicDir, "rsl.xml"), "utf-8").catch(
    (e: NodeJS.ErrnoException) => (e.code === "ENOENT" ? null : Promise.reject(e)),
  );
  const { policy: licensingPolicy } = readLicensingPolicy(process.cwd());
  const siteUrl = readConfigFromString(configContent, "SITE_URL");
  issues.push(
    ...checkRSL(
      rslActive(licensingPolicy, siteUrl),
      rslFileUrl(siteUrl),
      rslXmlContent,
      robotsContent,
      headersContent,
    ),
  );

  // An EmDash site's `/sitemap.xml` is a sitemap index rendered on request, and its pages are
  // listed in the prerendered `sitemap-pages.xml` (#2133), so that is the file to check there.
  const readSitemap = (name: string) =>
    readFile(join(publicDir, name), "utf-8").catch((e: NodeJS.ErrnoException) =>
      e.code === "ENOENT" ? null : Promise.reject(e),
    );
  const sitemapContent = (await readSitemap("sitemap-pages.xml")) ?? (await readSitemap("sitemap.xml"));
  // Only ever two files' content is needed out of the whole walk below — the running
  // experiment's own (control) page and its variant page, if there is one — so these are
  // computed up front rather than retaining every built HTML file's content in memory (#1513
  // final review). The control page's content is only used by the client-side-goal beacon-tag
  // check (§6); every other running-experiment check only ever needed the variant's.
  const controlDistPath = runningExperimentControlDistPath(anglesiteConfigContent);
  const variantDistPath = runningExperimentVariantDistPath(anglesiteConfigContent);
  let controlHtmlContent: string | null = null;
  let variantHtmlContent: string | null = null;

  const published = publishedContacts(
    await readOrNull(join(process.cwd(), PROFILE_PATH)), await readOrNull(join(process.cwd(), ABOUT_PATH)));
  const relPaths: string[] = [];

  for await (const file of walk(publicDir)) {
    // A list of feeds (#2825): a feed's address can hold a key. Not the PII checks, because feed
    // readers write the owner's address in it, and numbers in feed addresses look like phones.
    if (/\.opml$/i.test(file)) {
      issues.push(...checkSecrets(await readFile(file, "utf-8"), publicRel(file)));
      continue;
    }
    if (!/\.(html?|js|css|json|xml|txt)$/i.test(file)) continue;
    const content = await readFile(file, "utf-8");
    const rel = publicRel(file);
    relPaths.push(rel);

    issues.push(...checkPublicPII(content, rel, vendored.has(rel.replace(/\\/g, "/")), published));
    issues.push(...checkNoRestrictedContentInDist(rel, content));

    const isHtmlOrCss = /\.(html?|css)$/i.test(file);
    if (controlDistPath !== null && rel === controlDistPath) controlHtmlContent = content;
    if (variantDistPath !== null && rel === variantDistPath) variantHtmlContent = content;
    if (isHtmlOrCss) {
      issues.push(...checkEmbedMedia(content, rel));
    }

    issues.push(...checkSecrets(content, rel));

    if (isHtmlOrCss) {
      issues.push(...checkMixedContent(content, rel));
    }

    if (/\.html?$/i.test(file)) {
      issues.push(...checkBlockedScripts(content, rel));
      issues.push(...checkBlockedRoutes(content, rel));

      issues.push(...checkSRI(content, rel));
      issues.push(...checkExternalLinkRel(content, rel));
      issues.push(...checkInlineScripts(content, rel, scriptPolicy, cspScriptHash));
      issues.push(...checkInlineHandlers(content, rel, attributePolicy, cspScriptHash));
    }
  }

  issues.push(...checkArtifactPresence(relPaths));

  issues.push(
    ...checkExperiments(anglesiteConfigContent, new Set(relPaths), variantHtmlContent, sitemapContent, controlHtmlContent),
  );

  return issues;
}

/**
 * Warning categories `--strict` leaves as warnings. `typography-source` (#2557) is advice the
 * owner opted into: visitors already see the fixed punctuation, so a site with plain quotes left
 * in its Markdown must still bake and deploy under `build:ci`. It stays in the JSON `warnings`.
 */
export const STRICT_EXEMPT_CATEGORIES: ReadonlySet<string> = new Set(["typography-source"]);

/**
 * `issues` split into the report's `failures` and `warnings`. With `strict`, every warning but
 * the `STRICT_EXEMPT_CATEGORIES` ones becomes a failure.
 */
export function partitionIssues(issues: Issue[], strict: boolean): { failures: Issue[]; warnings: Issue[] } {
  const failures = issues.filter((i) => i.severity === "error");
  const warnings = issues.filter((i) => i.severity === "warning");
  if (!strict) return { failures, warnings };
  return {
    failures: failures.concat(warnings.filter((w) => !STRICT_EXEMPT_CATEGORIES.has(w.category))),
    warnings: warnings.filter((w) => STRICT_EXEMPT_CATEGORIES.has(w.category)),
  };
}

async function main() {
  const issues = await scan();
  const { failures, warnings } = partitionIssues(issues, STRICT_MODE);

  if (JSON_MODE) {
    const report: ScanReport = { version: 1, ok: failures.length === 0, failures, warnings };
    process.stdout.write(JSON.stringify(report, null, 2) + "\n");
  } else {
    if (issues.length === 0) {
      console.log("Pre-deploy check passed — no issues found.");
    } else {
      for (const issue of issues) {
        const prefix = issue.severity === "error" ? "ERROR" : "WARN";
        const at = issue.location ? `:${issue.location.line}:${issue.location.column}` : "";
        const loc = issue.file ? ` (${issue.file}${at})` : "";
        console.log(`[${prefix}] ${issue.message}${loc}`);
      }
    }
  }

  process.exit(failures.length > 0 ? 1 : 0);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
