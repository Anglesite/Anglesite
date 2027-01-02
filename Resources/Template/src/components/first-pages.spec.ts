import { afterEach, describe, expect, it, vi } from "vitest";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { experimental_AstroContainer as AstroContainer } from "astro/container";
import { validateMarkupHtml } from "../../scripts/markup-validate";
import { validateHtml } from "../../scripts/a11y-validate";

// The blocks of a new site's first pages. The owner can delete each one in the canvas, so each is in
// blocks.manifest.json and has one root element.

const BLOCKS = { NeonSign: "neon-sign", UnderConstruction: "under-construction", OwnerNote: "owner-note" };
const NOTES = { home: "index.astro", about: "about.astro", blog: "blog/index.astro", indieweb: "indiemark.astro" };

async function render(name: string, props: Record<string, unknown> = {}): Promise<string> {
  const container = await AstroContainer.create();
  const component = await import(/* @vite-ignore */ `./${name}.astro`);
  return container.renderToString(component.default, { props });
}

function findings(html: string): string[] {
  const page = `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Page</title></head><body><main><h1>Page</h1>${html}</main></body></html>`;
  return [...validateMarkupHtml(page, "page"), ...validateHtml(page).map((issue) => issue.message)];
}

afterEach(() => vi.unstubAllEnvs());

