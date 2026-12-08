import test from "node:test";
import assert from "node:assert/strict";
import { parseFileTree, type FileTreeEntry } from "./file-tree.ts";

/** The tree as indented "name (note)" lines, so a failing case reads like the input. */
function outline(entries: FileTreeEntry[], depth = 0): string[] {
  return entries.flatMap((e) => [
    `${"  ".repeat(depth)}${e.name}${e.folder ? " [folder]" : ""}${e.note ? ` (${e.note})` : ""}`,
    ...outline(e.children, depth + 1),
  ]);
}

test("nests lines by indentation and marks folders", () => {
  const tree = parseFileTree("public/\n  audio/\n    episode-1.mp3\n  favicon.ico\nREADME.md");
  assert.deepEqual(outline(tree), [
    "public/ [folder]",
    "  audio/ [folder]",
    "    episode-1.mp3",
    "  favicon.ico",
    "README.md",
  ]);
});

test("a name with lines inside it is a folder, shown with a trailing slash", () => {
  assert.deepEqual(outline(parseFileTree("src\n  index.ts")), ["src/ [folder]", "  index.ts"]);
  assert.deepEqual(outline(parseFileTree("empty/")), ["empty/ [folder]"]);
});

test("keeps the note after ' # ', and a '#' inside a name", () => {
  const tree = parseFileTree("index.html  # the home page\nC#/\n  a.cs #not-a-note\nb.txt # ");
  assert.deepEqual(outline(tree), ["index.html (the home page)", "C#/ [folder]", "  a.cs #not-a-note", "b.txt"]);
});

test("skips blank lines, reads tabs as two spaces and drops list markers", () => {
  const tree = parseFileTree("- src/\n\n\t- a.ts\n  * b.ts\n+ c.ts\n   \n");
  assert.deepEqual(outline(tree), ["src/ [folder]", "  a.ts", "  b.ts", "c.ts"]);
});

test("a line that steps back out joins the nearest line with the same or less indentation", () => {
  const tree = parseFileTree("a/\n    b/\n        c\n  d\ne");
  assert.deepEqual(outline(tree), ["a/ [folder]", "  b/ [folder]", "    c", "  d", "e"]);
});

test("empty and note-only text is an empty tree", () => {
  for (const text of ["", "   \n\n", " # just a note"]) assert.deepEqual(parseFileTree(text), [], JSON.stringify(text));
});
