/**
 * A light CSS cascade for a built page: the size, spacing and position that its stylesheets give an
 * element, without a browser. `wcag22.ts` uses it to find links and buttons that are too small, and
 * bars that can cover the focused element.
 *
 * It does no layout. A value that needs one (a percentage, `auto`, a container query) is
 * `undefined`, and a state that only a visitor can cause (`:hover`, `:focus`) never matches. So a
 * caller must read `undefined` as "not known", never as a fault.
 */
import { Parser, StaticConfigLoader, type DOMNode, type HtmlElement } from "html-validate";

// ---------------------------------------------------------------------------
// The page
// ---------------------------------------------------------------------------

/** An element of the page, with what a selector and a size need. */
export interface CascadeNode {
  tag: string;
  attributes: Map<string, string>;
  classes: Set<string>;
  parent: CascadeNode | null;
  children: CascadeNode[];
  /** Its place among the elements of `parent`. */
  index: number;
  /** Text right in this element, without that of its children. */
  ownText: string;
}

/** An `HtmlElement` by its `nodeType` (1), as opposed to text (3). */
const isElement = (node: DOMNode): node is HtmlElement => (node.nodeType as number) === 1;

/** The `<html>` element of a page, or `null` if the page can't be read. */
export function parsePage(html: string): CascadeNode | null {
  let document: HtmlElement;
  try {
    const config = new StaticConfigLoader({ elements: ["html5"] }).getConfigFor("page.html");
    document = new Parser(config as ConstructorParameters<typeof Parser>[0]).parseHtml(html);
  } catch {
    return null;
  }
  const convert = (element: HtmlElement, parent: CascadeNode | null, index: number): CascadeNode => {
    const attributes = new Map<string, string>();
    for (const { key, value } of element.attributes) {
      if (!attributes.has(key.toLowerCase())) attributes.set(key.toLowerCase(), value === null ? "" : String(value));
    }
    const node: CascadeNode = {
      tag: element.tagName.toLowerCase(),
      attributes,
      classes: new Set((attributes.get("class") ?? "").split(/\s+/).filter(Boolean)),
      parent,
      children: [],
      index,
      ownText: "",
    };
    for (const child of element.childNodes) {
      if (isElement(child)) node.children.push(convert(child, node, node.children.length));
      else node.ownText += child.textContent;
    }
    return node;
  };
  const root = document.childElements.find((element) => element.tagName.toLowerCase() === "html");
  return root ? convert(root, null, 0) : null;
}

/** `node` and everything in it, in the order of the page. */
export function* walk(node: CascadeNode): Generator<CascadeNode> {
  yield node;
  for (const child of node.children) yield* walk(child);
}

// ---------------------------------------------------------------------------
// Reading CSS
// ---------------------------------------------------------------------------

interface Declaration {
  property: string;
  value: string;
  important: boolean;
}

interface Rule {
  selector: Selector;
  specificity: number;
  declarations: Declaration[];
  /** The `@media` conditions around it; each must hold. */
  media: string[];
  /** The place of its cascade layer. A rule in no layer comes after each layer. */
  layer: number;
  order: number;
}

/** Properties that a caller can ask for, besides custom properties. */
const PROPERTY =
  /^(?:--|all$|display$|position$|visibility$|pointer-events$|appearance$|box-sizing$|font(?:-size)?$|line-height$|z-index$|float$|inset|top$|bottom$|left$|right$|(?:min-)?(?:width|height|inline-size|block-size)$|padding|margin|border|(?:row-|column-)?gap$|flex|grid(?:-template(?:-columns)?|-auto-flow)?$|overflow|scroll-(?:padding|margin))/;

/** The index just past the string or the bracketed group that starts at `at`. */
function skipGroup(text: string, at: number): number {
  const opener = text[at];
  if (opener === '"' || opener === "'") {
    for (let i = at + 1; i < text.length; i += 1) {
      if (text[i] === "\\") i += 1;
      else if (text[i] === opener) return i + 1;
    }
    return text.length;
  }
  const closer = opener === "(" ? ")" : opener === "[" ? "]" : "}";
  let i = at + 1;
  while (i < text.length) {
    if (text[i] === closer) return i + 1;
    if (text[i] === "\\") i += 2;
    else if ("\"'([{".includes(text[i])) i = skipGroup(text, i);
    else i += 1;
  }
  return text.length;
}

