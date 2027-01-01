/**
 * The rules that WCAG 2.2 added to 2.1 at levels A and AA (https://www.w3.org/TR/WCAG22/#new-features-in-wcag-2-2),
 * as far as a built page can show them without a browser.
 *
 * None of these checks proves that a page follows its rule: each looks for a known way to break it.
 * So `HAND_CHECKS` names, for every rule, what this looks at and what a person must still try, and
 * the report prints that list. A new check here must not make the list say "passed".
 *
 * A finding is a warning where the check works out a size or an order, because a script or a font
 * can change either. When something isn't known, it says nothing.
 */
import { Cascade, parsePage, Stylesheet, walk, type CascadeNode, type Viewport } from "./css-cascade.ts";

export interface Wcag22Finding {
  rule: string;
  /** The number of the rule in WCAG 2.2. */
  criterion: string;
  severity: "error" | "warning";
  message: string;
}

export interface HandCheck {
  criterion: string;
  name: string;
  /** What the script looks at; `null` when it looks at nothing. */
  script: string | null;
  /** What a person must try. */
  person: string;
}

/** The app shows the same list (`handChecks` of `A11yAuditRunner`, whose test compares them). */
export const HAND_CHECKS: readonly HandCheck[] = [
  {
    criterion: "2.4.11",
    name: "Focus is not hidden",
    script: "Bars that stay in place while the page scrolls.",
    person: "Press Tab through each page. The link or field that you are on must never be fully behind a bar or a banner.",
  },
  {
    criterion: "2.5.7",
    name: "No need to drag",
    script: "Parts that are marked as draggable.",
    person: "If you can drag something, such as a slider or a map, a simple press must do the same.",
  },
  {
    criterion: "2.5.8",
    name: "Large enough to press",
    script: "The sizes that the stylesheets give to links and buttons.",
    person: "On a phone, press each small link and button. It must be easy to press the correct one.",
  },
  {
    criterion: "3.2.6",
    name: "Help in the same place",
    script: "The order of contact links around the main part of each page.",
    person: "If your pages have a phone number, a contact link or a chat, it must be in the same place on each page.",
  },
  {
    criterion: "3.3.7",
    name: "Ask only once",
    script: "Forms that ask for the same address twice.",
    person: "If a form has more than one step, it must not ask again for something the visitor already gave.",
  },
  {
    criterion: "3.3.8",
    name: "Sign-in without a memory test",
    script: "Password fields that block a password manager.",
    person: "Sign in with a password manager and by paste. Both must work, and there must be no puzzle.",
  },
];

/** WCAG 2.2 asks for 24 by 24 CSS pixels, or that much space (2.5.8). */
export const MINIMUM_TARGET = 24;

const PHONE: Viewport = { width: 390, height: 844, touch: true };
const DESKTOP: Viewport = { width: 1280, height: 800, touch: false };

// ---------------------------------------------------------------------------
// Reading the page
// ---------------------------------------------------------------------------

/** Inputs whose size is the browser's own, which the rule leaves out, until the page draws them. */
const BROWSER_DRAWN = new Set(["checkbox", "radio", "range", "color", "file"]);

function isTarget(node: CascadeNode): boolean {
  const { tag, attributes } = node;
  if (tag === "a") return attributes.has("href");
  if (tag === "input") return attributes.get("type")?.toLowerCase() !== "hidden";
  if (tag === "button" || tag === "select" || tag === "textarea" || tag === "summary") return true;
  return /^(?:button|link|tab|checkbox|radio|switch|menuitem)$/.test(attributes.get("role") ?? "");
}

const targetsIn = (node: CascadeNode) => [...walk(node)].filter(isTarget);

const HIDDEN_TEXT = /^(?:script|style|template|noscript)$/;

/** What a visitor can read in `node`. */
function textOf(node: CascadeNode): string {
  if (HIDDEN_TEXT.test(node.tag)) return "";
  return [node.ownText, ...node.children.map(textOf)].join(" ").replace(/\s+/g, " ").trim();
}

