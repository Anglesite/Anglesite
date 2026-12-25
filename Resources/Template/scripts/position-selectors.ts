/**
 * Finds the CSS selectors that depend on where an element sits: `figure > img`, `* + *`,
 * `img:first-child`. `webp-copies.ts` (Anglesite #1997) puts a `<picture>` around an `<img>`, which
 * gives the image a new parent and new neighbours, so such a selector would stop matching it (or
 * start to), and the published page would look different from the preview. It leaves a picture
 * that one of these selectors reaches as it is.
 *
 * When in doubt it answers yes: a pseudo-class it doesn't know, and every state (`:hover`), counts
 * as matching. The cost of a wrong yes is one picture without a WebP copy.
 */
import type { PageElement } from "./html-tree.ts";

type Combinator = " " | ">" | "+" | "~";

interface Compound {
  /** Lowercased type selector, or `null` for `*` and none. */
  tag: string | null;
  ids: string[];
  classes: string[];
  attributes: string[];
  /** Holds a pseudo-class about the element's place among its siblings. */
  positional: boolean;
  /** The arguments of `:is()` and `:where()`, each a list of selectors of which one must match. */
  anyOf: Selector[][];
  /** The arguments of `:has()`. */
  has: Selector[];
}

/** `compounds[i]` and `compounds[i + 1]` are joined by `combinators[i]`. */
export interface Selector {
  compounds: Compound[];
  combinators: Combinator[];
  /** Opened with a combinator (`:has(> img)`): `compounds[0]` stands for an element it doesn't name. */
  relative: boolean;
}

const POSITIONAL_PSEUDO = /^(?:(?:first|last|only)-(?:child|of-type)|nth-.*)$/;

// ---------------------------------------------------------------------------
// Reading selectors out of CSS
// ---------------------------------------------------------------------------

/** The index just past the string, `(…)` or `[…]` that starts at `at`. */
function skipGroup(text: string, at: number): number {
  const opener = text[at];
  if (opener === '"' || opener === "'") {
    for (let i = at + 1; i < text.length; i += 1) {
      if (text[i] === "\\") i += 1;
      else if (text[i] === opener) return i + 1;
    }
    return text.length;
  }
  const closer = opener === "(" ? ")" : "]";
  let i = at + 1;
  while (i < text.length) {
    if (text[i] === closer) return i + 1;
    if (text[i] === "\\") i += 2;
    else if ("\"'([".includes(text[i])) i = skipGroup(text, i);
    else i += 1;
  }
  return text.length;
}

/** Splits `text` at each top-level comma. */
function splitList(text: string): string[] {
  const parts: string[] = [];
  let from = 0;
  for (let i = 0; i < text.length; ) {
    if (text[i] === "\\") i += 2;
    else if ("\"'([".includes(text[i])) i = skipGroup(text, i);
    else {
      if (text[i] === ",") {
        parts.push(text.slice(from, i));
        from = i + 1;
      }
      i += 1;
    }
  }
  parts.push(text.slice(from));
  return parts.map((part) => part.trim()).filter((part) => part !== "");
}

/** A nested rule's selector with its parent's written in, as the CSS Nesting rules read it. */
function nest(parents: string[], child: string): string[] {
  if (parents.length === 0) return [child];
  return parents.map((parent) => (child.includes("&") ? child.replaceAll("&", parent) : `${parent} ${child}`));
}