/** Splits `text` at each separator outside of strings and brackets. */
function split(text: string, separator: RegExp): string[] {
  const parts: string[] = [];
  let part = "";
  for (let i = 0; i < text.length; ) {
    if (text[i] === "\\") {
      part += text.slice(i, i + 2);
      i += 2;
    } else if ("\"'([{".includes(text[i])) {
      const end = skipGroup(text, i);
      part += text.slice(i, end);
      i = end;
    } else {
      if (separator.test(text[i])) {
        parts.push(part);
        part = "";
      } else part += text[i];
      i += 1;
    }
  }
  parts.push(part);
  return parts.map((each) => each.trim()).filter((each) => each !== "");
}

/** `null` for a declaration that isn't one, or whose property no caller asks for. */
function parseDeclaration(text: string): Declaration | null {
  const colon = text.indexOf(":");
  const name = text.slice(0, colon).trim();
  const property = name.startsWith("--") ? name : name.toLowerCase();
  if (colon <= 0 || !PROPERTY.test(property)) return null;
  const raw = text.slice(colon + 1).trim();
  const value = raw.replace(/\s*!\s*important$/i, "");
  return { property, value, important: value !== raw };
}

/** At-rules whose content is not a rule for an element, or depends on something not worked out. */
const SKIPPED_AT_RULE = /^@(?:-[a-z]+-)?(?:keyframes|font-face|font-feature-values|property|page|counter-style|container|scope|starting-style|view-transition|position-try)\b/i;

/** The rules of a page's stylesheets, ready to match. */
export class Stylesheet {
  private readonly byKey = new Map<string, Rule[]>();
  private readonly layers: string[] = [];
  private count = 0;

