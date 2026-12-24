import { env } from "cloudflare:workers";
import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { createIndieAuthStore, signAccessToken } from "@dwk/indieauth";
import { createMicropubStore } from "@dwk/micropub";
import { createMicrosubStore } from "@dwk/microsub";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createPrivateFeedFetch, type PrivateFeedsEnv } from "./private-feeds.ts";
import { base64url, deriveSecret } from "./token-signing.ts";
import worker, { type WorkerEnv } from "./worker.ts";

const ME = "https://me.example";
const FRIEND = "https://friend.example";
const FEED = `${FRIEND}/contacts/feed`;
const ENDPOINT = `${ME}/microsub/private-feeds`;

const testEnv = { ...env, SITE_URL: ME } as unknown as WorkerEnv;
const feedsEnv = testEnv as unknown as PrivateFeedsEnv;
const db = feedsEnv.MICROSUB_DB;
/** The friend's site runs the same Worker, at its own address. */
const friendEnv = { ...env, SITE_URL: FRIEND } as unknown as WorkerEnv;
const now = Math.floor(Date.now() / 1000);

interface Row { url: string; token: string | null; refused_at: number | null }

async function rows(): Promise<Row[]> {
  return (await db.prepare("SELECT * FROM private_feeds ORDER BY url").all<Row>()).results;
}

async function dropTables(): Promise<void> {
  await db.batch(["private_feeds", "private_feed_routes"].map((table) => db.prepare(`DROP TABLE IF EXISTS ${table}`)));
}

function setContacts(...contacts: string[]): Promise<void> {
  return testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(contacts));
}

async function record(minted: { claims: { jti: string; sub: string; client_id: string; scope: string; iat: number; exp: number } }, jkt = ""): Promise<void> {
  const { jti, sub, client_id, scope, iat, exp } = minted.claims;
  await createIndieAuthStore(testEnv).recordToken({ jti, me: sub, clientId: client_id, scope, jkt, issuedAt: iat, expiresAt: exp });
}

/** The token that the friend's `/contacts/token` gives me. */
async function friendToken(): Promise<string> {
  const minted = await signAccessToken(await deriveSecret(testEnv.TOKEN_SIGNING_KEY, "reader-access-token"), {
    issuer: `${FRIEND}/contacts`, me: `${ME}/`, clientId: `${ME}/indieauth/app`, scope: "read", lifetimeSeconds: 600,
  });
  await record(minted);
  return minted.token;
}

/** Calls my own site as its signed-in owner. */
async function owner(scope = "read channels follow") {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const { kty, crv, x, y } = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as JsonWebKey;
  const encode = (value: unknown) => base64url(new TextEncoder().encode(JSON.stringify(value)));
  const sha256 = async (text: string) => base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))));
  // RFC 7638: the required members, in this order.
  const jkt = await sha256(JSON.stringify({ crv, kty, x, y }));
  const minted = await signAccessToken(testEnv.TOKEN_SIGNING_KEY, {
    issuer: ME, me: `${ME}/`, clientId: "http://127.0.0.1:51789/", scope, jkt, lifetimeSeconds: 600,
  });
  await record(minted, jkt);

  return async (url: string, body?: unknown): Promise<Response> => {
    const method = body === undefined ? "GET" : "POST";
    const signed = `${encode({ typ: "dpop+jwt", alg: "ES256", jwk: { kty, crv, x, y } })}.${encode({
      jti: crypto.randomUUID(), htm: method, htu: url.split("?")[0], iat: Math.floor(Date.now() / 1000), ath: await sha256(minted.token),
    })}`;
    const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, new TextEncoder().encode(signed));
    const ctx = createExecutionContext();
    const response = await worker.fetch(
      new Request(url, {
        method,
        headers: {
          authorization: `DPoP ${minted.token}`,
          DPoP: `${signed}.${base64url(new Uint8Array(signature))}`,
          ...(body === undefined ? {} : { "content-type": "application/json" }),
        },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      }),
      testEnv,
      ctx,
    );
    await waitOnExecutionContext(ctx);
    return response;
  };
}

