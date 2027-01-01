// Global Privacy Control (`privacy-signal.ts`): which tags of a page are held back, and what the
// page's script and the consent banner then start, in a DOM (happy-dom). `privacy-signal.build.test.ts`
// checks a real build.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Window } from "happy-dom";
import { holdTrackers, PRIVACY_SIGNAL_SCRIPT_PATH } from "./privacy-signal.ts";

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");
const PAGE_SCRIPT = read("./privacy-signal/page.js");
const BANNER_SCRIPT = read("../public/scripts/consent-banner.js");

const BEACON = `<script defer src="https://static.cloudflareinsights.com/beacon.min.js" data-cf-beacon='{"token":"a>b"}'></script>`;
const PIXEL = '<script async src="https://ads.example/pixel.js"></script>';
const block = (tags: string) => `<!-- anglesite:analytics-start -->\n${tags}\n<!-- anglesite:analytics-end -->`;
const document = (head: string, body = "") => `<!doctype html><html><head>${head}</head><body>${body}</body></html>`;
const banner = (categories: string, policy = "geo") =>
  `<div id="consent-banner" hidden data-consent-categories="${categories}" data-consent-default-policy="${policy}" data-consent-version="1">`
  + '<button data-consent-action="reject">Reject all</button><button data-consent-action="accept">Accept all</button></div>'
  + '<script src="/scripts/consent-banner.js"></script>';

test("a page with no analytics and no consent banner stays as it is", () => {
  const html = document('<script type="application/ld+json">{"a":1}</script><script type="module" src="/_astro/a.js"></script>', "<p>Plausible.io</p>");
  assert.equal(holdTrackers(html), html);
});

test("the known services are held back anywhere, and every tag in the app's analytics block", () => {
  const plausible = '<script defer data-domain="a.example" src="https://plausible.io/js/script.js"></script>';
  const fathom = '<script src="https://cdn.usefathom.com/script.js" data-site="A" defer></script>';
  const ga4 = '<script async src="https://www.googletagmanager.com/gtag/js?id=G-1"></script><script src="/scripts/ga4.js" data-ga4-measurement-id="G-1"></script>';
  const own = '<script src="/scripts/share-buttons.js"></script>';
  const held = holdTrackers(document(plausible + fathom + ga4 + block(BEACON + PIXEL), own + PIXEL));
  assert.equal(held.match(/<script type="text\/plain" data-privacy-signal /g)?.length, 6);
  // A tag keeps everything else that it had.
  assert.ok(held.includes(BEACON.replace("<script", '<script type="text/plain" data-privacy-signal')));
  // Outside the block, a script of a service that isn't known stays as it is.
  assert.ok(held.includes(`<body>${own}${PIXEL}<script src="${PRIVACY_SIGNAL_SCRIPT_PATH}"></script></body>`));
  assert.equal(holdTrackers(held), held);
});

test("an inline script, a commented-out tag and a tag that is held back already stay as they are", () => {
  const tags = `<script>gtag("js")</script><!-- ${PIXEL} --><script type="text/plain" data-consent="ads" src="https://ads.example/a.js"></script>`;
  const html = document(block(tags));
  assert.equal(holdTrackers(html), html);
});

/** The page as a visitor's browser runs it: the scripts that run, by address, after each step. */
function visit(html: string, options: { signal?: boolean; cookie?: string; timeZone?: string } = {}) {
  const held = holdTrackers(html);
  const window = new Window({ url: "https://site.test/", settings: { disableJavaScriptFileLoading: true, disableJavaScriptEvaluation: true, handleDisabledFileLoadingAsSuccess: true } });
  const page = window.document;
  page.documentElement.innerHTML = held.replace(/^<!doctype html><html>|<\/html>$/g, "");
  if (options.cookie) page.cookie = `consent=${encodeURIComponent(options.cookie)}`;
  const navigator = { globalPrivacyControl: options.signal };
  const intl = { DateTimeFormat: () => ({ resolvedOptions: () => ({ timeZone: options.timeZone ?? "America/Los_Angeles" }) }) };
  const ran = new Set<unknown>();
  /** Runs the site's own scripts that didn't run yet, in the order of the page. */
  const runOwn = () => {
    for (const script of page.querySelectorAll("script[src^='/']")) {
      if (ran.has(script) || script.getAttribute("type") === "text/plain") continue;
      ran.add(script);
      Object.defineProperty(page, "currentScript", { configurable: true, value: script });
      const src = script.getAttribute("src");
      if (src === PRIVACY_SIGNAL_SCRIPT_PATH) new Function("document", "navigator", PAGE_SCRIPT)(page, navigator);
      if (src === "/scripts/consent-banner.js") new Function("window", "document", "Intl", BANNER_SCRIPT)(window, page, intl);
    }
  };
  runOwn();
  runOwn(); // What the banner started.
  return {
    running: () => [...page.querySelectorAll("script[src^='https:']")].filter((script) => script.getAttribute("type") !== "text/plain").map((script) => new URL(script.getAttribute("src")!).hostname),
    press: (action: string) => {
      page.querySelector<import("happy-dom").HTMLElement>(`[data-consent-action=${action}]`)!.click();
      runOwn();
    },
    bannerShows: () => page.getElementById("consent-banner")?.hasAttribute("hidden") === false,
    script: (host: string) => [...page.querySelectorAll("script")].find((script) => script.getAttribute("src")?.includes(host))!,
  };
}

