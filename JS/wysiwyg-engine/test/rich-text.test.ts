// @vitest-environment jsdom
import { describe, it, expect, vi } from "vitest";
import { FORMAT_KINDS,
  blockRuns,
  charactersOf,
  runsFromElement,
  sameRuns,
  plainText,
  DebouncedCommitter,
  findAncestorTag,
  wrapRange,
  unwrapElement,
  RichTextEditor,
  normalizeHref,
} from "../src/rich-text.js";
import { WysiwygEngine } from "../src/engine.js";
import { FixtureHost } from "../src/testing/fixture-host.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import type { BlockModel } from "../src/types.js";

function setBody(html: string): Element {
  document.body.innerHTML = `<div id="root">${html}</div>`;
  const root = document.getElementById("root");
  if (!root) throw new Error("missing #root");
  return root;
}

describe("runsFromElement", () => {
  it.each([
    ["Open daily.<br>Closed Mondays.", ["Open daily.", "Closed Mondays."]],
    ["Open daily.<div>Closed Mondays.</div>", ["Open daily.", "Closed Mondays."]],
    ["<p>One</p><p>Two</p><p>Three</p>", ["One", "Two", "Three"]],
    ["<div>One</div><div><br></div><div>Two</div>", ["One", "", "Two"]],
    ["<ul><li>One</li><li>Two</li></ul>", ["One", "Two"]],
    ["<div>One<br></div><div>Two</div>", ["One", "Two"]],
    ["One<br><br>Two", ["One", "", "Two"]],
    ["One<br>", ["One"]],
    ["<br>One", ["", "One"]],
    ["<br>", []],
    ["<div><div>One</div></div>", ["One"]],
    ["<div>One</div><div>\u00a0</div><div>Two</div>", ["One", "\u00a0", "Two"]],
    ["One<br>\u00a0", ["One", "\u00a0"]],
  ])("reads the lines of %s (#2831)", (html, lines) => {
    const root = setBody(html);
    const before = root.innerHTML;
    const read = runsFromElement(root);
    expect(read.every((run) => run.kind === "text" || run.kind === "break")).toBe(true);
    expect(read.map((run) => run.text).join("")).toBe(lines.join("\n"));
    expect(read.filter((run) => run.kind === "break")).toHaveLength(Math.max(0, lines.length - 1));
    expect(root.innerHTML).toBe(before);
  });

  it("reads the words of a selection with a newline for each line that the reader sees (#2831)", () => {
    const text = (html: string) => plainText(runsFromElement(setBody(html)));
    expect(text("\n  We are open daily and\n  closed on <em>Mondays</em>.\n")).toBe(" We are open daily and closed on Mondays. ");
    expect(text("<strong>1 Main St<br>\n  Clara</strong>")).toBe("1 Main St\nClara");
    expect(text("One <b> two</b>")).toBe("One two");
  });

  it("keeps formatting around and on each side of a line break (#2831)", () => {
    expect(runsFromElement(setBody("<strong>1 Main St<br>Clara</strong><br><span><em>CA</em></span>"))).toEqual([
      {
        kind: "strong",
        text: "1 Main St\nClara",
        children: [
          { kind: "text", text: "1 Main St" },
          { kind: "break", text: "\n" },
          { kind: "text", text: "Clara" },
        ],
      },
      { kind: "break", text: "\n" },
      { kind: "em", text: "CA" },
    ]);
  });

  it("reads plain text as a single text run", () => {
    expect(runsFromElement(setBody("Hello world"))).toEqual([{ kind: "text", text: "Hello world" }]);
  });

  it("recognizes strong, em, link, and code", () => {
    const root = setBody('Hi <strong>bold</strong> and <em>emph</em> and <a href="/x">link</a> and <code>x</code>.');
    expect(runsFromElement(root)).toEqual([
      { kind: "text", text: "Hi " },
      { kind: "strong", text: "bold" },
      { kind: "text", text: " and " },
      { kind: "em", text: "emph" },
      { kind: "text", text: " and " },
      { kind: "link", text: "link", href: "/x" },
      { kind: "text", text: " and " },
      { kind: "code", text: "x" },
      { kind: "text", text: "." },
    ]);
  });

  it("recognizes every inline element of the Format menu (#2831)", () => {
    const root = setBody(FORMAT_KINDS.map((kind) => `<${kind}>${kind}</${kind}>`).join(""));
    expect(runsFromElement(root)).toEqual(FORMAT_KINDS.map((kind) => ({ kind, text: kind })));
  });

  it("reads <b>, <i>, <bdi> and each direction of <bdo> as what they are", () => {
    const root = setBody(`<b>a</b><i>b</i><bdi>c</bdi><bdo dir="rtl">d</bdo><bdo dir="LTR">e</bdo><bdo>f</bdo>`);
    expect(runsFromElement(root).map((run) => run.kind)).toEqual(["b", "i", "bdi", "bdo-rtl", "bdo-ltr", "text"]);
  });

  it("reads each part of a <ruby>, and says where another one starts with the same reading", () => {
    const root = setBody(`<ruby>取<rt>と</rt>り<rt></rt></ruby><em><ruby>日<rt>に</rt></ruby></em><ruby>二<rt>に</rt></ruby> <ruby>二<rt>に</rt></ruby><ruby>x</ruby>`);
    const runs = runsFromElement(root);
    expect(runs).toEqual([
      { kind: "ruby", text: "取", value: "と" },
      { kind: "ruby", text: "り", value: "", start: "pair" },
      { kind: "em", text: "日", children: [{ kind: "ruby", text: "日", value: "に" }] },
      { kind: "ruby", text: "二", value: "に", start: "ruby" },
      { kind: "text", text: " " },
      { kind: "ruby", text: "二", value: "に" },
      { kind: "text", text: "x" },
    ]);
    const joined = structuredClone(runs);
    delete joined[1]!.start;
    expect(sameRuns(runs, structuredClone(runs))).toBe(true);
    expect(sameRuns(runs, joined)).toBe(false);
  });

  it("splits a text in characters for a reading over each", () => {
    expect(charactersOf("か\u3099 葛\u{E0100}城")).toEqual(["か\u3099 ", "葛\u{E0100}", "城"]);
    expect(charactersOf(" 東京")).toEqual([" 東", "京"]);
  });

  it("reads a date, a ruby text with its reading apart, and a word break", () => {
    const root = setBody(
      `<time datetime="2027-01-01">New <em>Year</em></time> <time>noon</time> <ruby>漢<rp>(</rp><rt>kan</rt><rp>)</rp></ruby> a<wbr>b`);
    expect(runsFromElement(root)).toEqual([
      { kind: "time", text: "New Year", value: "2027-01-01", children: [{ kind: "text", text: "New " }, { kind: "em", text: "Year" }] },
      { kind: "text", text: " " },
      { kind: "time", text: "noon", value: "" },
      { kind: "text", text: " " },
      { kind: "ruby", text: "漢", value: "kan", brackets: ["(", ")"] },
      { kind: "text", text: " a" },
      { kind: "wbr", text: "\u200b" },
      { kind: "text", text: "b" },
    ]);
    expect(plainText(runsFromElement(root))).toBe("New Year noon 漢 ab");
  });

  it("preserves nested recognized formats via children, instead of flattening them away", () => {
    // The ordinary composition gesture: toggling italic on a sub-selection already inside a bold
    // run nests <em> inside <strong>. Before this test's fix, runFromNode() read el.textContent on
    // the outer <strong> and discarded the inner <em> entirely.
    const root = setBody("<strong>Ed<em>i</em>t</strong>");
    expect(runsFromElement(root)).toEqual([
      {
        kind: "strong",
        text: "Edit",
        children: [
          { kind: "text", text: "Ed" },
          { kind: "em", text: "i" },
          { kind: "text", text: "t" },
        ],
      },
    ]);
  });

  it("does not add a children field to a plain (non-composed) recognized run", () => {
    // children is populated only when genuine composition is present — a plain <strong> stays
    // exactly as flat as it was before nesting support existed.
    const root = setBody("<strong>bold</strong>");
    expect(runsFromElement(root)).toEqual([{ kind: "strong", text: "bold" }]);
  });

  it("preserves nesting inside a link run alongside its href", () => {
    const root = setBody('<a href="/x">see <strong>this</strong></a>');
    expect(runsFromElement(root)).toEqual([
      {
        kind: "link",
        text: "see this",
        href: "/x",
        children: [
          { kind: "text", text: "see " },
          { kind: "strong", text: "this" },
        ],
      },
    ]);
  });

  it("flattens unrecognized markup to its text content — the honest-runs backstop", () => {
    const root = setBody('<div>block</div><span style="color:red">styled</span>');
    expect(runsFromElement(root)).toEqual([
      { kind: "text", text: "block" },
      { kind: "break", text: "\n" },
      { kind: "text", text: "styled" },
    ]);
  });

  it("merges adjacent text runs produced by flattening", () => {
    const root = setBody("start <span>middle</span> end");
    expect(runsFromElement(root)).toEqual([{ kind: "text", text: "start middle end" }]);
  });

  it("returns an empty array for an empty element", () => {
    expect(runsFromElement(setBody(""))).toEqual([]);
  });
});

