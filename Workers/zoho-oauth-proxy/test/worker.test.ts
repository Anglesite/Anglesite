import { afterEach, describe, expect, it, vi } from "vitest";
import worker, { ACCOUNTS_HOSTS, type Env } from "../src/worker.js";

const ORIGIN = "https://zoho.anglesite.dwk.io";
const ENV: Env = { ZOHO_CLIENT_ID: "1000.CLIENT", ZOHO_CLIENT_SECRET: "s3cret" };

type Call = { url: string; body: URLSearchParams };

/// Replaces `fetch` with a stub that records each upstream call and answers `reply`.
function stubUpstream(reply: { status?: number; body?: unknown } = {}): Call[] {
  const calls: Call[] = [];
  vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
    calls.push({ url, body: new URLSearchParams(String(init.body)) });
    return new Response(JSON.stringify(reply.body ?? { ok: true }), { status: reply.status ?? 200 });
  });
  return calls;
}

function post(path: string, fields: Record<string, string>, env: Env = ENV, type = "application/x-www-form-urlencoded") {
  return worker.fetch(
    new Request(`${ORIGIN}${path}`, {
      method: "POST",
      headers: { "content-type": type },
      body: new URLSearchParams(fields).toString(),
    }),
    env,
  );
}

afterEach(() => vi.unstubAllGlobals());

describe("POST /device/code", () => {
  it("starts the device flow at the US server with the client id and no secret", async () => {
    const calls = stubUpstream({ body: { user_code: "ABCD" } });
    const response = await post("/device/code", { scope: "ZohoMail.accounts.READ,ZohoMail.organization.domains.ALL" });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ user_code: "ABCD" });
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toBe("https://accounts.zoho.com/oauth/v3/device/code");
    expect(calls[0].body.get("client_id")).toBe("1000.CLIENT");
    expect(calls[0].body.get("grant_type")).toBe("device_request");
    expect(calls[0].body.get("access_type")).toBe("offline");
    expect(calls[0].body.has("client_secret")).toBe(false);
  });

  it("refuses a scope outside the allowlist", async () => {
    const calls = stubUpstream();
    const response = await post("/device/code", { scope: "ZohoMail.accounts.READ,ZohoCRM.modules.ALL" });
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "scope_not_allowed" });
    expect(calls).toHaveLength(0);
  });
});

describe("POST /device/token", () => {
  it("adds the secret and polls the owner's region", async () => {
    const calls = stubUpstream({ body: { access_token: "a", refresh_token: "r" } });
    const response = await post("/device/token", { device_code: "dc", region: "eu" });
    expect(response.status).toBe(200);
    expect(calls[0].url).toBe("https://accounts.zoho.eu/oauth/v3/device/token");
    expect(calls[0].body.get("client_secret")).toBe("s3cret");
    expect(calls[0].body.get("code")).toBe("dc");
    expect(calls[0].body.get("grant_type")).toBe("device_token");
  });

  it("passes Zoho's error answer through unchanged", async () => {
    stubUpstream({ status: 400, body: { error: "authorization_pending" } });
    const response = await post("/device/token", { device_code: "dc", region: "us" });
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "authorization_pending" });
    expect(response.headers.get("cache-control")).toBe("no-store");
  });

  it.each(["", "evil.example", "us.evil.example", "__proto__"])("refuses region %j", async (region) => {
    const calls = stubUpstream();
    const response = await post("/device/token", { device_code: "dc", region });
    expect(response.status).toBe(400);
    expect(calls).toHaveLength(0);
  });

  it("needs a device code", async () => {
    stubUpstream();
    expect((await post("/device/token", { region: "us" })).status).toBe(400);
  });
});

describe("POST /refresh", () => {
  it("refreshes at the owner's region with the secret", async () => {
    const calls = stubUpstream({ body: { access_token: "new" } });
    const response = await post("/refresh", { refresh_token: "r", region: "in" });
    expect(response.status).toBe(200);
    expect(calls[0].url).toBe("https://accounts.zoho.in/oauth/v2/token");
    expect(calls[0].body.get("grant_type")).toBe("refresh_token");
    expect(calls[0].body.get("client_secret")).toBe("s3cret");
    expect(calls[0].body.get("refresh_token")).toBe("r");
  });
});

describe("guards", () => {
  it("only knows its three routes", async () => {
    stubUpstream();
    expect((await post("/oauth/v2/token", {})).status).toBe(404);
  });

  it("only takes POST", async () => {
    const response = await worker.fetch(new Request(`${ORIGIN}/refresh`), ENV);
    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("POST");
    expect(response.headers.get("cache-control")).toBe("no-store");
  });

  it("only takes a form body", async () => {
    stubUpstream();
    expect((await post("/refresh", { refresh_token: "r", region: "us" }, ENV, "application/json")).status).toBe(415);
  });

  it("refuses a large body", async () => {
    const calls = stubUpstream();
    const response = await post("/refresh", { refresh_token: "r".repeat(9000), region: "us" });
    expect(response.status).toBe(413);
    expect(calls).toHaveLength(0);
  });

  it("refuses a declared large body before reading it", async () => {
    const calls = stubUpstream();
    const request = new Request(`${ORIGIN}/refresh`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded", "content-length": "9000" },
      body: "refresh_token=r&region=us",
    });
    expect((await worker.fetch(request, ENV)).status).toBe(413);
    expect(calls).toHaveLength(0);
  });

  it("answers 503 until the client is configured", async () => {
    const calls = stubUpstream();
    const response = await post("/refresh", { refresh_token: "r", region: "us" }, { ZOHO_CLIENT_ID: "", ZOHO_CLIENT_SECRET: "" });
    expect(response.status).toBe(503);
    expect(calls).toHaveLength(0);
  });

  it("reports an unreachable Zoho as 502", async () => {
    vi.stubGlobal("fetch", async () => {
      throw new TypeError("network down");
    });
    expect((await post("/refresh", { refresh_token: "r", region: "us" })).status).toBe(502);
  });

  it("only knows Zoho accounts hosts", () => {
    for (const host of Object.values(ACCOUNTS_HOSTS)) {
      expect(host).toMatch(/^accounts\.zoho(cloud)?\.[a-z.]+$/);
    }
  });
});
