import test from "node:test";
import assert from "node:assert/strict";
import { renderDiagram, unsafeDiagramMarkup } from "./mermaid-svg.ts";
import * as gate from "../../scripts/pre-deploy-check.ts";
import { validateMarkupHtml } from "../../scripts/markup-validate.ts";

// The template's own policy (scripts/csp.ts): what the rendered SVG has to live under inline.
const CSP = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'";

const SUPPORTED: Record<string, string> = {
  flowchart: "graph TD\n  A[Order placed] --> B{In stock?}\n  B -->|Yes| C[Ship]\n  B -->|No| D[Backorder]",
  state: "stateDiagram-v2\n  [*] --> Draft\n  Draft --> Published\n  Published --> [*]",
  sequence: "sequenceDiagram\n  Customer->>Shop: Order\n  Shop-->>Customer: Receipt",
  class: "classDiagram\n  class Order {\n    +id: string\n    +total()\n  }",
  er: "erDiagram\n  CUSTOMER ||--o{ ORDER : places",
  xychart: "xychart-beta\n  x-axis [Jan, Feb, Mar]\n  bar [3, 5, 2]",
};

function svgOf(code: string, id = "mermaid-diagram-1"): string {
  const result = renderDiagram(code, id);
  assert.ok("svg" in result, "error" in result ? result.error : "");
  return result.svg;
}

test("renderDiagram: every supported type renders, under its id, with nothing the CSP would block", () => {
  for (const [name, code] of Object.entries(SUPPORTED)) {
    const svg = svgOf(code);
    assert.match(svg, /^<svg id="mermaid-diagram-1"/, name);
    const issues = [
      ...gate.checkInlineScripts(svg, name, gate.inlineScriptPolicy(CSP), gate.cspScriptHash),
      ...gate.checkInlineHandlers(svg, name, gate.inlineAttributePolicy(CSP), gate.cspScriptHash),
    ];
    assert.deepEqual(issues, [], name);
    assert.doesNotMatch(svg, /<foreignObject|<script/i, name);
  }
});

test("renderDiagram: no third-party font is fetched, and the theme's fonts are used", () => {
  for (const [name, code] of Object.entries(SUPPORTED)) {
    const svg = svgOf(code);
    assert.doesNotMatch(svg, /@import|googleapis|https?:\/\/(?!www\.w3\.org\/)/i, name);
    assert.match(svg, /font-family: var\(--font-body/, name);
  }
});

test("renderDiagram: every style rule is nested under the diagram's own id", () => {
  const svg = svgOf(SUPPORTED.class, "mermaid-diagram-7");
  for (const style of svg.match(/<style>[\s\S]*?<\/style>/g) ?? []) {
    const css = style.slice("<style>".length, -"</style>".length).trim();
    assert.ok(css.startsWith("#mermaid-diagram-7 {") && css.endsWith("}"), css.slice(0, 80));
    // The library's bare `svg { … }` root rule became the scope's own `& { … }`.
    assert.doesNotMatch(css, /(^|\n)\s*svg\s*\{/);
  }
});

test("renderDiagram: colours come from the theme", () => {
  assert.match(svgOf(SUPPORTED.flowchart), /--bg:var\(--color-background\);--fg:var\(--color-text\)/);
});

test("renderDiagram: labels that look like markup are escaped text, not markup", () => {
  const svg = svgOf('graph TD\n  A["<script>alert(1)</script>"] --> B["<img src=x onerror=alert(2)>"]');
  assert.doesNotMatch(svg, /<script|<img/i);
  assert.match(svg, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);
});

test("renderDiagram: unsupported types, mistakes and empty input come back as errors", () => {
  for (const code of ['pie title Pets\n  "Dogs" : 386', "gantt\n  title Plan", "", "   "]) {
    const result = renderDiagram(code, "mermaid-diagram-1");
    assert.ok("error" in result, JSON.stringify(code));
  }
});

test("unsafeDiagramMarkup: refuses markup that could run or fetch", () => {
  const cases: Record<string, string> = {
    script: '<svg><script>alert(1)</script></svg>',
    handler: '<svg><rect onclick="alert(1)"/></svg>',
    foreignObject: '<svg><foreignObject><p>x</p></foreignObject></svg>',
    "external href": '<svg><image href="https://x.example/a.png"/></svg>',
    "external xlink:href": '<svg><use xlink:href="https://x.example/s.svg#a"/></svg>',
    "@import": "<svg><style>@import url(/x.css);</style></svg>",
    "url()": "<svg><style>rect { fill: url(https://x.example/p.svg#g); }</style></svg>",
    "style attr url()": '<svg><rect style="fill: url(https://x.example/p#g)"/></svg>',
  };
  for (const [name, svg] of Object.entries(cases)) assert.ok(unsafeDiagramMarkup(svg), name);
});

test("unsafeDiagramMarkup: lets through same-document references and label text that only reads like markup", () => {
  assert.equal(unsafeDiagramMarkup('<svg><use href="#arrow"/><rect style="fill: url(#grad)"/></svg>'), undefined);
  // Real output for a label that spells out an href, a handler and a url(): text, not markup.
  const svg = svgOf('graph TD\n  A["href=https://x.example onload=1 url(https://y.example)"] --> B');
  assert.equal(unsafeDiagramMarkup(svg), undefined);
});

test("renderDiagram: two diagrams of each kind on one page share no id, and each points at its own markers", () => {
  for (const [name, code] of Object.entries(SUPPORTED)) {
    const svgs = ["mermaid-diagram-1", "mermaid-diagram-2"].map((id) => svgOf(code, id));
    const all = svgs.flatMap((svg) => [...svg.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]));
    assert.equal(new Set(all).size, all.length, `${name}: repeated ids ${all.filter((x, i) => all.indexOf(x) !== i)}`);
    svgs.forEach((svg, i) => {
      const own = new Set([...svg.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]));
      const refs = [...svg.matchAll(/url\(["']?#([^"')]+)|href="#([^"]+)"/g)].map((m) => m[1] ?? m[2]);
      for (const ref of refs) assert.ok(own.has(ref), `${name} #${i + 1}: #${ref} not defined in its own svg`);
      for (const defined of own) assert.ok(defined.startsWith(`mermaid-diagram-${i + 1}`), `${name}: ${defined}`);
    });
    const page = `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>t</title></head><body><main>${svgs.join("")}</main></body></html>`;
    assert.deepEqual(validateMarkupHtml(page, name), [], name);
  }
});
