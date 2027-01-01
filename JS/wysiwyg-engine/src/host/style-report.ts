// What the browser knows about an element's style: each rule that matches the element or one of its
// ancestors, with what the cascade compares (layer, specificity, order, importance). The native side
// does the cascade (`StyleCascade.swift`), because it has the list of CSS properties and the source.
//
// This module only reads the page. It changes nothing in it, except one constructed style sheet that
// is there while a container query is tested.

export interface ReportedDeclaration {
  property: string;
  value: string;
  important?: true;
}

export interface ReportedAtRule {
  name: string;
  prelude: string;
  /** `null`: it depends on the element (`container`), or this module can't tell (`scope`). */
  applies: boolean | null;
}

export interface ReportedRule {
  /** As the browser writes it, with Astro's scope attribute. A nested rule has its own part only. */
  selector: string;
  /** The at-rules around it, outermost first. */
  atRules: ReportedAtRule[];
  /** The path of the source file, as Vite or the link of the sheet gives it. */
  file: string | null;
  /** The position among the `of` rules that the page has from this file. */
  index: number;
  of: number;
  /** The order of its cascade layer: a higher number is stronger. `null`: in no layer, so the strongest. */
  layer: number | null;
  layerName: string | null;
  declarations: ReportedDeclaration[];
}

export interface ReportedMatch {
  /** The position in `StyleReport.rules`. A higher one comes later in the page. */
  rule: number;
  specificity: [number, number, number];
  /** The states that the selector asks for, such as `hover`. The rule applies only in these. */
  states?: string[];
  /** The part of the element that the rule is for, such as `::before`. */
  pseudoElement?: string;
  /** Only when a container query around the rule is false for this element, or can't be tested. */
  container?: "false" | "unknown";
}

export interface ReportedElement {
  tag: string;
  id: string | null;
  classes: string[];
  file: string | null;
  line: number | null;
  column: number | null;
  /** The declarations of its `style` attribute. */
  inline: ReportedDeclaration[];
  matches: ReportedMatch[];
}

export interface StyleReport {
  rules: ReportedRule[];
  /** The element, then its ancestors up to the root. */
  elements: ReportedElement[];
}

export interface SourcePosition {
  file: string;
  line: number;
  column: number;
}

/** Whether a style element belongs to the editor and not to the site. */
function isEditorStyle(node: unknown): boolean {
  return node instanceof Element && (/^(__)?anglesite-/.test(node.id) || node.hasAttribute("data-anglesite-toast"));
}

/** Calls `onChange` when a style of the site changes. The dev server puts a saved style into the page with
 *  no reload. */
export function watchSiteStyles(onChange: () => void): MutationObserver {
  const observer = new MutationObserver((changes) => {
    if (changes.some(isSiteStyle)) onChange();
  });
  observer.observe(document.head, { childList: true, characterData: true, subtree: true });
  return observer;
}

function isSiteStyle({ target, addedNodes, removedNodes }: MutationRecord): boolean {
  const style = target instanceof Element ? target.closest("style") : target.parentElement?.closest("style");
  const nodes = style ? [style] : [...Array.from(addedNodes), ...Array.from(removedNodes)];
  return nodes.some((node) => node instanceof Element && node.matches("style, link") && !isEditorStyle(node));
}

/**
 * @param locate - Where an element comes from in the source. Only the caller knows who stamped it.
 */
export function styleReport(
  element: Element,
  locate: (el: Element) => SourcePosition | null,
): StyleReport {
  const page = readPage(element.ownerDocument);
  const rules: ReportedRule[] = [];
  const elements: ReportedElement[] = [];
  const places = new Map<PageRule, number>();

  const chain: Element[] = [];
  for (let el: Element | null = element; el; el = el.parentElement) chain.push(el);
  const found = chain.map((el) => page.flatMap((rule) => matchesOf(rule, el).map((match) => ({ rule, match }))));
  // The rules keep the order of the page, because the cascade needs it.
  const used = new Set(found.flat().map(({ rule }) => rule));
  for (const rule of page) {
    if (!used.has(rule)) continue;
    places.set(rule, rules.length);
    rules.push({
      selector: rule.selector, atRules: rule.atRules, file: rule.file, index: rule.index, of: rule.counter.total,
      layer: rule.layer?.rank ?? null, layerName: rule.layer?.name ?? null, declarations: rule.declarations,
    });
  }
  chain.forEach((el, i) => {
    const position = locate(el);
    elements.push({
      tag: el.localName, id: el.id || null, classes: Array.from(el.classList),
      file: position?.file ?? null, line: position?.line ?? null, column: position?.column ?? null,
      inline: "style" in el ? declarationsOf((el as HTMLElement).style) : [],
      matches: (found[i] ?? []).map(({ rule, match }) => ({ rule: places.get(rule)!, ...match })),
    });
  });
  return { rules, elements };
}

