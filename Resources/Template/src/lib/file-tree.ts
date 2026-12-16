/**
 * Parses the text of a `FileTree` block (#2348) into a tree. One file or folder per line; deeper
 * indentation puts a line inside the line above it. A name that ends in `/`, or has lines inside
 * it, is a folder. Text after ` # ` is a note shown beside the name; a line that is only a note is
 * skipped.
 *
 * ```text
 * public/
 *   audio/
 *     episode-1.mp3  # the first show
 *   favicon.ico
 * README.md
 * ```
 *
 * Forgiving on purpose, since an owner may paste a list from elsewhere: tabs count as two spaces,
 * blank lines are skipped, and a leading Markdown list marker (`- `, `* `, `+ `) is dropped. Indent
 * by any amount; only "more than the line above" matters, so a line that steps back out lands with
 * the nearest line above it that has the same or less indentation.
 */
export interface FileTreeEntry {
  /** The name as shown: a folder always ends in `/`, so it isn't told apart by an icon alone. */
  name: string;
  folder: boolean;
  /** The text after ` # `, if any. */
  note?: string;
  children: FileTreeEntry[];
}

export function parseFileTree(text: string): FileTreeEntry[] {
  const root: FileTreeEntry[] = [];
  const stack: { indent: number; entry: FileTreeEntry }[] = [];
  for (const raw of text.replace(/\t/g, "  ").split(/\r?\n/)) {
    const indent = raw.length - raw.trimStart().length;
    let line = raw.trim().replace(/^[-*+]\s+/, "");
    if (line === "") continue;
    let note: string | undefined;
    // A note starts at a "#" with a space (or the line's start) before it and a space (or the
    // line's end) after it, so "C#/" and "#not-a-note" stay part of the name.
    const hash = /(?:^|\s)#(?:\s|$)/.exec(line);
    if (hash) {
      note = line.slice(hash.index + hash[0].length).trim() || undefined;
      line = line.slice(0, hash.index).trim();
    }
    if (line === "") continue;
    while (stack.length > 0 && stack[stack.length - 1].indent >= indent) stack.pop();
    const entry: FileTreeEntry = { name: line, folder: line.endsWith("/"), children: [] };
    if (note !== undefined) entry.note = note;
    const parent = stack[stack.length - 1]?.entry;
    if (parent) {
      parent.children.push(entry);
      if (!parent.folder) {
        parent.folder = true;
        parent.name += "/";
      }
    } else {
      root.push(entry);
    }
    stack.push({ indent, entry });
  }
  return root;
}