/** The name of a target for a message. */
function nameOf(node: CascadeNode): string {
  const image = [...walk(node)].find(({ tag, attributes }) => tag === "img" && attributes.get("alt"));
  const text = node.attributes.get("aria-label") || textOf(node) || image?.attributes.get("alt")
    || node.attributes.get("title") || node.attributes.get("value") || node.attributes.get("name") || "";
  const short = text.trim().slice(0, 40).trim();
  return short ? `“${short}”` : node.tag === "a" ? "A link with no text" : "A control with no name";
}

const ancestors = function* (node: CascadeNode): Generator<CascadeNode> {
  for (let at = node.parent; at; at = at.parent) yield at;
};

// ---------------------------------------------------------------------------
// 2.5.8 Target Size (Minimum)
// ---------------------------------------------------------------------------

/** Big enough, or not known. */
const ENOUGH = Number.POSITIVE_INFINITY;
/** Elements whose size comes from a file or from the browser. */
const REPLACED = /^(?:img|picture|svg|video|audio|canvas|iframe|object|embed|meter|progress)$/;

/** The sizes that the stylesheets give, in one window. Each is a low estimate, or `ENOUGH`. */
class Sizes {
  constructor(private readonly cascade: Cascade) {}

  private px(node: CascadeNode, ...properties: string[]): number {
    return properties.reduce((sum, property) => sum + (this.cascade.isUnknown(node, property) ? ENOUGH : this.cascade.length(node, property) ?? 0), 0);
  }

  display(node: CascadeNode): string {
    return this.cascade.value(node, "display") ?? "inline";
  }

  isShown(node: CascadeNode): boolean {
    return [node, ...ancestors(node)].every((each) => this.display(each) !== "none" && this.cascade.value(each, "visibility") !== "hidden");
  }

  /** Whether `node` is out of the line of its neighbors. */
  isPlaced(node: CascadeNode): boolean {
    return /^(?:absolute|fixed)$/.test(this.cascade.value(node, "position") ?? "") || /^(?:left|right)$/.test(this.cascade.value(node, "float") ?? "");
  }

  isInline(node: CascadeNode): boolean {
    return this.display(node) === "inline";
  }

  private edges(node: CascadeNode, sides: ["top", "bottom"] | ["left", "right"]): number {
    return this.px(node, ...sides.flatMap((side) => [`padding-${side}`, `border-${side}-width`]));
  }

  private bounded(node: CascadeNode, axis: "width" | "height", content: () => number): number {
    const sides: ["top", "bottom"] | ["left", "right"] = axis === "height" ? ["top", "bottom"] : ["left", "right"];
    const isBorderBox = this.cascade.value(node, "box-sizing") === "border-box" || node.tag === "button";
    const outside = this.edges(node, sides);
    const box = (length: number) => (isBorderBox ? Math.max(length, outside) : length + outside);
    const size = (property: string) => {
      const value = this.cascade.value(node, property);
      if (value === undefined || /^(?:auto|none|normal|fit-content|min-content|max-content)$/.test(value)) return undefined;
      return this.cascade.length(node, property) ?? ENOUGH;
    };
    const fixed = size(axis);
    const minimum = size(`min-${axis}`);
    return Math.max(fixed !== undefined ? box(fixed) : content() + outside, minimum !== undefined ? box(minimum) : 0);
  }

  /** The height of the box of `node`, without its margins. */
  height(node: CascadeNode): number {
    if (this.display(node) === "none" || this.isPlaced(node)) return 0;
    if (REPLACED.test(node.tag)) return this.replaced(node, "height");
    if (this.isInline(node)) {
      // The box of inline text is as high as its font, whatever the line height is.
      return Math.max(this.cascade.style(node).fontSize * 1.2 + this.edges(node, ["top", "bottom"]), ...node.children.map((child) => this.height(child)));
    }
    return this.bounded(node, "height", () => (node.tag === "textarea" ? ENOUGH : this.contentHeight(node)));
  }

