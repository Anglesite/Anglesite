import { readFileSync } from "node:fs";
import { join } from "node:path";

/** The cascade layers of a site, the weakest first. `src/styles/global.css` has this line. */
export const LAYER_ORDER = "@layer base, composition, utility, block, exception, theme;";

/** A class that the Style tab gives to one element of a page. */
const OWNERS_RULE = /\.ang-[0-9a-f]{6}(?![\w-])/;

/**
 * Puts the styles of the `.astro` files in the `block` layer, so that the theme wins over a part of the
 * page, and a rule in no layer wins over the theme. The Style tab's rules for one element stay in no layer,
 * and so does a file whose own rules name their layer.
 *
 * It does nothing in a site whose `global.css` does not have the line above: one that was made
 * before the layers, or from a theme pack. There, a rule in a layer would lose to all others.
 */
export default function cssLayers() {
  let stylesheet = "";
  return {
    name: "anglesite-css-layers",
    enforce: "pre" as const,
    configResolved({ root }: { root: string }) {
      stylesheet = join(root, "src/styles/global.css");
    },
    transform(code: string, id: string) {
      if (!/\.astro\?(?:.*&)?type=style\b/.test(id) || id.includes("/node_modules/") || !usesLayers(stylesheet)) return;
      return { code: inBlockLayer(code), map: null };
    },
  };
}

function usesLayers(stylesheet: string): boolean {
  try {
    return readFileSync(stylesheet, "utf-8").replace(/\/\*[^]*?\*\//g, "").includes(LAYER_ORDER);
  } catch {
    return false;
  }
}

/** The rules keep their order. The line with the order is in each file, because no one knows which one a
 *  page loads first. */
export function inBlockLayer(css: string): string {
  let result = LAYER_ORDER;
  let run = "";
  const close = () => {
    if (run.trim()) result += `\n@layer block {\n${run.trim()}\n}`;
    run = "";
  };
  for (const part of topLevelParts(css)) {
    const rule = part.replace(/\/\*[^]*?\*\//g, "").trimStart();
    if (/^@(?:layer|import|charset|namespace)\b/i.test(rule) || OWNERS_RULE.test(rule)) {
      close();
      result += `\n${part.trim()}`;
    } else {
      run += part;
    }
  }
  close();
  return result;
}

/** Splits a stylesheet after each rule and each statement that is in no other rule. */
function topLevelParts(css: string): string[] {
  const parts: string[] = [];
  let depth = 0;
  let start = 0;
  // Comments and strings first, because a brace in one of these is text.
  for (const { 0: token, index } of css.matchAll(/\/\*[^]*?(?:\*\/|$)|"(?:\\[^]|[^"\\])*"|'(?:\\[^]|[^'\\])*'|\\[^]|[{};]/g)) {
    if (token === "{") depth += 1;
    if (token === "}") depth -= 1;
    if (depth === 0 && (token === "}" || token === ";")) {
      parts.push(css.slice(start, index + 1));
      start = index + 1;
    }
  }
  parts.push(css.slice(start));
  return parts;
}