describe("the first pages' blocks", () => {
  const { modules } = JSON.parse(readFileSync("blocks.manifest.json", "utf8")) as { modules: { path: string; export: string }[] };

  for (const [name, root] of Object.entries(BLOCKS)) {
    it(`${name} is a block that the owner can delete, with no script and no request to another site`, async () => {
      expect(modules.find((m) => m.path === `src/components/${name}.astro`)?.export).toBe(name);
      const source = readFileSync(`src/components/${name}.astro`, "utf8");
      expect(source).not.toContain("<script");
      expect(source.replace("http://www.w3.org/2000/svg", "")).not.toMatch(/https?:\/\//);
      const html = await render(name, name === "OwnerNote" ? { note: "home" } : {});
      expect(html).toContain(root);
      // The note's own style element is in the preview only.
      expect(findings(html.replace(/<style>[^]*<\/style>/, ""))).toEqual([]);
    });
  }

  it("the picture is small, has a text, and has a still copy", async () => {
    const html = await render("UnderConstruction");
    expect(html).toContain('alt="Under construction"');
    expect(html).toContain("prefers-reduced-motion: reduce");
    for (const file of ["under-construction.gif", "under-construction.png"]) {
      expect(html).toContain(`/images/${file}`);
      expect(statSync(`public/images/${file}`).size).toBeLessThan(20_000);
    }
  });
});

describe("the header", () => {
  async function header(config: Record<string, string>): Promise<string> {
    vi.resetModules();
    vi.doMock("../../scripts/config", async (original) => ({
      ...(await original<object>()),
      readConfig: (key: string) => config[key],
    }));
    try {
      return await render("SiteHeader");
    } finally {
      vi.doUnmock("../../scripts/config");
      vi.resetModules();
    }
  }

  it("links to the first pages", async () => {
    const html = await header({ SITE_NAME: "Blue Bottle" });
    expect(html).toContain("Blue Bottle");
    for (const path of ["/blog/", "/timeline/", "/about/", "/indiemark/"]) expect(html).toContain(`href="${path}"`);
    expect(findings(html)).toEqual([]);
  });

  it("links to a list that needs entries when it has one that is published", async () => {
    vi.doMock("../data/first-links.json", () => ({
      default: [{ path: "/blog/", label: "Blog", needs: "blog" }, { path: "/about/", label: "About" }],
    }));
    let posts: { data: { draft: boolean } }[] = [];
    vi.doMock("astro:content", () => ({
      getCollection: async (_: string, filter: (entry: unknown) => boolean) => posts.filter(filter),
    }));
    try {
      expect(await header({})).not.toContain("/blog/");
      posts = [{ data: { draft: true } }];
      expect(await header({})).not.toContain("/blog/");
      posts = [{ data: { draft: true } }, { data: { draft: false } }];
      expect(await header({})).toContain('href="/blog/"');
    } finally {
      vi.doUnmock("../data/first-links.json");
      vi.doUnmock("astro:content");
    }
  });

  it("leaves its links out when the owner has a menu", async () => {
    const html = await header({ MENU_ITEM_2_LABEL: "Prices", MENU_ITEM_2_PATH: "/prices/" });
    expect(html).toContain('href="/"');
    expect(html).not.toContain("/blog/");
    // A label with no address gives no menu.
    expect(await header({ MENU_ITEM_1_LABEL: "Prices" })).toContain("/blog/");
  });
});

describe("the menu", () => {
  const folder = { label: "Visit", links: [{ label: "Hours", path: "/hours/" }, { label: "Directions", path: "/directions/" }] };
  const news = { label: "News", path: "/news/" };

  it("has a button for each folder, which opens its list without a script", async () => {
    const html = await render("SiteMenu", { links: [news, folder] });
    expect(html).toMatch(/<button[^>]*popovertarget="site-menu-2"[^>]*>\s*Visit/);
    expect(html).toMatch(/<ul[^>]*id="site-menu-2"[^>]*popover/);
    for (const path of ["/news/", "/hours/", "/directions/"]) expect(html).toContain(`href="${path}"`);
    expect(html).not.toContain('role="menu');
    expect(findings(html)).toEqual([]);
  });

  it("becomes one Menu button on a phone, when it has a folder or more than four links", async () => {
    const button = /<button[^>]*popovertarget="site-menu"[^>]*>\s*Menu/;
    expect(await render("SiteMenu", { links: [news, folder] })).toMatch(button);
    expect(await render("SiteMenu", { links: Array(5).fill(news) })).toMatch(button);
    const short = await render("SiteMenu", { links: Array(4).fill(news) });
    expect(short).not.toMatch(/<button|popover|<script/);
  });

  it("is not there when it has no links", async () => {
    expect((await render("SiteMenu", { links: [] })).trim()).not.toContain("<nav");
  });

  async function withConfig<T>(config: Record<string, string>, run: () => Promise<T>): Promise<T> {
    vi.resetModules();
    vi.doMock("../../scripts/config", () => ({ readConfig: (key: string) => config[key] }));
    try {
      return await run();
    } finally {
      vi.doUnmock("../../scripts/config");
      vi.resetModules();
    }
  }

  it("of the owner's file wins over the older settings and the first pages", async () => {
    const settings = { MENU_ITEM_1_LABEL: "Prices", MENU_ITEM_1_PATH: "/prices/" };
    await withConfig(settings, async () => {
      const { headerMenu } = await import("../lib/site-menu-astro.ts");
      expect(await headerMenu([news, folder])).toEqual([news, folder]);
      expect(await headerMenu([])).toEqual([]);
      expect(await headerMenu(undefined)).toEqual([]);
    });
    await withConfig({}, async () => {
      const { headerMenu } = await import("../lib/site-menu-astro.ts");
      expect((await headerMenu(undefined)).map(({ label }) => label)).toEqual(["Blog", "Timeline", "About", "IndieWeb"]);
    });
  });

  it("shows once: in the header, or at the older menu's place when the owner's own header doesn't have it", async () => {
    await withConfig({}, async () => {
      const { headerMenu, navMenu } = await import("../lib/site-menu-astro.ts");
      expect(navMenu([news], undefined)).toEqual([news]);
      expect(navMenu([news], [folder])).toEqual([folder]);
      await headerMenu([folder]);
      expect(navMenu([news], [folder])).toEqual([]);
      expect(navMenu([news], undefined)).toEqual([news]);
    });
  });

  it("of the settings has the links of the settings", async () => {
    const container = await AstroContainer.create();
    // A new site has this file too, but not `integrations/`, so an `import` would stop its build.
    const navs = import.meta.glob<{ default: Parameters<typeof container.renderToString>[0] }>("../../integrations/components/Nav.astro");
    const { default: Nav } = await navs["../../integrations/components/Nav.astro"]();
    const props = { item1Label: "Home", item1Path: "/", item2Label: "Blog", item2Path: "/blog", item3Label: "No address" };
    const html = await container.renderToString(Nav, { props });
    expect(html).toContain('href="/blog"');
    expect(html).not.toContain("No address");
    expect(findings(html)).toEqual([]);
  });
});

describe("the list of events", () => {
  it("has the date and the place in one text, so that a theme can move it", async () => {
    vi.resetModules();
    const start = new Date(Date.now() + 86_400_000);
    vi.doMock("astro:content", () => ({
      getCollection: async () => [{ id: "fair", data: { name: "Fair", start, location: "North field", draft: false } }],
    }));
    try {
      const html = await render("EventList");
      expect(html.match(/class="card-body"/g)).toHaveLength(1);
      expect(html).toMatch(/<div class="card-body"[^]*dt-start[^]*North field[^]*<\/div>/);
      expect(findings(html)).toEqual([]);
    } finally {
      vi.doUnmock("astro:content");
      vi.resetModules();
    }
  });
});

describe("the notes for the owner", () => {
  it("each file is on its page", () => {
    expect(readdirSync("src/owner-notes").sort()).toEqual(Object.keys(NOTES).map((name) => `${name}.md`).sort());
    for (const [name, page] of Object.entries(NOTES)) {
      expect(readFileSync(`src/pages/${page}`, "utf8")).toContain(`<OwnerNote note="${name}"`);
    }
  });

  it("shows the items of the file, then those of the page", async () => {
    const html = await render("OwnerNote", { note: "indieweb", more: [{ name: "On now", text: "Feeds" }] });
    expect(html).toContain("Visitors don't see it");
    expect(html).toContain("Post to Bluesky too");
    expect(html).toContain("<strong>On now</strong> Feeds");
  });

  it("is not in a build", async () => {
    vi.stubEnv("DEV", false);
    const html = await render("OwnerNote", { note: "home", more: [{ name: "On now", text: "Feeds" }] });
    expect(html).not.toContain("owner-note");
    expect(html).not.toContain("Feeds");
  });
});
