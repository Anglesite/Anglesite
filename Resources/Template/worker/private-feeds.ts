/**
 * Private feeds in the Reader (#1571): the tokens that open the feeds a friend shares only with
 * contacts, and which followed feeds still ask for a sign-in.
 *
 * The app does the sign-in (`PrivateFeedSignIn`, Swift) and sends the token to
 * `/microsub/private-feeds`. From then on `@dwk/microsub` polls the feed with it, through the
 * `fetch` that {@link createPrivateFeedFetch} gives that package.
 *
 * @see docs/superpowers/specs/2026-12-22-private-feed-sign-in-design.md §6
 */

import { authorize, createMicrosubStore, resolveConfig, type FetchLike } from "@dwk/microsub";
import { base64url, decodeBase64url, deriveEncryptionKey } from "./token-signing.ts";

/** Bindings this module needs. */
export interface PrivateFeedsEnv {
  readonly MICROSUB_DB: D1Database;
  readonly AUTH_DB: D1Database;
  readonly TOKEN_SIGNING_KEY: string;
}

export const PRIVATE_FEEDS_PATH = "/microsub/private-feeds";

/**
 * `url` is the address that asks for the sign-in, and the only one its token is sent to.
 * `followed_url` is the address in the follow list that led there: the same one, unless the feed
 * redirects. `refused_at` is set while the site asks for a sign-in. With a token, that means that
 * the token stopped working.
 */
const SCHEMA = `CREATE TABLE IF NOT EXISTS private_feeds (
  url TEXT PRIMARY KEY,
  followed_url TEXT NOT NULL,
  token TEXT,
  refused_at INTEGER
)`;

interface PrivateFeedRow {
  readonly url: string;
  readonly followed_url: string;
  /** Encrypted: see `sealToken`. */
  readonly token: string | null;
  readonly refused_at: number | null;
}

const TOKEN_PURPOSE = "private-feed-token";
const MAX_TOKEN_LENGTH = 4_096;
/** RFC 6750's token characters. */
const TOKEN = /^[A-Za-z0-9\-._~+/]+=*$/;

const nowSeconds = (): number => Math.floor(Date.now() / 1000);

/** One spelling per address, as `@dwk/safe-fetch` requests it. A fragment never reaches the site. */
function feedKey(address: string): string | null {
  if (!URL.canParse(address)) return null;
  const url = new URL(address);
  url.hash = "";
  return url.href;
}

/**
 * Encrypt a token for the database. It is someone else's credential, so a copy of the database
 * alone must not open their feed. The feed's address is authenticated with it, so a token moved to
 * another row doesn't decrypt there.
 */
async function sealToken(token: string, url: string, env: PrivateFeedsEnv): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encoder = new TextEncoder();
  const sealed = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: encoder.encode(url) },
    await deriveEncryptionKey(env.TOKEN_SIGNING_KEY, TOKEN_PURPOSE),
    encoder.encode(token),
  );
  return `${base64url(iv)}.${base64url(new Uint8Array(sealed))}`;
}

/** The token in `row`, or `null` when there is none or the site's signing key has changed since. */
async function openToken(row: PrivateFeedRow, env: PrivateFeedsEnv): Promise<string | null> {
  const [iv, sealed] = (row.token ?? "").split(".").map((part) => decodeBase64url(part));
  if (!iv?.length || !sealed?.length) return null;
  try {
    const token = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv, additionalData: new TextEncoder().encode(row.url) },
      await deriveEncryptionKey(env.TOKEN_SIGNING_KEY, TOKEN_PURPOSE),
      sealed,
    );
    return new TextDecoder().decode(token);
  } catch {
    return null;
  }
}

/** Every stored row. The table is made by the first write, so without one there are none. */
async function readRows(db: D1Database): Promise<PrivateFeedRow[]> {
  try {
    return (await db.prepare("SELECT url, followed_url, token, refused_at FROM private_feeds").all<PrivateFeedRow>()).results;
  } catch (error) {
    if (String(error).includes("no such table")) return [];
    throw error;
  }
}

