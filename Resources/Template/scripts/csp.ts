#!/usr/bin/env npx tsx
/**
 * Build-time CSP generator. Reads SCRIPT_ALLOW and FRAME_ALLOW from .site-config and writes a
 * complete public/_headers file. Integration domains (SCRIPT_ALLOW) are applied broadly to the
 * five directives embeds/forms need (script/frame/connect/img/form-action). The services of the
 * Embed block (FRAME_ALLOW, #2944) go to frame-src only. See
 * docs/superpowers/specs/2026-06-22-csp-headers-enforcement-design.md.
 */
import { existsSync, readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { funraiseForm, readConfigFromString } from "./config";
import { readLicensingPolicy } from "./edge-artifacts.ts";
import { parseFrameHosts } from "../src/lib/embed-frame.ts";
import { rslFileUrl, rslPublished } from "../src/lib/rsl.ts";
import {
  readRobotsConfig,
  sanitizeForHeaderLine,
  type RobotsConfigEntry,
} from "../src/lib/robots-config.ts";

/** Directives each configured integration domain is added to. */
const EMBED_DIRECTIVES = ["script-src", "frame-src", "connect-src", "img-src", "form-action"];

/** Baseline directive values (secure-by-default). */
const BASE: Record<string, string[]> = {
  "default-src": ["'self'"],
  // 'wasm-unsafe-eval' is what lets the browser compile the WebAssembly module Pagefind's
  // search index reader is built on (/search, #974). It permits WASM compilation only — not
  // eval() or new Function() — so it doesn't widen the policy for ordinary script.
  // No analytics origins here (#1013): the baseline stays as narrow as a site with analytics
  // off actually needs. Enabling Cloudflare Web Analytics in the app adds its beacon origins
  // via SCRIPT_ALLOW, the same opt-in path every other integration uses.
  "script-src": ["'self'", "'wasm-unsafe-eval'"],
  "style-src": ["'self'", "'unsafe-inline'"],
  "img-src": ["'self'", "data:"],
  "font-src": ["'self'"],
  "connect-src": ["'self'"],
  "frame-src": ["'self'"],
  "object-src": ["'none'"],
  "frame-ancestors": ["'none'"],
  "base-uri": ["'self'"],
  "form-action": ["'self'"],
  "upgrade-insecure-requests": [],
};

/** Emission order for directives (stable, reproducible output). */
const DIRECTIVE_ORDER = [
  "default-src", "script-src", "style-src", "img-src", "font-src",
  "connect-src", "frame-src", "object-src", "frame-ancestors", "base-uri", "form-action",
  "upgrade-insecure-requests",
];

/** Sorted, deduped, non-empty domains from the SCRIPT_ALLOW key. */
export function parseAllowedDomains(configContent: string): string[] {
  const raw = readConfigFromString(configContent, "SCRIPT_ALLOW") ?? "";
  const domains = raw.split(",").map((d) => d.trim()).filter((d) => d.length > 0);
  return [...new Set(domains)].sort();
}

/** The hosts that an Embed block may show in a frame: the valid ones in the FRAME_ALLOW key. */
export function parseFrameAllow(configContent: string): string[] {
  return parseFrameHosts(readConfigFromString(configContent, "FRAME_ALLOW"));
}

/** Compose the Content-Security-Policy header value. `more` adds sources for one page. */
export function buildCSP(configContent: string, more: Record<string, string[]> = {}): string {
  const domains = parseAllowedDomains(configContent);
  const directives: Record<string, string[]> = {};
  for (const name of DIRECTIVE_ORDER) directives[name] = [...BASE[name]];
  for (const name of EMBED_DIRECTIVES) {
    for (const d of domains) {
      if (!directives[name].includes(d)) directives[name].push(d);
    }
  }
  // The services that the owner allowed for the Embed block (#2944) can be in a frame and nothing
  // else: their code never runs on the page itself.
  const frames = parseFrameAllow(configContent);
  // Inline video (#682) is opt-in and narrow: a lazily-loaded youtube-nocookie player only, and
  // only frame-src. The player is requested when it scrolls into view, so a visitor who never
  // reaches it makes no third-party request. The default card is a thumbnail link with no
  // third-party request at all, so the baseline policy stays untouched.
  // Exact "true" only — matching HSTS_PRELOAD's deliberate strictness above.
  if ((readConfigFromString(configContent, "EMBED_VIDEO_INLINE") ?? "").trim().toLowerCase() === "true") {
    frames.push("www.youtube-nocookie.com");
  }
  directives["frame-src"] = [...new Set([...directives["frame-src"], ...frames])];
  for (const [name, sources] of Object.entries(more)) {
    directives[name] = [...new Set([...directives[name], ...sources])];
  }
  return DIRECTIVE_ORDER.map((name) =>
    directives[name].length ? `${name} ${directives[name].join(" ")}` : name,
  ).join("; ");
}

/** The Permissions-Policy value. `payment` is who may ask the browser for Apple Pay or Google Pay. */
function buildPermissionsPolicy(payment = "()"): string {
  return `camera=(), microphone=(), geolocation=(), payment=${payment}, usb=(), interest-cohort=()`;
}

/** Where Funraise's script, its settings and the frame of its form come from. The page itself needs no
 *  other host: what the form loads, a payment service included, is in the frame, under Funraise's own
 *  policy. */
const FUNRAISE_HOST = "assets.funraise.io";

/**
 * Compose the full public/_headers file body.
 *
 * `serviceWorkerPresent` is derived by `main()` from whether `public/sw.js` exists on disk. The
 * pwa integration doesn't append its own `/sw.js` cache rule directly into `_headers` — this
 * function unconditionally regenerates the whole file on every build's `prebuild` step, so
 * anything appended outside of it would be silently wiped on the very next build. Re-deriving the
 * rule here from the file's presence means it survives every rebuild without pwa needing to touch
 * `_headers` at all. `rslUrl` is the absolute URL of the generated `rsl.xml` (#992), or undefined
 * when RSL isn't active (`rslActive` in `src/lib/rsl.ts`) — `main()` never passes one without also
 * writing the file. It's part of the `/*` block, not its own path rule: RFC 8288 `Link:` headers
 * are per-response metadata about the resource actually served, not a route the way `/sw.js` or a
 * noindex path is, so every response should carry the same site-wide license pointer.
 *
 * The `following.opml` rule (#2825) is there with or without the file: a rule for an address with no
 * file does nothing. FollowSpec (https://followspec.org) asks for its `Access-Control-Allow-Origin`,
 * so that a page on any other site can read the list.
 */
export function buildHeaders(
  configContent: string,
  serviceWorkerPresent = false,
  noindexEntries: RobotsConfigEntry[] = [],
  rslUrl?: string,
): string {
  const csp = buildCSP(configContent);
  // Only the exact (case-insensitive) string "true" enables preload — submission to
  // the browser preload lists is hard to reverse, so "1"/"yes"/"on" deliberately do not.
  const hstsPreload =
    (readConfigFromString(configContent, "HSTS_PRELOAD") ?? "").trim().toLowerCase() === "true";
  const hsts = `max-age=31536000; includeSubDomains${hstsPreload ? "; preload" : ""}`;
  // COOP: same-origin-allow-popups (not same-origin) preserves window.opener for
  // popups the site itself opens — OAuth sign-in, Stripe/PayPal checkout — while
  // still isolating attacker-opened windows.
  // CORP: same-site (not same-origin) keeps cross-origin (cross-site) isolation but
  // lets same-site subdomains load shared assets (e.g. a logo on blog.example.com).
  // RFC 8288 Link headers advertising the discovery surfaces every scaffolded site ships
  // unconditionally (#1481): the sitemap plus the three feed formats BaseLayout.astro already
  // exposes as HTML <link rel="alternate"> tags. Putting them in the HTTP response lets an agent
  // find them without parsing markup — Cloudflare's Agent Readiness `linkHeaders` check.
  // Site-wide on /* like the license link below, per the rationale in this function's doc comment.
  const links = [
    `</sitemap.xml>; rel="sitemap"; type="application/xml"`,
    `</rss.xml>; rel="alternate"; type="application/rss+xml"`,
    `</atom.xml>; rel="alternate"; type="application/atom+xml"`,
    `</feed.json>; rel="alternate"; type="application/feed+json"`,
  ];
  if (rslUrl) links.push(`<${rslUrl}>; rel="license"; type="application/rsl+xml"`);
  // One Link: line each; Cloudflare joins repeated response headers into one comma-separated
  // value, which is exactly RFC 8288's list form.
  const linkLines = links.map((l) => `\n  Link: ${l}`).join("");
  let out = `/*
  X-Frame-Options: DENY
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: ${buildPermissionsPolicy()}
  Cross-Origin-Opener-Policy: same-origin-allow-popups
  Cross-Origin-Resource-Policy: same-site
  Strict-Transport-Security: ${hsts}
  Content-Security-Policy: ${csp}${linkLines}
  Cache-Control: public, max-age=0, must-revalidate

/_astro/*
  Cache-Control: public, max-age=31536000, immutable

/.well-known/security.txt
  Content-Type: text/plain; charset=utf-8

/.well-known/mta-sts.txt
  Content-Type: text/plain; charset=utf-8

/.well-known/site.standard.publication
  Content-Type: text/plain; charset=utf-8

/.well-known/http-message-signatures-directory
  Content-Type: application/http-message-signatures-directory+json

/.well-known/following.opml
  Content-Type: text/x-opml; charset=utf-8
  Access-Control-Allow-Origin: *
`;
  // Funraise's code runs on the page (#2943), so only the Donate page permits it. `! Name` takes off the
  // header of the `/*` rule. Without that line, Cloudflare sends both, and a browser goes by the
  // stricter one (https://developers.cloudflare.com/workers/static-assets/headers/).
  if (funraiseForm((key) => readConfigFromString(configContent, key))) {
    const funraise = [FUNRAISE_HOST];
    out += `
/donate/
  ! Content-Security-Policy
  ! Permissions-Policy
  Content-Security-Policy: ${buildCSP(configContent, { "script-src": funraise, "connect-src": funraise, "frame-src": funraise, "img-src": funraise })}
  Permissions-Policy: ${buildPermissionsPolicy(`(self "https://${FUNRAISE_HOST}")`)}
`;
  }
  // Sanitized: `_headers` is newline-delimited, so a path containing one would open an extra
  // header block for a route the site owner never chose.
  for (const entry of noindexEntries) {
    out += `
${sanitizeForHeaderLine(entry.path)}
  X-Robots-Tag: noindex
`;
    // The .md mirror routes (blog/[...slug].md.ts, [collection]/[...slug].md.ts, #1279) are
    // unconditional — they exist regardless of experimental.webmcp — so a noindexed directory-
    // style page (path ends in "/") gets its plain-text twin covered too, or an agent could read
    // the noindexed content straight off the .md sibling. Harmless to emit for entries with no
    // real .md mirror (search pages, hand-authored paths): a directive for a 404 is a no-op.
    if (entry.path.endsWith("/")) {
      out += `
${sanitizeForHeaderLine(entry.path.slice(0, -1) + ".md")}
  X-Robots-Tag: noindex
`;
    }
  }
  if (serviceWorkerPresent) {
    out += `
/sw.js
  Cache-Control: no-cache
  Service-Worker-Allowed: /
`;
  }
  return out;
}

/** Whether/where to point the `/*` block's `Link:` header, reusing `edge-artifacts.ts`'s
 * `readLicensingPolicy` rather than re-parsing `src/data/licensing.json` here — both scripts run
 * at `prebuild` (csp.ts first) and must agree on RSL's state, so `main()` never emits a `Link:`
 * header pointing at an `rsl.xml` that `edge-artifacts.ts` didn't also write. Gated on
 * `rslPublished`, not bare `rslActive` — the latter only checks `publishRSL`/`SITE_URL` and says
 * nothing about whether the policy actually has content to declare, which is what decides whether
 * `edge-artifacts.ts` writes the file at all (PR #1290 review). This import doesn't run
 * `edge-artifacts.ts`'s own `main()` — it's guarded to fire only when the file is executed
 * directly (see that file's own bottom guard). */
function readRslLinkUrl(cwd: string, siteUrl: string | undefined): string | undefined {
  const { policy } = readLicensingPolicy(cwd);
  return rslPublished(policy, siteUrl) ? (rslFileUrl(siteUrl) ?? undefined) : undefined;
}

function main(): void {
  const configPath = resolve(process.cwd(), ".site-config");
  const config = existsSync(configPath) ? readFileSync(configPath, "utf-8") : "";
  const outPath = resolve(process.cwd(), "public", "_headers");
  const serviceWorkerPresent = existsSync(resolve(process.cwd(), "public", "sw.js"));
  const robotsConfig = readRobotsConfig(process.cwd());
  const rslUrl = readRslLinkUrl(process.cwd(), readConfigFromString(config, "SITE_URL"));
  mkdirSync(dirname(outPath), { recursive: true });
  writeFileSync(
    outPath,
    buildHeaders(config, serviceWorkerPresent, robotsConfig.noindex, rslUrl),
    "utf-8",
  );
  console.log(`Wrote ${outPath}`);
}

// Run only when invoked directly (e.g. `npx tsx scripts/csp.ts`), never on import.
if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