  private contentHeight(node: CascadeNode): number {
    const children = node.children.filter((child) => this.display(child) !== "none" && !HIDDEN_TEXT.test(child.tag) && !this.isPlaced(child));
    const line = node.ownText.trim() !== "" || /^(?:input|select|button)$/.test(node.tag) ? this.cascade.style(node).lineHeight : 0;
    const flow = this.flow(node);
    const heights = children.map((child) => (flow === "line" && this.isInline(child) ? this.lineOf(child) : this.outerHeight(child)));
    if (flow === "column") {
      const gap = this.px(node, "row-gap");
      return line + heights.reduce((sum, height) => sum + height, 0) + gap * Math.max(0, heights.length - 1);
    }
    const strut = flow === "line" && children.length > 0 ? this.cascade.style(node).lineHeight : 0;
    return Math.max(line, strut, ...heights, 0);
  }

  /** The height of the line that an inline element is in. */
  private lineOf(node: CascadeNode): number {
    return Math.max(this.cascade.style(node).lineHeight, ...node.children.map((child) => (this.isInline(child) ? this.lineOf(child) : this.outerHeight(child))));
  }

  outerHeight(node: CascadeNode): number {
    return this.height(node) + this.px(node, "margin-top", "margin-bottom");
  }

  /** The width of the box of `node`: `ENOUGH` for one that fills its row. */
  width(node: CascadeNode, isShrunk: boolean): number {
    if (REPLACED.test(node.tag)) return this.replaced(node, "width");
    if (/^(?:input|select|textarea)$/.test(node.tag) && this.cascade.value(node, "width") === undefined) return ENOUGH;
    const isWide = !isShrunk && !/^inline/.test(this.display(node));
    return this.bounded(node, "width", () => {
      if (isWide) return ENOUGH;
      const text = node.ownText.replace(/\s+/g, " ").trim().length * this.cascade.style(node).fontSize * 0.65;
      return text + node.children.filter((child) => this.display(child) !== "none" && !this.isPlaced(child)).reduce((sum, child) => sum + this.width(child, true) + this.px(child, "margin-left", "margin-right"), 0);
    });
  }

  private replaced(node: CascadeNode, axis: "width" | "height"): number {
    const value = this.cascade.value(node, axis);
    const length = this.cascade.length(node, axis);
    if (length !== undefined) return length;
    const attribute = value === undefined ? Number.parseFloat(node.attributes.get(axis) ?? "") : Number.NaN;
    return Number.isFinite(attribute) ? attribute : ENOUGH;
  }

  /** How `node` places what is in it: in a row that can wrap, in a column, or in a line of text. */
  flow(node: CascadeNode): "row" | "wrapped row" | "column" | "line" | "grid" {
    const display = this.display(node);
    if (/flex/.test(display)) {
      if (/column/.test(this.cascade.value(node, "flex-direction") ?? "")) return "column";
      return /^wrap/.test(this.cascade.value(node, "flex-wrap") ?? "") ? "wrapped row" : "row";
    }
    if (/grid/.test(display)) {
      return this.cascade.value(node, "grid-template-columns") === undefined && this.cascade.value(node, "grid-auto-flow") === undefined ? "column" : "grid";
    }
    const shown = node.children.filter((child) => this.display(child) !== "none");
    return shown.length > 0 && shown.every((child) => !/^inline/.test(this.display(child))) ? "column" : "line";
  }

  gap(node: CascadeNode, axis: "row" | "column"): number {
    return this.px(node, `${axis}-gap`);
  }

  lineHeight(node: CascadeNode): number {
    return this.cascade.style(node).lineHeight;
  }

  margins(node: CascadeNode, ...sides: string[]): number {
    return this.px(node, ...sides.map((side) => `margin-${side}`));
  }

  isBrowserDrawn(node: CascadeNode): boolean {
    return node.tag === "input" && BROWSER_DRAWN.has(node.attributes.get("type")?.toLowerCase() ?? "")
      && this.cascade.value(node, "appearance") !== "none"
      && this.cascade.length(node, "width") === undefined && this.cascade.length(node, "height") === undefined;
  }
}

