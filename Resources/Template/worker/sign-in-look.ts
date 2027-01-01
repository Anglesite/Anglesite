/**
 * The look of the pages where a person signs in or approves an app: the site's own theme, with the
 * Anglesite icon.
 *
 * This Worker and the `@dwk/*` packages write those pages as plain HTML, apart from the Astro build.
 * {@link withSiteLook} gives them the stylesheets of the site's home page. So it follows each theme,
 * Design Settings and the CSS of an imported site, with nothing to keep in step.
 *
 * Some of these pages take the owner's password. So nothing here adds a script, and the page's own
 * content security policy keeps its rules. It gains only what the look needs: the styles with this
 * response's nonce, and fonts and pictures from this site. A page whose site has no stylesheet to
 * give is the same page in the browser's own colors.
 */

import { ANGLESITE_ICON } from "./anglesite-icon.ts";
import { escapeHTML } from "./render-utils.ts";

/** Binding this module needs. */
export interface SignInLookEnv {
  readonly ASSETS?: { fetch(request: Request): Promise<Response> };
}

/** What a page of the site says about its look. */
interface SiteLook {
  /** `<link>` and `<style>` elements in the order of the page, which the cascade needs. */
  readonly styles: string;
  readonly colorScheme: string;
  /** The attributes that a stylesheet can select the page by, such as `class="dark"`. */
  readonly html: ReadonlyMap<string, string>;
  readonly body: ReadonlyMap<string, string>;
}

const NO_LOOK: SiteLook = { styles: "", colorScheme: "light dark", html: new Map(), body: new Map() };

/**
 * The parts of a sign-in page. A theme's rule for a button is stronger. Text boxes and a button
 * without such a rule take the color of the text around them, which is readable on any site.
 */
const LAYOUT = `
/* Some sites hide a page until their script runs, and no script of theirs runs here. */
.sign-in-page { visibility: visible !important; opacity: 1 !important; overflow: auto !important; }
.sign-in-page main {
  flex: 0 1 auto;
  box-sizing: border-box;
  width: 100%;
  max-width: 34rem;
  margin: auto;
  padding: 2rem 1.5rem;
}
.sign-in-page main > * { margin-block: 0 1rem; }
.sign-in-page .anglesite-icon { display: block; width: 64px; height: 64px; }
.sign-in-page h1 { font-size: clamp(1.5rem, 7vw, 2rem); }
.sign-in-page :is(h1, p, strong, a) { overflow-wrap: anywhere; }
.sign-in-page label { display: block; margin-block-end: 1rem; font-weight: 600; }
.sign-in-page label:has([type="checkbox"]) { font-weight: inherit; }
.sign-in-page input:not([type="checkbox"], [type="hidden"]) {
  display: block;
  box-sizing: border-box;
  width: 100%;
  min-height: 2.75rem;
  margin-block-start: 0.25rem;
  padding: 0.5rem 0.75rem;
  border: 1px solid currentColor;
  border-radius: var(--radius-sm, 0.25rem);
  background: transparent;
  color: inherit;
  font: inherit;
  font-weight: 400;
}
.sign-in-page ::placeholder { color: inherit; opacity: 0.75; }
.sign-in-page :is(button, a.button) {
  display: inline-block;
  min-height: 2.75rem;
  padding: 0.6rem 1.5rem;
  border: 2px solid currentColor;
  border-radius: var(--radius-sm, 0.25rem);
  background: transparent;
  color: inherit;
  font: inherit;
  font-weight: 600;
  text-decoration: none;
  cursor: pointer;
}
/* Filled only where the site also gives the color for the words on it. */
@container style(--color-on-primary) {
  .sign-in-page :is(button, a.button) {
    border-color: var(--color-primary);
    background: var(--color-primary);
    color: var(--color-on-primary);
  }
}
`;

/**
 * `response` in the look of the site, if it is a page. An error that answers a form is plain text;
 * a browser gets it as a page too. Everything else, such as JSON or a redirect, comes back as it is.
 */
export async function withSiteLook(request: Request, env: SignInLookEnv, response: Response): Promise<Response> {
  if (request.method === "HEAD") return response;
  const type = response.headers.get("content-type") ?? "";
  const isPage = type.includes("text/html");
  const isFormError = request.method === "POST"
    && response.status >= 400
    && type.includes("text/plain")
    && (request.headers.get("accept") ?? "").includes("text/html");
  if (!isPage && !isFormError) return response;

  const text = await response.text();
  const page = isPage ? text : errorPage(text);
  const nonce = crypto.randomUUID();
  const look = await siteLook(env, new URL(request.url).origin, nonce);
  const headers = new Headers(response.headers);
  headers.delete("content-length");
  headers.set("content-type", "text/html; charset=utf-8");
  headers.set("cache-control", "no-store");
  headers.set("x-content-type-options", "nosniff");
  headers.set("content-security-policy", policyWithLook(headers.get("content-security-policy"), nonce));
  return dressed(page, { status: response.status, headers }, look, nonce);
}

