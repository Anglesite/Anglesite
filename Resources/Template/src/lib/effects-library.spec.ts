import { describe, it, expect } from "vitest";
import { readFileSync } from "node:fs";
import { posix } from "node:path";
import { brotliCompressSync } from "node:zlib";
import ts from "typescript";
import { experimental_AstroContainer as AstroContainer } from "astro/container";
import { loadEffectsCatalog, placeableEntries } from "../../scripts/effects-catalog";

const catalog = loadEffectsCatalog();
const entries = placeableEntries(catalog);
const NO_SCRIPT_CATEGORIES = new Set(["generativeArt"]);

const SCENE_SCRIPT_LIMIT = 10 * 1024;

const componentPath = (component: string) => `src/components/effects/${component}.astro`;

/** TypeScript as the plain, non-module JavaScript that a standalone page can run. */
function toPlainScript(source: string): string {
  return ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2020 },
  }).outputText;
}

/** A component's `<script>` text, split into the source of each module it imports and the rest. */
function clientScript(component: string): { modules: string[]; body: string } {
  const path = componentPath(component);
  const modules: string[] = [];
  const body = [...readFileSync(path, "utf8").matchAll(/<script(?![^>]*is:inline)[^>]*>([\s\S]*?)<\/script>/g)]
    .map((m) => m[1])
    .join("\n")
    .replace(/^\s*import \{[^}]*\} from "([^"]+)";\n/gm, (_, from: string) => {
      const module = readFileSync(`${posix.join(posix.dirname(path), from)}.ts`, "utf8");
      // The demo page has no loader, so a module can't bring another one.
      expect(module, from).not.toMatch(/^import /m);
      modules.push(module);
      return "";
    });
  return { modules, body };
}

