import { describe, it, expect, afterEach, vi } from "vitest";
import { readFileSync } from "node:fs";
import { Window } from "happy-dom";
import { experimental_AstroContainer as AstroContainer } from "astro/container";
import { enhanceTabs } from "./tabs-enhance";
import { enhanceGalleries } from "./gallery-enhance";
import { enhanceEmbeds, FRAME_SANDBOX } from "./embed-frame-enhance";
import { enhanceForms } from "./form-enhance";

// Behaviour of the scripted content blocks (#2219, #2944), in a DOM (happy-dom): the markup each
// component renders, enhanced by the same module its `<script>` runs (content-blocks.spec.ts checks
// that wiring). The keyboard and dialog rules here were checked only by hand before.
//
// happy-dom doesn't apply the browser's built-in stylesheet, so a `dir="rtl"` attribute doesn't
// set `direction`; the right-to-left cases set it with a style instead. Escape closing a modal
// dialog is the browser's own behaviour and isn't tested here.

type Page = { window: Window; document: Document };
const open: Window[] = [];

afterEach(async () => {
  await Promise.all(open.splice(0).map((window) => window.happyDOM.close()));
});

/** A page at https://site.test/ whose body is `html`. Navigation is off, so a link the scripts
 *  leave to the browser can't load anything. */
function page(html: string, hash = ""): Page {
  const window = new Window({
    url: `https://site.test/page${hash}`,
    settings: { navigation: { disableMainFrameNavigation: true, disableChildFrameNavigation: true, disableChildPageNavigation: true } },
  });
  open.push(window);
  const document = window.document as unknown as Document;
  document.body.innerHTML = html;
  return { window, document };
}

async function render(name: string, props: Record<string, unknown>, body = ""): Promise<string> {
  const container = await AstroContainer.create();
  const mod = await import(/* @vite-ignore */ `../components/${name}.astro`);
  return container.renderToString(mod.default, { props, slots: { default: body } });
}

function key(target: Element, key: string, init: { altKey?: boolean; ctrlKey?: boolean; metaKey?: boolean; shiftKey?: boolean } = {}): KeyboardEvent {
  const view = target.ownerDocument.defaultView!;
  const event = new view.KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init });
  target.dispatchEvent(event);
  return event;
}

function click(target: Element, init: { button?: number; altKey?: boolean; ctrlKey?: boolean; metaKey?: boolean; shiftKey?: boolean } = {}): MouseEvent {
  const view = target.ownerDocument.defaultView!;
  const event = new view.MouseEvent("click", { bubbles: true, cancelable: true, ...init });
  target.dispatchEvent(event);
  return event;
}