function errorPage(message: string): string {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Sign-in problem</title></head><body><main>
<h1>${escapeHTML(message)}</h1>
<p>Go back in your browser to try again.</p>
</main></body></html>`;
}

/** `policy` with the site's look allowed. A page that came without a policy gets a strict one. */
function policyWithLook(policy: string | null, nonce: string): string {
  const own = (policy ?? "default-src 'none'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'")
    .split(";")
    .map((directive) => directive.trim())
    .filter((directive) => directive !== "" && !/^(?:style|font|img)-src\b/i.test(directive));
  return [...own, `style-src 'nonce-${nonce}'`, "font-src 'self'", "img-src 'self' data:"].join("; ");
}

/** The look of the first of these pages that has one. An EmDash site has no static home page. */
async function siteLook(env: SignInLookEnv, origin: string, nonce: string): Promise<SiteLook> {
  for (const path of ["/", "/404"]) {
    try {
      const page = await env.ASSETS?.fetch(new Request(`${origin}${path}`));
      const look = page && (await readLook(page, origin, nonce));
      if (look?.styles) return look;
    } catch (error) {
      console.warn(JSON.stringify({ event: "sign_in_look.unavailable", path, error: String(error) }));
    }
  }
  return NO_LOOK;
}

async function readLook(page: Response, origin: string, nonce: string): Promise<SiteLook> {
  let styles = "";
  let colorScheme = "normal";
  let html: SiteLook["html"] = new Map();
  let body: SiteLook["body"] = new Map();
  await new HTMLRewriter()
    .on("html", { element: (el) => void (html = selectableAttributes(el)) })
    .on("body", { element: (el) => void (body = selectableAttributes(el)) })
    .on('meta[name="color-scheme"]', {
      element: (el) => void (colorScheme = el.getAttribute("content") ?? colorScheme),
    })
    .on("link[rel][href]", {
      element(el) {
        const rels = (el.getAttribute("rel") ?? "").toLowerCase().split(/\s+/);
        const href = el.getAttribute("href") ?? "";
        if (!rels.includes("stylesheet") || rels.includes("alternate") || !URL.canParse(href, origin)) return;
        const url = new URL(href, origin);
        if (url.origin !== origin) return;
        styles += `<link rel="stylesheet" href="${escapeHTML(url.pathname + url.search)}"${mediaOf(el)} nonce="${nonce}">`;
      },
    })
    // A small stylesheet is in the page itself. Its text can't end the element early: it is what
    // the parser found before the end tag.
    .on("style", {
      element(el) {
        styles += `<style${mediaOf(el)} nonce="${nonce}">`;
        el.onEndTag(() => void (styles += "</style>"));
      },
      text: (chunk) => void (styles += chunk.text),
    })
    .transform(page)
    .arrayBuffer();
  return { styles, colorScheme, html, body };
}

function mediaOf(el: Element): string {
  const media = el.getAttribute("media");
  return media ? ` media="${escapeHTML(media)}"` : "";
}

function selectableAttributes(el: Element): Map<string, string> {
  return new Map([...el.attributes].filter(([name]) => name === "class" || name.startsWith("data-")) as [string, string][]);
}

function setAttributes(el: Element, attributes: ReadonlyMap<string, string>): void {
  for (const [name, value] of attributes) el.setAttribute(name, value);
}

/** `page` with the look. Its words and its forms stay as they are. */
function dressed(page: string, init: ResponseInit, look: SiteLook, nonce: string): Response {
  const icon = `<img class="anglesite-icon" src="${ANGLESITE_ICON}" width="64" height="64" alt="Anglesite">`;
  // A package's page has its parts straight in the body.
  const hasMain = /<main[\s>]/i.test(page);
  return new HTMLRewriter()
    .on("html", { element: (el) => setAttributes(el, look.html) })
    .on('meta[name="color-scheme"]', { element: (el) => void el.remove() })
    .on("head", {
      element(el) {
        el.append(
          `<meta name="color-scheme" content="${escapeHTML(look.colorScheme)}">`
            + `<link rel="icon" type="image/webp" href="${ANGLESITE_ICON}">`
            + look.styles
            + `<style nonce="${nonce}">${LAYOUT}</style>`,
          { html: true },
        );
      },
    })
    .on("body", {
      element(el) {
        setAttributes(el, look.body);
        el.setAttribute("class", `${look.body.get("class") ?? ""} sign-in-page`.trim());
        if (hasMain) return;
        el.prepend(`<main>${icon}`, { html: true });
        el.append("</main>", { html: true });
      },
    })
    .on("main", { element: (el) => void el.prepend(icon, { html: true }) })
    // The themes have their button rules on this class.
    .on("button", { element: (el) => void el.setAttribute("class", "button") })
    .transform(new Response(page, init));
}