/**
 * Whether `response` asks the reader to sign in, in a way the app can answer: the same two signs
 * that `PrivateFeedSignIn` looks for. A plain 403 isn't one, because sites also send it to block
 * bots. A successful response can be one: a feed can show public posts to everyone and more to a
 * signed-in reader.
 */
function asksForSignIn(response: Response): boolean {
  if (/\bBearer\b/i.test(response.headers.get("www-authenticate") ?? "")) {
    return response.ok || response.status === 401 || response.status === 403;
  }
  return (response.status === 401 || response.status === 403)
    && /\brel="?[^";]*\bindieauth-metadata\b/i.test(response.headers.get("link") ?? "");
}

/**
 * The `fetch` for `@dwk/microsub`: adds the stored token to a request for the exact address it is
 * for, and records which feeds ask for a sign-in.
 *
 * `@dwk/safe-fetch` calls it once per redirect, so a token never follows a redirect. Use one per
 * request or queue batch, whose fetches run one after another. The rows are read once, because a
 * free Workers plan allows few database queries in one run.
 */
export function createPrivateFeedFetch(env: PrivateFeedsEnv): FetchLike {
  const db = env.MICROSUB_DB;
  let rows: Promise<Map<string, PrivateFeedRow>> | undefined;
  let followedUrl = "";
  let redirectTarget: string | null = null;

  return async (input, init) => {
    const url = feedKey(input) ?? input;
    if (url !== redirectTarget) followedUrl = url;
    rows ??= readRows(db).then(
      (stored) => new Map(stored.map((row) => [row.url, row])),
      (error: unknown) => {
        rows = undefined;
        throw error;
      },
    );
    const row = (await rows).get(url);
    const token = row && (await openToken(row, env));

    const headers = new Headers(init?.headers);
    if (token) headers.set("authorization", `Bearer ${token}`);
    const response = await fetch(input, { ...init, headers });

    const location = response.status >= 300 && response.status < 400 ? response.headers.get("location") : null;
    redirectTarget = location !== null && URL.canParse(location, url) ? feedKey(new URL(location, url).href) : null;

    // Each write names the token that this request used, so it can't undo a sign-in that finished
    // in the meantime.
    const used = row?.token ?? null;
    if (asksForSignIn(response)) {
      if (row === undefined || row.refused_at === null) {
        await db.prepare(SCHEMA).run();
        await db
          .prepare(
            `INSERT INTO private_feeds (url, followed_url, refused_at) VALUES (?1, ?2, ?3)
             ON CONFLICT (url) DO UPDATE SET refused_at = ?3 WHERE token IS ?4`,
          )
          .bind(url, followedUrl, nowSeconds(), used)
          .run();
      }
    } else if ((response.ok || response.status === 304) && row !== undefined && row.refused_at !== null) {
      await db
        .prepare(
          used === null
            ? "DELETE FROM private_feeds WHERE url = ?1 AND token IS ?2"
            : "UPDATE private_feeds SET refused_at = NULL WHERE url = ?1 AND token IS ?2",
        )
        .bind(url, used)
        .run();
    }
    return response;
  };
}

/** The follow list's own spellings of each address, by {@link feedKey}. */
async function followedFeeds(env: PrivateFeedsEnv): Promise<Map<string, string[]>> {
  const feeds = new Map<string, string[]>();
  for (const address of await createMicrosubStore(env).distinctFeedUrls()) {
    const key = feedKey(address);
    if (key !== null) feeds.set(key, [...(feeds.get(key) ?? []), address]);
  }
  return feeds;
}

