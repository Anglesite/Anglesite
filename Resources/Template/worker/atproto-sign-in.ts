/**
 * Sign-in for a site's contacts with a Bluesky handle, or any other Atmosphere account (#1237).
 *
 * `@dwk/atproto-oauth` proves that the visitor controls the account and keeps its own session. This
 * module decides when a site offers that, and gives the visitor's account to the read gate. An
 * account is known by its DID, which never changes. Its handle is only for display: a handle can
 * move to another person.
 */

import {
  createAtprotoOauth,
  createAtprotoSessionReader,
  type AtprotoSession,
  type SignInErrorCode,
} from "@dwk/atproto-oauth";

/** Bindings this module needs. */
export interface AtprotoSignInEnv {
  /**
   * `"true"` while the owner lets contacts sign in this way. `AUTH_DB` is there for other features
   * too, so it can't tell whether this one is on.
   */
  readonly ATPROTO_SIGN_IN?: string;
  readonly AUTH_DB?: D1Database;
}

/** Where the sign-in form posts to. */
export const ATPROTO_LOGIN_PATH = "/atproto/login";

type Active = { readonly baseUrl: string; readonly env: { readonly AUTH_DB: D1Database } };

/**
 * The site address and database to sign in with, or `null` when the feature is off. It is also off
 * on an address where the protocol doesn't allow a sign-in: plain HTTP, or an address with a port.
 */
function active(request: Request, env: AtprotoSignInEnv): Active | null {
  if (env.ATPROTO_SIGN_IN?.trim() !== "true" || !env.AUTH_DB) return null;
  const { origin, protocol, port } = new URL(request.url);
  return protocol === "https:" && port === "" ? { baseUrl: origin, env: { AUTH_DB: env.AUTH_DB } } : null;
}

/** Whether a page at this address can offer the sign-in. */
export function offersAtprotoSignIn(request: Request, env: AtprotoSignInEnv): boolean {
  return active(request, env) !== null;
}

/** The package's endpoints (`/oauth-client-metadata.json` and `/atproto/*`), or `null` when the feature is off. */
export async function handleAtprotoSignIn(
  request: Request,
  env: AtprotoSignInEnv,
  ctx: ExecutionContext,
): Promise<Response | null> {
  const site = active(request, env);
  return site && createAtprotoOauth({ baseUrl: site.baseUrl })(request, site.env, ctx);
}

/** The account a visitor signed in with, or `null`. */
export async function signedInAccount(request: Request, env: AtprotoSignInEnv): Promise<AtprotoSession | null> {
  const site = active(request, env);
  return site && createAtprotoSessionReader({ baseUrl: site.baseUrl })(request, site.env);
}

const MESSAGES: Readonly<Record<SignInErrorCode, string>> = {
  invalid_handle: "That doesn't look like a handle. A handle looks like alice.bsky.social.",
  handle_not_found: "Couldn't find an account with that handle.",
  server_error: "Your account's server didn't answer as expected. Please try again.",
  access_denied: "The sign-in was cancelled.",
  verification_failed: "Couldn't confirm that the account is yours. Please try again.",
};

/** What to tell a visitor about the error code that the package puts in the page address. */
export function atprotoErrorMessage(code: string | null): string | undefined {
  return code !== null && Object.hasOwn(MESSAGES, code) ? MESSAGES[code as SignInErrorCode] : undefined;
}
