import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { parseAllowedDomains, parseFrameAllow, buildCSP, buildHeaders } from "./csp";
import type { RobotsConfigEntry } from "../src/lib/robots-config.ts";

test("parseAllowedDomains: empty config yields no domains", () => {
  assert.deepEqual(parseAllowedDomains(""), []);
});

test("parseAllowedDomains: dedupes, trims, sorts, drops blanks", () => {
  const cfg = "SCRIPT_ALLOW=js.stripe.com, app.cal.com ,,js.stripe.com, ";
  assert.deepEqual(parseAllowedDomains(cfg), ["app.cal.com", "js.stripe.com"]);
});

test("buildCSP: baseline when no integrations configured", () => {
  assert.equal(
    buildCSP(""),
    "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; " +
      "style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'; " +
      "connect-src 'self'; frame-src 'self'; object-src 'none'; " +
      "frame-ancestors 'none'; base-uri 'self'; form-action 'self'; upgrade-insecure-requests",
  );
});

// The baseline must not pre-allow analytics origins the site isn't using (#1013): a
// pre-widened allowlist would let an injected cloudflareinsights <script> execute even
// on sites that never enabled analytics. The app adds these via SCRIPT_ALLOW on enable.
test("buildCSP: baseline pre-allows no cloudflareinsights origins", () => {
  assert.ok(!/cloudflareinsights/.test(buildCSP("")));
});

test("buildCSP: a configured domain lands in script/frame/connect/img/form-action only", () => {
  const csp = buildCSP("SCRIPT_ALLOW=giscus.app");
  // present in the five embed directives
  assert.match(csp, /script-src 'self' 'wasm-unsafe-eval' giscus\.app;/);
  assert.match(csp, /img-src 'self' data: giscus\.app;/);
  assert.match(csp, /connect-src 'self' giscus\.app;/);
  assert.match(csp, /frame-src 'self' giscus\.app;/);
  assert.match(csp, /form-action 'self' giscus\.app/);
  // absent from non-embed directives
  assert.match(csp, /style-src 'self' 'unsafe-inline';/);
  assert.ok(!/style-src[^;]*giscus\.app/.test(csp));
  assert.match(csp, /object-src 'none';/);
  assert.ok(!/object-src[^;]*giscus\.app/.test(csp));
});

// A contact form POSTing to a third-party provider (e.g. Formspree) needs its own domain
// in form-action, or the browser's own CSP blocks the submission — see #469 review.
test("buildCSP: a configured domain allows the browser to submit forms to it", () => {
  const csp = buildCSP("SCRIPT_ALLOW=formspree.io");
  assert.match(csp, /form-action 'self' formspree\.io/);
});

// The Embed block (#2944): a service that the owner allows can be in a frame, and nothing else.
test("buildCSP: a FRAME_ALLOW host lands in frame-src only", () => {
  const csp = buildCSP("FRAME_ALLOW=maps.example.com,calendar.example.com");
  assert.equal(csp, buildCSP("").replace("frame-src 'self';", "frame-src 'self' calendar.example.com maps.example.com;"));
});

test("buildCSP: a FRAME_ALLOW value can't add a directive or a wildcard", () => {
  for (const value of ["*", "example.com; script-src *", "'unsafe-inline'", "https:"]) {
    assert.equal(buildCSP(`FRAME_ALLOW=${value}`), buildCSP(""), value);
  }
});

test("buildCSP: a host allowed twice is in frame-src once", () => {
  const csp = buildCSP("SCRIPT_ALLOW=www.youtube-nocookie.com\nFRAME_ALLOW=www.youtube-nocookie.com\nEMBED_VIDEO_INLINE=true");
  assert.match(csp, /frame-src 'self' www\.youtube-nocookie\.com;/);
  assert.deepEqual(parseFrameAllow("FRAME_ALLOW=www.youtube-nocookie.com"), ["www.youtube-nocookie.com"]);
});

test("buildHeaders: includes security headers, CSP, and astro caching", () => {
  const out = buildHeaders("SCRIPT_ALLOW=js.stripe.com");
  assert.match(out, /^\/\*\n/);
  assert.match(out, /X-Frame-Options: DENY/);
  assert.match(out, /X-Content-Type-Options: nosniff/);
  assert.match(out, /Content-Security-Policy: .*js\.stripe\.com/);
  assert.match(out, /\/_astro\/\*\n  Cache-Control: public, max-age=31536000, immutable\n/);
});

test("buildHeaders: security.txt gets its exact RFC 9116 media type", () => {
  const out = buildHeaders("");
  assert.match(out, /\n\/\.well-known\/security\.txt\n  Content-Type: text\/plain; charset=utf-8\n/);
});

test("buildHeaders: the list of followed feeds is OPML that any site can read (#2825)", () => {
  const out = buildHeaders("");
  assert.match(
    out,
    /\n\/\.well-known\/following\.opml\n  Content-Type: text\/x-opml; charset=utf-8\n  Access-Control-Allow-Origin: \*\n/,
  );
  // Only that address: no other response lets another site's page read it.
  assert.equal(out.match(/Access-Control-Allow-Origin/g)?.length, 1);
});

