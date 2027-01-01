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
const TEX = "application/x-tex";

export interface ForeignFormula {
  /** The element that the formula takes the place of. */
  element: Element;
  /** The formula as a `<math>` element on one line, with its LaTeX when the other site has that. */
  source: string;
  /** The LaTeX, or only the letters and numbers, for a place that has only text. */
  words: string;
}

/** The formula that `el` is or holds. `null` for any other element, and for one that
 *  holds none, or more than one. */
export function foreignFormula(el: Element): ForeignFormula | null {
  const isHolder = el.matches(HOLDERS);
  if (el.localName !== "math" && !isHolder) return null;
  const math = el.localName === "math" ? el : mathIn(el);
  return math?.querySelector("mi, mn, mo, ms, mtext") ? read(math, el) : null;
}

/** Every formula in `root`, in order. One in a piece of code is an example, and stays. */
export function foreignFormulas(root: ParentNode): ForeignFormula[] {
  const found: ForeignFormula[] = [];
  for (const el of Array.from(root.querySelectorAll(`math, ${HOLDERS}`))) {
    if (el.closest("pre, code") || found.some(({ element }) => element.contains(el))) continue;
    const formula = foreignFormula(el);
    if (formula) found.push(formula);
  }
  return found;
}

function mathIn(holder: Element): Element | null {
  const all = Array.from(holder.querySelectorAll("math")).filter((math) => !math.parentElement?.closest("math"));
  if (all.length > 0) return all.length === 1 ? all[0]! : null;
  // MathJax 2 can have it only in an attribute.
  const source = holder.getAttribute("data-mathml") ?? holder.querySelector("[data-mathml]")?.getAttribute("data-mathml");
  const body = source ? new DOMParser().parseFromString(source, "text/html").body : null;
  return body?.querySelector("math") ?? null;
}

function read(math: Element, el: Element): ForeignFormula {
  const latex = latexOf(math, el);
  const content = Array.from(math.childNodes).map((node) => markup(node, latex !== "")).join("");
  const body = Array.from(math.children).length === 1 && content.startsWith("<mrow>") ? content : `<mrow>${content}</mrow>`;
  const label = el.localName === "math" ? math.getAttribute("aria-label")?.trim() : "";
  const isBlock = math.getAttribute("display") === "block" || math.getAttribute("mode") === "display" || el.matches(BLOCK_HOLDERS);
  const start = `<math${isBlock ? ' display="block"' : ""}${label ? ` aria-label="${escaped(label)}"` : ""}>`;
  return {
    element: el,
    source: latex === ""
      ? `${start}${body}</math>`
      : `${start}<semantics>${body}<annotation encoding="${TEX}">${escaped(latex)}</annotation></semantics></math>`,
    words: latex === "" ? lettersOf(math) : `$${latex}$`,
  };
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

function lettersOf(math: Element): string {
  const copy = math.cloneNode(true) as Element;
  for (const annotation of Array.from(copy.querySelectorAll("annotation, annotation-xml"))) annotation.remove();
  return (copy.textContent ?? "").replace(/[\u2061-\u2064]/g, "").replace(/\s+/g, " ").trim();
}

function markup(node: Node, hasLaTeX: boolean): string {
  if (node.nodeType === 3 /* Node.TEXT_NODE */) {
    const text = (node.textContent ?? "").replace(/[ \t\n\r\f]+/g, " ");
    return text === " " ? "" : escaped(text);
  }
  if (node.nodeType !== 1 /* Node.ELEMENT_NODE */) return ""; // such as MathType's own form of it, in a comment
  const el = node as Element;
  const tag = el.localName;
  if (/^(?:annotation(?:-xml)?|script|style)$/.test(tag)) return "";
  const content = Array.from(el.childNodes).map((child) => markup(child, hasLaTeX)).join("");
  // `<semantics>` is only there to hold the annotations, and an element of HTML has no place here.
  if (tag === "semantics" || !MATHML_ELEMENTS.has(tag)) return content;
  const attributes = Array.from(el.attributes).filter(({ name, value }) => {
    // KaTeX and MathJax write this on each `(` of `f(x)`. With no LaTeX, the Equation sheet couldn't change
    // such a bracket. Without it, the bracket is as high as what is in it.
    if (name === "stretchy" && value === "false" && !hasLaTeX) return false;
    return ATTRIBUTES.has(name);
  });
  return `<${tag}${attributes.map(({ name, value }) => ` ${name}="${escaped(value)}"`).join("")}>${content}</${tag}>`;
}

/** Text in HTML and in an Astro page, where a brace starts an expression. */
function escaped(text: string): string {
  return text.replace(/[&<>"{}\u00a0\u2061-\u2064]/g, (character) => `&#${character.charCodeAt(0)};`);
}