describe("SiteForm, enhanced", () => {
  const markup = `<form id="form-a" action="/inbox" data-site-form data-too-many="Too many" data-invalid="Invalid" data-failed="Failed">
    <input name="answer-name" value="Noor">
    <fieldset data-require-one="Choose one or more.">
      <input type="checkbox" name="answer-help[]" value="Beds"><input type="checkbox" name="answer-help[]" value="Sale">
    </fieldset>
    <button type="submit">Send</button><p role="alert"></p>
  </form><p id="form-a-sent" tabindex="-1">Thank you.</p>`;

  function setUp(answer: () => Promise<{ status: number }>, html = markup) {
    const { window, document } = page(html);
    const requests: [string, FormData][] = [];
    enhanceForms(document, (url, body) => {
      requests.push([url, body]);
      return answer();
    });
    const form = document.querySelector("form")!;
    const submit = async () => {
      form.dispatchEvent(new (window as unknown as { Event: typeof Event }).Event("submit", { bubbles: true, cancelable: true }));
      await new Promise((resolve) => setTimeout(resolve, 0));
    };
    return { window, document, form, submit, requests, problem: form.querySelector("[role=alert]")!, button: form.querySelector("button")! };
  }

  it("sends the form, then shows the thank-you line in its place", async () => {
    const { document, form, submit, requests } = setUp(async () => ({ status: 202 }));
    form.querySelectorAll<HTMLInputElement>("[type=checkbox]").forEach((box) => { box.checked = true; });
    await submit();
    expect(requests).toHaveLength(1);
    expect(requests[0][0]).toBe("/inbox");
    expect(requests[0][1].getAll("answer-help[]")).toEqual(["Beds", "Sale"]);
    expect(form.hidden).toBe(true);
    const sent = document.getElementById("form-a-sent")!;
    expect(sent.dataset.shown).toBe("");
    expect(document.activeElement).toBe(sent);
  });

  it("keeps the answers and says why they weren't sent", async () => {
    for (const [answer, message] of [
      [async () => ({ status: 429 }), "Too many"],
      [async () => ({ status: 400 }), "Invalid"],
      [async () => ({ status: 500 }), "Failed"],
      [async () => { throw new Error("offline"); }, "Failed"],
    ] as const) {
      const { form, submit, problem, button } = setUp(answer);
      await submit();
      expect(problem.textContent).toBe(message);
      expect(form.hidden).toBe(false);
      expect(button.disabled).toBe(false);
    }
  });

  it("waits for Turnstile, and asks for a new result after a try that failed", async () => {
    const checked = markup
      .replace("data-failed", 'data-unchecked="Wait" data-failed')
      .replace("<button", '<div class="cf-turnstile"></div><button');
    const { window, document, form, submit, requests, problem } = setUp(async () => ({ status: 403 }), checked);
    expect(document.head.querySelector("script")?.getAttribute("src")).toBe("https://challenges.cloudflare.com/turnstile/v0/api.js");
    const widget = form.querySelector(".cf-turnstile")!;
    const reset = vi.fn();
    Object.assign(window, { turnstile: { reset } });

    await submit();
    expect(requests).toHaveLength(0);
    expect(problem.textContent).toBe("Wait");

    widget.innerHTML = '<input type="hidden" name="cf-turnstile-response" value="token">';
    await submit();
    expect(requests).toHaveLength(1);
    expect(problem.textContent).toBe("Wait");
    expect(reset).toHaveBeenCalledWith(widget);
  });

  it("asks for at least one of several check boxes", () => {
    const { form } = setUp(async () => ({ status: 202 }));
    const [first, second] = form.querySelectorAll<HTMLInputElement>("[type=checkbox]");
    expect(first.validationMessage).toBe("Choose one or more.");
    second.checked = true;
    second.dispatchEvent(new (form.ownerDocument.defaultView as unknown as { Event: typeof Event }).Event("change", { bubbles: true }));
    expect(first.validationMessage).toBe("");
  });
});