/** One target among its neighbors: the child of `row` that holds it, and nothing else to read. */
interface Item {
  target: CascadeNode;
  box: CascadeNode;
}

/** `box` without its target has no words, so the distance to the next target can be worked out. */
function asItem(box: CascadeNode): Item | null {
  const targets = targetsIn(box);
  if (targets.length !== 1) return null;
  const [target] = targets;
  const words = textOf(box).replace(textOf(target), "");
  return /[\p{L}\p{N}]/u.test(words) || [...walk(box)].some((each) => REPLACED.test(each.tag) && ![...ancestors(each)].includes(target)) ? null : { target, box };
}

/**
 * Whether two neighbors are too close, along the axis they are placed on. Each has the size of its
 * target and of the box around it. A target smaller than 24 pixels needs a circle of 24 pixels
 * around its center that reaches no other target and no other small target's circle.
 */
export function isTooClose(a: { target: number; box: number }, b: { target: number; box: number }, gap: number): boolean {
  const between = a.box / 2 + gap + b.box / 2;
  const half = MINIMUM_TARGET / 2;
  const small = [a, b].filter(({ target }) => target < MINIMUM_TARGET);
  if (small.length === 0) return false;
  if (small.length === 2) return between < MINIMUM_TARGET;
  const large = a.target >= MINIMUM_TARGET ? a : b;
  return Number.isFinite(large.target) && between - large.target / 2 < half;
}

function targetSizeFindings(page: CascadeNode, sheet: Stylesheet): Wcag22Finding[] {
  const found = new Map<CascadeNode, { names: string[]; size: number; side: string; where: string }>();
  for (const [view, where] of [[DESKTOP, ""], [PHONE, " on a phone"]] as const) {
    const sizes = new Sizes(new Cascade(sheet, view));
    for (const row of walk(page)) {
      if (found.has(row) || row.children.length < 2 || !sizes.isShown(row)) continue;
      // A link in a sentence is as high as its line, which the rule allows.
      const flow = sizes.flow(row);
      if (flow === "grid" || (flow === "line" && /[\p{L}\p{N}]/u.test(row.ownText))) continue;
      const items = row.children
        .filter((child) => sizes.display(child) !== "none" && !sizes.isPlaced(child) && !HIDDEN_TEXT.test(child.tag))
        .map((child) => asItem(child));
      const isPair = (i: number) => items[i] && items[i + 1]
        && ![items[i]!, items[i + 1]!].some(({ target }) => sizes.isBrowserDrawn(target) || !sizes.isShown(target) || target.attributes.has("disabled"));
      const small = new Map<CascadeNode, { size: number; side: string }>();
      const note = (item: Item, size: number, side: string) => {
        if (size < MINIMUM_TARGET) small.set(item.target, { size, side });
      };
      const heightOf = ({ target, box }: Item) => ({ target: sizes.height(target), box: flow === "line" && sizes.isInline(box) ? sizes.lineHeight(row) : Math.max(sizes.height(box), sizes.height(target)) });
      const widthOf = ({ target, box }: Item) => {
        const isShrunk = flow !== "column";
        return { target: sizes.width(target, isShrunk || target !== box && !/^(?:block|grid|flex|list-item)$/.test(sizes.display(target))), box: Math.max(sizes.width(box, isShrunk), sizes.width(target, isShrunk)) };
      };
      for (let i = 0; i + 1 < items.length; i += 1) {
        if (!isPair(i)) continue;
        const [a, b] = [items[i]!, items[i + 1]!];
        if (flow === "column") {
          const [first, second] = [heightOf(a), heightOf(b)];
          const gap = sizes.gap(row, "row") + Math.max(sizes.margins(a.box, "bottom"), sizes.margins(b.box, "top"));
          if (isTooClose(first, second, gap)) {
            note(a, first.target, "high");
            note(b, second.target, "high");
          }
        } else {
          const [first, second] = [widthOf(a), widthOf(b)];
          const space = flow === "line" ? sizes.lineHeight(row) * 0.15 : sizes.gap(row, "column");
          if (isTooClose(first, second, space + sizes.margins(a.box, "right") + sizes.margins(b.box, "left"))) {
            note(a, first.target, "wide");
            note(b, second.target, "wide");
          }
        }
      }
      // A row with more than fits goes on to the next line, and then the items are above each other.
      const line = items.filter((item) => item !== null);
      if ((flow === "wrapped row" || flow === "line") && line.length > 2 && line.length === items.length) {
        const gap = flow === "line" ? 0 : sizes.gap(row, "row");
        const least = line.reduce((sum, { target }) => sum + textOf(target).length * 0.4 * sizes.lineHeight(target) / 1.6, 0);
        if (least > view.width) {
          for (const [i, item] of line.entries()) {
            const other = line[i + 1] ?? line[i - 1];
            if (isTooClose(heightOf(item), heightOf(other), gap + sizes.margins(item.box, "top", "bottom"))) note(item, heightOf(item).target, "high");
          }
        }
      }
      if (small.size === 0) continue;
      const [{ size, side }] = small.values();
      found.set(row, { names: [...small.keys()].map(nameOf), size, side, where });
    }
  }
  return [...found.values()].map(({ names, size, side, where }) => {
    const shown = names.slice(0, 3).join(", ") + (names.length > 3 ? ` and ${names.length - 3} more` : "");
    return {
      rule: "target-size",
      criterion: "2.5.8",
      severity: "warning" as const,
      message: `${shown}: about ${Math.round(size)} pixels ${side}${where}, with another link or button close by. `
        + `A finger can press the wrong one. WCAG 2.2 asks for ${MINIMUM_TARGET} by ${MINIMUM_TARGET} pixels, or that much space.`,
    };
  });
}

