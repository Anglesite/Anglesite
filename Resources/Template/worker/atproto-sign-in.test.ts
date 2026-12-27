import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { createAtprotoOauthStore } from "@dwk/atproto-oauth";
import { createMicropubStore } from "@dwk/micropub";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { READER_SESSION_COOKIE, createReaderSessionToken } from "./reader-session.ts";
import worker, { type WorkerEnv } from "./worker.ts";

const SITE = "https://owner.example";
const ALICE = "did:plc:aliceaaaaaaaaaaaaaaaaaaa";
const PDS = "https://pds.example.net";
const ISSUER = "https://auth.example.net";
const POST = "/notes/for-contacts";

// No file is at a private post's address: the read gate answers after the assets don't.
const ASSETS = { fetch: async () => new Response("Not Found", { status: 404 }) };
const base = { ...env, SITE_URL: SITE, ASSETS } as unknown as WorkerEnv;
const kv = (env as unknown as { SOCIAL_KV: KVNamespace }).SOCIAL_KV;
const on: WorkerEnv = { ...base, ATPROTO_SIGN_IN: "true" };

function get(path: string, cookie = "", workerEnv = on, origin = SITE): Promise<Response> {
  return worker.fetch(new Request(`${origin}${path}`, { headers: { cookie } }), workerEnv, createExecutionContext());
}

function login(fields: Record<string, string>, headers: Record<string, string> = {}, workerEnv = on): Promise<Response> {
  return worker.fetch(new Request(`${SITE}/atproto/login`, {
    method: "POST",
    headers: { origin: SITE, "CF-Connecting-IP": "2001:db8:1237::1", ...headers },
    body: new URLSearchParams(fields),
  }), workerEnv, createExecutionContext());
}

function setContacts(...contacts: string[]): Promise<void> {
  return kv.put("contacts:allowlist", JSON.stringify(contacts));
}

/** The cookie of a visitor who is signed in with `did`. */
async function accountCookie(did = ALICE, handle: string | null = "alice.example.net"): Promise<string> {
  const token = `${crypto.randomUUID()}-session`.slice(0, 43);
  const now = Math.floor(Date.now() / 1000);
  await createAtprotoOauthStore({ AUTH_DB: base.AUTH_DB }).saveSession(token, { did, handle, expiresAt: now + 60 }, now);
  return `__Host-atproto-session=${token}`;
}

/** Answers for the servers of Alice's account. What they check is tested in the package itself. */
function accountServers(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
  const url = new URL(input instanceof Request ? input.url : input);
  const answers: Record<string, unknown> = {
    "https://cloudflare-dns.com/dns-query": { Status: 0, Answer: [{ type: 16, data: `"did=${ALICE}"` }] },
    [`https://plc.directory/${ALICE}`]: {
      id: ALICE,
      alsoKnownAs: ["at://alice.example.net"],
      service: [{ id: "#atproto_pds", type: "AtprotoPersonalDataServer", serviceEndpoint: PDS }],
    },
    [`${PDS}/.well-known/oauth-protected-resource`]: { resource: PDS, authorization_servers: [ISSUER] },
    [`${ISSUER}/.well-known/oauth-authorization-server`]: {
      issuer: ISSUER,
      authorization_endpoint: `${ISSUER}/oauth/authorize`,
      token_endpoint: `${ISSUER}/oauth/token`,
      pushed_authorization_request_endpoint: `${ISSUER}/oauth/par`,
      revocation_endpoint: `${ISSUER}/oauth/revoke`,
      scopes_supported: ["atproto"],
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none", "private_key_jwt"],
      token_endpoint_auth_signing_alg_values_supported: ["ES256"],
      dpop_signing_alg_values_supported: ["ES256"],
      authorization_response_iss_parameter_supported: true,
      require_pushed_authorization_requests: true,
      client_id_metadata_document_supported: true,
    },
    [`${ISSUER}/oauth/par`]: { request_uri: "urn:example:request", expires_in: 299 },
    [`${ISSUER}/oauth/token`]: { access_token: "secret-token", token_type: "DPoP", scope: "atproto", sub: ALICE },
    [`${ISSUER}/oauth/revoke`]: {},
  };
  const answer = answers[url.origin + url.pathname];
  requests.push({ url: url.href, body: typeof init?.body === "string" ? init.body : "" });
  return Promise.resolve(answer === undefined
    ? new Response("not found", { status: 404 })
    : Response.json(answer, { status: url.pathname === "/oauth/par" ? 201 : 200, headers: { "dpop-nonce": "nonce" } }));
}

