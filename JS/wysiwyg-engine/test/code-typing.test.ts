// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { BlockTyping, textBlock } from "../src/block-typing.js";
import { CodeTyping } from "../src/code-typing.js";
import { WysiwygEngine } from "../src/engine.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { renameBlockIds } from "../src/host/block-stamping.js";
import { MarkdownTyping } from "../src/markdown-typing.js";
import { RichTextEditor, blockRuns, plainText } from "../src/rich-text.js";
import type { BlockModel, BlockNode } from "../src/types.js";
import { PasteHandler } from "../src/paste.js";
import { NumberingHost } from "./numbering-host.js";

let cleanUp: (() => void)[] = [];
afterEach(() => {
  for (const clean of cleanUp.splice(0)) clean();
});

/** The page `html`, with the caret at the end of its last text. */
function setUp(html: string) {
  document.body.innerHTML = html;
  const blocks = Array.from(document.body.children).map((el, i): BlockNode => {
    el.setAttribute(BLOCK_ID_ATTR, `n${i + 1}`);
    return { id: `n${i + 1}`, kind: "text", componentName: el.localName, props: {}, slots: {}, sourceSpan: [0, 0], richText: blockRuns(el) };
  });
  const model: BlockModel = {
    path: "src/pages/index.astro", version: "v0", rootIds: blocks.map((b) => b.id), blocks: Object.fromEntries(blocks.map((b) => [b.id, b])),
  };
  const host = new NumberingHost(model);
  const engine = new WysiwygEngine(model, host);
  engine.onEvent((event) => {
    if (event.type === "applied" && event.renamed) renameBlockIds(document, event.renamed);
  });
  const richText = new RichTextEditor(engine);
  const typing = new BlockTyping(engine, richText);
  const code = new CodeTyping(richText, typing);
  typing.listen();
  const markdown = new MarkdownTyping(richText, typing);
  cleanUp.push(() => code.dispose(), () => typing.dispose(), () => markdown.dispose(), () => richText.dispose());
  richText.enter(`n${blocks.length}`);
  let at: Node = richText.activeElement!;
  while (at.lastChild && at.lastChild.nodeName !== "BR") at = at.lastChild;
  document.getSelection()!.collapse(at, at.nodeType === 3 ? at.textContent!.length : 0);
  return { host, richText, typing };
}

function key(richText: RichTextEditor, name: string, init: KeyboardEventInit = {}): boolean {
  return !richText.activeElement!.dispatchEvent(new KeyboardEvent("keydown", { key: name, bubbles: true, cancelable: true, ...init }));
}

/** Types like a browser, which puts the first character of an empty line where its `<br>` is. */
function type(richText: RichTextEditor, words: string): void {
  for (const data of words) {
    const init = { bubbles: true, cancelable: true, inputType: "insertText", data };
    richText.activeElement!.dispatchEvent(new InputEvent("beforeinput", init));
    let { startContainer: node, startOffset: at } = document.getSelection()!.getRangeAt(0);
    if (node.nodeType !== 3) {
      const text = document.createTextNode("");
      const next = node.childNodes[at];
      node.insertBefore(text, next ?? null);
      if (next?.nodeName === "BR" && node.textContent === "") next.remove();
      [node, at] = [text, 0];
    }
    (node as Text).insertData(at, data);
    document.getSelection()!.collapse(node, at + data.length);
    richText.activeElement!.dispatchEvent(new InputEvent("input", init));
  }
}

const page = (): string => document.body.innerHTML.replace(/ (data-|content|tab|aria)[a-z-]*="[^"]*"/g, "").replaceAll("<br>", "");
const saved = (host: NumberingHost): string[] =>
  host.model.rootIds.map((id) => {
    const { componentName, richText = [] } = host.model.blocks[id]!;
    return `${componentName}:${richText.map((run) => `${run.kind === "code" ? "`" : ""}${run.text}`).join("")}`;
  });
/** The caret before the first character of the last block. */
const caretAtStart = (richText: RichTextEditor): void => document.getSelection()!.collapse(richText.activeElement!, 0);
const settled = () => new Promise((resolve) => setTimeout(resolve, 0));

