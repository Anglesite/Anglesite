/**
 * Formulas in the site's search. Pagefind reads `<math>` as all of the text in it, so the results show
 * `E=mc2E=mc^2`: the formula, and then its LaTeX. This tells Pagefind to leave the annotations out
 * (https://pagefind.app/docs/indexing/#removing-individual-elements-from-the-index). What stays is what a
 * visitor sees and types, `E=mc2`.
 *
 * It runs on the built pages (`anglesite-harness.ts`), so that it covers posts, pages and themes.
 */
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { walkFiles } from "./broken-links.ts";

export function prepareFormulasForSearch(html: string): string {
  return html.replace(/<annotation(?=[\s>])(?![^>]*\sdata-pagefind-ignore)/gi, "$& data-pagefind-ignore");
}

/** Changes the built pages in `distDir`. A page that can't be read or written stays as it is. */
export function prepareSearchOfFormulas(distDir: string, log: { warn(message: string): void } = console): void {
  for (const page of walkFiles(distDir).filter((file) => file.endsWith(".html"))) {
    const file = join(distDir, page);
    try {
      const html = readFileSync(file, "utf8");
      const prepared = prepareFormulasForSearch(html);
      if (prepared !== html) writeFileSync(file, prepared);
    } catch (error) {
      log.warn(`The formulas in ${page} are in the site's search with their LaTeX: ${error}`);
    }
  }
}
