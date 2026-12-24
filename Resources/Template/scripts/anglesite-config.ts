import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

export interface AnglesiteDomainConfig {
  hostname?: string;
  choice?: string;
  attach?: boolean;
}

export interface AnglesiteDNSRecord {
  type: string;
  name: string;
  content: string;
  priority?: number;
  purpose?: string;
}

export interface AnglesiteDNSConfig {
  managedRecords?: AnglesiteDNSRecord[];
}

export interface AnglesiteHSTSConfig {
  maxAge?: number;
  includeSubdomains?: boolean;
  preload?: boolean;
}

export interface AnglesiteWAFRule {
  description: string;
  expression: string;
  action: string;
}

export interface AnglesiteCloudflareEdgeConfig {
  botFightMode?: boolean;
  wafRules?: AnglesiteWAFRule[];
}

export interface AnglesiteEdgeConfig {
  dnssec?: boolean;
  alwaysUseHTTPS?: boolean;
  hsts?: AnglesiteHSTSConfig;
  cloudflare?: AnglesiteCloudflareEdgeConfig;
}

export interface AnglesiteEmailConfig {
  provider?: string;
  dmarcReportEmail?: string;
}

export interface AnglesiteWorkersConfig {
  active?: string[];
}

/// The bio, banner and links of the site's Fediverse profile (#2671). The app publishes them to the
/// Worker as `AP_PROFILE`. Of these, only the links are on a page: the home page's
/// `<link rel="me">` (#2695, `src/lib/profile-links.ts`).
export interface AnglesiteFediverseConfig {
  bio?: string;
  banner?: string;
  links?: { name: string; value: string }[];
}

/// Automatic typography (#2557, docs/anglesite-json-schema.md ▸ Typography). On by default; the
/// shorthand `"typography": false` turns it off. `rules` switches single polytypo rules
/// (`quotes`, `dashes`, `ellipsis`, `nbsp`, …) on or off. Read by `scripts/typography.ts`.
/// `sourceCheck: true` has the pre-deploy check point out plain punctuation in the Markdown source
/// itself (`scripts/typography-source-gate.ts`); off unless the owner turns it on.
export interface AnglesiteTypographyConfig {
  enabled?: boolean;
  rules?: Record<string, boolean>;
  sourceCheck?: boolean;
}

export interface AnglesiteExperimentalConfig {
  webmcp?: boolean;
  mcp?: boolean;
}

export type AnglesiteExperimentGoalKind = "pageview" | "route" | "scroll" | "visible";

export interface AnglesiteExperimentGoal {
  kind: AnglesiteExperimentGoalKind;
  /** Required for "pageview" and "route" goals; absent for "scroll"/"visible" (observed on the
   *  tested page itself by the client-side beacon, slice 2). */
  path?: string;
  /** Required for "scroll" goals: 1-100, percent of page scrolled. */
  depth?: number;
  /** Required for "visible" goals: CSS selector of the element to observe. */
  selector?: string;
}

export interface AnglesiteExperimentVariant {
  id: string;
  name: string;
  page: string;
}

export interface AnglesiteExperiment {
  id: string;
  name: string;
  page: string;
  variant: AnglesiteExperimentVariant;
  split: number;
  goal: AnglesiteExperimentGoal;
  status: "draft" | "running";
  startedAt?: string;
}

export interface AnglesiteExperimentsConfig {
  active?: AnglesiteExperiment[];
}

/** Picks the one "running" experiment (v1: one at a time) out of `experiments.active`, or `null`.
 *  Shared by the worker artifact generator (`experiments-artifact.ts`) and the goal-beacon layout
 *  injection (`BaseLayout.astro`) so both derive the same answer from `anglesite.json` without
 *  depending on each other's build order — see `GOAL_BEACON_SCRIPT_PATH`'s doc comment for why the
 *  layout can't just import the generated `worker/experiments.json` artifact directly. */
export function pickRunningExperiment(config: AnglesiteConfig): AnglesiteExperiment | null {
  return config.experiments?.active?.find((experiment) => experiment.status === "running") ?? null;
}

/// The `Source/anglesite.json` shape this reader hands back. Mirrors the Swift `DomainConfig`
/// model (`Sources/AnglesiteCore/DomainConfig.swift`) field-for-field; kept as a hand-written
/// parallel type rather than a generated one, matching how `RedirectEntry` in `redirects.ts`
/// mirrors its Swift counterpart.
export interface AnglesiteConfig {
  version: number;
  domain?: AnglesiteDomainConfig;
  dns?: AnglesiteDNSConfig;
  edge?: AnglesiteEdgeConfig;
  email?: AnglesiteEmailConfig;
  workers?: AnglesiteWorkersConfig;
  fediverse?: AnglesiteFediverseConfig;
  experimental?: AnglesiteExperimentalConfig;
  experiments?: AnglesiteExperimentsConfig;
  typography?: AnglesiteTypographyConfig | boolean;
}

/// Schema versions this build understands. Shared with `pre-deploy-check.ts`'s structural
/// validation (#1173) so "version recognized" means the same thing in both places — this
/// tolerant reader still defaults an unrecognized/missing version to `1` rather than rejecting
/// it (see `readAnglesiteConfig`'s doc comment), but the pre-deploy check treats a declared,
/// unrecognized version as a hard failure with a fix-it.
export const ANGLESITE_CONFIG_RECOGNIZED_VERSIONS = new Set([1]);

function defaultConfig(): AnglesiteConfig {
  return { version: 1 };
}

/// Reads `anglesite.json` from the site root. Returns the default (`{ version: 1 }`, no
/// sections) when the file is missing — the normal case for a site with no declarations yet —
/// or when it exists but fails to parse or isn't a JSON object, warning via `console.warn` in
/// the latter two cases so the site owner notices without ever failing the build. This slice
/// ships inert: no template code consumes the returned sections yet, so this function only
/// validates the document's outer shape, not each section's individual fields — the same
/// tolerance `readRedirects` applies to individually malformed entries, one level up.
export function readAnglesiteConfig(siteRoot: string): AnglesiteConfig {
  const path = resolve(siteRoot, "anglesite.json");
  if (!existsSync(path)) return defaultConfig();

  let raw: string;
  try {
    raw = readFileSync(path, "utf-8");
  } catch (err) {
    console.warn(`[anglesite-config] anglesite.json exists but could not be read: ${err}`);
    return defaultConfig();
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    console.warn(`[anglesite-config] anglesite.json exists but is not valid JSON: ${err}`);
    return defaultConfig();
  }

  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    console.warn("[anglesite-config] anglesite.json must contain a JSON object; ignoring its contents.");
    return defaultConfig();
  }

  const config = parsed as Partial<AnglesiteConfig>;
  return {
    ...config,
    version: typeof config.version === "number" ? config.version : 1,
  };
}