describe("Tabs, enhanced", () => {
  async function tabsPage(options: { label?: string; names?: (string | undefined)[]; style?: string; hash?: string } = {}) {
    const names = options.names ?? ["Small", "Medium", "Large"];
    const panels = await Promise.all(
      names.map((label, i) => render("Tab", { label }, `<p id="body-${i}">Panel ${i}</p>`)),
    );
    const html = await render("Tabs", { label: options.label }, panels.join(""));
    const { window, document } = page(options.style ? `<div style="${options.style}">${html}</div>` : html, options.hash);
    // Records what the script scrolls to: this window's own prototype, so no other test sees it.
    const scrolled: string[] = [];
    window.HTMLElement.prototype.scrollIntoView = function (this: HTMLElement) {
      scrolled.push(this.id);
    };
    enhanceTabs(document);
    const tabs = [...document.querySelectorAll<HTMLButtonElement>("[role=tab]")];
    const panelEls = [...document.querySelectorAll<HTMLElement>("[role=tabpanel]")];
    const selected = () => tabs.findIndex((tab) => tab.getAttribute("aria-selected") === "true");
    return { window, document, tabs, panels: panelEls, selected, scrolled };
  }

  it("builds a labelled tab row wired to its panels, first tab selected", async () => {
    const { document, tabs, panels, selected } = await tabsPage({ label: "Sizes" });
    const list = document.querySelector("[role=tablist]")!;
    expect(list.getAttribute("aria-label")).toBe("Sizes");
    expect(tabs.map((tab) => tab.textContent)).toEqual(["Small", "Medium", "Large"]);
    tabs.forEach((tab, i) => {
      expect(tab.getAttribute("aria-controls")).toBe(panels[i].id);
      expect(panels[i].getAttribute("aria-labelledby")).toBe(tab.id);
      // The panel is named by its tab now, not by its own aria-label as well.
      expect(panels[i].hasAttribute("aria-label")).toBe(false);
    });
    expect(selected()).toBe(0);
    expect(tabs.map((tab) => tab.tabIndex)).toEqual([0, -1, -1]);
    expect(panels.map((panel) => panel.hidden)).toEqual([false, true, true]);
    expect(panels[0].tabIndex).toBe(0);
  });

  it("numbers tabs that aren't named yet", async () => {
    const { tabs } = await tabsPage({ names: [undefined, "Mac", undefined] });
    expect(tabs.map((tab) => tab.textContent)).toEqual(["Tab 1", "Mac", "Tab 3"]);
  });

  it("selects a tab on click, without moving focus", async () => {
    const { document, tabs, panels, selected } = await tabsPage();
    click(tabs[2]);
    expect(selected()).toBe(2);
    expect(panels.map((panel) => panel.hidden)).toEqual([true, true, false]);
    expect(document.activeElement).not.toBe(tabs[2]);
  });

  it("moves and selects with Left/Right, wrapping, and Home/End", async () => {
    const { document, tabs, selected } = await tabsPage();
    tabs[0].focus();
    const steps: [string, number][] = [["ArrowRight", 1], ["ArrowRight", 2], ["ArrowRight", 0], ["ArrowLeft", 2], ["Home", 0], ["End", 2]];
    for (const [name, expected] of steps) {
      const event = key(document.activeElement!, name);
      expect(event.defaultPrevented, name).toBe(true);
      expect(selected(), name).toBe(expected);
      expect(document.activeElement, name).toBe(tabs[expected]);
      expect(tabs[expected].tabIndex, name).toBe(0);
    }
  });

  it("flips Left/Right on a right-to-left page", async () => {
    const { document, tabs, selected } = await tabsPage({ style: "direction: rtl" });
    tabs[0].focus();
    key(document.activeElement!, "ArrowLeft");
    expect(selected()).toBe(1);
    key(document.activeElement!, "ArrowRight");
    expect(selected()).toBe(0);
  });

  it("leaves Up/Down and any key with a modifier to the browser (#2252 review)", async () => {
    const { document, tabs, selected } = await tabsPage();
    tabs[0].focus();
    for (const name of ["ArrowUp", "ArrowDown"]) {
      expect(key(tabs[0], name).defaultPrevented, name).toBe(false);
    }
    for (const modifier of ["altKey", "ctrlKey", "metaKey", "shiftKey"] as const) {
      // Alt+Left and Cmd+Left are Back.
      expect(key(tabs[0], "ArrowLeft", { [modifier]: true }).defaultPrevented, modifier).toBe(false);
      expect(key(tabs[0], "ArrowRight", { [modifier]: true }).defaultPrevented, modifier).toBe(false);
    }
    expect(selected()).toBe(0);
    expect(document.activeElement).toBe(tabs[0]);
  });

  it("shows the panel a link points into, on load and when the hash changes", async () => {
    // Selected, and scrolled to: the scroll is the part the visitor notices.
    const loaded = await tabsPage({ hash: "#body-2" });
    expect(loaded.selected()).toBe(2);
    expect(loaded.scrolled).toEqual(["body-2"]);

    const { window, selected, scrolled } = await tabsPage();
    expect(scrolled).toEqual([]);
    window.location.hash = "#body-1";
    await new Promise((resolve) => window.setTimeout(resolve, 0));
    expect(selected()).toBe(1);
    expect(scrolled).toEqual(["body-1"]);
  });

  it("enhances a set only once", async () => {
    const { document } = await tabsPage();
    enhanceTabs(document);
    expect(document.querySelectorAll("[role=tablist]").length).toBe(1);
    expect(document.querySelectorAll("[role=tab]").length).toBe(3);
  });
});

