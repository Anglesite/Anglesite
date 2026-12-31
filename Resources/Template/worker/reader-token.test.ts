import { env } from "cloudflare:workers";
import { createExecutionContext } from "cloudflare:test";
import { createIndieAuthStore, type AuthorizationRequest } from "@dwk/indieauth";
import { createMicropubStore } from "@dwk/micropub";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { READER_SESSION_COOKIE, createReaderSessionToken, createPkcePair } from "./reader-session.ts";
import { createReaderConsent, verifyReaderBearer, verifyReaderConsent } from "./reader-token.ts";
import worker, { type WorkerEnv } from "./worker.ts";

// Without SITE_URL, because the two sites below share this Worker and each must keep its own address.
const testEnv = { ...env, SITE_URL: undefined } as unknown as WorkerEnv;
const FRIEND = "https://friend.example";
const CLIENT_ID = "https://me.example/indieauth/app";
const REDIRECT_URI = "https://me.example/indieauth/app-callback";

function send(path: string, init?: RequestInit): Promise<Response> {
  return worker.fetch(new Request(new URL(path, FRIEND), { redirect: "manual", ...init }), testEnv, createExecutionContext());
}

async function sessionCookie(me = "me.example"): Promise<string> {
  return `${READER_SESSION_COOKIE}=${await createReaderSessionToken(me, testEnv.TOKEN_SIGNING_KEY)}`;
}

function setContacts(...contacts: string[]): Promise<void> {
  return testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(contacts));
}

function authorizePath(challenge: string, overrides: Record<string, string> = {}): string {
  const params = new URLSearchParams({
    response_type: "code",
    client_id: CLIENT_ID,
    redirect_uri: REDIRECT_URI,
    state: "app-state",
    scope: "read",
    me: "https://me.example/",
    code_challenge: challenge,
    code_challenge_method: "S256",
    ...overrides,
  });
  return `/contacts/authorize?${params}`;
}

/** The consent page's Allow link. */
async function allowLink(response: Response): Promise<string> {
  const href = /<a class="button" href="([^"]+)">Allow<\/a>/.exec(await response.text())?.[1];
  if (href === undefined) throw new Error("no Allow link on the page");
  return href.replace(/&amp;/g, "&");
}

/** Approve a request as a signed-in contact and return the code the app receives. */
async function approvedCode(challenge: string): Promise<string> {
  const headers = { Cookie: await sessionCookie() };
  const allow = await allowLink(await send(authorizePath(challenge), { headers }));
  const redirect = await send(allow, { headers });
  expect(redirect.status).toBe(302);
  return new URL(redirect.headers.get("location")!).searchParams.get("code")!;
}

function redeem(code: string, verifier: string, path = "/contacts/token", headers: Record<string, string> = {}): Promise<Response> {
  return send(path, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", ...headers },
    body: new URLSearchParams({
      grant_type: "authorization_code",
      code,
      client_id: CLIENT_ID,
      redirect_uri: REDIRECT_URI,
      code_verifier: verifier,
    }).toString(),
  });
}

async function readToken(): Promise<string> {
  const { verifier, challenge } = await createPkcePair();
  const response = await redeem(await approvedCode(challenge), verifier);
  expect(response.status).toBe(200);
  return ((await response.json()) as { access_token: string }).access_token;
}

function bearer(token: string): RequestInit {
  return { headers: { Authorization: `Bearer ${token}` } };
}

beforeEach(async () => {
  await createIndieAuthStore(testEnv).init();
  await createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! }).init();
  await setContacts("me.example");
});

describe("discovery", () => {
  it("names the authorization server on the gated feed's own refusal", async () => {
    const refused = await send("/contacts/feed");
    expect(refused.status).toBe(403);
    expect(refused.headers.get("www-authenticate")).toBe('Bearer scope="read"');
    expect(refused.headers.get("link")).toBe(
      `<${FRIEND}/contacts/oauth-authorization-server>; rel="indieauth-metadata"`,
    );
  });

  it("serves metadata whose issuer is a prefix of its URL and is not the owner's issuer", async () => {
    const metadata = (await (await send("/contacts/oauth-authorization-server")).json()) as Record<string, unknown>;
    expect(metadata.issuer).toBe(`${FRIEND}/contacts`);
    expect(metadata.authorization_endpoint).toBe(`${FRIEND}/contacts/authorize`);
    expect(metadata.token_endpoint).toBe(`${FRIEND}/contacts/token`);
    expect(metadata.scopes_supported).toEqual(["read"]);
    expect(metadata).not.toHaveProperty("dpop_signing_alg_values_supported");
  });
});