/** Forget the tokens of feeds that the owner no longer follows. Runs with the hourly poll. */
export async function forgetUnfollowedFeeds(env: PrivateFeedsEnv): Promise<void> {
  const rows = await readRows(env.MICROSUB_DB);
  if (rows.length === 0) return;
  const followed = await followedFeeds(env);
  const unfollowed = rows.filter((row) => !followed.has(row.followed_url));
  if (unfollowed.length === 0) return;
  await env.MICROSUB_DB.batch(
    unfollowed.map((row) => env.MICROSUB_DB.prepare("DELETE FROM private_feeds WHERE url = ?").bind(row.url)),
  );
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

/**
 * `GET /microsub/private-feeds` lists the followed feeds that ask for a sign-in: `sign-in-needed`
 * for the first one, `sign-in-ended` when the token there was no longer works. `followed` holds the
 * follow list's spellings of the feed, which are what an unfollow has to name. No token is ever
 * sent back.
 *
 * `POST` takes `{ url, token }`, stores the token and polls the feed at once through `poll`, so
 * that the posts are there when the app asks for the timeline. It answers `signed-in`, or
 * `sign-in-ended` when the site refused the token.
 *
 * Both need the owner's own DPoP-bound token, as `/microsub` does. A plain Bearer token (#2686)
 * isn't enough even when the owner lets those in, because only Anglesite uses this address.
 */
export async function handlePrivateFeeds(
  request: Request,
  env: PrivateFeedsEnv,
  poll: (feedUrl: string) => Promise<void>,
): Promise<Response> {
  const { origin } = new URL(request.url);
  const config = resolveConfig({ baseUrl: origin, me: `${origin}/` });
  const token = /^DPoP +(\S+)$/i.exec(request.headers.get("authorization")?.trim() ?? "")?.[1] ?? null;
  const writes = request.method === "POST";
  const auth = await authorize(
    request, env, config, token, writes ? ["follow"] : [], writes, `${origin}${PRIVATE_FEEDS_PATH}`,
  );
  if (!auth.ok) return json({ error: auth.error, error_description: auth.description }, auth.status);

  if (!writes) {
    const refused = (await readRows(env.MICROSUB_DB)).filter((row) => row.refused_at !== null);
    const followed = refused.length > 0 ? await followedFeeds(env) : new Map<string, string[]>();
    return json({
      feeds: refused
        .filter((row) => followed.has(row.followed_url))
        .map((row) => ({
          url: row.url,
          state: row.token === null ? "sign-in-needed" : "sign-in-ended",
          followed: followed.get(row.followed_url),
        })),
    });
  }

  const invalid = (description: string): Response =>
    json({ error: "invalid_request", error_description: description }, 400);
  const body = (await request.json().catch(() => null)) as { url?: unknown; token?: unknown } | null;
  const url = typeof body?.url === "string" ? feedKey(body.url) : null;
  if (url === null || !url.startsWith("https://") || new URL(url).username !== "" || new URL(url).password !== "") {
    return invalid("`url` must be an https address");
  }
  const feedToken = body?.token;
  if (typeof feedToken !== "string" || feedToken.length > MAX_TOKEN_LENGTH || !TOKEN.test(feedToken)) {
    return invalid("`token` must be a Bearer token");
  }

  const db = env.MICROSUB_DB;
  const followedUrl = (await readRows(db)).find((row) => row.url === url)?.followed_url ?? url;
  const addresses = (await followedFeeds(env)).get(followedUrl);
  if (addresses === undefined) return invalid("this site doesn't follow that feed");

  await db.prepare(SCHEMA).run();
  await db
    .prepare(
      `INSERT INTO private_feeds (url, followed_url, token) VALUES (?1, ?2, ?3)
       ON CONFLICT (url) DO UPDATE SET token = ?3, refused_at = NULL`,
    )
    .bind(url, followedUrl, await sealToken(feedToken, url, env))
    .run();
  const store = createMicrosubStore(env);
  for (const address of addresses) {
    // What the site answered without a sign-in must not make it answer "not modified" now.
    await store.setFeedCache(address, null, null, nowSeconds());
    await poll(address);
  }
  const refused = (await readRows(db)).some((row) => row.url === url && row.refused_at !== null);
  return json({ state: refused ? "sign-in-ended" : "signed-in" });
}
