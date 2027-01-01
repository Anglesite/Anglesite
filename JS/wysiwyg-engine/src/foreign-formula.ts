/**
 * Formulas in the HTML of another website, for a paste and for the import (`JS/import-engine` uses this
 * file too, so it imports nothing).
 *
 * A site seldom has only a `<math>`. KaTeX and MathJax draw the formula with their own elements, and
 * Wikipedia with a picture, and each of them has the same formula again as MathML, for screen readers.
 * This finds that MathML, and all that has to go with it.
 */

/** The elements of MathML that a formula in a page can have. None of them loads or runs anything. */
export const MATHML_ELEMENTS: ReadonlySet<string> = new Set([
  "math", "annotation", "maction", "menclose", "merror", "mfrac", "mi", "mmultiscripts", "mn", "mo", "mover", "mpadded", "mphantom",
  "mprescripts", "mroot", "mrow", "ms", "mspace", "msqrt", "mstyle", "msub", "msubsup", "msup", "mtable", "mtd", "mtext", "mtr",
  "munder", "munderover", "none", "semantics",
]);

/** The attributes that say what a formula is. The rest is the look of the other site, such as the `style`
 *  that Safari puts on each element of a copy, or what its script needs. */
const ATTRIBUTES = new Set([
  "accent", "accentunder", "columnalign", "columnlines", "columnspacing", "columnspan", "depth", "dir", "displaystyle", "fence", "form",
  "frame", "height", "largeop", "linethickness", "lspace", "mathbackground", "mathcolor", "mathsize", "mathvariant", "maxsize", "minsize",
  "movablelimits", "notation", "rowalign", "rowlines", "rowspacing", "rowspan", "rspace", "scriptlevel", "separator", "stretchy", "symmetric",
  "voffset", "width",
]);

/** What KaTeX, MathJax 2 to 4 and Wikipedia put around one formula. */
const HOLDERS = ".katex-display, .katex, mjx-container, .MathJax_Display, .MathJax, .mwe-math-element";
/** Those of them around a formula on a line of its own. */
const BLOCK_HOLDERS = '.katex-display, .MathJax_Display, mjx-container[display="true"], .mwe-math-element:has(.mwe-math-fallback-image-display)';
const NAMESPACE = "http://www.w3.org/1998/Math/MathML";
const TEX = "application/x-tex";

export interface ForeignFormula {
  /** The element that the formula takes the place of. */
  element: Element;
  /** The formula as a new `<math>` element, with its LaTeX when the other site has that. */
  math: Element;
  /** The LaTeX, or only the letters and numbers, for a place that has only text. */
  words: string;
}

/** The formula that `el` is or holds, for `doc`. `null` for any other element, and for one that holds none,
 *  or more than one. */
export function foreignFormula(el: Element, doc: Document): ForeignFormula | null {
  const math = el.localName === "math" ? el : el.matches(HOLDERS) ? mathIn(el) : null;
  return math?.querySelector("mi, mn, mo, ms, mtext") ? read(math, el, doc) : null;
}

/** Every formula in `root`, in order. One in a piece of code is an example, and stays. */
export function foreignFormulas(root: ParentNode, doc: Document): ForeignFormula[] {
  const found: ForeignFormula[] = [];
  for (const el of Array.from(root.querySelectorAll(`math, ${HOLDERS}`))) {
    if (el.closest("pre, code") || found.some(({ element }) => element.contains(el))) continue;
    const formula = foreignFormula(el, doc);
    if (formula) found.push(formula);
  }
  return found;
}

/** `math` as the source of a page has it: in an Astro page, a brace starts an expression. The signs that
 *  nobody can see, such as the one for "of" in sin x, are character references. */
export function markupOf(math: Element): string {
  return math.outerHTML.replace(/[{}\u2061-\u2064]/g, (character) => `&#${character.charCodeAt(0)};`);
}

function mathIn(holder: Element): Element | null {
  const all = Array.from(holder.querySelectorAll("math")).filter((math) => !math.parentElement?.closest("math"));
  return all.length === 1 ? all[0]! : null;
}

function read(math: Element, el: Element, doc: Document): ForeignFormula {
  const latex = latexOf(math, el);
  const create = (tag: string, ...content: Node[]): Element => {
    const created = doc.createElementNS(NAMESPACE, tag);
    created.append(...content);
    return created;
  };
  const content = clean(math, doc, latex !== "");
  const isOne = content.length === 1 && (content[0] as Element).localName === "mrow";
  const body = isOne ? content[0]! : create("mrow", ...content);
  const words = latex === "" ? (body.textContent ?? "").replace(/[\u2061-\u2064]/g, "").trim() : `$${latex}$`;
  const annotation = create("annotation", doc.createTextNode(latex));
  annotation.setAttribute("encoding", TEX);
  const made = create("math", latex === "" ? body : create("semantics", body, annotation));
  const isBlock = math.getAttribute("display") === "block" || math.getAttribute("mode") === "display" || el.matches(BLOCK_HOLDERS);
  if (isBlock) made.setAttribute("display", "block");
  const label = el === math ? math.getAttribute("aria-label")?.trim() : "";
  if (label) made.setAttribute("aria-label", label);
  return { element: el, math: made, words };
}

/** The LaTeX that the formula was written in, on one line. */
function latexOf(math: Element, el: Element): string {
  const script = el.nextElementSibling; // where MathJax 2 keeps it
  const latex =
    math.querySelector(`annotation[encoding="${TEX}"]`)?.textContent ??
    math.getAttribute("data-latex") ?? // WordPress
    (script?.matches('script[type^="math/tex"]') ? script.textContent : null) ?? "";
  // A comment in LaTeX goes to the end of its line.
  const line = latex.replace(/(^|[^\\])%.*/gm, "$1").replace(/\s+/g, " ").trim();
  // Wikipedia puts each formula in `{\displaystyle …}`.
  return /^\{\\(?:display|text)style (.*)\}$/.exec(line)?.[1]?.trim() ?? line;
}

/** What is in `parent`, as new nodes of `doc`, with only MathML in them. */
function clean(parent: Element, doc: Document, hasLaTeX: boolean): Node[] {
  return Array.from(parent.childNodes).flatMap((node): Node[] => {
    if (node.nodeType === 3 /* Node.TEXT_NODE */) {
      const text = (node.textContent ?? "").replace(/[ \t\n\r\f]+/g, " ");
      return text === " " ? [] : [doc.createTextNode(text)];
    }
    if (node.nodeType !== 1 /* Node.ELEMENT_NODE */) return []; // such as MathType's own form of it, in a comment
    const el = node as Element;
    const tag = el.localName;
    if (/^(?:annotation(?:-xml)?|script|style)$/.test(tag)) return [];
    const content = clean(el, doc, hasLaTeX);
    // `<semantics>` is only there to hold the annotations, and an element of HTML has no place here.
    if (tag === "semantics" || !MATHML_ELEMENTS.has(tag)) return content;
    const copy = doc.createElementNS(NAMESPACE, tag);
    copy.append(...content);
    for (const { name, value } of Array.from(el.attributes)) {
      // KaTeX and MathJax write this on each `(` of `f(x)`. With no LaTeX, the Equation sheet couldn't change
      // such a bracket. Without it, the bracket is as high as what is in it.
      if (name === "stretchy" && value === "false" && !hasLaTeX) continue;
      if (ATTRIBUTES.has(name)) copy.setAttribute(name, value);
    }
    return [copy];
  });
}