describe("/contacts/authorize", () => {
  it("sends a browser with no session through sign-in and back to the same request", async () => {
    const { challenge } = await createPkcePair();
    const response = await send(authorizePath(challenge));
    expect(response.status).toBe(302);
    const signin = new URL(response.headers.get("location")!);
    expect(signin.pathname).toBe("/contacts/signin");
    expect(signin.searchParams.get("me")).toBe("https://me.example/");
    expect(signin.searchParams.get("redirect")).toBe(authorizePath(challenge));
  });

  it("signs in again when the session belongs to someone other than the app's `me`", async () => {
    const { challenge } = await createPkcePair();
    const headers = { Cookie: await sessionCookie("someone-else.example") };
    const response = await send(authorizePath(challenge), { headers });
    expect(new URL(response.headers.get("location")!).pathname).toBe("/contacts/signin");
  });

  it("asks a signed-in contact before it issues anything", async () => {
    const { challenge } = await createPkcePair();
    const response = await send(authorizePath(challenge), { headers: { Cookie: await sessionCookie() } });
    expect(response.status).toBe(200);
    expect(response.headers.get("content-security-policy")).toContain("frame-ancestors 'none'");
    const body = await response.text();
    expect(body).toContain("<strong>me.example</strong>");
    expect(body).toContain("signed in as me.example");
  });

  it("refuses a signed-in visitor who isn't a contact", async () => {
    await setContacts("other.example");
    const { challenge } = await createPkcePair();
    const response = await send(authorizePath(challenge), { headers: { Cookie: await sessionCookie() } });
    expect(response.status).toBe(403);
  });

  it.each(["", "profile"])("tells the app at once when it doesn't ask for `read` (scope %j)", async (scope) => {
    const { challenge } = await createPkcePair();
    const response = await send(authorizePath(challenge, { scope }), { headers: { Cookie: await sessionCookie() } });
    expect(response.status).toBe(302);
    const location = new URL(response.headers.get("location")!);
    expect(location.origin + location.pathname).toBe(REDIRECT_URI);
    expect(location.searchParams.get("error")).toBe("invalid_scope");
    expect(location.searchParams.get("state")).toBe("app-state");
    expect(location.searchParams.get("iss")).toBe(`${FRIEND}/contacts`);
  });

  it("does not accept an approval with a `resource` added, or a `resource` on another site", async () => {
    const { challenge } = await createPkcePair();
    const headers = { Cookie: await sessionCookie() };
    const allow = new URL(await allowLink(await send(authorizePath(challenge), { headers })), FRIEND);
    allow.searchParams.set("resource", `${FRIEND}/contacts/feed`);
    expect((await send(allow.pathname + allow.search, { headers })).status).toBe(200);

    const elsewhere = await send(authorizePath(challenge, { resource: "https://elsewhere.example/" }), { headers });
    expect(new URL(elsewhere.headers.get("location")!).searchParams.get("error")).toBe("invalid_target");
  });

  it("does not accept an approval on a changed request", async () => {
    const { challenge } = await createPkcePair();
    const headers = { Cookie: await sessionCookie() };
    const allow = new URL(await allowLink(await send(authorizePath(challenge), { headers })), FRIEND);
    allow.searchParams.set("client_id", "https://evil.example/");
    allow.searchParams.set("redirect_uri", "https://evil.example/callback");
    const response = await send(allow.pathname + allow.search, { headers });
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("<strong>evil.example</strong>");
  });

  it("returns the code, the app's state and the issuer to the app", async () => {
    const { challenge } = await createPkcePair();
    const headers = { Cookie: await sessionCookie() };
    const allow = await allowLink(await send(authorizePath(challenge), { headers }));
    const location = new URL((await send(allow, { headers })).headers.get("location")!);
    expect(location.origin + location.pathname).toBe(REDIRECT_URI);
    expect(location.searchParams.get("code")).toBeTruthy();
    expect(location.searchParams.get("state")).toBe("app-state");
    expect(location.searchParams.get("iss")).toBe(`${FRIEND}/contacts`);
  });
});

