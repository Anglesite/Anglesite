import { authorized } from "./auth.js";
import { MCP_PORT, PREVIEW_PORT, Sandbox } from "./sandbox.js";
import type { StartResponse, StatusResponse } from "./types.js";
import {
  isValidationError,
  isValidSiteID,
  validateStartBody,
  validateStatusBody,
  validateStopBody,
  type ValidationError,
} from "./validation.js";

export { Sandbox };

const CONTROL_PATHS = ["/start", "/status", "/stop"];
/** `/__anglesite/mcp/<siteID>` and `/__anglesite/preview/<siteID>[/<page>]`. */
const SITE_PATH = /^\/__anglesite\/(mcp|preview)\/([^/]+)(\/.*)?$/;
const SITE_COOKIE = "anglesite_site";

const json = (data: unknown, status = 200) => Response.json(data, { status });

const badRequest = ({ message, field }: ValidationError) => json({ error: message, field }, 400);

export default {
  async fetch(request: Request, env: Cloudflare.Env, ctx: ExecutionContext): Promise<Response> {
    try {
      // Also for a browser, so that opening the Worker's address shows what is left to do.
      if (!env.CONTROL_API_SECRET)
        return json({ error: "CONTROL_API_SECRET not configured" }, 503);
      const url = new URL(request.url);
      if (request.method === "POST" && CONTROL_PATHS.includes(url.pathname))
        return await control(request, url, env, ctx);
      return await site(request, url, ctx);
    } catch (e) {
      console.error("worker unhandled error", e);
      return json({ error: "internal error" }, 500);
    }
  },
};

/** The three calls of the app, behind the key that the owner set (`HTTPSandboxControlClient`). */
async function control(
  request: Request,
  url: URL,
  env: Cloudflare.Env,
  ctx: ExecutionContext,
): Promise<Response> {
  if (!authorized(request, env.CONTROL_API_SECRET)) return json({ error: "unauthorized" }, 401);

  const body = await request.json();
  if (url.pathname === "/start") {
    const parsed = validateStartBody(body);
    if (isValidationError(parsed)) return badRequest(parsed);
    const result = await ctx.exports.Sandbox.getByName(parsed.siteID).start(parsed);
    if (!result.ok) return json({ error: result.error, exitCode: result.exitCode }, result.status);
    const response: StartResponse = {
      previewURL: `${url.origin}/__anglesite/preview/${parsed.siteID}`,
      mcpURL: `${url.origin}/__anglesite/mcp/${parsed.siteID}`,
    };
    return json(response);
  }
  if (url.pathname === "/status") {
    const parsed = validateStatusBody(body);
    if (isValidationError(parsed)) return badRequest(parsed);
    const status = await ctx.exports.Sandbox.getByName(parsed.siteID).status();
    const response: StatusResponse = { siteID: parsed.siteID, ...status };
    return json(response);
  }
  const parsed = validateStopBody(body);
  if (isValidationError(parsed)) return badRequest(parsed);
  await ctx.exports.Sandbox.getByName(parsed.siteID).stop(parsed.token);
  return json({ stopped: true });
}

/**
 * Everything else goes to a site's container, whose two servers check the session token.
 *
 * A dev server asks for its files at the root (`/@vite/client`), and a workers.dev Worker has only
 * one hostname. So the preview address sets a cookie that names the site, and goes to the root.
 */
async function site(request: Request, url: URL, ctx: ExecutionContext): Promise<Response> {
  const [, kind, siteID, page = "/"] = SITE_PATH.exec(url.pathname) ?? [];
  if (siteID !== undefined && !isValidSiteID(siteID)) return json({ error: "not found" }, 404);

  if (kind === "mcp") return forward(request, siteID, MCP_PORT, `/mcp${url.search}`, ctx);
  if (kind === "preview") {
    return new Response(null, {
      status: 302,
      headers: {
        // `page` starts with one slash: with two, the browser would go to another host.
        location: `${page.replace(/^\/+/, "/")}${url.search}`,
        "set-cookie": `${SITE_COOKIE}=${siteID}; Path=/; HttpOnly; Secure; SameSite=Lax`,
      },
    });
  }

  const cookieSite = siteFromCookie(request.headers.get("cookie"));
  if (!cookieSite) return json({ error: "not found" }, 404);
  return forward(request, cookieSite, PREVIEW_PORT, `${url.pathname}${url.search}`, ctx);
}

function forward(
  request: Request,
  siteID: string,
  port: number,
  path: string,
  ctx: ExecutionContext,
): Promise<Response> {
  const forwarded = new Request(`http://localhost:${port}${path}`, request);
  // Vite answers only to hosts it knows. Without this header, the request says `localhost`.
  forwarded.headers.delete("host");
  return ctx.exports.Sandbox.getByName(siteID).fetch(forwarded);
}

function siteFromCookie(header: string | null): string | undefined {
  for (const part of (header ?? "").split(";")) {
    const [name, value] = part.trim().split("=", 2);
    if (name === SITE_COOKIE && value && isValidSiteID(value)) return value;
  }
  return undefined;
}
