/**
 * Read tokens for contacts' feed readers (#1571): a small OAuth/IndieAuth authorization server,
 * separate from the site owner's own `/authorize` + `/token`, that lets a contact's app get a
 * read-only Bearer token for this site's restricted posts.
 *
 * `/contacts/signin` already proves who a visitor is and starts a browser session, but a feed
 * reader polls from a server and has no browser cookie. Here the same proof ends in a token:
 *
 * 1. The app sends the contact's browser to `/contacts/authorize` with PKCE and `scope=read`.
 * 2. Without a session, the browser goes through `/contacts/signin` first and comes back.
 * 3. The contact approves the app on a consent page, and the app redeems the code at
 *    `/contacts/token`.
 *
 * `@dwk/indieauth` does the protocol work (validation, single-use codes, PKCE, revocation). This
 * module decides who may approve and keeps these tokens apart from the owner's: they are signed
 * with their own derived secret and carry their own issuer, so none of them is accepted at
 * `/micropub`, `/microsub` or `/mcp`, and an owner token is never accepted here. Codes do share
 * `AUTH_DB` with the owner's, so a contact can redeem one at the owner's `/token`. What comes back
 * names the contact, not the owner, and each owner endpoint rejects it for that.
 *
 * @see docs/superpowers/specs/2026-12-22-private-feed-sign-in-design.md
 */

import {
  canonicalizeProfileUrl,
  createIndieAuth,
  createIndieAuthStore,
  verifyAccessToken,
  type AuthorizationRequest,
} from "@dwk/indieauth";
import { isAllowedReader, normalizeReaderIdentity } from "./reader-identity.ts";
import { readReaderSessionCookie, verifyReaderSessionToken } from "./reader-session.ts";
import { escapeHTML } from "./render-utils.ts";
import { deriveSecret, signPayload, verifyPayload } from "./token-signing.ts";

/** Bindings this module needs. */
export interface ReaderTokenEnv {
  readonly TOKEN_SIGNING_KEY: string;
  readonly AUTH_DB: D1Database;
  readonly SOCIAL_KV?: { get(key: string): Promise<string | null> };
}

/** Where the authorization server's endpoints live. */
export const READER_AUTHORIZE_PATH = "/contacts/authorize";
export const READER_TOKEN_PATH = "/contacts/token";
export const READER_REVOCATION_PATH = "/contacts/revocation";
export const READER_METADATA_PATH = "/contacts/oauth-authorization-server";

const READ_SCOPE = "read";
const TOKEN_SECRET_PURPOSE = "reader-access-token";
const CONSENT_PURPOSE = "reader-token-consent";
const CONSENT_TTL_SECONDS = 300;
/** Same lifetime as the browser session (`reader-session.ts`): both are the same sign-in. */
const TOKEN_LIFETIME_SECONDS = 2_592_000;

/** The issuer in these tokens. Never the bare origin, which is the owner's authorization server. */
function readerIssuer(origin: string): string {
  return `${origin}/contacts`;
}

/** Everything the contact approves, so an approval can't be replayed for another request. */
interface ReaderConsent {
  readonly v: 1;
  readonly exp: number;
  readonly me: string;
  readonly clientId: string;
  readonly redirectUri: string;
  readonly state: string;
  readonly codeChallenge: string;
  readonly scope: string;
  readonly resources: readonly string[];
}

function consentFor(request: AuthorizationRequest, me: string, exp: number): ReaderConsent {
  return {
    v: 1,
    exp,
    me,
    clientId: request.clientId,
    redirectUri: request.redirectUri,
    state: request.state,
    codeChallenge: request.codeChallenge,
    scope: request.scope,
    resources: [...(request.resources ?? [])],
  };
}

