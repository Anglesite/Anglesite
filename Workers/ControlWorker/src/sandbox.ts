import { DurableObject } from "cloudflare:workers";
import type { StartBody, StatusResponse } from "./types.js";

/** Where the site's repository is cloned in the container. */
const SITE_DIR = "/workspace";
/** The Astro dev server, which only the auth proxy talks to. */
const ASTRO_PORT = 4321;
/** `in-guest/auth-proxy.ts`: the preview, behind the session cookie. */
export const PREVIEW_PORT = 8080;
/** `in-guest/mcp-server.ts`: the MCP server, behind the session token. */
export const MCP_PORT = 4399;

/** Cloudflare stops, and stops billing, a container this long after its last request. */
const INACTIVITY_TIMEOUT_MS = 10 * 60 * 1000;
const READY_TIMEOUT_MS = 30_000;

/**
 * `exec()` hands a process nothing but `PATH`, so the image's own `ENV` lines that the scripts in
 * it need are repeated here (container/Dockerfile).
 */
const GUEST_ENV = {
  HOME: "/root",
  ANGLESITE_HOME: "/opt/anglesite",
  NPM_CONFIG_CACHE: "/opt/anglesite/npm-cache",
  NPM_CONFIG_FUND: "false",
  NPM_CONFIG_AUDIT: "false",
  SITE_DIR,
};

export type StartResult =
  | { ok: true }
  | { ok: false; status: 500 | 504; error: string; exitCode?: number };

/** One site's container: the Astro dev server, the auth proxy in front of it, and the MCP server. */
export class Sandbox extends DurableObject {
  private lastStart: Promise<unknown> = Promise.resolve();
  /** Of the start that the container belongs to. Not known after the Durable Object restarts. */
  private token?: string;

  constructor(ctx: DurableObjectState, env: Cloudflare.Env) {
    super(ctx, env);
    // A restarted Durable Object finds its container still running, but without the timeout.
    if (ctx.container?.running) {
      const { container } = ctx;
      void ctx.blockConcurrencyWhile(() => container.setInactivityTimeout(INACTIVITY_TIMEOUT_MS));
    }
  }

  /** Clones the site into a new container and resolves once the preview and MCP server answer. */
  start(body: StartBody): Promise<StartResult> {
    // One at a time, so that a second start doesn't take the container away from the first.
    const result = this.lastStart.then(() => this.startContainer(body));
    this.lastStart = result.catch(() => {});
    return result;
  }

  /** Whether the preview and the MCP server answer. It never starts a container. */
  async status(): Promise<Omit<StatusResponse, "siteID">> {
    if (!this.container.running) return { previewReady: false, mcpReady: false };
    const [previewReady, mcpReady] = await Promise.all([
      this.answers(PREVIEW_PORT),
      this.answers(MCP_PORT),
    ]);
    return { previewReady, mcpReady };
  }

  /**
   * Stops the container, and with it the billing. A start that is under way then fails.
   *
   * With a token, only the container of that start: the app stops a start that a newer one has
   * replaced once it returns, and the container is then already the newer one's.
   */
  async stop(token?: string): Promise<void> {
    if (token && this.token && token !== this.token) return;
    if (this.container.running) await this.container.destroy();
  }

  /** Passes a request, or a WebSocket, on to the port of the container that its URL names. */
  override async fetch(request: Request): Promise<Response> {
    if (!this.container.running)
      return Response.json({ error: "the site is not running" }, { status: 503 });
    return this.container.getTcpPort(Number(new URL(request.url).port)).fetch(request);
  }

  private get container(): Container {
    const { container } = this.ctx;
    if (!container) throw new Error("no container is configured for this Durable Object");
    return container;
  }

