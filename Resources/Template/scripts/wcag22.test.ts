// Run: npx tsx --test scripts/wcag22.test.ts
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Cascade, parsePage, Stylesheet, walk } from "./css-cascade.ts";
import { HAND_CHECKS, isTooClose, Wcag22Scan } from "./wcag22.ts";

const template = join(dirname(fileURLToPath(import.meta.url)), "..");
const RESET = "* { box-sizing: border-box; margin: 0; padding: 0 } html { line-height: 1.6 } ";

/** The rules that `body` breaks. */
function rules(body: string, css = ""): string[] {
  const scan = new Wcag22Scan();
  scan.add("index.html", `<!doctype html><html lang="en"><head><title>t</title></head><body>${body}</body></html>`, RESET + css);
  return scan.findings().map(({ rule }) => rule);
}

const links = (count: number, text = "Link") => Array.from({ length: count }, (_, i) => `<li><a href="/${i}">${text} ${i}</a></li>`).join("");

// ---------------------------------------------------------------------------
// 2.5.8
// ---------------------------------------------------------------------------

test("isTooClose: a small target needs a free circle of 24 pixels", () => {
  const size = (target: number, box = target) => ({ target, box });
  assert.equal(isTooClose(size(20), size(20), 3), true);
  assert.equal(isTooClose(size(20), size(20), 4), false);
  assert.equal(isTooClose(size(19, 25.6), size(19, 25.6), 0), false, "a tall line around each link is enough");
  assert.equal(isTooClose(size(20), size(40), 1), true);
  assert.equal(isTooClose(size(20), size(40), 2), false);
  assert.equal(isTooClose(size(24), size(24), 0), false);
  assert.equal(isTooClose(size(Infinity), size(20), 0), false, "a size that isn't known is no fault");
});

test("target-size: links above each other in small text", () => {
  assert.deepEqual(rules(`<ul>${links(3)}</ul>`), []);
  assert.deepEqual(rules(`<ul class="s">${links(3)}</ul>`, ".s { font-size: 0.8rem }"), ["target-size"]);
  assert.deepEqual(rules(`<ul class="s">${links(3)}</ul>`, ".s { font-size: 0.8rem } li + li { margin-top: 4px }"), []);
  assert.deepEqual(rules(`<ul class="s">${links(3)}</ul>`, ".s { font-size: 0.8rem; display: grid; gap: 4px }"), []);
  assert.deepEqual(rules(`<ul class="s">${links(3)}</ul>`, ".s { font-size: 0.8rem } .s a { display: block; padding-block: 2px }"), []);
});

test("target-size: small buttons side by side", () => {
  const dots = '<div class="d"><button aria-label="One"></button><button aria-label="Two"></button><button aria-label="Three"></button></div>';
  const dot = "button { width: 12px; height: 12px; border: 0 } .d { display: flex; gap: ";
  assert.deepEqual(rules(dots, `${dot}8px }`), ["target-size"]);
  assert.deepEqual(rules(dots, `${dot}12px }`), []);
  // Page numbers are as narrow as their text.
  const pages = '<nav><a href="/1">1</a><a href="/2">2</a><a href="/3">3</a></nav>';
  assert.deepEqual(rules(pages, "nav { display: flex; gap: 4px }"), ["target-size"]);
  assert.deepEqual(rules(pages, "nav { display: flex; gap: 4px } nav a { min-width: 1.5rem; min-height: 1.5rem }"), []);
});

test("target-size: a row of small links that goes on to the next line", () => {
  const tags = (count: number) => `<ul class="tags">${links(count, "A long tag")}</ul>`;
  const css = ".tags { display: flex; flex-wrap: wrap; font-size: 0.8rem; column-gap: 12px }";
  assert.deepEqual(rules(tags(3), css), [], "it fits");
  assert.deepEqual(rules(tags(20), css), ["target-size"]);
  assert.deepEqual(rules(tags(20), `${css} .tags { row-gap: 6px }`), []);
});

test("target-size: leaves out what the rule leaves out", () => {
  assert.deepEqual(rules('<p class="s">Read <a href="/a">this</a> or <a href="/b">that</a>.</p>', ".s { font-size: 0.7rem }"), [], "a link in a sentence");
  assert.deepEqual(rules('<button class="b">x</button><p>Words</p>', ".b { width: 10px; height: 10px }"), [], "nothing else is close");
  assert.deepEqual(rules('<div><input type="checkbox"><input type="checkbox"></div>'), [], "the browser's own control");
  assert.deepEqual(rules(`<ul class="s">${links(3)}</ul>`, ".s { font-size: 0.8rem; display: none }"), [], "not shown");
});

// ---------------------------------------------------------------------------
// 2.4.11
// ---------------------------------------------------------------------------

