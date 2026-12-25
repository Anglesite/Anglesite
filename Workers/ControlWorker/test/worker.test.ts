import { beforeEach, describe, expect, it, vi } from "vitest";
import worker from "../src/worker.js";

const SECRET = "test-secret-value";
const TOKEN = "a".repeat(64);
const START_BODY = {
  siteID: "my-site-123",
  gitRemote: "https://github.com/owner/repo.git",
  gitRef: "main",
  token: TOKEN,
};

const sandbox = {
  start: vi.fn(),
  status: vi.fn(),
  stop: vi.fn(),
  fetch: vi.fn(),
};
const getByName = vi.fn((_name: string) => sandbox);
const ctx = { exports: { Sandbox: { getByName } } } as unknown as ExecutionContext;

const send = (request: Request, env: Cloudflare.Env = { CONTROL_API_SECRET: SECRET }) =>
  worker.fetch(request, env, ctx);

function post(path: string, body: unknown, secret = SECRET): Request {
  return new Request(`https://worker.test${path}`, {
    method: "POST",
    headers: { authorization: `Bearer ${secret}`, "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

const get = (path: string, headers: Record<string, string> = {}) =>
  new Request(`https://worker.test${path}`, { headers });

beforeEach(() => {
  vi.resetAllMocks();
  getByName.mockReturnValue(sandbox);
  sandbox.start.mockResolvedValue({ ok: true });
  sandbox.fetch.mockResolvedValue(new Response("from the container"));
});

describe("the key", () => {
  it.each(["/start", "/status", "/stop"])("is needed for %s", async (path) => {
    const missing = new Request(`https://worker.test${path}`, { method: "POST" });
    for (const request of [missing, post(path, START_BODY, "wrong")]) {
      const res = await send(request);
      expect(res.status).toBe(401);
      expect(await res.json()).toEqual({ error: "unauthorized" });
    }
    expect(getByName).not.toHaveBeenCalled();
  });

  it("says that it isn't set yet, also to a browser", async () => {
    for (const request of [post("/start", START_BODY), get("/")]) {
      const res = await send(request, {});
      expect(res.status).toBe(503);
      expect(await res.json()).toEqual({ error: "CONTROL_API_SECRET not configured" });
    }
  });
});

describe("POST /start", () => {
  it.each([
    ["siteID", { siteID: "" }],
    ["gitRef", { ...START_BODY, gitRef: "main/../etc/passwd" }],
  ])("returns 400 for a bad %s", async (field, body) => {
    const res = await send(post("/start", body));
    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({ field });
    expect(getByName).not.toHaveBeenCalled();
  });

  it("starts the site's own sandbox and returns the two addresses", async () => {
    const res = await send(post("/start", START_BODY));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      previewURL: "https://worker.test/__anglesite/preview/my-site-123",
      mcpURL: "https://worker.test/__anglesite/mcp/my-site-123",
    });
    expect(getByName).toHaveBeenCalledExactlyOnceWith("my-site-123");
    expect(sandbox.start).toHaveBeenCalledWith(START_BODY);
  });

  it("passes on why a start failed", async () => {
    sandbox.start.mockResolvedValue({
      ok: false,
      status: 500,
      error: "clone failed",
      exitCode: 128,
    });
    const res = await send(post("/start", START_BODY));
    expect(res.status).toBe(500);
    expect(await res.json()).toEqual({ error: "clone failed", exitCode: 128 });
  });

  it("keeps the details of an unexpected error to itself", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    sandbox.start.mockRejectedValue(new Error("sandbox exploded"));
    const res = await send(post("/start", START_BODY));
    expect(res.status).toBe(500);
    expect(await res.json()).toEqual({ error: "internal error" });
  });
});

describe("POST /status and /stop", () => {
  it.each(["/status", "/stop"])("%s returns 400 for a bad site ID", async (path) => {
    expect((await send(post(path, { siteID: "bad chars!!" }))).status).toBe(400);
  });

  it("returns what the sandbox says", async () => {
    sandbox.status.mockResolvedValue({ previewReady: true, mcpReady: false });
    const res = await send(post("/status", { siteID: "my-site-123" }));
    expect(await res.json()).toEqual({
      siteID: "my-site-123",
      previewReady: true,
      mcpReady: false,
    });
  });

  it("stops the sandbox", async () => {
    const res = await send(post("/stop", { siteID: "my-site-123" }));
    expect(await res.json()).toEqual({ stopped: true });
    expect(sandbox.stop).toHaveBeenCalledExactlyOnceWith(undefined);
  });

  it("stops only the start that the token names", async () => {
    const token = "b".repeat(64);
    expect((await send(post("/stop", { siteID: "my-site-123", token }))).status).toBe(200);
    expect(sandbox.stop).toHaveBeenCalledExactlyOnceWith(token);
    expect((await send(post("/stop", { siteID: "my-site-123", token: "b" }))).status).toBe(400);
  });
});

describe("the preview", () => {
  it.each([
    ["/__anglesite/preview/my-site-123", "/"],
    ["/__anglesite/preview/my-site-123/about/?x=1", "/about/?x=1"],
    ["/__anglesite/preview/my-site-123//evil.example", "/evil.example"],
    ["/__anglesite/preview/my-site-123/\\evil.example", "/evil.example"],
  ])("%s remembers the site and goes to %s", async (path, location) => {
    const res = await send(get(path));
    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe(location);
    expect(res.headers.get("set-cookie")).toBe(
      "anglesite_site=my-site-123; Path=/; HttpOnly; Secure; SameSite=Lax",
    );
  });

  it("sends the other requests to the remembered site, as localhost", async () => {
    const cookie = `session_token=${TOKEN}; anglesite_site=my-site-123`;
    const res = await send(get("/@vite/client?t=1", { cookie, host: "worker.test" }));
    expect(await res.text()).toBe("from the container");
    expect(getByName).toHaveBeenCalledExactlyOnceWith("my-site-123");
    const forwarded: Request = sandbox.fetch.mock.calls[0][0];
    expect(forwarded.url).toBe("http://localhost:8080/@vite/client?t=1");
    expect(forwarded.headers.get("cookie")).toBe(cookie);
    expect(forwarded.headers.has("host")).toBe(false);
  });

  it.each([{}, { cookie: "anglesite_site=" }, { cookie: "anglesite_site=bad!" }])(
    "returns 404 without a remembered site (%o)",
    async (headers) => {
      expect((await send(get("/start", headers as Record<string, string>))).status).toBe(404);
      expect(getByName).not.toHaveBeenCalled();
    },
  );
});

describe("the MCP server", () => {
  it("gets the request with its token and body", async () => {
    await send(post("/__anglesite/mcp/my-site-123", { method: "tools/list" }, TOKEN));
    const forwarded: Request = sandbox.fetch.mock.calls[0][0];
    expect(forwarded.url).toBe("http://localhost:4399/mcp");
    expect(forwarded.method).toBe("POST");
    expect(forwarded.headers.get("authorization")).toBe(`Bearer ${TOKEN}`);
    expect(await forwarded.json()).toEqual({ method: "tools/list" });
  });

  it("returns 404 for a bad site ID", async () => {
    expect((await send(get("/__anglesite/mcp/bad!"))).status).toBe(404);
  });
});
