import test from "node:test";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import anglesiteHarness, { SOURCE_ANNOTATION_CAPTURE } from "./anglesite-harness";
import { namedSlotSamples, parseProps, resolveComponentKey } from "./component-harness";

test("resolveComponentKey prefers components over layouts", () => {
  const modules = {
    "/src/components/Card.astro": async () => ({}),
    "/src/layouts/Card.astro": async () => ({}),
  };

  assert.equal(resolveComponentKey("Card", modules), "/src/components/Card.astro");
});

test("resolveComponentKey supports nested component names", () => {
  const modules = {
    "/src/components/marketing/Hero.astro": async () => ({}),
  };

  assert.equal(resolveComponentKey("marketing/Hero", modules), "/src/components/marketing/Hero.astro");
});

test("parseProps returns only JSON objects", () => {
  assert.deepEqual(parseProps('{"title":"Hello","count":2,"enabled":true}'), {
    title: "Hello",
    count: 2,
    enabled: true,
  });

  assert.deepEqual(parseProps("null"), {});
  assert.deepEqual(parseProps('"hello"'), {});
  assert.deepEqual(parseProps("[1,2,3]"), {});
  assert.deepEqual(parseProps("{malformed"), {});
  assert.deepEqual(parseProps(null), {});
});

test("namedSlotSamples extracts labeled unique named slots", () => {
  const source = `
    <header><slot name="header" /></header>
    <main><slot /></main>
    <footer><slot name='footer-links'>Fallback</slot></footer>
    <aside><slot name={"promo_panel"} /></aside>
    <slot name="header" />
  `;

  assert.deepEqual(namedSlotSamples(source), [
    { name: "header", label: "Header slot content" },
    { name: "footer-links", label: "Footer Links slot content" },
    { name: "promo_panel", label: "Promo Panel slot content" },
  ]);
});

test("namedSlotSamples ignores frontmatter literals and explicit default slots", () => {
  const source = `---
const example = '<slot name="from-frontmatter" />';
---
<slot />
<slot name="default" />
<slot name="aside" />
`;

  assert.deepEqual(namedSlotSamples(source), [{ name: "aside", label: "Aside slot content" }]);
});

test("anglesiteHarness injects the component route and the reload guard only in dev", async () => {
  // In dev and in a build: analytics wait for Global Privacy Control (`privacy-signal.ts`).
  const signalRoute = {
    pattern: "/x/privacy-signal.js",
    entrypoint: new URL("./privacy-signal/route.ts", import.meta.url),
    prerender: true,
  };
  const middleware: unknown[] = [];
  const integration = anglesiteHarness();
  const setup = integration.hooks["astro:config:setup"];
  assert.ok(setup);

  const devRoutes: unknown[] = [];
  const devConfigs: { vite?: { plugins?: { name?: string }[] } }[] = [];
  const devScripts: [string, string][] = [];
  await setup({
    command: "dev",
    addMiddleware(entry: unknown) {
      middleware.push(entry);
    },
    injectRoute(route: unknown) {
      devRoutes.push(route);
    },
    injectScript(stage: string, content: string) {
      devScripts.push([stage, content]);
    },
    updateConfig(config: (typeof devConfigs)[number]) {
      devConfigs.push(config);
    },
  } as never);

  assert.deepEqual(devRoutes, [signalRoute, {
    pattern: "/_anglesite/component/[...name]",
    entrypoint: fileURLToPath(new URL("./harness/component.astro", import.meta.url)),
    prerender: false,
  }]);
  assert.deepEqual(devConfigs.flatMap((config) => config.vite?.plugins ?? []).map((plugin) => plugin.name), [
    "anglesite-calm-effects",
    "anglesite-editor-write-reload",
  ]);
  // #2239: the source-annotation capture, inline in <head> so it runs before the dev toolbar.
  assert.deepEqual(devScripts, [["head-inline", SOURCE_ANNOTATION_CAPTURE]]);

  const buildRoutes: unknown[] = [];
  const buildConfigs: typeof devConfigs = [];
  const buildScripts: unknown[] = [];
  await setup({
    command: "build",
    addMiddleware(entry: unknown) {
      middleware.push(entry);
    },
    injectRoute(route: unknown) {
      buildRoutes.push(route);
    },
    injectScript(stage: string, content: string) {
      buildScripts.push([stage, content]);
    },
    updateConfig(config: (typeof devConfigs)[number]) {
      buildConfigs.push(config);
    },
  } as never);

  assert.deepEqual(buildRoutes, [signalRoute]);
  const entry = { entrypoint: new URL("./privacy-signal/middleware.ts", import.meta.url), order: "post" };
  assert.deepEqual(middleware, [entry, entry]);
  // #2753: visitors see the pages of a build, so the motion can stop there too.
  assert.deepEqual(buildConfigs.flatMap((config) => config.vite?.plugins ?? []).map((plugin) => plugin.name), [
    "anglesite-calm-effects",
  ]);
  assert.deepEqual(buildScripts, []);
});
