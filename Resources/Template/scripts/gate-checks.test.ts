import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createRequire } from "node:module";
import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { createMarkdownProcessor } from "@astrojs/markdown-remark";
import { renderAtom, renderJsonFeed, renderRss, toFeedItem } from "../src/lib/feeds.ts";
import * as gate from "./gate-checks";
import * as preDeploy from "./pre-deploy-check";

const here = dirname(fileURLToPath(import.meta.url));
// Resolved from this file, not the temp site the scan runs in (which has no node_modules).
const tsxCli = createRequire(import.meta.url).resolve("tsx/cli");

test("gate-checks.ts stays runtime-neutral: no imports, no Node globals", async () => {
  // The Workers-side consumers (#2055 slices 3–4) run this module outside Node, so it must not
  // reach for anything a Worker lacks. Checked against the source rather than trusted.
  const source = await readFile(join(here, "gate-checks.ts"), "utf-8");
  const code = source.replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "");
  assert.doesNotMatch(code, /^\s*import\b/m);
  assert.doesNotMatch(code, /\brequire\s*\(/);
  assert.doesNotMatch(code, /\bprocess\./);
  assert.doesNotMatch(code, /["']node:/);
});

test("pre-deploy-check re-exports the gate module's checks, not copies", () => {
  for (const name of [
    "checkSecrets",
    "checkBlockedScripts",
    "checkBlockedRoutes",
    "checkPII",
    "checkEmbedMedia",
    "checkMixedContent",
    "checkSRI",
    "checkExternalLinkRel",
    "checkInlineScripts",
    "inlineScriptPolicy",
    "checkInlineHandlers",
    "inlineAttributePolicy",
    "checkNoRestrictedContentInSource",
    "checkNoRestrictedContentInDist",
  ] as const) {
    assert.equal(preDeploy[name], gate[name], name);
  }
});

test("checkBlockedScripts: warns once per matching tracker, passes clean HTML", () => {
  const html = '<script src="https://static.hotjar.com/c/hotjar-1.js"></script>'
    + '<script src="https://connect.facebook.net/en_US/fbevents.js"></script>';
  const issues = gate.checkBlockedScripts(html, "dist/index.html");
  assert.equal(issues.length, 2);
  for (const issue of issues) {
    assert.equal(issue.severity, "warning");
    assert.equal(issue.category, "third-party-script");
    assert.equal(issue.file, "dist/index.html");
  }
  assert.deepEqual(gate.checkBlockedScripts('<script src="/app.js"></script>', "dist/index.html"), []);
});

test("checkBlockedRoutes: a Keystatic admin route is an error; unrelated paths pass", () => {
  const issues = gate.checkBlockedRoutes('<a href="/keystatic/">Admin</a>', "dist/index.html");
  assert.equal(issues.length, 1);
  assert.equal(issues[0].severity, "error");
  assert.equal(issues[0].category, "keystatic-route");
  assert.equal(issues[0].message, "Keystatic admin route found in production output");
  // `/api/keystatic/` matches both patterns — one issue per matching pattern, as before extraction.
  assert.equal(gate.checkBlockedRoutes('<script src="/api/keystatic/config"></script>', "f").length, 2);
  assert.deepEqual(gate.checkBlockedRoutes('<a href="/keystatic-notes/">Notes</a>', "f"), []);
});

test("the deploy scan still reports blocked scripts and routes after the extraction", async () => {
  const site = await mkdtemp(join(tmpdir(), "gate-checks-"));
  try {
    await mkdir(join(site, "dist"), { recursive: true });
    await writeFile(
      join(site, "dist", "index.html"),
      '<!doctype html><script src="https://static.hotjar.com/c/hotjar-1.js"></script><a href="/keystatic/">x</a>',
    );
    const run = promisify(execFile);
    const result = await run(process.execPath, [tsxCli, join(here, "pre-deploy-check.ts"), "--json"], { cwd: site })
      .catch((error: { stdout?: string }) => ({ stdout: error.stdout ?? "" }));
    const report = JSON.parse(result.stdout) as {
      failures: Array<{ category: string; file?: string }>;
      warnings: Array<{ category: string; file?: string }>;
    };
    assert.ok(report.failures.some((i) => i.category === "keystatic-route" && i.file === "dist/index.html"));
    assert.ok(report.warnings.some((i) => i.category === "third-party-script" && i.file === "dist/index.html"));
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});

// --- Linear-time matchers (#2054, CodeQL js/polynomial-redos) --------------------------------
// The publish gate runs these checks on writer-supplied drafts, so a pattern that goes quadratic
// on crafted input can stall a publish. Each check's regex was replaced by a linear scan; the
// oracles below are the original implementations, and the fuzz compares them output for output
// on random inputs small enough for the originals to stay fast.

/** `checkPII`'s email test before the rewrite, including its `mailto:`-link stripping. The
 * lookbehinds leave out a fediverse handle, `@user@host` (#2676): the match must start its run of
 * address characters, and not right after an `@` that itself starts one. */
function oracleEmail(content: string): boolean {
  const withoutMailtoLinks = content.replace(/mailto:[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/g, (link) => " ".repeat(link.length));
  return /(?<![a-zA-Z0-9._%+-])(?<!(?<![a-zA-Z0-9._%+-])@)[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/.test(withoutMailtoLinks);
}

function oracleSRI(content: string, file: string): gate.Issue[] {
  const issues: gate.Issue[] = [];
  const tagPattern = /<(script|link)\b[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = tagPattern.exec(content)) !== null) {
    const tag = m[0];
    const isScript = m[1].toLowerCase() === "script";
    const urlAttr = isScript ? /\bsrc\s*=\s*["'](?:https?:)?\/\//i : /\bhref\s*=\s*["'](?:https?:)?\/\//i;
    if (!urlAttr.test(tag)) continue;
    if (!isScript && !/\brel\s*=\s*["'][^"']*stylesheet/i.test(tag)) continue;
    const kind = isScript ? "script" : "stylesheet";
    if (!/\bintegrity\s*=/i.test(tag)) {
      issues.push({ severity: "warning", category: "sri-missing", message: `External ${kind} without subresource integrity (SRI)`, file });
    } else if (!/\scrossorigin\b/i.test(tag)) {
      issues.push({ severity: "warning", category: "sri-missing", message: `External ${kind} has integrity but is missing crossorigin (will fail CORS)`, file });
    }
  }
  return issues;
}

function oracleExternalLinkRel(content: string, file: string): gate.Issue[] {
  const issues: gate.Issue[] = [];
  const anchorPattern = /<a\b[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = anchorPattern.exec(content)) !== null) {
    const tag = m[0];
    if (!/\btarget\s*=\s*["']_blank["']/i.test(tag)) continue;
    const relMatch = tag.match(/\brel\s*=\s*["']([^"']*)["']/i);
    const rel = relMatch ? relMatch[1].toLowerCase() : "";
    if (!/\bnoopener\b|\bnoreferrer\b/.test(rel)) {
      issues.push({ severity: "warning", category: "external-link-rel", message: 'Link with target="_blank" missing rel="noopener"', file });
    }
  }
  return issues;
}

/** The original embed scan's hotlink count, and whether any unquoted `url(...)` value it matched
 * held a `(` — the one input shape where the linear pattern deliberately differs. */
function oracleEmbedMedia(content: string): { count: number; unquotedParen: boolean } {
  const pattern = /\b(?:src|srcset)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))|url\(\s*(?:"([^"]*)"|'([^']*)'|([^)\s]+))\s*\)/gi;
  const hosts = ["pbs.twimg.com", "cdninstagram.com"];
  let count = 0;
  let unquotedParen = false;
  let m: RegExpExecArray | null;
  while ((m = pattern.exec(content)) !== null) {
    const value = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5] ?? m[6] ?? "";
    if (m[6]?.includes("(")) unquotedParen = true;
    if (hosts.some((h) => value.toLowerCase().includes(h))) count++;
  }
  return { count, unquotedParen };
}

/** Deterministic PRNG (mulberry32), so a failing fuzz case reproduces. */
function rng(seed: number): () => number {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function fuzz(pieces: string[], seed: number, cases: number, check: (input: string) => void): void {
  const next = rng(seed);
  for (let i = 0; i < cases; i++) {
    const length = Math.floor(next() * 24);
    let input = "";
    for (let j = 0; j < length; j++) input += pieces[Math.floor(next() * pieces.length)];
    check(input);
  }
}

test("email detection matches the original regex on random inputs", () => {
  fuzz(["a", "Z", "1", ".", "-", "_", "%", "+", "@", " ", ":", "mailto:", "co", "x.io", "\n"], 1, 20000, (input) => {
    const expected = oracleEmail(input);
    const actual = gate.checkPII(input, "f").some((i) => i.category === "pii-email");
    assert.equal(actual, expected, JSON.stringify(input));
  });
});

test("SRI and link-rel scans match the original tag regexes on random inputs", () => {
  const pieces = ["<script", "<SCRIPT", "<link", "<a", "<a ", "<abbr", ">", " ", "src=\"//cdn.x/y.js\"", "href='https://x/s.css'",
    "rel=\"stylesheet\"", "integrity=\"sha\"", " crossorigin", "target=\"_blank\"", "rel='noopener'", "\"", "'", "x", "\n"];
  fuzz(pieces, 2, 20000, (input) => {
    assert.deepEqual(gate.checkSRI(input, "f"), oracleSRI(input, "f"), JSON.stringify(input));
    assert.deepEqual(gate.checkExternalLinkRel(input, "f"), oracleExternalLinkRel(input, "f"), JSON.stringify(input));
  });
});

test("Facebook-pixel detection matches the original regex on random inputs", () => {
  const pieces = ["facebook.net", "FACEBOOK.NET", "fbevents", "FbEvents", "facebook", ".net", "x", " ", "\n", "\r", " ", " "];
  fuzz(pieces, 3, 20000, (input) => {
    const expected = /facebook\.net.*fbevents/i.test(input);
    const actual = gate.checkBlockedScripts(input, "f").some((i) => i.message.includes("facebook"));
    assert.equal(actual, expected, JSON.stringify(input));
  });
});

test("embed-media detection matches the original regex on random inputs", () => {
  const pieces = ["url(", ")", "(", "\"", "'", " ", "src=", "srcset=", "https://pbs.twimg.com/a.jpg", "cdninstagram.com", "!", "x", ">"];
  fuzz(pieces, 4, 20000, (input) => {
    // An unquoted `url(...)` value holding `(` is the one intended difference: invalid CSS, and
    // exactly the shape that made the original quadratic. Whenever the original matched no such
    // value, the new pattern (a strict subset of it) finds exactly the same matches.
    const expected = oracleEmbedMedia(input);
    if (expected.unquotedParen) return;
    assert.equal(gate.checkEmbedMedia(input, "f").length, expected.count, JSON.stringify(input));
  });
});

const strictPolicy = gate.inlineScriptPolicy("default-src 'self'; script-src 'self' 'sha256-AAAA'");
const strictAttributePolicy = gate.inlineAttributePolicy("default-src 'self'; script-src 'self' 'unsafe-hashes' 'sha256-AAAA'");

test("every content check stays fast on adversarial input", () => {
  const size = 200_000;
  const shapes: Record<string, string> = {
    "url( + url(! repeated": "url(" + "url(!".repeat(size / 5),
    "<script with no >": "<script".repeat(size / 7),
    "<link with no >": "<link".repeat(size / 5),
    "<script> with no closing tag": "<script>x".repeat(size / 9),
    "<script type= with no value end": "<script" + " type=".repeat(size / 6) + ">x",
    "<!-- before every <script": "<!--<script>".repeat(size / 12),
    "many scripts, one late comment": "<script src=/a.js></script>".repeat(size / 27) + "<!-- -->",
    "<script with quoted > in attributes": '<script a=">"'.repeat(size / 13) + ">",
    "<script with an unterminated quote": '<script a="' + "x".repeat(size),
    "<a with no >": "<a ".repeat(size / 3),
    "address characters, no @": "a".repeat(size),
    "a@ repeated": "a@".repeat(size / 2),
    "a@ then a long domain run": "a@" + "a".repeat(size),
    "a@a. repeated": "a@a.".repeat(size / 4),
    "@a@a.co repeated": "@a@a.co ".repeat(size / 8),
    "<meta with no >": "<meta ".repeat(size / 6),
    "<meta name=fediverse:creator content= repeated": '<meta name="fediverse:creator"' + " content=".repeat(size / 9) + ">",
    "<meta fediverse:creator, spaces": '<meta name="fediverse:creator"' + " ".repeat(size) + ">",
    "<meta fediverse:creator, long value": `<meta name="fediverse:creator" content="a@${"a.".repeat(size / 2)}">`,
    "1 repeated": "1".repeat(size),
    "facebook.net repeated": "facebook.net".repeat(size / 12),
    "facebook.net per line, fbevents at the end": "facebook.net\n".repeat(size / 13) + "fbevents",
    "facebook.net on one line, fbevents on the next": "facebook.net".repeat(size / 6) + "\nfbevents",
    "<a onclick= repeated, no >": "<a onclick=".repeat(size / 11),
    "<b onclick=x> repeated": "<b onclick=x>".repeat(size / 13),
    "<a href=javascript:x> repeated": "<a href=javascript:x>".repeat(size / 21),
    "<textarea> with no closing tag": "<textarea>".repeat(size / 10),
    "<style></style> repeated": "<style></style>".repeat(size / 15),
    "bare < repeated": "<".repeat(size),
    "<!-- with no end": "<!--" + "<a onclick=x>".repeat(size / 13),
    "<!--> repeated": "<!-->".repeat(size / 5),
    "<!-- --!> repeated, then a handler": "<!-- --!>".repeat(size / 9) + "<a onclick=x>",
    "nested <iframe srcdoc=": '<iframe srcdoc="'.repeat(size / 16) + "<a onclick=x>",
    "<iframe srcdoc> repeated": '<iframe srcdoc="&lt;a onclick=x&gt;">'.repeat(size / 38),
  };
  const checks = [gate.checkSecrets, gate.checkPII, gate.checkEmbedMedia, gate.checkMixedContent, gate.checkSRI,
    gate.checkExternalLinkRel, gate.checkBlockedScripts, gate.checkBlockedRoutes];
  for (const [name, input] of Object.entries(shapes)) {
    const started = performance.now();
    for (const check of checks) check(input, "f");
    gate.checkNoRestrictedContentInDist("f", input);
    gate.checkInlineScripts(input, "f", strictPolicy, () => "");
    gate.checkInlineHandlers(input, "f", strictAttributePolicy, () => "");
    const elapsed = performance.now() - started;
    // The quadratic originals took 2–30 s on inputs this size; linear scans take milliseconds.
    assert.ok(elapsed < 1000, `${name}: ${elapsed.toFixed(0)} ms`);
  }
});

// --- Inline scripts the site's own CSP would block (#2228) ------------------------------------

const TEMPLATE_CSP =
  "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; object-src 'none'";

test("inlineScriptPolicy: reads script-src-elem, then script-src, then default-src", () => {
  assert.equal(gate.inlineScriptPolicy(TEMPLATE_CSP).allowsAll, false);
  assert.equal(gate.inlineScriptPolicy("default-src 'self' 'unsafe-inline'").allowsAll, true);
  assert.equal(gate.inlineScriptPolicy("default-src 'unsafe-inline'; script-src 'self'").allowsAll, false);
  assert.equal(gate.inlineScriptPolicy("script-src 'unsafe-inline'; script-src-elem 'self'").allowsAll, false);
  // style-src 'unsafe-inline' says nothing about scripts.
  assert.equal(gate.inlineScriptPolicy("script-src 'self'; style-src 'unsafe-inline'").allowsAll, false);
});

test("inlineScriptPolicy: no CSP, or no directive covering scripts, allows everything", () => {
  assert.equal(gate.inlineScriptPolicy(null).allowsAll, true);
  assert.equal(gate.inlineScriptPolicy("frame-ancestors 'none'").allowsAll, true);
});

test("inlineScriptPolicy: a hash, nonce or 'strict-dynamic' switches 'unsafe-inline' off", () => {
  for (const extra of ["'sha256-abc='", "'nonce-xyz'", "'strict-dynamic'"]) {
    assert.equal(gate.inlineScriptPolicy(`script-src 'self' 'unsafe-inline' ${extra}`).allowsAll, false, extra);
  }
  const policy = gate.inlineScriptPolicy("script-src 'self' 'SHA256-abc=' 'sha384-def'");
  assert.deepEqual([...policy.hashes].sort(), ["sha256-abc=", "sha384-def"]);
  assert.equal(gate.inlineScriptPolicy("script-src 'self' 'inline-speculation-rules'").allowsSpeculationRules, true);
});

test("checkInlineScripts: an inline script body is one error naming the page and the script", () => {
  const html = '<head><script>document.documentElement.dataset.theme = "dark";</script></head>';
  const issues = gate.checkInlineScripts(html, "dist/index.html", gate.inlineScriptPolicy(TEMPLATE_CSP));
  assert.equal(issues.length, 1);
  assert.equal(issues[0].severity, "error");
  assert.equal(issues[0].category, "csp-misconfigured");
  assert.equal(issues[0].file, "dist/index.html");
  assert.match(issues[0].message, /^A script on this page won't run/);
  assert.match(issues[0].message, /dataset\.theme/);
  assert.ok(issues[0].remediation);
});

test("checkInlineScripts: every executable type is checked, case-insensitively", () => {
  const policy = gate.inlineScriptPolicy(TEMPLATE_CSP);
  for (const open of [
    "<script>", "<SCRIPT>", '<script type="">', '<script type="module">', "<script type=module>",
    '<script type="text/javascript">', "<script type=' Text/JavaScript '>",
    '<script type="importmap">', '<script type="speculationrules">', '<script language="JavaScript">',
  ]) {
    assert.equal(gate.checkInlineScripts(`${open}x()</script>`, "f", policy).length, 1, open);
  }
});

test("checkInlineScripts: external scripts, data blocks and empty bodies pass", () => {
  const policy = gate.inlineScriptPolicy(TEMPLATE_CSP);
  for (const html of [
    '<script type="module" src="/pagefind/pagefind-component-ui.js"></script>',
    "<script src=/a.js>ignored()</script>",
    '<script type="application/ld+json">{"@context":"https://schema.org"}</script>',
    '<script type="application/json" id="data">{"a":1}</script>',
    '<script type="text/template"><p>{{x}}</p></script>',
    '<script language="vbscript">x</script>',
    "<script>   \n  </script>",
    // A MIME type with parameters isn't a JavaScript MIME type essence match (HTML §4.12.1).
    '<script type="text/javascript; charset=utf-8">x()</script>',
    // A `>` inside a quoted attribute value doesn't end the tag, so `src` is still seen.
    '<script data-cfg="a>b" src="/x.js"></script>',
  ]) {
    assert.deepEqual(gate.checkInlineScripts(html, "f", policy), [], html);
  }
});

test("checkInlineScripts: counts every blocked script on a page in its one error", () => {
  const html = "<script>a()</script><p>text</p><script>b()</script><script src=/c.js></script>";
  const [issue] = gate.checkInlineScripts(html, "f", gate.inlineScriptPolicy(TEMPLATE_CSP));
  assert.match(issue.message, /^2 scripts on this page/);
  assert.match(issue.message, /"a\(\)"/);
});

test("checkInlineScripts: a <script inside a script's own string isn't a second element", () => {
  const html = '<script>document.write("<script src=x></" + "script>")</script>';
  const [issue] = gate.checkInlineScripts(html, "f", gate.inlineScriptPolicy(TEMPLATE_CSP));
  assert.match(issue.message, /^A script on this page/);
});

test("checkInlineScripts: 'unsafe-inline' or allowed speculation rules pass", () => {
  const html = "<script>a()</script>";
  assert.deepEqual(gate.checkInlineScripts(html, "f", gate.inlineScriptPolicy("script-src 'self' 'unsafe-inline'")), []);


  const speculation = '<script type="speculationrules">{"prerender":[{"where":{"href_matches":"/*"}}]}</script>';
  assert.equal(gate.checkInlineScripts(speculation, "f", gate.inlineScriptPolicy(TEMPLATE_CSP)).length, 1);
  assert.deepEqual(
    gate.checkInlineScripts(speculation, "f", gate.inlineScriptPolicy("script-src 'self' 'inline-speculation-rules'")),
    [],
  );
});

test("checkInlineScripts: a real sha256 hash in the CSP allows exactly that script", () => {
  const body = "a()";
  const digest = preDeploy.cspScriptHash("sha256", body);
  const policy = gate.inlineScriptPolicy(`script-src 'self' 'sha256-${digest}'`);
  assert.deepEqual(gate.checkInlineScripts(`<script>${body}</script>`, "f", policy, preDeploy.cspScriptHash), []);
  assert.equal(gate.checkInlineScripts("<script>a() </script>", "f", policy, preDeploy.cspScriptHash).length, 1);
  // Without a hasher the hash can't be verified, so the script is reported.
  assert.equal(gate.checkInlineScripts(`<script>${body}</script>`, "f", policy).length, 1);
});

test("the deploy scan blocks an inline script against the served CSP, and passes 'unsafe-inline'", async () => {
  const run = promisify(execFile);
  const scan = async (csp: string) => {
    const site = await mkdtemp(join(tmpdir(), "gate-inline-"));
    try {
      await mkdir(join(site, "dist"), { recursive: true });
      await writeFile(join(site, "dist", "_headers"), `/*\n  Content-Security-Policy: ${csp}\n`);
      await writeFile(join(site, "dist", "index.html"), "<!doctype html><script>a()</script>");
      const result = await run(process.execPath, [tsxCli, join(here, "pre-deploy-check.ts"), "--json"], { cwd: site })
        .catch((error: { stdout?: string }) => ({ stdout: error.stdout ?? "" }));
      return JSON.parse(result.stdout) as { failures: Array<{ category: string; file?: string; message: string }> };
    } finally {
      await rm(site, { recursive: true, force: true });
    }
  };
  const strict = await scan(TEMPLATE_CSP);
  assert.ok(strict.failures.some((i) => i.file === "dist/index.html" && /won't run once published/.test(i.message)));
  const lax = await scan("default-src 'self'; script-src 'self' 'unsafe-inline'");
  assert.ok(!lax.failures.some((i) => /won't run once published/.test(i.message)));
});

test("checkInlineScripts: an src= inside another attribute's value isn't an src attribute", () => {
  const html = '<script data-note="src=/x.js">a()</script>';
  assert.equal(gate.checkInlineScripts(html, "f", gate.inlineScriptPolicy(TEMPLATE_CSP)).length, 1);
});

test("checkInlineScripts: custom elements named script-* are not scripts", () => {
  // Review repro on #2229: the opener used to match <script-loader> and run on to the next
  // real </script>, taking the markup in between as an inline body.
  const html = '<script-loader>hello</script-loader><script src="/a.js"></script>';
  assert.deepEqual(gate.checkInlineScripts(html, "f", gate.inlineScriptPolicy("script-src 'self'")), []);
  // A real inline script after one is still found, and closing tags with attributes or spaces end it.
  const both = "<script-x>y</script-x><script>a()</script ><script\tsrc=/b.js></script>";
  assert.equal(gate.checkInlineScripts(both, "f", gate.inlineScriptPolicy("script-src 'self'")).length, 1);
});

test("checkInlineScripts: commented-out scripts are skipped, live ones after them are not", () => {
  const policy = gate.inlineScriptPolicy("script-src 'self'");
  assert.deepEqual(gate.checkInlineScripts("<!-- <script>alert(1)</script> -->", "f", policy), []);
  assert.deepEqual(gate.checkInlineScripts("<!-- unterminated <script>alert(1)</script>", "f", policy), []);
  const [issue] = gate.checkInlineScripts("<!-- <script>old()</script> --><script>live()</script>", "f", policy);
  assert.match(issue.message, /"live\(\)"/);
});

test("checkInlineScripts: a CRLF script matches the hash of its LF-normalized text", () => {
  // Review repro on #2229: the browser hashes the tokenizer's LF-normalized text, not raw bytes.
  const digest = preDeploy.cspScriptHash("sha256", "a();\nb();");
  const policy = gate.inlineScriptPolicy(`script-src 'self' 'sha256-${digest}'`);
  for (const body of ["a();\r\nb();", "a();\rb();", "a();\nb();"]) {
    assert.deepEqual(gate.checkInlineScripts(`<script>${body}</script>`, "f", policy, preDeploy.cspScriptHash), [], JSON.stringify(body));
  }
});

// --- Inline event handlers and javascript: URLs the site's own CSP would block (#2232) --------

test("inlineAttributePolicy: script-src-attr governs handlers, script-src-elem javascript: URLs", () => {
  const template = gate.inlineAttributePolicy(TEMPLATE_CSP);
  assert.equal(template.handlersAllowAll, false);
  assert.equal(template.javascriptURLsAllowAll, false);
  const attrOnly = gate.inlineAttributePolicy("script-src 'self'; script-src-attr 'unsafe-inline'");
  assert.equal(attrOnly.handlersAllowAll, true);
  assert.equal(attrOnly.javascriptURLsAllowAll, false);
  const elemOnly = gate.inlineAttributePolicy("script-src 'self'; script-src-elem 'unsafe-inline'");
  assert.equal(elemOnly.handlersAllowAll, false);
  assert.equal(elemOnly.javascriptURLsAllowAll, true);
  assert.equal(gate.inlineAttributePolicy(null).handlersAllowAll, true);
  assert.equal(gate.inlineAttributePolicy("frame-ancestors 'none'").javascriptURLsAllowAll, true);
});

test("inlineAttributePolicy: a hash allows a handler only alongside 'unsafe-hashes'", () => {
  assert.equal(gate.inlineAttributePolicy("script-src 'self' 'sha256-abc='").handlerHashes.size, 0);
  assert.deepEqual([...gate.inlineAttributePolicy("script-src 'self' 'unsafe-hashes' 'sha256-abc='").handlerHashes], ["sha256-abc="]);
  // A hash still switches 'unsafe-inline' off.
  assert.equal(gate.inlineAttributePolicy("script-src 'unsafe-inline' 'sha256-abc='").handlersAllowAll, false);
});

test("checkInlineHandlers: a real <button onclick> is one error naming the page and the handler", () => {
  const html = '<button type="button" onclick="toggleMenu()">Menu</button>';
  const issues = gate.checkInlineHandlers(html, "dist/index.html", gate.inlineAttributePolicy(TEMPLATE_CSP));
  assert.equal(issues.length, 1);
  assert.equal(issues[0].severity, "error");
  assert.equal(issues[0].category, "csp-misconfigured");
  assert.equal(issues[0].file, "dist/index.html");
  assert.match(issues[0].message, /^A piece of JavaScript written into this page's HTML won't run/);
  assert.match(issues[0].message, /<button onclick="toggleMenu\(\)">/);
  assert.ok(issues[0].remediation);
});

test("checkInlineHandlers: javascript: URLs are reported however they're written", () => {
  const policy = gate.inlineAttributePolicy(TEMPLATE_CSP);
  for (const html of [
    '<a href="javascript:openChat()">Chat</a>',
    "<a HREF='JavaScript:openChat()'>",
    '<a href=" javascript:openChat()">',
    '<a href="java\tscript:openChat()">',
    '<a href="javascript&#58;openChat()">',
    '<a href="javascript&colon;openChat()">',
    '<form action="javascript:send()"></form>',
    '<button formaction="javascript:send()">',
    '<iframe src="javascript:draw()"></iframe>',
    '<svg><a xlink:href="javascript:go()"><text>x</text></a></svg>',
  ]) {
    assert.equal(gate.checkInlineHandlers(html, "f", policy).length, 1, html);
  }
});

test("checkInlineHandlers: ESI directives, data-on*, quoted values, comments and raw text pass", () => {
  const policy = gate.inlineAttributePolicy(TEMPLATE_CSP);
  for (const html of [
    // The template's own ESI component output: an edge directive, not a DOM event handler.
    '<esi:include src="/fragments/count" onerror="continue"/>',
    '<button data-onclick="toggleMenu">Menu</button>',
    '<div title="onclick=alert(1)">x</div>',
    '<div title=\'<a onclick="x()">\'>x</div>',
    '<!-- <button onclick="old()">x</button> -->',
    '<script>document.body.innerHTML = \'<b onclick="x()">\';</script>',
    '<textarea><a href="javascript:x()">sample</a></textarea>',
    '<style>/* <a onclick="x()"> */</style>',
    '<noscript><a href="javascript:x()">x</a></noscript>',
    '<button onclick="">x</button>',
    // No-op placeholders: blocked or not, clicking them does nothing.
    '<a href="javascript:void(0)">x</a>',
    '<a href="javascript:void 0;">x</a>',
    '<a href="javascript:;">x</a>',
    '<a href="javascript:">x</a>',
    '<a href="/javascript:x">x</a>',
    "<p>Use onclick=\"x()\" sparingly &lt;a onclick=x&gt;</p>",
  ]) {
    assert.deepEqual(gate.checkInlineHandlers(html, "f", policy), [], html);
  }
});

test("checkInlineHandlers: handlers on custom elements and SVG are checked; live ones after raw text are found", () => {
  const policy = gate.inlineAttributePolicy(TEMPLATE_CSP);
  assert.equal(gate.checkInlineHandlers('<my-widget onclick="go()"></my-widget>', "f", policy).length, 1);
  assert.equal(gate.checkInlineHandlers('<svg onload="draw()"></svg>', "f", policy).length, 1);
  assert.equal(gate.checkInlineHandlers('<script onload="ready()" src="/a.js"></script>', "f", policy).length, 1);
  const html = '<script>"<b onclick=x>"</script><textarea>t</textarea><img src=a.png onerror="fallback(this)">';
  const [issue] = gate.checkInlineHandlers(html, "f", policy);
  assert.match(issue.message, /<img onerror="fallback\(this\)">/);
});

test("checkInlineHandlers: counts every blocked attribute on a page in its one error", () => {
  const html = '<body onload="init()"><a href="javascript:openChat()">x</a><button onclick="a()">y</button>';
  const issues = gate.checkInlineHandlers(html, "f", gate.inlineAttributePolicy(TEMPLATE_CSP));
  assert.equal(issues.length, 1);
  assert.match(issues[0].message, /^3 pieces of JavaScript/);
  assert.match(issues[0].message, /<body onload="init\(\)">/);
});

test("checkInlineHandlers: 'unsafe-inline' allows them; 'unsafe-hashes' + a matching hash allows that handler", () => {
  const html = '<button onclick="a()">x</button>';
  assert.deepEqual(gate.checkInlineHandlers(html, "f", gate.inlineAttributePolicy("script-src 'self' 'unsafe-inline'")), []);
  const digest = preDeploy.cspScriptHash("sha256", "a()");
  const hashed = gate.inlineAttributePolicy(`script-src 'self' 'unsafe-hashes' 'sha256-${digest}'`);
  assert.deepEqual(gate.checkInlineHandlers(html, "f", hashed, preDeploy.cspScriptHash), []);
  // Character references are decoded before hashing, as the browser does.
  const quoted = preDeploy.cspScriptHash("sha256", 'a("x")');
  const quotedPolicy = gate.inlineAttributePolicy(`script-src 'self' 'unsafe-hashes' 'sha256-${quoted}'`);
  assert.deepEqual(gate.checkInlineHandlers('<b onclick="a(&quot;x&quot;)">', "f", quotedPolicy, preDeploy.cspScriptHash), []);
  assert.equal(gate.checkInlineHandlers('<button onclick="b()">x</button>', "f", hashed, preDeploy.cspScriptHash).length, 1);
  // Without 'unsafe-hashes' the same hash doesn't allow the handler.
  const noUnsafeHashes = gate.inlineAttributePolicy(`script-src 'self' 'sha256-${digest}'`);
  assert.equal(gate.checkInlineHandlers(html, "f", noUnsafeHashes, preDeploy.cspScriptHash).length, 1);
  // A hash never allows a javascript: URL.
  assert.equal(gate.checkInlineHandlers('<a href="javascript:a()">x</a>', "f", hashed, preDeploy.cspScriptHash).length, 1);
});

test("the deploy scan blocks an inline handler against the served CSP, and passes the ESI directive", async () => {
  const run = promisify(execFile);
  const site = await mkdtemp(join(tmpdir(), "gate-handler-"));
  try {
    await mkdir(join(site, "dist"), { recursive: true });
    await writeFile(join(site, "dist", "_headers"), `/*\n  Content-Security-Policy: ${TEMPLATE_CSP}\n`);
    await writeFile(join(site, "dist", "index.html"), '<!doctype html><button onclick="a()">x</button>');
    await writeFile(join(site, "dist", "esi.html"), '<!doctype html><esi:include src="/f" onerror="continue"/>');
    const result = await run(process.execPath, [tsxCli, join(here, "pre-deploy-check.ts"), "--json"], { cwd: site })
      .catch((error: { stdout?: string }) => ({ stdout: error.stdout ?? "" }));
    const { failures } = JSON.parse(result.stdout) as { failures: Array<{ file?: string; message: string }> };
    const handlerFailures = failures.filter((i) => /written into this page's HTML/.test(i.message));
    assert.deepEqual(handlerFailures.map((i) => i.file), ["dist/index.html"]);
  } finally {
    await rm(site, { recursive: true, force: true });
  }
});

test("abruptly closed comments end where the browser ends them, in both inline checks (#2235 review)", () => {
  const attributePolicy = gate.inlineAttributePolicy("script-src 'self'");
  const scriptPolicy = gate.inlineScriptPolicy("script-src 'self'");
  for (const comment of ["<!-->", "<!--->", "<!-- x --!>"]) {
    const handler = `${comment}<button onclick="go()">x</button><p>--></p>`;
    assert.equal(gate.checkInlineHandlers(handler, "f", attributePolicy).length, 1, handler);
    const script = `${comment}<script>go()</script><p>--></p>`;
    assert.equal(gate.checkInlineScripts(script, "f", scriptPolicy).length, 1, script);
  }
  // An ordinary comment still hides what's inside it, including the empty <!---->.
  assert.deepEqual(gate.checkInlineHandlers('<!----><!-- <b onclick="x()"> -->', "f", attributePolicy), []);
});

test("checkInlineHandlers: <object data> and <iframe srcdoc> are checked (#2235 review)", () => {
  const policy = gate.inlineAttributePolicy(TEMPLATE_CSP);
  assert.equal(gate.checkInlineHandlers('<object data="javascript:alert(1)"></object>', "f", policy).length, 1);
  assert.deepEqual(gate.checkInlineHandlers('<object data="/movie.svg"></object>', "f", policy), []);
  const [issue] = gate.checkInlineHandlers('<iframe srcdoc="&lt;button onclick=&quot;a()&quot;&gt;x"></iframe>', "f", policy);
  assert.match(issue.message, /<button onclick="a\(\)">/);
  // A srcdoc nested in a srcdoc is followed too.
  const nested = '<iframe srcdoc="&lt;iframe srcdoc=&quot;&amp;lt;b onclick=a()&amp;gt;&quot;&gt;"></iframe>';
  assert.equal(gate.checkInlineHandlers(nested, "f", policy).length, 1);
  assert.deepEqual(gate.checkInlineHandlers('<iframe srcdoc="&lt;p&gt;hi"></iframe>', "f", policy), []);
});

test("checkInlineHandlers: comment-only and other no-op javascript: bodies pass; a line break makes one live (#2235 review)", () => {
  const policy = gate.inlineAttributePolicy(TEMPLATE_CSP);
  for (const url of ["javascript://", "javascript:// placeholder", "javascript:void 0", "javascript:void(1);", "javascript:undefined", "javascript:%20"]) {
    assert.deepEqual(gate.checkInlineHandlers(`<a href="${url}">x</a>`, "f", policy), [], url);
  }
  for (const url of ["javascript://%0Aalert(1)", "javascript://%E2%80%A8alert(1)", "javascript:void(go())", "javascript:%61lert(1)"]) {
    assert.equal(gate.checkInlineHandlers(`<a href="${url}">x</a>`, "f", policy).length, 1, url);
  }
});

// #2306: a check that matches a value reports where, with the value masked.

test("maskExcerpt: keeps two characters at each end of a long value, one at the start of a short one", () => {
  assert.equal(gate.maskExcerpt("jo@example.com"), "jo…om");
  assert.equal(gate.maskExcerpt("secret"), "s…");
  assert.equal(gate.maskExcerpt(""), "…");
});

test("locateMatch: 1-based line and column of the match", () => {
  const content = "line one\nline two has 555-123-4567 here\n";
  const index = content.indexOf("555");
  assert.deepEqual(gate.locateMatch(content, index, 12, gate.maskDigits), { line: 2, column: 14, excerpt: "•••-•••-••67" });
  assert.deepEqual(gate.locateMatch("abc", 0, 3), { line: 1, column: 1, excerpt: "a…" });
});

test("checkPII: an email finding gives the location, and never the address", () => {
  const html = "<html>\n<body>\n  <p>Write to jo.smith@example.com today</p>\n</body>";
  const [issue] = gate.checkPII(html, "dist/index.html");
  assert.equal(issue.category, "pii-email");
  assert.deepEqual(issue.location, { line: 3, column: 15, excerpt: "jo…om" });
  assert.doesNotMatch(JSON.stringify(issue), /jo\.smith@example\.com/);
});

test("checkPII: a mailto link before the address does not shift its column", () => {
  const html = '<a href="mailto:hi@example.com">Mail</a> admin@internal.example.com';
  const [issue] = gate.checkPII(html, "dist/contact/index.html");
  assert.equal(issue.location?.column, html.indexOf("admin@") + 1);
});

test("checkPII: phone and SSN findings give their locations", () => {
  const issues = gate.checkPII("Call 555-123-4567.\nSSN 123-45-6789", "dist/a/index.html");
  const byCategory = Object.fromEntries(issues.map((i) => [i.category, i.location]));
  assert.deepEqual(byCategory["pii-phone"], { line: 1, column: 6, excerpt: "•••-•••-••67" });
  assert.deepEqual(byCategory["pii-ssn"], { line: 2, column: 5, excerpt: "•••-••-••89" });
});

test("maskDigits: shows only the last two digits and keeps the separators", () => {
  assert.equal(gate.maskDigits("123-45-6789"), "•••-••-••89");
  assert.equal(gate.maskDigits("555-1234"), "•••-••34");
  assert.equal(gate.maskDigits("5551234567"), "••••••••67");
});

test("checkPII: an SSN excerpt contains none of the first seven digits", () => {
  const [issue] = gate.checkPII("<p>SSN: 123-45-6789</p>", "dist/a/index.html");
  assert.equal(issue.category, "pii-ssn");
  assert.doesNotMatch(issue.location?.excerpt ?? "", /[1-7]/);
});

test("checkSecrets: a secret finding gives the location, and never the secret", () => {
  const key = "AKIAABCDEFGHIJKLMNOP";
  const [issue] = gate.checkSecrets(`const a = 1;\nconst k = "${key}";`, "dist/_astro/x.js");
  assert.equal(issue.category, "exposed-token");
  assert.deepEqual(issue.location, { line: 2, column: 12, excerpt: "AK…OP" });
  assert.doesNotMatch(JSON.stringify(issue), new RegExp(key));
});

// #2306: the scan says which findings the app may repair by itself.

test("checkPII: an email on a built page can be made a mailto link; elsewhere, or other PII, can't", () => {
  const page = gate.checkPII("<p>jo@example.com</p>", "dist/contact/index.html");
  assert.equal(page[0].fix, "mailto-link");
  const script = gate.checkPII("var a = 'jo@example.com';", "dist/_astro/a.js");
  assert.equal(script[0].fix, undefined);
  const phone = gate.checkPII("<p>555-123-4567</p>", "dist/contact/index.html");
  assert.equal(phone[0].fix, undefined);
});

test("checkPII: a mailto link that shows its own address passes, so the mailto-link repair clears the finding", () => {
  const plain = gate.checkPII("<p>Write jo.smith@example.com</p>", "dist/index.html");
  assert.equal(plain[0].fix, "mailto-link");
  // What the repair makes, in the shapes a site build can emit.
  for (const html of [
    '<p>Write <a href="mailto:jo.smith@example.com">jo.smith@example.com</a></p>',
    "<p><a class=\"c\" href='mailto:Jo.Smith@example.com?subject=Hi' rel=\"me\">\n  jo.smith@example.com </a></p>",
  ]) {
    assert.deepEqual(gate.checkPII(html, "dist/index.html"), [], html);
  }
});

test("checkPII: a mailto link still flags a different address shown as its text, or an address beside it", () => {
  const other = gate.checkPII('<a href="mailto:jo@example.com">someone.else@example.com</a>', "dist/index.html");
  assert.equal(other[0].location?.excerpt, "so…om");
  const beside = gate.checkPII('<a href="mailto:jo@example.com">jo@example.com</a> and al.ex@example.com', "dist/index.html");
  assert.equal(beside[0].location?.excerpt, "al…om");
});

test("checkPII: the mailto self-link match stays linear on unclosed anchors", () => {
  const start = Date.now();
  gate.checkPII("<a ".repeat(200_000), "dist/index.html");
  gate.checkPII('<a href="mailto:a@b.co">'.repeat(50_000), "dist/index.html");
  // A long whitespace run after a mailto anchor that never closes as `</a>` (#2336 review).
  gate.checkPII(`<a href="mailto:a@b.co">${" ".repeat(200_000)}x<b>`, "dist/index.html");
  gate.checkPII(`<a href="mailto:a@b.co">${" \n\t".repeat(50_000)}</b>`, "dist/index.html");
  assert.ok(Date.now() - start < 2000, `took ${Date.now() - start} ms`);
});

// #2676: text that only looks like an email address or a phone number.

/** The categories `checkPII` reports for `content`, in order. */
function piiCategories(content: string, file = "dist/index.html", published?: gate.PublishedContacts): string[] {
  return gate.checkPII(content, file, published).map((i) => i.category);
}

test("checkPII: a fediverse handle is not an email address (#2676)", () => {
  for (const content of [
    '<meta name="fediverse:creator" content="@user@example.com">',
    "<p>Follow me: @user@example.com</p>",
    "@user@example.com",
    '<a href="https://social.example/@user@example.com">(@user@example.com)</a>',
  ]) {
    assert.deepEqual(piiCategories(content), [], content);
  }
});

test("checkPII: the fediverse:creator tag may leave out the handle's first @ (#2676)", () => {
  for (const content of [
    '<meta name="fediverse:creator" content="user@example.com">',
    "<META content='user@example.com' name='fediverse:creator' />",
    "<meta name=fediverse:creator content=user@example.com>",
    '<meta\n  name="fediverse:creator"\n  content="user@example.com"\n>',
  ]) {
    assert.deepEqual(piiCategories(content), [], content);
  }
});

test("checkPII: an email near a handle or a fediverse:creator tag is still found (#2676)", () => {
  for (const [content, at] of [
    ["<p>@user@example.com or jo.smith@example.com</p>", "jo.smith@"],
    ['<meta name="fediverse:creator" content="user@example.com"><p>user@example.com</p>', "user@example.com</p>"],
    // Only the handle itself is ignored: not other text in the tag, and not other tags.
    ['<meta name="fediverse:creator" content="Write to user@example.com">', "user@"],
    ['<meta name="fediverse:creator" content="@user@example.com" data-owner="jo@example.com">', "jo@"],
    ['<meta name="author" content="user@example.com">', "user@"],
    // An `@` inside a run of address characters doesn't start a handle.
    ["<p>jo@smith@example.com</p>", "smith@"],
  ] as const) {
    const issues = gate.checkPII(content, "dist/index.html");
    assert.deepEqual(issues.map((i) => i.category), ["pii-email"], content);
    assert.equal(issues[0].location?.column, content.indexOf(at) + 1, content);
  }
});

test("checkPII: a Unix time is not a phone number (#2676)", () => {
  // The lines of a Keybase proof file that stopped a publish. The owner can't edit a signed file.
  assert.deepEqual(piiCategories('  "ctime": 1715712598,\n  "expire_in": 504576000,\n', "dist/.well-known/keybase.txt"), []);
  assert.deepEqual(piiCategories('<time data-unix="1000000000">1999999999</time>'), []);
});

test("checkPII: a real phone number is still found, with or without separators (#2676)", () => {
  for (const [content, excerpt] of [
    ["Call 555-123-4567", "•••-•••-••67"],
    ["Call 555.123.4567", "•••.•••.••67"],
    ["Call 5551234567", "••••••••67"],
    ["Call +1-555-123-4567", "•••-•••-••67"],
    ['{"telephone": 5551234567}', "••••••••67"],
    ['<a href="tel:5551234567">Call</a>', "••••••••67"],
    // Only a bare number is a time: these say they're phone numbers.
    ["Call 155-123-4567", "•••-•••-••67"],
    ['<a href="tel:1123456789">Call</a>', "••••••••89"],
    // A time before a phone number doesn't hide it.
    ['{"at": 1715712598, "call": "555-123-4567"}', "•••-•••-••67"],
  ]) {
    const issues = gate.checkPII(content, "dist/index.html");
    assert.deepEqual(issues.map((i) => i.category), ["pii-phone"], content);
    assert.equal(issues[0].location?.excerpt, excerpt, content);
  }
});

test("checkPII: an address the owner published passes anywhere; any other address doesn't (#2676)", () => {
  const published = { emails: new Set(["me@example.com"]), phones: new Set<string>() };
  const feed = "<feed><author><name>Jo</name><email>Me@Example.com</email></author></feed>";
  assert.deepEqual(piiCategories(feed, "dist/atom.xml"), ["pii-email"]);
  assert.deepEqual(piiCategories(feed, "dist/atom.xml", published), []);
  for (const other of ["jo@example.com", "not.me@example.com", "me@example.com.au"]) {
    const [issue] = gate.checkPII(`${feed}\n<p>${other}</p>`, "dist/atom.xml", published);
    assert.equal(issue?.category, "pii-email", other);
    assert.equal(issue.location?.line, 2, other);
  }
});

test("checkPII: an address that masks like the published one offers no link, and an excerpt that finds nothing (#2681 review)", () => {
  const published = { emails: new Set(["me@example.com"]), phones: new Set<string>() };
  const page = "<p>me@example.com</p>\n<p>me@gmail.com</p>";
  const [ambiguous] = gate.checkPII(page, "dist/index.html", published);
  assert.deepEqual(ambiguous.location, { line: 2, column: 4, excerpt: "me…" });
  assert.notEqual(ambiguous.location?.excerpt, gate.maskExcerpt("me@example.com"));
  assert.equal(ambiguous.fix, undefined);
  // An address with another mask keeps both, also when a third address shares it.
  const [other] = gate.checkPII("<p>me@example.com jane@example.com jack@example.com</p>", "dist/index.html", published);
  assert.equal(other.location?.excerpt, "ja…om");
  assert.equal(other.fix, "mailto-link");
});

test("checkPII: the phone number the owner published passes in any format; any other number doesn't (#2676)", () => {
  const published = { emails: new Set<string>(), phones: new Set(["4085551234"]) };
  const footer = '<a class="p-tel" href="tel:408-555-1234">408-555-1234</a>';
  assert.deepEqual(piiCategories(footer), ["pii-phone"]);
  for (const content of [footer, "+1-408-555-1234", "408.555.1234", "4085551234"]) {
    assert.deepEqual(piiCategories(content, "dist/index.html", published), [], content);
  }
  const [other] = gate.checkPII(`${footer}\n<p>408-555-9967</p>`, "dist/index.html", published);
  assert.deepEqual(other.location, { line: 2, column: 4, excerpt: "•••-•••-••67" });
  // An SSN never passes, whatever the profile holds.
  assert.deepEqual(piiCategories("123-45-6789", "dist/index.html", { ...published, phones: new Set(["123456789"]) }), ["pii-ssn"]);
});

test("checkPII: a phone number that masks like the published one gets an excerpt that finds nothing (#2681 review)", () => {
  const published = { emails: new Set<string>(), phones: new Set(["4085551234"]) };
  const [issue] = gate.checkPII("<p>408-555-1234</p>\n<p>415-555-9934</p>", "dist/index.html", published);
  assert.deepEqual(issue.location, { line: 2, column: 4, excerpt: "•••-•••-••••" });
});

// #2775: coordinates in a link, and a contact address in a feed.

/** The template's own page body and three feeds for one post, as the build writes them. */
async function builtPost(body: string): Promise<Record<string, string>> {
  const { code } = await (await createMarkdownProcessor()).render(body);
  const site = "https://example.com/";
  const entry = { id: "lunch", collection: "notes", data: { publishDate: new Date("2026-12-25") }, body };
  const o = { title: "Notes", description: "Notes", site, feedUrl: `${site}feed`, items: [toFeedItem("notes", entry, site, code)] };
  return {
    "dist/notes/lunch/index.html": code,
    "dist/rss.xml": await (await renderRss(o)).text(),
    "dist/atom.xml": await renderAtom(o).text(),
    "dist/feed.json": await renderJsonFeed(o).text(),
  };
}

test("checkPII: a post with coordinates in a link and a mailto contact passes in the page and the feeds (#2775)", async () => {
  // The link that stopped a real import: a search for lunch in an area of a map.
  const map = "https://www.yelp.com/search?find_desc=lunch&l=g%3A-121.901979446%2C37.3268981241%2C-121.876401901%2C37.3473708175";
  for (const body of [
    `[Lunch](${map}) with [jo@example.com](mailto:jo@example.com).`,
    "Write to [jo@example.com](mailto:jo@example.com?subject=Hi&body=Hello) or [Jo@Example.com](mailto:jo@example.com \"Email Jo\").",
    // Markdown makes a bare address a link too, but the feed's summary shows it as written.
    "Write to jo@example.com.",
  ]) {
    for (const [file, content] of Object.entries(await builtPost(body))) {
      assert.ok(content.includes("jo@example.com"), file);
      assert.deepEqual(gate.checkPII(content, file), [], `${file}: ${body}`);
    }
  }
});

test("checkPII: a phone number in a link, or an address that isn't linked, still fails in the page and the feeds (#2775)", async () => {
  for (const [body, category] of [
    ["[Call](https://example.com/call?n=4085551234)", "pii-phone"],
    ["[Map](https://example.com/?ll=37.3268981241,-121.9552356&tel=408.555.1234)", "pii-phone"],
    ["[Call](tel:+1.4085551234)", "pii-phone"],
    ["[Ask Jo](mailto:jo@example.com), then `sam@example.com`.", "pii-email"],
    ["[jo@example.com](mailto:jo@example.com), then `sam@example.com`.", "pii-email"],
  ] as const) {
    for (const [file, content] of Object.entries(await builtPost(body))) {
      assert.deepEqual(piiCategories(content, file), [category], `${file}: ${body}`);
    }
  }
});

test("checkPII: a coordinate in a link address is not a phone number (#2775)", () => {
  for (const content of [
    '<a href="https://www.google.com/maps/@37.3541079,-121.9552356,17z">Map</a>',
    '<iframe src="https://www.google.com/maps/embed?pb=!1m14!1d3172.3268981241!2d-121.9552356!3d37.3541079"></iframe>',
    '<a href="geo:37.3268981241,-121.9552356">Map</a>',
    // A `+` after a comma is a space.
    '<a href="https://maps.google.com/?q=48.8583701234,+2.2944812345">Map</a>',
    '<a href="https://maps.google.com/?q=48.8583701234%2C%2B2.2944812345">Map</a>',
    // A longitude that looks like a phone number with its country code, next to a latitude.
    '<a href="https://example.com/?lat=43.6044622345&#x26;lon=1.4442469012">Map</a>',
    "<a href='/map/#12/37.3268981241/-121.9552356'>Map</a>",
    "&lt;a href=&quot;/map/?ll=37.3268981241,121.9552356&quot;&gt;Map&lt;/a&gt;",
    '{"html":"<a href=\\"/map/?ll=37.3268981241,121.9552356\\">Map</a>"}',
  ]) {
    assert.deepEqual(piiCategories(content), [], content);
  }
});

test("checkPII: only a coordinate is ignored, and only in a link address (#2775)", () => {
  for (const [content, excerpt] of [
    // Phone numbers with dots, as a link or a link's text.
    ['<a href="https://example.com/408.555.1234">Call</a>', "•••.•••.••34"],
    ['<a href="https://example.com/408.5551234">Call</a>', "•••.•••••34"],
    ['<a href="https://example.com/1.408.555.1234">Call</a>', "•••.•••.••34"],
    ['<a href="https://example.com/?n=+1.4085551234">Call</a>', "••••••••34"],
    ['<a href="https://example.com/?n=%2B1.4085551234">Call</a>', "••••••••34"],
    // With its country code. Another number like it doesn't make it a coordinate.
    ['<a href="https://example.com/call?n=1.4085551234">Call</a>', "••••••••34"],
    ['<a href="https://wa.me/1.4085551234">Call</a>', "••••••••34"],
    ['<a href="https://example.com/?a=1.4085551234&b=1.4155551234">Call</a>', "••••••••34"],
    // The address ends before the text that follows it.
    ['<a href="https://example.com/">1.4085551234</a>', "••••••••34"],
    ["&lt;a href=&quot;https://example.com/&quot;&gt;1.4085551234&lt;/a&gt;", "••••••••34"],
    ["&lt;a href=&#34;https://example.com/?ll=37.3,-121.955&#34;&#62;1.4085551234&#60;/a&#62;", "••••••••34"],
    ["&amp;lt;a href=&amp;quot;https://example.com/?ll=37.3,-121.955&amp;quot;&amp;gt;1.4085551234", "••••••••34"],
    ['<a href="tel:1.4085551234">Call</a>', "••••••••34"],
    // A coordinate doesn't hide a phone number after it.
    ['<a href="https://example.com/?ll=37.3268981241">Call 408-555-1234</a>', "•••-•••-••34"],
  ] as const) {
    const issues = gate.checkPII(content, "dist/index.html");
    assert.deepEqual(issues.map((i) => i.category), ["pii-phone"], content);
    assert.equal(issues[0].location?.excerpt, excerpt, content);
  }
});

test("checkPII: the text of a mailto link passes in each way a feed escapes it (#2775)", () => {
  for (const [file, content] of [
    ["dist/feed.xml", "&lt;a href=&quot;mailto:jo@example.com&quot;&gt;jo@example.com&lt;/a&gt;"],
    ["dist/feed.xml", '&lt;a href="mailto:jo@example.com?a=1&amp;amp;b=2">jo@example.com&lt;/a>'],
    ["dist/feed.xml", "&#60;a href=&#34;mailto:jo@example.com&#34;&#62;jo@example.com&#60;/a&#62;"],
    ["dist/feed.xml", '<![CDATA[<a href="mailto:jo@example.com">jo@example.com</a>]]>'],
    ["dist/feed.json", '{"content_html":"<a href=\\"mailto:jo@example.com\\">jo@example.com</a>"}'],
    ["dist/feed.json", '{"content_html":"<a href=\\"mailto:jo@example.com\\">jo@example.com<\\/a>"}'],
    ["dist/index.html", '<a title="a &gt; b" href="mailto:jo@example.com">jo@example.com</a>'],
  ] as const) {
    assert.deepEqual(piiCategories(content, file), [], content);
    // Another address in the same file is still found, at its own place.
    const [issue] = gate.checkPII(`${content}\n<p>sam@example.com</p>`, file);
    assert.deepEqual(issue?.location, { line: 2, column: 4, excerpt: "sa…om" }, content);
  }
});

test("checkPII: an address that masks like a linked one offers no link, and an excerpt that finds nothing (#2775)", () => {
  const [issue] = gate.checkPII('<a href="mailto:jo@example.com">jo@example.com</a>\n<p>joe@example.com</p>', "dist/index.html");
  assert.deepEqual(issue.location, { line: 2, column: 4, excerpt: "jo…" });
  assert.equal(issue.fix, undefined);
});

test("checkPII: the link and feed matches stay linear (#2775)", () => {
  const start = Date.now();
  for (const piece of ["https://", "href=", "href=   ", "&", "&quot;", "1", "1.", "1.2345678901", "1.4085551234,", "&amp;", "&#", "a.", "[a", "[a@b.co](", "\\"]) {
    gate.checkPII(`mailto: ${piece.repeat(100_000)}`, "dist/feed.xml");
    gate.checkPII(`mailto: https://${piece.repeat(100_000)}`, "dist/feed.xml");
    gate.checkPII(`mailto: [a@${piece.repeat(100_000)}`, "dist/feed.xml");
  }
  assert.ok(Date.now() - start < 5000, `took ${Date.now() - start} ms`);
});