const requests: { url: string; body: string }[] = [];

beforeEach(async () => {
  requests.length = 0;
  await kv.delete("contacts:allowlist");
  const posts = createMicropubStore({ MICROPUB_DB: base.MICROPUB_DB! });
  await posts.init();
  if (!(await posts.getPost(`${SITE}${POST}`))) {
    await posts.insertPost({
      url: `${SITE}${POST}`,
      type: "h-entry",
      properties: { content: ["Only for friends"], visibility: ["contacts"] },
      now: 1_000,
    });
  }
});

afterEach(() => vi.unstubAllGlobals());

describe("while the owner has it off", () => {
  it.each([
    "/oauth-client-metadata.json", "/atproto/callback?state=x", "/atproto/session",
  ])("answers %s with a plain 404", async (path) => {
    const response = await get(path, "", base);
    expect(response.status).toBe(404);
    expect(response.headers.get("content-type")).toContain("text/plain");
  });

  it("starts no sign-in, shows no form, and ignores a session from before", async () => {
    await setContacts(ALICE);
    expect((await login({ handle: "alice.example.net" }, {}, base)).status).toBe(404);
    expect(await (await get("/contacts/signin", "", base)).text()).not.toContain("handle");
    expect((await get(POST, await accountCookie(), base)).status).toBe(403);
  });
});

it("is off on an address where the protocol allows no sign-in", async () => {
  const local = { ...on, SITE_URL: undefined } as unknown as WorkerEnv;
  for (const origin of ["http://localhost:4321", "https://owner.example:8443"]) {
    expect((await get("/oauth-client-metadata.json", "", local, origin)).status).toBe(404);
    expect(await (await get("/contacts/signin", "", local, origin)).text()).not.toContain("/atproto/login");
  }
});

it("names the site as the client", async () => {
  const response = await get("/oauth-client-metadata.json");
  expect(await response.json()).toMatchObject({
    client_id: `${SITE}/oauth-client-metadata.json`,
    redirect_uris: [`${SITE}/atproto/callback`],
    scope: "atproto",
  });
});

describe("the sign-in page", () => {
  it("has a form for a handle, which comes back to the page with the post's address", async () => {
    const body = await (await get(`/contacts/signin?redirect=${encodeURIComponent(`${POST}?a=1&b="2`)}`)).text();
    expect(body).toContain('<form method="post" action="/atproto/login">');
    const returnTo = /name="return_to" value="([^"]*)"/.exec(body)![1]!;
    const url = new URL(returnTo.replaceAll("&amp;", "&"), SITE);
    expect(url.pathname).toBe("/contacts/signin");
    expect(url.searchParams.get("redirect")).toBe(`${POST}?a=1&b="2`);
  });

  it("doesn't offer it to a person who approves an app, which knows them by website", async () => {
    const page = await get(`/contacts/signin?redirect=${encodeURIComponent("/contacts/authorize?client_id=x")}`);
    expect(await page.text()).not.toContain("/atproto/login");
  });

  it("sends nobody on who didn't just come back, so two pages can't send a visitor in circles", async () => {
    await setContacts(ALICE);
    expect((await get("/contacts/signin", await accountCookie())).status).toBe(200);
  });

  it("explains an error, and shows no other text from the address", async () => {
    const denied = await (await get("/contacts/signin?returned=1&atproto_error=access_denied")).text();
    expect(denied).toContain("The sign-in was cancelled.");
    for (const code of ["toString", "<b>x</b>"]) {
      const other = await (await get(`/contacts/signin?returned=1&atproto_error=${encodeURIComponent(code)}`)).text();
      expect(other).not.toContain(code);
    }
  });

  it("tells a visitor who isn't a contact so, and gives them no post", async () => {
    await setContacts("bob.example", "did:plc:bobaaaaaaaaaaaaaaaaaaaaa");
    const cookie = await accountCookie();
    const page = await get("/contacts/signin?returned=1", cookie);
    expect(page.status).toBe(200);
    expect(await page.text()).toContain("signed in as @alice.example.net, but this site doesn&#39;t have you as a contact");
    expect((await get(POST, cookie)).status).toBe(403);
    expect((await get("/contacts/feed", cookie)).status).toBe(403);
  });

  it("still offers the form when the browser kept no session", async () => {
    const page = await get("/contacts/signin?returned=1");
    expect(page.status).toBe(200);
    expect(await page.text()).toContain("block cookies");
  });
});

