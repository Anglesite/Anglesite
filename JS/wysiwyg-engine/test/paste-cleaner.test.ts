// @vitest-environment jsdom
import { beforeEach, describe, expect, it } from "vitest";
import { cleanHtml, cleanText } from "../src/paste-cleaner.js";

const html = (source: string): string => cleanHtml(source).blocks.map((block) => block.outerHTML).join("");
const lost = (source: string): string[] => [...cleanHtml(source).lost];

describe("cleanHtml (#2831)", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
  });

  it("keeps paragraphs, headings, lists, quotes, code and lines, and none of their look", () => {
    expect(html(
      `<meta charset="utf-8"><style>p{color:red}</style><h2 class="x" style="color:red" id="y">Title</h2>\n<p style="margin:0">One <b>bold</b>, <i>italic</i> and <code>code</code>.</p>` +
      `<ul class="z"><li>a</li><li>b<ol><li>c</li></ol></li></ul><blockquote><p>q</p><p>r</p></blockquote><hr><pre><code>x  = 1\n  y</code></pre>`,
    )).toBe(
      `<h2>Title</h2><p>One <strong>bold</strong>, <em>italic</em> and <code>code</code>.</p>` +
      `<ul><li>a</li><li>b<ol><li>c</li></ol></li></ul><blockquote><p>q</p><p>r</p></blockquote><hr><pre><code>x  = 1\n  y</code></pre>`,
    );
  });

  it("keeps the inline elements, in the order that the page has them in", () => {
    expect(html(`<p>H<sub class="x">2</sub>O <kbd><strong>Esc</strong></kbd> <strike>old</strike> <tt>tt</tt> <abbr title="x">HTML</abbr></p>`)).toBe(
      `<p>H<sub>2</sub>O <strong><kbd>Esc</kbd></strong> <s>old</s> <code>tt</code> <abbr>HTML</abbr></p>`);
  });

  it("keeps a text with its readings, and none of their look", () => {
    expect(html(
      `<p>A <b><ruby class="x">漢<rp>(</rp><rt style="color:red">かん</rt><rp>)</rp><i>字</i><rt> じ </rt></ruby><ruby>人<rt>ひと</rt></ruby></b> b <ruby>x</ruby></p><ruby><rb>東</rb><rb>京</rb><rt>とうきょう</rt><rtc>Tokyo</rtc></ruby>`,
    )).toBe(
      `<p>A <strong><ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp><em>字</em><rt>じ</rt></ruby><ruby>人<rt>ひと</rt></ruby></strong> b x</p><p><ruby>東京<rt>とうきょう</rt></ruby></p>`);
  });

  it("makes a paragraph of each division and each empty line", () => {
    expect(html(`<div>One</div><div><br></div><div>Two<br>three</div>four<br><br>five<section><div>six</div></section>`)).toBe(
      `<p>One</p><p>Two<br>three</p><p>four</p><p>five</p><p>six</p>`);
  });

  it("reads formats from styles, and doesn't believe the tag around a Google Docs copy", () => {
    expect(html(
      `<b style="font-weight:normal;" id="docs-internal-guid-1"><p><span style="font-weight:400">One </span><span style="font-weight:700;font-style:italic">two</span></p>` +
      `<br><h1><span style="font-weight:700">Head</span></h1><ul><li><p><span>a</span></p></li><ul><li><p>b</p></li></ul></ul></b>`,
    )).toBe(`<p>One <strong><em>two</em></strong></p><h1>Head</h1><ul><li>a<ul><li>b</li></ul></li></ul>`);
  });

  it("goes on with the format around it when a style says so", () => {
    expect(html(`<p><span style="font-style:inherit">a</span> <strong><span style="font-weight:inherit">b</span></strong> <em style="font-style:unset">c</em></p>`)).toBe(
      `<p>a <strong>b</strong> <em>c</em></p>`);
  });

  it("makes lists of Word's paragraphs", () => {
    const item = (level: string, mark: string, text: string) =>
      `<p class="MsoListParagraph" style="text-indent:-.25in;mso-list:l0 ${level} lfo1"><!--[if !supportLists]--><span style="mso-list:Ignore">${mark}<span>&nbsp;&nbsp; </span></span><!--[endif]-->${text}</p>`;
    expect(html(item("level1", "1.", "a") + item("level2", "o", "b") + item("level3", "§", "c") + item("level2", "o", "d") + item("level1", "2.", "e"))).toBe(
      `<ol><li>a<ul><li>b<ul><li>c</li></ul></li><li>d</li></ul></li><li>e</li></ol>`);
    expect(html(`<p class="MsoNormal">Hi<o:p></o:p></p>${item("level1", "·", "a")}${item("level1", "·", "b")}${item("level1", "1.", "c")}<p class="MsoNormal"><o:p>&nbsp;</o:p></p>`)).toBe(
      `<p>Hi</p><ul><li>a</li><li>b</li></ul><ol><li>c</li></ol>`);
  });

  it("gives a page only one title", () => {
    expect(html(`<h1>A</h1><h1>B</h1>`)).toBe(`<h1>A</h1><h2>B</h2>`);
    document.body.innerHTML = "<h1>Shop</h1>";
    expect(html(`<h1>A</h1>`)).toBe(`<h2>A</h2>`);
  });

  it("keeps the links that are safe", () => {
    expect(html(`<p><a href="https://a.test/x" target="_blank" onclick="x()">a</a> <a href="javascript:x()">b</a> <a href="#top">c</a> <a href="mailto:a@b.test"><b>d</b></a></p>`)).toBe(
      `<p><a href="https://a.test/x">a</a> b c <a href="mailto:a@b.test"><strong>d</strong></a></p>`);
    expect(html(`<p><a href="about.html">a</a> <a href="${location.origin}/shop/?a=1#b">b</a></p>`)).toBe(`<p>a <a href="/shop/?a=1#b">b</a></p>`);
  });

  it("joins the parts of one format, and puts single spaces where the reader sees one", () => {
    expect(html(`<p>  One\n  <b>two</b><b> three</b> <span> four</span>&nbsp; </p>`)).toBe(`<p>One <strong>two three</strong> four</p>`);
  });

  it("keeps the text of a table and says so, but not of one that is only layout", () => {
    const table = `<table><tr><th>Day</th><th>Hours</th></tr><tr><td>Mon</td><td>9 to 5</td></tr></table>`;
    expect(html(`<p>a</p>${table}`)).toBe(`<p>a</p><p>Day | Hours</p><p>Mon | 9 to 5</p>`);
    expect(lost(table)).toEqual(["tables"]);
    expect(html(`<table><tr><td>Mon<br>Tue</td><td><p>b</p><p>c</p></td></tr></table>`)).toBe(`<p>Mon Tue | b c</p>`);
    const layout = `<table><tr><td><h2>News</h2><p>One</p></td></tr></table>`;
    expect(html(layout)).toBe(`<h2>News</h2><p>One</p>`);
    expect(lost(layout)).toEqual([]);
  });

  it("says which pictures and players it leaves out, but not the picture that counts readers", () => {
    expect(lost(`<p>a<img src="x.png"></p><video></video>`)).toEqual(["pictures", "media"]);
    expect(lost(`<img width="1" height="1" src="x.gif">`)).toEqual([]);
    expect(html(`<p><img src="x.png"></p><p>a</p><script>x()</script><p hidden>b</p><p style="display:none">c</p>`)).toBe(`<p>a</p>`);
  });

  it("puts the text of an item before the lists in it", () => {
    expect(html(`<ul><li><p>a</p><p>b</p><ul><li>c</li></ul>d</li><li></li></ul><li>e</li>`)).toBe(
      `<ul><li>a<br>b<br>d<ul><li>c</li></ul></li><li>e</li></ul>`);
    expect(html(`<ul><li><div>Text</div><div><ul><li>x</li></ul></div></li></ul>`)).toBe(`<ul><li>Text<ul><li>x</li></ul></li></ul>`);
    expect(html(`<ul><!-- wp:list-item --><li>One</li><!-- /wp:list-item --></ul>`)).toBe(`<ul><li>One</li></ul>`);
  });
});

describe("code in a list item (#2831)", () => {
  it("keeps its lines and their spaces", () => {
    expect(html(`<ul><li>do<pre><code>a\n  b\n\n\tc</code></pre>then</li></ul>`)).toBe(
      "<ul><li>do<br><code>a</code><br><code>&nbsp;&nbsp;b</code><br><br><code>&nbsp;&nbsp;c</code><br>then</li></ul>");
  });
});

describe("cleanText (#2831)", () => {
  it("makes a paragraph of each line, or of the lines between empty ones", () => {
    const text = (source: string): string[] => cleanText(source).blocks.map((block) => block.outerHTML);
    expect(text("One\r\nTwo\n")).toEqual(["<p>One</p>", "<p>Two</p>"]);
    expect(text("One\ntwo\n\n \nThree <b>")).toEqual(["<p>One<br>two</p>", "<p>Three &lt;b&gt;</p>"]);
    expect(text(" \n")).toEqual([]);
  });
});