// --- The rules of the page ---

interface PageRule {
  selector: string;
  selectors: ReadSelector[];
  atRules: ReportedAtRule[];
  containers: string[];
  file: string | null;
  index: number;
  counter: { total: number };
  layer: Layer | null;
  declarations: ReportedDeclaration[];
}

/** One selector of a rule's list, in the parts that `matches` can and can't do. */
interface ReadSelector {
  /** With no states and no part of an element. */
  rest: string;
  states: string[];
  pseudoElement: string | null;
  specificity: [number, number, number];
}

interface Layer {
  name: string;
  children: Layer[];
  /** `null` while no rule that applies has declared it. */
  rank: number | null;
}

interface Place {
  atRules: ReportedAtRule[];
  /** The selectors of the rules around this place, outermost first. */
  nesting: string[];
  layer: Layer | null;
  /** The number of the nearest rule around this place that the source lists. */
  owner: number | null;
}

function readPage(doc: Document): PageRule[] {
  const win = doc.defaultView;
  const out: PageRule[] = [];
  const root: Layer = { name: "", children: [], rank: null };
  const counters = new Map<string, { total: number }>();

  const layerAt = (parent: Layer | null, name: string): Layer => {
    let layer = parent ?? root;
    // A layer with no name is a new one each time.
    for (const part of name ? name.split(".") : [null]) {
      let child = part === null ? undefined : layer.children.find((c) => c.name.split(".").at(-1) === part);
      if (!child) {
        child = { name: [layer.name, part ?? ""].filter((p, i) => i === 1 || p).join("."), children: [], rank: null };
        layer.children.push(child);
      }
      layer = child;
    }
    return layer;
  };

  const readSheet = (sheet: CSSStyleSheet, place: Place, file: string | null) => {
    let list: CSSRuleList;
    try {
      list = sheet.cssRules;
    } catch {
      return; // A sheet from another site: the browser does not let a script read it.
    }
    const key = file ?? "";
    const counter = counters.get(key) ?? { total: 0 };
    counters.set(key, counter);
    readRules(list, place, file, counter);
  };

  const readRules = (list: CSSRuleList, place: Place, file: string | null, counter: { total: number }) => {
    // The declarations between nested rules. The source has them in one rule, or, in a nested
    // at-rule, in an entry of its own that comes before the rules in it.
    let owner = place.owner;
    if (owner === null && place.nesting.length && Array.from(list).some((rule) => kindOf(rule) === "CSSNestedDeclarations")) {
      owner = counter.total++;
    }
    const add = (selector: string, nesting: string[], style: CSSStyleDeclaration, index: number) => {
      const containers = place.atRules.filter((r) => r.name === "container").map((r) => r.prelude);
      out.push({
        selector, selectors: resolveNesting(nesting).map(readSelector), atRules: place.atRules, containers, file, index, counter, layer: place.layer,
        declarations: declarationsOf(style),
      });
    };
    const inside = (name: string, prelude: string, applies: boolean | null, rules: CSSRuleList, layer = place.layer) =>
      readRules(rules, { ...place, atRules: [...place.atRules, { name, prelude, applies }], layer, owner: null }, file, counter);

    for (const rule of Array.from(list)) {
      switch (kindOf(rule)) {
        case "CSSStyleRule": {
          const { selectorText, style, cssRules } = rule as CSSStyleRule;
          const nesting = [...place.nesting, selectorText];
          const index = counter.total++;
          add(selectorText, nesting, style, index);
          if (cssRules?.length) readRules(cssRules, { ...place, nesting, owner: index }, file, counter);
          break;
        }
        case "CSSNestedDeclarations":
          add(owner === place.owner ? place.nesting.at(-1)! : "&", place.nesting, (rule as CSSStyleRule).style, owner!);
          break;
        case "CSSMediaRule": {
          const { media, cssRules } = rule as CSSMediaRule;
          inside("media", media.mediaText, mediaApplies(win, media.mediaText), cssRules);
          break;
        }
        case "CSSSupportsRule": {
          const { conditionText, cssRules } = rule as CSSSupportsRule;
          inside("supports", conditionText, supportsApplies(win, conditionText), cssRules);
          break;
        }
        case "CSSContainerRule": {
          const { containerName, containerQuery, conditionText, cssRules } = rule as CSSContainerRule;
          inside("container", [containerName, containerQuery].filter(Boolean).join(" ") || conditionText, null, cssRules);
          break;
        }
        case "CSSLayerStatementRule":
          // Only the names, which set the order.
          if (isActive(place.atRules)) for (const name of (rule as CSSLayerStatementRule).nameList) declare(layerAt(place.layer, name));
          break;
        case "CSSLayerBlockRule": {
          const { name, cssRules } = rule as CSSLayerBlockRule;
          inside("layer", name, true, cssRules, isActive(place.atRules) ? declare(layerAt(place.layer, name)) : detached(place.layer, name));
          break;
        }
        case "CSSScopeRule":
        case "CSSStartingStyleRule": {
          const { start, end, cssRules } = rule as CSSScopeRule;
          const name = kindOf(rule) === "CSSScopeRule" ? "scope" : "starting-style";
          inside(name, [start && `(${start})`, end && `to (${end})`].filter(Boolean).join(" "), null, cssRules);
          break;
        }
        case "CSSImportRule": {
          const { href, media, styleSheet, layerName, supportsText } = rule as CSSImportRule;
          if (!styleSheet) break;
          const atRules = [...place.atRules];
          if (supportsText) atRules.push({ name: "supports", prelude: supportsText, applies: supportsApplies(win, supportsText) });
          if (media.mediaText) atRules.push({ name: "media", prelude: media.mediaText, applies: mediaApplies(win, media.mediaText) });
          let layer = place.layer;
          if (layerName != null) {
            layer = isActive(atRules) ? declare(layerAt(layer, layerName)) : detached(layer, layerName);
            atRules.push({ name: "layer", prelude: layerName, applies: true });
          }
          readSheet(styleSheet, { ...place, atRules, layer }, pathOf(href, doc));
          break;
        }
      }
    }
  };

  for (const sheet of [...Array.from(doc.styleSheets), ...(doc.adoptedStyleSheets ?? [])]) {
    if (sheet.disabled || isEditorStyle(sheet.ownerNode)) continue;
    const media = sheet.media.mediaText;
    const atRules = media ? [{ name: "media", prelude: media, applies: mediaApplies(win, media) }] : [];
    readSheet(sheet, { atRules, nesting: [], layer: null, owner: null }, fileOf(sheet, doc));
  }

  // A layer is stronger than the layers in it, and than all that come before it.
  let next = 0;
  const number = (layer: Layer) => {
    layer.children.forEach(number);
    if (layer.rank !== null) layer.rank = next++;
  };
  number(root);
  return out;
}

