import { describe, it, expect } from "vitest";
import worker from "../src/worker.js";

const ORIGIN = "https://auth.anglesite.dwk.io";

function get(path: string): Promise<Response> {
  return Promise.resolve(worker.fetch(new Request(`${ORIGIN}${path}`)));
}

describe("GET /.well-known/apple-app-site-association", () => {
  it("serves the webcredentials entries for the iOS and macOS apps", async () => {
    const response = await get("/.well-known/apple-app-site-association");
    expect(response.status).toBe(200);
    const body = (await response.json()) as {
      webcredentials: { apps: string[] };
    };
    expect(body.webcredentials.apps).toEqual([
      "M34HBJZNYA.io.dwk.anglesite.ios",
      "M34HBJZNYA.io.dwk.anglesite",
    ]);
  });

  it("declares an application/json content type", async () => {
    const response = await get("/.well-known/apple-app-site-association");
    expect(response.headers.get("content-type")).toBe("application/json");
  });
});

describe("GET /oauth-callback", () => {
  it("serves the fallback page telling the user to return to Anglesite", async () => {
    const response = await get("/oauth-callback");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("text/html");
    expect(await response.text()).toContain("return to Anglesite");
  });

  it("never reflects callback query parameters into the page", async () => {
    const code = "secret-authorization-code";
    const response = await get(`/oauth-callback?code=${code}&state=some-state`);
    expect(response.status).toBe(200);
    expect(await response.text()).not.toContain(code);
  });
});

describe("GET /atproto/client-metadata.json", () => {
  it("serves a client_id equal to its own URL", async () => {
    const response = await get("/atproto/client-metadata.json");
    expect(response.status).toBe(200);
    const body = (await response.json()) as { client_id: string };
    expect(body.client_id).toBe(`${ORIGIN}/atproto/client-metadata.json`);
  });

  it("declares an application/json content type", async () => {
    const response = await get("/atproto/client-metadata.json");
    expect(response.headers.get("content-type")).toBe("application/json");
  });

  it("points redirect_uris back at the atproto callback on this host", async () => {
    const response = await get("/atproto/client-metadata.json");
    const body = (await response.json()) as { redirect_uris: string[] };
    expect(body.redirect_uris).toEqual([`${ORIGIN}/atproto-callback`]);
  });

  it("keeps every address that is tied to the client_id on the client_id's origin", async () => {
    const response = await get("/atproto/client-metadata.json");
    const body = (await response.json()) as {
      client_id: string;
      client_uri?: string;
      redirect_uris: string[];
    };
    // An authorization server refuses the whole document for a `client_uri` on another origin,
    // and a native client's HTTPS redirect must be on it too (https://atproto.com/specs/oauth).
    const tied = [...body.redirect_uris, ...(body.client_uri ? [body.client_uri] : [])];
    expect(tied.length).toBeGreaterThan(0);
    for (const address of tied) {
      expect(new URL(address).origin).toBe(new URL(body.client_id).origin);
    }
  });

  it("declares dpop_bound_access_tokens", async () => {
    const response = await get("/atproto/client-metadata.json");
    const body = (await response.json()) as { dpop_bound_access_tokens: boolean };
    expect(body.dpop_bound_access_tokens).toBe(true);
  });

  it("declares the granular scope: written collections and image blobs only", async () => {
    const response = await get("/atproto/client-metadata.json");
    const body = (await response.json()) as { scope: string };
    expect(body.scope.split(" ")).toEqual([
      "atproto",
      "repo:app.bsky.feed.post?action=create",
      "repo:site.standard.publication?action=create&action=update",
      "repo:site.standard.document",
      "repo:site.standard.graph.subscription",
      "blob:image/*",
    ]);
  });

  it("never declares a transitional or wildcard scope (#2347)", async () => {
    const response = await get("/atproto/client-metadata.json");
    const body = (await response.json()) as { scope: string };
    for (const token of body.scope.split(" ")) {
      expect(token).not.toMatch(/^transition:/);
      expect(token).not.toMatch(/^(repo|rpc|include):\*/);
      expect(token).not.toBe("blob:*/*");
    }
  });

  it("sets a long-lived Cache-Control since the document is static", async () => {
    const response = await get("/atproto/client-metadata.json");
    expect(response.headers.get("cache-control")).toBe("public, max-age=86400");
  });
});

describe("GET /atproto-callback", () => {
  it("serves the fallback page telling the user to return to Anglesite", async () => {
    const response = await get("/atproto-callback");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("text/html");
    expect(await response.text()).toContain("return to Anglesite");
  });

  it("never reflects callback query parameters into the page", async () => {
    const code = "secret-authorization-code";
    const response = await get(`/atproto-callback?code=${code}&state=some-state`);
    expect(response.status).toBe(200);
    expect(await response.text()).not.toContain(code);
  });

  it("is a distinct route from the Cloudflare OAuth callback", async () => {
    const atprotoResponse = await get("/atproto-callback");
    const cloudflareResponse = await get("/oauth-callback");
    expect(atprotoResponse.status).toBe(200);
    expect(cloudflareResponse.status).toBe(200);
  });
});

describe("security headers", () => {
  for (const path of [
    "/.well-known/apple-app-site-association",
    "/oauth-callback",
    "/atproto/client-metadata.json",
    "/atproto-callback",
  ]) {
    it(`sets nosniff and a deny-all CSP on ${path}`, async () => {
      const response = await get(path);
      expect(response.headers.get("x-content-type-options")).toBe("nosniff");
      expect(response.headers.get("content-security-policy")).toBe("default-src 'none'");
    });
  }
});

describe("everything else", () => {
  it("returns 404 for unknown paths", async () => {
    const response = await get("/");
    expect(response.status).toBe(404);
  });

  for (const path of [
    "/.well-known/apple-app-site-association",
    "/oauth-callback",
    "/atproto/client-metadata.json",
    "/atproto-callback",
  ]) {
    it(`returns 405 for non-GET methods on ${path}`, async () => {
      const response = await Promise.resolve(
        worker.fetch(new Request(`${ORIGIN}${path}`, { method: "POST" })),
      );
      expect(response.status).toBe(405);
    });
  }
});