  constructor(css: string) {
    this.read(css.replace(/\/\*[\s\S]*?\*\//g, " "), [], [], "");
  }

  private layerIndex(name: string): number {
    if (name === "") return Number.MAX_SAFE_INTEGER;
    if (!this.layers.includes(name)) this.layers.push(name);
    return this.layers.indexOf(name);
  }

  /** Reads the rules in `text`. `parents` are the selectors of the rule around it, for nested ones. */
  private read(text: string, parents: string[], media: string[], layer: string): void {
    const declarations: Declaration[] = [];
    // A rule's own declarations come before its nested rules, which then win at the same strength.
    const inside: (() => void)[] = [];
    let from = 0;
    text += ";"; // the last declaration needs none
    for (let i = 0; i < text.length; ) {
      const char = text[i];
      if (char === ";") {
        const statement = text.slice(from, i).trim();
        if (/^@layer\b/i.test(statement)) {
          const names = split(statement.slice(6), /,/).map((name) => (layer ? `${layer}.${name}` : name));
          inside.push(() => names.forEach((name) => this.layerIndex(name)));
        } else {
          const declaration = parseDeclaration(statement);
          if (declaration) declarations.push(declaration);
        }
        from = i += 1;
      } else if (char === "\\") {
        i += 2;
      } else if ("\"'([".includes(char)) {
        i = skipGroup(text, i);
      } else if (char === "{") {
        const prelude = text.slice(from, i).trim();
        const end = skipGroup(text, i);
        const body = text.slice(i + 1, end - 1);
        inside.push(() => this.block(prelude, body, parents, media, layer));
        from = i = end;
      } else i += 1;
    }
    if (declarations.length > 0) for (const selector of parents) this.add(selector, declarations, media, layer);
    for (const read of inside) read();
  }

  private block(prelude: string, body: string, parents: string[], media: string[], layer: string): void {
    if (!prelude.startsWith("@")) {
      const own = split(prelude, /,/);
      const around = parents.length > 0 ? `:is(${parents.join(",")})` : "";
      const selectors = around === "" ? own : own.map((each) => (each.includes("&") ? each.replaceAll("&", around) : `${around} ${each}`));
      this.read(body, selectors, media, layer);
      return;
    }
    if (SKIPPED_AT_RULE.test(prelude)) return;
    if (/^@media\b/i.test(prelude)) this.read(body, parents, [...media, prelude.slice(6).trim()], layer);
    else if (/^@supports\b/i.test(prelude)) {
      // An up-to-date browser supports what a stylesheet asks for.
      if (!/^@supports\s+not\b/i.test(prelude)) this.read(body, parents, media, layer);
    } else if (/^@layer\b/i.test(prelude)) {
      const name = prelude.slice(6).trim() || `(${this.count})`;
      const full = layer ? `${layer}.${name}` : name;
      this.layerIndex(full);
      this.read(body, parents, media, full);
    }
  }

  private add(text: string, declarations: Declaration[], media: string[], layer: string): void {
    const selector = parseSelector(text);
    if (!selector) return;
    this.count += 1;
    const rule: Rule = {
      selector, declarations, media, specificity: specificity(selector), layer: this.layerIndex(layer), order: this.count,
    };
    const { ids, classes, tag } = selector.compounds.at(-1)!;
    const key = ids.length > 0 ? `#${ids[0]}` : classes.length > 0 ? `.${classes[0]}` : tag ?? "*";
    const rules = this.byKey.get(key);
    if (rules) rules.push(rule);
    else this.byKey.set(key, [rule]);
  }

  /** The declarations for `node` in a window, the strongest last. */
  declarationsFor(node: CascadeNode, view: Viewport): Declaration[] {
    const keys = ["*", node.tag, ...[...node.classes].map((name) => `.${name}`), `#${node.attributes.get("id") ?? ""}`];
    const found: { rule: Rule; declaration: Declaration }[] = [];
    for (const key of keys) {
      for (const rule of this.byKey.get(key) ?? []) {
        if (!rule.media.every((condition) => matchesMedia(condition, view)) || !matches(node, rule.selector)) continue;
        for (const declaration of rule.declarations) found.push({ rule, declaration });
      }
    }
    return found
      .sort((a, b) =>
        Number(a.declaration.important) - Number(b.declaration.important)
        // An important rule in an earlier layer is the stronger one.
        || (a.rule.layer - b.rule.layer) * (a.declaration.important ? -1 : 1)
        || a.rule.specificity - b.rule.specificity
        || a.rule.order - b.rule.order)
      .map(({ declaration }) => declaration);
  }
}

// ---------------------------------------------------------------------------
// Selectors
// ---------------------------------------------------------------------------

type Combinator = " " | ">" | "+" | "~";

interface Compound {
  tag: string | null;
  ids: string[];
  classes: string[];
  attributes: { name: string; operator: string; value: string }[];
  pseudos: { name: string; argument: string; selectors: Selector[] }[];
}

/** `compounds[i]` and `compounds[i + 1]` are joined by `combinators[i]`. */
interface Selector {
  compounds: Compound[];
  combinators: Combinator[];
  /** What comes before the first compound, in `:has(> img)`. */
  leading: Combinator;
}

const NAME = /(?:[\w-]|[^\x00-\x7f]|\\.)+/y;
const LIST_PSEUDO = new Set(["is", "where", "not", "has", "-webkit-any", "-moz-any"]);

/** `null` for a selector that draws a pseudo-element, or that isn't understood. */
function parseSelector(text: string): Selector | null {
  const selector: Selector = { compounds: [], combinators: [], leading: " " };
  let compound: Compound | null = null;
  let combinator: Combinator | null = null;
  const current = (): Compound => {
    if (compound) return compound;
    compound = { tag: null, ids: [], classes: [], attributes: [], pseudos: [] };
    if (selector.compounds.length > 0) selector.combinators.push(combinator ?? " ");
    else selector.leading = combinator ?? " ";
    selector.compounds.push(compound);
    combinator = null;
    return compound;
  };
  const nameAt = (at: number): string => {
    NAME.lastIndex = at;
    return NAME.exec(text)?.[0] ?? "";
  };
  const plain = (name: string) => name.replace(/\\(.)/g, "$1");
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
      const name = nameAt(i + 1);
      if (name === "") return null;
      (char === "." ? current().classes : current().ids).push(plain(name));
      i += 1 + name.length;
    } else if (char === "[") {
      const end = skipGroup(text, i);
      const match = text.slice(i + 1, end - 1).match(/^\s*([^\s~|^$*=]+)\s*(?:([~|^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\s"']+)))?/);
      if (!match) return null;
      current().attributes.push({ name: match[1].toLowerCase(), operator: match[2] ?? "", value: match[3] ?? match[4] ?? match[5] ?? "" });
      i = end;
    } else if (char === ":") {
      if (text[i + 1] === ":") return null;
      const name = nameAt(i + 1).toLowerCase();
      i += 1 + name.length;
      let argument = "";
      if (text[i] === "(") {
        const end = skipGroup(text, i);
        argument = text.slice(i + 1, end - 1);
        i = end;
      }
      if (/^(?:before|after|first-line|first-letter)$/.test(name)) return null;
      const selectors = LIST_PSEUDO.has(name) ? split(argument, /,/).map(parseSelector).filter((each) => each !== null) : [];
      current().pseudos.push({ name, argument: argument.trim().toLowerCase(), selectors });
    } else if (char === "*" || char === "|") {
      current();
      i += 1;
    } else {
      const name = nameAt(i);
      if (name === "") return null;
      current().tag = plain(name).toLowerCase();
      i += name.length;
    }
  }
  return selector.compounds.length > 0 ? selector : null;
}

/** As one number: ids, then classes, then tags. */
function specificity({ compounds }: Selector): number {
  let sum = 0;
  for (const { tag, ids, classes, attributes, pseudos } of compounds) {
    sum += ids.length * 1e6 + (classes.length + attributes.length) * 1e3 + (tag === null ? 0 : 1);
    for (const { name, selectors } of pseudos) {
      if (name === "where") continue;
      sum += LIST_PSEUDO.has(name) ? Math.max(0, ...selectors.map(specificity)) : 1e3;
    }
  }
  return sum;
}

/** Whether `position`, which counts from 1, is in `an+b`. */
function isNth(position: number, formula: string): boolean {
  if (formula === "odd") return position % 2 === 1;
  if (formula === "even") return position % 2 === 0;
  const match = formula.replace(/\s+/g, "").match(/^(?:([+-]?\d*)n)?([+-]?\d+)?$/);
  if (!match || formula === "") return false;
  const step = match[1] === undefined ? 0 : match[1] === "" || match[1] === "+" ? 1 : match[1] === "-" ? -1 : Number(match[1]);
  const offset = Number(match[2] ?? 0);
  return step === 0 ? position === offset : (position - offset) / step >= 0 && Number.isInteger((position - offset) / step);
}

function matchesPseudo(node: CascadeNode, { name, argument, selectors }: Compound["pseudos"][number]): boolean {
  const siblings = node.parent?.children ?? [node];
  const alike = () => siblings.filter(({ tag }) => tag === node.tag);
  switch (name) {
    case "is": case "where": case "-webkit-any": case "-moz-any": return selectors.some((each) => matches(node, each));
    case "not": return !selectors.some((each) => matches(node, each));
    case "has": return selectors.some((each) => holds(node, each));
    case "root": return node.parent === null;
    case "empty": return node.children.length === 0 && node.ownText === "";
    case "first-child": return node.index === 0;
    case "last-child": return node.index === siblings.length - 1;
    case "only-child": return siblings.length === 1;
    case "first-of-type": return alike()[0] === node;
    case "last-of-type": return alike().at(-1) === node;
    case "only-of-type": return alike().length === 1;
    case "nth-child": return isNth(node.index + 1, argument);
    case "nth-last-child": return isNth(siblings.length - node.index, argument);
    case "nth-of-type": return isNth(alike().indexOf(node) + 1, argument);
    case "nth-last-of-type": return isNth(alike().length - alike().indexOf(node), argument);
    case "link": case "any-link": return node.tag === "a" && node.attributes.has("href");
    case "checked": case "disabled": case "required": return node.attributes.has(name);
    case "enabled": return !node.attributes.has("disabled");
    case "optional": return !node.attributes.has("required");
    case "defined": return true;
    default: return false;
  }
}

function matchesCompound(node: CascadeNode, compound: Compound): boolean {
  return (compound.tag === null || compound.tag === node.tag)
    && compound.ids.every((id) => node.attributes.get("id") === id)
    && compound.classes.every((name) => node.classes.has(name))
    && compound.attributes.every(({ name, operator, value }) => {
      const actual = node.attributes.get(name);
      if (actual === undefined) return false;
      switch (operator) {
        case "": return true;
        case "=": return actual === value;
        case "~=": return actual.split(/\s+/).includes(value);
        case "|=": return actual === value || actual.startsWith(`${value}-`);
        case "^=": return value !== "" && actual.startsWith(value);
        case "$=": return value !== "" && actual.endsWith(value);
        default: return value !== "" && actual.includes(value);
      }
    })
    && compound.pseudos.every((pseudo) => matchesPseudo(node, pseudo));
}

/** Whether `node` matches the compound at `index` and all to its left. `scope` is where `:has()` starts. */
function matches(node: CascadeNode, selector: Selector, index = selector.compounds.length - 1, scope?: CascadeNode): boolean {
  if (!matchesCompound(node, selector.compounds[index])) return false;
  if (index === 0 && scope === undefined) return true;
  const combinator = index === 0 ? selector.leading : selector.combinators[index - 1];
  const next = (at: CascadeNode): boolean => (index === 0 ? at === scope : matches(at, selector, index - 1, scope));
  const before = node.parent?.children[node.index - 1];
  if (combinator === ">") return node.parent !== null && next(node.parent);
  if (combinator === "+") return before !== undefined && next(before);
  if (combinator === "~") return node.parent !== null && node.parent.children.slice(0, node.index).some(next);
  for (let at = node.parent; at; at = at.parent) if (next(at)) return true;
  return false;
}

/** `:has()`: whether something from `node` on matches `selector`. */
function holds(node: CascadeNode, selector: Selector): boolean {
  const last = selector.compounds.length - 1;
  const after = selector.leading === "+" || selector.leading === "~";
  const roots = after ? node.parent?.children.slice(node.index + 1) ?? [] : node.children;
  return roots.some((root) => [...walk(root)].some((each) => matches(each, selector, last, node)));
}

// ---------------------------------------------------------------------------
// Media queries and lengths
// ---------------------------------------------------------------------------

/** A window, and whether its user has a finger and not a mouse. */
export interface Viewport {
  width: number;
  height: number;
  touch: boolean;
}

function matchesMedia(list: string, view: Viewport): boolean {
  return split(list.toLowerCase(), /,/).some((query) => {
    const negated = /^not\s/.test(query);
    const parts = query.replace(/^(?:not|only)\s+/, "").split(/\s+and\s+/);
    return parts.every((part) => matchesFeature(part.trim(), view)) !== negated;
  });
}

function matchesFeature(text: string, view: Viewport): boolean {
  if (!text.startsWith("(")) return text === "all" || text === "screen";
  const feature = text.slice(1, -1).trim();
  const size = (value: string) => toPixels(value, { font: 16, root: 16, view });
  const range = feature.match(/^(?:(.+?)\s*(<=?|>=?)\s*)?(width|height|inline-size|block-size)(?:\s*(<=?|>=?|=)\s*(.+))?$/);
  if (range && (range[2] || range[4])) {
    const actual = /width|inline/.test(range[3]) ? view.width : view.height;
    const holdsFor = (left: number | undefined, operator: string, right: number | undefined) =>
      left !== undefined && right !== undefined
      && (operator === "<" ? left < right : operator === "<=" ? left <= right : operator === ">" ? left > right : operator === ">=" ? left >= right : left === right);
    return (!range[2] || holdsFor(size(range[1]), range[2], actual)) && (!range[4] || holdsFor(actual, range[4], size(range[5])));
  }
  const [name, value = ""] = feature.split(":").map((each) => each.trim());
  switch (name) {
    case "min-width": return view.width >= (size(value) ?? Infinity);
    case "max-width": return view.width <= (size(value) ?? -Infinity);
    case "min-height": return view.height >= (size(value) ?? Infinity);
    case "max-height": return view.height <= (size(value) ?? -Infinity);
    case "orientation": return value === (view.width > view.height ? "landscape" : "portrait");
    case "hover": case "any-hover": return value === (view.touch ? "none" : "hover");
    case "pointer": case "any-pointer": return value === (view.touch ? "coarse" : "fine");
    case "prefers-color-scheme": return value === "light";
    default: return value === "no-preference";
  }
}

interface LengthContext {
  /** The font size that `em` counts from. */
  font: number;
  root: number;
  view: Viewport;
}

/** A length in pixels, or a plain number as it is; `undefined` for one that needs a layout. */
function toPixels(text: string, context: LengthContext): number | undefined {
  const tokens = text.toLowerCase().match(/[a-z-]*\(|[()+*/,-]|[\d.]+(?:e[+-]?\d+)?(?:%|[a-z]+)?|[^\s]/g) ?? [];
  let at = 0;
  const { font, root, view } = context;
  const units: Record<string, number> = {
    "": 1, px: 1, rem: root, em: font, ex: font / 2, ch: font / 2, lh: font * 1.2, pt: 4 / 3, pc: 16, in: 96, cm: 96 / 2.54, mm: 9.6 / 2.54,
    vw: view.width / 100, vi: view.width / 100, vh: view.height / 100, vb: view.height / 100,
    vmin: Math.min(view.width, view.height) / 100, vmax: Math.max(view.width, view.height) / 100,
  };
  const fail = Number.NaN;
  const value = (): number => {
    const token = tokens[at++];
    if (token === undefined) return fail;
    if (token === "-" || token === "+") return (token === "-" ? -1 : 1) * value();
    if (token === "(" || token === "calc(") {
      const inner = sum();
      return tokens[at++] === ")" ? inner : fail;
    }
    if (/^(?:min|max|clamp)\($/.test(token)) {
      const values = [sum()];
      while (tokens[at] === ",") {
        at += 1;
        values.push(sum());
      }
      if (tokens[at++] !== ")" || values.some(Number.isNaN)) return fail;
      if (token === "clamp(") return values.length === 3 ? Math.max(values[0], Math.min(values[1], values[2])) : fail;
      return token === "min(" ? Math.min(...values) : Math.max(...values);
    }
    const number = token.match(/^([\d.]+(?:e[+-]?\d+)?)([a-z]*)$/);
    const unit = number?.[2].replace(/^[dsl](?=v)/, "");
    return number && unit! in units ? Number(number[1]) * units[unit!] : fail;
  };
  const product = (): number => {
    let result = value();
    while (tokens[at] === "*" || tokens[at] === "/") result = tokens[at++] === "*" ? result * value() : result / value();
    return result;
  };
  const sum = (): number => {
    let result = product();
    while (tokens[at] === "+" || tokens[at] === "-") result += tokens[at++] === "+" ? product() : -product();
    return result;
  };
  const result = sum();
  return at === tokens.length && Number.isFinite(result) ? result : undefined;
}

// ---------------------------------------------------------------------------
// The style of an element
// ---------------------------------------------------------------------------

/** The style that a page's stylesheets give an element in one window. */
export interface Style {
  /** Each property by its physical longhand name, such as `padding-top`. */
  values: ReadonlyMap<string, string>;
  custom: ReadonlyMap<string, string>;
  fontSize: number;
  /** The height of a line of text. */
  lineHeight: number;
}

const SIDES = ["top", "right", "bottom", "left"];
/** A logical name's physical sides, for text from left to right and lines from top to bottom. */
const LOGICAL: Record<string, string[]> = {
  "": SIDES,
  block: ["top", "bottom"], "block-start": ["top"], "block-end": ["bottom"],
  inline: ["left", "right"], "inline-start": ["left"], "inline-end": ["right"],
  top: ["top"], right: ["right"], bottom: ["bottom"], left: ["left"],
};
const SIZE_NAMES: Record<string, string> = {
  "block-size": "height", "min-block-size": "min-height", "inline-size": "width", "min-inline-size": "min-width",
};
const FONT_SIZES: Record<string, number> = {
  "xx-small": 9, "x-small": 10, small: 13, medium: 16, large: 18, "x-large": 24, "xx-large": 32, "xxx-large": 48,
};

/** A declaration as physical longhands. */
function longhands(property: string, value: string): [string, string][] {
  if (SIZE_NAMES[property]) return [[SIZE_NAMES[property], value]];
  const box = property.match(/^(padding|margin|scroll-padding|scroll-margin|inset)(?:-(.+))?$/);
  if (box) {
    const sides = LOGICAL[box[2] ?? ""];
    if (!sides) return [];
    const parts = split(value, /\s/);
    const prefix = box[1] === "inset" ? "" : `${box[1]}-`;
    return sides.map((side, i) => [
      prefix + side,
      sides.length === 4 ? parts[i] ?? parts[i - 2] ?? parts[0] : parts[i] ?? parts[0],
    ]);
  }
  const border = property.match(/^border(?:-(block|inline|block-start|block-end|inline-start|inline-end|top|right|bottom|left))?(?:-(width|style))?$/);
  if (border) {
    const parts = split(value, /\s/);
    const sides = LOGICAL[border[1] ?? ""];
    if (border[2] === "width") {
      return sides.map((side, i) => [`border-${side}-width`, sides.length === 4 ? parts[i] ?? parts[i - 2] ?? parts[0] : parts[i] ?? parts[0]]);
    }
    if (border[2] === "style") return /^(?:none|hidden)$/.test(value) ? sides.map((side) => [`border-${side}-width`, "0"]) : [];
    const width = parts.some((part) => /^(?:none|hidden)$/.test(part)) ? "0"
      : parts.find((part) => /^(?:[\d.]|calc\(|thin$|medium$|thick$)/.test(part)) ?? "medium";
    return sides.map((side) => [`border-${side}-width`, width]);
  }
  if (property === "gap") {
    const parts = split(value, /\s/);
    return [["row-gap", parts[0]], ["column-gap", parts[1] ?? parts[0]]];
  }
  if (property === "grid" || property === "grid-template") {
    const columns = split(value, /\//)[1];
    return columns === undefined ? [] : [["grid-template-columns", columns]];
  }
  if (property === "flex-flow") {
    return split(value, /\s/).map((part) => [/^(?:row|column)/.test(part) ? "flex-direction" : "flex-wrap", part]);
  }
  if (property === "overflow") {
    const parts = split(value, /\s/);
    return [["overflow-x", parts[0]], ["overflow-y", parts[1] ?? parts[0]]];
  }
  if (property === "font") {
    if (/^[a-z-]+$/i.test(value)) return [["font-size", value], ["line-height", value]];
    const parts = split(value.replace(/\s*\/\s*/, "/"), /\s/);
    const size = parts.find((part) => /^(?:[\d.]+(?:%|[a-z])|calc\(|clamp\(|min\(|max\(|(?:xx?-|xxx-)?(?:small|large)|smaller|larger|medium)/i.test(part));
    if (!size) return [];
    const [fontSize, lineHeight = "normal"] = split(size, /\//);
    return [["font-size", fontSize], ["line-height", lineHeight]];
  }
  return [[property, value]];
}

/** Elements that a browser puts on their own line, or in a box of their own in a line of text. */
const BLOCK_TAG = /^(?:html|body|address|article|aside|blockquote|dd|details|dialog|div|dl|dt|fieldset|figcaption|figure|footer|form|h[1-6]|header|hgroup|hr|legend|li|main|menu|nav|ol|optgroup|option|p|pre|search|section|summary|ul)$/;
const CONTROL_TAG = /^(?:button|input|select|textarea)$/;
const HEADING_SIZES: Record<string, string> = { h1: "2em", h2: "1.5em", h3: "1.17em", h5: "0.83em", h6: "0.67em", small: "smaller", sub: "smaller", sup: "smaller" };

/** What a browser gives an element before the page's own styles. */
function browserStyle(tag: string): [string, string][] {
  const style: [string, string][] = [["display", BLOCK_TAG.test(tag) ? "block" : CONTROL_TAG.test(tag) ? "inline-block" : "inline"]];
  if (HEADING_SIZES[tag]) style.push(["font-size", HEADING_SIZES[tag]]);
  if (CONTROL_TAG.test(tag)) {
    style.push(["font-size", "13.333px"], ["line-height", "normal"], ...longhands("border", "2px solid"));
    style.push(...longhands("padding", tag === "button" ? "1px 6px" : "1px 2px"));
  }
  return style;
}

/** Writes each `var()` of `value` out; `undefined` if one has no value. */
function substitute(value: string, custom: ReadonlyMap<string, string>, depth = 0): string | undefined {
  const at = value.search(/var\(/i);
  if (at < 0) return value;
  if (depth > 20) return undefined;
  const end = skipGroup(value, at + 3);
  const [, name, fallback] = value.slice(at + 4, end - 1).match(/^\s*(--[^\s,]+)\s*(?:,([\s\S]*))?$/) ?? [];
  const replacement = custom.get(name) ?? fallback?.trim();
  return replacement === undefined ? undefined : substitute(value.slice(0, at) + replacement + value.slice(end), custom, depth + 1);
}

/** The styles of one page in one window. */
export class Cascade {
  private readonly styles = new Map<CascadeNode, Style>();

  constructor(
    private readonly sheet: Stylesheet,
    private readonly view: Viewport,
  ) {}

  style(node: CascadeNode): Style {
    const known = this.styles.get(node);
    if (known) return known;
    const style = this.compute(node);
    this.styles.set(node, style);
    return style;
  }

  private compute(node: CascadeNode): Style {
    const parent = node.parent ? this.style(node.parent) : undefined;
    const declarations = this.sheet.declarationsFor(node, this.view);
    // A `style` attribute is stronger than each rule, but not than an important one.
    const inline = split(node.attributes.get("style") ?? "", /;/).map(parseDeclaration).filter((each) => each !== null);
    const firstImportant = declarations.findIndex(({ important }) => important);
    declarations.splice(firstImportant < 0 ? declarations.length : firstImportant, 0, ...inline.filter(({ important }) => !important));
    declarations.push(...inline.filter(({ important }) => important));
    let custom: ReadonlyMap<string, string> = parent?.custom ?? new Map();
    const own = declarations.filter(({ property }) => property.startsWith("--"));
    if (own.length > 0) {
      const merged = new Map(custom);
      for (const { property, value } of own) merged.set(property, value);
      custom = merged;
    }
    const values = new Map(browserStyle(node.tag));
    for (const { property, value } of declarations) {
      if (property.startsWith("--")) continue;
      // A variable with no value here can get one from a script. It stays as written, and so isn't known.
      const written = substitute(value, custom) ?? value;
      if (property === "all") {
        values.clear();
        continue;
      }
      for (const [name, each] of longhands(property, written.trim())) {
        if (each === "inherit") {
          const from = parent?.values.get(name);
          if (name === "font-size" || name === "line-height" || from === undefined) values.delete(name);
          else values.set(name, from);
        } else if (/^(?:initial|unset|revert|revert-layer)$/.test(each)) values.delete(name);
        else values.set(name, each);
      }
    }
    const around = parent?.fontSize ?? 16;
    const fontSize = this.fontSize(values.get("font-size"), around, node);
    // A plain number is inherited as a number, and each element multiplies it by its own font size.
    if (!values.has("line-height") && parent?.values.has("line-height")) values.set("line-height", parent.values.get("line-height")!);
    return { values, custom, fontSize, lineHeight: this.lineHeight(values, fontSize) };
  }

  private fontSize(value: string | undefined, around: number, node: CascadeNode): number {
    if (value === undefined) return around;
    if (FONT_SIZES[value]) return FONT_SIZES[value];
    if (value === "smaller") return around / 1.2;
    if (value === "larger") return around * 1.2;
    const percent = value.match(/^([\d.]+)%$/);
    if (percent) return (around * Number(percent[1])) / 100;
    const root = node.parent ? this.rootFontSize(node) : 16;
    return toPixels(value, { font: around, root, view: this.view }) ?? around;
  }

  private rootFontSize(node: CascadeNode): number {
    let root = node;
    while (root.parent) root = root.parent;
    return root === node ? 16 : this.style(root).fontSize;
  }

  private lineHeight(values: Map<string, string>, fontSize: number): number {
    const value = values.get("line-height");
    if (value === undefined || value === "normal") return fontSize * 1.2;
    const percent = value.match(/^([\d.]+)%$/);
    const plain = /^[\d.]+$/.test(value);
    const size = percent ? (fontSize * Number(percent[1])) / 100 : toPixels(value, { font: fontSize, root: 16, view: this.view });
    if (size === undefined) return fontSize * 1.2;
    if (!plain) values.set("line-height", `${size}px`); // a length is inherited as it is
    return plain ? size * fontSize : size;
  }

  /** A length of `node` in pixels: `undefined` when it isn't set, or isn't known without a layout. */
  length(node: CascadeNode, property: string): number | undefined {
    const value = this.style(node).values.get(property);
    if (value === undefined) return undefined;
    if (value === "thin") return 1;
    if (value === "medium") return 3;
    if (value === "thick") return 5;
    return toPixels(value, { font: this.style(node).fontSize, root: this.rootFontSize(node), view: this.view });
  }

  /** Whether `property` is set to a length that isn't known without a layout or a script. */
  isUnknown(node: CascadeNode, property: string): boolean {
    const value = this.value(node, property);
    return value !== undefined && !/^(?:normal|none)$/.test(value) && this.length(node, property) === undefined;
  }

  value(node: CascadeNode, property: string): string | undefined {
    return this.style(node).values.get(property);
  }
}