test("focus-not-obscured: a bar that stays, with no room kept for it", () => {
  const page = '<header class="h"><a href="/">Home</a></header><main><a href="/a">A</a></main>';
  assert.deepEqual(rules(page, ".h { position: sticky; top: 0 }"), ["focus-not-obscured"]);
  assert.deepEqual(rules(page, ".h { position: fixed; inset: 0 0 auto }"), ["focus-not-obscured"]);
  assert.deepEqual(rules(page, ".h { position: sticky; top: 0 } html { scroll-padding-top: 5rem }"), []);
  assert.deepEqual(rules(page, ".h { position: sticky; top: 0 } html { scroll-padding-bottom: 5rem }"), ["focus-not-obscured"]);
  assert.deepEqual(rules(page, ".h { position: sticky; top: 0 } html { scroll-padding: 5rem 0 }"), []);
  assert.deepEqual(rules(page, ".h { position: relative; top: 0 }"), []);
});

test("focus-not-obscured: not for a side column, a dialog or a decoration", () => {
  const css = ".m { position: sticky; top: 0 } body { display: grid; ";
  const page = '<nav><div class="m"><a href="/">Home</a></div></nav><main>Text</main>';
  assert.deepEqual(rules(page, `${css} grid-template: 1fr / 12rem 1fr }`), []);
  assert.deepEqual(rules(page, `${css} }`), ["focus-not-obscured"]);
  assert.deepEqual(rules('<dialog class="b"><a href="/">x</a></dialog>', ".b { position: fixed; top: 0 }"), []);
  assert.deepEqual(rules('<div class="b"></div>', ".b { position: fixed; top: 0 }"), []);
});

test("focus-not-obscured: a banner that a script shows later", () => {
  const page = '<div class="b" hidden><button>Accept</button></div>';
  assert.deepEqual(rules(page, ".b { position: fixed; bottom: 0 }"), ["focus-not-obscured"]);
  assert.deepEqual(rules(page, ".b { position: fixed; bottom: 0 } html:has(.b:not([hidden])) { scroll-padding-bottom: 9rem }"), []);
});

// ---------------------------------------------------------------------------
// 2.5.7, 3.3.7, 3.3.8 and 3.2.6
// ---------------------------------------------------------------------------

test("dragging-movements: something that can be dragged", () => {
  assert.deepEqual(rules('<li draggable="true">One</li>'), ["dragging-movements"]);
  assert.deepEqual(rules('<img draggable="false" src="a.png" alt="A">'), []);
});

test("redundant-entry: a form that asks twice", () => {
  const input = (attributes: string) => `<label>x <input ${attributes}></label>`;
  assert.deepEqual(rules(`<form>${input('type="email" name="email"')}${input('type="email" name="confirm_email"')}</form>`), ["redundant-entry"]);
  assert.deepEqual(rules(`<form>${input('autocomplete="tel"')}${input('autocomplete="tel"')}</form>`), ["redundant-entry"]);
  assert.deepEqual(rules(`<form>${input('autocomplete="billing tel"')}${input('autocomplete="shipping tel"')}</form>`), []);
  assert.deepEqual(rules(`<form>${input('type="password" autocomplete="new-password"')}${input('type="password" autocomplete="new-password"')}</form>`), []);
});

test("accessible-authentication: a password field that blocks a password manager", () => {
  assert.deepEqual(rules('<input type="password" autocomplete="current-password">'), []);
  assert.deepEqual(rules('<input type="password" autocomplete="off">'), ["accessible-authentication"]);
  assert.deepEqual(rules('<input type="password" autocomplete="current-password" onpaste="return false">'), ["accessible-authentication"]);
});

test("consistent-help: a contact link that changes its place", () => {
  const scan = (...bodies: string[]) => {
    const each = new Wcag22Scan();
    bodies.forEach((body, i) => each.add(`${i}.html`, `<html><body>${body}</body></html>`, ""));
    return each.findings().map(({ rule, page }) => `${rule} ${page}`);
  };
  const tel = '<a href="tel:+1">Call</a>';
  assert.deepEqual(scan(`<main></main><footer>${tel}</footer>`, `<main></main><footer>${tel}</footer>`), []);
  assert.deepEqual(scan(`<main></main><footer>${tel}</footer>`, `<header>${tel}</header><main></main>`), ["consistent-help 1.html"]);
  assert.deepEqual(scan(`<main></main><footer>${tel}</footer>`, `<main>${tel}</main>`), [], "a link in the text");
  const share = '<a href="mailto:?subject=x">Share</a>';
  assert.deepEqual(scan(`<header>${share}</header><main></main>`, `<main></main>${share}`), []);
});

test("a part of every page is one finding", () => {
  const scan = new Wcag22Scan();
  for (const path of ["a.html", "b.html", "c.html"]) scan.add(path, '<html><body><div draggable="true">x</div></body></html>', "");
  assert.equal(scan.findings().length, 1);
  assert.match(scan.findings()[0].message, /Also on 2 other pages/);
});

test("each new rule of WCAG 2.2 at A and AA is in the list for a person", () => {
  assert.deepEqual(HAND_CHECKS.map(({ criterion }) => criterion), ["2.4.11", "2.5.7", "2.5.8", "3.2.6", "3.3.7", "3.3.8"]);
});

