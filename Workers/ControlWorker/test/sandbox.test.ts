import { beforeEach, describe, expect, it, vi } from "vitest";
import { Sandbox } from "../src/sandbox.js";

const TOKEN = "a".repeat(64);
const BODY = {
  siteID: "my-site-123",
  gitRemote: "https://github.com/owner/repo.git",
  gitRef: "main",
  token: TOKEN,
};

type Exec = { command: string[]; cwd?: string; env?: Record<string, string> };

/** The part of `ctx.container` that the class uses. A stopped one refuses commands and requests. */
class FakeContainer {
  running = false;
  images = { devserver: "registry.cloudflare.com/account/devserver@sha256:0" };
  execs: Exec[] = [];
  /** Exit codes by program name; anything else exits with 0. */
  exitCodes: Record<string, number> = {};
  /** Ports that something answers on once the servers have been started. */
  openPorts = new Set([4321, 8080, 4399]);
  requests: string[] = [];

  start = vi.fn(() => {
    if (this.running) throw new Error("start() cannot be called on a container that is running");
    this.running = true;
  });
  destroy = vi.fn(async () => {
    this.running = false;
  });
  setInactivityTimeout = vi.fn(async (_ms: number) => {});

  async exec(command: string[], options: Omit<Exec, "command">) {
    if (!this.running) throw new Error("the container is not running");
    this.execs.push({ command, ...options });
    const program = command[0] === "timeout" ? command[3] : command[0];
    const exitCode = this.exitCodes[program] ?? 0;
    return { output: async () => ({ exitCode, stdout: new ArrayBuffer(0) }) };
  }

  getTcpPort(port: number) {
    return {
      fetch: async (input: string | Request) => {
        if (!this.running || !this.openPorts.has(port)) throw new Error("connection refused");
        this.requests.push(typeof input === "string" ? input : input.url);
        return new Response("unauthorized", { status: 401 });
      },
    };
  }

  /** The programs of the servers, without the shell that sends their output to a file. */
  get servers() {
    return this.execs
      .filter(({ command }) => command[0] === "sh")
      .map(({ command, cwd, env }) => ({ command: command.slice(5), cwd, env }));
  }
}

let container: FakeContainer;

function makeSandbox() {
  const ctx = { container, blockConcurrencyWhile: (work: () => Promise<unknown>) => work() };
  return new Sandbox(ctx as unknown as DurableObjectState, {});
}

beforeEach(() => {
  vi.restoreAllMocks();
  vi.spyOn(console, "log").mockImplementation(() => {});
  container = new FakeContainer();
  // Time passes only when the class waits.
  let now = 0;
  vi.spyOn(Date, "now").mockImplementation(() => now);
  vi.stubGlobal("scheduler", {
    wait: async (ms: number) => {
      now += ms;
    },
  });
});

