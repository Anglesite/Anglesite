import { foreignFormulas, markupOf } from "../../wysiwyg-engine/src/foreign-formula.ts";

/** What stands for the formulas of a page while Readability and Turndown read the rest of it. */
export interface TakenFormulas {
  /** Markdown with each formula as MathML, which Markdown keeps as it is. */
  inMarkdown(markdown: string): string;
  /** HTML with each formula as MathML. */
  inMarkup(html: string): string;
  /** Text with each formula as its LaTeX. */
  inText(text: string): string;
}

/**
 * Puts a sign in the place of each formula in `root`. Readability would take the MathML of Wikipedia
 * out, because it is hidden there, and Turndown would leave only the letters of a formula.
 */
export function takeFormulas(root: HTMLElement): TakenFormulas {
  const formulas = foreignFormulas(root, root.ownerDocument);
  formulas.forEach(({ element }, index) => {
    // MathJax 2 has the LaTeX in a script after the formula.
    const script = element.nextElementSibling;
    if (script?.matches('script[type^="math/tex"]')) script.remove();
    element.replaceWith(element.ownerDocument.createTextNode(`\uE000${index}\uE001`));
  });
  const replaced = (text: string, change: (formula: (typeof formulas)[number]) => string): string =>
    text.replace(/\uE000(\d+)\uE001/g, (sign, index: string) => {
      const formula = formulas[Number(index)];
      return formula ? change(formula) : sign;
    });
  return {
    inMarkdown: (markdown) => replaced(markdown, ({ math }) => withoutMarks(markupOf(math))),
    inMarkup: (html) => replaced(html, ({ math }) => markupOf(math)),
    inText: (text) => replaced(text, ({ words }) => words),
  };
}

/** Markdown reads the text between HTML tags, so each of its marks there is a character reference. */
function withoutMarks(source: string): string {
  return source.replace(/[\\`*_[\]~|]/g, (mark) => `&#${mark.charCodeAt(0)};`);
}
