/**
 * Formulas, `<math>…</math>`, for places that show only text, such as a summary or the answer of a search.
 * Without this, x² is there as x2, and a formula with its LaTeX in it is there twice.
 *
 * These read the HTML as text, because they also get a post's Markdown, which has the same tags in it.
 */
import { decodeEntities } from "./entities.ts";

const MATH = /<math\b[^>]*>[\s\S]*?<\/math\s*>/gi;
const LATEX = /<annotation\s[^>]*application\/x-tex[^>]*>([^<]*)<\/annotation\s*>/i;
const NOT_LETTERS = /<annotation\b[\s\S]*?<\/annotation\s*>|<[^>]*>/gi;

/** A formula in words: its LaTeX between two dollar signs, or only its letters and numbers when it has none. */
function inWords(math: string): string {
  const text = LATEX.exec(math)?.[1] ?? math.replace(NOT_LETTERS, " ");
  return `$${decodeEntities(text).replace(/[\s\u2061-\u2064]+/g, " ").trim()}$`;
}

/** `text` with each formula in words. */
export function formulasAsText(text: string): string {
  return text.replace(MATH, inWords);
}

/**
 * `text` with a sign in place of each formula, while the caller takes tags or marks out of it: the `_` of
 * `x_1` isn't a mark, and the `<` of `a<b` starts no tag. `withWords` puts the formulas in words there.
 */
export function withoutFormulas(text: string): { text: string; withWords(text: string): string } {
  const words: string[] = [];
  return {
    text: text.replace(MATH, (math) => `\uE000${words.push(inWords(math)) - 1}\uE001`),
    withWords: (changed) => changed.replace(/\uE000(\d+)\uE001/g, (sign, index: string) => words[Number(index)] ?? sign),
  };
}