/** Sign the approval that the consent page's Allow link carries. */
export async function createReaderConsent(
  request: AuthorizationRequest,
  me: string,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<string> {
  const consent = consentFor(request, me, now + CONSENT_TTL_SECONDS);
  return signPayload(new TextEncoder().encode(JSON.stringify(consent)), signingKey, CONSENT_PURPOSE);
}

/** Whether `token` is a live approval of exactly this request by exactly this reader. */
export async function verifyReaderConsent(
  token: string,
  request: AuthorizationRequest,
  me: string,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<boolean> {
  const decoded = await verifyPayload(token, signingKey, CONSENT_PURPOSE);
  const exp = (decoded as { exp?: unknown } | null)?.exp;
  if (typeof exp !== "number" || exp <= now) return false;
  return JSON.stringify(decoded) === JSON.stringify(consentFor(request, me, exp));
}

function page(title: string, body: string, status: number): Response {
  return new Response(
    `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>${escapeHTML(title)}</title></head><body><main>
<h1>${escapeHTML(title)}</h1>
${body}
</main></body></html>`,
    {
      status,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
        "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
        "referrer-policy": "no-referrer",
        "x-content-type-options": "nosniff",
      },
    },
  );
}

/**
 * Ask the signed-in contact to approve the app. Never skipped: any website can send a contact's
 * browser here, so a session alone must not hand out a token.
 *
 * Allow is a link, not a form. The page that carries its signed approval can't be read by another
 * site or shown in a frame, so the approval can't be forged, and a form's submission would be
 * blocked by `form-action` in some browsers when the app's redirect leaves this site.
 */
async function consentPage(
  httpRequest: Request,
  request: AuthorizationRequest,
  me: string,
  signingKey: string,
): Promise<Response> {
  const approve = new URL(httpRequest.url);
  approve.searchParams.set("consent", await createReaderConsent(request, me, signingKey));
  return page(
    "Allow this app to read posts?",
    `<p><strong>${escapeHTML(new URL(request.clientId).host)}</strong> wants to read the posts that ${escapeHTML(new URL(httpRequest.url).host)} shares with contacts.</p>
<p>You're signed in as ${escapeHTML(me)}. The app can read posts for 30 days. It can't change anything.</p>
<p><a class="button" href="${escapeHTML(approve.pathname + approve.search)}">Allow</a></p>
<p>If you didn't start this, close this page.</p>`,
    200,
  );
}

/** Send the browser through the sign-in this site already has, then back to this same request. */
function signinRedirect(httpRequest: Request, request: AuthorizationRequest): Response {
  const url = new URL(httpRequest.url);
  url.searchParams.delete("consent");
  const signin = new URL("/contacts/signin", url.origin);
  if (request.me) signin.searchParams.set("me", request.me);
  signin.searchParams.set("redirect", url.pathname + url.search);
  return new Response(null, {
    status: 302,
    headers: { location: signin.toString(), "cache-control": "no-store" },
  });
}

/** Tell the app its request can't lead to a token, before the contact is asked for anything. */
function scopeError(request: AuthorizationRequest, issuer: string): Response {
  const url = new URL(request.redirectUri);
  url.searchParams.set("error", "invalid_scope");
  url.searchParams.set("error_description", "the only scope here is `read`");
  url.searchParams.set("state", request.state);
  url.searchParams.set("iss", issuer);
  return new Response(null, { status: 302, headers: { location: url.toString(), "cache-control": "no-store" } });
}

/** The normalized identity the request's `me` hint names; `undefined` when there is no usable hint. */
function hintedReader(request: AuthorizationRequest): string | undefined {
  if (!request.me) return undefined;
  try {
    return normalizeReaderIdentity(request.me);
  } catch {
    return undefined;
  }
}

/** Handles all four `/contacts/*` authorization-server endpoints. */
export async function handleReaderAuthorizationServer(
  request: Request,
  env: ReaderTokenEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const { origin, pathname } = new URL(request.url);
  const issuer = readerIssuer(origin);
  const endpoints = {
    authorizationEndpoint: `${origin}${READER_AUTHORIZE_PATH}`,
    tokenEndpoint: `${origin}${READER_TOKEN_PATH}`,
    revocationEndpoint: `${origin}${READER_REVOCATION_PATH}`,
  };

  if (pathname === READER_METADATA_PATH) {
    // Not the library's own document: that one advertises DPoP, which these tokens don't use.
    return new Response(
      JSON.stringify({
        issuer,
        authorization_endpoint: endpoints.authorizationEndpoint,
        token_endpoint: endpoints.tokenEndpoint,
        revocation_endpoint: endpoints.revocationEndpoint,
        revocation_endpoint_auth_methods_supported: ["none"],
        authorization_response_iss_parameter_supported: true,
        grant_types_supported: ["authorization_code"],
        response_types_supported: ["code"],
        code_challenge_methods_supported: ["S256"],
        token_endpoint_auth_methods_supported: ["none"],
        scopes_supported: [READ_SCOPE],
      }),
      { headers: { "content-type": "application/json" } },
    );
  }

  const handler = createIndieAuth({
    baseUrl: origin,
    issuer,
    ...endpoints,
    metadataEndpoint: `${origin}${READER_METADATA_PATH}`,
    scopesSupported: [READ_SCOPE],
    accessTokenLifetimeSeconds: TOKEN_LIFETIME_SECONDS,
    bearerTokens: {},
    resourceIndicatorPolicy: (resource) => new URL(resource).origin === origin,
    async approveAuthorization(authorization, httpRequest) {
      if (!authorization.scopes.includes(READ_SCOPE)) return scopeError(authorization, issuer);
      const cookie = readReaderSessionCookie(httpRequest);
      const session = cookie === null ? null : await verifyReaderSessionToken(cookie, env.TOKEN_SIGNING_KEY);
      const hinted = hintedReader(authorization);
      if (session === null || (hinted !== undefined && hinted !== session.me)) {
        return signinRedirect(httpRequest, authorization);
      }
      const me = `https://${session.me}`;
      if (!(await isAllowedReader(env, me))) {
        return page(
          "You can't read these posts",
          "<p>You're signed in, but this site doesn't have you as a contact.</p>",
          403,
        );
      }
      const consent = new URL(httpRequest.url).searchParams.get("consent");
      if (consent === null || !(await verifyReaderConsent(consent, authorization, session.me, env.TOKEN_SIGNING_KEY))) {
        return consentPage(httpRequest, authorization, session.me, env.TOKEN_SIGNING_KEY);
      }
      // The session holds the contact-list form of the identity, with no scheme or trailing slash.
      // Answer with the address the app asked about, so that it recognizes its own user.
      const asked = authorization.me === undefined ? null : canonicalizeProfileUrl(authorization.me);
      return { me: asked ?? me, scopes: authorization.scopes };
    },
  });

  // The gate accepts plain Bearer tokens only, so a client that offers DPoP gets one of those and
  // reads that from `token_type`, as with any server that doesn't support DPoP (RFC 9449 §5).
  const headers = new Headers(request.headers);
  headers.delete("DPoP");
  return handler(
    new Request(request, { headers }),
    { AUTH_DB: env.AUTH_DB, TOKEN_SIGNING_KEY: await deriveSecret(env.TOKEN_SIGNING_KEY, TOKEN_SECRET_PURPOSE) },
    ctx,
  );
}

/**
 * The normalized identity behind a request's Bearer token, or `null` when it doesn't grant reading.
 * The contact list is checked on every request, so removing a contact ends their app's access as
 * soon as the list is pushed, without waiting for the token to expire.
 */
export async function verifyReaderBearer(request: Request, env: ReaderTokenEnv): Promise<string | null> {
  const token = /^Bearer +(\S+)$/i.exec(request.headers.get("Authorization")?.trim() ?? "")?.[1];
  if (token === undefined) return null;
  const secret = await deriveSecret(env.TOKEN_SIGNING_KEY, TOKEN_SECRET_PURPOSE);
  const result = await verifyAccessToken(token, secret, { issuer: readerIssuer(new URL(request.url).origin) });
  if (!result.valid || result.claims.cnf !== undefined) return null;
  if (!result.claims.scope.split(/\s+/).includes(READ_SCOPE)) return null;
  const now = Math.floor(Date.now() / 1000);
  if (!(await createIndieAuthStore({ AUTH_DB: env.AUTH_DB }).isTokenActive(result.claims.jti, now))) return null;
  if (!(await isAllowedReader(env, result.claims.sub))) return null;
  return normalizeReaderIdentity(result.claims.sub);
}