  private async startContainer(body: StartBody): Promise<StartResult> {
    const { container } = this;
    // The processes of an earlier start hold the ports and know only the earlier token.
    await this.stop();
    this.token = body.token;
    container.start({
      image: container.images.devserver,
      instance: "standard-2",
      // For `git clone` and `npm ci`.
      enableInternet: true,
    });
    let result: StartResult | undefined;
    try {
      await container.setInactivityTimeout(INACTIVITY_TIMEOUT_MS);
      result = await this.boot(body);
      return result;
    } catch (e) {
      // stop() or a crash: every command and request to the container fails from then on.
      if (container.running) throw e;
      console.error("the container stopped during the start", e);
      const error = "the container stopped before the site was ready";
      return { ok: false, status: 500, error };
    } finally {
      // Nobody can use a container that didn't come up, and it is billed until it stops.
      if (!result?.ok) await this.stop();
    }
  }

  private async boot({ gitRemote, gitRef, token }: StartBody): Promise<StartResult> {
    const clone = await this.run(120, [
      "git", "clone", "--branch", gitRef, "--depth", "1", "--", gitRemote, SITE_DIR,
    ]);
    if (clone !== 0) return { ok: false, status: 500, error: "clone failed", exitCode: clone };

    const hydrate = await this.run(300, ["hydrate.sh", SITE_DIR]);
    if (hydrate !== 0)
      return { ok: false, status: 500, error: "hydrate failed", exitCode: hydrate };

    await this.serve("astro", ["start-dev-server.sh"], { PORT: String(ASTRO_PORT) });
    await this.serve("auth-proxy", ["node", "/opt/anglesite/in-guest/auth-proxy.ts"], {
      SESSION_TOKEN: token,
      UPSTREAM_PORT: String(ASTRO_PORT),
      PROXY_PORT: String(PREVIEW_PORT),
    });
    await this.serve("mcp-server", ["node", "/opt/anglesite/in-guest/mcp-server.ts"], {
      SESSION_TOKEN: token,
      MCP_PORT: String(MCP_PORT),
    });

    const deadline = Date.now() + READY_TIMEOUT_MS;
    const servers = [
      { name: "astro", port: ASTRO_PORT, error: "astro dev did not become ready in 30s" },
      { name: "auth-proxy", port: PREVIEW_PORT, error: "the preview did not become ready in 30s" },
      { name: "mcp-server", port: MCP_PORT, error: "the MCP server did not become ready in 30s" },
    ];
    for (const { name, port, error } of servers) {
      while (!(await this.answers(port))) {
        if (!this.container.running) throw new Error(`no container while waiting for ${name}`);
        if (Date.now() >= deadline) {
          await this.run(10, ["tail", "-n", "50", logFile(name)]);
          return { ok: false, status: 504, error };
        }
        await scheduler.wait(500);
      }
    }
    return { ok: true };
  }

  /** Runs a command to its end, writes its output to the Worker's log, and returns its exit code. */
  private async run(timeoutSeconds: number, command: string[]): Promise<number> {
    const process = await this.container.exec(
      ["timeout", "--kill-after=5", String(timeoutSeconds), ...command],
      // Without a terminal, git would fail on a private repository anyway; this makes it say why.
      { cwd: "/", env: { ...GUEST_ENV, GIT_TERMINAL_PROMPT: "0" }, stderr: "combined" },
    );
    const { exitCode, stdout } = await process.output();
    const log = exitCode === 0 ? console.log : console.error;
    log(`${command[0]} exited with ${exitCode}\n${new TextDecoder().decode(stdout)}`);
    return exitCode;
  }

  /** Starts a server that outlives this request. Its output goes to a file in the container. */
  private async serve(name: string, command: string[], env: Record<string, string>) {
    await this.container.exec(
      ["sh", "-c", 'log=$1; shift; exec "$@" >"$log" 2>&1', "sh", logFile(name), ...command],
      { cwd: SITE_DIR, env: { ...GUEST_ENV, ...env }, stdout: "ignore", stderr: "ignore" },
    );
  }

  /** Whether anything answers HTTP on the port. A 401 or an error page is an answer too. */
  private async answers(port: number): Promise<boolean> {
    try {
      const response = await this.container.getTcpPort(port).fetch(`http://localhost:${port}/`, {
        redirect: "manual",
        signal: AbortSignal.timeout(5_000),
      });
      await response.body?.cancel();
      return true;
    } catch {
      return false;
    }
  }
}

function logFile(name: string): string {
  return `/var/log/anglesite-${name}.log`;
}
