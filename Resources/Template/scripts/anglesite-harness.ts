import { fileURLToPath } from "node:url";
import type { AstroIntegration } from "astro";
import { siteHostsFromDomain } from "./broken-links.ts";
import { calmEffects } from "./calm-effects.ts";
import { readConfig } from "./config.ts";
import { editorWriteReloadGuard } from "./editor-write-reload.ts";
import { prepareSearchOfFormulas } from "./formula-search.ts";
import { PRIVACY_SIGNAL_SCRIPT_PATH } from "./privacy-signal.ts";
import { prepareSearchOfRuby } from "./ruby-search.ts";
import { applySavedLinks } from "./saved-links.ts";
import { writeWebpCopies } from "./webp-copies.ts";

/**
 * Copies each element's `data-astro-source-file`/`-loc` into a page-global map
 * (`window.__anglesiteSourceAnnotations`) on `DOMContentLoaded`, for the block
 * editor to find blocks by (#2239). Astro's dev toolbar removes both
 * attributes from the DOM in its own `DOMContentLoaded` handler (its Audit app),
 * and Astro only emits them while the toolbar is enabled, so turning the
 * toolbar off isn't an option. This runs inline in `<head>`, so its listener is
 * registered before the toolbar's module script adds its own, and listeners
 * run in registration order. Plain ES2015 and self-contained: it's inserted
 * verbatim, unprocessed by Vite.
 */
export const SOURCE_ANNOTATION_CAPTURE = `(() => {
  const map = window.__anglesiteSourceAnnotations || (window.__anglesiteSourceAnnotations = new WeakMap());
  document.addEventListener("DOMContentLoaded", () => {
    for (const el of document.querySelectorAll("[data-astro-source-file][data-astro-source-loc]")) {
      map.set(el, { file: el.getAttribute("data-astro-source-file"), loc: el.getAttribute("data-astro-source-loc") });
    }
  }, { once: true });
})();`;

/**
 * Anglesite's own Astro hooks.
 *
 * In `astro dev` only, so deployed sites carry no trace of them: the Component
 * Editor's component harness (/_anglesite/component/[...name]), the block
 * editor's reload guard (`editor-write-reload.ts`) and its source-annotation
 * capture (above).
 *
 * In dev and in a build: the motion of three `@astroanimate/core` components can
 * stop (`calm-effects.ts`, #2753), and analytics wait for Global Privacy Control
 * (`privacy-signal.ts`).
 *
 * After a build: saved copies for links that died (`saved-links.ts`, #2807), then
 * WebP copies of the site's pictures (`webp-copies.ts`, #1997), and the readings of `<ruby>` and the
 * formulas for the site's search (`ruby-search.ts`, `formula-search.ts`).
 * This integration comes before `co2Badge()` in astro.config.ts, so the badge
 * weighs the pages with their copies.
 *
 * Registered here, not in astro.config.ts, because this file is app-owned and
 * reaches existing sites on their next open.
 */
export default function anglesiteHarness(): AstroIntegration {
  let cacheDir: URL | undefined;
  let siteRoot: URL | undefined;
  return {
    name: "anglesite-harness",
    hooks: {
      "astro:config:setup": ({ addMiddleware, command, injectRoute, injectScript, updateConfig }) => {
        updateConfig({ vite: { plugins: [calmEffects()] } });
        addMiddleware({ entrypoint: new URL("./privacy-signal/middleware.ts", import.meta.url), order: "post" });
        injectRoute({
          pattern: PRIVACY_SIGNAL_SCRIPT_PATH,
          entrypoint: new URL("./privacy-signal/route.ts", import.meta.url),
          prerender: true,
        });
        if (command !== "dev") return;
        updateConfig({ vite: { plugins: [editorWriteReloadGuard()] } });
        injectScript("head-inline", SOURCE_ANNOTATION_CAPTURE);
        injectRoute({
          pattern: "/_anglesite/component/[...name]",
          entrypoint: fileURLToPath(new URL("./harness/component.astro", import.meta.url)),
          prerender: false,
        });
      },
      "astro:config:done": ({ config }) => {
        cacheDir = config.cacheDir;
        siteRoot = config.root;
      },
      "astro:build:done": async ({ dir, logger }) => {
        if (siteRoot) {
          applySavedLinks({
            distDir: fileURLToPath(dir),
            siteRoot: fileURLToPath(siteRoot),
            siteHosts: siteHostsFromDomain(readConfig("DOMAIN")),
            log: logger,
          });
        }
        prepareSearchOfRuby(fileURLToPath(dir), logger);
        prepareSearchOfFormulas(fileURLToPath(dir), logger);
        if (readConfig("WEBP_COPIES")?.toLowerCase() === "off" || !cacheDir) return;
        await writeWebpCopies({
          distDir: fileURLToPath(dir),
          cacheDir: fileURLToPath(new URL("anglesite-webp/", cacheDir)),
          siteHosts: siteHostsFromDomain(readConfig("DOMAIN")),
          log: logger,
        });
      },
    },
  };
}