/** The class of a rule. By name, because a test page or a frame has classes of its own. */
function kindOf(rule: CSSRule): string {
  return rule.constructor.name;
}

/** Marks that a rule that applies has declared the layer, so it has a place in the order. */
function declare(layer: Layer): Layer {
  layer.rank = 0;
  return layer;
}

/** A layer in a condition that is false. It has a name, and no place in the order. */
function detached(parent: Layer | null, name: string): Layer {
  return { name: [parent?.name, name].filter(Boolean).join("."), children: [], rank: null };
}

function isActive(atRules: ReportedAtRule[]): boolean {
  return atRules.every((rule) => rule.applies !== false);
}

function mediaApplies(win: Window | null, query: string): boolean | null {
  return win?.matchMedia?.(query).matches ?? null;
}

function supportsApplies(win: Window | null, condition: string): boolean | null {
  return (win as (Window & typeof globalThis) | null)?.CSS?.supports?.(condition) ?? null;
}

/** Vite's dev server names the file of each `<style>`. Astro adds which `<style>` of the file it is. */
function fileOf(sheet: CSSStyleSheet, doc: Document): string | null {
  const owner = sheet.ownerNode;
  const id = owner instanceof (doc.defaultView as Window & typeof globalThis).Element ? owner.getAttribute("data-vite-dev-id") : null;
  return id ? (id.split("?")[0] ?? null) : pathOf(sheet.href, doc);
}

function pathOf(href: string | null, doc: Document): string | null {
  return href ? new URL(href, doc.baseURI).pathname : null;
}

