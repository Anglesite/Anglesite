// Zoho OAuth token proxy (#2380), deployed to zoho.anglesite.dwk.io.
//
// Anglesite signs an owner in to Zoho with Zoho's device flow so it can read the domain's DKIM
// key from the Zoho Mail API. Zoho requires the client secret for the token and refresh calls
// (https://www.zoho.com/accounts/protocol/oauth/devices/polling-request.html,
// https://www.zoho.com/accounts/protocol/oauth/web-apps/access-token-expiry.html). A secret in
// the app could be extracted, so this Worker holds it and makes those calls for the app.
//
// Rules:
// - It talks only to the Zoho accounts servers in ACCOUNTS_HOSTS, chosen by a region key. A
//   request can't name another host.
// - It passes Zoho's JSON answer back unchanged and stores nothing.
// - It never logs a request body or a response body: both carry codes and tokens.

export interface Env {
  ZOHO_CLIENT_ID: string;
  ZOHO_CLIENT_SECRET: string;
}

/// Zoho accounts server per region, from https://www.zoho.com/accounts/protocol/oauth/multi-dc.html.
/// Keys are the `location` / `user_location` values Zoho returns. Keep this list the same as
/// `ZohoRegion` in Sources/AnglesiteCore/Cloudflare/ZohoSignIn.swift (ZohoSignInTests checks): a
/// region needs a known Mail API server too, so a region the app can't use isn't accepted here.
export const ACCOUNTS_HOSTS: Record<string, string> = {
  us: "accounts.zoho.com",
  eu: "accounts.zoho.eu",
  in: "accounts.zoho.in",
  au: "accounts.zoho.com.au",
  jp: "accounts.zoho.jp",
  ca: "accounts.zohocloud.ca",
  sa: "accounts.zoho.sa",
  cn: "accounts.zoho.com.cn",
};

/// The scopes the app may ask for: read the account (for the organization id) and manage the
/// organization's domains (DKIM). Anything else is refused.
export const ALLOWED_SCOPES = new Set([
  "ZohoMail.accounts.READ",
  "ZohoMail.organization.domains.ALL",
  "ZohoMail.organization.domains.READ",
  "ZohoMail.organization.domains.UPDATE",
]);

const MAX_BODY_BYTES = 8 * 1024;

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

function problem(error: string, status: number): Response {
  return json({ error }, status);
}

async function readForm(request: Request): Promise<URLSearchParams | Response> {
  const type = request.headers.get("content-type") ?? "";
  if (!type.startsWith("application/x-www-form-urlencoded")) {
    return problem("unsupported_content_type", 415);
  }
  // Refuse a declared large body before reading it; the check after reading covers chunked bodies.
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_BODY_BYTES) return problem("body_too_large", 413);
  const text = await request.text();
  if (new TextEncoder().encode(text).length > MAX_BODY_BYTES) {
    return problem("body_too_large", 413);
  }
  return new URLSearchParams(text);
}

/// Posts `fields` to `https://<host><path>` and returns Zoho's answer unchanged.
async function forward(host: string, path: string, fields: Record<string, string>): Promise<Response> {
  let upstream: Response;
  try {
    upstream = await fetch(`https://${host}${path}`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
      body: new URLSearchParams(fields).toString(),
    });
  } catch {
    return problem("upstream_unreachable", 502);
  }
  const text = await upstream.text();
  return new Response(text, {
    status: upstream.status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const path = new URL(request.url).pathname;
    const routes = ["/device/code", "/device/token", "/refresh"];
    if (!routes.includes(path)) return problem("not_found", 404);
    if (request.method !== "POST") {
      const response = problem("method_not_allowed", 405);
      response.headers.set("allow", "POST");
      return response;
    }
    if (!env.ZOHO_CLIENT_ID || !env.ZOHO_CLIENT_SECRET) return problem("not_configured", 503);

    const form = await readForm(request);
    if (form instanceof Response) return form;

    // The first step always starts at the US server; Zoho answers `other_dc` with the owner's
    // region while polling, and the app polls that region from then on.
    const region = path === "/device/code" ? "us" : (form.get("region") ?? "");
    // Own keys only: a key like `__proto__` must not reach the object's prototype.
    const host = Object.hasOwn(ACCOUNTS_HOSTS, region) ? ACCOUNTS_HOSTS[region] : undefined;
    if (!host) return problem("unknown_region", 400);

    if (path === "/device/code") {
      const scopes = (form.get("scope") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
      if (scopes.length === 0 || !scopes.every((s) => ALLOWED_SCOPES.has(s))) {
        return problem("scope_not_allowed", 400);
      }
      // No secret on this call: Zoho doesn't take one here.
      return forward(host, "/oauth/v3/device/code", {
        client_id: env.ZOHO_CLIENT_ID,
        grant_type: "device_request",
        scope: scopes.join(","),
        access_type: "offline",
      });
    }

    if (path === "/device/token") {
      const code = form.get("device_code") ?? "";
      if (!code) return problem("missing_device_code", 400);
      return forward(host, "/oauth/v3/device/token", {
        client_id: env.ZOHO_CLIENT_ID,
        client_secret: env.ZOHO_CLIENT_SECRET,
        grant_type: "device_token",
        code,
      });
    }

    const refreshToken = form.get("refresh_token") ?? "";
    if (!refreshToken) return problem("missing_refresh_token", 400);
    return forward(host, "/oauth/v2/token", {
      client_id: env.ZOHO_CLIENT_ID,
      client_secret: env.ZOHO_CLIENT_SECRET,
      grant_type: "refresh_token",
      refresh_token: refreshToken,
    });
  },
};
