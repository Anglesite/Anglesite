/**
 * The script behind `Tabs.astro` (#2219): turns each `[data-tabs]` set of `Tab` panels into a row
 * of tabs following the ARIA tabs pattern (https://www.w3.org/WAI/ARIA/apg/patterns/tabs/).
 * Left/Right move between tabs and select them (flipped on a right-to-left page), Home/End jump to
 * the first and last, and only the selected tab is in the Tab order. Up/Down are left to scroll the
 * page, as the pattern says for a horizontal row, and any key with a modifier is left alone, so
 * Alt+Left and Cmd+Left still go Back. A link to something inside a panel selects that panel.
 *
 * It lives here rather than inline in the component so its behaviour can be tested against a DOM
 * (`content-blocks.dom.spec.ts`). It takes the document it works on, rather than reaching for the
 * globals, for the same reason.
 */

interface TabSet {
  panels: HTMLElement[];
  select: (index: number, focus: boolean) => void;
}

let nextId = 0;

function enhance(root: HTMLElement, sets: TabSet[]): void {
  const doc = root.ownerDocument;
  const view = doc.defaultView!;
  const panels = [...root.children].filter(
    (child): child is HTMLElement => child instanceof view.HTMLElement && child.classList.contains("tab-panel"),
  );
  if (panels.length === 0) return;
  root.dataset.tabsEnhanced = "";
  const prefix = `tabs-${++nextId}`;

  const tablist = doc.createElement("div");
  tablist.className = "tabs-list";
  tablist.setAttribute("role", "tablist");
  if (root.dataset.tabsLabel) tablist.setAttribute("aria-label", root.dataset.tabsLabel);

  const tabs = panels.map((panel, index) => {
    const tab = doc.createElement("button");
    tab.type = "button";
    tab.className = "tabs-tab";
    tab.id = `${prefix}-tab-${index}`;
    tab.setAttribute("role", "tab");
    tab.setAttribute("aria-controls", panel.id || (panel.id = `${prefix}-panel-${index}`));
    // A Tab not yet named has no data-tab-label; number it, so a row of new tabs doesn't read
    // "Tab, Tab, Tab".
    tab.textContent = panel.dataset.tabLabel ?? `Tab ${index + 1}`;
    panel.setAttribute("role", "tabpanel");
    panel.setAttribute("aria-labelledby", tab.id);
    // The APG tabs pattern: Tab moves from the tab row into the panel, so a panel with nothing
    // focusable in it takes focus itself. (Hidden panels can't, so only the selected one does.)
    panel.tabIndex = 0;
    panel.removeAttribute("aria-label");
    tablist.appendChild(tab);
    return tab;
  });

  const select = (index: number, focus: boolean): void => {
    tabs.forEach((tab, i) => {
      const selected = i === index;
      tab.setAttribute("aria-selected", String(selected));
      tab.tabIndex = selected ? 0 : -1;
      panels[i].hidden = !selected;
    });
    if (focus) tabs[index].focus();
  };

  tablist.addEventListener("click", (event) => {
    const index = tabs.indexOf((event.target as Element).closest?.(".tabs-tab") as HTMLButtonElement);
    if (index !== -1) select(index, false);
  });
  tablist.addEventListener("keydown", (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    const current = tabs.indexOf(doc.activeElement as HTMLButtonElement);
    if (current === -1) return;
    const last = tabs.length - 1;
    const next = current === last ? 0 : current + 1;
    const previous = current === 0 ? last : current - 1;
    const rtl = view.getComputedStyle(tablist).direction === "rtl";
    const target = {
      ArrowRight: rtl ? previous : next,
      ArrowLeft: rtl ? next : previous,
      Home: 0,
      End: last,
    }[event.key];
    if (target === undefined) return;
    event.preventDefault();
    select(target, true);
  });

  root.insertBefore(tablist, root.firstChild);
  select(0, false);
  sets.push({ panels, select });
}

/** Enhances every not-yet-enhanced tab set in `doc`, and keeps links into hidden panels working. */
export function enhanceTabs(doc: Document): void {
  const view = doc.defaultView!;
  /** Every set enhanced here, so a link into a hidden panel can find the set that holds it. */
  const sets: TabSet[] = [];
  for (const root of doc.querySelectorAll<HTMLElement>("[data-tabs]:not([data-tabs-enhanced])")) {
    enhance(root, sets);
  }

  /** Selects the panel holding the URL fragment's target, so a link into it lands somewhere. */
  const revealHashTarget = (): void => {
    let id: string;
    try {
      id = decodeURIComponent(view.location.hash.slice(1));
    } catch {
      return;
    }
    const target = id && doc.getElementById(id);
    if (!target) return;
    for (const { panels, select } of sets) {
      const index = panels.findIndex((panel) => panel.contains(target));
      if (index === -1 || !panels[index].hidden) continue;
      select(index, false);
      target.scrollIntoView();
    }
  };

  revealHashTarget();
  view.addEventListener("hashchange", revealHashTarget);
}