/** What each request that my Worker sent out carried, in order. */
let sent: { url: string; authorization: string | null; ifNoneMatch: string | null }[];
let answer: (request: Request) => Response | Promise<Response>;

const refusal = (status = 403) =>
  new Response("Sign in", { status, headers: { "www-authenticate": 'Bearer scope="read"' } });
const feed = (headers: Record<string, string> = {}) =>
  new Response('<div class="h-feed"><div class="h-entry"><a class="u-url" href="/1">One</a></div></div>', {
    headers: { "content-type": "text/html", ...headers },
  });

async function poll(...feedUrls: string[]): Promise<{ acked: number; retried: number }> {
  const outcome = { acked: 0, retried: 0 };
  const messages = feedUrls.map((feedUrl) => ({
    body: { kind: "poll", feedUrl },
    attempts: 1,
    ack: () => { outcome.acked += 1; },
    retry: () => { outcome.retried += 1; },
  }));
  await worker.queue({ queue: "site-microsub", messages } as unknown as Parameters<typeof worker.queue>[0], testEnv, createExecutionContext());
  return outcome;
}

function hourlyPoll(): Promise<void> {
  const controller = { cron: "0 * * * *", scheduledTime: Date.now() } as unknown as Parameters<typeof worker.scheduled>[0];
  return worker.scheduled(controller, testEnv, createExecutionContext());
}

async function follow(url: string, channelName = "Following"): Promise<string> {
  const store = createMicrosubStore(feedsEnv);
  const { uid } = await store.createChannel(channelName, now);
  await store.addFollow(uid, url, url, now);
  return uid;
}

beforeEach(async () => {
  await createIndieAuthStore(testEnv).init();
  await createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! }).init();
  // Storage is shared between the tests in a file.
  const store = createMicrosubStore(feedsEnv);
  await store.init();
  await db.batch(["microsub_follows", "microsub_items", "microsub_feeds"].map((table) => db.prepare(`DELETE FROM ${table}`)));
  await dropTables();
  await setContacts("me.example");
  sent = [];
  answer = (request) => worker.fetch(request, friendEnv, createExecutionContext());
  vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(input as RequestInfo, init);
    sent.push({
      url: request.url,
      authorization: request.headers.get("authorization"),
      ifNoneMatch: request.headers.get("if-none-match"),
    });
    return answer(request);
  });
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("a friend's private feed, between two Anglesite sites", () => {
  it("goes from a refused follow to the friend's posts, and asks again when access ends", async () => {
    await createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! }).insertPost({
      url: `${FRIEND}/notes/for-contacts`,
      type: "h-entry",
      properties: { name: ["For contacts"], visibility: ["contacts"], published: ["2026-12-24T12:00:00Z"] },
      now: 1_000,
    });
    const call = await owner();
    const { uid } = (await (await call(`${ME}/microsub`, { action: "channels", name: "Friends" })).json()) as { uid: string };
    const timeline = async () => {
      const page = (await (await call(`${ME}/microsub?action=timeline&channel=${uid}`)).json()) as { items: { name?: string }[] };
      return page.items.map((item) => item.name);
    };

    expect((await call(`${ME}/microsub`, { action: "follow", channel: uid, url: FEED })).status).toBe(200);
    expect(await timeline()).toEqual([]);
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [{ url: FEED, state: "sign-in-needed", followed: [FEED] }] });

    const token = await friendToken();
    const stored = await call(ENDPOINT, { url: FEED, token });
    expect(await stored.json()).toEqual({ state: "signed-in" });
    // The posts are there at once, with no wait for the hourly poll.
    expect(await timeline()).toEqual(["For contacts"]);
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [] });

    // The friend removes me from their contacts.
    await setContacts("other.example");
    expect(await poll(FEED)).toEqual({ acked: 0, retried: 1 });
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [{ url: FEED, state: "sign-in-ended", followed: [FEED] }] });

    // And adds me again: the token still works, so nothing asks for a sign-in.
    await setContacts("me.example");
    expect(await poll(FEED)).toEqual({ acked: 1, retried: 0 });
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [] });
  });
});