describe("a contact's account", () => {
  it("opens a private post and the private feed until the owner removes the contact", async () => {
    await setContacts("bob.example", ALICE);
    const cookie = await accountCookie();
    const post = await get(POST, cookie);
    expect(post.status).toBe(200);
    expect(await post.text()).toContain("Only for friends");
    expect((await get("/contacts/feed", cookie)).status).toBe(200);
    await setContacts("bob.example");
    expect((await get(POST, cookie)).status).toBe(403);
  });

  it("counts by its DID, and never by its handle", async () => {
    await setContacts("alice.example.net");
    expect((await get(POST, await accountCookie())).status).toBe(403);
  });

  it("still works beside a website session that is no longer good", async () => {
    await setContacts(ALICE);
    const old = await createReaderSessionToken("gone.example", base.TOKEN_SIGNING_KEY);
    expect((await get(POST, `${READER_SESSION_COOKIE}=${old}; ${await accountCookie()}`)).status).toBe(200);
  });

  it("isn't used for a request that sends an app's token", async () => {
    await setContacts(ALICE);
    const request = new Request(`${SITE}${POST}`, {
      headers: { cookie: await accountCookie(), authorization: "Bearer wrong" },
    });
    expect((await worker.fetch(request, on, createExecutionContext())).status).toBe(403);
  });
});

it("signs a contact in, from the private post back to the private post", async () => {
  vi.stubGlobal("fetch", accountServers);
  await setContacts(ALICE);
  const closed = await get(POST);
  expect(closed.status).toBe(403);
  const signin = /href="([^"]*)">Sign in</.exec(await closed.text())![1]!;
  const page = await (await get(signin)).text();
  const returnTo = /name="return_to" value="([^"]*)"/.exec(page)![1]!.replaceAll("&amp;", "&");

  // The page's own policy hides the origin, so the browser's other header has to do.
  const started = await login(
    { handle: "alice.example.net", return_to: returnTo }, { origin: "null", "sec-fetch-site": "same-origin" });
  expect(started.status).toBe(200);
  expect(await started.text()).toContain(`${ISSUER}/oauth/authorize`);
  const browser = started.headers.getSetCookie()[0]!.split(";")[0]!;
  const pushed = new URLSearchParams(requests.find((r) => r.url === `${ISSUER}/oauth/par`)!.body);

  const answer = new URLSearchParams({ state: pushed.get("state")!, iss: ISSUER, code: "code" });
  const ctx = createExecutionContext();
  const returned = await worker.fetch(
    new Request(`${SITE}/atproto/callback?${answer}`, { headers: { cookie: browser } }), on, ctx);
  await waitOnExecutionContext(ctx);
  expect(returned.status).toBe(303);
  const session = returned.headers.getSetCookie()[0]!.split(";")[0]!;
  expect(requests.at(-1)!.url).toBe(`${ISSUER}/oauth/revoke`);

  const back = new URL(returned.headers.get("location")!);
  const last = await get(back.pathname + back.search, session);
  expect(last.status).toBe(302);
  expect(last.headers.get("location")).toBe(POST);
  expect((await get(POST, session)).status).toBe(200);
});

it("lets the form send the site's own origin, which the sign-in checks", async () => {
  // With `no-referrer`, a browser sends `Origin: null`.
  expect((await get("/contacts/signin")).headers.get("referrer-policy")).toBe("same-origin");
});

it("refuses a sign-in that another site starts", async () => {
  expect((await login({ handle: "alice.example.net" }, { origin: "https://evil.example" })).status).toBe(403);
});

it("doesn't let another site's forms use up a visitor's sign-ins", async () => {
  const headers = { "CF-Connecting-IP": "2001:db8:1237::3" };
  for (let i = 0; i < 21; i += 1) {
    expect((await login({ handle: "x" }, { ...headers, origin: "https://evil.example" })).status).toBe(403);
  }
  expect((await login({ handle: "not a handle" }, headers)).status).toBe(303);
});

it("limits the sign-ins from one address, and starts none when it can't count them", async () => {
  const headers = { "CF-Connecting-IP": "2001:db8:1237::2" };
  for (let i = 0; i < 20; i += 1) expect((await login({ handle: "not a handle" }, headers)).status).toBe(303);
  expect((await login({ handle: "not a handle" }, headers)).status).toBe(429);
  expect((await login({ handle: "not a handle" }, {}, { ...on, SOCIAL_KV: undefined })).status).toBe(429);
});