describe("Gallery, enhanced", () => {
  const PICTURES = [
    { src: "/images/a.jpg", alt: "Before", caption: "The old kitchen", width: 1200, height: 900 },
    { src: "/images/b.jpg", alt: "After" },
    { src: "/images/c.jpg", alt: "Detail", caption: "New tile" },
  ];

  async function galleryPage(pictures: Record<string, unknown>[] = PICTURES, style?: string) {
    const items = await Promise.all(pictures.map((props) => render("GalleryImage", props)));
    const html = await render("Gallery", { label: "Kitchen" }, items.join(""));
    const { window, document } = page(style ? `<div style="${style}">${html}</div>` : html);
    enhanceGalleries(document);
    const links = [...document.querySelectorAll<HTMLAnchorElement>(".gallery-link")];
    const dialog = () => document.querySelector<HTMLDialogElement>("dialog.gallery-dialog");
    const image = () => dialog()!.querySelector<HTMLImageElement>(".gallery-dialog-image")!;
    const button = (action: string) => dialog()!.querySelector<HTMLButtonElement>(`[data-action=${action}]`)!;
    return { window, document, links, dialog, image, button };
  }

  it("opens the picture in a modal view, focused on Close, named and captioned", async () => {
    const { document, links, dialog, image, button } = await galleryPage();
    const event = click(links[0]);
    expect(event.defaultPrevented).toBe(true);
    expect(dialog()!.open).toBe(true);
    expect(image().getAttribute("src")).toBe("https://site.test/images/a.jpg");
    expect(image().alt).toBe("Before");
    expect(dialog()!.getAttribute("aria-label")).toBe("Before");
    expect(dialog()!.querySelector(".gallery-dialog-caption")!.textContent).toBe("The old kitchen");
    expect(document.activeElement).toBe(button("close"));
    // The picture's shape is reserved from its width and height before it loads.
    expect(image().style.aspectRatio).toBe("1200 / 900");
  });

  it("steps through the pictures with the buttons and Left/Right, wrapping", async () => {
    const { links, dialog, image, button } = await galleryPage();
    click(links[0]);
    click(button("next"));
    expect(image().getAttribute("src")).toMatch(/b\.jpg$/);
    // No caption: the caption line is hidden, and no reserved shape is left over.
    expect(dialog()!.querySelector<HTMLElement>(".gallery-dialog-caption")!.hidden).toBe(true);
    expect(image().style.aspectRatio).toBe("");
    expect(key(dialog()!, "ArrowRight").defaultPrevented).toBe(true);
    expect(image().getAttribute("src")).toMatch(/c\.jpg$/);
    key(dialog()!, "ArrowRight");
    expect(image().getAttribute("src")).toMatch(/a\.jpg$/);
    click(button("previous"));
    expect(image().getAttribute("src")).toMatch(/c\.jpg$/);
    key(dialog()!, "ArrowLeft");
    expect(image().getAttribute("src")).toMatch(/b\.jpg$/);
  });

  it("shows the file the thumbnail loaded, so a WebP copy isn't downloaded beside its original", async () => {
    const { links, image, button } = await galleryPage();
    const thumbnail = links[0].querySelector("img")!;
    Object.defineProperty(thumbnail, "currentSrc", { value: "https://site.test/images/a.jpg.webp" });
    links[0].click();
    expect(image().getAttribute("src")).toBe("https://site.test/images/a.jpg.webp");
    // This one hasn't loaded yet, so the full-size link is used.
    button("next").click();
    expect(image().getAttribute("src")).toBe("https://site.test/images/b.jpg");
  });

  it("follows the gallery's own direction, though the view sits at the end of the page", async () => {
    // A right-to-left gallery on a left-to-right page: the view is appended to <body>, outside it.
    const { links, dialog, image, button } = await galleryPage(PICTURES, "direction: rtl");
    click(links[0]);
    expect(dialog()!.dir).toBe("rtl");
    key(dialog()!, "ArrowLeft");
    expect(image().getAttribute("src")).toMatch(/b\.jpg$/);
    key(dialog()!, "ArrowRight");
    expect(image().getAttribute("src")).toMatch(/a\.jpg$/);
    click(button("close"));

    const ltr = await galleryPage();
    ltr.links[0].click();
    expect(ltr.dialog()!.dir).toBe("ltr");
  });

  it("leaves keys with a modifier to the browser", async () => {
    const { links, dialog, image } = await galleryPage();
    click(links[0]);
    for (const modifier of ["altKey", "ctrlKey", "metaKey", "shiftKey"] as const) {
      expect(key(dialog()!, "ArrowRight", { [modifier]: true }).defaultPrevented, modifier).toBe(false);
    }
    expect(image().getAttribute("src")).toMatch(/a\.jpg$/);
  });

  it("leaves a middle click or a modified click to the browser", async () => {
    const { links, dialog } = await galleryPage();
    expect(click(links[0], { button: 1 }).defaultPrevented).toBe(false);
    for (const modifier of ["altKey", "ctrlKey", "metaKey", "shiftKey"] as const) {
      expect(click(links[0], { [modifier]: true }).defaultPrevented, modifier).toBe(false);
    }
    expect(dialog()?.open ?? false).toBe(false);
  });

  it("returns focus to the thumbnail of the picture last shown when it closes", async () => {
    const { window, document, links, dialog, button } = await galleryPage();
    click(links[0]);
    click(button("next"));
    click(button("close"));
    await new Promise((resolve) => window.setTimeout(resolve, 0));
    expect(dialog()!.open).toBe(false);
    expect(document.activeElement).toBe(links[1]);
  });

  it("closes on a click on the backdrop, not on the picture", async () => {
    const { window, links, dialog, image } = await galleryPage();
    click(links[0]);
    click(image());
    expect(dialog()!.open).toBe(true);
    click(dialog()!);
    await new Promise((resolve) => window.setTimeout(resolve, 0));
    expect(dialog()!.open).toBe(false);
  });

  it("keeps a missing alt missing, and names the view by its caption or position", async () => {
    const { links, dialog, image, button } = await galleryPage([
      { src: "/images/a.jpg", caption: "Front door" },
      { src: "/images/b.jpg" },
    ]);
    click(links[0]);
    expect(image().hasAttribute("alt")).toBe(false);
    expect(dialog()!.getAttribute("aria-label")).toBe("Front door");
    click(button("next"));
    expect(dialog()!.getAttribute("aria-label")).toBe("Picture 2 of 2");
  });

  it("hides Previous and Next for a single picture", async () => {
    const { links, button } = await galleryPage([PICTURES[0]]);
    click(links[0]);
    expect(button("previous").hidden).toBe(true);
    expect(button("next").hidden).toBe(true);
  });

  it("does not stack handlers when opened again", async () => {
    const { window, links, image, button } = await galleryPage();
    click(links[0]);
    click(button("close"));
    await new Promise((resolve) => window.setTimeout(resolve, 0));
    click(links[0]);
    click(button("next"));
    // One step, not two: the first opening's handlers were removed when it closed.
    expect(image().getAttribute("src")).toMatch(/b\.jpg$/);
  });
});