describe("start", () => {
  it("starts the image of the config, with Internet access and a limit on idle time", async () => {
    expect(await makeSandbox().start(BODY)).toEqual({ ok: true });
    expect(container.start).toHaveBeenCalledExactlyOnceWith({
      image: container.images.devserver,
      instance: "standard-2",
      enableInternet: true,
    });
    expect(container.setInactivityTimeout).toHaveBeenCalledWith(600_000);
    expect(container.running).toBe(true);
  });

  it("clones the branch, without a shell, and then installs the packages", async () => {
    await makeSandbox().start({ ...BODY, gitRef: "feature/x" });
    const [clone, hydrate] = container.execs;
    expect(clone.command.slice(3)).toEqual([
      "git", "clone", "--branch", "feature/x", "--depth", "1", "--", BODY.gitRemote, "/workspace",
    ]);
    expect(clone.env?.GIT_TERMINAL_PROMPT).toBe("0");
    expect(hydrate.command.slice(3)).toEqual(["hydrate.sh", "/workspace"]);
    // exec() passes on nothing of the image's environment but PATH.
    expect(hydrate.env).toMatchObject({
      HOME: "/root",
      NPM_CONFIG_CACHE: "/opt/anglesite/npm-cache",
    });
  });

  it("starts the dev server and the two servers that check the session token", async () => {
    await makeSandbox().start(BODY);
    expect(container.servers).toEqual([
      {
        command: ["start-dev-server.sh"],
        cwd: "/workspace",
        env: expect.objectContaining({ PORT: "4321", SITE_DIR: "/workspace" }),
      },
      {
        command: ["node", "/opt/anglesite/in-guest/auth-proxy.ts"],
        cwd: "/workspace",
        env: expect.objectContaining({
          SESSION_TOKEN: TOKEN,
          UPSTREAM_PORT: "4321",
          PROXY_PORT: "8080",
        }),
      },
      {
        command: ["node", "/opt/anglesite/in-guest/mcp-server.ts"],
        cwd: "/workspace",
        env: expect.objectContaining({ SESSION_TOKEN: TOKEN, MCP_PORT: "4399" }),
      },
    ]);
    // The site's own code runs in the dev server, which has no need for the token.
    expect(container.servers[0].env).not.toHaveProperty("SESSION_TOKEN");
  });

  it("replaces a container that an earlier start left running", async () => {
    const sandbox = makeSandbox();
    await sandbox.start(BODY);
    expect(await sandbox.start(BODY)).toEqual({ ok: true });
    expect(container.destroy).toHaveBeenCalledTimes(1);
    expect(container.start).toHaveBeenCalledTimes(2);
  });

  it("runs two starts one after the other", async () => {
    const sandbox = makeSandbox();
    const results = await Promise.all([sandbox.start(BODY), sandbox.start(BODY)]);
    expect(results).toEqual([{ ok: true }, { ok: true }]);
  });

  it.each([
    ["git", 128, "clone failed"],
    ["hydrate.sh", 1, "hydrate failed"],
  ])("reports a failed %s, and stops the container", async (program, exitCode, error) => {
    container.exitCodes[program] = exitCode;
    expect(await makeSandbox().start(BODY)).toEqual({ ok: false, status: 500, error, exitCode });
    expect(container.running).toBe(false);
  });

  it.each([
    [4321, "astro dev did not become ready in 30s"],
    [8080, "the preview did not become ready in 30s"],
    [4399, "the MCP server did not become ready in 30s"],
  ])("gives up when nothing answers on port %i, and stops the container", async (port, error) => {
    container.openPorts.delete(port);
    expect(await makeSandbox().start(BODY)).toEqual({ ok: false, status: 504, error });
    expect(container.running).toBe(false);
  });

  it("says at once that the container is gone, instead of waiting for it", async () => {
    container.openPorts.clear();
    const wait = vi.fn(async () => container.destroy());
    vi.stubGlobal("scheduler", { wait });
    vi.spyOn(console, "error").mockImplementation(() => {});
    expect(await makeSandbox().start(BODY)).toEqual({
      ok: false,
      status: 500,
      error: "the container stopped before the site was ready",
    });
    expect(wait).toHaveBeenCalledTimes(1);
  });

  it("stops the container when a command can't run at all, and can start again", async () => {
    const sandbox = makeSandbox();
    vi.spyOn(container, "exec").mockRejectedValueOnce(new Error("exploded"));
    await expect(sandbox.start(BODY)).rejects.toThrow("exploded");
    expect(container.running).toBe(false);
    expect(await sandbox.start(BODY)).toEqual({ ok: true });
  });
});

describe("status", () => {
  it("says no, without starting a container, when none is running", async () => {
    expect(await makeSandbox().status()).toEqual({ previewReady: false, mcpReady: false });
    expect(container.start).not.toHaveBeenCalled();
  });

  it("asks the preview and the MCP server separately, and takes a 401 as an answer", async () => {
    container.running = true;
    container.openPorts.delete(4399);
    expect(await makeSandbox().status()).toEqual({ previewReady: true, mcpReady: false });
  });
});

describe("stop", () => {
  it("destroys a running container, and leaves a stopped one alone", async () => {
    const sandbox = makeSandbox();
    await sandbox.stop();
    expect(container.destroy).not.toHaveBeenCalled();
    container.running = true;
    await sandbox.stop();
    expect(container.running).toBe(false);
  });
});

describe("stop with a token", () => {
  const NEWER = { ...BODY, token: "b".repeat(64) };

  it("leaves the container of a newer start alone, also while that is still booting", async () => {
    const sandbox = makeSandbox();
    await sandbox.start(BODY);
    const newer = sandbox.start(NEWER);
    await vi.waitFor(() => expect(container.start).toHaveBeenCalledTimes(2));
    container.destroy.mockClear();
    await sandbox.stop(TOKEN);
    expect(container.destroy).not.toHaveBeenCalled();
    expect(await newer).toEqual({ ok: true });
    await sandbox.stop(TOKEN);
    expect(container.running).toBe(true);
    await sandbox.stop(NEWER.token);
    expect(container.running).toBe(false);
  });

  it("stops a container whose token a restart of the Durable Object forgot", async () => {
    container.running = true;
    await makeSandbox().stop(TOKEN);
    expect(container.running).toBe(false);
  });
});

describe("fetch", () => {
  it("passes a request on to the port in its URL", async () => {
    container.running = true;
    const response = await makeSandbox().fetch(new Request("http://localhost:8080/about?x=1"));
    expect(response.status).toBe(401);
    expect(container.requests).toEqual(["http://localhost:8080/about?x=1"]);
  });

  it("answers 503 when the container has stopped", async () => {
    const response = await makeSandbox().fetch(new Request("http://localhost:8080/"));
    expect(response.status).toBe(503);
  });
});

it("sets the idle limit again when the Durable Object restarts beside a running container", () => {
  container.running = true;
  makeSandbox();
  expect(container.setInactivityTimeout).toHaveBeenCalledWith(600_000);
});