describe("reader consent", () => {
  const request: AuthorizationRequest = {
    clientId: CLIENT_ID,
    redirectUri: REDIRECT_URI,
    state: "s",
    codeChallenge: "c",
    codeChallengeMethod: "S256",
    scope: "read",
    scopes: ["read"],
  };

  it("holds for the same reader and request until it expires", async () => {
    const consent = await createReaderConsent(request, "me.example", "key", 1_000);
    expect(await verifyReaderConsent(consent, request, "me.example", "key", 1_100)).toBe(true);
    expect(await verifyReaderConsent(consent, request, "other.example", "key", 1_100)).toBe(false);
    expect(await verifyReaderConsent(consent, request, "me.example", "other-key", 1_100)).toBe(false);
    expect(await verifyReaderConsent(consent, request, "me.example", "key", 1_300)).toBe(false);
    expect(await verifyReaderConsent("garbage", request, "me.example", "key", 1_100)).toBe(false);
  });
});

describe("/contacts/token and the read gate", () => {
  it("issues a 30-day read-only Bearer token, also to a client that offers DPoP", async () => {
    const { verifier, challenge } = await createPkcePair();
    const response = await redeem(await approvedCode(challenge), verifier, "/contacts/token", { DPoP: "not-a-proof" });
    expect(await response.json()).toMatchObject({
      token_type: "Bearer",
      scope: "read",
      me: "https://me.example/",
      expires_in: 2_592_000,
    });
  });

  it("names the contact by the address the app asked about, path and trailing slash included", async () => {
    await setContacts("host.example/~alice");
    const { verifier, challenge } = await createPkcePair();
    const headers = { Cookie: await sessionCookie("host.example/~alice") };
    const path = authorizePath(challenge, { me: "https://host.example/~alice/" });
    const approved = await send(await allowLink(await send(path, { headers })), { headers });
    const code = new URL(approved.headers.get("location")!).searchParams.get("code")!;
    const issued = (await (await redeem(code, verifier)).json()) as { access_token: string; me: string };
    expect(issued.me).toBe("https://host.example/~alice/");
    expect((await send("/contacts/feed", bearer(issued.access_token))).status).toBe(200);
  });

  it("redeems a code once, and only with its PKCE verifier", async () => {
    const first = await createPkcePair();
    const code = await approvedCode(first.challenge);
    expect((await redeem(code, first.verifier)).status).toBe(200);
    expect((await redeem(code, first.verifier)).status).toBe(400);

    const second = await createPkcePair();
    expect((await redeem(await approvedCode(second.challenge), first.verifier)).status).toBe(400);
  });

  it("opens the private feed and a restricted permalink", async () => {
    const store = createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! });
    await store.insertPost({
      url: `${FRIEND}/notes/for-contacts`,
      type: "h-entry",
      properties: { name: ["For contacts"], visibility: ["contacts"] },
      now: 1_000,
    });
    const token = await readToken();

    const feed = await send("/contacts/feed", bearer(token));
    expect(feed.status).toBe(200);
    expect(await feed.text()).toContain("For contacts");

    const assetsEnv = { ...testEnv, ASSETS: { fetch: async () => new Response(null, { status: 404 }) } };
    const permalink = await worker.fetch(
      new Request(`${FRIEND}/notes/for-contacts`, bearer(token)),
      assetsEnv as unknown as WorkerEnv,
      createExecutionContext(),
    );
    expect(permalink.status).toBe(200);
  });

  it("stops working as soon as the contact is removed", async () => {
    const token = await readToken();
    await setContacts("other.example");
    expect((await send("/contacts/feed", bearer(token))).status).toBe(403);
  });

  it("stops working once revoked", async () => {
    const token = await readToken();
    const revoked = await send("/contacts/revocation", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ token }).toString(),
    });
    expect(revoked.status).toBe(200);
    expect((await send("/contacts/feed", bearer(token))).status).toBe(403);
  });

  it("is refused at every endpoint of the site owner", async () => {
    const token = await readToken();
    for (const path of ["/microsub?action=channels", "/micropub?q=config", "/mcp"]) {
      const response = await send(path, bearer(token));
      expect([401, 403, 404], path).toContain(response.status);
    }
  });

  it("does not turn a contact's code into anything usable at the owner's token endpoint", async () => {
    const { verifier, challenge } = await createPkcePair();
    // No DPoP proof, so the owner's endpoint refuses it; the code is spent either way.
    const response = await redeem(await approvedCode(challenge), verifier, "/token");
    expect(response.status).toBe(400);
  });

  it("does not fall back to a valid session cookie when the token is bad", async () => {
    const headers = { Cookie: await sessionCookie(), Authorization: "Bearer nonsense" };
    expect((await send("/contacts/feed", { headers })).status).toBe(403);
  });

  it("does not read a token sent under another scheme", async () => {
    const token = await readToken();
    const request = new Request(`${FRIEND}/contacts/feed`, { headers: { Authorization: `DPoP ${token}` } });
    expect(await verifyReaderBearer(request, testEnv)).toBeNull();
  });
});