function declarationsOf(style: CSSStyleDeclaration): ReportedDeclaration[] {
  const declaration = (property: string): ReportedDeclaration => ({
    property,
    value: style.getPropertyValue(property),
    ...(style.getPropertyPriority(property) ? { important: true as const } : {}),
  });
  const longhands = Array.from(style);
  const filled = longhands.map(declaration).filter(({ value }) => value !== "");
  if (filled.length === longhands.length) return filled;
  // `margin: var(--space)` gives four longhands with no value. Only the shorthand has one.
  const known = new Set(longhands);
  const shorthands = splitTopLevel(style.cssText, ";")
    .map((text) => text.slice(0, text.indexOf(":")).trim())
    .filter((name) => name && !known.has(name));
  return [...filled, ...shorthands.map(declaration)];
}

// --- Does a rule match? ---

function matchesOf(rule: PageRule, el: Element): Omit<ReportedMatch, "rule">[] {
  // The strongest selector of the list decides, for each state and each part of the element.
  const best = new Map<string, Omit<ReportedMatch, "rule">>();
  for (const { rest, states, pseudoElement, specificity } of rule.selectors) {
    let matches = false;
    try {
      matches = el.matches(rest);
    } catch {
      continue; // The browser dropped it from the page too, or it is one that `matches` can't do.
    }
    if (!matches) continue;
    const match: Omit<ReportedMatch, "rule"> = {
      specificity,
      ...(states.length ? { states } : {}),
      ...(pseudoElement ? { pseudoElement } : {}),
    };
    if (rule.containers.length) {
      const applies = containersApply(el, rule.containers, rest);
      if (applies !== true) match.container = applies === null ? "unknown" : "false";
    }
    const key = `${states.join()} ${pseudoElement ?? ""}`;
    const other = best.get(key);
    if (!other || compare(match.specificity, other.specificity) > 0) best.set(key, match);
  }
  return [...best.values()];
}

function readSelector(selector: string): ReadSelector {
  const { base, pseudoElement } = splitPseudoElement(selector);
  return { ...withoutStates(base), pseudoElement, specificity: specificity(selector) };
}

/** Each selector of the innermost rule, with the rules around it put in place of `&`. */
export function resolveNesting(nesting: string[]): string[] {
  let parent: string | null = null;
  let list: string[] = [];
  for (const text of nesting) {
    list = splitTopLevel(text, ",").map((selector) => {
      const around: string = parent === null ? ":root" : `:is(${parent})`;
      const resolved = mapOutsideStrings(selector, (c) => (c === "&" ? around : c));
      return parent === null || resolved !== selector ? resolved : `${around} ${selector}`;
    });
    parent = list.join(", ");
  }
  return list;
}

const PSEUDO_ELEMENT = /(::[\w-]+(\([^()]*\))?|:(before|after|first-line|first-letter))((?::[\w-]+(?:\([^()]*\))?)*)$/i;

function splitPseudoElement(selector: string): { base: string; pseudoElement: string | null } {
  const found = PSEUDO_ELEMENT.exec(selector);
  if (!found) return { base: selector, pseudoElement: null };
  const base = selector.slice(0, found.index);
  return {
    base: /(^|[\s>+~])$/.test(base) ? `${base}*` : base,
    pseudoElement: found[1]!.replace(/^:(?!:)/, "::").toLowerCase() + (found[4] ?? ""),
  };
}

/** The states that come and go with the pointer, the keyboard or the address. */
const STATES = ["hover", "active", "focus-visible", "focus-within", "focus", "visited", "target"];
const STATE = new RegExp(`^:(${STATES.join("|")})(?![\\w-])`, "i");

/** Takes the states out of a selector, so that `.card:hover` matches when nothing is over the card. */
export function withoutStates(selector: string): { rest: string; states: string[] } {
  const states = new Set<string>();
  let rest = "";
  const open: boolean[] = [];
  for (let i = 0; i < selector.length; i++) {
    const c = selector[i]!;
    const end = skipLiteral(selector, i);
    if (end > i) {
      rest += selector.slice(i, end);
      i = end - 1;
      continue;
    }
    if (c === "(") open.push(/:not$/i.test(rest));
    else if (c === ")") open.pop();
    // In `:not(:hover)` it is the other way around: the rule applies when there is no state.
    const state = c === ":" && !open.includes(true) ? STATE.exec(selector.slice(i)) : null;
    if (!state) {
      rest += c;
      continue;
    }
    states.add(state[1]!.toLowerCase());
    i += state[0].length - 1;
    const next = selector[i + 1];
    if (/(^|[\s>+~,(])$/.test(rest) && (next === undefined || /[\s>+~,)]/.test(next))) rest += "*";
  }
  return { rest, states: [...states] };
}

