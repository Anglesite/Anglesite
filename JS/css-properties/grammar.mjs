import { definitionSyntax } from "css-tree";

/** The CSS types that a control of the Style tab can show, and the names that it knows them by. */
const KINDS = new Map([
  ["length", ["length"]],
  ["percentage", ["percentage"]],
  ["length-percentage", ["length", "percentage"]],
  ["number", ["number"]],
  ["integer", ["integer"]],
  ["angle", ["angle"]],
  ["angle-percentage", ["angle", "percentage"]],
  ["time", ["time"]],
  ["color", ["color"]],
  ["image", ["image"]],
  ["url", ["image"]],
  ["string", ["string"]],
]);

/** The values that each property has. They say nothing about one of them. */
const CSS_WIDE = new Set(["inherit", "initial", "unset", "revert", "revert-layer", "revert-rule"]);

/** The lower bound of `<number [0,∞]>`. It is text when it has a unit, such as `0s`, and then only zero is the same in all units. */
function minimumOf({ opts }) {
  const min = opts?.min ?? -Infinity;
  if (typeof min === "number") return min;
  return Number.parseFloat(min) === 0 ? 0 : -Infinity;
}

/**
 * What one single value of a property can be, from the property's value definition syntax.
 *
 * `auto | <length-percentage [0,∞]>{1,4}` gives the keyword `auto` and the kinds `length` and
 * `percentage`: each of them alone is a complete value. A part that is complete only together with
 * another one gives nothing. The Style tab always has a text field for the rest of the grammar.
 *
 * @param {string} syntax The value definition syntax.
 * @param {(kind: "type" | "property", name: string) => string | undefined} definitionOf Gives the
 *   syntax of a type (`<box-size>`) or of another property (`<'width'>`).
 * @returns {{ keywords: string[], kinds: string[], min?: number }} `min` is there when no number may
 *   be below it. The keywords are without the ones that each property has, such as `inherit`.
 */
export function singleValues(syntax, definitionOf) {
  const keywords = new Set();
  const kinds = new Set();
  const minimums = [];
  const open = new Set();

  const resolve = (kind, name) => {
    const key = `${kind} ${name}`;
    const definition = open.has(key) ? undefined : definitionOf(kind, name);
    if (!definition) return;
    open.add(key);
    visit(definitionSyntax.parse(definition));
    open.delete(key);
  };

  const visit = (node) => {
    switch (node.type) {
      case "Keyword":
        if (!CSS_WIDE.has(node.name)) keywords.add(node.name);
        break;
      case "Property":
        resolve("property", node.name);
        break;
      case "Type": {
        const known = KINDS.get(node.name);
        if (!known) return resolve("type", node.name);
        for (const kind of known) kinds.add(kind);
        if (!["color", "image", "url", "string"].includes(node.name)) minimums.push(minimumOf(node));
        break;
      }
      case "Multiplier":
        if (node.min <= 1) visit(node.term);
        break;
      case "Group": {
        if (node.combinator === "|" || node.combinator === "||") return node.terms.forEach(visit);
        // Side by side, or `&&`: one part is enough only when all the others can be left out.
        // A comma goes with the part that it separates.
        const needed = node.terms.filter((term) => term.type !== "Comma" && !(term.type === "Multiplier" && term.min === 0));
        if (needed.length === 1) visit(needed[0]);
        else if (needed.length === 0) node.terms.forEach(visit);
        break;
      }
    }
  };
  visit(definitionSyntax.parse(syntax));

  const min = minimums.length ? Math.min(...minimums) : -Infinity;
  return { keywords: [...keywords], kinds: [...kinds], ...(Number.isFinite(min) ? { min } : {}) };
}