describe("the reader's fetch", () => {
  async function signIn(url = FEED, token = "secret-token"): Promise<void> {
    const call = await owner();
    expect((await call(ENDPOINT, { url, token })).status).toBe(200);
    sent = [];
  }

  it("sends a token to its own feed only", async () => {
    await follow(FEED);
    await follow(`${FRIEND}/feed.xml`, "Public");
    await follow("https://other.example/contacts/feed", "Other");
    answer = () => feed();
    await signIn();
    await poll(FEED, `${FRIEND}/feed.xml`, "https://other.example/contacts/feed");
    expect(sent.map(({ url, authorization }) => [url, authorization])).toEqual([
      [FEED, "Bearer secret-token"],
      [`${FRIEND}/feed.xml`, null],
      ["https://other.example/contacts/feed", null],
    ]);
  });

  it("doesn't send a token on to where the feed redirects, on another site or the same one", async () => {
    for (const target of ["https://evil.example/", `${FRIEND}/elsewhere`]) {
      await follow(FEED, target);
      answer = (request) => request.url === FEED ? new Response(null, { status: 302, headers: { location: target } }) : feed();
      await signIn();
      await poll(FEED);
      expect(sent.map(({ url, authorization }) => [url, authorization])).toEqual([
        [FEED, "Bearer secret-token"],
        [target, null],
      ]);
    }
  });

  it("lists the address that asks for the sign-in when the followed one redirects there", async () => {
    const followed = "http://friend.example/contacts/feed";
    await follow(followed);
    answer = (request) => request.url === followed
      ? new Response(null, { status: 301, headers: { location: FEED } })
      : request.headers.has("authorization") ? feed() : refusal(401);
    await poll(followed);
    const call = await owner();
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [{ url: FEED, state: "sign-in-needed", followed: [followed] }] });

    sent = [];
    expect(await (await call(ENDPOINT, { url: FEED, token: "secret-token" })).json()).toEqual({ state: "signed-in" });
    expect(sent.map(({ url, authorization }) => [url, authorization])).toEqual([
      [followed, null],
      [FEED, "Bearer secret-token"],
    ]);
  });

  describe("with a feed that is followed under two addresses", () => {
    const PLAIN = "http://friend.example/contacts/feed";
    const redirecting = (request: Request) => request.url === PLAIN
      ? new Response(null, { status: 301, headers: { location: FEED } })
      : request.headers.has("authorization") ? feed() : refusal();
    const unfollow = (channel: string, url: string) => createMicrosubStore(feedsEnv).removeFollow(channel, url);

    it("still offers and takes a sign-in after the owner unfollows one and follows the other", async () => {
      const channel = await follow(PLAIN);
      answer = redirecting;
      await poll(PLAIN);
      await unfollow(channel, PLAIN);
      await follow(FEED, "Again");
      const call = await owner();
      expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [{ url: FEED, state: "sign-in-needed", followed: [FEED] }] });
      expect(await (await call(ENDPOINT, { url: FEED, token: "secret-token" })).json()).toEqual({ state: "signed-in" });
    });

    it.each([[PLAIN, FEED], [FEED, PLAIN]])("keeps the token when only %s is unfollowed", async (dropped, kept) => {
      const channel = await follow(dropped);
      await follow(kept, "Kept");
      answer = redirecting;
      await poll(PLAIN, FEED);
      const call = await owner();
      const { feeds } = (await (await call(ENDPOINT)).json()) as { feeds: { followed: string[] }[] };
      // Unfollow in the Reader names both, or the notice would come back.
      expect(feeds.map(({ followed }) => followed.sort())).toEqual([[PLAIN, FEED].sort()]);
      await call(ENDPOINT, { url: FEED, token: "secret-token" });

      await unfollow(channel, dropped);
      await hourlyPoll();
      sent = [];
      expect(await poll(kept)).toEqual({ acked: 1, retried: 0 });
      expect(sent.at(-1)).toMatchObject({ url: FEED, authorization: "Bearer secret-token" });
    });

    it("learns of the second address after the sign-in too", async () => {
      const channel = await follow(FEED);
      answer = redirecting;
      await (await owner())(ENDPOINT, { url: FEED, token: "secret-token" });
      await follow(PLAIN, "Later");
      await poll(PLAIN);
      await unfollow(channel, FEED);
      await hourlyPoll();
      expect(await rows()).toMatchObject([{ url: FEED, token: expect.any(String) }]);
    });
  });

  it("asks for a sign-in only when the site says how", async () => {
    const asks: [string, Response, boolean][] = [
      ["a Bearer challenge", refusal(401), true],
      ["a sign-in link", new Response(null, { status: 403, headers: { link: '</meta>; rel="indieauth-metadata"' } }), true],
      ["public posts, and more after a sign-in", feed({ "www-authenticate": "Bearer" }), true],
      ["a block page", new Response("Blocked", { status: 403 }), false],
      ["a password prompt", new Response(null, { status: 401, headers: { "www-authenticate": 'Basic realm="x"' } }), false],
      ["a feed that is gone", new Response(null, { status: 404, headers: { "www-authenticate": "Bearer" } }), false],
      ["an open feed that links to a sign-in", feed({ link: '</meta>; rel="indieauth-metadata"' }), false],
    ];
    await follow(FEED);
    const call = await owner();
    for (const [name, response, expected] of asks) {
      await dropTables();
      answer = () => response;
      await poll(FEED);
      const { feeds } = (await (await call(ENDPOINT)).json()) as { feeds: unknown[] };
      expect(feeds.length, name).toBe(expected ? 1 : 0);
    }
  });

  it("stops asking when the feed opens without a sign-in", async () => {
    await follow(FEED);
    answer = () => refusal();
    await poll(FEED);
    expect(await rows()).toHaveLength(1);
    answer = () => feed();
    await poll(FEED);
    expect(await rows()).toEqual([]);
  });

  it("keeps the token through an error that isn't a refusal", async () => {
    await follow(FEED);
    answer = () => feed();
    await signIn();
    answer = () => new Response(null, { status: 503 });
    await poll(FEED);
    expect(await rows()).toMatchObject([{ url: FEED, refused_at: null, token: expect.any(String) }]);
  });

  it("doesn't call a new sign-in ended because of a poll that began before it", async () => {
    await follow(FEED);
    const fetchFeed = createPrivateFeedFetch(feedsEnv);
    answer = async () => {
      answer = () => feed();
      await (await owner())(ENDPOINT, { url: FEED, token: "secret-token" });
      return refusal();
    };
    await fetchFeed(FEED);
    expect(await rows()).toMatchObject([{ url: FEED, refused_at: null, token: expect.any(String) }]);
  });

  it("reads the full feed after a sign-in, not the public answer from before", async () => {
    await follow(FEED);
    answer = () => feed({ etag: '"public"', "www-authenticate": "Bearer" });
    await poll(FEED);
    await poll(FEED);
    expect(sent.map(({ ifNoneMatch }) => ifNoneMatch)).toEqual([null, '"public"']);
    sent = [];
    answer = () => feed();
    await (await owner())(ENDPOINT, { url: FEED, token: "secret-token" });
    expect(sent).toEqual([{ url: FEED, authorization: "Bearer secret-token", ifNoneMatch: null }]);
  });
});