export function specificity(selector: string): [number, number, number] {
  const sum: [number, number, number] = [0, 0, 0];
  const add = (other: [number, number, number]) => other.forEach((n, i) => (sum[i]! += n));
  const strongest = (list: string) =>
    splitTopLevel(list, ",").map(specificity).reduce((a, b) => (compare(b, a) > 0 ? b : a), [0, 0, 0]);
  let i = 0;
  while (i < selector.length) {
    const rest = selector.slice(i);
    const c = rest[0]!;
    const name = /^(::?|[.#])?((?:\\.|[\w-]|[\u0080-\uFFFF])+)/.exec(rest);
    if (c === "[") {
      sum[1]++;
      i = closing(selector, i) + 1;
    } else if (name) {
      i += name[0].length;
      const args = selector[i] === "(" ? selector.slice(i + 1, closing(selector, i)) : null;
      if (args !== null) i += args.length + 2;
      const word = name[2]!.toLowerCase();
      if (name[1] === "#") sum[0]++;
      else if (name[1] === ".") sum[1]++;
      else if (name[1] === "::" || (name[1] === ":" && /^(before|after|first-line|first-letter)$/.test(word))) sum[2]++;
      else if (name[1] === ":") {
        if (/^(is|not|has|matches|-webkit-any|-moz-any)$/.test(word)) add(strongest(args ?? ""));
        else if (word !== "where") {
          sum[1]++;
          const of = /^nth-(last-)?child$/.test(word) ? /\sof\s(.*)$/is.exec(args ?? "") : null;
          if (of) add(strongest(of[1]!));
        }
      } else sum[2]++;
    } else i++;
  }
  return sum;
}

function compare(a: [number, number, number], b: [number, number, number]): number {
  return a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
}

/**
 * Whether the container queries are true for an element. No API tells this, so a style sheet that the
 * page's own code can't see asks: in each query, the selector sets a custom property that no one uses.
 */
function containersApply(el: Element, queries: string[], selector: string): boolean | null {
  const doc = el.ownerDocument;
  const win = doc.defaultView as (Window & typeof globalThis) | null;
  if (!win?.CSSStyleSheet?.prototype.replaceSync || !doc.adoptedStyleSheets) return null;
  // A copy: the property gives the live list.
  const before = [...doc.adoptedStyleSheets];
  const probe = "--anglesite-container-probe";
  const sheet = new win.CSSStyleSheet();
  // The first rule stops inheritance: an ancestor can match when the element does not.
  sheet.replaceSync(
    `* { ${probe}: no } ${queries.map((query) => `@container ${query} {`).join(" ")} ${selector} { ${probe}: yes } ${"}".repeat(queries.length)}`);
  try {
    doc.adoptedStyleSheets = [...before, sheet];
    const value = win.getComputedStyle(el).getPropertyValue(probe).trim();
    return value === "" ? null : value === "yes";
  } finally {
    doc.adoptedStyleSheets = before;
  }
}

// --- Text of CSS ---

/** The end of the string, the attribute selector or the escape that starts at `i`, or `i` when none does. */
function skipLiteral(text: string, i: number): number {
  const c = text[i];
  if (c === "\\") return Math.min(i + 2, text.length);
  if (c === "[") return closing(text, i) + 1;
  if (c !== '"' && c !== "'") return i;
  let end = i + 1;
  while (end < text.length && text[end] !== c) end += text[end] === "\\" ? 2 : 1;
  return Math.min(end + 1, text.length);
}

/** The position of the bracket that closes the one at `i`. */
function closing(text: string, i: number): number {
  let depth = 0;
  for (let at = i; at < text.length; at++) {
    const c = text[at]!;
    if (c === "(" || c === "[") depth++;
    else if (c === ")" || c === "]") {
      if (--depth === 0) return at;
    } else if (c !== "[") {
      const end = skipLiteral(text, at);
      if (end > at) at = end - 1;
    }
  }
  return text.length - 1;
}

function splitTopLevel(text: string, separator: string): string[] {
  const parts: string[] = [];
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    if (text[i] === "(") i = closing(text, i);
    else if (text[i] === separator) {
      parts.push(text.slice(start, i));
      start = i + 1;
    } else {
      const end = skipLiteral(text, i);
      if (end > i) i = end - 1;
    }
  }
  parts.push(text.slice(start));
  return parts.map((part) => part.trim()).filter(Boolean);
}

function mapOutsideStrings(text: string, map: (c: string) => string): string {
  let out = "";
  for (let i = 0; i < text.length; i++) {
    const end = skipLiteral(text, i);
    if (end > i) {
      out += text.slice(i, end);
      i = end - 1;
    } else out += map(text[i]!);
  }
  return out;
}