describe("Embed, enhanced", () => {
  const CONSENT = '<div id="consent-banner" data-consent-categories="analytics,embeds" data-consent-version="1"><button data-consent-action="accept">Accept all</button></div>';

  /** The published markup of an allowed service. The component's own output is tested in
   *  content-blocks.spec.ts; the names of its parts are checked against it below. */
  const embed = (load = "") =>
    `<figure data-embed-src="https://calendar.example.com/embed" data-embed-title="Class calendar"${load}><div class="embed-box"><div class="embed-wait"><p class="embed-notice" hidden>Notice</p><button type="button" class="embed-show" hidden>Show</button></div></div></figure>`;

  function embedPage(html: string, options: {
    observer?: boolean; privacyControl?: boolean; cookie?: string; before?: (window: unknown, document: Document) => void;
  } = {}) {
    const { window, document } = page(html);
    const seen: { scroll: (inView?: boolean) => void; disconnected: boolean }[] = [];
    class Observer {
      private entry = { scroll: (inView = true) => this.callback([{ isIntersecting: inView }]), disconnected: false };
      constructor(private callback: (entries: { isIntersecting: boolean }[]) => void) {}
      observe() { seen.push(this.entry); }
      disconnect() { this.entry.disconnected = true; }
    }
    Object.assign(window, { IntersectionObserver: options.observer === false ? undefined : Observer });
    Object.defineProperty(window.navigator, "globalPrivacyControl", { value: options.privacyControl, configurable: true });
    if (options.cookie) document.cookie = `consent=${encodeURIComponent(options.cookie)}`;
    options.before?.(window, document);
    enhanceEmbeds(document);
    return {
      window, document, seen,
      frame: () => document.querySelector("iframe"),
      button: () => document.querySelector<HTMLButtonElement>(".embed-show")!,
      notice: () => document.querySelector<HTMLElement>(".embed-notice")!,
    };
  }

  it("finds the parts that the component renders", () => {
    const component = readFileSync("src/components/Embed.astro", "utf8");
    for (const part of ["embed-box", "embed-wait", "embed-notice", "embed-show"]) expect(component).toContain(`class="${part}"`);
    for (const attribute of ["data-embed-src", "data-embed-title", "data-embed-load"]) expect(component).toContain(`${attribute}={`);
  });

  it("adds the frame when the visitor scrolls to it, once", () => {
    const { document, seen, frame, button } = embedPage(embed());
    expect(frame()).toBeNull();
    expect(button().hidden).toBe(true);
    seen[0].scroll(false);
    expect(frame()).toBeNull();
    seen[0].scroll();
    seen[0].scroll();
    expect(document.querySelectorAll("iframe").length).toBe(1);
    expect(seen[0].disconnected).toBe(true);
    enhanceEmbeds(document);
    expect(seen.length).toBe(1);
  });

  it("limits what the frame can do", () => {
    const { seen, frame } = embedPage(embed());
    seen[0].scroll();
    const attributes = Object.fromEntries([...frame()!.attributes].map((a) => [a.name.toLowerCase(), a.value]));
    expect(attributes).toMatchObject({
      src: "https://calendar.example.com/embed", title: "Class calendar", sandbox: FRAME_SANDBOX, allow: "fullscreen", referrerpolicy: "strict-origin",
    });
    expect(FRAME_SANDBOX.split(" ").filter((t) => /top-navigation|downloads|modals/.test(t))).toEqual([]);
  });

  it("takes the words behind the frame away when it has loaded", () => {
    const { window, document, seen, frame } = embedPage(embed());
    seen[0].scroll();
    expect(document.querySelector(".embed-wait")).not.toBeNull();
    frame()!.dispatchEvent(new window.Event("load") as unknown as Event);
    expect(document.querySelector(".embed-wait")).toBeNull();
  });

  it("waits for the button when the owner chose it, when the visitor's browser asks for privacy, or when it can't see the block", () => {
    for (const made of [
      embedPage(embed(' data-embed-load="button"')),
      embedPage(embed(), { privacyControl: true }),
      embedPage(embed(), { observer: false }),
    ]) {
      expect(made.seen).toEqual([]);
      expect(made.button().hidden).toBe(false);
      expect(made.notice().hidden).toBe(false);
      click(made.button());
      expect(made.frame()).not.toBeNull();
      expect(made.button().hidden).toBe(true);
    }
  });

  it("waits for the consent banner's Embeds category, and goes on when the visitor allows it", async () => {
    const { window, document, seen, frame, button } = embedPage(CONSENT + embed());
    expect(seen).toEqual([]);
    expect(button().hidden).toBe(false);
    document.cookie = `consent=${encodeURIComponent('{"version":"1","grants":{"embeds":true}}')}`;
    click(document.querySelector("[data-consent-action]")!);
    await new Promise((done) => window.setTimeout(done as () => void, 5));
    expect(seen.length).toBe(1);
    seen[0].scroll();
    expect(frame()).not.toBeNull();
  });

  it("goes by the consent that the visitor gave before", () => {
    const grants = (embeds: boolean, version = "1") => JSON.stringify({ version, grants: { embeds } });
    expect(embedPage(CONSENT + embed(), { cookie: grants(true) }).seen.length).toBe(1);
    // An answer to this site's own question counts for more than the browser's general one.
    expect(embedPage(CONSENT + embed(), { cookie: grants(true), privacyControl: true }).seen.length).toBe(1);
    for (const cookie of [grants(false), grants(true, "2"), "not json"]) {
      expect(embedPage(CONSENT + embed(), { cookie }).seen, cookie).toEqual([]);
    }
    // A banner that doesn't ask about embeds has no say in them.
    expect(embedPage(CONSENT.replace(",embeds", "") + embed()).seen.length).toBe(1);
  });

  it("goes by the banner's policy until the visitor answers", () => {
    const script = readFileSync("public/scripts/consent-banner.js", "utf8");
    const visit = (policy: string, timeZone: string, options: Parameters<typeof embedPage>[1] = {}) => {
      const banner = CONSENT.replace("<div", `<div data-consent-default-policy="${policy}"`);
      return embedPage(banner + embed(), {
        ...options,
        // As on a page: the banner's own script first.
        before: (window, document) => new Function("window", "document", "Intl", script)(
          window, document, { DateTimeFormat: () => ({ resolvedOptions: () => ({ timeZone }) }) }),
      });
    };
    expect(visit("geo", "America/Los_Angeles").seen.length).toBe(1);
    expect(visit("geo", "Europe/Paris").seen).toEqual([]);
    expect(visit("strict", "America/Los_Angeles").seen).toEqual([]);
    // A policy isn't the visitor's answer.
    expect(visit("geo", "America/Los_Angeles", { privacyControl: true }).seen).toEqual([]);
    expect(visit("geo", "America/Los_Angeles", { cookie: JSON.stringify({ version: "1", grants: {} }) }).seen).toEqual([]);
  });
});