describe("between two Anglesite sites", () => {
  it("takes an owner from a friend's refusal to a token that opens the friend's feed", async () => {
    const ME = "https://me.example";
    // Both sites run this Worker. Server-to-server requests are routed to it by origin, and the
    // home page is what BaseLayout.astro declares on every Anglesite site.
    const route = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
      const request = new Request(input as RequestInfo, init);
      if (request.url === `${ME}/`) {
        return new Response('<link rel="indieauth-metadata" href="/.well-known/oauth-authorization-server" />', {
          headers: { "content-type": "text/html; charset=utf-8" },
        });
      }
      return worker.fetch(request, testEnv, createExecutionContext());
    };
    vi.stubGlobal("fetch", route);
    try {
      const go = (url: string, init?: RequestInit) => route(url, { redirect: "manual", ...init });
      const next = (response: Response) => {
        expect(response.status).toBeGreaterThanOrEqual(300);
        expect(response.status).toBeLessThan(400);
        return new URL(response.headers.get("location")!, FRIEND).toString();
      };

      // The app follows the feed's refusal to its authorization server.
      const refused = await go(`${FRIEND}/contacts/feed`);
      const metadataUrl = /<([^>]+)>/.exec(refused.headers.get("link")!)![1]!;
      const metadata = (await (await go(metadataUrl)).json()) as Record<string, string>;
      const { verifier, challenge } = await createPkcePair();
      const path = authorizePath(challenge);
      const start = `${metadata.authorization_endpoint}${path.slice(path.indexOf("?"))}`;

      // The browser: friend, then my own site, where I approve with my password.
      const ownAuthorize = next(await go(next(await go(start))));
      expect(new URL(ownAuthorize).origin).toBe(ME);
      expect((await go(ownAuthorize)).status).toBe(200);
      const approval = new URLSearchParams(new URL(ownAuthorize).search);
      approval.set("password", "correct horse battery staple");
      const consented = await go(`${ME}/indieauth/consent`, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "198.51.100.71" },
        body: approval.toString(),
      });

      // Back at the friend's site with a session, where I allow the app.
      const callback = next(await go(next(consented)));
      expect(new URL(callback).origin).toBe(FRIEND);
      const signedIn = await go(callback);
      const headers = { Cookie: signedIn.headers.get("set-cookie")!.split(";")[0]! };
      const allow = await allowLink(await go(next(signedIn), { headers }));
      const appCallback = new URL(next(await go(new URL(allow, FRIEND).toString(), { headers })));
      expect(appCallback.origin + appCallback.pathname).toBe(REDIRECT_URI);

      const redeemed = await redeem(appCallback.searchParams.get("code")!, verifier);
      const token = (await redeemed.json()) as { access_token: string; me: string };
      expect(token.me).toBe("https://me.example/");
      expect((await go(`${FRIEND}/contacts/feed`, bearer(token.access_token))).status).toBe(200);
    } finally {
      vi.unstubAllGlobals();
    }
  });
});