// ---------------------------------------------------------------------------
// The template's own parts. What each part is made of comes from its source, without a build.
// ---------------------------------------------------------------------------

/** The styles of an `.astro` file, with Astro's `:global()` taken off. */
const stylesIn = (path: string) => [...readFileSync(path, "utf8").matchAll(/<style\b[^>]*>([\s\S]*?)<\/style>/g)]
  .map(([, css]) => css.replace(/:global\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)/g, "$1")).join("\n");

const page = (body: string) => `<!doctype html><html lang="en"><head><title>t</title></head><body>${body}</body></html>`;
const found = (html: string, css: string) => {
  const scan = new Wcag22Scan();
  scan.add("index.html", page(html), css);
  return scan.findings().map(({ rule, message }) => `${rule}: ${message}`);
};

test("no theme keeps a bar over the page without room for it", () => {
  const global = readFileSync(join(template, "src/styles/global.css"), "utf8");
  const header = stylesIn(join(template, "src/components/SiteHeader.astro")) + stylesIn(join(template, "src/components/SiteMenu.astro"));
  const body = '<a class="skip-link" href="#main">Skip</a><header class="site-header"><div class="site-header-inner"><a class="site-header-name" href="/">Site</a>'
    + `<nav class="site-menu"><ul class="nav-menu">${Array.from({ length: 3 }, (_, i) => `<li><a class="nav-item" href="/${i}">Page ${i}</a></li>`).join("")}</ul></nav></div></header><main id="main"><p>Words</p></main>`;
  const looks = readdirSync(join(template, "looks")).filter((name) => name.endsWith(".css"));
  assert.ok(looks.length > 20);
  for (const look of looks) {
    assert.deepEqual(found(body, `${readFileSync(join(template, "looks", look), "utf8")}\n${global}\n${header}`), [], look);
  }
});

test("no theme pack keeps a bar over the page without room for it", () => {
  for (const pack of readdirSync(join(template, "packs"))) {
    const source = join(template, "packs", pack, "src");
    const bar = ["SiteHeader.astro", "SiteDock.astro"].map((name) => join(source, "components", name)).filter(existsSync);
    assert.equal(bar.length, 1, pack);
    const markup = readFileSync(bar[0], "utf8").replace(/^---[\s\S]*?\n---/, "").replace(/<style[\s\S]*/, "").replace(/<SiteMenu[^>]*>|<slot \/>/g, "").replace(/=\{[^}]*\}/g, '="x"').replace(/\{[^}]*\}/g, "");
    assert.deepEqual(found(`${markup}<main>Words</main>`, `${readFileSync(join(source, "styles/global.css"), "utf8")}\n${stylesIn(bar[0])}`), [], pack);
  }
});

test("the consent banner and the install prompt go away, and keep room while they show", () => {
  const global = readFileSync(join(template, "src/styles/global.css"), "utf8");
  for (const [file, names] of [["ConsentBanner.astro", ["consent-banner", "consent-modal"]], ["InstallPrompt.astro", ["install-prompt"]]] as const) {
    const css = `${global}\n${stylesIn(join(template, "integrations/components", file))}`;
    const html = names.map((name) => `<${name === "consent-modal" ? "dialog" : "div"} class="${name}" hidden><button>OK</button></${name === "consent-modal" ? "dialog" : "div"}>`).join("");
    assert.deepEqual(found(html, css), [], file);
    const root = parsePage(page(html))!;
    const cascade = new Cascade(new Stylesheet(css), { width: 390, height: 844, touch: true });
    for (const name of names) {
      const node = [...walk(root)].find(({ classes }) => classes.has(name))!;
      assert.equal(cascade.value(node, "display"), "none", `${name} has \`hidden\`, but its own style still shows it`);
    }
  }
});

test("each stylesheet keeps a control at 24 pixels or more", () => {
  const sheets = ["src", ...readdirSync(join(template, "packs")).map((pack) => `packs/${pack}/src`)].map((source) => join(template, source, "styles/global.css"));
  const root = parsePage(page('<button>Go</button><input type="email"><select></select>'))!;
  for (const sheet of sheets) {
    const cascade = new Cascade(new Stylesheet(readFileSync(sheet, "utf8")), { width: 390, height: 844, touch: true });
    for (const node of [...walk(root)].filter(({ tag }) => /^(?:button|input|select)$/.test(tag))) {
      assert.equal(cascade.length(node, "min-height"), 24, `${node.tag} in ${sheet}`);
    }
  }
});

test("each password field of the Worker's own pages lets a password manager fill it in", () => {
  const worker = join(template, "worker");
  const fields = readdirSync(worker).filter((name) => name.endsWith(".ts") && !name.endsWith(".test.ts"))
    .flatMap((name) => readFileSync(join(worker, name), "utf8").match(/<input[^>]*type="password"[^>]*>/g) ?? []);
  assert.ok(fields.length >= 4);
  for (const field of fields) assert.match(field, /autocomplete="current-password"/);
});