describe("DebouncedCommitter", () => {
  it("commits once, after the delay, following a burst of notifyChange calls", () => {
    vi.useFakeTimers();
    let commits = 0;
    const committer = new DebouncedCommitter(() => {
      commits += 1;
    }, 400);

    committer.notifyChange();
    vi.advanceTimersByTime(200);
    committer.notifyChange(); // resets the timer
    vi.advanceTimersByTime(200);
    expect(commits).toBe(0); // still within the debounce window from the second call

    vi.advanceTimersByTime(200);
    expect(commits).toBe(1);

    vi.useRealTimers();
  });

  it("flush() commits immediately if a commit is pending, and is a no-op otherwise", () => {
    vi.useFakeTimers();
    let commits = 0;
    const committer = new DebouncedCommitter(() => {
      commits += 1;
    }, 400);

    committer.flush();
    expect(commits).toBe(0); // nothing pending

    committer.notifyChange();
    committer.flush();
    expect(commits).toBe(1);

    vi.advanceTimersByTime(400);
    expect(commits).toBe(1); // flush() already cancelled the pending timer

    vi.useRealTimers();
  });

  it("cancel() discards a pending commit without running it", () => {
    vi.useFakeTimers();
    let commits = 0;
    const committer = new DebouncedCommitter(() => {
      commits += 1;
    }, 400);

    committer.notifyChange();
    committer.cancel();
    vi.advanceTimersByTime(400);
    expect(commits).toBe(0);

    vi.useRealTimers();
  });
});

describe("findAncestorTag / wrapRange / unwrapElement", () => {
  it("finds the nearest ancestor with the given tag, stopping at root", () => {
    document.body.innerHTML = '<div id="root"><strong id="s"><span id="inner">x</span></strong></div>';
    const root = document.getElementById("root");
    const inner = document.getElementById("inner");
    if (!root || !inner) throw new Error("fixture missing");
    expect(findAncestorTag(inner, "strong", root)?.id).toBe("s");
    expect(findAncestorTag(inner, "em", root)).toBeNull();
  });

  it("wrapRange wraps the range's contents in a new element and returns it", () => {
    document.body.innerHTML = '<div id="root">hello world</div>';
    const root = document.getElementById("root");
    const textNode = root?.firstChild;
    if (!root || !textNode) throw new Error("fixture missing");

    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, 5); // "hello"

    const wrapped = wrapRange(range, "strong", document);
    expect(wrapped.tagName.toLowerCase()).toBe("strong");
    expect(root.innerHTML).toBe("<strong>hello</strong> world");
  });

  it("unwrapElement replaces the element with its children in place", () => {
    document.body.innerHTML = '<div id="root">a <strong id="s">bold</strong> b</div>';
    const root = document.getElementById("root");
    const strong = document.getElementById("s");
    if (!root || !strong) throw new Error("fixture missing");

    unwrapElement(strong);
    expect(root.innerHTML).toBe("a bold b");
  });
});

function makeTextModel(): BlockModel {
  return {
    path: "src/pages/index.astro",
    version: "v1",
    rootIds: ["t1"],
    blocks: {
      t1: {
        id: "t1",
        kind: "text",
        componentName: "paragraph",
        props: {},
        slots: {},
        sourceSpan: [0, 5],
        richText: [{ kind: "text", text: "Hello" }],
      },
    },
  };
}