describe("code blocks (#2831)", () => {
  it("three backticks in an empty paragraph make one, and typing goes on in it", async () => {
    const { host, richText } = setUp("<p>One</p><p></p>");
    type(richText, "```");
    await settled();
    expect(page()).toBe("<p>One</p><pre><code></code></pre>");
    type(richText, "ab");
    richText.flush();
    await settled();
    expect(page()).toBe("<p>One</p><pre><code>ab</code></pre>");
    expect(saved(host)).toEqual(["p:One", "pre:`ab"]);
  });

  it("not in a paragraph with words", () => {
    const { richText } = setUp("<p>One </p>");
    type(richText, "```");
    expect(page()).toBe("<p>One ```</p>");
  });

  it("from the menu, the words become the code, with no formats and a line for each break", async () => {
    const { host, typing } = setUp("<p>a <strong>b</strong><br>c</p>");
    typing.put(textBlock("pre"));
    await settled();
    expect(page()).toBe("<pre><code>a b\nc</code></pre>");
    expect(saved(host)).toEqual(["pre:`a b\nc"]);
  });

  it("Return adds a line with the same indent, Tab two spaces, and the spaces are saved", async () => {
    const { host, richText } = setUp("<pre><code>  if (a) {</code></pre>");
    expect(key(richText, "Enter")).toBe(true);
    expect(key(richText, "Tab")).toBe(true);
    type(richText, "b");
    expect(key(richText, "Enter", { shiftKey: true })).toBe(true);
    richText.flush();
    await settled();
    expect(document.querySelector("code")!.textContent).toBe("  if (a) {\n    b\n    ");
    expect(saved(host)).toEqual(["pre:`  if (a) {\n    b"]);
    expect(key(richText, "Tab", { shiftKey: true })).toBe(false);
  });

  it("Return on an empty last line goes on in a paragraph after the code", async () => {
    const { host, richText } = setUp("<pre><code>a</code></pre>");
    key(richText, "Enter");
    key(richText, "Enter", { repeat: true });
    expect(page()).toBe("<pre><code>a\n\n</code></pre>");
    key(richText, "Enter");
    type(richText, "x");
    richText.flush();
    await settled();
    expect(page()).toBe("<pre><code>a</code></pre><p>x</p>");
    expect(saved(host)).toEqual(["pre:`a", "p:x"]);
  });

  it("Return in the middle only adds a line", () => {
    const { richText } = setUp("<pre><code>a\n\nb</code></pre>");
    document.getSelection()!.collapse(document.querySelector("code")!.firstChild!, 2);
    key(richText, "Enter");
    expect(page()).toBe("<pre><code>a\n\n\nb</code></pre>");
  });

  it("Backspace in an empty block makes it a paragraph", async () => {
    const { host, richText } = setUp("<p>One</p><pre><code>a</code></pre>");
    expect(key(richText, "Backspace")).toBe(false);
    document.querySelector("code")!.replaceChildren(document.createElement("br"));
    expect(key(richText, "Backspace")).toBe(true);
    await settled();
    expect(page()).toBe("<p>One</p><p></p>");
    expect(richText.activeElement).toBe(document.body.lastElementChild);
    expect(saved(host)).toEqual(["p:One", "p:"]);
  });

  it("text that a browser puts beside <code> goes in it", async () => {
    const { host, richText } = setUp("<pre><code>a</code></pre>");
    const pre = richText.activeElement!;
    pre.dispatchEvent(new InputEvent("beforeinput", { bubbles: true, inputType: "insertText", data: "b" }));
    pre.replaceChildren("b"); // all of it selected, and a key typed
    document.getSelection()!.collapse(pre.firstChild!, 1);
    pre.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: "b" }));
    expect(page()).toBe("<pre><code>b</code></pre>");
    type(richText, "c");
    richText.flush();
    await settled();
    expect(saved(host)).toEqual(["pre:`bc"]);
  });

  it("a block with formats of its own keeps them", () => {
    setUp(`<pre><code>a <strong>b</strong>\n</code></pre>`);
    const runs = blockRuns(document.querySelector("pre")!);
    expect(plainText(runs)).toBe("a b");
    expect(runs[0]!.children).toHaveLength(2);
  });

  it("a block with text beside its <code> changes only at the caret", async () => {
    const html = "<pre><code>npm i</code> then run</pre>";
    const { host, richText } = setUp(html);
    key(richText, "Tab");
    expect(page()).toBe("<pre><code>npm i</code> then run  </pre>");
    type(richText, "it");
    expect(page()).toBe("<pre><code>npm i</code> then run  it</pre>");
    key(richText, "Enter");
    type(richText, "x");
    richText.exit();
    await settled();
    expect(saved(host)).toEqual(["pre:`npm i then run  it\nx"]);
  });

  it("a block with no <code> of its own stays that way", () => {
    const { richText } = setUp("<pre>a</pre>");
    type(richText, "b");
    expect(page()).toBe("<pre>ab</pre>");
  });

  it("Backspace after code goes to its end, and an empty paragraph goes away", async () => {
    const { richText } = setUp("<pre><code>a\n  b<br></code></pre><p>One</p>");
    caretAtStart(richText);
    expect(key(richText, "Backspace")).toBe(true);
    type(richText, "!");
    expect(page()).toBe("<pre><code>a\n  b!</code></pre><p>One</p>");
    const other = setUp("<pre><code>a</code></pre><p><br></p>");
    expect(key(other.richText, "Backspace")).toBe(true);
    type(other.richText, "!");
    expect(page()).toBe("<pre><code>a!</code></pre>");
    other.richText.exit();
    await settled();
    expect(saved(other.host)).toEqual(["pre:`a!"]);
  });

  it("a new line at the very start is in the code too", async () => {
    const { host, richText } = setUp("<pre><code>a</code></pre>");
    caretAtStart(richText);
    key(richText, "Enter");
    richText.exit();
    await settled();
    expect(saved(host)).toEqual(["pre:`\na"]);
  });

  it("Tab with lines selected moves each of them in", async () => {
    const { host, richText } = setUp("<pre><code>a\n\nb\nc</code></pre>");
    const text = document.querySelector("code")!.firstChild!;
    document.getSelection()!.setBaseAndExtent(text, 0, text, 5); // up to the start of the last line
    key(richText, "Tab");
    expect(page()).toBe("<pre><code>  a\n\n  b\nc</code></pre>");
    expect(document.getSelection()!.toString()).toBe("  a\n\n  b\n");
    richText.exit();
    await settled();
    expect(saved(host)).toEqual(["pre:`  a\n\n  b\nc"]);
  });

  it("Return, Tab and a paste over all of it keep the <code>", () => {
    const { richText } = setUp("<pre><code>a\nb</code></pre>");
    const pre = richText.activeElement!;
    document.getSelection()!.setBaseAndExtent(pre, 0, pre, 1);
    richText.insert([document.createTextNode("x\n")]);
    expect(pre.innerHTML).toBe("<code>x\n<br></code>"); // the <br> shows the line at the end
    type(richText, "y");
    expect(page()).toBe("<pre><code>x\ny</code></pre>");
  });

  it("a block with nothing in it gets its <code> from a paste too", () => {
    const { richText } = setUp("<pre></pre>");
    richText.insert([document.createTextNode("npm i")]);
    type(richText, "x");
    expect(page()).toBe("<pre><code>npm ix</code></pre>");
  });

  it("a paragraph's non-breaking spaces are ordinary ones in code", async () => {
    const { host, richText, typing } = setUp("<p>git&nbsp; log</p>");
    typing.put(textBlock("pre"));
    richText.exit();
    await settled();
    expect(document.querySelector("code")!.textContent).toBe("git  log");
    expect(saved(host)).toEqual(["pre:`git  log"]);
  });

  it("the code format does nothing in it", () => {
    const { richText } = setUp("<pre><code>a b</code></pre>");
    const text = document.querySelector("code")!.firstChild!;
    document.getSelection()!.setBaseAndExtent(text, 0, text, 1);
    richText.applyFormat("code");
    expect(page()).toBe("<pre><code>a b</code></pre>");
  });

  it("a paste goes in as it was copied", () => {
    const { richText, typing } = setUp("<pre><code>a</code></pre>");
    const paste = new PasteHandler(richText, typing, () => {});
    cleanUp.push(() => paste.dispose());
    const put = (text: string, html = ""): void => {
      const clipboardData = { files: [], getData: (type: string) => (type === "text/html" ? html : text) };
      richText.activeElement!.dispatchEvent(Object.assign(new Event("paste", { bubbles: true, cancelable: true }), { clipboardData }));
    };
    put("    ");
    put("\t");
    put("\r\n");
    put("x\n", "<p><b>x</b></p>");
    expect(document.querySelector("pre")!.innerHTML).toBe("<code>a    \t\nx\n<br></code>");
  });
});