// ---------------------------------------------------------------------------
// 2.4.11 Focus Not Obscured (Minimum)
// ---------------------------------------------------------------------------

/** Whether `node` is beside the page's text and not over it, such as a menu in its own column. */
function isInSideColumn(node: CascadeNode, sizes: Sizes, cascade: Cascade): boolean {
  let at = node;
  for (const around of ancestors(node)) {
    const columns = cascade.value(around, "grid-template-columns");
    if (/grid/.test(sizes.display(around)) && columns !== undefined && columns !== "none") return true;
    if (/row/.test(sizes.flow(around)) && around.children.some((each) => each !== at && targetsIn(each).length + textOf(each).length > 0)) return true;
    at = around;
  }
  return false;
}

/** Content that takes the focus into itself, or that a visitor opens and closes. */
const OPENED = ({ tag, attributes }: CascadeNode) =>
  tag === "dialog" || attributes.has("popover") || /^(?:alert)?dialog$/.test(attributes.get("role") ?? "");

/** A link that is off the window until it has the focus itself, such as "Skip to content". */
function isSkipLink(node: CascadeNode): boolean {
  const targets = targetsIn(node);
  return targets.length === 1 && (targets[0].attributes.get("href") ?? "").startsWith("#") && textOf(node) === textOf(targets[0]);
}