describe("the consent banner", () => {
  const script = readFileSync("public/scripts/consent-banner.js", "utf8");
  /** The banner as the component renders it, with its script run. The dialog is a <div> on an older site. */
  async function banner(toOlder = (html: string) => html) {
    const container = await AstroContainer.create();
    // A new site has this file too, but not `integrations/`, so an `import` would stop its build.
    const banners = import.meta.glob<{ default: Parameters<typeof container.renderToString>[0] }>("../../integrations/components/ConsentBanner.astro");
    const { default: ConsentBanner } = await banners["../../integrations/components/ConsentBanner.astro"]();
    const html = await container.renderToString(ConsentBanner, { props: { analytics: true } });
    const { window, document } = page(toOlder(html));
    new Function("window", "document", script)(window, document);
    const press = (action: string) => document.querySelector<HTMLElement>(`[data-consent-action="${action}"]`)!.click();
    return { window, document, press, bar: document.getElementById("consent-banner")!, dialog: document.getElementById("consent-modal") as HTMLDialogElement };
  }

  it("goes away after each answer", async () => {
    for (const action of ["reject", "accept"]) {
      const { bar, dialog, press } = await banner();
      expect([bar.hidden, dialog.hidden]).toEqual([false, true]);
      press(action);
      expect([bar.hidden, dialog.hidden], action).toEqual([true, true]);
    }
  });

  it("opens the preferences as a modal dialog, which keeps the keyboard inside", async () => {
    const { bar, dialog, press } = await banner();
    press("preferences");
    expect([bar.hidden, dialog.hidden, dialog.open]).toEqual([true, false, true]);
    press("save");
    expect([bar.hidden, dialog.hidden, dialog.open]).toEqual([true, true, false]);
  });

  it("asks again when Escape closes the preferences", async () => {
    const { window, bar, dialog, press } = await banner();
    press("preferences");
    dialog.dispatchEvent(new window.Event("cancel") as unknown as Event);
    expect(bar.hidden).toBe(false);
  });

  it("still works with the <div> of an older site", async () => {
    const { dialog, press } = await banner((html) => html.replace("<dialog", "<div").replace("</dialog>", "</div>"));
    press("preferences");
    expect(dialog.hidden).toBe(false);
    press("save");
    expect(dialog.hidden).toBe(true);
  });
});