describe("the stored token", () => {
  it("is encrypted, and useless under another address or another signing key", async () => {
    await follow(FEED);
    await follow(`${FRIEND}/other`, "Other");
    answer = () => feed();
    await (await owner())(ENDPOINT, { url: FEED, token: "secret-token" });
    const [row] = await rows();
    expect(JSON.stringify(row)).not.toContain("secret-token");

    await db.prepare("UPDATE private_feeds SET url = ?1").bind(`${FRIEND}/other`).run();
    sent = [];
    await poll(`${FRIEND}/other`);
    expect(sent[0]?.authorization).toBeNull();

    await db.prepare("UPDATE private_feeds SET url = ?1").bind(FEED).run();
    sent = [];
    await createPrivateFeedFetch({ ...feedsEnv, TOKEN_SIGNING_KEY: "another-signing-key-with-at-least-32-bytes" })(FEED);
    await createPrivateFeedFetch(feedsEnv)(FEED);
    expect(sent.map(({ authorization }) => authorization)).toEqual([null, "Bearer secret-token"]);
  });

  it("is forgotten at the next hourly poll when the feed is no longer followed", async () => {
    const channel = await follow(FEED);
    answer = () => feed();
    await (await owner())(ENDPOINT, { url: FEED, token: "secret-token" });
    await hourlyPoll();
    expect(await rows()).toHaveLength(1);
    await createMicrosubStore(feedsEnv).removeFollow(channel, FEED);
    await hourlyPoll();
    expect(await rows()).toEqual([]);
  });

  it("isn't listed, even as ended, once the feed is no longer followed", async () => {
    const channel = await follow(FEED);
    answer = () => refusal();
    const call = await owner();
    expect(await (await call(ENDPOINT, { url: FEED, token: "secret-token" })).json()).toEqual({ state: "sign-in-ended" });
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [{ url: FEED, state: "sign-in-ended", followed: [FEED] }] });
    await createMicrosubStore(feedsEnv).removeFollow(channel, FEED);
    expect(await (await call(ENDPOINT)).json()).toEqual({ feeds: [] });
  });
});