describe("RichTextEditor", () => {
  it("reports text-session start and end through onEditingChange, once each (#2316)", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const changes: boolean[] = [];
    const editor = new RichTextEditor(engine, { onEditingChange: (editing) => changes.push(editing) });

    editor.exit(); // no session yet: nothing to report
    editor.enter("t1");
    editor.enter("t1"); // same element: a no-op, not a second start
    editor.exit();
    editor.exit(); // already ended
    expect(changes).toEqual([true, false]);

    editor.enter("t1");
    editor.dispose();
    expect(changes).toEqual([true, false, true, false]);
  });

  it("enter() makes the block contenteditable; exit() reverts it", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    expect(el.contentEditable).toBe("true");

    editor.exit();
    expect(el.contentEditable).toBe("false");
    expect(editor.activeBlockId).toBeNull();
  });

  it("commits a debounced editText op with the typed runs after the debounce window", async () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine, { debounceMs: 400 });

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.textContent = "Hello world";
    el.dispatchEvent(new Event("input", { bubbles: true }));

    await vi.advanceTimersByTimeAsync(400);

    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]);
    vi.useRealTimers();
  });

  it("multiple edits before the debounce fires still send the entry-time baseline as previousRuns", async () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const applied: { op: unknown }[] = [];
    engine.onEvent((event) => {
      if (event.type === "applied") applied.push({ op: event.op });
    });
    const editor = new RichTextEditor(engine, { debounceMs: 400 });

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;

    el.textContent = "Hello w";
    el.dispatchEvent(new Event("input", { bubbles: true }));
    await vi.advanceTimersByTimeAsync(200);
    el.textContent = "Hello world";
    el.dispatchEvent(new Event("input", { bubbles: true }));
    await vi.advanceTimersByTimeAsync(400);

    expect(applied).toEqual([
      {
        op: {
          kind: "editText",
          blockId: "t1",
          runs: [{ kind: "text", text: "Hello world" }],
          previousRuns: [{ kind: "text", text: "Hello" }],
        },
      },
    ]);
    vi.useRealTimers();
  });

  it("exit() flushes a pending commit immediately instead of discarding it", async () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine, { debounceMs: 10_000 });

    const applied = new Promise<void>((resolve) => {
      const unsubscribe = engine.onEvent((event) => {
        if (event.type === "applied") {
          unsubscribe();
          resolve();
        }
      });
    });

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.textContent = "Hello world";
    el.dispatchEvent(new Event("input", { bubbles: true }));

    editor.exit();
    await applied;

    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]);
  });

  it("toggleFormat/setLink/unsetLink commit immediately, not after the debounce window", async () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    // A debounce long enough that this test would time out waiting for it to elapse — proving
    // the commit did NOT go through the debounce path.
    const editor = new RichTextEditor(engine, { debounceMs: 10_000 });

    const applied = new Promise<void>((resolve) => {
      const unsubscribe = engine.onEvent((event) => {
        if (event.type === "applied") {
          unsubscribe();
          resolve();
        }
      });
    });

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    // A real content change, independent of jsdom's unreliable Selection support — jsdom has no
    // live Selection, so toggleFormat()'s own DOM wrapping no-ops here (that path is e2e-covered),
    // but the already-changed content must still flush immediately when toggleFormat is called.
    el.textContent = "Hello world";
    editor.toggleFormat("strong");
    await applied;

    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]);
  });

  it("entering a different block exits the previous one first", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div><div ${BLOCK_ID_ATTR}="t2">World</div>`;
    const base = makeTextModel();
    const model: BlockModel = {
      ...base,
      rootIds: ["t1", "t2"],
      blocks: {
        ...base.blocks,
        t2: {
          id: "t2",
          kind: "text",
          componentName: "paragraph",
          props: {},
          slots: {},
          sourceSpan: [6, 11],
          richText: [{ kind: "text", text: "World" }],
        },
      },
    };
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    editor.enter("t2");

    expect(editor.activeBlockId).toBe("t2");
    const t1 = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    expect(t1.contentEditable).toBe("false");
  });

  it("re-entering the same blockId in a different frame switches to that frame's element", () => {
    // BreakpointCanvas renders the identical blockId into every frame simultaneously — re-entering
    // "the same block" can still mean switching frames, not a no-op.
    const phoneDoc = document.implementation.createHTMLDocument("phone");
    phoneDoc.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const tabletDoc = document.implementation.createHTMLDocument("tablet");
    tabletDoc.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;

    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1", phoneDoc);
    const phoneEl = phoneDoc.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    expect(phoneEl.contentEditable).toBe("true");

    editor.enter("t1", tabletDoc);
    const tabletEl = tabletDoc.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;

    expect(phoneEl.contentEditable).toBe("false");
    expect(tabletEl.contentEditable).toBe("true");
  });

  it("re-entering the exact same element is a true no-op (doesn't reset the baseline)", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.textContent = "Hello world"; // an in-progress, uncommitted edit
    editor.enter("t1"); // redundant re-entry of the same element

    // If this had gone through exit()+enter() again, the baseline would have been re-snapshotted
    // from the (still "Hello") model and the in-progress DOM edit would have been silently
    // discarded via exit()'s contentEditable=false toggle.
    expect(el.textContent).toBe("Hello world");
    expect(el.contentEditable).toBe("true");
  });

  it("a fully reverted edit (touch-and-revert) does not submit a spurious no-op commit", async () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const applied: unknown[] = [];
    engine.onEvent((event) => {
      if (event.type === "applied") applied.push(event.op);
    });
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.textContent = "Hello world";
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.textContent = "Hello"; // revert back to the exact enter()-time baseline before exiting
    el.dispatchEvent(new Event("input", { bubbles: true }));

    editor.exit();
    // Nothing to await: a genuinely no-op flush resolves synchronously with no engine.submit() call
    // at all, so there's no "applied" event to wait for — give any errant async submit one beat.
    await Promise.resolve();
    await Promise.resolve();

    expect(applied).toEqual([]);
  });

  it("blur exits editing and flushes a pending commit (design doc §4: commit immediately on blur)", async () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine, { debounceMs: 10_000 });

    const applied = new Promise<void>((resolve) => {
      const unsubscribe = engine.onEvent((event) => {
        if (event.type === "applied") {
          unsubscribe();
          resolve();
        }
      });
    });

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.textContent = "Hello world";
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new FocusEvent("blur"));

    // #2216: the exit waits out the blur delay, so focus churn doesn't end the edit.
    expect(editor.activeBlockId).toBe("t1");
    vi.advanceTimersByTime(200);
    vi.useRealTimers();

    expect(editor.activeBlockId).toBeNull();
    expect(el.contentEditable).toBe("false");

    await applied;
    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]);
  });

  it("a blur whose focus comes straight back doesn't end the session (#2216)", () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const editor = new RichTextEditor(new WysiwygEngine(model, new FixtureHost(model)));

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    // jsdom can't focus a contenteditable div, so stand in for "focus is back on the block".
    const active = vi.spyOn(document, "activeElement", "get").mockReturnValue(el);
    el.dispatchEvent(new FocusEvent("blur"));
    vi.advanceTimersByTime(200);

    expect(editor.activeBlockId).toBe("t1");
    active.mockRestore();
    vi.useRealTimers();
  });

  it("exit() cancels a pending blur exit, so it can't end a later session", () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div><div ${BLOCK_ID_ATTR}="t2">There</div>`;
    const base = makeTextModel();
    const model: BlockModel = {
      ...base,
      rootIds: ["t1", "t2"],
      blocks: {
        ...base.blocks,
        t2: { id: "t2", kind: "text", componentName: "paragraph", props: {}, slots: {}, sourceSpan: [6, 11], richText: [{ kind: "text", text: "There" }] },
      },
    };
    const editor = new RichTextEditor(new WysiwygEngine(model, new FixtureHost(model)));

    editor.enter("t1");
    document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`)?.dispatchEvent(new FocusEvent("blur"));
    editor.enter("t2"); // exits t1 first
    vi.spyOn(document, "activeElement", "get").mockReturnValue(document.querySelector(`[${BLOCK_ID_ATTR}="t2"]`));
    vi.advanceTimersByTime(200);

    expect(editor.activeBlockId).toBe("t2");
    vi.restoreAllMocks();
    vi.useRealTimers();
  });

  it("applyFormat delegates 'strong'/'em' to toggleFormat and 'link' to setLink (#1225 Task 10)", () => {
    // The native Format menu (Swift `WYSIWYGCanvasController.applyFormat`) calls one JS method
    // name regardless of which command was requested — this is the dispatcher it calls into.
    // toggleFormat/setLink's own DOM-selection behavior is already covered above (and by the
    // e2e goldens for real Selection support); this only proves the dispatch mapping.
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);
    const toggleSpy = vi.spyOn(editor, "toggleFormat");
    const setLinkSpy = vi.spyOn(editor, "setLink");

    editor.enter("t1");
    editor.applyFormat("strong");
    editor.applyFormat("em");
    editor.applyFormat("link", "/about");
    editor.applyFormat("link"); // no href: passes "" through, same as Markdown's empty-URL link

    expect(toggleSpy.mock.calls).toEqual([["strong"], ["em"]]);
    expect(setLinkSpy.mock.calls).toEqual([["/about"], [""]]);
  });

  it("applyFormat('unlink') removes the link under the caret — Format ▸ Remove Link (#2216)", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const editor = new RichTextEditor(new WysiwygEngine(model, new FixtureHost(model)));
    const unsetSpy = vi.spyOn(editor, "unsetLink");

    editor.enter("t1");
    editor.applyFormat("unlink");

    expect(unsetSpy).toHaveBeenCalledTimes(1);
  });

  it("reattaches to the replaced DOM node after an applied op re-renders the block (#1225 Task 14)", async () => {
    // The exact failure mode breakpoints.ts's #render triggers: a whole-subtree re-render replaces
    // the block's element with a fresh node carrying the same block-id attribute, disconnecting the
    // element RichTextEditor holds as its active element (design doc §7a's known limitation).
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    const original = editor.activeElementForTesting;
    if (!original) throw new Error("expected an active element after enter()");

    const replacement = document.createElement("p");
    replacement.setAttribute(BLOCK_ID_ATTR, "t1");
    replacement.textContent = "hi";
    original.replaceWith(replacement);

    await engine.submit({ kind: "setProp", blockId: "t1", propName: "x", value: "y", previousValue: "z" });

    expect(editor.activeElementForTesting).toBe(replacement);
    // The pointer moving isn't enough on its own — the replacement arrives from a fresh render as
    // plain, non-editable DOM. Without making it editable (and focusing it), the owner's
    // in-progress edit still effectively dies even though RichTextEditor's internal state is
    // correct (#1225 final-review fix wave, Finding 4).
    expect(replacement.contentEditable).toBe("true");
  });

  it("input on the reattached element still schedules a debounced commit (proves listeners moved, not just the pointer)", async () => {
    vi.useFakeTimers();
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine, { debounceMs: 400 });

    editor.enter("t1");
    const original = editor.activeElementForTesting;
    if (!original) throw new Error("expected an active element after enter()");

    const replacement = document.createElement("p");
    replacement.setAttribute(BLOCK_ID_ATTR, "t1");
    replacement.textContent = "Hello";
    original.replaceWith(replacement);

    await engine.submit({ kind: "setProp", blockId: "t1", propName: "x", value: "y", previousValue: "z" });

    // The old node no longer has a listener wired to it; typing on the new node must still commit.
    replacement.textContent = "Hello world";
    replacement.dispatchEvent(new Event("input", { bubbles: true }));
    await vi.advanceTimersByTimeAsync(400);

    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]);
    vi.useRealTimers();
  });

  it("pressing Escape exits editing (design doc §4: commit immediately on Escape)", () => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);

    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    el.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));

    expect(editor.activeBlockId).toBeNull();
    expect(el.contentEditable).toBe("false");
  });

  it("blockRuns leaves out the spaces at the ends of a block, inside formats too", () => {
    const runs = (html: string) => {
      document.body.innerHTML = html;
      return blockRuns(document.body.firstElementChild as Element);
    };
    expect(runs("<p>\n  <strong> a <em>b&nbsp;</em></strong> </p>")).toEqual([
      { kind: "strong", text: "a b", children: [{ kind: "text", text: "a " }, { kind: "em", text: "b" }] },
    ]);
    expect(runs("<p> </p>")).toEqual([]);
    expect(runs("<pre> a\n</pre>")).toEqual([{ kind: "text", text: " a" }]); // the first spaces are code
  });

  describe("Return in a text edit (#2831)", () => {
    function edit(): { editor: RichTextEditor; engine: WysiwygEngine; el: HTMLElement } {
      document.body.innerHTML = `<p ${BLOCK_ID_ATTR}="t1">Hello</p>`;
      const model = makeTextModel();
      const engine = new WysiwygEngine(model, new FixtureHost(model));
      const editor = new RichTextEditor(engine);
      editor.enter("t1");
      return { editor, engine, el: document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement };
    }

    it("saves the text and ends the edit, with no line break", async () => {
      const { editor, engine, el } = edit();
      const documentListener = vi.fn();
      document.addEventListener("keydown", documentListener);
      el.textContent = "Hello world";
      el.dispatchEvent(new Event("input", { bubbles: true }));

      const event = new KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
      el.dispatchEvent(event);
      document.removeEventListener("keydown", documentListener);

      expect(event.defaultPrevented).toBe(true);
      expect(editor.activeBlockId).toBeNull();
      // `KeyboardNavigation` listens there, and Return on a selected block starts an edit.
      expect(documentListener).not.toHaveBeenCalled();
      await vi.waitFor(() =>
        expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello world" }]),
      );
    });

    it.each([{ isComposing: true }, { keyCode: 229 }])("leaves Return to an input method (%o)", (init) => {
      const { editor, el } = edit();
      const event = new KeyboardEvent("keydown", { key: "Enter", ...init, bubbles: true, cancelable: true });
      el.dispatchEvent(event);
      expect(event.defaultPrevented).toBe(false);
      expect(editor.activeBlockId).toBe("t1");
    });

    it("leaves Shift-Return to the browser, which adds a line break", () => {
      const { editor, el } = edit();
      const event = new KeyboardEvent("keydown", { key: "Enter", shiftKey: true, bubbles: true, cancelable: true });
      el.dispatchEvent(event);
      const input = new InputEvent("beforeinput", { inputType: "insertLineBreak", bubbles: true, cancelable: true });
      el.dispatchEvent(input);
      expect([event.defaultPrevented, input.defaultPrevented]).toEqual([false, false]);
      expect(editor.activeBlockId).toBe("t1");
    });

    it("stops a new paragraph from any other source", () => {
      const { editor, el } = edit();
      const event = new InputEvent("beforeinput", { inputType: "insertParagraph", bubbles: true, cancelable: true });
      el.dispatchEvent(event);
      expect(event.defaultPrevented).toBe(true);
      const typing = new InputEvent("beforeinput", { inputType: "insertText", bubbles: true, cancelable: true });
      el.dispatchEvent(typing);
      expect(typing.defaultPrevented).toBe(false);
      expect(editor.activeBlockId).toBe("t1");
    });
  });

  it("exiting via Escape stops the event from reaching a document-level listener", () => {
    const engine = new WysiwygEngine(
      { path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: { b1: { id: "b1", kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0], richText: [] } } },
      { sendOp: async () => ({ status: "applied", model: { path: "src/pages/index.astro", version: "v1", rootIds: ["b1"], blocks: {} } }), onModelUpdate: () => () => {} },
    );
    document.body.innerHTML = `<p data-anglesite-block-id="b1"></p>`;
    const editor = new RichTextEditor(engine);
    editor.enter("b1");

    const documentListener = vi.fn();
    document.addEventListener("keydown", documentListener);

    const el = document.querySelector('[data-anglesite-block-id="b1"]') as HTMLElement;
    el.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));

    expect(editor.activeBlockId).toBeNull();
    expect(documentListener).not.toHaveBeenCalled();
    document.removeEventListener("keydown", documentListener);
  });

  describe("RichTextEditor.currentSelectionContext", () => {
    it("returns null when there is no active block being edited", () => {
      const engine = { modelSync: { getBlock: () => undefined }, submit: async () => {} } as any;
      const editor = new RichTextEditor(engine);
      expect(editor.currentSelectionContext(document)).toBeNull();
    });
  });

  describe("RichTextEditor.applyTextReplacement", () => {
    it("uses the active element's ownerDocument, not the global document", async () => {
      document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello world</div>`;
      const model = makeTextModel();
      const engine = new WysiwygEngine(model, new FixtureHost(model));
      const editor = new RichTextEditor(engine);

      editor.enter("t1");
      const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
      if (!el) throw new Error("fixture missing");

      // Spy on the ownerDocument's methods to verify they're being used
      const createTextNodeSpy = vi.spyOn(el.ownerDocument, "createTextNode");
      const getSelectionSpy = vi.spyOn(el.ownerDocument, "getSelection");

      const range = document.createRange();
      range.selectNodeContents(el);
      editor.applyTextReplacement(range, "replaced text");

      // Verify that the ownerDocument's methods were called (proving the method uses ownerDocument)
      expect(createTextNodeSpy).toHaveBeenCalledWith("replaced text");
      expect(getSelectionSpy).toHaveBeenCalled();

      createTextNodeSpy.mockRestore();
      getSelectionSpy.mockRestore();
    });

    it("submits an editText op carrying the replaced runs and the entry-time baseline as previousRuns (#1227 PR 2)", async () => {
      document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">Hello world</div>`;
      const model = makeTextModel();
      const engine = new WysiwygEngine(model, new FixtureHost(model));
      const editor = new RichTextEditor(engine);
      const applied: { op: unknown }[] = [];
      engine.onEvent((event) => {
        if (event.type === "applied") applied.push({ op: event.op });
      });

      editor.enter("t1");
      const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
      const range = document.createRange();
      range.selectNodeContents(el);
      editor.applyTextReplacement(range, "replaced text");
      // `#engine.submit` inside `applyTextReplacement` is fired with `void` (not awaited), so let
      // its microtask queue drain before asserting — same reasoning as the debounced-commit tests
      // above, minus the fake-timer advance since this path is immediate, not debounced.
      await Promise.resolve();
      await Promise.resolve();

      expect(applied).toEqual([
        {
          op: {
            kind: "editText",
            blockId: "t1",
            runs: [{ kind: "text", text: "replaced text" }],
            previousRuns: [{ kind: "text", text: "Hello" }],
          },
        },
      ]);
      expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "replaced text" }]);
    });

    it("reads a line break as a newline, and writes a newline as a line break (#2831)", async () => {
      document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">1 Main St<br>Clara</div>`;
      const model = makeTextModel();
      const engine = new WysiwygEngine(model, new FixtureHost(model));
      const editor = new RichTextEditor(engine);
      editor.enter("t1");
      const el = editor.activeElementForTesting!;
      document.getSelection()!.selectAllChildren(el);
      const context = editor.currentSelectionContext(document)!;
      expect(context.text).toBe("1 Main St\nClara");

      editor.applyTextReplacement(context.range, "2 Main St\nSanta Clara\n");
      expect(el.innerHTML).toBe("2 Main St<br>Santa Clara");
      await vi.waitFor(() => expect(engine.modelSync.getBlock("t1")?.richText).toHaveLength(3));
    });
  });

  it.each([
    ["Hi<br>", "Hi there<br>", [{ kind: "text", text: "Hi there" }, { kind: "break", text: "\n" }]],
    ["Hi", "Hi there<br>", [{ kind: "text", text: "Hi there" }]],
    ["<em>Hi<br></em>", "<em>Hey<br></em>", [{ kind: "em", text: "Hey\n", children: [{ kind: "text", text: "Hey" }, { kind: "break", text: "\n" }] }]],
  ])("keeps a line break at the end only when the page had it: %s (#2831)", async (before, after, expected) => {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">${before}</div>`;
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    const model = makeTextModel();
    model.blocks["t1"]!.richText = runsFromElement(el, { keepLastBreak: true });
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);
    editor.enter("t1");
    el.innerHTML = after;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    editor.exit();
    await vi.waitFor(() => expect(engine.modelSync.getBlock("t1")?.richText).toEqual(expected));
  });
});