/** Every selector in `css`, as text: inside `@media` and other blocks, and with nesting resolved. */
function selectorTexts(css: string): string[] {
  const out: string[] = [];
  const text = css.replace(/\/\*[\s\S]*?\*\//g, " ");
  /** The selectors each open block's own rules nest in, innermost last. */
  const scopes: string[][] = [[]];
  let from = 0;
  for (let i = 0; i < text.length; ) {
    const char = text[i];
    if (char === "\\") {
      i += 2;
    } else if ("\"'([".includes(char)) {
      i = skipGroup(text, i);
    } else if (char === "{") {
      const prelude = text.slice(from, i).trim();
      const parents = scopes[scopes.length - 1];
      if (prelude.startsWith("@")) {
        scopes.push(parents);
      } else {
        const selectors = splitList(prelude).flatMap((selector) => nest(parents, selector));
        out.push(...selectors);
        scopes.push(selectors);
      }
      from = i += 1;
    } else if (char === "}") {
      if (scopes.length > 1) scopes.pop();
      from = i += 1;
    } else {
      if (char === ";") from = i + 1;
      i += 1;
    }
  }
  return out;
}

const NAME = /(?:[\w-]|[^\x00-\x7f]|\\.)+/y;

function emptyCompound(): Compound {
  return { tag: null, ids: [], classes: [], attributes: [], positional: false, anyOf: [], has: [] };
}

function parseSelector(text: string): Selector {
  const selector: Selector = { compounds: [], combinators: [], relative: false };
  let compound: Compound | null = null;
  let combinator: Combinator | null = null;
  const current = (): Compound => {
    if (compound) return compound;
    compound = emptyCompound();
    if (selector.compounds.length === 0 && combinator && combinator !== " ") {
      selector.relative = true;
      selector.compounds.push(emptyCompound());
    }
    if (selector.compounds.length > 0) selector.combinators.push(combinator ?? " ");
    selector.compounds.push(compound);
    combinator = null;
    return compound;
  };
  const name = (at: number): string => {
    NAME.lastIndex = at;
    return NAME.exec(text)?.[0] ?? "";
  };
  for (let i = 0; i < text.length; ) {
    const char = text[i];
    if (/\s/.test(char)) {
      compound = null;
      combinator ??= " ";
      i += 1;
    } else if (char === ">" || char === "+" || char === "~") {
      compound = null;
      combinator = char;
      i += 1;
    } else if (char === "." || char === "#") {
      const value = name(i + 1);
      (char === "." ? current().classes : current().ids).push(value.replace(/\\(.)/g, "$1"));
      i += 1 + value.length;
    } else if (char === "[") {
      const end = skipGroup(text, i);
      current().attributes.push(name(i + 1).toLowerCase());
      i = end;
    } else if (char === ":") {
      const element = text[i + 1] === ":";
      const from = i + (element ? 2 : 1);
      const pseudo = name(from).toLowerCase();
      i = from + pseudo.length;
      let argument = "";
      if (text[i] === "(") {
        const end = skipGroup(text, i);
        argument = text.slice(i + 1, end - 1);
        i = end;
      }
      const target = current();
      if (element) continue;
      if (POSITIONAL_PSEUDO.test(pseudo)) target.positional = true;
      else if (pseudo === "is" || pseudo === "where") target.anyOf.push(splitList(argument).map(parseSelector));
      else if (pseudo === "not") target.positional ||= splitList(argument).map(parseSelector).some(dependsOnPosition);
      else if (pseudo === "has") target.has.push(...splitList(argument).map(parseSelector));
    } else {
      const value = name(i);
      const target = current();
      if (value !== "") target.tag = value.toLowerCase();
      i += Math.max(value.length, 1); // `*`, `|` and anything unexpected: no constraint
    }
  }
  return selector;
}

function dependsOnPosition(selector: Selector): boolean {
  return (
    selector.combinators.some((combinator) => combinator !== " ") ||
    selector.compounds.some(
      (compound) => compound.positional || compound.has.some(dependsOnPosition) || compound.anyOf.flat().some(dependsOnPosition),
    )
  );
}

/** The selectors in `css` that depend on an element's position, parsed once for many elements. */
export function positionSelectors(css: string): Selector[] {
  return selectorTexts(css).map(parseSelector).filter(dependsOnPosition);
}

// ---------------------------------------------------------------------------
// Matching
// ---------------------------------------------------------------------------

function matchesCompound(element: PageElement, compound: Compound): boolean {
  const { attributes } = element;
  if (compound.tag !== null && compound.tag !== element.tag) return false;
  if (compound.ids.some((id) => attributes.get("id") !== id)) return false;
  if (compound.attributes.some((attribute) => !attributes.has(attribute))) return false;
  if (compound.classes.length > 0) {
    const classes = new Set((attributes.get("class") ?? "").split(/\s+/));
    if (compound.classes.some((name) => !classes.has(name))) return false;
  }
  return compound.anyOf.every((options) =>
    options.some((option) => matchesUpTo(element, option, option.compounds.length - 1)),
  );
}

/** Whether `element` matches `selector`'s compound at `index`, with everything to its left. */
function matchesUpTo(element: PageElement, selector: Selector, index: number): boolean {
  if (index < 0 || !matchesCompound(element, selector.compounds[index])) return false;
  if (index === 0) return true;
  const combinator = selector.combinators[index - 1];
  if (combinator === ">") return element.parent !== null && matchesUpTo(element.parent, selector, index - 1);
  if (combinator === "+") return element.previous !== null && matchesUpTo(element.previous, selector, index - 1);
  const step = combinator === " " ? "parent" : "previous";
  for (let at = element[step]; at; at = at[step]) if (matchesUpTo(at, selector, index - 1)) return true;
  return false;
}

/** Whether some part of `selector` that depends on position lands on `element`. */
function reaches(element: PageElement, selector: Selector): boolean {
  return selector.compounds.some((compound, index) => {
    // `figure:has(> img)`: whether the image is that figure's is not worked out, only that it could be.
    const inHas = compound.has
      .filter(dependsOnPosition)
      .flatMap((argument) => argument.compounds.slice(argument.relative ? 1 : 0));
    if (inHas.some((named) => matchesCompound(element, named))) return true;
    const before = index > 0 && selector.combinators[index - 1] !== " ";
    const after = selector.combinators[index] === "+" || selector.combinators[index] === "~";
    const nested = compound.anyOf.flat().some((option) => reaches(element, option));
    return (before || after || compound.positional || nested) && matchesUpTo(element, selector, index);
  });
}

/** Whether any of `selectors` would match differently if `element` got a new parent. */
export function styledByPosition(element: PageElement, selectors: Selector[]): boolean {
  return selectors.some((selector) => reaches(element, selector));
}