const BOTH = ["static.cloudflareinsights.com", "ads.example"];

test("without a banner, the signal alone decides", () => {
  const html = document(block(BEACON + PIXEL));
  assert.deepEqual(visit(html).running(), BOTH);
  assert.deepEqual(visit(html, { signal: false }).running(), BOTH);
  assert.deepEqual(visit(html, { signal: true }).running(), []);
  const beacon = visit(html).script("cloudflareinsights");
  assert.equal(beacon.getAttribute("data-cf-beacon"), '{"token":"a>b"}');
  assert.equal(beacon.hasAttribute("data-privacy-signal"), false);
});

test("a module starts as a module", () => {
  const html = document(block('<script type="module" src="https://ads.example/m.js"></script>'));
  assert.equal(visit(html).script("ads.example").getAttribute("type"), "module");
  assert.deepEqual(visit(html, { signal: true }).running(), []);
});

test("with the signal, the banner allows nothing until the visitor answers", () => {
  const html = document(block(BEACON + PIXEL), banner("analytics,ads"));
  const before = visit(html, { signal: true });
  assert.deepEqual(before.running(), []);
  assert.equal(before.bannerShows(), true);
  before.press("accept");
  assert.deepEqual(before.running(), BOTH);
  // The answer from an earlier visit counts for more than the signal, either way.
  assert.deepEqual(visit(html, { signal: true, cookie: '{"version":"1","grants":{"analytics":true}}' }).running(), BOTH);
  assert.deepEqual(visit(html, { cookie: '{"version":"1","grants":{}}' }).running(), []);
});

test("without the signal, a banner that asks about analytics decides by its own policy", () => {
  const html = (policy: string) => document(block(BEACON), banner("analytics", policy));
  assert.deepEqual(visit(html("geo")).running(), [BOTH[0]]);
  assert.deepEqual(visit(html("geo"), { timeZone: "Europe/Paris" }).running(), []);
  assert.deepEqual(visit(html("strict")).running(), []);
});

test("the owner's own ads that wait for the banner obey the signal too", () => {
  const html = document("", '<script type="text/plain" data-consent="ads" src="https://ads.example/a.js"></script>' + banner("ads"));
  assert.deepEqual(visit(html).running(), ["ads.example"]);
  assert.deepEqual(visit(html, { signal: true }).running(), []);
});

test("a banner that doesn't ask about analytics has no say in them", () => {
  const html = document(block(BEACON), banner("embeds", "strict"));
  assert.deepEqual(visit(html).running(), [BOTH[0]]);
  assert.deepEqual(visit(html, { signal: true }).running(), []);
});

test("with a banner, a module waits for the answer too, and starts as a module", () => {
  const html = document(block('<script type="module" src="https://ads.example/m.js"></script>' + PIXEL), banner("analytics"));
  const grants = (analytics: boolean) => JSON.stringify({ version: "1", grants: { analytics } });
  assert.deepEqual(visit(html, { cookie: grants(false) }).running(), []);
  const allowed = visit(html, { signal: true, cookie: grants(true) });
  assert.deepEqual(allowed.running(), ["ads.example", "ads.example"]);
  assert.equal(allowed.script("m.js").getAttribute("type"), "module");
});

test("the tags start in the order of the page, also after the banner allows them", () => {
  // A script that a script adds runs when it arrives, unless `async` is set to false.
  const order: [string, boolean][] = [];
  const source = PAGE_SCRIPT.replace("held.replaceWith(script);", "order.push([script.getAttribute('src'), script.async]);");
  assert.notEqual(source, PAGE_SCRIPT);
  const window = new Window();
  window.document.body.innerHTML = '<script type="text/plain" data-privacy-signal src="a.js"></script><script type="text/plain" data-privacy-signal src="b.js"></script><script data-consent="analytics"></script>';
  Object.defineProperty(window.document, "currentScript", { value: window.document.querySelector("[data-consent]") });
  const create = window.document.createElement.bind(window.document);
  // happy-dom reads `async` from the attribute. A browser starts it as true for these.
  window.document.createElement = ((name: string) => Object.defineProperty(create(name), "async", { writable: true, value: true })) as never;
  new Function("document", "navigator", "order", source)(window.document, {}, order);
  assert.deepEqual(order, [["a.js", false], ["b.js", false]]);
});

test("a letter that gets longer in lower case doesn't move the script", () => {
  const held = holdTrackers(document(block(BEACON), "<p>İstanbul, İzmir</p>"));
  assert.ok(held.endsWith(`<p>İstanbul, İzmir</p><script src="${PRIVACY_SIGNAL_SCRIPT_PATH}"></script></body></html>`));
});