describe("/microsub/private-feeds", () => {
  const send = (init?: RequestInit, sendEnv: WorkerEnv = testEnv) =>
    worker.fetch(new Request(ENDPOINT, init), sendEnv, createExecutionContext());
  const post = (authorization?: string): RequestInit => ({
    method: "POST",
    headers: { "content-type": "application/json", ...(authorization ? { authorization } : {}) },
    body: JSON.stringify({ url: FEED, token: "secret-token" }),
  });

  it("refuses anyone but the owner's own app", async () => {
    await follow(FEED);
    const contact = await friendToken();
    const bearer = await signAccessToken(testEnv.TOKEN_SIGNING_KEY, {
      issuer: ME, me: `${ME}/`, clientId: "https://quill.p3k.io/", scope: "read follow", lifetimeSeconds: 600,
    });
    await record(bearer);
    // Even with the setting that lets Bearer tokens in at /microsub (#2686).
    const lenient = { ...testEnv, INDIEAUTH_BEARER_TOKENS_SINCE: "2026-01-01T00:00:00Z" } as WorkerEnv;
    for (const authorization of [undefined, `Bearer ${contact}`, `DPoP ${contact}`, `Bearer ${bearer.token}`, `DPoP ${bearer.token}`]) {
      expect((await send(post(authorization), lenient)).status, authorization).toBe(401);
      expect((await send(authorization ? { headers: { authorization } } : {}, lenient)).status, authorization).toBe(401);
    }
    expect((await (await owner("read"))(ENDPOINT, { url: FEED, token: "secret-token" })).status).toBe(403);
    expect(sent).toEqual([]);
  });

  it("takes only an https address that this site follows, and only a Bearer token", async () => {
    await follow(FEED);
    await follow("http://plain.example/feed", "Plain");
    const call = await owner();
    for (const body of [
      { url: "https://stranger.example/feed", token: "t" },
      { url: "http://plain.example/feed", token: "t" },
      { url: "https://user:pass@friend.example/contacts/feed", token: "t" },
      { url: "not an address", token: "t" },
      { url: FEED },
      { url: FEED, token: "" },
      { url: FEED, token: "two words" },
      { url: FEED, token: "a\r\nX-Header: b" },
      { url: FEED, token: "a".repeat(4_097) },
      null,
    ]) {
      expect((await call(ENDPOINT, body)).status, JSON.stringify(body)?.slice(0, 80)).toBe(400);
    }
    expect(sent).toEqual([]);
  });

  it("answers 503 while the Reader isn't set up", async () => {
    const { MICROSUB_DB: _unused, ...withoutReader } = testEnv;
    expect((await send({}, withoutReader as WorkerEnv)).status).toBe(503);
  });
});