function focusFindings(page: CascadeNode, sheet: Stylesheet): Wcag22Finding[] {
  const found = new Map<string, Wcag22Finding>();
  for (const view of [DESKTOP, PHONE]) {
    const asBuilt = new Cascade(sheet, view);
    for (const node of walk(page)) {
      if (!/^fixed$|sticky$/.test(asBuilt.value(node, "position") ?? "")) continue;
      if (isSkipLink(node) || node.tag === "th" || node.tag === "thead" || OPENED(node) || [...ancestors(node)].some(OPENED) || [...walk(node)].some(OPENED)) continue;
      // A script shows a banner that the page holds hidden, so look at the page as it is then.
      const hidden = node.attributes.get("hidden");
      node.attributes.delete("hidden");
      const cascade = new Cascade(sheet, view);
      const sizes = new Sizes(cascade);
      const position = cascade.value(node, "position") ?? "";
      const isSet = (side: string) => !["auto", undefined].includes(cascade.value(node, side));
      const sides = ["top", "bottom"].filter(isSet);
      const isBar = (position === "fixed" || /sticky$/.test(position)) && sides.length === 1 && sizes.isShown(node)
        && (textOf(node) !== "" || targetsIn(node).length > 0)
        && !(cascade.length(node, "z-index")! < 0)
        && !(/sticky$/.test(position) && ([...ancestors(node)].some((each) => /auto|scroll|hidden/.test(cascade.value(each, "overflow-y") ?? "")) || isInSideColumn(node, sizes, cascade)));
      const side = sides[0];
      // Room that is set but not known is room. So is a margin on the links and fields themselves.
      const hasRoom = (each: CascadeNode, property: string) => cascade.isUnknown(each, property) || (cascade.length(each, property) ?? 0) > 0;
      const isFaulty = isBar && !((cascade.length(node, side) ?? 0) < 0) && !hasRoom(page, `scroll-padding-${side}`)
        && !targetsIn(page).some((target) => target !== node && ![...ancestors(target)].includes(node) && hasRoom(target, `scroll-margin-${side}`));
      if (hidden !== undefined) node.attributes.set("hidden", hidden);
      if (!isFaulty) continue;
      const name = node.attributes.get("id") ? `#${node.attributes.get("id")}` : node.classes.size > 0 ? `.${[...node.classes][0]}` : `<${node.tag}>`;
      const edge = side === "top" ? "top" : "bottom";
      found.set(`${name} ${edge}`, {
        rule: "focus-not-obscured",
        criterion: "2.4.11",
        severity: "warning",
        message: `${name} stays at the ${edge} of the window while the page scrolls. It can hide the link or field that a visitor reaches with the Tab key.`,
      });
    }
  }
  return [...found.values()];
}

// ---------------------------------------------------------------------------
// 2.5.7 Dragging Movements, 3.3.7 Redundant Entry, 3.3.8 Accessible Authentication (Minimum)
// ---------------------------------------------------------------------------

function markupFindings(page: CascadeNode): Wcag22Finding[] {
  const findings: Wcag22Finding[] = [];
  const all = [...walk(page)];
  const draggable = all.filter(({ attributes }) => attributes.get("draggable")?.toLowerCase() === "true");
  if (draggable.length > 0) {
    findings.push({
      rule: "dragging-movements",
      criterion: "2.5.7",
      severity: "warning",
      message: `${nameOf(draggable[0])} can be dragged. Some visitors can't drag, so a press must do the same.`,
    });
  }
  for (const form of all.filter(({ tag }) => tag === "form")) {
    const fields = [...walk(form)].filter(({ tag, attributes }) => tag === "input" && !/^(?:hidden|submit|button|radio|checkbox)$/.test(attributes.get("type") ?? ""));
    const emails = fields.filter(({ attributes }) => attributes.get("type") === "email");
    const purposes = fields.map(({ attributes }) => attributes.get("autocomplete")?.trim().toLowerCase() ?? "")
      .filter((purpose) => purpose !== "" && !/^(?:on|off|new-password|one-time-code)$/.test(purpose));
    // `billing email` and `shipping email` are two different things, so the whole value counts.
    if (new Set(purposes).size < purposes.length || (emails.length > 1 && emails.some(({ attributes }) => /confirm|repeat|again|verify/i.test(`${attributes.get("name")} ${attributes.get("id")}`)))) {
      findings.push({
        rule: "redundant-entry",
        criterion: "3.3.7",
        severity: "warning",
        message: "A form asks for the same thing twice, such as an email address and the same address again.",
      });
    }
  }
  for (const field of all.filter(({ tag, attributes }) => tag === "input" && attributes.get("type")?.toLowerCase() === "password")) {
    const purpose = field.attributes.get("autocomplete")?.toLowerCase() ?? "";
    if (/return\s+false|preventdefault/i.test(field.attributes.get("onpaste") ?? "")) {
      findings.push({
        rule: "accessible-authentication",
        criterion: "3.3.8",
        severity: "error",
        message: `The password field ${nameOf(field)} doesn't accept a pasted password, so a visitor must remember it and type it.`,
      });
    } else if (!/(?:current|new)-password/.test(purpose)) {
      findings.push({
        rule: "accessible-authentication",
        criterion: "3.3.8",
        severity: "warning",
        message: `The password field ${nameOf(field)} doesn't say what it is for, so a password manager may not fill it in.`,
      });
    }
  }
  return findings;
}

