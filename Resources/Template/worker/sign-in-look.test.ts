import { env } from "cloudflare:workers";
import { createExecutionContext } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { withSiteLook, type SignInLookEnv } from "./sign-in-look.ts";
import worker, { type WorkerEnv } from "./worker.ts";

const HOME = `<!doctype html><html lang="de" class="dark" data-theme="night"><head>
<meta name="color-scheme" content="dark">
<link rel="stylesheet" href="/_astro/site.abc.css"><link rel="stylesheet" href="/print.css" media="print">
<link rel="alternate stylesheet" href="/other.css"><link rel="stylesheet" href="https://elsewhere.example/x.css">
<style>body > p { color: red; }</style></head><body class="home">Hello</body></html>`;

const PAGE = `<!doctype html><html lang="en"><head><title>Approve</title></head><body><main>
<h1>Approve</h1><form method="post" action="/consent"><input name="password" type="password"><button type="submit">Approve</button></form>
</main></body></html>`;

/** A site with these static pages. */
function site(pages: Record<string, string>): SignInLookEnv {
  return {
    ASSETS: {
      fetch: async (request) => {
        const page = pages[new URL(request.url).pathname];
        return new Response(page ?? null, { status: page === undefined ? 404 : 200 });
      },
    },
  };
}

function html(body: string, policy?: string): Response {
  return new Response(body, {
    status: 401,
    headers: { "content-type": "text/html; charset=utf-8", ...(policy && { "content-security-policy": policy }) },
  });
}

const get = new Request("https://owner.example/authorize", { headers: { accept: "text/html" } });
const post = new Request("https://owner.example/consent", { method: "POST", headers: { accept: "text/html,*/*" } });

function policyOf(response: Response): string[] {
  return (response.headers.get("content-security-policy") ?? "").split("; ");
}

describe("withSiteLook", () => {
  it("gives the page the site's stylesheets, and what they select the page by", async () => {
    const response = await withSiteLook(get, site({ "/": HOME }), html(PAGE));
    const page = await response.text();
    const nonce = /style-src 'nonce-([^']+)'/.exec(response.headers.get("content-security-policy") ?? "")?.[1];

    expect(response.status).toBe(401);
    expect(page).toContain(`<link rel="stylesheet" href="/_astro/site.abc.css" nonce="${nonce}">`);
    expect(page).toContain(`<link rel="stylesheet" href="/print.css" media="print" nonce="${nonce}">`);
    expect(page).toContain(`<style nonce="${nonce}">body > p { color: red; }</style>`);
    expect(page).toContain('<meta name="color-scheme" content="dark">');
    expect(page).toContain('<html lang="en" class="dark" data-theme="night">');
    expect(page).toContain('<body class="home sign-in-page">');
    expect(page).not.toMatch(/other\.css|elsewhere\.example/);
  });

  it("shows the Anglesite icon once and leaves the form as it is", async () => {
    const page = await (await withSiteLook(get, site({ "/": HOME }), html(PAGE))).text();
    expect(page.match(/alt="Anglesite"/g)).toHaveLength(1);
    expect(page).toContain('<form method="post" action="/consent"><input name="password" type="password">');
    expect(page).toContain('<button type="submit" class="button">Approve</button>');
    expect(page).not.toContain("<script");
  });

  it("keeps each rule of the page's policy, and allows inline styles only with the nonce", async () => {
    const policy = "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https://app.example; base-uri 'none'; frame-ancestors 'none'";
    const directives = policyOf(await withSiteLook(get, site({ "/": HOME }), html(PAGE, policy)));
    expect(directives).toEqual([
      "default-src 'none'",
      "form-action 'self' https://app.example",
      "base-uri 'none'",
      "frame-ancestors 'none'",
      expect.stringMatching(/^style-src 'nonce-[0-9a-f-]{36}'$/),
      "font-src 'self'",
      "img-src 'self' data:",
    ]);
  });

  it("gives a page without a policy a strict one", async () => {
    const directives = policyOf(await withSiteLook(get, site({}), html(PAGE)));
    expect(directives).toEqual(expect.arrayContaining(["default-src 'none'", "form-action 'none'", "frame-ancestors 'none'"]));
  });

  it("takes the look of the 404 page when the site has no static home page", async () => {
    const response = await withSiteLook(get, site({ "/404": HOME }), html(PAGE));
    expect(await response.text()).toContain("/_astro/site.abc.css");
  });

  it("still shows the page when the site has no look to give", async () => {
    const broken: SignInLookEnv = { ASSETS: { fetch: () => Promise.reject(new Error("down")) } };
    for (const siteEnv of [{}, site({}), broken]) {
      const page = await (await withSiteLook(get, siteEnv, html(PAGE))).text();
      expect(page).toContain("<h1>Approve</h1>");
      expect(page).toContain('<meta name="color-scheme" content="light dark">');
    }
  });

  it("puts a package's page, which has no main, in one", async () => {
    const page = await (await withSiteLook(get, site({}), html("<!doctype html><html><head></head><body><h1>Follow?</h1></body></html>"))).text();
    expect(page).toMatch(/<main><img class="anglesite-icon"[^>]*><h1>Follow\?<\/h1><\/main><\/body>/);
  });

  it("shows a form's plain error as a page to a browser only", async () => {
    const error = () => new Response("Invalid <password>", { status: 401, headers: { "content-type": "text/plain;charset=UTF-8" } });
    const page = await withSiteLook(post, site({ "/": HOME }), error());
    expect(page.status).toBe(401);
    expect(page.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expect(await page.text()).toContain("<h1>Invalid &lt;password&gt;</h1>");

    const script = new Request(post.url, { method: "POST" });
    expect(await (await withSiteLook(script, site({ "/": HOME }), error())).text()).toBe("Invalid <password>");
  });

  it("leaves everything that isn't a page alone", async () => {
    for (const response of [Response.json({ error: "invalid_request" }, { status: 400 }), Response.redirect("https://app.example/", 303)]) {
      expect(await withSiteLook(post, site({ "/": HOME }), response)).toBe(response);
    }
  });
});

describe("the site's Worker", () => {
  const siteEnv = { ...env, SITE_URL: "https://owner.example", ...site({ "/": HOME }) } as unknown as WorkerEnv;
  const open = (path: string) =>
    worker.fetch(new Request(`https://owner.example${path}`, { headers: { accept: "text/html" } }), siteEnv, createExecutionContext());

  it.each(["/contacts/signin", "/contacts/callback", "/authorize_interaction?uri=https%3A%2F%2Fsocial.example%2F%40bob"])(
    "gives %s the site's look",
    async (path) => {
      const page = await (await open(path)).text();
      expect(page).toContain("/_astro/site.abc.css");
      expect(page).toContain('alt="Anglesite"');
    },
  );

  it("leaves the site's other pages alone", async () => {
    expect(await (await open("/")).text()).toBe(HOME);
  });
});