describe("effects library (new, placeable components)", () => {
  it("has exactly 13 placeable entries", () => {
    expect(entries.length).toBe(13);
  });

  it("every placeable entry has a matching blocks.manifest.json module", () => {
    const manifest = JSON.parse(readFileSync("blocks.manifest.json", "utf8")) as {
      modules: { path: string; name: string }[];
    };
    for (const entry of entries) {
      const expectedPath = `src/components/effects/${entry.component}.astro`;
      const module = manifest.modules.find((m) => m.path === expectedPath);
      expect(module, `${entry.component} missing from blocks.manifest.json`).toBeDefined();
      expect(module?.name).toBe(entry.title);
    }
  });

  it("blocks.manifest.json has only editor kinds that the sidecar knows", () => {
    // `propEditorKinds` in anglesite-skills' server/block-manifest-schema.mjs. One unknown kind and
    // the sidecar refuses the whole manifest, so no block can be added to any page.
    const known = ["text", "richtext", "image", "audio", "video", "captions", "boolean", "number", "select", "color", "array"];
    const manifest = JSON.parse(readFileSync("blocks.manifest.json", "utf8")) as {
      modules: { name: string; propEditors: { prop: string; editor: string }[] }[];
    };
    for (const module of manifest.modules) {
      for (const { prop, editor } of module.propEditors) expect(known, `${module.name}.${prop}`).toContain(editor);
    }
  });

  it("generative-art components never emit a <script> tag", () => {
    for (const entry of entries.filter((e) => e.category === "generativeArt")) {
      const source = readFileSync(`src/components/effects/${entry.component}.astro`, "utf8");
      expect(source, entry.component).not.toContain("<script");
    }
  });

  it("no component moves without end (WCAG 2.2.2, #2753)", () => {
    for (const { component } of entries) {
      const source = readFileSync(componentPath(component), "utf8");
      const css = [...source.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)].map((m) => m[1]).join("\n");
      expect(css, component).not.toMatch(/\binfinite\b/);
      // Motion by the clock is a frame loop or a timer. Both belong in a module of src/lib/ that stops
      // them, with a test of its own: effects/ambient-motion.ts or scenes/raised-sign.ts.
      expect(clientScript(component).body, component).not.toMatch(/requestAnimationFrame|setInterval|setTimeout|\.animate\(/);
    }
  });

  it("a generative-art effect moves by itself for less than five seconds", async () => {
    const seconds = (component: string) => {
      const source = readFileSync(componentPath(component), "utf8");
      return [...source.matchAll(/-(?:shift|drift|fade) ([\d.]+)s/g)].map((m) => Number(m[1]));
    };
    for (const component of ["BlobMorph", "MeshGradient"]) {
      expect(seconds(component).length, component).toBeGreaterThan(0);
      for (const length of seconds(component)) expect(length, component).toBeLessThan(5);
    }
    // Two waves of 1.8 s. The last dot starts 1.2 s after the first one, in a grid of any size.
    expect(seconds("DotGridPulse")).toEqual([1.8, 1.8]);
    expect(readFileSync(componentPath("DotGridPulse"), "utf8")).toContain("calc(var(--dgp-at, 0) * 1.2s) ease-in-out 2;");
    const container = await AstroContainer.create();
    // Not a plain path, because the type check of an older site, which has no such file, reads it.
    const { default: DotGridPulse } = await import(/* @vite-ignore */ `../components/effects/${"DotGridPulse"}.astro`);
    for (const props of [{ columns: 30, rows: 20 }, { columns: 1, rows: 1 }]) {
      const html = await container.renderToString(DotGridPulse, { props });
      const at = [...html.matchAll(/--dgp-at: ([\d.]+)/g)].map((m) => Number(m[1]));
      expect(at).toHaveLength(props.columns * props.rows);
      expect(Math.max(...at)).toBeLessThanOrEqual(1);
    }
  });

  it("the build's minifier leaves the scroll timelines alone", async () => {
    // It can write `animation: … view()`, which no browser accepts: the scroll would then do nothing.
    const { transform } = await import("lightningcss");
    for (const component of ["BlobMorph", "MeshGradient", "DotGridPulse"]) {
      const css = readFileSync(componentPath(component), "utf8").match(/<style>([\s\S]*?)<\/style>/)?.[1] ?? "";
      const { code } = transform({ filename: `${component}.css`, code: Buffer.from(css), minify: true });
      expect(code.toString(), component).toMatch(/animation-timeline:[^;}]+,auto/);
    }
  });

  it("no component uses is:inline with a literal script body (CSP: script-src 'self')", () => {
    for (const entry of entries) {
      const source = readFileSync(`src/components/effects/${entry.component}.astro`, "utf8");
      expect(source, entry.component).not.toMatch(/<script[^>]*\bis:inline\b/);
    }
  });

  for (const entry of entries) {
    describe(entry.component, () => {
      it("renders and, when animated, guards reduced motion", async () => {
        const container = await AstroContainer.create();
        const mod = await import(/* @vite-ignore */ `../components/effects/${entry.component}.astro`);
        const html = await container.renderToString(mod.default, { props: entry.props });
        expect(html.length).toBeGreaterThan(0);
        const source = readFileSync(`src/components/effects/${entry.component}.astro`, "utf8");
        if (!NO_SCRIPT_CATEGORIES.has(entry.category)) {
          expect(clientScript(entry.component).modules.join("\n") + source, entry.component).toContain("prefers-reduced-motion");
        } else {
          expect(source, entry.component).toContain("@media (prefers-reduced-motion: reduce)");
        }
      });

      it("demo snapshot is fresh", async () => {
        const container = await AstroContainer.create();
        const mod = await import(/* @vite-ignore */ `../components/effects/${entry.component}.astro`);
        const inner = await container.renderToString(mod.default, { props: entry.props });
        const source = readFileSync(`src/components/effects/${entry.component}.astro`, "utf8");
        // `:global(…)` is Astro's own syntax, which the build unwraps. A browser would drop the rule.
        const css = [...source.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)]
          .map((m) => m[1])
          .join("\n")
          .replace(/:global\(((?:[^()]|\([^()]*\))*)\)/g, "$1");
        // Astro's own <script> blocks are authored in TypeScript (generics, `as` casts,
        // parameter types) — Astro's real build pipeline strips that via esbuild before it
        // ever reaches a browser. Pulling the raw source text verbatim (as the container CSS
        // extraction above does for <style>) would embed TS-only syntax — e.g.
        // `querySelectorAll<HTMLElement>(...)` — directly into a plain, non-module <script>
        // tag, which is a SyntaxError at runtime. Transpile it the same way Astro does so the
        // standalone demo file's script actually runs.
        // A script that imports a module from src/lib/ gets the module's text in front of its own,
        // in a block so that its names stay out of the page.
        const { modules, body } = clientScript(entry.component);
        const ownScript = toPlainScript(body);
        const scriptBlocks = modules.length === 0
          ? ownScript
          : `{\n${modules.map((module) => toPlainScript(module.replace(/^export /gm, ""))).join("\n")}\n${ownScript}}\n`;
        // AstroContainer#renderToString hoists a component's client <script> into a
        // `<script type="module" src="…?astro&type=script…">` reference pointing at the
        // absolute filesystem path of the .astro file on *this* machine (dev-server
        // module resolution). That reference is neither portable across checkouts nor
        // runnable in a static demo file, and it duplicates the actual script body we
        // already spliced in above from the raw source — strip it.
        // Astro 7.3.5+ also annotates dev-rendered markup with `data-astro-source-file`
        // (that same absolute path) and `data-astro-source-loc` — strip those too.
        const innerWithoutHoistedScriptRef = inner
          .replace(/<script type="module" src="[^"]*\?astro&type=script[^"]*"><\/script>/g, "")
          .replace(/\sdata-astro-source-(?:file|loc)="[^"]*"/g, "");
        const page = [
          "<!doctype html>",
          `<html lang="en"><head><meta charset="utf-8"><title>${entry.title}</title>`,
          "<style>body{margin:0;position:relative;min-height:100vh;display:grid;place-items:center;",
          "font-family:-apple-system,system-ui,sans-serif;background:Canvas;color:CanvasText;color-scheme:light dark}</style>",
          `<style>${css}</style>`,
          "</head><body>",
          innerWithoutHoistedScriptRef,
          scriptBlocks ? `<script>${scriptBlocks}</script>` : "",
          "</body></html>",
          "",
        ].join("\n").replace(/\r\n/g, "\n");
        expect(page).not.toContain(":global(");
        await expect(page).toMatchFileSnapshot(`../../integrations/effects-demos/${entry.component}.html`);
      });
    });
  }

  it("every placeable component is documented", () => {
    const docs = readFileSync("integrations/docs/effects.md", "utf8");
    for (const entry of entries) {
      expect(docs, entry.component).toContain(`## ${entry.component}`);
    }
  });

  describe("3D scenes", () => {
    const scenes = entries.filter((entry) => entry.category === "scenes3D");

    it("has at least one scene", () => {
      expect(scenes.length).toBeGreaterThan(0);
    });

    for (const scene of scenes) {
      it(`${scene.component} ships at most 10 KB of script`, () => {
        // The build also shortens names and removes spaces, so the visitor's download is smaller.
        const { modules, body } = clientScript(scene.component);
        const script = [...modules, body]
          .map((source) => ts.transpileModule(source, {
            compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022, removeComments: true },
          }).outputText)
          .join("\n");
        expect(brotliCompressSync(script).length).toBeLessThanOrEqual(SCENE_SCRIPT_LIMIT);
      });

      it(`${scene.component} has no animation that never ends`, () => {
        expect(readFileSync(componentPath(scene.component), "utf8")).not.toMatch(/\binfinite\b/);
      });
    }
  });

  describe("RaisedSign", () => {
    async function render(props: Record<string, unknown>): Promise<string> {
      const container = await AstroContainer.create();
      const mod = await import(/* @vite-ignore */ `../components/effects/${"RaisedSign"}.astro`);
      return container.renderToString(mod.default, { props });
    }

    it("has the words as a real heading, and no canvas, before any script runs", async () => {
      const html = await render({ text: "Tandem & Co", level: 1 });
      expect(html).toMatch(/<h1 class="raised-sign-words"[^>]*>Tandem &amp; Co<\/h1>/);
      expect(html).not.toContain("<canvas");
      expect(html).not.toContain("is-raised");
    });

    it("falls back to its defaults for a value it doesn't know", async () => {
      const html = await render({ text: "Tandem", level: 9, wall: "red;}", letters: "constructor", depth: "deep" });
      expect(html).toContain("<h2");
      expect(html).toContain('data-depth="medium"');
      expect(html).toContain("--sign-wall: var(--color-primary); --sign-letters: var(--color-background)");
    });

    it("sizes the letters by the longest word", async () => {
      expect(await render({ text: "Tandem Cycle Works" })).toContain("raised-sign--short");
      expect(await render({ text: "Kowalski Bakery" })).toContain("raised-sign--medium");
      expect(await render({ text: "Weihnachtsmarkt" })).toContain("raised-sign--long");
    });

    it("only offers editors and choices that the component knows", () => {
      const manifest = JSON.parse(readFileSync("blocks.manifest.json", "utf8")) as {
        modules: { export: string; propEditors: { prop: string; options?: string[] }[] }[];
      };
      const props = readFileSync(componentPath("RaisedSign"), "utf8").match(/interface Props \{([\s\S]*?)\n\}/)?.[1] ?? "";
      const editors = manifest.modules.find((m) => m.export === "RaisedSign")?.propEditors ?? [];
      expect(editors.map((editor) => editor.prop)).toEqual(["text", "wall", "letters", "depth"]);
      const source = readFileSync(componentPath("RaisedSign"), "utf8");
      const union = (type: string) => source.match(new RegExp(`type ${type} = ([^;]+);`))?.[1].match(/\w+/g);
      for (const { prop, options } of editors) {
        expect(props).toMatch(new RegExp(`\\b${prop}\\?:`));
        if (prop !== "text") expect(options, prop).toEqual(union(prop === "depth" ? "Depth" : "ThemeColor"));
      }
    });
  });
});