// ---------------------------------------------------------------------------
// 3.2.6 Consistent Help
// ---------------------------------------------------------------------------

const HELP_PAGE = /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?(?:contact(?:-us)?|help|support|faq)\/?$/i;

type Place = "before" | "after";

/** The help that a page has around its main part, each with the places it is in. */
function helpOf(page: CascadeNode): Map<string, Set<Place>> {
  const help = new Map<string, Set<Place>>();
  let isAfterMain = false;
  const visit = (node: CascadeNode) => {
    if (node.tag === "main" || node.attributes.get("role") === "main") {
      isAfterMain = true;
      return;
    }
    const href = node.tag === "a" ? node.attributes.get("href") ?? "" : "";
    if (/^(?:tel|mailto|sms):[^?]/i.test(href) || HELP_PAGE.test(href.split(/[?#]/)[0])) {
      help.set(href, (help.get(href) ?? new Set()).add(isAfterMain ? "after" : "before"));
    }
    node.children.forEach(visit);
  };
  visit(page);
  // A page without a main part gives no order to compare.
  return isAfterMain ? help : new Map();
}

// ---------------------------------------------------------------------------
// A whole site
// ---------------------------------------------------------------------------

/** Looks at the pages of a site one by one, and keeps only what the findings need. */
export class Wcag22Scan {
  private readonly sheets = new Map<string, Stylesheet>();
  /** Each finding once, with the first page it is on and all its pages. */
  private readonly found = new Map<string, { finding: Wcag22Finding; page: string; pages: Set<string> }>();
  private readonly help = new Map<string, { page: string; places: Set<Place> }>();

  /** `css` is all that the page loads. */
  add(path: string, html: string, css: string): void {
    const page = parsePage(html);
    if (!page) return;
    let sheet = this.sheets.get(css);
    if (!sheet) this.sheets.set(css, (sheet = new Stylesheet(css)));
    for (const finding of [...focusFindings(page, sheet), ...targetSizeFindings(page, sheet), ...markupFindings(page), ...this.helpFindings(path, page)]) {
      const known = this.found.get(finding.message);
      if (known) known.pages.add(path);
      else this.found.set(finding.message, { finding, page: path, pages: new Set([path]) });
    }
  }

  /** Help that has no place in common with the first page that has it. */
  private helpFindings(path: string, page: CascadeNode): Wcag22Finding[] {
    const findings: Wcag22Finding[] = [];
    for (const [href, places] of helpOf(page)) {
      const first = this.help.get(href);
      if (!first) this.help.set(href, { page: path, places });
      else if (![...places].some((place) => first.places.has(place))) {
        findings.push({
          rule: "consistent-help",
          criterion: "3.2.6",
          severity: "warning",
          message: `The contact link to ${href.replace(/^(?:tel|mailto|sms):/i, "")} is ${[...places][0]} the main part of this page, but ${[...first.places][0]} it on ${first.page}. `
            + "Visitors look for help in the same place on each page.",
        });
      }
    }
    return findings;
  }

  /** What was found. A part of every page, such as the menu, is one finding and not hundreds. */
  findings(): (Wcag22Finding & { page: string })[] {
    return [...this.found.values()].map(({ finding, page, pages }) => ({
      ...finding,
      page,
      message: pages.size === 1 ? finding.message : `${finding.message} (Also on ${pages.size - 1} other page${pages.size === 2 ? "" : "s"}.)`,
    }));
  }
}
