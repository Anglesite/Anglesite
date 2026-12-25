/**
 * Finds the CSS selectors that depend on where an element sits: `figure > img`, `* + *`,
 * `img:first-child`. `webp-copies.ts` (Anglesite #1997) puts a `<picture>` around an `<img>`, which
 * gives the image a new parent and new neighbours, so such a selector would stop matching it (or
 * start to), and the published page would look different from the preview. So would a selector that
 * names `picture`, which had nothing to match before. It leaves a picture that one of these
 * selectors reaches as it is.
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
  /** The arguments of `:not()`. */
  not: Selector[];
}

/** `compounds[i]` and `compounds[i + 1]` are joined by `combinators[i]`. */
export interface Selector {
  compounds: Compound[];
  combinators: Combinator[];
  /** Opened with a combinator (`:has(> img)`): `compounds[0]` stands for an element it doesn't name. */
  relative: boolean;
  /** Its rule sets only properties of the element's own box, which `display: contents` takes away. */
  boxOnly: boolean;
}

/** Properties of a box, none inherited: what a CSS reset sets on `img, picture, video`. */
const BOX_PROPERTY =
  /^(?:display|box-sizing|vertical-align|object-(?:fit|position)|(?:(?:min|max)-)?(?:width|height|inline-size|block-size)|(?:margin|padding|border)(?:-[a-z-]+)?)$/;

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

/** Whether a rule's body sets nothing but box properties, none of them `!important`. */
function isBoxOnly(body: string): boolean {
  if (/[{}]|!\s*important/i.test(body)) return false;
  return body.split(";").every((declaration) => {
    const property = declaration.split(":")[0].trim().toLowerCase();
    return property === "" || BOX_PROPERTY.test(property);
  });
}

/** Every selector in `css`: inside `@media` and other blocks too, and with nesting resolved. */
function selectorsIn(css: string): Selector[] {
  const out: Selector[] = [];
  const text = css.replace(/\/\*[\s\S]*?\*\//g, " ");
  /** The selectors each open block's own rules nest in, innermost last. */
  const scopes: Array<{ selectors: string[]; rule: Selector[]; start: number }> = [{ selectors: [], rule: [], start: 0 }];
  let from = 0;
  for (let i = 0; i < text.length; ) {
    const char = text[i];
    if (char === "\\") {
      i += 2;
    } else if ("\"'([".includes(char)) {
      i = skipGroup(text, i);
    } else if (char === "{") {
      const prelude = text.slice(from, i).trim();
      const parents = scopes[scopes.length - 1].selectors;
      if (prelude.startsWith("@")) {
        scopes.push({ selectors: parents, rule: [], start: i + 1 });
      } else {
        const selectors = splitList(prelude).flatMap((selector) => nest(parents, selector));
        const rule = selectors.map(parseSelector);
        out.push(...rule);
        scopes.push({ selectors, rule, start: i + 1 });
      }
      from = i += 1;
    } else if (char === "}") {
      if (scopes.length > 1) {
        const { rule, start } = scopes.pop()!;
        if (rule.length > 0 && isBoxOnly(text.slice(start, i))) for (const selector of rule) selector.boxOnly = true;
      }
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
  return { tag: null, ids: [], classes: [], attributes: [], positional: false, anyOf: [], has: [], not: [] };
}

function parseSelector(text: string): Selector {
  const selector: Selector = { compounds: [], combinators: [], relative: false, boxOnly: false };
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
      else if (pseudo === "not") target.not.push(...splitList(argument).map(parseSelector));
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
      (compound) => compound.positional || [...compound.has, ...compound.not, ...compound.anyOf.flat()].some(dependsOnPosition),
    )
  );
}

/** Whether `selector` names an element that wrapping an image adds. */
function namesWrapper(selector: Selector): boolean {
  return selector.compounds.some(
    ({ tag, has, not, anyOf }) =>
      tag === "picture" || tag === "source" || [...has, ...not, ...anyOf.flat()].some(namesWrapper),
  );
}

/** The selectors in `css` that wrapping an image can change, parsed once for many elements. */
export function positionSelectors(css: string): Selector[] {
  return selectorsIn(css).filter((selector) => dependsOnPosition(selector) || namesWrapper(selector));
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
    const positional = compound.positional || compound.not.some(dependsOnPosition);
    return (before || after || positional || nested) && matchesUpTo(element, selector, index);
  });
}

/** Whether `selector`, which names `picture`, would start or stop matching around a wrapped `element`. */
function reachesWrapped(element: PageElement, selector: Selector): boolean {
  if (!namesWrapper(selector)) return false;
  // `figure:has(picture)`, `img:not(picture img)`: true or false for an element that isn't worked out.
  if (selector.compounds.some(({ has, not }) => [...has, ...not].some(namesWrapper))) return true;
  // `img, picture { max-width: 100% }`: the wrapper has no box to set this on.
  if (selector.boxOnly && selector.compounds.at(-1)?.tag === "picture") return false;
  const wrapper: PageElement = { ...element, tag: "picture", attributes: new Map([["style", ""]]) };
  const wrapped: PageElement = { ...element, parent: wrapper, previous: null };
  return selector.compounds.some((_, index) => matchesUpTo(wrapper, selector, index) || matchesUpTo(wrapped, selector, index));
}

/** Whether any of `selectors` could match differently if `element` were wrapped in a `<picture>`. */
export function styledByPosition(element: PageElement, selectors: Selector[]): boolean {
  return selectors.some((selector) => reaches(element, selector) || reachesWrapped(element, selector));
}