// A site made before a rule existed has an older public/_headers. Its next build writes the file
// again, so the site gets the rule from this script and nobody edits _headers.
test("csp.ts: a site's older public/_headers gets the current rules at the next build (#2825)", (t) => {
  const site = mkdtempSync(join(tmpdir(), "anglesite-csp-"));
  t.after(() => rmSync(site, { recursive: true, force: true }));
  mkdirSync(join(site, "public"));
  writeFileSync(join(site, "public", "_headers"), "/*\n  X-Frame-Options: DENY\n");
  const here = dirname(fileURLToPath(import.meta.url));
  execFileSync(join(here, "../node_modules/.bin/tsx"), [join(here, "csp.ts")], { cwd: site });
  assert.equal(readFileSync(join(site, "public", "_headers"), "utf-8"), buildHeaders(""));
});

test("buildHeaders: Funraise may run on the Donate page, and on no other (#2943)", () => {
  const config = "SCRIPT_ALLOW=example.com\nDONATIONS_PROVIDER=funraise\nDONATIONS_FUNRAISE_ORG=00000000-1111-2222-3333-444444444444\nDONATIONS_FUNRAISE_FORM=271\n";
  const [site, donate] = [buildHeaders(config), buildHeaders(config).split("\n/donate/\n")[1].split("\n\n")[0]];
  assert.equal(site.split("\n/donate/\n")[0], buildHeaders("SCRIPT_ALLOW=example.com\n").trimEnd() + "\n");
  // Both headers of the site's rule go, or the browser goes by the stricter of the two.
  assert.match(donate, /^ {2}! Content-Security-Policy\n {2}! Permissions-Policy\n/);
  for (const name of ["script-src", "connect-src", "frame-src", "img-src"]) {
    assert.match(donate, new RegExp(`${name} [^;]*assets\\.funraise\\.io`), name);
  }
  assert.doesNotMatch(donate, /(default|style|form-action|object)-src[^;]*funraise|unsafe-eval'[^;]*unsafe-inline/);
  assert.match(donate, /script-src [^;]*example\.com/);
  assert.match(donate, /payment=\(self "https:\/\/assets\.funraise\.io"\)/);
  assert.equal(buildHeaders(config.replace("PROVIDER=funraise", "PROVIDER=other")), buildHeaders("SCRIPT_ALLOW=example.com\n"));
});

test("buildHeaders: includes cross-origin isolation headers", () => {
  const out = buildHeaders("");
  assert.match(out, /Cross-Origin-Opener-Policy: same-origin-allow-popups\n/);
  assert.match(out, /Cross-Origin-Resource-Policy: same-site\n/);
});

test("buildHeaders: HSTS present without preload by default", () => {
  const out = buildHeaders("");
  assert.match(out, /Strict-Transport-Security: max-age=31536000; includeSubDomains\n/);
  assert.ok(!/Strict-Transport-Security:[^\n]*preload/.test(out));
});

test("buildHeaders: HSTS_PRELOAD=true appends preload", () => {
  const out = buildHeaders("HSTS_PRELOAD=true");
  assert.match(out, /Strict-Transport-Security: max-age=31536000; includeSubDomains; preload\n/);
});

test("buildHeaders: near-true HSTS_PRELOAD values do not enable preload", () => {
  for (const v of ["yes", "1", "on", "TRUE "]) {
    // "TRUE " (trailing space) trims+lowercases to "true" — so only it should opt in.
    const out = buildHeaders(`HSTS_PRELOAD=${v}`);
    const hasPreload = /Strict-Transport-Security:[^\n]*preload/.test(out);
    assert.equal(hasPreload, v.trim().toLowerCase() === "true", `value=${JSON.stringify(v)}`);
  }
});

test("buildCSP: upgrade-insecure-requests survives custom SCRIPT_ALLOW config", () => {
  const csp = buildCSP("SCRIPT_ALLOW=js.stripe.com");
  assert.match(csp, /upgrade-insecure-requests$/);
});

test("buildHeaders: no sw.js rule by default", () => {
  const out = buildHeaders("");
  assert.ok(!/\/sw\.js/.test(out));
});

// The pwa integration doesn't append its own rule to _headers — this function regenerates the
// whole file on every prebuild, so anything appended outside it would be wiped on the next
// build. main() derives this flag from whether public/sw.js exists on disk instead.
test("buildHeaders: serviceWorkerPresent adds a no-cache rule for /sw.js", () => {
  const out = buildHeaders("", true);
  assert.match(out, /\n\/sw\.js\n  Cache-Control: no-cache\n  Service-Worker-Allowed: \/\n/);
});

test("committed public/_headers is byte-identical to buildHeaders(\"\")", () => {
  const committed = readFileSync(
    resolve(dirname(fileURLToPath(import.meta.url)), "../public/_headers"),
    "utf-8",
  );
  assert.equal(buildHeaders(""), committed);
});

test("buildCSP: EMBED_VIDEO_INLINE=true allows youtube-nocookie in frame-src only", () => {
  const csp = buildCSP("EMBED_VIDEO_INLINE=true");
  assert.match(csp, /frame-src 'self' www\.youtube-nocookie\.com;/);
  assert.ok(!/script-src[^;]*youtube/.test(csp));
  assert.ok(!/img-src[^;]*youtube/.test(csp));
  assert.ok(!/connect-src[^;]*youtube/.test(csp));
});

test("buildCSP: EMBED_VIDEO_INLINE defaults off, and only exact 'true' enables it", () => {
  for (const cfg of ["", "EMBED_VIDEO_INLINE=false", "EMBED_VIDEO_INLINE=1", "EMBED_VIDEO_INLINE=yes"]) {
    assert.match(buildCSP(cfg), /frame-src 'self';/, cfg);
  }
});

test("buildHeaders: adds an X-Robots-Tag block per noindex entry", () => {
  const entries: RobotsConfigEntry[] = [{ path: "/blog/private/" }];
  const out = buildHeaders("", false, entries);
  assert.match(out, /\n\/blog\/private\/\n  X-Robots-Tag: noindex\n/);
});

test("buildHeaders: no noindex entries leaves output unchanged from today", () => {
  assert.equal(buildHeaders(""), buildHeaders("", false, []));
});

test("buildHeaders: a directory-style noindex entry also noindexes its .md mirror", () => {
  const entries: RobotsConfigEntry[] = [{ path: "/blog/hello-world/" }];
  const out = buildHeaders("", false, entries);
  assert.match(out, /\n\/blog\/hello-world\/\n  X-Robots-Tag: noindex\n/);
  assert.match(out, /\n\/blog\/hello-world\.md\n  X-Robots-Tag: noindex\n/);
});

test("buildHeaders: a non-directory noindex entry gets no .md twin", () => {
  const entries: RobotsConfigEntry[] = [{ path: "/search" }];
  const out = buildHeaders("", false, entries);
  assert.match(out, /\n\/search\n  X-Robots-Tag: noindex\n/);
  assert.doesNotMatch(out, /\/search\.md/);
});

test("buildHeaders: no rslUrl omits the license Link header", () => {
  assert.doesNotMatch(buildHeaders(""), /rel="license"/);
});

// Agent Readiness `linkHeaders` (#1481): every response advertises the sitemap and the three
// feed formats as RFC 8288 Link headers, mirroring BaseLayout.astro's <link rel="alternate">
// trio so agents can discover them without parsing HTML. All four targets are unconditional
// template routes (src/pages/{sitemap.xml,rss.xml,atom.xml,feed.json}.ts).
test("buildHeaders: always emits discovery Link headers inside the /* block", () => {
  const out = buildHeaders("");
  assert.match(out, /\n {2}Link: <\/sitemap\.xml>; rel="sitemap"; type="application\/xml"\n/);
  assert.match(out, /\n {2}Link: <\/rss\.xml>; rel="alternate"; type="application\/rss\+xml"\n/);
  assert.match(out, /\n {2}Link: <\/atom\.xml>; rel="alternate"; type="application\/atom\+xml"\n/);
  assert.match(out, /\n {2}Link: <\/feed\.json>; rel="alternate"; type="application\/feed\+json"\n/);
  // Inside the /* block: the last Link line still precedes the block's blank-line terminator.
  const lastLink = out.lastIndexOf("Link:");
  const blockEnd = out.indexOf("\n\n");
  assert.ok(lastLink > 0 && lastLink < blockEnd, "Link: headers must be inside the /* block");
});

test("buildHeaders: rslUrl adds a rel=license Link header inside the /* block", () => {
  const out = buildHeaders("", false, [], "https://example.com/rsl.xml");
  assert.match(out, /\n  Link: <https:\/\/example\.com\/rsl\.xml>; rel="license"; type="application\/rsl\+xml"\n/);
  // Inside the /* block: precedes its blank-line terminator, not appended as its own route.
  const linkIndex = out.indexOf("Link:");
  const blockEnd = out.indexOf("\n\n");
  assert.ok(linkIndex > 0 && linkIndex < blockEnd, "Link: must be inside the /* block");
});

test("buildHeaders: a newline in a path can't open an extra header block", () => {
  const entries: RobotsConfigEntry[] = [{ path: "/evil/\n/*\n  X-Frame-Options: ALLOWALL" }];
  const out = buildHeaders("", false, entries);
  // The whole path collapses onto the single route line it was meant to be.
  assert.match(out, /\n\/evil\/\/\*  X-Frame-Options: ALLOWALL\n  X-Robots-Tag: noindex\n/);
  assert.doesNotMatch(out, /^ {2}X-Frame-Options: ALLOWALL$/m);
});
