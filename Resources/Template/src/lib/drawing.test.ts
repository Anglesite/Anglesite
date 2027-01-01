import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { drawingForPage, readDrawing } from "./drawing";

const XMLNS = 'xmlns="http://www.w3.org/2000/svg"';
const FIT = 'style="max-inline-size:100%;block-size:auto"';

test("a drawing of the app's editor goes into the page with the theme's colors", () => {
  const source = `<?xml version="1.0"?>
<!-- Stand -->
<svg ${XMLNS} viewBox="0 0 80 45">
  <desc>A stand</desc>
  <style>@media (prefers-color-scheme:dark){.f-primary{fill:#60a5fa}.s-text{stroke:#e2e8f0}}</style>
  <rect class="mine f-primary s-text" x="1" fill="#2563eb" stroke="#1e293b"/>
  <text x='2' fill="#000000">Tea &amp; "cake" &#x2615;</text>
</svg>
`;
  const result = drawingForPage(source);
  assert.ok("svg" in result);
  assert.equal(result.usesTheme, true);
  assert.equal(result.words, 'Tea & "cake" ☕');
  assert.equal(
    result.svg.replace(/\n\s*/g, ""),
    `<svg viewBox="0 0 80 45" ${FIT}><rect x="1" fill="var(--color-primary, #2563eb)" stroke="var(--color-text, #1e293b)"/><text x="2" fill="#000000">Tea &amp; &quot;cake&quot; ☕</text></svg>`,
  );
});

test("a drawing without theme colors says so, and a size in pixels becomes a view box", () => {
  assert.deepEqual(drawingForPage(`<svg width="90px" height="60"><path d="M0 0"/></svg>`), {
    svg: `<svg width="90px" height="60" viewBox="0 0 90 60" ${FIT}><path d="M0 0"/></svg>`,
    usesTheme: false,
    words: "",
  });
});

test("what isn't a shape or text keeps the file out of the page", () => {
  const refused = [
    "<script>alert(1)</script>", "<SCRIPT/>", "<g onclick='a()'/>", "<g onclick = 'a()'/>", "<a href='javascript:a()'><path/></a>",
    "<foreignObject><p>x</p></foreignObject>", "<image href='https://example.com/a.png'/>", "<use href='#a'/>", "<svg/>",
    "<style>path{fill:red}</style>", "<style media='print'></style>", "<style>@media (prefers-color-scheme:dark){.f-primary{fill:#60a5fa}}body{display:none}</style>",
    "<path id='a'/>", "<path style='position:fixed'/>", "<path fill='url(#a)'/>", "<path fill='URL (//example.com)'/>", "<path fill='u\\72l(//example.com)'/>",
    "<animate attributeName='href' to='javascript:a()'/>", "<h:script xmlns:h='http://www.w3.org/1999/xhtml'/>", "<title><script>a()</script></title>",
    "<set attributename='href' to='//example.com/a'/>", "<path style='font-family:\"/*\";fill:url(//example.com)'/>", "<style>a{content:\"/*\"}b{fill:url(//example.com)}</style>",
    "<path fill='/*\u{600}&#42;/url(//example.com)'/>", "<path fill='url(\u{301}//example.com)'/>", "&\u{301}",
    "<div>x</div>", "<path tabindex='0'/>",
    // Mistakes, which one reader could take in a different way than another.
    "<path", "<path d=M0/>", "<path d='a'd='b'/>", "<path d='a' d='b'/>", "</g>", "<g>", "&nbsp;", "a & b", "<path d='<script>'/>", "<![CDATA[x", "<!-- a", "<>", "< path/>",
  ];
  for (const content of refused) assert.ok("error" in drawingForPage(`<svg>${content}</svg>`), content);
  for (const source of ["", "text", "<svg>", "<svg/>x", "<svg/><svg/>", "<p><svg/></p>", "<!DOCTYPE svg [<!ENTITY a 'b'>]><svg/>"]) {
    assert.ok("error" in drawingForPage(source), source);
  }
});

test("no comment comes along, and text can't become markup", () => {
  const result = drawingForPage("<svg><!--><script>a()</script>--><text><![CDATA[</text><script>]]>&lt;b></text></svg>");
  assert.ok("svg" in result);
  const hidden = drawingForPage("<svg><!-->\u{301}\u{600}<img src=x onerror=a() \u{600}>--></svg>");
  assert.ok("svg" in hidden);
  assert.equal(hidden.svg, `<svg ${FIT}></svg>`);
  assert.equal(result.svg, `<svg ${FIT}><text>&lt;/text&gt;&lt;script&gt;&lt;b&gt;</text></svg>`);
});

test("only the theme's own roles become theme colors", () => {
  const result = drawingForPage(`<svg><path class="f-constructor f-x);a:url(//e) s-accent" stroke="red"/></svg>`);
  assert.ok("svg" in result);
  assert.match(result.svg, /<path stroke="var\(--color-accent\)"\/>/);
});

test("only an SVG file in the site's folder is read", () => {
  const root = mkdtempSync(join(tmpdir(), "drawing-"));
  try {
    mkdirSync(join(root, "public/images"), { recursive: true });
    writeFileSync(join(root, "public/images/my stand.svg"), "<svg><path/></svg>");
    writeFileSync(join(root, "public/large.svg"), `<svg>${" ".repeat(200_001)}</svg>`);
    writeFileSync(join(root, "secret.svg"), "<svg><path/></svg>");
    const read = (src: string) => readDrawing(src, join(root, "public"));
    assert.ok("svg" in read("/images/my%20stand.svg?v=2"));
    for (const src of ["", "/images/none.svg", "/../secret.svg", "/%2e%2e/secret.svg", "/%zz.svg", "//example.com/a.svg", "https://example.com/a.svg", "images/my stand.svg", "/large.svg", "/images/a.png"]) {
      assert.ok("error" in read(src), src);
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