describe("normalizeHref (#2216)", () => {
  it.each([
    ["  https://example.com/a  ", "https://example.com/a"],
    ["mailto:me@example.com", "mailto:me@example.com"],
    ["tel:+14085551212", "tel:+14085551212"],
    ["tel:5551212", "tel:5551212"],
    ["sms:5551212", "sms:5551212"],
    ["mailto:123@example.com", "mailto:123@example.com"],
    ["example.com:8080/x", "https://example.com:8080/x"],
    ["/about", "/about"],
    ["#contact", "#contact"],
    ["?page=2", "?page=2"],
    ["./notes", "./notes"],
    ["../up", "../up"],
    ["example.com/menu", "https://example.com/menu"],
    ["localhost:4321/x", "https://localhost:4321/x"],
    ["chef@example.com", "mailto:chef@example.com"],
    ["a@b@example.com", "https://a@b@example.com"],
    ["@example.com", "https://@example.com"],
    ["chef@localhost", "https://chef@localhost"],
    ["", ""],
    ["   ", ""],
  ])("%j → %j", (input, expected) => {
    expect(normalizeHref(input)).toBe(expected);
  });

  it("classifies a long dotted input in linear time (CodeQL js/polynomial-redos)", () => {
    const start = performance.now();
    normalizeHref(`.@${"..".repeat(50_000)}`);
    expect(performance.now() - start).toBeLessThan(50);
  });

  it.each(["javascript:alert(1)", " JavaScript:alert(1)", "data:text/html,<p>x", "vbscript:x", "two words"])(
    "rejects %j",
    (input) => {
      expect(normalizeHref(input)).toBeNull();
    },
  );
});

describe("RichTextEditor link edit hold (#2216)", () => {
  const rect = { left: 10, top: 20, width: 30, height: 12, right: 40, bottom: 32, x: 10, y: 20 };

  function setup(html = "Hello world") {
    document.body.innerHTML = `<div ${BLOCK_ID_ATTR}="t1">${html}</div>`;
    const model = makeTextModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const editor = new RichTextEditor(engine);
    editor.enter("t1");
    const el = document.querySelector(`[${BLOCK_ID_ATTR}="t1"]`) as HTMLElement;
    // jsdom has no layout; Range#getBoundingClientRect doesn't exist there.
    (Range.prototype as unknown as { getBoundingClientRect: () => unknown }).getBoundingClientRect = () => rect;
    return { engine, editor, el };
  }

  function select(node: Node, start: number, end: number) {
    const range = document.createRange();
    range.setStart(node, start);
    range.setEnd(node, end);
    const selection = document.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  }

  it("returns null and holds nothing without a selection or a link under the caret", () => {
    const { editor, el } = setup();
    const text = el.firstChild as Text;
    select(text, 2, 2);
    expect(editor.beginLinkEdit()).toBeNull();
    expect(editor.isHoldingForLinkEdit).toBe(false);
  });

  it("holds the session through a blur, and reports the selection's text and rect", () => {
    vi.useFakeTimers();
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);

    expect(editor.beginLinkEdit()).toEqual({ href: null, text: "world", rect: { x: 10, y: 20, width: 30, height: 12 } });
    el.dispatchEvent(new FocusEvent("blur")); // focus moved to the native URL field
    vi.advanceTimersByTime(1_000);

    expect(editor.activeBlockId).toBe("t1");
    expect(editor.isHoldingForLinkEdit).toBe(true);
    vi.useRealTimers();
  });

  it("commit restores the held selection and links it, even after the live selection moved", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();
    document.getSelection()?.removeAllRanges(); // what focusing native UI does to the page selection

    expect(editor.commitLinkEdit("example.com")).toBe("applied");
    expect(el.innerHTML).toBe('Hello <a href="https://example.com">world</a>');
    expect(editor.isHoldingForLinkEdit).toBe(false);
  });

  it("an invalid address keeps the hold and changes nothing", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();

    expect(editor.commitLinkEdit("javascript:alert(1)")).toBe("invalid");
    expect(el.innerHTML).toBe("Hello world");
    expect(editor.isHoldingForLinkEdit).toBe(true);
  });

  it("a caret inside a link selects the whole link and pre-fills its href; an empty address removes it", () => {
    const { editor, el } = setup('Hello <a href="/old">world</a>');
    select(el.querySelector("a")?.firstChild as Text, 2, 2);

    expect(editor.beginLinkEdit()).toMatchObject({ href: "/old", text: "world" });
    expect(editor.commitLinkEdit("  ")).toBe("removed");
    expect(el.innerHTML).toBe("Hello world");
  });

  it("re-linking an existing link replaces its address instead of nesting", () => {
    const { editor, el } = setup('Hello <a href="/old">world</a>');
    select(el.querySelector("a")?.firstChild as Text, 0, 5);
    editor.beginLinkEdit();

    expect(editor.commitLinkEdit("/new")).toBe("applied");
    expect(el.innerHTML).toBe('Hello <a href="/new">world</a>');
  });

  it("commits one editText op for the link", async () => {
    const { engine, editor, el } = setup();
    const ops: string[] = [];
    engine.onEvent((event) => {
      if (event.type === "applied") ops.push(event.op.kind);
    });
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();
    editor.commitLinkEdit("/about");
    await vi.waitFor(() => expect(ops).toEqual(["editText"]));
    expect(engine.modelSync.getBlock("t1")?.richText).toEqual([
      { kind: "text", text: "Hello " },
      { kind: "link", text: "world", href: "/about" },
    ]);
  });

  it("cancel releases the hold, restores the selection, and changes nothing", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();
    document.getSelection()?.removeAllRanges();

    editor.cancelLinkEdit();
    expect(editor.isHoldingForLinkEdit).toBe(false);
    expect(document.getSelection()?.toString()).toBe("world");
    expect(el.innerHTML).toBe("Hello world");
  });

  it("gives a text a date, changes it from a caret in it, and takes it off", async () => {
    const { engine, editor, el } = setup("Hello <em>world</em>");
    select(el.querySelector("em")!.firstChild as Text, 0, 5);
    expect(editor.beginValueEdit("time")).toMatchObject({ value: null, text: "world" });
    expect(editor.commitValueEdit("time", "2027-01-01")).toBe("applied");
    expect(el.innerHTML).toBe(`Hello <em><time datetime="2027-01-01">world</time></em>`);

    select(el.querySelector("time")!.firstChild as Text, 2, 2);
    expect(editor.beginValueEdit("time")).toMatchObject({ value: "2027-01-01", text: "world" });
    expect(editor.commitValueEdit("time", "")).toBe("applied");
    expect(el.querySelector("time")!.hasAttribute("datetime")).toBe(false);

    select(el.querySelector("time")!.firstChild as Text, 2, 2);
    editor.beginValueEdit("time");
    expect(editor.commitValueEdit("time", null)).toBe("removed");
    expect(el.innerHTML).toBe("Hello <em>world</em>");
    await vi.waitFor(() => expect(engine.modelSync.getBlock("t1")?.richText).toEqual([{ kind: "text", text: "Hello " }, { kind: "em", text: "world" }]));
  });

  it("gives a text a reading, which is no part of the text and no place for the caret", async () => {
    const { engine, editor, el } = setup("東京 is big");
    select(el.firstChild as Text, 0, 2);
    editor.beginValueEdit("ruby");
    expect(editor.commitValueEdit("ruby", "Tōkyō")).toBe("applied");
    const ruby = el.querySelector("ruby")!;
    expect(ruby.textContent).toBe("東京Tōkyō");
    expect(ruby.contentEditable).toBe("false");
    await vi.waitFor(() => expect(engine.modelSync.getBlock("t1")?.richText).toEqual(
      [{ kind: "ruby", text: "東京", value: "Tōkyō" }, { kind: "text", text: " is big" }]));

    ruby.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(editor.beginValueEdit("ruby")).toMatchObject({ value: "Tōkyō", text: "東京" });
    editor.commitValueEdit("ruby", "Tokyo");
    expect(el.innerHTML).toContain("<rt>Tokyo</rt>");
    ruby.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    editor.beginValueEdit("ruby");
    editor.commitValueEdit("ruby", null);
    expect(el.innerHTML).toBe("東京 is big");
  });

  const TOKYO = `<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>`;
  const click = (el: Element) => el.dispatchEvent(new MouseEvent("click", { bubbles: true }));

  it("gives each character its own reading, and keeps the formats of the text", async () => {
    const { engine, editor, el } = setup("<strong>東</strong>京は大きい");
    select(el.querySelector("strong")!.firstChild as Text, 0, 1);
    const range = document.getSelection()!.getRangeAt(0);
    range.setEnd(el.lastChild!, 1);
    const context = editor.beginValueEdit("ruby");
    expect(context).toMatchObject({ value: null, text: "東京", characters: ["東", "京"] });
    expect(context).not.toHaveProperty("readings");
    expect(editor.commitValueEdit("ruby", [{ text: "東", value: "とう" }, { text: "京", value: "きょう" }])).toBe("applied");
    expect(el.querySelector("ruby")!.innerHTML).toBe("<strong>東</strong><rt>とう</rt>京<rt>きょう</rt>");
    await vi.waitFor(() => expect(engine.modelSync.getBlock("t1")?.richText).toEqual([
      { kind: "ruby", text: "東", value: "とう", children: [{ kind: "strong", text: "東" }] },
      { kind: "ruby", text: "京", value: "きょう", start: "pair" },
      { kind: "text", text: "は大きい" },
    ]));
  });

  it("changes one of several readings, makes one of them, and takes them off", () => {
    const { editor, el } = setup(`<ruby>東<rp>(</rp><rt>とう</rt><rp>)</rp>京<rp>[</rp><rt>きょう</rt><rp>]</rp></ruby>は`);
    const ruby = el.querySelector("ruby")!;
    click(ruby);
    expect(editor.beginValueEdit("ruby")).toMatchObject({
      value: "とうきょう", text: "東京", readings: [{ text: "東", value: "とう" }, { text: "京", value: "きょう" }],
    });
    editor.commitValueEdit("ruby", [{ text: "東", value: "ひがし" }, { text: "京", value: "きょう" }]);
    expect(ruby.innerHTML).toBe("東<rp>(</rp><rt>ひがし</rt><rp>)</rp>京<rp>[</rp><rt>きょう</rt><rp>]</rp>");
    click(ruby);
    editor.beginValueEdit("ruby");
    editor.commitValueEdit("ruby", "Tōkyō");
    expect(ruby.innerHTML).toBe("東京<rp>(</rp><rt>Tōkyō</rt><rp>)</rp>");
    click(ruby);
    editor.beginValueEdit("ruby");
    expect(editor.commitValueEdit("ruby", [{ text: "東", value: "" }, { text: "京", value: "" }])).toBe("removed");
    expect(el.innerHTML).toBe("東京は");
  });

  it("changes nothing when the readings are for another text", () => {
    const { editor, el } = setup(TOKYO);
    click(el.querySelector("ruby")!);
    editor.beginValueEdit("ruby");
    expect(editor.commitValueEdit("ruby", [{ text: "大", value: "おお" }, { text: "阪", value: "さか" }])).toBe("stale");
    expect(el.querySelector("ruby")!.innerHTML).toBe("東<rt>とう</rt>京<rt>きょう</rt>");
  });

  it("puts a format, a link or a date around all of a selected <ruby>, and takes it off again", () => {
    const { editor, el } = setup(`${TOKYO}は`);
    const html = () => el.innerHTML.replaceAll(` contenteditable="false"`, "");
    click(el.querySelector("ruby")!);
    editor.toggleFormat("strong");
    expect(html()).toBe(`<strong>${TOKYO}</strong>は`);
    editor.toggleFormat("strong");
    expect(html()).toBe(`${TOKYO}は`);
    click(el.querySelector("ruby")!);
    editor.beginLinkEdit();
    editor.commitLinkEdit("/tokyo");
    expect(html()).toBe(`<a href="/tokyo">${TOKYO}</a>は`);
    editor.unsetLink();
    click(el.querySelector("ruby")!);
    editor.beginValueEdit("time");
    editor.commitValueEdit("time", "");
    expect(html()).toBe(`<time>${TOKYO}</time>は`);
  });

  it("gives no date and no reading without words, over a line break, or in code", () => {
    const { editor, el } = setup("Hello<br>world");
    select(el.firstChild as Text, 2, 2);
    expect(editor.beginValueEdit("time")).toBeNull();
    const range = document.createRange();
    range.selectNodeContents(el);
    document.getSelection()!.removeAllRanges();
    document.getSelection()!.addRange(range);
    expect(editor.beginValueEdit("ruby")).toBeNull();
    expect(editor.isHoldingForLinkEdit).toBe(false);
  });

  it("writes the page's own elements for the browser's bold command, and puts in a word break", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    const event = new InputEvent("beforeinput", { inputType: "formatBold", bubbles: true, cancelable: true });
    el.dispatchEvent(event);
    expect(event.defaultPrevented).toBe(true);
    expect(el.innerHTML).toBe("Hello <strong>world</strong>");
    select(el.querySelector("strong")!.firstChild as Text, 3, 3);
    editor.insertWordBreak();
    expect(el.innerHTML).toBe("Hello <strong>wor<wbr>ld</strong>");
  });

  it("one direction takes the place of the other", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.toggleFormat("bdo-ltr");
    expect(el.innerHTML).toBe(`Hello <bdo dir="ltr">world</bdo>`);
    editor.toggleFormat("bdo-rtl");
    expect(el.innerHTML).toBe(`Hello <bdo dir="rtl">world</bdo>`);
    editor.toggleFormat("bdo-rtl");
    expect(el.textContent).toBe("Hello world");
    expect(el.querySelector("bdo")).toBeNull();
  });

  it("reports stale when the held text was re-rendered away while the popover was open", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();
    el.textContent = "Replaced"; // the held range's text node is gone

    expect(editor.commitLinkEdit("/about")).toBe("stale");
    expect(el.innerHTML).toBe("Replaced");
    expect(editor.commitLinkEdit("/about")).toBe("stale"); // and the hold is released
  });

  it("updates an existing link's address from a caret inside it, keeping its text (#2223 review)", () => {
    const { editor, el } = setup('Hello <a href="/old">world</a>');
    select(el.querySelector("a")?.firstChild as Text, 2, 2);
    editor.beginLinkEdit();

    expect(editor.commitLinkEdit("/new")).toBe("applied");
    expect(el.innerHTML).toBe('Hello <a href="/new">world</a>');
  });

  it("a partial selection inside a link edits the whole link, not just the selected letters", () => {
    const { editor, el } = setup('Hello <a href="/old">world</a>');
    select(el.querySelector("a")?.firstChild as Text, 1, 3); // "or"

    expect(editor.beginLinkEdit()).toMatchObject({ href: "/old", text: "world" });
    expect(editor.commitLinkEdit("/new")).toBe("applied");
    expect(el.innerHTML).toBe('Hello <a href="/new">world</a>');
  });

  it("linking a span that contains a whole link doesn't nest links", () => {
    const { editor, el } = setup('Say <a href="/old">hi</a> now');
    const range = document.createRange();
    range.setStart(el.firstChild as Text, 0);
    range.setEnd(el.lastChild as Text, 4); // "Say hi now"
    document.getSelection()?.removeAllRanges();
    document.getSelection()?.addRange(range);
    editor.beginLinkEdit();

    expect(editor.commitLinkEdit("/new")).toBe("applied");
    expect(el.querySelectorAll("a")).toHaveLength(1);
    expect(el.textContent).toBe("Say hi now");
  });

  it("the hold survives a re-render of the block while the popover is open (#2223 review)", async () => {
    const { engine, editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();

    // What a debounced commit or another op landing does: the block is re-rendered as new nodes.
    const replacement = document.createElement("div");
    replacement.setAttribute(BLOCK_ID_ATTR, "t1");
    replacement.textContent = "Hello world";
    el.replaceWith(replacement);
    await engine.submit({ kind: "setProp", blockId: "t1", propName: "x", value: "y", previousValue: "z" });

    expect(editor.commitLinkEdit("/about")).toBe("applied");
    expect(replacement.innerHTML).toBe('Hello <a href="/about">world</a>');
  });

  it("exit() releases a hold", () => {
    const { editor, el } = setup();
    select(el.firstChild as Text, 6, 11);
    editor.beginLinkEdit();
    editor.exit();
    expect(editor.isHoldingForLinkEdit).toBe(false);
  });
});
