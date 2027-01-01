import { env } from "cloudflare:workers";
import { createExecutionContext, runDurableObjectAlarm, waitOnExecutionContext } from "cloudflare:test";
import { createIndieAuthStore, type AuthorizationRequest } from "@dwk/indieauth";
import { signRequest, signRequestRfc9421 } from "@dwk/activitypub";
import { generateSigningJwk, type SolidOidcAuthorizationRequest } from "@dwk/solid-oidc";
import { beforeEach, expect, test, vi } from "vitest";
import {
  newPostObjectIri,
  notifyLinkedSitesOfRemoval,
  microsubSite,
  otherAddressMainOrigin,
  retractFromFollowers,
  validateInboxFields,
  isRateLimited,
  handleInbox,
  buildInboxForwardRaw,
  handleIndieAuthConsent,
  createConsentToken,
  verifyConsentToken,
  createMastodonConsentToken,
  createSolidOidcConsentToken,
  verifyMastodonConsentToken,
  verifySolidOidcConsentToken,
  handleSolidOidc,
  handleSolidOidcConsent,
  handleSolidPod,
  handleWebdav,
  handleWebdavCredentials,
  activityPubConfig,
  resolveFanOutAddressing,
  resolveIntegrityKey,
  syndicatePublishedPost,
  webmentionTargets,
  withHandleInProfileReports,
  type InboxKV,
  type PublishedPost,
  type WorkerEnv,
} from "./worker";
import worker from "./worker";
import { tagFediverseUrl } from "./utm-codes.ts";
import { parseForms } from "../src/lib/form-fields.ts";
import { createMicropubStore } from "@dwk/micropub";
import { READER_SESSION_COOKIE, createReaderSessionToken } from "./reader-session.ts";
import { normalizeReaderIdentity } from "./reader-identity.ts";
import { createHandleMcp, isMcpRateLimited, isMcpToolCallRequest, mcpRateLimitKey } from "./mcp-server.ts";
import type { McpConfigArtifact } from "./mcp-config.ts";

// The requests below go to owner.example, so it is the main address. The pool's own SITE_URL
// (vitest.config.ts) is another host, so its queue consumer never fetches the pages they name.
const testEnv = { ...env, SITE_URL: "https://owner.example" } as unknown as WorkerEnv;

beforeEach(async () => {
  await createIndieAuthStore(testEnv).init();
});

function makeFakeKV(initial: Record<string, string> = {}): InboxKV & { store: Map<string, string> } {
  const store = new Map(Object.entries(initial));
  return {
    store,
    async get(key: string) {
      return store.has(key) ? store.get(key)! : null;
    },
    async put(key: string, value: string) {
      store.set(key, value);
    },
  };
}

/** A minimal `Fetcher`-shaped stub for `env.ASSETS`: maps exact request URLs (pathname only) to
 *  canned responses, everything else 404s. Cast through `unknown`, matching `assetsAlways404`
 *  below — the real `Fetcher` type also requires a `connect()` method this stub doesn't need. */
function makeFakeAssets(responses: Record<string, { status: number; body?: string }>): WorkerEnv["ASSETS"] {
  return {
    async fetch(request: Request) {
      const pathname = new URL(request.url).pathname;
      const canned = responses[pathname];
      if (!canned) return new Response(null, { status: 404 });
      return new Response(canned.body ?? null, { status: canned.status });
    },
  } as unknown as WorkerEnv["ASSETS"];
}

test("validateInboxFields: trims and accepts complete fields", () => {
  const result = validateInboxFields({ subject: " Hello ", from: " a@example.com ", message: " hi " });
  expect(result).toEqual({ subject: "Hello", from: "a@example.com", message: "hi" });
});

test("validateInboxFields: rejects a missing field", () => {
  expect(validateInboxFields({ subject: "Hello", from: "a@example.com", message: "" })).toBeNull();
});

test("validateInboxFields: rejects an over-long field", () => {
  expect(
    validateInboxFields({ subject: "x".repeat(201), from: "a@example.com", message: "hi" }),
  ).toBeNull();
});

test("isRateLimited: allows up to the window max, then blocks", async () => {
  const kv = makeFakeKV();
  for (let i = 0; i < 5; i++) {
    expect(await isRateLimited(kv, "1.2.3.4")).toBe(false);
  }
  expect(await isRateLimited(kv, "1.2.3.4")).toBe(true);
});

test("isRateLimited: tracks separate IPs independently", async () => {
  const kv = makeFakeKV();
  for (let i = 0; i < 5; i++) await isRateLimited(kv, "1.2.3.4");
  expect(await isRateLimited(kv, "5.6.7.8")).toBe(false);
});

test("handleInbox: stages a valid JSON submission and returns 202", async () => {
  const kv = makeFakeKV();
  const request = new Request("https://example.com/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi there" }),
  });
  const response = await handleInbox(request, { INBOX_KV: kv });
  expect(response.status).toBe(202);
  // 2 keys, not 1: isRateLimited() always writes a `ratelimit:<ip>` counter as a side effect on
  // every allowed call, in addition to the `inbox:<id>` staged submission written here.
  expect(kv.store.size).toBe(2);
  const [, stagedRaw] = [...kv.store.entries()].find(([key]) => key.startsWith("inbox:"))!;
  const staged = JSON.parse(stagedRaw);
  expect(staged.subject).toBe("Hello");
  expect(staged.from).toBe("a@example.com");
  expect(staged.message).toBe("Hi there");
  expect(typeof staged.id).toBe("string");
  expect(typeof staged.receivedAt).toBe("string");
});

test("handleInbox: silently drops a honeypot-tripped submission", async () => {
  const kv = makeFakeKV();
  const request = new Request("https://example.com/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      subject: "Hello", from: "a@example.com", message: "Hi", website: "http://spam.example",
    }),
  });
  const response = await handleInbox(request, { INBOX_KV: kv });
  expect(response.status).toBe(202);
  // 1 key, not 0: rate limiting runs before the honeypot check in handleInbox, so this call still
  // writes the `ratelimit:<ip>` counter — a honeypot-tripped request still consumes a rate-limit
  // slot, which is correct: bots shouldn't be exempt from rate limiting just because they tripped
  // the honeypot.
  expect(kv.store.size).toBe(1);
});

test("handleInbox: a plain form post goes back to the page with the form", async () => {
  const post = (referer: string, website = "") =>
    handleInbox(
      new Request("https://example.com/inbox", {
        method: "POST",
        headers: { "Sec-Fetch-Mode": "navigate", Referer: referer },
        body: new URLSearchParams({ subject: "Hello", from: "a@example.com", message: "Hi", website }),
      }),
      { INBOX_KV: makeFakeKV() },
    );
  const response = await post("https://example.com/contact/?ref=home#form");
  expect(response.status).toBe(303);
  expect(response.headers.get("Location")).toBe("https://example.com/contact/?ref=home#contact-sent");
  // The honeypot gives the same answer, so a bot can't tell.
  expect((await post("https://example.com/contact/", "http://spam.example")).status).toBe(303);
  // Never to another site.
  expect((await post("https://other.example/contact/")).status).toBe(202);
  expect((await post("not a url")).status).toBe(202);
});

const ownerForms = parseForms([
  {
    id: "volunteer",
    name: "Volunteer sign-up",
    fields: [
      { id: "mail", type: "email", label: "Your email", required: true },
      { id: "help", type: "choices", label: "How do you want to help?", options: ["Beds", "Plant sale"] },
      { id: "ok", type: "checkbox", label: "Keep my details." },
    ],
  },
]);

function ownerFormRequest(values: [string, string][], headers: Record<string, string> = {}): Request {
  return new Request("https://example.com/inbox", { method: "POST", headers, body: new URLSearchParams(values) });
}

test("handleInbox: keeps the answers of a form with the owner's fields, and the same as text", async () => {
  const kv = makeFakeKV();
  const request = ownerFormRequest([
    ["form", "volunteer"], ["answer-mail", "noor@example.com"], ["answer-help[]", "Beds"], ["answer-help[]", "Plant sale"],
    ["answer-other", "not a field"],
  ]);
  expect((await handleInbox(request, { INBOX_KV: kv }, ownerForms)).status).toBe(202);
  const [, staged] = [...kv.store.entries()].find(([key]) => key.startsWith("inbox:"))!;
  expect(JSON.parse(staged)).toEqual({
    id: expect.any(String),
    receivedAt: expect.any(String),
    form: "volunteer",
    subject: "Volunteer sign-up",
    from: "noor@example.com",
    message: "Your email\nnoor@example.com\n\nHow do you want to help?\nBeds, Plant sale\n\nKeep my details.\nNo",
    answers: [
      { field: "mail", label: "Your email", value: "noor@example.com" },
      { field: "help", label: "How do you want to help?", value: ["Beds", "Plant sale"] },
      { field: "ok", label: "Keep my details.", value: false },
    ],
  });
});

test("handleInbox: refuses answers that the owner's form can't have, and says which", async () => {
  for (const [values, words] of [
    [[["form", "volunteer"]], "Your email"],
    [[["form", "volunteer"], ["answer-mail", "a@example.com"], ["answer-help[]", "Money"]], "How do you want to help?"],
    [[["form", "gone"], ["answer-mail", "a@example.com"]], "isn't on the site"],
  ] as [[string, string][], string][]) {
    const kv = makeFakeKV();
    const response = await handleInbox(ownerFormRequest(values), { INBOX_KV: kv }, ownerForms);
    expect(response.status).toBe(400);
    expect(await response.text()).toContain(words);
    expect([...kv.store.keys()].some((key) => key.startsWith("inbox:"))).toBe(false);
  }
});

test("handleInbox: a plain post of an owner's form goes back to that form's thank-you line", async () => {
  const headers = { "Sec-Fetch-Mode": "navigate", Referer: "https://example.com/volunteer/" };
  const answers: [string, string][] = [["form", "volunteer"], ["answer-mail", "a@example.com"]];
  for (const [values, hash] of [
    [answers, "form-volunteer-sent"],
    // A bot can't tell that it was caught, and can't choose what is in the address.
    [[...answers, ["website", "x"]], "form-volunteer-sent"],
    [[["form", "a/b"], ["website", "x"]], "contact-sent"],
  ] as [[string, string][], string][]) {
    const response = await handleInbox(ownerFormRequest(values, headers), { INBOX_KV: makeFakeKV() }, ownerForms);
    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(`https://example.com/volunteer/#${hash}`);
  }
});

test("handleInbox: a form with Turnstile takes only what Cloudflare confirms", async () => {
  const forms = ownerForms.map((form) => ({ ...form, turnstile: true as const }));
  const values: [string, string][] = [["form", "volunteer"], ["answer-mail", "a@example.com"], ["cf-turnstile-response", "token"]];
  const send = async (sent: [string, string][], secret?: string) => {
    const kv = makeFakeKV();
    const request = ownerFormRequest(sent, { "CF-Connecting-IP": "192.0.2.7" });
    const { status } = await handleInbox(request, { INBOX_KV: kv, TURNSTILE_SECRET_KEY: secret }, forms);
    return { status, kept: [...kv.store.keys()].some((key) => key.startsWith("inbox:")) };
  };
  const answer = vi.fn(async (_url: string, _init?: RequestInit) => Response.json({ success: true }));
  vi.stubGlobal("fetch", answer);
  try {
    expect(await send(values, "secret")).toEqual({ status: 202, kept: true });
    const [url, init] = answer.mock.calls[0];
    expect(url).toBe("https://challenges.cloudflare.com/turnstile/v0/siteverify");
    expect(Object.fromEntries(init!.body as URLSearchParams)).toEqual({
      secret: "secret", response: "token", remoteip: "192.0.2.7",
    });

    expect(await send(values.slice(0, 2), "secret")).toEqual({ status: 403, kept: false });
    // A wrong answer doesn't use up the result.
    expect((await send([values[0], values[2]], "secret")).status).toBe(400);
    expect(answer).toHaveBeenCalledTimes(1);

    answer.mockResolvedValueOnce(Response.json({ success: false }));
    expect(await send(values, "secret")).toEqual({ status: 403, kept: false });
    vi.spyOn(console, "error").mockImplementationOnce(() => {});
    answer.mockRejectedValueOnce(new Error("offline"));
    expect(await send(values, "secret")).toEqual({ status: 403, kept: false });

    // Before a publish could make the widget, the page has no check either.
    answer.mockClear();
    expect(await send(values.slice(0, 2))).toEqual({ status: 202, kept: true });
    expect(answer).not.toHaveBeenCalled();
  } finally {
    vi.unstubAllGlobals();
  }
});

test("handleInbox: more people at one address can send a form with Turnstile", async () => {
  vi.stubGlobal("fetch", async () => Response.json({ success: true }));
  try {
    for (const [turnstile, taken] of [[true, 30], [undefined, 5]] as const) {
      const kv = makeFakeKV();
      const forms = ownerForms.map((form) => ({ ...form, turnstile }));
      const statuses: number[] = [];
      for (let count = 0; count <= taken; count += 1) {
        const request = ownerFormRequest([["form", "volunteer"], ["answer-mail", "a@example.com"], ["cf-turnstile-response", "t"]]);
        statuses.push((await handleInbox(request, { INBOX_KV: kv, TURNSTILE_SECRET_KEY: "secret" }, forms)).status);
      }
      expect(statuses.indexOf(429)).toBe(taken);
    }
  } finally {
    vi.unstubAllGlobals();
  }
});

test("handleInbox: rejects a non-POST method", async () => {
  const kv = makeFakeKV();
  const request = new Request("https://example.com/inbox", { method: "GET" });
  const response = await handleInbox(request, { INBOX_KV: kv });
  expect(response.status).toBe(405);
});

test("handleInbox: 429s once the per-IP rate limit is exceeded", async () => {
  const kv = makeFakeKV();
  const makeRequest = () =>
    new Request("https://example.com/inbox", {
      method: "POST",
      headers: { "content-type": "application/json", "CF-Connecting-IP": "1.2.3.4" },
      body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi" }),
    });
  for (let i = 0; i < 5; i++) {
    const response = await handleInbox(makeRequest(), { INBOX_KV: kv });
    expect(response.status).toBe(202);
  }
  const limited = await handleInbox(makeRequest(), { INBOX_KV: kv });
  expect(limited.status).toBe(429);
});

test("handleInbox: 500s when INBOX_KV isn't bound", async () => {
  const request = new Request("https://example.com/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi" }),
  });
  const response = await handleInbox(request, {});
  expect(response.status).toBe(500);
});

function makeFakeSendEmail(): { send: (message: unknown) => Promise<void>; calls: unknown[] } {
  const calls: unknown[] = [];
  return {
    calls,
    async send(message: unknown) {
      calls.push(message);
    },
  };
}

test("handleInbox: forwards to SEND_EMAIL when both it and INBOX_FORWARD_EMAIL are bound", async () => {
  const kv = makeFakeKV();
  const sendEmail = makeFakeSendEmail();
  const request = new Request("https://my-site.example/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi there" }),
  });
  const response = await handleInbox(request, {
    INBOX_KV: kv,
    SEND_EMAIL: sendEmail as never,
    INBOX_FORWARD_EMAIL: "owner@example.com",
  });
  expect(response.status).toBe(202);
  expect(sendEmail.calls.length).toBe(1);
});

test("handleInbox: still stages the submission and returns 202 when SEND_EMAIL.send rejects", async () => {
  const kv = makeFakeKV();
  const sendEmail = {
    async send() {
      throw new Error("destination address not verified");
    },
  };
  const request = new Request("https://my-site.example/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi there" }),
  });
  const response = await handleInbox(request, {
    INBOX_KV: kv,
    SEND_EMAIL: sendEmail as never,
    INBOX_FORWARD_EMAIL: "owner@example.com",
  });
  expect(response.status).toBe(202);
  const [, stagedRaw] = [...kv.store.entries()].find(([key]) => key.startsWith("inbox:"))!;
  expect(JSON.parse(stagedRaw).subject).toBe("Hello");
});

test("handleInbox: does not call SEND_EMAIL.send when INBOX_FORWARD_EMAIL is unset", async () => {
  const kv = makeFakeKV();
  const sendEmail = makeFakeSendEmail();
  const request = new Request("https://my-site.example/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hello", from: "a@example.com", message: "Hi there" }),
  });
  const response = await handleInbox(request, { INBOX_KV: kv, SEND_EMAIL: sendEmail as never });
  expect(response.status).toBe(202);
  expect(sendEmail.calls.length).toBe(0);
});

test("buildInboxForwardRaw: base64-encodes the subject header, so embedded CRLF can't inject a header", () => {
  const raw = buildInboxForwardRaw("inbox@my-site.example", "owner@example.com", {
    id: "abc-123",
    receivedAt: "2026-08-18T00:00:00.000Z",
    subject: "Hi\r\nBcc: attacker@evil.example",
    from: "a@example.com",
    message: "hello",
  });
  // The header/body boundary is the *first* blank line — split only there, not on every blank
  // line the body itself may contain (the injected value's own CRLF creates one further down).
  const headerEnd = raw.indexOf("\r\n\r\n");
  const headerBlock = raw.slice(0, headerEnd);
  const bodyBlock = raw.slice(headerEnd + 4);
  expect(headerBlock).not.toContain("Bcc:");
  expect(headerBlock).toMatch(/^Subject: =\?UTF-8\?B\?[A-Za-z0-9+/=]+\?=$/m);
  // The raw, unencoded content only ever appears in the body, after the header/body separator.
  expect(bodyBlock).toContain("Hi\r\nBcc: attacker@evil.example");
});

test("buildInboxForwardRaw: puts from/message in the body untouched and the recipient in To", () => {
  const raw = buildInboxForwardRaw("inbox@my-site.example", "owner@example.com", {
    id: "abc-123",
    receivedAt: "2026-08-18T00:00:00.000Z",
    subject: "Hello",
    from: "a@example.com",
    message: "Hi there",
  });
  expect(raw).toContain("To: <owner@example.com>");
  expect(raw).toContain('From: "Site Inbox" <inbox@my-site.example>');
  expect(raw).toContain("From: a@example.com");
  expect(raw).toContain("Hi there");
  expect(raw).toContain("Submission ID: abc-123");
});

function decodeRfc2047(headerValue: string): string {
  const words = [...headerValue.matchAll(/=\?UTF-8\?B\?([A-Za-z0-9+/=]+)\?=/g)].map((m) => m[1]!);
  const bytes = words.flatMap((w) => [...atob(w)].map((c) => c.charCodeAt(0)));
  return new TextDecoder().decode(new Uint8Array(bytes));
}

test("buildInboxForwardRaw: folds a near-MAX_SUBJECT_LENGTH subject into multiple RFC 2047 encoded-words, each within the 75-char cap", () => {
  const longSubject = "x".repeat(200); // MAX_SUBJECT_LENGTH
  const raw = buildInboxForwardRaw("inbox@my-site.example", "owner@example.com", {
    id: "abc-123",
    receivedAt: "2026-08-18T00:00:00.000Z",
    subject: longSubject,
    from: "a@example.com",
    message: "hi",
  });
  const headerEnd = raw.indexOf("\r\n\r\n");
  const headerBlock = raw.slice(0, headerEnd);
  const subjectMatch = headerBlock.match(/Subject: ([\s\S]*?)\r\nMIME-Version:/);
  expect(subjectMatch).not.toBeNull();
  const subjectHeader = subjectMatch![1]!;
  const lines = subjectHeader.split("\r\n ");
  expect(lines.length).toBeGreaterThan(1);
  for (const line of lines) {
    expect(line.length).toBeLessThanOrEqual(75);
    expect(line).toMatch(/^=\?UTF-8\?B\?[A-Za-z0-9+/=]+\?=$/);
  }
  expect(decodeRfc2047(subjectHeader)).toBe(`[Inbox] ${longSubject}`);
});

test("buildInboxForwardRaw: a multi-byte-character subject decodes correctly across an encoded-word fold boundary", () => {
  // A run of 3-byte UTF-8 characters (each "🙂"-adjacent BMP emoji-free code point) long enough
  // to straddle the 45-byte-per-word boundary, verifying the UTF-8 boundary backoff doesn't
  // corrupt a character split across two words.
  const longSubject = "café ".repeat(40); // each "é" is 2 bytes — forces non-ASCII byte splits
  const raw = buildInboxForwardRaw("inbox@my-site.example", "owner@example.com", {
    id: "abc-123",
    receivedAt: "2026-08-18T00:00:00.000Z",
    subject: longSubject,
    from: "a@example.com",
    message: "hi",
  });
  const headerEnd = raw.indexOf("\r\n\r\n");
  const subjectMatch = raw.slice(0, headerEnd).match(/Subject: ([\s\S]*?)\r\nMIME-Version:/);
  expect(decodeRfc2047(subjectMatch![1]!)).toBe(`[Inbox] ${longSubject}`);
});

function base64url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function pkceChallenge(verifier: string): Promise<string> {
  return base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))));
}

/**
 * `accessToken`, when supplied, adds the RFC 9449 `ath` claim (base64url SHA-256 of the access
 * token) that `@dwk/dpop`'s `verifyDpopProof` requires whenever it's checking a proof against a
 * bound access token (i.e. every Micropub/media resource request — Task 9, #360). Omit it for
 * proofs that don't carry an access token yet, like the `/token` exchange itself.
 */
async function dpopProof(
  url: string,
  method = "POST",
  keyPair?: CryptoKeyPair,
  accessToken?: string,
): Promise<string> {
  const pair = keyPair ?? await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  ) as CryptoKeyPair;
  const jwk = await crypto.subtle.exportKey("jwk", pair.publicKey);
  const header = base64url(new TextEncoder().encode(JSON.stringify({ typ: "dpop+jwt", alg: "ES256", jwk })));
  const payload = base64url(new TextEncoder().encode(JSON.stringify({
    jti: crypto.randomUUID(),
    htm: method,
    htu: url,
    iat: Math.floor(Date.now() / 1000),
    ...(accessToken !== undefined
      ? { ath: base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(accessToken)))) }
      : {}),
  })));
  const signingInput = new TextEncoder().encode(`${header}.${payload}`);
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, signingInput);
  return `${header}.${payload}.${base64url(new Uint8Array(signature))}`;
}

/**
 * Distinct `CF-Connecting-IP` per `mintAccessToken` call, so repeated calls across the file's
 * Micropub tests (Task 9, #360) don't share one IP's consent-endpoint rate-limit bucket
 * (`RATE_LIMIT_MAX_PER_WINDOW` in worker.ts) — this suite's D1/KV storage is not test-isolated
 * (see the module-level `beforeEach` re-`init`ing `AUTH_DB`), so counters accumulate across
 * tests within the file, not just within one test. Starts past the fixed IPs the IndieAuth
 * consent tests above use explicitly (192.0.2.35-43, .99).
 */
let mintAccessTokenIPCounter = 150;

/**
 * An app's sign-in up to the owner's approval: the code it receives, and the form that trades it for
 * a token at `/token`.
 */
async function approvedTokenRequest(
  scope: string,
  appEnv: WorkerEnv = testEnv,
  resource?: string,
): Promise<{ page: string; form: URLSearchParams }> {
  const send = (request: Request) => worker.fetch(request, appEnv, createExecutionContext());
  const verifier = `anglesite-mint-verifier-${crypto.randomUUID()}-with-more-than-forty-three-characters`;
  const challenge = await pkceChallenge(verifier);
  const authorize = new URL("https://owner.example/authorize");
  authorize.search = new URLSearchParams({
    client_id: "https://client.example/app",
    redirect_uri: "https://client.example/callback",
    response_type: "code",
    state: crypto.randomUUID(),
    code_challenge: challenge,
    code_challenge_method: "S256",
    scope,
    ...(resource === undefined ? {} : { resource }),
  }).toString();

  const page = await (await send(new Request(authorize))).text();

  const consentForm = new URLSearchParams(authorize.search);
  consentForm.set("password", "correct horse battery staple");
  const consent = await send(new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      "CF-Connecting-IP": `192.0.2.${mintAccessTokenIPCounter++}`,
    },
    body: consentForm,
  }));
  const approvedURL = new URL(consent.headers.get("location")!);
  const approval = await send(new Request(approvedURL));
  const clientCallback = new URL(approval.headers.get("location")!);
  return {
    page,
    form: new URLSearchParams({
      grant_type: "authorization_code",
      code: clientCallback.searchParams.get("code")!,
      client_id: "https://client.example/app",
      redirect_uri: "https://client.example/callback",
      code_verifier: verifier,
    }),
  };
}

/**
 * Runs the full PKCE + owner-consent + token-exchange flow (mirroring the inline steps in
 * "IndieAuth owner consent completes PKCE sign-in and issues a DPoP token" above) and returns
 * the issued access token plus the key pair its DPoP binding was minted with — callers that need
 * to make an authorized resource request (Task 9's Micropub tests) must reuse this same key pair
 * to prove possession, not generate a fresh one.
 */
async function mintAccessToken(scope: string, resource?: string): Promise<{ token: string; keyPair: CryptoKeyPair }> {
  const keyPair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  ) as CryptoKeyPair;
  const { form } = await approvedTokenRequest(scope, testEnv, resource);

  const tokenURL = "https://owner.example/token";
  const tokenResponse = await fetchWorker(new Request(tokenURL, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      DPoP: await dpopProof(tokenURL, "POST", keyPair),
    },
    body: form,
  }));
  const body = await tokenResponse.json() as { access_token: string };
  return { token: body.access_token, keyPair };
}

async function fetchWorker(request: Request): Promise<Response> {
  return worker.fetch(request, testEnv, createExecutionContext());
}

// --- Generic route dispatch (#746) ---------------------------------------------------------
// These run through worker.fetch inside the workerd pool, i.e. the same runtime `cf dev`
// uses, so the dispatch behavior they pin down is what local preview and production serve.

test("routing: undeclared method gets 405 with an Allow header naming the declared methods", async () => {
  const inbox = await fetchWorker(new Request("https://owner.example/inbox", { method: "GET" }));
  expect(inbox.status).toBe(405);
  expect(inbox.headers.get("allow")).toBe("POST");

  const metadata = await fetchWorker(
    new Request("https://owner.example/.well-known/oauth-authorization-server", { method: "POST" }),
  );
  expect(metadata.status).toBe(405);
  expect(metadata.headers.get("allow")).toBe("GET, HEAD");
});

test("issues proof: served as plain text only while the proof var is set (#2095)", async () => {
  const url = "https://owner.example/.well-known/anglesite-issues-proof";
  const proof = "ab".repeat(32);
  const on = await worker.fetch(new Request(url), { ...testEnv, ANGLESITE_ISSUES_PROOF: proof }, createExecutionContext());
  expect(on.status).toBe(200);
  expect(on.headers.get("content-type")).toBe("text/plain; charset=utf-8");
  expect(on.headers.get("cache-control")).toBe("no-store");
  expect(await on.text()).toBe(`${proof}\n`);

  const off = await fetchWorker(new Request(url));
  expect(off.status).toBe(404);
  const malformed = await worker.fetch(new Request(url), { ...testEnv, ANGLESITE_ISSUES_PROOF: "<script>" }, createExecutionContext());
  expect(malformed.status).toBe(404);
});

test("routing: HEAD mirrors GET's status and headers with an empty body where declared", async () => {
  const get = await fetchWorker(new Request("https://owner.example/.well-known/oauth-authorization-server"));
  const head = await fetchWorker(
    new Request("https://owner.example/.well-known/oauth-authorization-server", { method: "HEAD" }),
  );
  expect(head.status).toBe(get.status);
  expect(head.headers.get("content-type")).toBe(get.headers.get("content-type"));
  expect(await head.text()).toBe("");
});

test("routing: query parameters reach the handler unchanged", async () => {
  // The authorize handler can only render this consent page by reading the query it was sent.
  const authorize = new URL("https://owner.example/authorize");
  authorize.search = new URLSearchParams({
    client_id: "https://client.example/app",
    redirect_uri: "https://client.example/callback",
    response_type: "code",
    state: "state-query-preserved",
    code_challenge: await pkceChallenge("query-preservation-verifier-that-is-long-enough-to-be-valid"),
    code_challenge_method: "S256",
    scope: "create",
  }).toString();
  const response = await fetchWorker(new Request(authorize));
  expect(response.status).toBe(200);
  const body = await response.text();
  expect(body).toContain("https://client.example/app");
  expect(body).toContain("state-query-preserved");
});

test("routing: unknown well-known names and the bare directory return a plain 404, not HTML", async () => {
  for (const path of ["/.well-known", "/.well-known/", "/.well-known/does-not-exist"]) {
    const response = await fetchWorker(new Request(`https://owner.example${path}`));
    expect(response.status).toBe(404);
    expect(response.headers.get("content-type")).toContain("text/plain");
  }
});

test("routing: case, trailing-slash, and encoded well-known variants return a true 404", async () => {
  for (const path of [
    "/.WELL-KNOWN/oauth-authorization-server",
    "/.well-known/oauth-authorization-server/",
    "/.well-known/OAuth-Authorization-Server",
    "/%2Ewell-known/oauth-authorization-server",
  ]) {
    const response = await fetchWorker(new Request(`https://owner.example${path}`));
    expect(response.status).toBe(404);
    expect(response.headers.get("content-type")).toContain("text/plain");
  }
});

test("routing: malformed percent-encoding returns a true 404", async () => {
  const response = await fetchWorker(new Request("https://owner.example/%E0%A4%A"));
  expect(response.status).toBe(404);
  expect(response.headers.get("content-type")).toContain("text/plain");
});

test("routing: unrelated paths fall through to the asset-first branch", async () => {
  // The vitest miniflare env deliberately has no ASSETS binding, so reaching the asset branch
  // surfaces as its 500 sentinel — proving an unclaimed path was neither 404'd nor 405'd by
  // the dispatcher.
  const response = await fetchWorker(new Request("https://owner.example/about"));
  expect(response.status).toBe(500);
  expect(await response.text()).toBe("No assets binding configured");
});

test("routing: /x/goal is handled unconditionally (#1270 slice 2), even with no running experiment", async () => {
  const postResponse = await fetchWorker(
    new Request("https://owner.example/x/goal?e=homepage-hero", { method: "POST" }),
  );
  expect(postResponse.status).toBe(204);

  const getResponse = await fetchWorker(new Request("https://owner.example/x/goal?e=homepage-hero"));
  expect(getResponse.status).toBe(405);
  expect(getResponse.headers.get("allow")).toBe("POST");
});

test("routing: with no running experiment configured, existing routes are unaffected", async () => {
  const postResponse = await fetchWorker(
    new Request("https://owner.example/inbox", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ subject: "Hi", from: "a@example.com", message: "hello" }),
    }),
  );
  expect(postResponse.status).toBe(202);

  const assetResponse = await fetchWorker(new Request("https://owner.example/about"));
  expect(assetResponse.status).toBe(500);
  expect(await assetResponse.text()).toBe("No assets binding configured");
});

test("IndieAuth metadata advertises a full RFC 8414 authorization-server document (#1580)", async () => {
  const response = await fetchWorker(new Request("https://owner.example/.well-known/oauth-authorization-server"));
  expect(response.status).toBe(200);
  await expect(response.json()).resolves.toMatchObject({
    issuer: "https://owner.example",
    authorization_endpoint: "https://owner.example/authorize",
    token_endpoint: "https://owner.example/token",
    revocation_endpoint: "https://owner.example/revocation",
    revocation_endpoint_auth_methods_supported: ["none"],
    grant_types_supported: ["authorization_code"],
    response_types_supported: ["code"],
    code_challenge_methods_supported: ["S256"],
    token_endpoint_auth_methods_supported: ["none"],
    scopes_supported: ["create", "update", "delete", "media", "follow", "channels", "read"],
  });
});

test("RFC 9728 protected-resource metadata points agents at this site's own authorization server (#1577)", async () => {
  const response = await fetchWorker(new Request("https://owner.example/.well-known/oauth-protected-resource"));
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toBe("application/json");
  await expect(response.json()).resolves.toStrictEqual({
    resource: "https://owner.example",
    authorization_servers: ["https://owner.example"],
    scopes_supported: ["create", "update", "delete", "media", "follow", "channels", "read"],
    dpop_bound_access_tokens_required: true,
    dpop_signing_alg_values_supported: ["ES256", "ES384", "RS256", "PS256"],
  });
});

test("routing: protected-resource metadata rejects undeclared methods and mirrors HEAD", async () => {
  const post = await fetchWorker(
    new Request("https://owner.example/.well-known/oauth-protected-resource", { method: "POST" }),
  );
  expect(post.status).toBe(405);
  expect(post.headers.get("allow")).toBe("GET, HEAD");

  const get = await fetchWorker(new Request("https://owner.example/.well-known/oauth-protected-resource"));
  const head = await fetchWorker(
    new Request("https://owner.example/.well-known/oauth-protected-resource", { method: "HEAD" }),
  );
  expect(head.status).toBe(get.status);
  expect(head.headers.get("content-type")).toBe(get.headers.get("content-type"));
  expect(await head.text()).toBe("");
});

test("RFC 9727 API catalog lists every live protocol when fully provisioned (#1659)", async () => {
  const response = await fetchWorker(new Request("https://owner.example/.well-known/api-catalog"));
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toBe("application/linkset+json");
  const body = (await response.json()) as { linkset: { anchor: string; "service-desc": { href: string }[] }[] };
  expect(body.linkset.map((entry) => entry.anchor)).toStrictEqual([
    "https://owner.example/.well-known/oauth-authorization-server",
    "https://owner.example/webmention",
    "https://owner.example/micropub",
    "https://owner.example/websub",
    "https://owner.example/users/site",
    "https://owner.example/.well-known/webfinger",
    "https://owner.example/.well-known/nodeinfo",
  ]);
  const indieauth = body.linkset[0];
  expect(indieauth["service-desc"]).toStrictEqual([{ href: "https://indieauth.spec.indieweb.org/" }]);
});

test("RFC 9727 API catalog always lists IndieAuth even with nothing else provisioned", async () => {
  const bareEnv = {
    ...testEnv,
    WEBMENTION_QUEUE: undefined,
    MICROPUB_DB: undefined,
    WEBSUB_QUEUE: undefined,
    WEBSUB_DB: undefined,
    ACTOR: undefined,
  } as WorkerEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/.well-known/api-catalog"),
    bareEnv,
    createExecutionContext(),
  );
  const body = (await response.json()) as { linkset: { anchor: string }[] };
  expect(body.linkset.map((entry) => entry.anchor)).toStrictEqual([
    "https://owner.example/.well-known/oauth-authorization-server",
  ]);
});

test("RFC 9727 API catalog omits an unprovisioned protocol and keeps the rest", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/.well-known/api-catalog"),
    { ...testEnv, MICROPUB_DB: undefined } as WorkerEnv,
    createExecutionContext(),
  );
  const body = (await response.json()) as { linkset: { anchor: string }[] };
  const anchors = body.linkset.map((entry) => entry.anchor);
  expect(anchors).not.toContain("https://owner.example/micropub");
  expect(anchors).toContain("https://owner.example/webmention");
});

test("routing: api-catalog rejects undeclared methods and mirrors HEAD", async () => {
  const post = await fetchWorker(new Request("https://owner.example/.well-known/api-catalog", { method: "POST" }));
  expect(post.status).toBe(405);
  expect(post.headers.get("allow")).toBe("GET, HEAD");

  const get = await fetchWorker(new Request("https://owner.example/.well-known/api-catalog"));
  const head = await fetchWorker(new Request("https://owner.example/.well-known/api-catalog", { method: "HEAD" }));
  expect(head.status).toBe(get.status);
  expect(head.headers.get("content-type")).toBe(get.headers.get("content-type"));
  expect(await head.text()).toBe("");
});

interface AICatalog {
  specVersion: string;
  host: { displayName: string };
  entries: {
    identifier: string;
    displayName: string;
    type: string;
    description: string;
    representativeQueries: string[];
    data: { linkset: { anchor: string }[] };
  }[];
}

// `testEnv`'s SITE_URL.
const canonicalOrigin = "https://owner.example";
const aiCatalogRequest = (method = "GET", origin = canonicalOrigin) =>
  new Request(`${origin}/.well-known/ai-catalog.json`, { method });

test("the AI catalog has one searchable entry for each live API (#1661)", async () => {
  const response = await fetchWorker(aiCatalogRequest());
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toBe("application/ai-catalog+json");
  const catalog = (await response.json()) as AICatalog;
  expect(catalog.specVersion).toBe("1.0");
  expect(catalog.host).toStrictEqual({ displayName: "owner.example" });
  expect(catalog.entries.map((entry) => entry.identifier)).toStrictEqual([
    "urn:air:owner.example:indieauth",
    "urn:air:owner.example:webmention",
    "urn:air:owner.example:micropub",
    "urn:air:owner.example:websub",
    "urn:air:owner.example:activitypub",
  ]);
  for (const entry of catalog.entries) {
    expect(entry.type).toBe("application/linkset+json");
    expect(entry.displayName).toBeTruthy();
    // The specification asks for 2 to 5; an entry outside that can't be found by search.
    expect(entry.representativeQueries.length).toBeGreaterThanOrEqual(2);
    expect(entry.representativeQueries.length).toBeLessThanOrEqual(5);
    // Exactly one of `url` and `data`.
    expect(entry).not.toHaveProperty("url");
  }
});

test("the AI catalog is the same document on every host the Worker answers on", async () => {
  const canonical = await (await fetchWorker(aiCatalogRequest())).text();
  for (const origin of ["https://my-site.workers.dev", "https://mta-sts.owner.example"]) {
    expect(await (await fetchWorker(aiCatalogRequest("GET", origin))).text()).toBe(canonical);
  }
});

test("a site with no canonical URL yet publishes no AI catalog", async () => {
  for (const SITE_URL of [undefined, "not a url"]) {
    const response = await worker.fetch(aiCatalogRequest(), { ...testEnv, SITE_URL }, createExecutionContext());
    expect(response.status).toBe(404);
  }
});

test("the AI catalog and the API catalog list the same endpoints", async () => {
  for (const env of [testEnv, { ...testEnv, MICROPUB_DB: undefined, ACTOR: undefined } as unknown as WorkerEnv]) {
    const ai = (await (await worker.fetch(aiCatalogRequest(), env, createExecutionContext())).json()) as AICatalog;
    const api = (await (
      await worker.fetch(new Request(`${canonicalOrigin}/.well-known/api-catalog`), env, createExecutionContext())
    ).json()) as { linkset: { anchor: string }[] };
    expect(ai.entries.flatMap((entry) => entry.data.linkset)).toStrictEqual(api.linkset);
  }
});

test("routing: ai-catalog rejects undeclared methods and mirrors HEAD", async () => {
  const post = await fetchWorker(aiCatalogRequest("POST"));
  expect(post.status).toBe(405);
  expect(post.headers.get("allow")).toBe("GET, HEAD");
  const head = await fetchWorker(aiCatalogRequest("HEAD"));
  expect(head.status).toBe(200);
  expect(head.headers.get("content-type")).toBe("application/ai-catalog+json");
  expect(await head.text()).toBe("");
});

test("IndieAuth owner consent completes PKCE sign-in and issues a DPoP token", async () => {
  const verifier = "anglesite-indieauth-verifier-with-more-than-forty-three-characters";
  const challenge = await pkceChallenge(verifier);
  const authorize = new URL("https://owner.example/authorize");
  authorize.search = new URLSearchParams({
    client_id: "https://client.example/app",
    redirect_uri: "https://client.example/callback",
    response_type: "code",
    state: "state-355",
    code_challenge: challenge,
    code_challenge_method: "S256",
    scope: "create update",
  }).toString();

  const prompt = await fetchWorker(new Request(authorize));
  expect(prompt.status).toBe(200);
  expect(await prompt.text()).toContain("Approve sign-in");

  const consentForm = new URLSearchParams(authorize.search);
  consentForm.set("password", "correct horse battery staple");
  const consent = await fetchWorker(new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.35" },
    body: consentForm,
  }));
  expect(consent.status).toBe(303);
  const approvedURL = new URL(consent.headers.get("location")!);
  expect(approvedURL.pathname).toBe("/authorize");
  expect(approvedURL.searchParams.get("consent")).toBeTruthy();

  const approval = await fetchWorker(new Request(approvedURL));
  expect(approval.status).toBe(302);
  const clientCallback = new URL(approval.headers.get("location")!);
  expect(clientCallback.origin).toBe("https://client.example");
  expect(clientCallback.searchParams.get("state")).toBe("state-355");
  const code = clientCallback.searchParams.get("code");
  expect(code).toBeTruthy();

  const tokenURL = "https://owner.example/token";
  const token = await fetchWorker(new Request(tokenURL, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      DPoP: await dpopProof(tokenURL),
    },
    body: new URLSearchParams({
      grant_type: "authorization_code",
      code: code!,
      client_id: "https://client.example/app",
      redirect_uri: "https://client.example/callback",
      code_verifier: verifier,
    }),
  }));
  expect(token.status).toBe(200);
  await expect(token.json()).resolves.toMatchObject({
    token_type: "DPoP",
    scope: "create update",
    me: "https://owner.example/",
  });
});

test("IndieAuth app callback bridges the redirect into the Anglesite custom scheme", async () => {
  const response = await fetchWorker(new Request(
    "https://owner.example/indieauth/app-callback?code=abc%2F123&state=state-868&iss=https%3A%2F%2Fowner.example",
  ));
  expect(response.status).toBe(302);
  // The query string passes through byte-for-byte — the app re-validates state and redeems the
  // code itself; re-encoding here could corrupt a percent-encoded code.
  expect(response.headers.get("location")).toBe(
    "io.dwk.anglesite://indieauth-callback?code=abc%2F123&state=state-868&iss=https%3A%2F%2Fowner.example",
  );
  // The URL carries a one-time authorization code — nothing on this path may be cached.
  expect(response.headers.get("cache-control")).toBe("no-store");
});

test("IndieAuth app callback with no query still redirects into the app", async () => {
  const response = await fetchWorker(new Request("https://owner.example/indieauth/app-callback"));
  expect(response.status).toBe(302);
  expect(response.headers.get("location")).toBe("io.dwk.anglesite://indieauth-callback");
});

test("mintAccessToken: issues a token whose DPoP proof (same key pair) is accepted on a resource request", async () => {
  const { token, keyPair } = await mintAccessToken("create update media");
  expect(token.length).toBeGreaterThan(0);

  // Reuse the same key pair for a request to /token again (a cheap way to prove the key pair is
  // usable for more than the mint call itself, without depending on Task 9's /micropub route).
  const proof = await dpopProof("https://owner.example/micropub", "POST", keyPair);
  expect(proof.split(".")).toHaveLength(3);
});

test("IndieAuth consent rejects the wrong owner password", async () => {
  const body = new URLSearchParams({
    client_id: "https://client.example/app",
    redirect_uri: "https://client.example/callback",
    response_type: "code",
    state: "wrong-password",
    code_challenge: "challenge",
    code_challenge_method: "S256",
    scope: "create",
    password: "incorrect",
  });
  const response = await fetchWorker(new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.36" },
    body,
  }));
  expect(response.status).toBe(401);
});

function sampleAuthorizationRequest(overrides: Partial<AuthorizationRequest> = {}): AuthorizationRequest {
  return {
    clientId: "https://client.example/app",
    redirectUri: "https://client.example/callback",
    state: "state-355",
    codeChallenge: "challenge",
    codeChallengeMethod: "S256",
    scope: "create",
    scopes: ["create"],
    ...overrides,
  };
}

test("verifyConsentToken: accepts a token replayed against the exact request it was issued for", async () => {
  const request = sampleAuthorizationRequest();
  const token = await createConsentToken(request, "test-signing-key");
  expect(await verifyConsentToken(token, request, "test-signing-key")).toBe(true);
});

test("verifyConsentToken: rejects a token replayed against a different client_id", async () => {
  const granted = sampleAuthorizationRequest();
  const token = await createConsentToken(granted, "test-signing-key");
  const tampered = sampleAuthorizationRequest({ clientId: "https://attacker.example/app" });
  expect(await verifyConsentToken(token, tampered, "test-signing-key")).toBe(false);
});

test("verifyConsentToken: rejects a token replayed against a different redirect_uri", async () => {
  const granted = sampleAuthorizationRequest();
  const token = await createConsentToken(granted, "test-signing-key");
  const tampered = sampleAuthorizationRequest({ redirectUri: "https://attacker.example/callback" });
  expect(await verifyConsentToken(token, tampered, "test-signing-key")).toBe(false);
});

test("verifyConsentToken: rejects a token replayed with an escalated scope", async () => {
  const granted = sampleAuthorizationRequest();
  const token = await createConsentToken(granted, "test-signing-key");
  const tampered = sampleAuthorizationRequest({ scope: "create update delete", scopes: ["create", "update", "delete"] });
  expect(await verifyConsentToken(token, tampered, "test-signing-key")).toBe(false);
});

test("verifyConsentToken: rejects a token signed with a different key", async () => {
  const request = sampleAuthorizationRequest();
  const token = await createConsentToken(request, "test-signing-key");
  expect(await verifyConsentToken(token, request, "a-different-signing-key")).toBe(false);
});

test("verifyConsentToken: rejects an expired token", async () => {
  const request = sampleAuthorizationRequest();
  const issuedAt = 1_000;
  const token = await createConsentToken(request, "test-signing-key", issuedAt);
  expect(await verifyConsentToken(token, request, "test-signing-key", issuedAt + 301)).toBe(false);
});

test("handleIndieAuthConsent: 503s when a required secret isn't configured", async () => {
  const { TOKEN_SIGNING_KEY: _unusedSigningKey, ...envWithoutSigningKey } = testEnv;
  const request = new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.40" },
    body: new URLSearchParams({ password: "correct horse battery staple" }),
  });
  const response = await handleIndieAuthConsent(request, envWithoutSigningKey as unknown as WorkerEnv);
  expect(response.status).toBe(503);
});

test("handleIndieAuthConsent: 503s when the rate-limit KV isn't bound (fails closed, not open)", async () => {
  const { SOCIAL_KV: _unusedSocialKV, ...envWithoutKV } = testEnv;
  const request = new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.42" },
    body: new URLSearchParams({ password: "correct horse battery staple" }),
  });
  const response = await handleIndieAuthConsent(request, envWithoutKV as unknown as WorkerEnv);
  expect(response.status).toBe(503);
});

test("handleIndieAuthConsent: 400s on a malformed (oversized) form body", async () => {
  const request = new Request("https://owner.example/indieauth/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.41" },
    body: `password=${"x".repeat(20_000)}`,
  });
  const response = await handleIndieAuthConsent(request, testEnv);
  expect(response.status).toBe(400);
});

test("handleIndieAuthConsent: 429s once the per-IP login attempt limit is exceeded", async () => {
  const makeRequest = () =>
    new Request("https://owner.example/indieauth/consent", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.43" },
      body: new URLSearchParams({ password: "incorrect" }),
    });
  for (let i = 0; i < 5; i++) {
    const response = await handleIndieAuthConsent(makeRequest(), testEnv);
    expect(response.status).toBe(401);
  }
  const limited = await handleIndieAuthConsent(makeRequest(), testEnv);
  expect(limited.status).toBe(429);
});

// --- Solid-OIDC identity endpoint + consent bridge (#1071) ---------------------------------

function sampleSolidOidcAuthorizationRequest(
  overrides: Partial<SolidOidcAuthorizationRequest> = {},
): SolidOidcAuthorizationRequest {
  return {
    clientId: "https://client.example/app",
    redirectUri: "https://client.example/callback",
    scope: "webid",
    codeChallenge: "challenge",
    state: "state-355",
    nonce: "nonce-123",
    ...overrides,
  };
}

const OWNER_WEBID = "https://example.com/profile/card#me";

test("createSolidOidcConsentToken / verifySolidOidcConsentToken: round-trips a webid within the TTL", async () => {
  const request = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(request, OWNER_WEBID, "signing-key", 1000);
  const grant = await verifySolidOidcConsentToken(token, request, "signing-key", 1050);
  expect(grant?.webid).toBe(OWNER_WEBID);
});

test("verifySolidOidcConsentToken: rejects an expired token", async () => {
  const request = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(request, OWNER_WEBID, "signing-key", 1000);
  const grant = await verifySolidOidcConsentToken(token, request, "signing-key", 10_000);
  expect(grant).toBeNull();
});

test("verifySolidOidcConsentToken: rejects a token signed with a different key", async () => {
  const request = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(request, OWNER_WEBID, "signing-key", 1000);
  const grant = await verifySolidOidcConsentToken(token, request, "wrong-key", 1050);
  expect(grant).toBeNull();
});

test("verifySolidOidcConsentToken: accepts a token replayed against the exact request it was issued for", async () => {
  const request = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(request, OWNER_WEBID, "signing-key", 1000);
  const grant = await verifySolidOidcConsentToken(token, request, "signing-key", 1050);
  expect(grant).not.toBeNull();
  expect(grant?.clientId).toBe(request.clientId);
  expect(grant?.redirectUri).toBe(request.redirectUri);
  expect(grant?.webid).toBe(OWNER_WEBID);
});

test("verifySolidOidcConsentToken: rejects a token replayed against a different client_id", async () => {
  const granted = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(granted, OWNER_WEBID, "signing-key", 1000);
  const tampered = sampleSolidOidcAuthorizationRequest({ clientId: "https://attacker.example/app" });
  const grant = await verifySolidOidcConsentToken(token, tampered, "signing-key", 1050);
  expect(grant).toBeNull();
});

test("verifySolidOidcConsentToken: rejects a token replayed against a different redirect_uri", async () => {
  const granted = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(granted, OWNER_WEBID, "signing-key", 1000);
  const tampered = sampleSolidOidcAuthorizationRequest({ redirectUri: "https://attacker.example/callback" });
  const grant = await verifySolidOidcConsentToken(token, tampered, "signing-key", 1050);
  expect(grant).toBeNull();
});

test("verifySolidOidcConsentToken: rejects a token replayed with an escalated scope", async () => {
  const granted = sampleSolidOidcAuthorizationRequest();
  const token = await createSolidOidcConsentToken(granted, OWNER_WEBID, "signing-key", 1000);
  const tampered = sampleSolidOidcAuthorizationRequest({ scope: "webid offline_access" });
  const grant = await verifySolidOidcConsentToken(token, tampered, "signing-key", 1050);
  expect(grant).toBeNull();
});

test("handleSolidOidc: 503s when OIDC_SIGNING_KEY is unbound", async () => {
  const request = new Request("https://example.com/oidc/jwks");
  const response = await handleSolidOidc(request, { ...testEnv, OIDC_SIGNING_KEY: undefined }, createExecutionContext());
  expect(response.status).toBe(503);
});

test("handleSolidOidc: 503s when OIDC_SIGNING_KEY is a parseable-but-non-object JSON value", async () => {
  const request = new Request("https://example.com/oidc/jwks");
  const response = await handleSolidOidc(request, { ...testEnv, OIDC_SIGNING_KEY: "null" }, createExecutionContext());
  expect(response.status).toBe(503);
});

test("handleSolidOidcConsent: 503s when a required secret isn't configured", async () => {
  const { TOKEN_SIGNING_KEY: _unusedSigningKey, ...envWithoutSigningKey } = testEnv;
  const body = new URLSearchParams({ password: "correct horse battery staple", webid: OWNER_WEBID });
  const request = new Request("https://example.com/oidc/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.60" },
    body: body.toString(),
  });
  const response = await handleSolidOidcConsent(request, envWithoutSigningKey as unknown as WorkerEnv);
  expect(response.status).toBe(503);
});

test("handleSolidOidcConsent: 503s when the rate-limit KV isn't bound (fails closed, not open)", async () => {
  const { SOCIAL_KV: _unusedSocialKV, ...envWithoutKV } = testEnv;
  const body = new URLSearchParams({ password: "correct horse battery staple", webid: OWNER_WEBID });
  const request = new Request("https://example.com/oidc/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.61" },
    body: body.toString(),
  });
  const response = await handleSolidOidcConsent(request, envWithoutKV as unknown as WorkerEnv);
  expect(response.status).toBe(503);
});

test("handleSolidOidcConsent: rejects the wrong owner password", async () => {
  const body = new URLSearchParams({ password: "wrong", webid: OWNER_WEBID });
  const request = new Request("https://example.com/oidc/consent", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.62" },
    body: body.toString(),
  });
  const response = await handleSolidOidcConsent(request, testEnv);
  expect(response.status).toBe(401);
});

/**
 * Extracts every `<input type="hidden" name="..." value="...">` field from a rendered
 * consent page, unescaping the handful of entities `escapeHTML` (worker.ts) produces.
 */
function extractHiddenFields(html: string): Record<string, string> {
  const unescapeHTML = (value: string): string =>
    value
      .replace(/&quot;/g, "\"")
      .replace(/&#39;/g, "'")
      .replace(/&lt;/g, "<")
      .replace(/&gt;/g, ">")
      .replace(/&amp;/g, "&");
  const fields: Record<string, string> = {};
  const pattern = /<input type="hidden" name="([^"]*)" value="([^"]*)">/g;
  for (const match of html.matchAll(pattern)) {
    fields[unescapeHTML(match[1] ?? "")] = unescapeHTML(match[2] ?? "");
  }
  return fields;
}

test("Solid-OIDC consent round trip: normalizes redirect_uri and defaults scope so mint and verify agree (#1071 final review)", async () => {
  // Reproduces the exact failure mode the final review flagged: a bare-origin `redirect_uri`
  // (no trailing slash) and no `scope` at all in the authorization request — the shape
  // `@dwk/solid-oidc`'s own `handleAuthorize` normalizes (`new URL(...).toString()` adds a
  // trailing slash) and defaults (`?? "openid webid"`) before invoking the approval hook.
  // Before the fix, the consent page's hidden fields echoed the *raw* query string, so the
  // grant minted from the consent POST never matched what the live request's normalized/
  // defaulted `authorizationRequest` expected at verify time — bouncing the owner back to this
  // same consent page forever, even with the correct password.
  const jwk = await generateSigningJwk();
  const oidcEnv = { ...testEnv, OIDC_SIGNING_KEY: JSON.stringify(jwk) };
  const ctx = createExecutionContext();

  const verifier = "anglesite-oidc-round-trip-verifier-with-more-than-forty-three-characters";
  const challenge = await pkceChallenge(verifier);

  const authorizeUrl = new URL("https://owner.example/oidc/authorize");
  authorizeUrl.search = new URLSearchParams({
    client_id: "http://localhost:3000/app",
    redirect_uri: "http://localhost:3000",
    response_type: "code",
    state: "round-trip-state",
    code_challenge: challenge,
    code_challenge_method: "S256",
    // Deliberately no `scope` — exercises the library's default.
  }).toString();

  const consentPageResponse = await handleSolidOidc(new Request(authorizeUrl), oidcEnv, ctx);
  expect(consentPageResponse.status).toBe(200);
  const hidden = extractHiddenFields(await consentPageResponse.text());

  // The fix: hidden fields carry the library's normalized/defaulted values, not a raw echo.
  expect(hidden.redirect_uri).toBe("http://localhost:3000/");
  expect(hidden.scope).toBe("openid webid");

  const consentBody = new URLSearchParams(hidden);
  consentBody.set("password", "correct horse battery staple");
  const consentResponse = await handleSolidOidcConsent(
    new Request("https://owner.example/oidc/consent", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded", "CF-Connecting-IP": "192.0.2.71" },
      body: consentBody.toString(),
    }),
    oidcEnv,
  );
  expect(consentResponse.status).toBe(303);
  const location = consentResponse.headers.get("location");
  expect(location).not.toBeNull();

  // Replay the same bare-origin/omitted-scope request against the live authorize endpoint. A
  // 302 with a `code` proves verification succeeded; the pre-fix behavior was a 200 back to the
  // consent page (an infinite loop for this client shape), never a successful redirect.
  const finalResponse = await handleSolidOidc(new Request(location as string), oidcEnv, ctx);
  expect(finalResponse.status).toBe(302);
  const finalLocation = new URL(finalResponse.headers.get("location") ?? "");
  expect(finalLocation.origin + finalLocation.pathname).toBe("http://localhost:3000/");
  expect(finalLocation.searchParams.get("code")).toBeTruthy();
  expect(finalLocation.searchParams.get("state")).toBe("round-trip-state");
});

test("handleSolidOidc: an app can't send the owner to an address that isn't its own", async () => {
  const authorizeUrl = new URL("https://owner.example/oidc/authorize");
  authorizeUrl.search = new URLSearchParams({
    client_id: "http://localhost:3000/app",
    redirect_uri: "https://elsewhere.example/callback",
    response_type: "code",
    code_challenge: await pkceChallenge("anglesite-oidc-redirect-verifier-with-more-than-forty-three-characters"),
    code_challenge_method: "S256",
  }).toString();
  const response = await handleSolidOidc(
    new Request(authorizeUrl),
    { ...testEnv, OIDC_SIGNING_KEY: JSON.stringify(await generateSigningJwk()) },
    createExecutionContext(),
  );
  expect(response.status).toBe(400);
  await expect(response.json()).resolves.toMatchObject({ error: "invalid_request" });
});

test("handleSolidOidc: 503s when OIDC_SIGNING_KEY is a parseable object missing required JWK members", async () => {
  const request = new Request("https://example.com/oidc/jwks");
  const response = await handleSolidOidc(
    request,
    { ...testEnv, OIDC_SIGNING_KEY: JSON.stringify({ kty: "nonsense" }) },
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

// --- Inbound Webmention receive (V-3.1, #359) ----------------------------------------------
// Composition of @dwk/webmention's receiver. These run through worker.fetch in the workerd pool
// with WEBMENTION_QUEUE/WEBMENTION_INBOX/SITE_URL bound (see vitest.config.ts), so they exercise
// the same synchronous validate-then-enqueue path production serves. Async link-verification is
// the library's own concern (covered by its suite + webmention.rocks), not re-tested here.

function webmentionForm(fields: Record<string, string>): Request {
  return new Request("https://owner.example/webmention", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(fields).toString(),
  });
}

test("webmention receive: a valid source/target under this origin is accepted (202)", async () => {
  const response = await fetchWorker(
    webmentionForm({ source: "https://commenter.example/reply", target: "https://owner.example/blog/hello/" }),
  );
  expect(response.status).toBe(202);
});

test("webmention receive: a missing field is rejected (400)", async () => {
  const noTarget = await fetchWorker(webmentionForm({ source: "https://commenter.example/reply" }));
  expect(noTarget.status).toBe(400);
  const noSource = await fetchWorker(webmentionForm({ target: "https://owner.example/blog/hello/" }));
  expect(noSource.status).toBe(400);
});

test("webmention receive: source equal to target is rejected (400)", async () => {
  const response = await fetchWorker(
    webmentionForm({ source: "https://owner.example/x/", target: "https://owner.example/x/" }),
  );
  expect(response.status).toBe(400);
});

test("webmention receive: a target on a foreign host is rejected (400)", async () => {
  const response = await fetchWorker(
    webmentionForm({ source: "https://commenter.example/reply", target: "https://elsewhere.example/post/" }),
  );
  expect(response.status).toBe(400);
});

test("webmention receive: a non-POST method gets 405 with Allow: POST", async () => {
  const response = await fetchWorker(new Request("https://owner.example/webmention", { method: "GET" }));
  expect(response.status).toBe(405);
  expect(response.headers.get("allow")).toBe("POST");
});

test("webmention receive: 503 when inbound Webmention isn't provisioned (no queue binding)", async () => {
  const { WEBMENTION_QUEUE: _unusedQueue, ...envWithoutQueue } = testEnv;
  const response = await worker.fetch(
    webmentionForm({ source: "https://commenter.example/reply", target: "https://owner.example/blog/hello/" }),
    envWithoutQueue as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("webmention queue consumer: no-ops (does not throw) when the inbox/site origin is unprovisioned", async () => {
  const { WEBMENTION_INBOX: _unusedInbox, SITE_URL: _unusedSiteURL, ...envWithoutInbox } = testEnv;
  const emptyBatch = { queue: "site-webmention", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, envWithoutInbox as WorkerEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

// --- Micropub server (V-3.2, #360) ---------------------------------------------------------
// Composition of @dwk/micropub's create/update/delete endpoint + media endpoint. These run
// through worker.fetch in the workerd pool with MICROPUB_DB/MEDIA/AUTH_DB/TOKEN_SIGNING_KEY
// bound (see vitest.config.ts), exercising the same dispatch path production serves. The
// library's own mf2/auth/media internals are its own concern (covered by its suite +
// micropub.rocks), not re-tested here.

test("micropub: an unauthorized request (no Authorization header) is rejected", async () => {
  const response = await fetchWorker(new Request("https://owner.example/micropub?q=config"));
  expect(response.status).toBe(401);
  // RFC 9728 §5.1 discovery signal (#1665): points an agent at the protected-resource metadata
  // document straight from the failed request.
  // `@dwk/micropub` sets its own `DPoP algs="…"` challenge; the worker adds the parameter to it.
  const challenge = response.headers.get("www-authenticate") ?? "";
  expect(challenge.startsWith("DPoP ")).toBe(true);
  expect(challenge).toContain(
    'resource_metadata="https://owner.example/.well-known/oauth-protected-resource"',
  );
});

test("micropub: a valid token creates a post (201 + Location)", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["Hello from a Micropub client"] },
    }),
  }));
  expect(response.status).toBe(201);
  expect(response.headers.get("location")).toBeTruthy();
});

test("micropub: q=config is served to an authorized request", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub?q=config";
  const response = await fetchWorker(new Request(url, {
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "GET", keyPair, token),
    },
  }));
  expect(response.status).toBe(200);
});

test("micropub: 503 when MICROPUB_DB isn't bound", async () => {
  const { MICROPUB_DB: _unusedDB, ...envWithoutDB } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/micropub?q=config"),
    envWithoutDB as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("micropub: a note (plain content, no name) is created under /notes/", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["Just a quick note"] },
    }),
  }));
  expect(response.status).toBe(201);
  const location = response.headers.get("location");
  expect(location).toMatch(/^https:\/\/owner\.example\/notes\/[0-9a-z-]+\/$/);
});

test("micropub: an article (name distinct from content) is created under /articles/", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: {
        name: ["My Big Announcement"],
        content: ["Today I'm launching something new..."],
      },
    }),
  }));
  expect(response.status).toBe(201);
  expect(response.headers.get("location")).toMatch(/^https:\/\/owner\.example\/articles\/my-big-announcement/);
});

test("micropub: a bookmark (bookmark-of) is created under /bookmarks/", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { "bookmark-of": ["https://example.com/article"] },
    }),
  }));
  expect(response.status).toBe(201);
  expect(response.headers.get("location")).toMatch(/^https:\/\/owner\.example\/bookmarks\//);
});

test("micropub: an h-event post is created under /events/", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-event"],
      properties: { name: ["Meetup"], start: ["2026-08-01T18:00:00Z"] },
    }),
  }));
  expect(response.status).toBe(201);
  expect(response.headers.get("location")).toMatch(/^https:\/\/owner\.example\/events\//);
});

test("micropub: an unrecognized type (h-card) falls back to the flat URL scheme", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-card"],
      properties: { name: ["Jane Doe"] },
    }),
  }));
  expect(response.status).toBe(201);
  const location = response.headers.get("location") ?? "";
  // Flat scheme: exactly one path segment, no collection prefix.
  expect(new URL(location).pathname.split("/").filter(Boolean).length).toBe(1);
});

// --- WebSub hub (V-3.3, #361) ---------------------------------------------------------------
// Composition of @dwk/websub's hub. These run through worker.fetch in the workerd pool with
// WEBSUB_DB/WEBSUB_QUEUE/SITE_URL bound (see vitest.config.ts), so they exercise the same
// synchronous validate-then-enqueue path production serves. Intent verification, fan-out, and
// HMAC delivery signing are the library's own concern (covered by its suite + websub.rocks),
// not re-tested here. SITE_URL (https://owner.example) is the canonical topic origin, not whatever
// host the request happened to hit.

function websubForm(fields: Record<string, string>, origin = "https://owner.example"): Request {
  return new Request(`${origin}/websub`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(fields).toString(),
  });
}

test("websub hub: a subscribe for a canonical feed topic is accepted (202)", async () => {
  const response = await fetchWorker(
    websubForm({
      "hub.mode": "subscribe",
      "hub.callback": "https://subscriber.example/callback",
      "hub.topic": "https://owner.example/rss.xml",
    }),
  );
  expect(response.status).toBe(202);
});

test("websub hub: every root feed is a subscribable topic", async () => {
  for (const path of ["/rss.xml", "/atom.xml", "/feed.json"]) {
    const response = await fetchWorker(
      websubForm({
        "hub.mode": "subscribe",
        "hub.callback": "https://subscriber.example/callback",
        "hub.topic": `https://owner.example${path}`,
      }),
    );
    expect(response.status).toBe(202);
  }
});

test("websub hub: a subscribe for a non-feed topic is rejected (400)", async () => {
  const response = await fetchWorker(
    websubForm({
      "hub.mode": "subscribe",
      "hub.callback": "https://subscriber.example/callback",
      "hub.topic": "https://owner.example/blog/hello/",
    }),
  );
  expect(response.status).toBe(400);
});

test("websub hub: topics are keyed on SITE_URL, not the request origin", async () => {
  // The request arrives on www.owner.example, but the canonical origin is SITE_URL
  // (owner.example) — a feed path on the request origin is not a topic this hub serves.
  const subscribe = (topic: string) => fetchWorker(
    websubForm(
      { "hub.mode": "subscribe", "hub.callback": "https://subscriber.example/callback", "hub.topic": topic },
      "https://www.owner.example",
    ),
  );
  expect((await subscribe("https://www.owner.example/rss.xml")).status).toBe(400);
  expect((await subscribe("https://owner.example/rss.xml")).status).toBe(202);
});

test("websub hub: a publish ping for a canonical feed topic is accepted (202)", async () => {
  const response = await fetchWorker(
    websubForm({ "hub.mode": "publish", "hub.url": "https://owner.example/atom.xml" }),
  );
  expect(response.status).toBe(202);
});

test("websub hub: a publish ping for a foreign topic is rejected (400)", async () => {
  const response = await fetchWorker(
    websubForm({ "hub.mode": "publish", "hub.url": "https://elsewhere.example/rss.xml" }),
  );
  expect(response.status).toBe(400);
});

test("websub hub: a feed that the home page links to is a topic, at any path (#2774)", async () => {
  const home = `<!doctype html><html><head>
    <link rel="alternate" type="application/rss+xml" href="/feed.xml">
    <link rel="Alternate home" type="Application/Atom+XML" href="https://owner.example/blog/index.xml#top">
    <link rel="alternate" type="application/feed+json" href="https://elsewhere.example/feed.json">
    <link rel="alternate" type="application/rss+xml" href="/?feed=rss2&amp;lang=en">
    <!-- <link rel="alternate" type="application/rss+xml" href="/old.xml"> -->
    <link rel="alternate" hreflang="de" href="/de/">
    <link rel="stylesheet" type="application/rss+xml" href="/not-a-feed.xml">
  </head><body></body></html>`;
  const env = { ...testEnv, ASSETS: makeFakeAssets({ "/": { status: 200, body: home } }) };
  const status = async (fields: Record<string, string>, workerEnv: WorkerEnv = env) =>
    (await worker.fetch(websubForm(fields), workerEnv, createExecutionContext())).status;
  const publish = (topic: string, workerEnv?: WorkerEnv) =>
    status({ "hub.mode": "publish", "hub.url": topic }, workerEnv);

  expect(await publish("https://owner.example/feed.xml")).toBe(202);
  expect(await publish("https://owner.example/blog/index.xml")).toBe(202);
  expect(await publish("https://owner.example/?feed=rss2&lang=en")).toBe(202);
  expect(
    await status({
      "hub.mode": "subscribe",
      "hub.callback": "https://subscriber.example/callback",
      "hub.topic": "https://owner.example/feed.xml",
    }),
  ).toBe(202);
  // The template's own feeds stay topics.
  expect(await publish("https://owner.example/rss.xml")).toBe(202);

  expect(await publish("https://elsewhere.example/feed.json")).toBe(400);
  expect(await publish("https://owner.example/de/")).toBe(400);
  expect(await publish("https://owner.example/old.xml")).toBe(400);
  expect(await publish("https://owner.example/not-a-feed.xml")).toBe(400);
  // A home page that can't be read adds no topic.
  const noHome = { ...testEnv, ASSETS: makeFakeAssets({}) };
  expect(await publish("https://owner.example/feed.xml", noHome)).toBe(400);
  expect(await publish("https://owner.example/rss.xml", noHome)).toBe(202);
});

test("websub hub: a non-POST method gets 405 with Allow: POST", async () => {
  const response = await fetchWorker(new Request("https://owner.example/websub", { method: "GET" }));
  expect(response.status).toBe(405);
  expect(response.headers.get("allow")).toBe("POST");
});

test("websub hub: 503 when the hub isn't provisioned (no queue/store binding)", async () => {
  const { WEBSUB_QUEUE: _unusedQueue, WEBSUB_DB: _unusedDB, ...envWithoutHub } = testEnv;
  const response = await worker.fetch(
    websubForm({
      "hub.mode": "subscribe",
      "hub.callback": "https://subscriber.example/callback",
      "hub.topic": "https://owner.example/rss.xml",
    }),
    envWithoutHub as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("micropub: 503 when MEDIA isn't bound", async () => {
  const { MEDIA: _unusedMedia, ...envWithoutMedia } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/micropub?q=config"),
    envWithoutMedia as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("micropub: 503 when AUTH_DB isn't bound (IndieAuth not provisioned)", async () => {
  const { AUTH_DB: _unusedAuthDB, ...envWithoutAuthDB } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/micropub?q=config"),
    envWithoutAuthDB as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("micropub: 503 when TOKEN_SIGNING_KEY isn't bound", async () => {
  const { TOKEN_SIGNING_KEY: _unusedSigningKey, ...envWithoutSigningKey } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/micropub?q=config"),
    envWithoutSigningKey as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("micropub media: uploading a file with the media scope returns 201 + Location", async () => {
  const { token, keyPair } = await mintAccessToken("media");
  const url = "https://owner.example/media";
  const form = new FormData();
  form.set("file", new File(["hello world"], "hello.txt", { type: "text/plain" }));
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: form,
  }));
  expect(response.status).toBe(201);
  const location = response.headers.get("location");
  expect(location).toBeTruthy();
  return location;
});

test("micropub media: uploading without the media scope is rejected", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/media";
  const form = new FormData();
  form.set("file", new File(["hello world"], "hello.txt", { type: "text/plain" }));
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: form,
  }));
  // Micropub answers insufficient_scope with 401, not RFC 6750's 403 (@dwk/micropub 1.0.0-beta.9).
  expect(response.status).toBe(401);
  expect(response.headers.get("www-authenticate")).toContain('error="insufficient_scope"');
});

test("micropub media: 503 when MEDIA isn't bound", async () => {
  const { MEDIA: _unusedMedia, ...envWithoutMedia } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/media", { method: "POST" }),
    envWithoutMedia as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("routing: /media/ prefix dispatches to the Micropub handler directly (not yet reachable via run_worker_first in production, see worker.ts's ROUTES comment)", async () => {
  // A GET against a *never-uploaded* key isn't distinguishing evidence here: @dwk/micropub's own
  // handleMediaGet ("Serve a previously uploaded media blob from R2 (public, unauthenticated)")
  // also 404s a missing key — same status as the router's own unclaimed-route 404, so `not.toBe
  // (404)` can't tell "the router never dispatched" apart from "it dispatched and the library
  // legitimately reported the key missing". Upload a real object first and retrieve it by its
  // actual key instead: only a genuine dispatch into the Micropub media handler can answer with
  // the uploaded bytes, so a 200 + matching body is unambiguous proof the /media/<key> prefix
  // route reaches handleMicropub.
  const { token, keyPair } = await mintAccessToken("media");
  const uploadUrl = "https://owner.example/media";
  const form = new FormData();
  form.set("file", new File(["dispatch probe"], "probe.txt", { type: "text/plain" }));
  const upload = await fetchWorker(new Request(uploadUrl, {
    method: "POST",
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(uploadUrl, "POST", keyPair, token),
    },
    body: form,
  }));
  expect(upload.status).toBe(201);
  const location = upload.headers.get("location");
  expect(location).toBeTruthy();

  const response = await worker.fetch(
    new Request(location!, { method: "GET" }),
    testEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  // Not `text/plain` in the served response — handleMediaGet forces `application/octet-stream`
  // for any type outside its image/video/audio inline allowlist, so read the bytes directly
  // rather than `.text()` (which would warn about a non-text content-type on a body that, in
  // fact, is text).
  expect(new TextDecoder().decode(await response.arrayBuffer())).toBe("dispatch probe");
});

// --- ActivityPub actor (V-4.1, #363) --------------------------------------------------------
// Composition of @dwk/activitypub's actor document, collections, and signed inbox. These run
// through worker.fetch in the workerd pool with ACTOR/AP_PRIVATE_KEY/AP_PUBLIC_KEY/
// AP_PUBLISH_TOKEN bound (see vitest.config.ts). The library's own signature/delivery internals
// are its own concern, not re-tested here.

test("activitypub: actor document is served as activity+json", async () => {
  const response = await fetchWorker(new Request("https://owner.example/users/site"));
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toContain("application/activity+json");
  const body = await response.json() as { id: string; type: string; preferredUsername: string };
  expect(body.type).toBe("Person");
  // The actor IRI stays the fixed `/users/site` regardless of the handle (#1239).
  expect(body.id).toBe("https://owner.example/users/site");
  // preferredUsername defaults to the hostname (no AP_USERNAME set in testEnv) — see the
  // "handle" block below for the override/invalid/default coverage.
  expect(body.preferredUsername).toBe("owner.example");
});

test("activitypub: actor document links the site home page as url, not the AS2 document (#1771)", async () => {
  const response = await fetchWorker(new Request("https://owner.example/users/site"));
  const body = await response.json() as { id: string; url?: string };
  // @dwk/activitypub ≥ 1.0.0-beta.5 defaults `url` to the baseUrl root — the page a peer's
  // "open original profile" action lands on. It must not be the actor `id` (the JSON itself).
  expect(body.url).toBe("https://owner.example/");
  expect(body.url).not.toBe(body.id);
});

test("activitypub: actor document carries AP_ICON as an Image resolved against the origin (#1771)", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_ICON: "/apple-touch-icon.png" } as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  const body = await response.json() as { icon?: { type: string; url: string } };
  expect(body.icon).toEqual({ type: "Image", url: "https://owner.example/apple-touch-icon.png" });
});

test("activitypub: actor document omits icon when AP_ICON is unset (#1771)", async () => {
  const response = await fetchWorker(new Request("https://owner.example/users/site"));
  const body = await response.json() as { icon?: unknown };
  expect(body.icon).toBeUndefined();
});

test("activitypub: actor document lists AP_ALSO_KNOWN_AS accounts, and omits the field when unset (#2568)", async () => {
  const moved = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_ALSO_KNOWN_AS: "https://mastodon.social/users/alice,not-a-url" } as WorkerEnv,
    createExecutionContext(),
  );
  expect(moved.status).toBe(200);
  const body = await moved.json() as { alsoKnownAs?: string[] };
  expect(body.alsoKnownAs).toEqual(["https://mastodon.social/users/alice"]);

  const plain = await fetchWorker(new Request("https://owner.example/users/site"));
  expect(await plain.json()).not.toHaveProperty("alsoKnownAs");
});

test("activitypub: actor document serves the AP_PROFILE bio, banner and links (#2671)", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    {
      ...testEnv,
      AP_PROFILE: JSON.stringify({
        summary: "Hello",
        image: "/fediverse-banner.png",
        fields: [{ name: "Website", value: "https://owner.example" }],
      }),
    } as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  const body = await response.json() as {
    summary?: string;
    image?: { type: string; url: string };
    attachment?: Array<{ type: string; name: string; value: string }>;
  };
  expect(body.summary).toBe("<p>Hello</p>");
  expect(body.image).toEqual({ type: "Image", url: "https://owner.example/fediverse-banner.png" });
  expect(body.attachment).toHaveLength(1);
  expect(body.attachment?.[0]).toMatchObject({ type: "PropertyValue", name: "Website" });
  expect(body.attachment?.[0]?.value).toContain("https://owner.example");
});

// --- Fediverse handle: AP_USERNAME default/override/validation (#1239) ---------------------
// `preferredUsername` and the WebFinger map both derive from `resolvePreferredUsername`; the
// actor IRI (`/users/site`) never changes regardless of the resolved handle.

test("handle: preferredUsername defaults to the hostname with a leading www. stripped", async () => {
  const response = await worker.fetch(
    new Request("https://www.owner.example/users/site"),
    { ...testEnv, SITE_URL: "https://www.owner.example" },
    createExecutionContext(),
  );
  const body = await response.json() as { preferredUsername: string };
  expect(body.preferredUsername).toBe("owner.example");
});

test("handle: AP_USERNAME overrides the default preferredUsername", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_USERNAME: "alice" } as WorkerEnv,
    createExecutionContext(),
  );
  const body = await response.json() as { id: string; preferredUsername: string };
  expect(body.preferredUsername).toBe("alice");
  // Overriding the handle never moves the actor IRI.
  expect(body.id).toBe("https://owner.example/users/site");
});

test("handle: a mixed-case AP_USERNAME override is lowercased, matching the case-insensitive grammar", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_USERNAME: "Alice" } as WorkerEnv,
    createExecutionContext(),
  );
  const body = await response.json() as { preferredUsername: string };
  expect(body.preferredUsername).toBe("alice");
});

test("handle: an invalid AP_USERNAME falls back to the hostname default, not a malformed document", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_USERNAME: "not valid!" } as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  const body = await response.json() as { preferredUsername: string };
  expect(body.preferredUsername).toBe("owner.example");
});

test("handle: the FEP-2c59 webfinger back-link on the actor document matches the resolved handle", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_USERNAME: "alice" } as WorkerEnv,
    createExecutionContext(),
  );
  const body = await response.json() as { webfinger?: string };
  expect(body.webfinger).toBe("acct:alice@owner.example");
});

test("handle: HEAD /users/site still succeeds with no body to patch", async () => {
  const response = await worker.fetch(
    new Request("https://owner.example/users/site", { method: "HEAD" }),
    testEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
});

test("activitypub: outbox collection is served", async () => {
  const response = await fetchWorker(new Request("https://owner.example/users/site/outbox"));
  expect(response.status).toBe(200);
});

test("activitypub: nodeinfo discovery document is served", async () => {
  const response = await fetchWorker(new Request("https://owner.example/.well-known/nodeinfo"));
  expect(response.status).toBe(200);
});

test("handle: the profile that followers are sent has it too, and not the actor's address (#2687)", async () => {
  const requests: Request[] = [];
  const actor = {
    idFromName: (name: string) => name,
    get: () => ({
      async fetch(request: Request) {
        requests.push(request);
        return new Response(null, { status: 204 });
      },
    }),
  } as unknown as NonNullable<WorkerEnv["ACTOR"]>;
  const ctx = createExecutionContext();
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"), { ...testEnv, ACTOR: actor, AP_USERNAME: "alice" } as WorkerEnv, ctx);
  await waitOnExecutionContext(ctx);
  const served = await response.json() as Record<string, unknown>;

  const report = requests.find((request) => new URL(request.url).pathname === "/users/site/__profile");
  const { document } = await report!.json() as { document: Record<string, unknown> };
  expect(document).toMatchObject({ preferredUsername: "alice", webfinger: "acct:alice@owner.example" });
  expect(document).toEqual(served);
  expect(withHandleInProfileReports(actor, "alice", "owner.example"))
    .toBe(withHandleInProfileReports(actor, "alice", "owner.example"));
});

test("activitypub: 503 when ACTOR isn't bound", async () => {
  const { ACTOR: _unusedActor, ...envWithoutActor } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/users/site"),
    envWithoutActor as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("activitypub: /inbox still serves inbox-capture, not the ActivityPub shared inbox", async () => {
  // Regression guard for the route collision documented in worker.ts's activityPubConfig
  // (sharedInbox: false) — POST /inbox must keep going to the bespoke inbox-capture handler.
  const response = await fetchWorker(new Request("https://owner.example/inbox", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: "subject=Hi&from=a%40example.com&message=hello",
  }));
  expect(response.status).toBe(202);
});

// --- An actor that is older than the site's Anglesite Worker (#2684) ------------------------
// Other servers save the actor's address, and the followers are stored in a Durable Object named
// after it. So a site that comes with one keeps it, with the shared inbox that its peers know.

const keptActorEnv = {
  ...testEnv,
  AP_ACTOR_SLUG: "Alice.B",
  AP_USERNAME: "alice",
  AP_SHARED_INBOX: "true",
} as WorkerEnv;
const keptActor = "https://owner.example/users/Alice.B";

function fetchKept(path: string, init?: RequestInit): Promise<Response> {
  return worker.fetch(new Request(`https://owner.example${path}`, init), keptActorEnv, createExecutionContext());
}

test("kept actor: AP_ACTOR_SLUG is the actor's address, as written, and nothing answers at the default one (#2684)", async () => {
  const response = await fetchKept("/users/Alice.B");
  expect(response.status).toBe(200);
  expect(await response.json()).toMatchObject({
    id: keptActor,
    inbox: `${keptActor}/inbox`,
    followers: `${keptActor}/followers`,
    preferredUsername: "alice",
    publicKey: { id: `${keptActor}#main-key`, owner: keptActor },
    endpoints: { sharedInbox: "https://owner.example/inbox" },
  });
  expect((await fetchKept("/users/site")).status).toBe(404);

  const jrd = await (await fetchKept("/.well-known/webfinger?resource=acct:alice@owner.example")).json() as {
    links: Array<{ rel: string; href?: string }>;
  };
  expect(jrd.links.find((link) => link.rel === "self")?.href).toBe(keptActor);

  const catalog = await (await fetchKept("/.well-known/api-catalog")).json() as { linkset: { anchor: string }[] };
  expect(catalog.linkset.map((entry) => entry.anchor)).toContain(keptActor);
});

test("kept actor: posts go out from its address (#2684)", async () => {
  const objectId = newPostObjectIri("https://owner.example", keptActorEnv);
  expect(objectId.startsWith(`${keptActor}/outbox/`)).toBe(true);
  const ctx = createExecutionContext();
  const outcome = await syndicatePublishedPost(
    { ...emdashArticle, name: "From the kept actor" }, keptActorEnv, ctx,
    { origin: "https://owner.example", federation: { kind: "create", objectId } },
  );
  await waitOnExecutionContext(ctx);
  expect(outcome.activityPub).toBe("published");
  const page = await (await fetchKept("/users/Alice.B/outbox?page=1")).json() as {
    orderedItems?: Array<{ actor?: string; object?: { id?: string; attributedTo?: string } }>;
  };
  expect(page.orderedItems?.find((item) => item.object?.id === objectId)).toMatchObject({
    actor: keptActor,
    object: { attributedTo: keptActor },
  });
});

test("kept actor: /inbox takes both deliveries and visitors' messages (#2684)", async () => {
  // Unsigned, so the actor refuses it. A visitor's message never needs a signature.
  for (const type of ["application/activity+json", 'application/ld+json; profile="https://www.w3.org/ns/activitystreams"']) {
    const delivery = await fetchKept("/inbox", {
      method: "POST",
      headers: { "content-type": type },
      body: JSON.stringify({ type: "Like", actor: "https://peer.example/users/bo", object: keptActor }),
    });
    expect(delivery.status).toBe(401);
  }
  const message = await fetchKept("/inbox", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ subject: "Hi", from: "a@example.com", message: "hello" }),
  });
  expect(message.status).toBe(202);
});

test("kept actor: a site without AP_SHARED_INBOX names no shared inbox and serves none (#2684)", async () => {
  const document = await (await fetchWorker(new Request("https://owner.example/users/site"))).json();
  expect(document).not.toHaveProperty("endpoints");
  const delivery = await fetchWorker(new Request("https://owner.example/inbox", {
    method: "POST",
    headers: { "content-type": "application/activity+json" },
    body: "{}",
  }));
  expect(delivery.status).toBe(400);
});

test("kept actor: an unusable AP_ACTOR_SLUG serves no actor, never the default one (#2684)", async () => {
  const badEnv = { ...testEnv, AP_ACTOR_SLUG: "alice/../site" } as WorkerEnv;
  for (const path of ["/users/site", "/.well-known/webfinger?resource=acct:site@owner.example"]) {
    const response = await worker.fetch(new Request(`https://owner.example${path}`), badEnv, createExecutionContext());
    expect(response.status).toBe(503);
  }
});

test("kept actor: AP_INTEGRITY_KEY is published on the actor, and a bad one is left out (#2684)", async () => {
  // The Ed25519 test key of RFC 8037, appendix A.
  const key = {
    kty: "OKP", crv: "Ed25519",
    d: "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A",
    x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo",
  };
  const fetchWithKey = (value: string) => worker.fetch(
    new Request("https://owner.example/users/site"),
    { ...testEnv, AP_INTEGRITY_KEY: value } as WorkerEnv,
    createExecutionContext(),
  );
  const withKey = await fetchWithKey(JSON.stringify(key));
  expect(withKey.status).toBe(200);
  const body = await withKey.text();
  expect(body).toContain("https://owner.example/users/site#ed25519-key");
  expect(body).not.toContain(key.d);

  const { d: _private, ...publicHalf } = key;
  for (const bad of ["not json", "null", JSON.stringify(publicHalf), JSON.stringify({ ...key, crv: "X25519" })]) {
    expect(resolveIntegrityKey({ AP_INTEGRITY_KEY: bad })).toBeUndefined();
    const response = await fetchWithKey(bad);
    expect(response.status).toBe(200);
    expect(await response.text()).not.toContain("#ed25519-key");
  }
});

// --- One identity on every address (#2688) ---------------------------------------------------
// The same Worker also answers on `www.` and on its workers.dev address. Whichever one a request
// uses, the site has one actor and one sign-in server: the ones at SITE_URL.

const otherOrigins = ["https://www.owner.example", "https://my-site.me.workers.dev", "http://owner.example"];

test("one identity: every address serves the main address's actor, WebFinger and sign-in server (#2688)", async () => {
  for (const origin of otherOrigins) {
    const actor = await (await fetchWorker(new Request(`${origin}/users/site`, {
      headers: { accept: 'application/activity+json, application/ld+json; profile="https://www.w3.org/ns/activitystreams", text/html;q=0.1' },
    }))).json();
    expect(actor, origin).toMatchObject({
      id: "https://owner.example/users/site",
      inbox: "https://owner.example/users/site/inbox",
      preferredUsername: "owner.example",
    });

    const host = new URL(origin).host;
    const jrd = await (await fetchWorker(
      new Request(`${origin}/.well-known/webfinger?resource=${encodeURIComponent(`acct:site@${host}`)}`),
    )).json() as { subject: string; links: Array<{ rel: string; href?: string }> };
    expect(jrd.subject, origin).toBe("acct:owner.example@owner.example");
    expect(jrd.links.find((link) => link.rel === "self")?.href).toBe("https://owner.example/users/site");

    const metadata = await (await fetchWorker(new Request(`${origin}/.well-known/oauth-authorization-server`))).json();
    expect(metadata, origin).toMatchObject({
      issuer: "https://owner.example",
      token_endpoint: "https://owner.example/token",
    });
  }
});

test("one identity: a post sent to another address lands in the one outbox (#2688)", async () => {
  const content = `Posted at workers.dev ${crypto.randomUUID()}`;
  const response = await fetchWorker(new Request("https://my-site.me.workers.dev/users/site/outbox?skipDelivery=1", {
    method: "POST",
    headers: { "content-type": "application/activity+json", authorization: `Bearer ${testEnv.AP_PUBLISH_TOKEN}` },
    body: JSON.stringify({
      "@context": "https://www.w3.org/ns/activitystreams",
      type: "Note",
      content,
      to: ["https://www.w3.org/ns/activitystreams#Public"],
    }),
  }));
  expect(response.ok).toBe(true);
  const page = await (await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"))).json() as {
    orderedItems?: Array<{ actor?: string; object?: { content?: string } }>;
  };
  expect(page.orderedItems?.find((item) => item.object?.content === content)?.actor)
    .toBe("https://owner.example/users/site");
});

test("one identity: a signed delivery to another address is accepted, in both signature formats (#2688)", async () => {
  const peer = "https://peer.example/users/bo";
  const originalFetch = globalThis.fetch;
  globalThis.fetch = (async () => Response.json({
    id: peer,
    type: "Person",
    inbox: `${peer}/inbox`,
    publicKey: { id: `${peer}#main-key`, owner: peer, publicKeyPem: testEnv.AP_PUBLIC_KEY },
  }, { headers: { "content-type": "application/activity+json" } })) as typeof fetch;
  try {
    const sharedInboxEnv = { ...testEnv, AP_SHARED_INBOX: "true" } as WorkerEnv;
    for (const origin of ["https://owner.example", ...otherOrigins]) {
      for (const sign of [signRequest, signRequestRfc9421]) {
        for (const path of ["/users/site/inbox", "/inbox"]) {
          const body = new TextEncoder().encode(JSON.stringify({
            "@context": "https://www.w3.org/ns/activitystreams",
            id: `https://peer.example/likes/${crypto.randomUUID()}`,
            type: "Like",
            actor: peer,
            object: "https://owner.example/users/site",
          }));
          const signed = await sign(`${origin}${path}`, body, {
            keyId: `${peer}#main-key`,
            privateKeyPem: testEnv.AP_PRIVATE_KEY!,
          });
          const deliver = (sent: Uint8Array) => worker.fetch(
            new Request(`${origin}${path}`, { method: "POST", headers: signed.headers, body: sent }),
            sharedInboxEnv,
            createExecutionContext(),
          );
          expect((await deliver(body)).status, `${sign.name} ${origin}${path}`).toBe(202);
          const changed = new TextEncoder().encode(new TextDecoder().decode(body).replace("Like", "Follow"));
          expect((await deliver(changed)).status, `changed: ${sign.name} ${origin}${path}`).toBe(401);
        }
      }
    }
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("one identity: a page goes to the main address, by a redirect that no browser keeps (#2688)", async () => {
  const page = { headers: { accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8" } };
  for (const origin of otherOrigins) {
    for (const path of ["/authorize?client_id=https%3A%2F%2Fclient.example%2F", "/contacts/signin", "/notes/private"]) {
      const response = await fetchWorker(new Request(`${origin}${path}`, page));
      expect(response.status, `${origin}${path}`).toBe(307);
      expect(response.headers.get("location")).toBe(`https://owner.example${path}`);
      expect(response.headers.get("cache-control")).toBe("no-store");
    }
  }
  expect((await fetchWorker(new Request("https://owner.example/contacts/signin", page))).status).toBe(200);
});

test("one identity: a message form on another address still works, and returns to the site's page (#2688)", async () => {
  const response = await fetchWorker(new Request("https://www.owner.example/inbox", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      "Sec-Fetch-Mode": "navigate",
      Referer: "https://www.owner.example/contact/?ref=home",
      "CF-Connecting-IP": "203.0.113.88",
    },
    body: new URLSearchParams({ subject: "Hi", from: "a@example.com", message: "hello" }).toString(),
  }));
  expect(response.status).toBe(303);
  expect(response.headers.get("location")).toBe("https://owner.example/contact/?ref=home#contact-sent");
});

test("one identity: the address stays as asked in a preview, for the pod, and before the site has its own domain (#2688)", () => {
  const main = (url: string, SITE_URL: string | undefined = "https://owner.example") =>
    otherAddressMainOrigin(new Request(url), { SITE_URL });
  expect(main("https://www.owner.example/authorize")).toBe("https://owner.example");
  expect(main("https://owner.example/authorize")).toBeNull();

  for (const preview of ["http://localhost:8787", "http://127.0.0.1:8787", "http://[::1]:8787", "http://192.168.64.5:8787", "http://mac.local:8787"]) {
    expect(main(`${preview}/authorize`), preview).toBeNull();
  }

  // Files are stored under the address they were saved at, and their sign-in belongs to it.
  for (const path of ["/pod/notes.ttl", "/dav/", "/dav-credentials", "/oidc/token", "/.well-known/openid-configuration"]) {
    expect(main(`https://my-site.me.workers.dev${path}`), path).toBeNull();
  }
  expect(main("https://my-site.me.workers.dev/podcast")).toBe("https://owner.example");

  // Until the first publish after the domain is attached, SITE_URL is still the workers.dev address.
  expect(main("https://owner.example/users/site", "https://my-site.me.workers.dev")).toBeNull();
  for (const unusable of ["", "not a url", "http://localhost:4321"]) {
    expect(main("https://owner.example/users/site", unusable), unusable).toBeNull();
  }
  expect(otherAddressMainOrigin(new Request("https://owner.example/users/site"), {})).toBeNull();
});

test("micropub-to-activitypub fan-out: a successful create lands a Note in the outbox", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  // Unlike `fetchWorker` (which mints its own throwaway ExecutionContext), the fan-out runs in
  // `ctx.waitUntil` — it is NOT guaranteed to have completed just because `worker.fetch` resolved.
  // Capture this call's own context and explicitly `waitOnExecutionContext` it before checking the
  // outbox; without that wait this test is flaky-by-construction (a race, not a real "already
  // landed" guarantee), per `@cloudflare/vitest-plugin`' documented waitUntil-testing helper.
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["Hello, fediverse"] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  // The collection root (`/outbox`) is just an `OrderedCollection` summary (`totalItems` +
  // `first`/`last` page links) — `@dwk/activitypub` puts the actual `orderedItems` array on the
  // paged `OrderedCollectionPage` sub-resource, so that's what a fan-out assertion needs to fetch.
  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: Array<{ object?: { content?: string } }> };
  expect(outboxPage.orderedItems?.some((item) => item.object?.content?.includes("Hello, fediverse"))).toBe(true);
});

test("micropub-to-activitypub fan-out: an mf2 rich-text content object publishes its HTML, not \"[object Object]\"", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      // mf2 rich-text content shape: { html, value } — not a plain string. @dwk/micropub accepts
      // this form; the fan-out must take the author's HTML, never `String(...)`-coerce the object.
      properties: { content: [{ html: "<p>Hello, <b>rich</b> fediverse</p>", value: "Hello, rich fediverse" }] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: Array<{ object?: { content?: string } }> };
  expect(outboxPage.orderedItems?.some((item) => item.object?.content === "<p>Hello, <b>rich</b> fediverse</p>")).toBe(true);
  expect(outboxPage.orderedItems?.some((item) => item.object?.content?.includes("[object Object]"))).toBe(false);
});

test("micropub-to-activitypub fan-out: an html-only mf2 rich-text content object (the standard Micropub create shape, no value key) still publishes a non-empty Note", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      // Standard Micropub JSON *create* shape for HTML content: { html } with no `value` key at
      // all — `value` only appears in mf2 read back off a rendered page. The fan-out must fall
      // back to `.html`, not just `.value`, or this silently skips publishing.
      properties: { content: [{ html: "<p>Hello, html-only fediverse</p>" }] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: Array<{ object?: { content?: string } }> };
  expect(outboxPage.orderedItems?.some((item) => item.object?.content?.includes("Hello, html-only fediverse"))).toBe(true);
});

type FanOutAttachment = { type?: string; url?: string; name?: string; mediaType?: string };
type FanOutOutboxItem = { object?: { content?: string; attachment?: FanOutAttachment[] } };

test("micropub-to-activitypub fan-out (#1240): a JSON create with photos lands a Note carrying the expected attachment array", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: {
        content: ["A photo for Pixelfed"],
        // Mixed shapes: a bare URL string and the mf2 alt-text object form { value, alt } —
        // both must map to an AS2 `Image` attachment.
        photo: ["https://media.example/plain.jpg", { value: "https://media.example/alt.jpg", alt: "A view" }],
      },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) => item.object?.content?.includes("A photo for Pixelfed"));
  expect(published?.object?.attachment).toEqual([
    { type: "Image", url: "https://media.example/plain.jpg", mediaType: "image/jpeg" },
    { type: "Image", url: "https://media.example/alt.jpg", mediaType: "image/jpeg", name: "A view" },
  ]);
});

test("micropub-to-activitypub fan-out (#1240): a photo-less JSON create publishes a Note with no attachment field", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["No photo here"] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) => item.object?.content?.includes("No photo here"));
  expect(published?.object?.attachment).toBeUndefined();
});

test("micropub-to-activitypub fan-out (#1770): each Image attachment carries a mediaType derived from the photo URL's extension, omitted when unknown", async () => {
  // Pixelfed's inbox validator requires `mediaType` on every attachment (`required|in(media_types)`),
  // so a Note whose Image attachments carry only `url` is silently dropped — the very outcome
  // #1240 set out to fix. The mf2 `photo` value is a bare URL, so the MIME type comes from its
  // extension; an unrecognized extension omits the field rather than guessing.
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: {
        content: ["Typed attachments for Pixelfed"],
        photo: [
          "https://media.example/pipeline.webp",
          "https://media.example/Upper.PNG?w=1200#hero",
          { value: "https://media.example/phone.heic", alt: "From my phone" },
          "https://media.example/opaque-id",
        ],
      },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) => item.object?.content?.includes("Typed attachments for Pixelfed"));
  expect(published?.object?.attachment).toEqual([
    { type: "Image", url: "https://media.example/pipeline.webp", mediaType: "image/webp" },
    { type: "Image", url: "https://media.example/Upper.PNG?w=1200#hero", mediaType: "image/png" },
    { type: "Image", url: "https://media.example/phone.heic", mediaType: "image/heic", name: "From my phone" },
    { type: "Image", url: "https://media.example/opaque-id" },
  ]);
});

test("micropub-to-activitypub fan-out (#1240, #1325 review): a photo-only create with no caption still fans out", async () => {
  // The primary case #1240 exists to fix: Pixelfed renders only posts with an attachment, and a
  // bare photo with no caption text is a normal, common Micropub shape — it must not be dropped
  // by a `content`-only guard (a bug caught in PR review before merge).
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { photo: ["https://media.example/caption-less.jpg"] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) =>
    item.object?.attachment?.some((attachment) => attachment.url === "https://media.example/caption-less.jpg"),
  );
  expect(published?.object?.attachment).toEqual([
    { type: "Image", url: "https://media.example/caption-less.jpg", mediaType: "image/jpeg" },
  ]);
});

test("micropub-to-activitypub fan-out (#1240): a form-encoded create with photo fields lands the same attachment mapping", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const body = new URLSearchParams();
  body.append("h", "entry");
  body.append("content", "Form-encoded photo post");
  body.append("photo", "https://media.example/form-a.jpg");
  body.append("photo[]", "https://media.example/form-b.jpg");
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: body.toString(),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) => item.object?.content?.includes("Form-encoded photo post"));
  expect(published?.object?.attachment).toEqual([
    { type: "Image", url: "https://media.example/form-a.jpg", mediaType: "image/jpeg" },
    { type: "Image", url: "https://media.example/form-b.jpg", mediaType: "image/jpeg" },
  ]);
});

test("micropub-to-activitypub fan-out (#1240, #1325 review): a form-encoded create using the properties[photo][] nesting convention still attaches", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const body = new URLSearchParams();
  body.append("h", "entry");
  // Same `properties[x]` nesting convention `content` already falls back to
  // (`form.get("properties[content]")`) — a client using it for `photo` must not have its
  // attachments silently dropped from the fan-out.
  body.append("properties[content]", "Nested-properties photo post");
  body.append("properties[photo][]", "https://media.example/nested.jpg");
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: body.toString(),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  const published = outboxPage.orderedItems?.find((item) => item.object?.content?.includes("Nested-properties photo post"));
  expect(published?.object?.attachment).toEqual([
    { type: "Image", url: "https://media.example/nested.jpg", mediaType: "image/jpeg" },
  ]);
});

/** Sends one Micropub request, waits for what goes to followers after it, and returns the response. */
async function sendMicropub(scope: string, body: object | URLSearchParams): Promise<Response> {
  const { token, keyPair } = await mintAccessToken(scope);
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const isForm = body instanceof URLSearchParams;
  const response = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": isForm ? "application/x-www-form-urlencoded" : "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: isForm ? body.toString() : JSON.stringify(body),
  }), testEnv, ctx);
  await waitOnExecutionContext(ctx);
  return response;
}

type OutboxActivity = { type?: string; object?: string | (Record<string, unknown> & { id?: string }) };

/** The newest page of the site's outbox. */
async function outboxActivities(): Promise<OutboxActivity[]> {
  const response = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  return (await response.json() as { orderedItems?: OutboxActivity[] }).orderedItems ?? [];
}

/** What followers got of the Micropub post at `url`. */
async function federatedPost(url: string | null): Promise<(Record<string, unknown> & { id?: string }) | undefined> {
  const objects = (await outboxActivities()).map((activity) => activity.object);
  return objects.find((object) => typeof object === "object" && object.url === url) as
    (Record<string, unknown> & { id?: string }) | undefined;
}

test("micropub-to-activitypub fan-out (#1241): a reply names the post it answers, so other servers show it in the thread", async () => {
  const target = "https://social.example/users/ana/statuses/1";
  const cite = { type: ["h-cite"], properties: { url: [target] } };
  const form = new URLSearchParams({ h: "entry", content: "Form reply", "in-reply-to": target });
  for (const body of [
    { type: ["h-entry"], properties: { content: ["JSON reply"], "in-reply-to": [target] } },
    { type: ["h-entry"], properties: { content: ["Cited reply"], "in-reply-to": [cite] } },
    form,
  ]) {
    const response = await sendMicropub("create", body);
    expect(response.status).toBe(201);
    expect(await federatedPost(response.headers.get("location"))).toMatchObject({ type: "Note", inReplyTo: target });
  }
});

test("micropub-to-activitypub fan-out (#1241): a form that names its action, create, goes out like one that doesn't", async () => {
  const response = await sendMicropub("create", new URLSearchParams({ h: "entry", action: "create", content: "Named action" }));
  expect(response.status).toBe(201);
  expect(await federatedPost(response.headers.get("location"))).toMatchObject({ content: "<p>Named action</p>" });
});

test("micropub-to-activitypub fan-out (#1241): an article goes out with its title, and a titled post of another kind stays a Note", async () => {
  const article = await sendMicropub("create", {
    type: ["h-entry"], properties: { name: ["Bread for beginners"], content: ["Flour, water, salt and time."] },
  });
  expect(await federatedPost(article.headers.get("location"))).toMatchObject({
    type: "Article", name: "Bread for beginners", content: "<p>Flour, water, salt and time.</p>",
  });

  const bookmark = await sendMicropub("create", {
    type: ["h-entry"],
    properties: { name: ["A page"], content: ["Worth a read"], "bookmark-of": ["https://example.com/page"] },
  });
  const note = await federatedPost(bookmark.headers.get("location"));
  expect(note).toMatchObject({ type: "Note" });
  expect(note).not.toHaveProperty("name");
});

test("micropub-to-activitypub fan-out (#1241): plain text goes out as HTML that shows the same text", async () => {
  const response = await sendMicropub("create", {
    type: ["h-entry"], properties: { content: ["One & two\nif a < b\n\nSee https://example.com/a?b=1&c=2."] },
  });
  expect((await federatedPost(response.headers.get("location")))?.content).toBe(
    "<p>One &amp; two<br>if a &lt; b</p>" +
      '<p>See <a href="https://example.com/a?b=1&amp;c=2">https://example.com/a?b=1&amp;c=2</a>.</p>',
  );
});

test("micropub-to-activitypub fan-out (#1241): a deleted post is taken back from followers", async () => {
  for (const [name, deletion] of [
    ["json", (url: string) => ({ action: "delete", url })],
    ["form", (url: string) => new URLSearchParams({ action: "delete", url })],
  ] as const) {
    const created = await sendMicropub("create", { type: ["h-entry"], properties: { content: [`Goes away: ${name}`] } });
    const url = created.headers.get("location")!;
    const objectId = (await federatedPost(url))?.id;
    expect(objectId).toMatch(/^https:\/\/owner\.example\/users\/site\/outbox\/[0-9a-f-]{36}\/object$/);

    expect((await sendMicropub("delete", deletion(url))).ok).toBe(true);
    const deletes = (await outboxActivities()).filter(({ type, object }) =>
      type === "Delete" && (typeof object === "string" ? object : object?.id) === objectId);
    expect(deletes).toHaveLength(1);
    expect(deletes[0].object).toEqual({ id: objectId, type: "Tombstone" });
    const served = await fetchWorker(new Request(objectId!, { headers: { accept: "application/activity+json" } }));
    expect(served.status).toBe(410);
  }
});

test("micropub-to-activitypub fan-out (#1241): a delete says nothing to followers about a post they never got", async () => {
  const countDeletes = async () => (await outboxActivities()).filter(({ type }) => type === "Delete").length;
  const before = await countDeletes();
  const created = await sendMicropub("create", {
    type: ["h-entry"], properties: { content: ["Contacts only"], visibility: ["contacts"] },
  });
  expect((await sendMicropub("delete", { action: "delete", url: created.headers.get("location")! })).ok).toBe(true);
  expect(await countDeletes()).toBe(before);
});

/** How many activities of each type the outbox lists that hold `text`. */
async function outboxTypesWith(text: string): Promise<string[]> {
  return (await outboxActivities()).filter((activity) => JSON.stringify(activity).includes(text)).map(({ type }) => type!).reverse();
}

test("micropub-to-activitypub fan-out: only a published public post goes to followers", async () => {
  for (const [text, extra] of [
    ["Kept: draft", { "post-status": ["draft"] }],
    ["Kept: private", { visibility: ["private"] }],
    ["Kept: unlisted", { visibility: ["unlisted"] }],
    ["Kept: contacts", { visibility: ["contacts"] }],
    ["Kept: private draft", { "post-status": ["draft"], visibility: ["private"] }],
  ] as const) {
    const json = await sendMicropub("create draft", { type: ["h-entry"], properties: { content: [text], ...extra } });
    expect(json.status).toBe(201);
    const form = new URLSearchParams({ h: "entry", content: text });
    for (const [name, [value]] of Object.entries(extra)) form.set(name, value);
    expect((await sendMicropub("create draft", form)).status).toBe(201);
    expect(await outboxTypesWith(text)).toEqual([]);
  }
});

test("micropub-to-activitypub fan-out: a draft goes to followers when its owner publishes it, and an edit follows it", async () => {
  const created = await sendMicropub("create draft", {
    type: ["h-entry"], properties: { content: ["Draft bread"], "post-status": ["draft"] },
  });
  const url = created.headers.get("location")!;
  const update = (replace: Record<string, unknown[]>) => sendMicropub("update", { action: "update", url, replace });

  expect((await update({ content: ["Better draft bread"] })).ok).toBe(true);
  expect(await outboxTypesWith("draft bread")).toEqual([]);

  expect((await update({ "post-status": ["published"] })).ok).toBe(true);
  expect(await outboxTypesWith("Better draft bread")).toEqual(["Create"]);
  expect(await federatedPost(url)).toMatchObject({ type: "Note", content: "<p>Better draft bread</p>" });

  expect((await update({ content: ["Published bread"] })).ok).toBe(true);
  expect(await outboxTypesWith("Published bread")).toContain("Update");
});

test("micropub-to-activitypub fan-out: what the owner removes from a post is gone from the outbox too", async () => {
  const served = (id: string) => fetchWorker(new Request(id, { headers: { accept: "application/activity+json" } }));
  const created = await sendMicropub("create", {
    type: ["h-entry"],
    properties: {
      name: ["A title to remove"], content: ["Photo to remove"], photo: ["https://media.example/regret.jpg"],
      "in-reply-to": ["https://social.example/users/ana/statuses/2"],
    },
  });
  const url = created.headers.get("location")!;
  const id = (await federatedPost(url))!.id!;
  const before = await (await served(id)).json();
  expect(before).toMatchObject({ attachment: [{ type: "Image" }], inReplyTo: "https://social.example/users/ana/statuses/2" });

  const remove = (properties: string[]) => sendMicropub("update", { action: "update", url, delete: properties });
  expect((await remove(["photo", "in-reply-to", "name"])).ok).toBe(true);
  const after = (await (await served(id)).json()) as Record<string, unknown>;
  expect(after.content).toBe("<p>Photo to remove</p>");
  expect(after.attachment ?? []).toEqual([]);
  expect(after.inReplyTo ?? null).toBeNull();
  expect(after.name ?? null).toBeNull();

  // With nothing left to show, the post is taken back.
  expect((await remove(["content"])).ok).toBe(true);
  expect((await served(id)).status).toBe(410);
});

test("micropub-to-activitypub fan-out: a post that stops being public is taken back from followers", async () => {
  for (const [name, replace] of [
    ["draft", { "post-status": ["draft"] }],
    ["private", { visibility: ["private"] }],
    ["contacts", { visibility: ["contacts"] }],
  ] as const) {
    const created = await sendMicropub("create", { type: ["h-entry"], properties: { content: [`Hidden later: ${name}`] } });
    const url = created.headers.get("location")!;
    const objectId = (await federatedPost(url))!.id!;
    expect((await sendMicropub("update", { action: "update", url, replace })).ok).toBe(true);
    const served = await fetchWorker(new Request(objectId, { headers: { accept: "application/activity+json" } }));
    expect(served.status).toBe(410);
  }
});

test("micropub-to-activitypub fan-out: never fires when ActivityPub isn't provisioned", async () => {
  const { AP_PUBLISH_TOKEN: _unusedToken, ...envWithoutToken } = testEnv;
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const request = new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({ type: ["h-entry"], properties: { content: ["No federation here"] } }),
  });
  const response = await worker.fetch(request, envWithoutToken as WorkerEnv, createExecutionContext());
  // Must still succeed as a plain Micropub create — the fan-out being skipped is silent, not a failure.
  expect(response.status).toBe(201);
});

test("resolveFanOutAddressing (#1565): a published public post always addresses the AS2 Public collection", () => {
  expect(resolveFanOutAddressing("published", "public", [])).toEqual({ to: ["https://www.w3.org/ns/activitystreams#Public"] });
  expect(resolveFanOutAddressing("published", "public", ["https://mastodon.example/users/friend"])).toEqual({
    to: ["https://www.w3.org/ns/activitystreams#Public"],
  });
});

test("resolveFanOutAddressing (#1565): restricted visibility with linked contacts addresses them blindly, never publicly", () => {
  expect(resolveFanOutAddressing("published", "contacts", ["https://mastodon.example/users/friend", "https://a.example/users/b"]))
    .toEqual({ bto: ["https://mastodon.example/users/friend", "https://a.example/users/b"] });
});

test("resolveFanOutAddressing: a draft, and every visibility that isn't public or contacts, addresses nobody", () => {
  const friend = ["https://mastodon.example/users/friend"];
  for (const [status, visibility] of [
    ["draft", "public"], ["draft", "contacts"], ["published", "private"], ["published", "unlisted"],
    ["published", "something-new"], ["something-new", "public"],
  ]) {
    expect(resolveFanOutAddressing(status, visibility, friend)).toBeNull();
  }
});

test("resolveFanOutAddressing (#1565): restricted visibility with no linked contacts returns null rather than falling back to public", () => {
  // The critical privacy invariant: nobody to `bto` deliver to must skip federation entirely, not
  // default to `{ to: [Public] }` — see the doc comment on `resolveFanOutAddressing`.
  expect(resolveFanOutAddressing("published", "contacts", [])).toBeNull();
});

test("micropub-to-activitypub fan-out (#1565): a restricted JSON create with linked contacts delivers via bto, never appears in the public outbox", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: {
        content: ["For contacts only"],
        visibility: ["contacts"],
        // The ephemeral, never-persisted delivery hint (#1565) — see `handleMicropub`'s
        // pre-`micropub()` extraction and `MicropubPost`'s `mp-*` command convention.
        "mp-bto": ["https://mastodon.example/users/friend"],
      },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  expect(outboxPage.orderedItems?.some((item) => item.object?.content?.includes("For contacts only"))).toBe(false);
});

test("micropub-to-activitypub fan-out (#1565): a restricted create with no linked contacts fans out to nobody, not the public", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["Restricted with no linked contacts"], visibility: ["contacts"] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  expect(
    outboxPage.orderedItems?.some((item) => item.object?.content?.includes("Restricted with no linked contacts")),
  ).toBe(false);
});

test("micropub-to-activitypub fan-out (#1565): a form-encoded restricted create reads visibility and mp-bto[] the same way", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const body = new URLSearchParams();
  body.append("h", "entry");
  body.append("content", "Form-encoded restricted post");
  body.append("visibility", "contacts");
  body.append("mp-bto[]", "https://mastodon.example/users/friend");
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: body.toString(),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as { orderedItems?: FanOutOutboxItem[] };
  expect(
    outboxPage.orderedItems?.some((item) => item.object?.content?.includes("Form-encoded restricted post")),
  ).toBe(false);
});

test("tagFediverseUrl: appends utm params when a campaign targets fediverse", () => {
  const campaigns = [
    { source: "fediverse", medium: "social", campaign: "affiliate-2026", appliesTo: ["fediverse"] },
  ];
  const tagged = tagFediverseUrl("https://owner.example/notes/abc/", campaigns);
  const u = new URL(tagged);
  expect(u.searchParams.get("utm_source")).toBe("fediverse");
  expect(u.searchParams.get("utm_medium")).toBe("social");
  expect(u.searchParams.get("utm_campaign")).toBe("affiliate-2026");
});

test("tagFediverseUrl: returns the url unchanged when no campaign targets fediverse", () => {
  const campaigns = [{ source: "rss", medium: "feed", campaign: "x", appliesTo: ["blog"] }];
  expect(tagFediverseUrl("https://owner.example/notes/abc/", campaigns)).toBe("https://owner.example/notes/abc/");
});

test("tagFediverseUrl: a malformed artifact (not an array) is treated as no campaigns", () => {
  expect(tagFediverseUrl("https://owner.example/notes/abc/", { bad: true })).toBe(
    "https://owner.example/notes/abc/",
  );
});

test("tagFediverseUrl: malformed individual entries in the artifact are ignored", () => {
  const campaigns = [{ source: "fediverse" }, { source: "fediverse", medium: "social", campaign: "x", appliesTo: ["fediverse"] }];
  const tagged = tagFediverseUrl("https://owner.example/notes/abc/", campaigns);
  expect(new URL(tagged).searchParams.get("utm_campaign")).toBe("x");
});

test("tagFediverseUrl: an entry that lacks any required text is skipped", () => {
  const url = "https://owner.example/notes/abc/";
  const filledIn = { source: "fediverse", medium: "social", campaign: "x", appliesTo: ["fediverse"] };
  for (const missing of [{ source: "" }, { medium: " " }, { campaign: "" }]) {
    const incomplete = { ...filledIn, ...missing };
    expect(tagFediverseUrl(url, [incomplete])).toBe(url);
    expect(new URL(tagFediverseUrl(url, [incomplete, filledIn])).searchParams.get("utm_campaign")).toBe("x");
  }
});

test("tagFediverseUrl: returns the original string unchanged rather than throwing on an unparseable URL", () => {
  const campaigns = [
    { source: "fediverse", medium: "social", campaign: "affiliate-2026", appliesTo: ["fediverse"] },
  ];
  expect(() => tagFediverseUrl("not a url", campaigns)).not.toThrow();
  expect(tagFediverseUrl("not a url", campaigns)).toBe("not a url");
});

test("micropub-to-activitypub fan-out: outbox Note.url matches the created post's Location when the default utm-codes.json has no active Fediverse campaign", async () => {
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/micropub";
  const ctx = createExecutionContext();
  const createResponse = await worker.fetch(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      type: ["h-entry"],
      properties: { content: ["UTM url wiring check"] },
    }),
  }), testEnv, ctx);
  expect(createResponse.status).toBe(201);
  const location = createResponse.headers.get("location");
  await waitOnExecutionContext(ctx);

  const outboxPageResponse = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const outboxPage = await outboxPageResponse.json() as {
    orderedItems?: Array<{ object?: { url?: string; content?: string } }>;
  };
  const item = outboxPage.orderedItems?.find((i) => i.object?.content?.includes("UTM url wiring check"));
  expect(item?.object?.url).toBe(location);
});

test("websub queue consumer: no-ops (does not throw) when the hub is unprovisioned", async () => {
  const { WEBSUB_DB: _unusedDB, SITE_URL: _unusedSiteURL, ...envWithoutHub } = testEnv;
  const emptyBatch = { queue: "site-websub", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, envWithoutHub as WorkerEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("websub queue consumer: dispatches into @dwk/websub's consumer without throwing when provisioned", async () => {
  // An empty batch exercises the real provisioned path — env validated, siteOrigin resolved,
  // createWebSubQueueConsumer instantiated, consumer(batch, ...) invoked — without triggering any
  // verify/distribute/deliver job (there are none), so it's safe to run against the real
  // `@dwk/websub` consumer rather than a stub, unlike a populated batch (see vitest.config.ts's
  // comment on why site-websub isn't a registered queue consumer in this suite).
  const emptyBatch = { queue: "site-websub", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, testEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

// --- WebFinger discovery (V-4.4, #366) ------------------------------------------------------
// Composition of @dwk/webfinger's handler, which is RFC 7033-conformant on its own (query
// validation, CORS, JRD body, 400/404) — these tests cover only what this file supplies: the
// resource map resolving the canonical + alias `acct:` handles to the ActivityPub actor (#1239),
// and the 503-when-unconfigured guard every other composed handler in this file follows.

test("webfinger: resolves the canonical acct:<hostname>@<host> handle by default", async () => {
  const response = await fetchWorker(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:owner.example@owner.example"),
  );
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toContain("application/jrd+json");
  expect(response.headers.get("access-control-allow-origin")).toBe("*");
  const jrd = await response.json() as { subject: string; links: Array<{ rel: string; type?: string; href?: string }> };
  expect(jrd.subject).toBe("acct:owner.example@owner.example");
  expect(jrd.links).toContainEqual({
    rel: "self",
    type: "application/activity+json",
    href: "https://owner.example/users/site",
  });
});

test("webfinger: the legacy acct:site@<host> handle resolves as an alias to the canonical handle", async () => {
  const response = await fetchWorker(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:site@owner.example"),
  );
  expect(response.status).toBe(200);
  const jrd = await response.json() as { subject: string; links: Array<{ rel: string; type?: string; href?: string }> };
  // The alias's JRD subject is the canonical handle, not the alias itself.
  expect(jrd.subject).toBe("acct:owner.example@owner.example");
  expect(jrd.links).toContainEqual({
    rel: "self",
    type: "application/activity+json",
    href: "https://owner.example/users/site",
  });
});

test("webfinger: with AP_USERNAME set, the override is canonical and both the hostname default and acct:site alias resolve", async () => {
  const envWithOverride = { ...testEnv, AP_USERNAME: "alice" } as WorkerEnv;
  const canonical = await worker.fetch(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:alice@owner.example"),
    envWithOverride,
    createExecutionContext(),
  );
  expect(canonical.status).toBe(200);
  expect((await canonical.json() as { subject: string }).subject).toBe("acct:alice@owner.example");

  for (const alias of ["site", "owner.example"]) {
    const response = await worker.fetch(
      new Request(`https://owner.example/.well-known/webfinger?resource=acct:${alias}@owner.example`),
      envWithOverride,
      createExecutionContext(),
    );
    expect(response.status).toBe(200);
    expect((await response.json() as { subject: string }).subject).toBe("acct:alice@owner.example");
  }
});

test("webfinger: a mixed-case AP_USERNAME override still resolves at the conventional lowercase acct: query", async () => {
  // Regression guard: the resource map is a plain object keyed by the resolved (lowercased)
  // handle, so an un-normalized "Alice" override would only answer acct:Alice@... — undiscoverable
  // via the lowercase acct:alice@... form most Fediverse clients query.
  const response = await worker.fetch(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:alice@owner.example"),
    { ...testEnv, AP_USERNAME: "Alice" } as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  const jrd = await response.json() as { subject: string };
  expect(jrd.subject).toBe("acct:alice@owner.example");
});

test("webfinger: an AP_USERNAME override equal to the derived default produces no extra alias handle", async () => {
  // The default *is* the canonical handle here, so acct:owner.example just resolves normally —
  // no separate alias entry, but it must not error or produce a duplicate-key surprise either.
  const envWithRedundantOverride = { ...testEnv, AP_USERNAME: "owner.example" } as WorkerEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:owner.example@owner.example"),
    envWithRedundantOverride,
    createExecutionContext(),
  );
  expect(response.status).toBe(200);
  expect((await response.json() as { subject: string }).subject).toBe("acct:owner.example@owner.example");
});

test("webfinger: 503 when ActivityPub isn't configured", async () => {
  const { ACTOR: _unusedActor, ...envWithoutActor } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:site@owner.example"),
    envWithoutActor as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("webfinger: 400 when the resource query parameter is missing", async () => {
  const response = await fetchWorker(new Request("https://owner.example/.well-known/webfinger"));
  expect(response.status).toBe(400);
  expect(response.headers.get("access-control-allow-origin")).toBe("*");
});

test("webfinger: 404 for a resource this site does not control", async () => {
  const response = await fetchWorker(
    new Request("https://owner.example/.well-known/webfinger?resource=acct:someone-else@owner.example"),
  );
  expect(response.status).toBe(404);
  expect(response.headers.get("access-control-allow-origin")).toBe("*");
});

// --- Microsub reader (V-4.3, #365) ----------------------------------------------------------
// Composition of @dwk/microsub's single endpoint. These run through worker.fetch in the workerd
// pool with MICROSUB_DB/MICROSUB_QUEUE/AUTH_DB/TOKEN_SIGNING_KEY bound (see vitest.config.ts),
// exercising the same DPoP-authorized dispatch path production serves. Feed discovery/parsing
// and the poller/queue-consumer's own internals are the library's own concern (covered by its
// suite), not re-tested here — `discoverFeed` fails closed against the sandbox's blocked network,
// so `follow` still succeeds (it persists the subscription unconditionally) but never populates
// the timeline from a live fetch.

async function createMicrosubChannel(
  name: string,
  token: string,
  keyPair: CryptoKeyPair,
): Promise<string> {
  const url = "https://owner.example/microsub?action=channels";
  const response = await fetchWorker(new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: new URLSearchParams({ name }),
  }));
  const { uid } = await response.json() as { uid: string };
  return uid;
}

test("microsub: an unauthorized request (no Authorization header) is rejected", async () => {
  const response = await fetchWorker(new Request("https://owner.example/microsub?action=channels"));
  expect(response.status).toBe(401);
  // RFC 9728 §5.1 discovery signal (#1665): points an agent at the protected-resource metadata
  // document straight from the failed request.
  expect(response.headers.get("www-authenticate")).toBe(
    'DPoP resource_metadata="https://owner.example/.well-known/oauth-protected-resource"',
  );
});

test("microsub: a valid token creates a channel and follows a feed (200)", async () => {
  const { token, keyPair } = await mintAccessToken("follow channels");
  const uid = await createMicrosubChannel("Blogs", token, keyPair);

  const followURL = "https://owner.example/microsub?action=follow";
  const follow = await fetchWorker(new Request(followURL, {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(followURL, "POST", keyPair, token),
    },
    body: new URLSearchParams({ channel: uid, url: "https://feed.example/atom.xml" }),
  }));
  expect(follow.status).toBe(200);
  await expect(follow.json()).resolves.toMatchObject({ type: "feed", url: "https://feed.example/atom.xml" });
});

test("microsub: the timeline for a freshly created channel is empty with no paging cursor", async () => {
  const { token, keyPair } = await mintAccessToken("read channels");
  const uid = await createMicrosubChannel("Timeline", token, keyPair);

  const timelineURL = `https://owner.example/microsub?action=timeline&channel=${uid}`;
  const timeline = await fetchWorker(new Request(timelineURL, {
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(timelineURL, "GET", keyPair, token),
    },
  }));
  expect(timeline.status).toBe(200);
  await expect(timeline.json()).resolves.toMatchObject({ items: [], paging: {} });
});

test("microsub: an unknown channel is rejected (404)", async () => {
  const { token, keyPair } = await mintAccessToken("read");
  const timelineURL = "https://owner.example/microsub?action=timeline&channel=does-not-exist";
  const response = await fetchWorker(new Request(timelineURL, {
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(timelineURL, "GET", keyPair, token),
    },
  }));
  expect(response.status).toBe(404);
});

test("microsub: reading needs the `read` scope", async () => {
  const { token, keyPair } = await mintAccessToken("channels");
  const timelineURL = "https://owner.example/microsub?action=timeline&channel=notifications";
  const response = await fetchWorker(new Request(timelineURL, {
    headers: {
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(timelineURL, "GET", keyPair, token),
    },
  }));
  expect(response.status).toBe(403);
  await expect(response.json()).resolves.toMatchObject({ error: "insufficient_scope" });
});

// RFC 8707: an app can ask for a token that works at one address only.
test.each([
  { resource: undefined, micropub: 200, mcp: 200 },
  { resource: "https://owner.example/", micropub: 200, mcp: 200 },
  { resource: "https://owner.example/micropub", micropub: 200, mcp: 401 },
  { resource: "https://owner.example/mcp", micropub: 401, mcp: 200 },
])("a token for resource $resource: Micropub answers $micropub, and /mcp $mcp", async ({ resource, micropub, mcp }) => {
  const { token, keyPair } = await mintAccessToken("create", resource);
  const signed = async (url: string, method: string, init: RequestInit = {}) =>
    new Request(url, {
      ...init,
      method,
      headers: {
        ...(init.body ? { "content-type": "application/json" } : {}),
        authorization: `DPoP ${token}`,
        DPoP: await dpopProof(url, method, keyPair, token),
      },
    });
  const posts = await fetchWorker(await signed("https://owner.example/micropub?q=source", "GET"));
  expect(posts.status).toBe(micropub);
  const tools = await createHandleMcp({ enabled: true, feedPaths: [] })(
    await signed("https://owner.example/mcp", "POST", {
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    }),
    testEnv,
    createExecutionContext(),
  );
  expect(tools.status).toBe(mcp);
});

// --- Apps without DPoP (#2686) --------------------------------------------------------------

const bearerEnv = { ...testEnv, INDIEAUTH_BEARER_TOKENS_SINCE: "2026-01-01T00:00:00Z" } as WorkerEnv;
const tokenHeaders = { "content-type": "application/x-www-form-urlencoded" };

/** Trades an approved sign-in for a token without a DPoP proof, as Quill does. */
async function tokenWithoutProof(scope: string, appEnv: WorkerEnv): Promise<Response> {
  const { form } = await approvedTokenRequest(scope, appEnv);
  return worker.fetch(
    new Request("https://owner.example/token", { method: "POST", headers: tokenHeaders, body: form }),
    appEnv,
    createExecutionContext(),
  );
}

function postNote(token: string, appEnv: WorkerEnv, scheme = "Bearer"): Promise<Response> {
  return worker.fetch(new Request("https://owner.example/micropub", {
    method: "POST",
    headers: { ...tokenHeaders, authorization: `${scheme} ${token}` },
    body: new URLSearchParams({ h: "entry", content: `From an app without DPoP ${crypto.randomUUID()}` }),
  }), appEnv, createExecutionContext());
}

test("apps without DPoP: refused unless the owner lets them in (#2686)", async () => {
  // The last two are a date that doesn't exist and a time that is still to come.
  for (const setting of [undefined, "", "true", "2026-01-01", "2026-13-01T00:00:00Z", "2999-01-01T00:00:00Z"]) {
    const response = await tokenWithoutProof("create", { ...testEnv, INDIEAUTH_BEARER_TOKENS_SINCE: setting } as WorkerEnv);
    expect(response.status, String(setting)).toBe(400);
    expect(await response.json()).toMatchObject({ error: "invalid_dpop_proof" });
  }
});

test("apps without DPoP: with the setting on, one can post and read for 30 days (#2686)", async () => {
  const response = await tokenWithoutProof("create read", bearerEnv);
  expect(response.status).toBe(200);
  const issued = await response.json() as { access_token: string };
  expect(issued).toMatchObject({
    token_type: "Bearer", scope: "create read", me: "https://owner.example/", expires_in: 2_592_000,
  });

  const posted = await postNote(issued.access_token, bearerEnv);
  expect(posted.status).toBe(201);
  expect(posted.headers.get("location")).toMatch(/^https:\/\/owner\.example\//);
  const channels = await worker.fetch(
    new Request("https://owner.example/microsub?action=channels", {
      headers: { authorization: `Bearer ${issued.access_token}` },
    }),
    bearerEnv,
    createExecutionContext(),
  );
  expect(channels.status).toBe(200);
});

test("apps without DPoP: the token opens only Micropub and Microsub, and only while the setting is on (#2686)", async () => {
  const { access_token: token } = await (await tokenWithoutProof("create read", bearerEnv)).json() as { access_token: string };

  // The owner turned the setting off again: the tokens that are out stop too.
  expect((await postNote(token, testEnv)).status).toBe(401);
  // Under the name of the bound scheme, it is refused.
  expect((await postNote(token, bearerEnv, "DPoP")).status).toBe(401);

  const mcp = await createHandleMcp({ enabled: true, feedPaths: [] })(new Request("https://owner.example/mcp", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
      authorization: `Bearer ${token}`,
      "CF-Connecting-IP": "203.0.113.86",
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
  }), bearerEnv, createExecutionContext());
  expect(mcp.status).toBe(401);

  const revoked = await worker.fetch(
    new Request("https://owner.example/revocation", {
      method: "POST", headers: tokenHeaders, body: new URLSearchParams({ token }),
    }),
    bearerEnv,
    createExecutionContext(),
  );
  expect(revoked.status).toBe(200);
  expect((await postNote(token, bearerEnv)).status).toBe(401);
});

test("apps without DPoP: turned off and on again, the setting doesn't bring old tokens back (#2686)", async () => {
  const { access_token: old } = await (await tokenWithoutProof("create", bearerEnv)).json() as { access_token: string };
  const bound = await mintAccessToken("read");
  expect((await postNote(old, bearerEnv)).status).toBe(201);
  // Both were issued a minute ago, and the owner turns the setting on again now.
  await testEnv.AUTH_DB.prepare("UPDATE access_tokens SET issued_at = issued_at - 60").run();
  const now = new Date(Math.floor(Date.now() / 1000) * 1000).toISOString().replace(".000Z", "Z");
  const onAgain = { ...testEnv, INDIEAUTH_BEARER_TOKENS_SINCE: now } as WorkerEnv;

  expect((await postNote(old, testEnv)).status).toBe(401);
  expect((await postNote(old, onAgain)).status).toBe(401);
  // Its record is revoked, so the first setting can't bring it back either.
  expect((await postNote(old, bearerEnv)).status).toBe(401);

  const { access_token: fresh } = await (await tokenWithoutProof("create", onAgain)).json() as { access_token: string };
  expect((await postNote(fresh, onAgain)).status).toBe(201);
  const url = "https://owner.example/microsub?action=channels";
  const channels = await worker.fetch(new Request(url, {
    headers: {
      authorization: `DPoP ${bound.token}`,
      DPoP: await dpopProof(url, "GET", bound.keyPair, bound.token),
    },
  }), onAgain, createExecutionContext());
  expect(channels.status).toBe(200);
});

test("apps without DPoP: an app that sends a proof still gets a bound token for an hour (#2686)", async () => {
  const keyPair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"],
  ) as CryptoKeyPair;
  const tokenURL = "https://owner.example/token";
  const redeem = async (proof: string) => worker.fetch(new Request(tokenURL, {
    method: "POST",
    headers: { ...tokenHeaders, DPoP: proof },
    body: (await approvedTokenRequest("create", bearerEnv)).form,
  }), bearerEnv, createExecutionContext());

  const issued = await (await redeem(await dpopProof(tokenURL, "POST", keyPair))).json() as { access_token: string };
  expect(issued).toMatchObject({ token_type: "DPoP", expires_in: 3_600 });
  expect((await postNote(issued.access_token, bearerEnv)).status).toBe(401);
  // A bad proof is an error, never a reason for a weaker token.
  const bad = await redeem("not a proof");
  expect(bad.status).toBe(400);
  expect(await bad.json()).toMatchObject({ error: "invalid_dpop_proof" });
});

test("apps without DPoP: the approval page, the metadata and the challenges say so (#2686)", async () => {
  const keeps = "The app can keep this access for 30 days.";
  expect((await approvedTokenRequest("create", bearerEnv)).page).toContain(keeps);
  expect((await approvedTokenRequest("create")).page).not.toContain(keeps);

  const get = (path: string) => worker.fetch(
    new Request(`https://owner.example${path}`), bearerEnv, createExecutionContext());
  const metadata = await (await get("/.well-known/oauth-protected-resource")).json();
  expect(metadata).toMatchObject({ bearer_methods_supported: ["header"] });
  expect(metadata).not.toHaveProperty("dpop_bound_access_tokens_required");

  const resource = 'resource_metadata="https://owner.example/.well-known/oauth-protected-resource"';
  for (const path of ["/micropub?q=config", "/microsub?action=channels"]) {
    const response = await get(path);
    expect(response.status, path).toBe(401);
    const challenge = response.headers.get("www-authenticate") ?? "";
    expect(challenge.startsWith("DPoP "), path).toBe(true);
    expect(challenge.endsWith(`Bearer ${resource}`), `${path}: ${challenge}`).toBe(true);
  }
});

// --- Mastodon's client API (#2687) ----------------------------------------------------------

const mastodonEnv = { ...testEnv, MASTODON_API: "true", AP_USERNAME: "alice", AP_DISPLAY_NAME: "Alice" } as WorkerEnv;
const mastodonCallback = "icecubesapp://callback";
/** One address per request, as in `mintAccessToken`: the attempts of one address are limited. */
let mastodonIP = 1;

function mastodonFetch(path: string, init?: RequestInit, env = mastodonEnv): Promise<Response> {
  return worker.fetch(new Request(`https://owner.example${path}`, init), env, createExecutionContext());
}

function mastodonForm(path: string, fields: Record<string, string>, headers = {}, env = mastodonEnv): Promise<Response> {
  return mastodonFetch(path, {
    method: "POST",
    headers: { ...tokenHeaders, "CF-Connecting-IP": `2001:db8:2687::${(mastodonIP += 1).toString(16)}`, ...headers },
    body: new URLSearchParams(fields),
  }, env);
}

/** Registers an app as Ice Cubes does, and asks for the owner's approval. */
async function mastodonApprovalPage(
  redirectURI = mastodonCallback, name = "Ice Cubes", scope = "read", env = mastodonEnv,
) {
  const app = await (await mastodonForm("/api/v1/apps", {
    client_name: name, redirect_uris: redirectURI, scopes: scope,
  }, {}, env)).json() as { client_id: string; client_secret: string };
  const page = await mastodonFetch(`/oauth/authorize?${new URLSearchParams({
    client_id: app.client_id, redirect_uri: redirectURI, response_type: "code", scope, state: "s1",
  })}`, undefined, env);
  const html = await page.text();
  return { app, page, html, fields: extractHiddenFields(html) };
}

function approveMastodon(
  fields: Record<string, string>, password = "correct horse battery staple", env = mastodonEnv,
): Promise<Response> {
  return mastodonForm("/oauth/consent", { ...fields, password }, {}, env);
}

/** Everything up to the app's request for its token, which `redeem` then makes. */
async function mastodonApproval(extra: Record<string, string> = {}, scope = "read", env = mastodonEnv) {
  const { app, fields } = await mastodonApprovalPage(mastodonCallback, "Ice Cubes", scope, env);
  const approved = await approveMastodon({ ...fields, ...extra }, undefined, env);
  expect(approved.status).toBe(303);
  const location = new URL(approved.headers.get("location")!);
  const back = await mastodonFetch(location.pathname + location.search, undefined, env);
  expect(back.status).toBe(302);
  const callback = new URL(back.headers.get("location")!);
  expect(callback.href.startsWith(mastodonCallback)).toBe(true);
  expect(callback.searchParams.get("state")).toBe("s1");
  return () => mastodonForm("/oauth/token", {
    grant_type: "authorization_code", code: callback.searchParams.get("code")!,
    client_id: app.client_id, client_secret: app.client_secret, redirect_uri: mastodonCallback,
  }, {}, env);
}

async function mastodonSignIn(extra: Record<string, string> = {}, scope = "read", env = mastodonEnv): Promise<string> {
  const issued = await (await mastodonApproval(extra, scope, env))();
  expect(issued.status).toBe(200);
  return (await issued.json() as { access_token: string }).access_token;
}

const readAs = (token: string, path: string, env = mastodonEnv) =>
  mastodonFetch(path, { headers: { authorization: `Bearer ${token}` } }, env);

test("Mastodon API: answers 404 until the owner turns it on, and 503 without what it needs (#2687)", async () => {
  const paths = ["/api/v1/instance", "/api/v2/instance", "/oauth/authorize"];
  for (const path of paths) {
    expect((await mastodonFetch(path, undefined, testEnv)).status, path).toBe(404);
    for (const missing of ["ACTOR", "AUTH_DB", "SOCIAL_KV", "INDIEAUTH_OWNER_PASSWORD"]) {
      const response = await mastodonFetch(path, undefined, { ...mastodonEnv, [missing]: undefined } as WorkerEnv);
      expect(response.status, `${path} without ${missing}`).toBe(503);
    }
  }
  expect((await mastodonForm("/oauth/consent", {}, {}, testEnv)).status).toBe(404);
});

test("Mastodon API: an app signs in with the owner's password and reads the account (#2687)", async () => {
  const token = await mastodonSignIn();

  const account = await (await readAs(token, "/api/v1/accounts/verify_credentials")).json();
  expect(account).toMatchObject({ username: "alice", acct: "alice", display_name: "Alice", url: "https://owner.example/" });
  for (const path of ["/api/v1/timelines/home", "/api/v1/notifications"]) {
    const response = await readAs(token, path);
    expect(response.status, path).toBe(200);
    expect(Array.isArray(await response.json()), path).toBe(true);
  }
  // It only reads, and its token opens nothing else.
  const post = await mastodonForm("/api/v1/statuses", { status: "Hello" }, { authorization: `Bearer ${token}` });
  expect(post.status).toBe(404);
  expect((await postNote(token, bearerEnv)).status).toBe(401);
  expect((await mastodonFetch("/api/v1/timelines/home")).status).toBe(401);
});

test("Mastodon API: an app that only signs people in asks who the owner is", async () => {
  const { html } = await mastodonApprovalPage(mastodonCallback, "Sign-in", "profile");
  expect(html).toContain("see this account's name, address and picture. It can't read posts");
  expect(html).not.toContain("timeline");
  const token = await mastodonSignIn({}, "profile");
  for (const method of ["GET", "POST"]) {
    const owner = await mastodonFetch("/oauth/userinfo", { method, headers: { authorization: `Bearer ${token}` } });
    expect(owner.status, method).toBe(200);
    expect(await owner.json(), method).toMatchObject({ preferred_username: "alice", profile: "https://owner.example/" });
    expect((await mastodonFetch("/oauth/userinfo", { method })).status, method).toBe(401);
  }
});

test("Mastodon API: an open app gets new posts through a WebSocket", async () => {
  const headers = { authorization: `Bearer ${await mastodonSignIn()}`, upgrade: "websocket" };
  const response = await mastodonFetch("/api/v1/streaming?stream=user", { headers });
  expect(response.status).toBe(101);
  response.webSocket!.accept();
  response.webSocket!.close(1000);
});

test("Mastodon API: a web app may read it from its own address (#2687)", async () => {
  const preflight = await mastodonFetch("/api/v1/timelines/home", { method: "OPTIONS" });
  expect(preflight.status).toBe(204);
  expect(preflight.headers.get("access-control-allow-origin")).toBe("*");
  expect((await mastodonFetch("/oauth/token", { method: "OPTIONS" })).status).toBe(204);
});

test("Mastodon API: an app can sign out after its address reached the sign-in limit", async () => {
  const token = await mastodonSignIn();
  const { app } = await mastodonApprovalPage();
  const address = { "CF-Connecting-IP": "203.0.113.88" };
  for (let request = 1; request <= 20; request += 1) await mastodonForm("/oauth/token", {}, address);
  expect((await mastodonForm("/oauth/token", {}, address)).status).toBe(429);

  const signOut = { client_id: app.client_id, client_secret: app.client_secret, token };
  for (let request = 1; request <= 20; request += 1) {
    expect((await mastodonForm("/oauth/revoke", signOut, address)).status, `request ${request}`).toBe(200);
  }
  expect((await readAs(token, "/api/v1/accounts/verify_credentials")).status).toBe(401);
  expect((await mastodonForm("/oauth/revoke", signOut, address)).status).toBe(429);
});

test("Mastodon API: the approval page names the app and where it goes, and can return to it (#2687)", async () => {
  const { page, html } = await mastodonApprovalPage(mastodonCallback, "<b>Ice Cubes</b>");
  expect(page.status).toBe(200);
  expect(html).toContain("&lt;b&gt;Ice Cubes&lt;/b&gt;");
  expect(html).toContain(mastodonCallback);
  const policy = async (redirectURI: string) =>
    /form-action ([^;]*);/.exec((await mastodonApprovalPage(redirectURI)).page.headers.get("content-security-policy") ?? "")?.[1];
  expect(await policy(mastodonCallback)).toBe("'self' icecubesapp:");
  expect(await policy("https://elk.example/api/callback?x=1")).toBe("'self' https://elk.example");
  expect(await policy("urn:ietf:wg:oauth:2.0:oob")).toBe("'self'");
});

test("Mastodon API: an approval needs the password, and covers only that sign-in (#2687)", async () => {
  const { fields } = await mastodonApprovalPage();
  expect((await approveMastodon(fields, "wrong")).status).toBe(401);

  const approved = new URL((await approveMastodon(fields)).headers.get("location")!);
  for (const [name, value] of [["state", "s2"], ["scope", "read write"], ["code_challenge", "x".repeat(43)], ["consent", "1.x"]]) {
    const changed = new URL(approved);
    changed.searchParams.set(name, value);
    if (name === "code_challenge") changed.searchParams.set("code_challenge_method", "S256");
    // The approval page again, and no code.
    expect((await mastodonFetch(changed.pathname + changed.search)).status, name).toBe(200);
  }
  expect((await mastodonFetch(approved.pathname + approved.search)).status).toBe(302);

  const token = await createMastodonConsentToken(fields, "signing-key", 1000);
  expect(await verifyMastodonConsentToken(token, fields, "signing-key", 1050)).toBe(true);
  expect(await verifyMastodonConsentToken(token, fields, "signing-key", 1300)).toBe(false);
  expect(await verifyMastodonConsentToken(token, fields, "another-key", 1050)).toBe(false);
});

test("Mastodon API: the owner can sign out every other app (#2687)", async () => {
  const lost = await mastodonSignIn();
  expect((await readAs(lost, "/api/v1/accounts/verify_credentials")).status).toBe(200);

  const second = await mastodonSignIn();
  expect((await readAs(lost, "/api/v1/accounts/verify_credentials")).status).toBe(200);
  const third = await mastodonSignIn({ sign_out_others: "1" });
  for (const [token, status] of [[lost, 401], [second, 401], [third, 200]] as const) {
    expect((await readAs(token, "/api/v1/accounts/verify_credentials")).status).toBe(status);
  }

  // An app that was approved, but has not fetched its token yet, is signed out too.
  const redeem = await mastodonApproval();
  await mastodonSignIn({ sign_out_others: "1" });
  expect((await redeem()).status).toBe(400);
});

test("Mastodon API: an app that the owner did not approve gets a token, but reads no posts (#2687)", async () => {
  // Some apps, the official Mastodon one too, get this token before their sign-in page opens.
  const { app } = await mastodonApprovalPage();
  const issued = await mastodonForm("/oauth/token", {
    grant_type: "client_credentials", client_id: app.client_id, client_secret: app.client_secret,
  });
  expect(issued.status).toBe(200);
  const { access_token: token } = await issued.json() as { access_token: string };
  expect((await readAs(token, "/api/v1/apps/verify_credentials")).status).toBe(200);
  for (const path of ["/api/v1/accounts/1/statuses", "/api/v1/timelines/home", "/api/v1/notifications"]) {
    expect((await readAs(token, path)).status, path).toBe(422);
  }
});

test("Mastodon API: one address can't fill the database, and no request is large (#2687)", async () => {
  const app = { client_name: "Ice Cubes", redirect_uris: mastodonCallback, scopes: "read" };
  const address = { "CF-Connecting-IP": "203.0.113.87" };
  for (let request = 1; request <= 20; request += 1) {
    expect((await mastodonForm("/api/v1/apps", app, address)).status, `request ${request}`).toBe(200);
  }
  expect((await mastodonForm("/api/v1/apps", app, address)).status).toBe(429);
  expect((await mastodonForm("/oauth/token", {}, address)).status).toBe(429);
  expect((await mastodonForm("/api/v1/apps", app)).status).toBe(200);
  expect((await mastodonForm("/api/v1/apps", { ...app, client_name: "x".repeat(17_000) })).status).toBe(413);
});

test("Mastodon API: the API catalog lists it only while it is on (#2687)", async () => {
  const anchors = async (env: WorkerEnv) =>
    (await (await mastodonFetch("/.well-known/api-catalog", undefined, env)).json() as { linkset: { anchor: string }[] })
      .linkset.map((entry) => entry.anchor);
  expect(await anchors(mastodonEnv)).toContain("https://owner.example/api/v1/instance");
  for (const env of [testEnv, { ...mastodonEnv, SOCIAL_KV: undefined } as WorkerEnv]) {
    expect(await anchors(env)).not.toContain("https://owner.example/api/v1/instance");
  }
});

/** The site with changes from Mastodon apps turned on at `since`. */
const writableEnv = (since: string) => ({ ...mastodonEnv, MASTODON_API_WRITES_SINCE: since }) as WorkerEnv;
const everyScope = "read write follow push";

test("Mastodon API: with changes on, an app that the owner approved posts and edits the profile", async () => {
  const env = writableEnv("2026-12-01T00:00:00Z");
  const page = async (scope: string, site: WorkerEnv) =>
    (await mastodonApprovalPage(mastodonCallback, "Ice Cubes", scope, site)).html;
  expect(await page(everyScope, env)).toContain("<strong>post, reply, follow, report, block accounts or whole servers, and change the profile</strong>");
  expect(await page("read", env)).toContain("It can't post or change anything.");
  expect(await page(everyScope, mastodonEnv)).toContain("It can't post or change anything.");

  const reader = await mastodonSignIn({}, "read", env);
  const token = await mastodonSignIn({}, everyScope, env);
  const change = (path: string, fields: Record<string, string>, bearer = token, method = "POST") =>
    mastodonFetch(path, { method, headers: { authorization: `Bearer ${bearer}` }, body: new URLSearchParams(fields) }, env);

  expect((await change("/api/v1/statuses", { status: "Hello from an app" }, reader)).status).toBe(403);
  const posted = await change("/api/v1/statuses", { status: "Hello from an app" });
  expect(posted.status, await posted.clone().text()).toBe(200);
  const outbox = await (await mastodonFetch("/users/site/outbox?page=1", { headers: { accept: "application/activity+json" } }, env)).text();
  expect(outbox).toContain("Hello from an app");

  const summary = async (site: WorkerEnv) => {
    const actor = await mastodonFetch("/users/site", { headers: { accept: "application/activity+json" } }, site);
    return (await actor.json() as { summary: string }).summary;
  };
  const before = await summary(env);
  expect((await change("/api/v1/accounts/update_credentials", { note: "Changed in an app" }, token, "PATCH")).status).toBe(200);
  expect(await summary(env)).toContain("Changed in an app");
  // With the setting off again, the site's own profile is back and nothing can post.
  expect(await summary(mastodonEnv)).toBe(before);
  expect((await mastodonForm("/api/v1/statuses", { status: "No" }, { authorization: `Bearer ${token}` })).status).toBe(404);
});

test("Mastodon API: an app quotes a post, and sets who can quote the owner's posts", async () => {
  const env = writableEnv("2026-12-01T00:00:00Z");
  const token = await mastodonSignIn({}, everyScope, env);
  type Post = { id: string; quote_approval: { automatic: string[] }; quote: { state: string; quoted_status: Post } | null };
  const call = async (method: string, path: string, body?: unknown) => {
    const response = await mastodonFetch(path, {
      method,
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      ...(body ? { body: JSON.stringify(body) } : {}),
    }, env);
    expect(response.status, `${method} ${path}`).toBe(200);
    return response.json();
  };
  const first = await call("POST", "/api/v1/statuses", { status: "Quote me" }) as Post;
  const second = await call("POST", "/api/v1/statuses", { status: "I do", quoted_status_id: first.id }) as Post;
  expect(second.quote).toMatchObject({ state: "accepted", quoted_status: { id: first.id } });
  expect((await call("GET", `/api/v1/statuses/${first.id}/quotes`) as Post[]).map(({ id }) => id)).toEqual([second.id]);
  expect(first.quote_approval.automatic).toEqual(["public"]);
  const closed = await call("PUT", `/api/v1/statuses/${first.id}/interaction_policy`, { quote_approval_policy: "nobody" }) as Post;
  expect(closed.quote_approval.automatic).toEqual([]);
});

test("Mastodon API: with changes on, an app sends a picture, and other forms stay small", async () => {
  const env = writableEnv("2026-12-01T00:00:00Z");
  const token = await mastodonSignIn({}, everyScope, env);
  // One red pixel.
  const png = Uint8Array.from(
    atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="),
    (character) => character.charCodeAt(0));
  const upload = (path: string, site: WorkerEnv, field = "file", method = "POST") => {
    const form = new FormData();
    form.set(field, new File([png], "red.png", { type: "image/png" }));
    // More than any other form may have.
    form.set("unused", "x".repeat(20_000));
    return mastodonFetch(path, { method, headers: { authorization: `Bearer ${token}` }, body: form }, site);
  };
  const uploaded = await upload("/api/v2/media", env);
  expect(uploaded.status, await uploaded.clone().text()).toBe(200);
  const { url } = await uploaded.json() as { url: string };
  const picture = await mastodonFetch(new URL(url).pathname, undefined, env);
  expect(picture.headers.get("content-type")).toBe("image/png");
  await picture.arrayBuffer();
  for (const path of ["/api/v1/accounts/update_credentials", "/api/v1/profile"]) {
    expect((await upload(path, env, "avatar", "PATCH")).status, path).toBe(200);
    expect((await upload(path, mastodonEnv, "avatar", "PATCH")).status, path).toBe(413);
  }
  expect((await upload("/api/v1/statuses", env)).status).toBe(413);
  expect((await upload("/api/v2/media", mastodonEnv)).status).toBe(413);
});

test("Mastodon API: an approval from while apps could only read doesn't become one for changes", async () => {
  const check = "/api/v1/accounts/verify_credentials";
  const approvedToRead = await mastodonSignIn({}, everyScope);
  const reader = await mastodonSignIn({}, "read");
  const unredeemed = await mastodonApproval({}, everyScope);
  expect((await readAs(approvedToRead, check)).status).toBe(200);

  // The owner turned the setting on before those approvals, and published after them.
  const env = writableEnv("2026-12-02T00:00:00Z");
  expect((await readAs(approvedToRead, check, env)).status).toBe(401);
  expect((await readAs(reader, check, env)).status).toBe(200);
  expect((await unredeemed()).status).toBe(400);

  // An approval after that stays, also in an isolate that has not seen the setting yet.
  const writer = await mastodonSignIn({}, everyScope, env);
  const anotherIsolate = { ...env, AUTH_DB: new Proxy(testEnv.AUTH_DB, {
    get: (db, name) => { const value = Reflect.get(db, name); return typeof value === "function" ? value.bind(db) : value; },
  }) } as WorkerEnv;
  expect((await readAs(writer, check, anotherIsolate)).status).toBe(200);
  // Off and on again: the setting has a new time.
  expect((await readAs(writer, check, writableEnv("2026-12-03T00:00:00Z"))).status).toBe(401);
});

const postAs = (token: string, env: WorkerEnv) =>
  mastodonForm("/api/v1/statuses", { status: "Hello" }, { authorization: `Bearer ${token}` }, env);

test("Mastodon API: an earlier setting that comes back doesn't turn a read-only approval into one for changes", async () => {
  const env = writableEnv("2026-12-04T00:00:00Z");
  expect((await postAs(await mastodonSignIn({}, everyScope, env), env)).status).toBe(200);

  // Changes are off, and the owner approves an app that asks for all access.
  const approvedToRead = await mastodonSignIn({}, everyScope);
  const reader = await mastodonSignIn({}, "read");
  // The owner goes back to the earlier version of the site.
  expect((await postAs(approvedToRead, env)).status).toBe(401);
  expect((await readAs(reader, "/api/v1/accounts/verify_credentials", env)).status).toBe(200);
  expect((await postAs(await mastodonSignIn({}, everyScope, env), env)).status).toBe(200);
});

test("Mastodon API: an approval counts only for what its page said", async () => {
  const writable = writableEnv("2026-12-05T00:00:00Z");
  for (const [before, after, says] of [
    [mastodonEnv, writable, "change the profile</strong>"],
    [writable, mastodonEnv, "It can't post or change anything."],
  ] as const) {
    // The publish comes while the page is open, or just after the owner approved the app.
    for (const consentEnv of [after, before]) {
      const { fields } = await mastodonApprovalPage(mastodonCallback, "Ice Cubes", everyScope, before);
      const approved = await approveMastodon(fields, undefined, consentEnv);
      const location = new URL(approved.headers.get("location")!);
      const again = await mastodonFetch(location.pathname + location.search, undefined, after);
      expect(again.status).toBe(200);
      const html = await again.text();
      expect(html).toContain(says);
      // The owner approves what the page says now.
      const next = new URL((await approveMastodon(extractHiddenFields(html), undefined, after)).headers.get("location")!);
      expect((await mastodonFetch(next.pathname + next.search, undefined, after)).status).toBe(302);
    }
  }
});

test("Mastodon API: a setting that is not a past time leaves the API read-only", async () => {
  for (const value of ["", "true", "2026-13-01T00:00:00Z", "2999-01-01T00:00:00Z"]) {
    const { html } = await mastodonApprovalPage(mastodonCallback, "Ice Cubes", everyScope, writableEnv(value));
    expect(html, value).toContain("It can't post or change anything.");
  }
});

test("Mastodon API: an app gets push notifications only with a usable key", async () => {
  const { x, y, d } = { x: "TxlOPVrcLOll3ZGWHihz77vkfFKxVsV7Ho6yDuX0FYM", y: "bGMp1HFSpRabVnMPlhkxoWUzEsBROXXmCBXauJ74tac", d: "aaLq1jTu0Pad9mZHYDb3FjNKCHkSEr7Jt5r-6GDg6KY" };
  const key = { kty: "EC", crv: "P-256", x, y, d };
  const vapid = async (secret: string | undefined) => {
    const instance = await mastodonFetch("/api/v2/instance", undefined, { ...mastodonEnv, WEB_PUSH_KEY: secret } as WorkerEnv);
    expect(instance.status).toBe(200);
    return (await instance.json() as { configuration: { vapid?: { public_key: string } } }).configuration.vapid?.public_key;
  };
  // The public half, as an uncompressed point.
  expect(await vapid(JSON.stringify(key))).toMatch(/^B[A-Za-z0-9_-]{86}=?$/);
  expect(await vapid(undefined)).toBeFalsy();
  const error = vi.spyOn(console, "error").mockImplementation(() => {});
  expect(await vapid("not a key")).toBeFalsy();
  expect(await vapid(JSON.stringify({ kty: "EC", crv: "P-256", x, y }))).toBeFalsy();
  expect(error).toHaveBeenCalledWith(expect.stringContaining("WEB_PUSH_KEY"));
  error.mockRestore();
});

test("ActivityPub: the actor and the owner's apps show when the account was made", async () => {
  const env = { ...mastodonEnv, AP_PUBLISHED: "2026-10-21T17:03:01Z" } as WorkerEnv;
  const published = async (site: WorkerEnv) => {
    const actor = await mastodonFetch("/users/site", { headers: { accept: "application/activity+json" } }, site);
    return (await actor.json() as { published?: string }).published;
  };
  expect(await published(env)).toBe("2026-10-21T17:03:01.000Z");
  expect(await published(mastodonEnv)).toBeUndefined();
  expect(await published({ ...env, AP_PUBLISHED: "soon" } as WorkerEnv)).toBeUndefined();
  const token = await mastodonSignIn();
  const account = await (await readAs(token, "/api/v1/accounts/verify_credentials", env)).json() as { created_at: string };
  expect(account.created_at).toContain("2026-10-21");
});

// --- Following or answering from another fediverse site ---------------------------------------

const interaction = `/authorize_interaction?uri=${encodeURIComponent("https://social.example/@bob")}`;
const signInToInteract = (fields: Record<string, string>, env = testEnv) => mastodonForm("/authorize_interaction/sign-in", fields, {}, env);

test("remote interaction: WebFinger names the page, only on a site where the owner can sign in", async () => {
  const templates = async (env: WorkerEnv) => {
    const answer = await mastodonFetch("/.well-known/webfinger?resource=acct:site@owner.example", undefined, env);
    const { links } = await answer.json() as { links: { rel: string; template?: string }[] };
    return links.filter((link) => link.template).map((link) => [link.rel, link.template]);
  };
  expect(await templates(testEnv)).toContainEqual(
    ["http://ostatus.org/schema/1.0/subscribe", "https://owner.example/authorize_interaction?uri={uri}"]);
  const noPassword: WorkerEnv = { ...testEnv, INDIEAUTH_OWNER_PASSWORD: "" };
  expect(await templates(noPassword)).toEqual([]);
  expect((await mastodonFetch(interaction, undefined, noPassword)).status).toBe(503);
  expect((await signInToInteract({}, noPassword)).status).toBe(503);
});

test("remote interaction: nothing is looked up or shown before the owner signs in", async () => {
  const lookup = vi.spyOn(globalThis, "fetch");
  const forged = `__Host-interaction=${Math.floor(Date.now() / 1000) + 600}.${"A".repeat(43)}`;
  for (const cookie of ["", forged]) {
    for (const method of ["GET", "POST"]) {
      const response = await mastodonFetch(interaction, { method, headers: { cookie } }, testEnv);
      expect(response.status).toBe(401);
      expect(await response.text()).toContain('name="password"');
    }
  }
  expect((await signInToInteract({ password: "wrong", query: "" })).headers.get("set-cookie")).toBeNull();
  expect(lookup).not.toHaveBeenCalled();
  lookup.mockRestore();
});

test("remote interaction: the owner signs in once, and a new password ends it", async () => {
  const page = await (await mastodonFetch(interaction, undefined, testEnv)).text();
  const signedIn = await signInToInteract({ ...extractHiddenFields(page), password: "correct horse battery staple" });
  expect(signedIn.status).toBe(303);
  expect(signedIn.headers.get("location")).toBe(`https://owner.example${interaction}`);
  const setCookie = signedIn.headers.get("set-cookie") ?? "";
  expect(setCookie).toMatch(/^__Host-interaction=[^;]+; Path=\/; Max-Age=86400; HttpOnly; Secure; SameSite=Lax$/);
  const cookie = setCookie.split(";")[0];

  const lookup = vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("no network in tests"));
  // Signed in: the page now looks the account up.
  expect((await mastodonFetch(interaction, { headers: { cookie } }, testEnv)).status).not.toBe(401);
  expect(lookup).toHaveBeenCalled();
  lookup.mockRestore();
  const changed = { ...testEnv, INDIEAUTH_OWNER_PASSWORD: "a new password" } as WorkerEnv;
  expect((await mastodonFetch(interaction, { headers: { cookie } }, changed)).status).toBe(401);
});

test("remote interaction: the sign-in goes back only to its own page", async () => {
  const response = await signInToInteract({ password: "correct horse battery staple", query: "//evil.example/?uri=x" });
  const location = new URL(response.headers.get("location")!);
  expect([location.origin, location.pathname]).toEqual(["https://owner.example", "/authorize_interaction"]);
});

test("microsub: 503 when MICROSUB_DB isn't bound", async () => {
  const { MICROSUB_DB: _unusedDB, ...envWithoutDB } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/microsub?action=channels"),
    envWithoutDB as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("microsub: 503 when MICROSUB_QUEUE isn't bound", async () => {
  const { MICROSUB_QUEUE: _unusedQueue, ...envWithoutQueue } = testEnv;
  const response = await worker.fetch(
    new Request("https://owner.example/microsub?action=channels"),
    envWithoutQueue as WorkerEnv,
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("microsub queue consumer: no-ops (does not throw) when unprovisioned", async () => {
  const { MICROSUB_DB: _unusedDB, ...envWithoutMicrosub } = testEnv;
  const emptyBatch = { queue: "site-microsub", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, envWithoutMicrosub as WorkerEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("microsub queue consumer: dispatches into @dwk/microsub's consumer without throwing when provisioned", async () => {
  // An empty batch exercises the real provisioned path without triggering any poll-fetch job —
  // same rationale as the WebSub queue-consumer test above.
  const emptyBatch = { queue: "site-microsub", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, testEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("microsub scheduled poller: no-ops (does not throw) when unprovisioned", async () => {
  const { MICROSUB_DB: _unusedDB, ...envWithoutMicrosub } = testEnv;
  const controller = { cron: "0 * * * *", scheduledTime: Date.now() } as unknown as Parameters<
    NonNullable<typeof worker.scheduled>
  >[0];
  await expect(
    worker.scheduled!(controller, envWithoutMicrosub as WorkerEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("microsub background work: SITE_URL with and without the slash gives the same `me` (#2667)", () => {
  for (const SITE_URL of ["https://owner.example", "https://owner.example/"]) {
    expect(microsubSite({ SITE_URL })).toEqual({ baseUrl: "https://owner.example", me: "https://owner.example/" });
  }
  for (const unusable of [undefined, "", "not a url"]) expect(microsubSite({ SITE_URL: unusable })).toBeNull();
});

test("microsub scheduled poller: does not throw when provisioned (no followed feeds to poll)", async () => {
  const controller = { cron: "0 * * * *", scheduledTime: Date.now() } as unknown as Parameters<
    NonNullable<typeof worker.scheduled>
  >[0];
  await expect(
    worker.scheduled!(controller, testEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("queue dispatch: an unrecognized queue name is a no-op, not misrouted to the webmention consumer", async () => {
  // Locks in the fail-safe default from worker.ts's queue() dispatcher: matching is positive
  // ("-webmention" / "-websub") rather than "webmention = doesn't end in -websub", so a queue
  // name belonging to neither feature is dropped rather than silently handled as webmention.
  const emptyBatch = { queue: "site-some-future-feature", messages: [] } as unknown as Parameters<
    NonNullable<typeof worker.queue>
  >[0];
  await expect(
    worker.queue!(emptyBatch, testEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

// --- Solid Pod + WebDAV (V-storage) ---------------------------------------------------------
// @dwk/solid-pod's LDP resource storage (Durable Object + R2) and its WebDAV façade over the
// same pod. Neither POD/BLOBS/WEBDAV_PEPPER/GC_DB is bound in vitest.config.ts's miniflare
// fixture (no site here provisions solid-pod), so the explicit `{ ...testEnv, X: undefined }`
// overrides below just make the unbound-ness an explicit assertion rather than an accident of
// the fixture — matching handleSolidOidc's 503 test above.

test("handleSolidPod: 503s when POD/BLOBS are unbound", async () => {
  const request = new Request("https://example.com/pod/");
  const response = await handleSolidPod(request, { ...testEnv, POD: undefined, BLOBS: undefined }, createExecutionContext());
  expect(response.status).toBe(503);
});

test("handleWebdav: 503s when WEBDAV_PEPPER is unbound", async () => {
  const request = new Request("https://example.com/dav/");
  const response = await handleWebdav(request, { ...testEnv, WEBDAV_PEPPER: undefined }, createExecutionContext());
  expect(response.status).toBe(503);
});

test("handleWebdavCredentials: 503s when WEBDAV_PEPPER is unbound", async () => {
  const request = new Request("https://example.com/dav-credentials", { method: "GET" });
  const response = await handleWebdavCredentials(request, { ...testEnv, WEBDAV_PEPPER: undefined }, createExecutionContext());
  expect(response.status).toBe(503);
});

test("handleWebdav: 503s when POD/BLOBS are unbound even with WEBDAV_PEPPER set", async () => {
  const request = new Request("https://example.com/dav/");
  const response = await handleWebdav(
    request,
    { ...testEnv, POD: undefined, BLOBS: undefined, WEBDAV_PEPPER: "pepper" },
    createExecutionContext(),
  );
  expect(response.status).toBe(503);
});

test("solid-pod GC scheduled: no-ops (does not throw) when GC_DB/BLOBS are unbound", async () => {
  // @dwk/solid-pod's createSolidPodGc throws when GC_DB (or BLOBS) is missing — its
  // SolidPodGcEnv requires both, unlike this Worker's optional WorkerEnv.GC_DB/BLOBS.
  // WorkerComposition.swift doesn't provision a GC_DB binding yet, so the "*/5 * * * *" cron
  // tick must degrade gracefully rather than crash every site with solid-pod active.
  const controller = { cron: "*/5 * * * *", scheduledTime: Date.now() } as unknown as Parameters<
    NonNullable<typeof worker.scheduled>
  >[0];
  await expect(
    worker.scheduled!(controller, { ...testEnv, BLOBS: undefined, GC_DB: undefined }, createExecutionContext()),
  ).resolves.toBeUndefined();
});

test("scheduled dispatch: \"*/5 * * * *\" routes to solid-pod GC, \"0 * * * *\" still routes to Microsub's poller", async () => {
  // Locks in the scheduled() dispatch extension: it must branch on controller.cron rather than
  // always calling Microsub's poller (the pre-existing behavior every "0 * * * *" tick still
  // needs). Neither solid-pod nor Microsub is provisioned in this fixture, so both branches
  // no-op — this test exercises the branch selection itself, not either handler's inner logic.
  const gcController = { cron: "*/5 * * * *", scheduledTime: Date.now() } as unknown as Parameters<
    NonNullable<typeof worker.scheduled>
  >[0];
  const microsubController = { cron: "0 * * * *", scheduledTime: Date.now() } as unknown as Parameters<
    NonNullable<typeof worker.scheduled>
  >[0];
  await expect(
    worker.scheduled!(gcController, { ...testEnv, BLOBS: undefined, GC_DB: undefined }, createExecutionContext()),
  ).resolves.toBeUndefined();
  await expect(
    worker.scheduled!(microsubController, testEnv, createExecutionContext()),
  ).resolves.toBeUndefined();
});

// activityPubConfig: AP_ACTOR_TYPE/AP_MODERATORS wiring (V-5.1b, #907). A plain mock env/request
// is enough — activityPubConfig is a pure, synchronous mapping that never touches the ACTOR
// Durable Object, so no real binding is needed.
function makeActivityPubEnv(overrides: Partial<WorkerEnv> = {}): WorkerEnv {
  return {
    ACTOR: {} as WorkerEnv["ACTOR"],
    AP_PRIVATE_KEY: "private-key",
    AP_PUBLIC_KEY: "public-key",
    ...overrides,
  } as WorkerEnv;
}

test("activityPubConfig: returns null when ActivityPub isn't fully provisioned", () => {
  const request = new Request("https://example.com/");
  expect(activityPubConfig(request, makeActivityPubEnv({ ACTOR: undefined }))).toBeNull();
  expect(activityPubConfig(request, makeActivityPubEnv({ AP_PRIVATE_KEY: undefined }))).toBeNull();
  expect(activityPubConfig(request, makeActivityPubEnv({ AP_PUBLIC_KEY: undefined }))).toBeNull();
});

test("activityPubConfig: defaults to a Person actor with no moderators when AP_ACTOR_TYPE is unset", () => {
  const request = new Request("https://example.com/");
  const config = activityPubConfig(request, makeActivityPubEnv());
  expect(config?.actor.type).toBeUndefined();
  expect(config?.moderators).toBeUndefined();
});

test("activityPubConfig: AP_ACTOR_TYPE=Group sets actor.type to Group", () => {
  const request = new Request("https://example.com/");
  const config = activityPubConfig(request, makeActivityPubEnv({ AP_ACTOR_TYPE: "Group" }));
  expect(config?.actor.type).toBe("Group");
});

test("activityPubConfig: a non-Group AP_ACTOR_TYPE value is treated as Person", () => {
  const request = new Request("https://example.com/");
  const config = activityPubConfig(request, makeActivityPubEnv({ AP_ACTOR_TYPE: "Person" }));
  expect(config?.actor.type).toBeUndefined();
});

test("activityPubConfig: splits AP_MODERATORS on commas into the moderators list for a Group actor", () => {
  const request = new Request("https://example.com/");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({
      AP_ACTOR_TYPE: "Group",
      AP_MODERATORS: "https://mod1.example/actor,https://mod2.example/actor",
    }),
  );
  expect(config?.moderators).toEqual(["https://mod1.example/actor", "https://mod2.example/actor"]);
});

test("activityPubConfig: AP_MODERATORS is ignored (undefined) for a Person actor", () => {
  const request = new Request("https://example.com/");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({ AP_MODERATORS: "https://mod1.example/actor" }),
  );
  expect(config?.moderators).toBeUndefined();
});

// activityPubConfig: AP_ICON → actor.icon (#1771). The var is either an absolute URL or a
// root-relative path; both resolve against the request origin so the served avatar always
// points at the host the actor is being fetched from.
test("activityPubConfig: a root-relative AP_ICON resolves against the request origin", () => {
  const request = new Request("https://example.com/users/site");
  const config = activityPubConfig(request, makeActivityPubEnv({ AP_ICON: "/apple-touch-icon.png" }));
  expect(config?.actor.icon).toBe("https://example.com/apple-touch-icon.png");
});

test("activityPubConfig: an absolute https AP_ICON is passed through unchanged", () => {
  const request = new Request("https://example.com/users/site");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({ AP_ICON: "https://cdn.example/avatars/me.jpg" }),
  );
  expect(config?.actor.icon).toBe("https://cdn.example/avatars/me.jpg");
});

test("activityPubConfig: actor.icon is undefined when AP_ICON is unset or blank", () => {
  const request = new Request("https://example.com/users/site");
  expect(activityPubConfig(request, makeActivityPubEnv())?.actor.icon).toBeUndefined();
  expect(activityPubConfig(request, makeActivityPubEnv({ AP_ICON: "   " }))?.actor.icon).toBeUndefined();
});

test("activityPubConfig: a non-http(s) or unparseable AP_ICON is dropped rather than federated", () => {
  const request = new Request("https://example.com/users/site");
  // `.site-config` is hand-editable, so a stray value must degrade to "no avatar", never to a
  // `javascript:`/`data:` IRI in a document every peer fetches.
  expect(
    activityPubConfig(request, makeActivityPubEnv({ AP_ICON: "javascript:alert(1)" }))?.actor.icon,
  ).toBeUndefined();
  expect(
    activityPubConfig(request, makeActivityPubEnv({ AP_ICON: "data:image/png;base64,AAAA" }))?.actor.icon,
  ).toBeUndefined();
  expect(
    activityPubConfig(request, makeActivityPubEnv({ AP_ICON: "http://[not a url" }))?.actor.icon,
  ).toBeUndefined();
});

// activityPubConfig: AP_ALSO_KNOWN_AS → actor.alsoKnownAs (#2568).
test("activityPubConfig: splits AP_ALSO_KNOWN_AS into actor.alsoKnownAs, keeping each IRI as written", () => {
  const request = new Request("https://example.com/users/site");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({
      AP_ALSO_KNOWN_AS: "https://mastodon.social/users/Alice, https://old.example/users/josé,https://mastodon.social/users/Alice",
    }),
  );
  expect(config?.actor.alsoKnownAs).toEqual([
    "https://mastodon.social/users/Alice",
    "https://old.example/users/josé",
  ]);
});

test("activityPubConfig: drops AP_ALSO_KNOWN_AS entries that are not http(s) URLs", () => {
  const request = new Request("https://example.com/users/site");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({
      AP_ALSO_KNOWN_AS: "@alice@mastodon.social,javascript:alert(1),,https://[bad,https://mastodon.social/users/alice",
    }),
  );
  expect(config?.actor.alsoKnownAs).toEqual(["https://mastodon.social/users/alice"]);
});

test("activityPubConfig: actor.alsoKnownAs is undefined when AP_ALSO_KNOWN_AS is unset or has no usable entry", () => {
  const request = new Request("https://example.com/users/site");
  expect(activityPubConfig(request, makeActivityPubEnv())?.actor.alsoKnownAs).toBeUndefined();
  for (const value of ["", " , ", "@alice@mastodon.social"]) {
    expect(
      activityPubConfig(request, makeActivityPubEnv({ AP_ALSO_KNOWN_AS: value }))?.actor.alsoKnownAs,
    ).toBeUndefined();
  }
});

// activityPubConfig: AP_PROFILE → actor.summary, actor.image and actor.fields (#2671).
test("activityPubConfig: AP_PROFILE gives the actor its bio, banner and links", () => {
  const request = new Request("https://example.com/users/site");
  const config = activityPubConfig(
    request,
    makeActivityPubEnv({
      AP_PROFILE: JSON.stringify({
        summary: "Bikes & <b>bread</b>.\nIn San Jose.\n\nThey/them",
        image: "/fediverse-banner.jpg",
        fields: [{ name: "Website", value: "https://example.com" }, { name: " Radio ", value: " N1ABC " }],
      }),
    }),
  );
  expect(config?.actor.summary).toBe(
    "<p>Bikes &amp; &lt;b&gt;bread&lt;/b&gt;.<br>In San Jose.</p><p>They/them</p>",
  );
  expect(config?.actor.image).toBe("https://example.com/fediverse-banner.jpg");
  expect(config?.actor.fields).toEqual([
    { name: "Website", value: "https://example.com" },
    { name: "Radio", value: "N1ABC" },
  ]);
});

test("activityPubConfig: without a usable AP_PROFILE the actor keeps the one-line bio", () => {
  const request = new Request("https://example.com/users/site");
  for (const value of [undefined, "", "{", "null", "7", "[]", '{"summary":"  ","image":3,"fields":"x"}']) {
    const actor = activityPubConfig(request, makeActivityPubEnv({ AP_PROFILE: value }))?.actor;
    expect(actor?.summary).toBe("Posts from example.com");
    expect(actor?.image).toBeUndefined();
    expect(actor?.fields).toBeUndefined();
  }
});

test("activityPubConfig: leaves out the parts of AP_PROFILE that @dwk/activitypub would throw on", () => {
  const request = new Request("https://example.com/users/site");
  const profile = (value: unknown) =>
    activityPubConfig(request, makeActivityPubEnv({ AP_PROFILE: JSON.stringify(value) }))?.actor;
  expect(profile({ image: "javascript:alert(1)" })?.image).toBeUndefined();
  expect(profile({ image: "https://me:secret@example.com/a.jpg" })?.image).toBeUndefined();
  const actor = profile({
    summary: "Still here",
    fields: [null, "x", { name: "", value: "a" }, { name: "b" }, { name: "c", value: "https://me:secret@example.com" }],
  });
  expect(actor?.fields).toBeUndefined();
  expect(actor?.summary).toBe("<p>Still here</p>");
});

// --- Worker read gate (#1568) ------------------------------------------------------------

async function sessionCookieFor(me: string): Promise<string> {
  const token = await createReaderSessionToken(normalizeReaderIdentity(me), testEnv.TOKEN_SIGNING_KEY);
  return `${READER_SESSION_COOKIE}=${token}`;
}

/** Minimal stub satisfying `Fetcher`, since the vitest miniflare env has no real ASSETS binding. */
function assetsAlways404(): WorkerEnv["ASSETS"] {
  return { fetch: async () => new Response("Not Found", { status: 404 }) } as unknown as WorkerEnv["ASSETS"];
}

test("contacts/signin: renders the sign-in form with no me", async () => {
  const response = await fetchWorker(new Request("https://owner.example/contacts/signin"));
  expect(response.status).toBe(200);
  expect(await response.text()).toContain('name="me"');
});

test("contacts/signin: discovers the endpoint and redirects with a signed state", async () => {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = (async () =>
    new Response(
      '<html><head><link rel="authorization_endpoint" href="https://alice.example/auth"></head></html>',
      { headers: { "content-type": "text/html" } },
    )) as unknown as typeof fetch;
  try {
    const response = await fetchWorker(
      new Request("https://owner.example/contacts/signin?me=https://alice.example/"),
    );
    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toContain("https://alice.example/auth");
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("contacts/callback: verifies identity, checks the allowlist, and starts a session", async () => {
  const { createSigninState } = await import("./reader-session.ts");
  const state = await createSigninState(
    {
      me: "https://alice.example/",
      redirectTo: "/notes/hello",
      authorizationEndpoint: "https://alice.example/auth",
      verifier: "v",
    },
    testEnv.TOKEN_SIGNING_KEY,
  );
  const originalFetch = globalThis.fetch;
  globalThis.fetch = (async () =>
    new Response(JSON.stringify({ me: "https://alice.example/" }), {
      headers: { "content-type": "application/json" },
    })) as unknown as typeof fetch;
  try {
    await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["alice.example"]));
    const response = await fetchWorker(
      new Request(`https://owner.example/contacts/callback?code=abc&state=${encodeURIComponent(state)}`),
    );
    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toBe("/notes/hello");
    expect(response.headers.get("set-cookie")).toContain(READER_SESSION_COOKIE);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("contacts/feed: 403 without a session, 200 listing only contacts-visibility posts with one", async () => {
  const unauthorized = await fetchWorker(new Request("https://owner.example/contacts/feed"));
  expect(unauthorized.status).toBe(403);

  const store = createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! });
  await store.insertPost({
    url: "https://owner.example/notes/gate-feed-restricted",
    type: "h-entry",
    properties: { name: ["Gate Feed Restricted"], visibility: ["contacts"] },
    now: 1_000,
  });
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["alice.example"]));
  const cookie = await sessionCookieFor("https://alice.example/");
  const authorized = await fetchWorker(
    new Request("https://owner.example/contacts/feed", { headers: { Cookie: cookie } }),
  );
  expect(authorized.status).toBe(200);
  expect(await authorized.text()).toContain("Gate Feed Restricted");

  // The same cookie stops working as soon as the contact is off the list (#2637).
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["bob.example"]));
  const removed = await fetchWorker(
    new Request("https://owner.example/contacts/feed", { headers: { Cookie: cookie } }),
  );
  expect(removed.status).toBe(403);
  expect(await removed.text()).not.toContain("Gate Feed Restricted");
});

test("a contact's reader code redeemed at the owner's /token opens none of the owner's endpoints", async () => {
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["alice.example"]));
  const verifier = `reader-cross-redeem-${crypto.randomUUID()}-with-more-than-forty-three-characters`;
  const client = { client_id: "https://alice.example/app", redirect_uri: "https://alice.example/callback" };
  const authorize = new URL("https://owner.example/contacts/authorize");
  authorize.search = new URLSearchParams({
    ...client,
    response_type: "code",
    state: "s",
    // Asks for the owner's scopes too: only `read` may come back.
    scope: "read create update delete media follow channels",
    code_challenge: await pkceChallenge(verifier),
    code_challenge_method: "S256",
  }).toString();
  const headers = { Cookie: await sessionCookieFor("https://alice.example/") };
  const consent = await (await fetchWorker(new Request(authorize, { headers }))).text();
  const allow = /<a class="button" href="([^"]+)">Allow/.exec(consent)![1]!.replace(/&amp;/g, "&");
  const approval = await fetchWorker(new Request(new URL(allow, authorize), { headers }));
  const code = new URL(approval.headers.get("location")!).searchParams.get("code")!;

  const keyPair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const tokenURL = "https://owner.example/token";
  const redeemed = await fetchWorker(new Request(tokenURL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", DPoP: await dpopProof(tokenURL, "POST", keyPair) },
    body: new URLSearchParams({ grant_type: "authorization_code", code, code_verifier: verifier, ...client }),
  }));
  const issued = await redeemed.json() as { access_token: string; scope: string; me: string };
  expect(issued.scope).toBe("read");
  expect(issued.me).toBe("https://alice.example/");

  for (const [path, method] of [["/microsub", "GET"], ["/micropub", "GET"], ["/mcp", "POST"]] as const) {
    const url = `https://owner.example${path}`;
    const response = await fetchWorker(new Request(`${url}${method === "GET" ? "?action=channels&q=config" : ""}`, {
      method,
      headers: {
        Authorization: `DPoP ${issued.access_token}`,
        DPoP: await dpopProof(url, method, keyPair, issued.access_token),
        "content-type": "application/json",
      },
      ...(method === "POST" ? { body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }) } : {}),
    }));
    expect([401, 403, 404], path).toContain(response.status);
  }
  const { introspectMcpToken } = await import("./mcp-owner-auth.ts");
  expect(await introspectMcpToken(issued.access_token, testEnv, "https://owner.example")).toBeNull();
});

test("the owner's consent page lets the approval return to the client in browsers that check redirects", async () => {
  const authorize = new URL("https://owner.example/authorize");
  authorize.search = new URLSearchParams({
    client_id: "https://friend.example/",
    redirect_uri: "https://friend.example/contacts/callback",
    response_type: "code",
    state: "s",
    code_challenge: await pkceChallenge("a-verifier-with-more-than-forty-three-characters-in-it"),
    code_challenge_method: "S256",
  }).toString();
  const response = await fetchWorker(new Request(authorize));
  expect(response.headers.get("content-security-policy")).toContain("form-action 'self' https://friend.example;");
});

test("gated permalink fallback: unrelated 404s are untouched, plausible post URLs are gated", async () => {
  const assetsEnv = { ...testEnv, ASSETS: assetsAlways404() };

  // Not shaped like a post permalink — the gate never engages, plain 404 exactly as before #1568.
  const unrelated = await worker.fetch(
    new Request("https://owner.example/styles.css"),
    assetsEnv,
    createExecutionContext(),
  );
  expect(unrelated.status).toBe(404);

  // Plausible post URL, no session — uniform 403, not a leak-revealing 404.
  const noSession = await worker.fetch(
    new Request("https://owner.example/notes/some-slug"),
    assetsEnv,
    createExecutionContext(),
  );
  expect(noSession.status).toBe(403);

  // Authorized session, but no such post — falls back to the plain 404 (safe: only a verified,
  // allowlisted contact ever reaches this branch).
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["alice.example"]));
  const cookie = await sessionCookieFor("https://alice.example/");
  const authorizedNoPost = await worker.fetch(
    new Request("https://owner.example/notes/does-not-exist-either", { headers: { Cookie: cookie } }),
    assetsEnv,
    createExecutionContext(),
  );
  expect(authorizedNoPost.status).toBe(404);

  // Authorized session, real restricted post — renders it.
  const store = createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! });
  await store.insertPost({
    url: "https://owner.example/notes/gate-permalink-restricted",
    type: "h-entry",
    properties: { name: ["Gate Permalink Restricted"], visibility: ["contacts"] },
    now: 1_000,
  });
  const rendered = await worker.fetch(
    new Request("https://owner.example/notes/gate-permalink-restricted", { headers: { Cookie: cookie } }),
    assetsEnv,
    createExecutionContext(),
  );
  expect(rendered.status).toBe(200);
  expect(await rendered.text()).toContain("Gate Permalink Restricted");

  // Removed contact, same cookie — the uniform 403, for a real post and a missing one alike (#2637).
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify([]));
  for (const slug of ["gate-permalink-restricted", "does-not-exist-either"]) {
    const removed = await worker.fetch(
      new Request(`https://owner.example/notes/${slug}`, { headers: { Cookie: cookie } }),
      assetsEnv,
      createExecutionContext(),
    );
    expect(removed.status, slug).toBe(403);
  }
});

test("read gate: a post from before the site got its domain is at the same path on the domain (#2688)", async () => {
  const store = createMicropubStore({ MICROPUB_DB: testEnv.MICROPUB_DB! });
  const insert = (url: string, name: string, now: number) => store.insertPost({
    url, type: "h-entry", properties: { name: [name], visibility: ["contacts"] }, now,
  });
  await insert("https://my-site.me.workers.dev/notes/moved-post", "Made on workers.dev", 2_000);
  await insert("https://my-site.me.workers.dev/notes/reused-path", "The older one", 2_000);
  await insert("https://owner.example/notes/reused-path", "The newer one", 3_000);
  await testEnv.SOCIAL_KV!.put("contacts:allowlist", JSON.stringify(["alice.example"]));
  const headers = { Cookie: await sessionCookieFor("https://alice.example/") };
  const read = (path: string, init: RequestInit = { headers }) => worker.fetch(
    new Request(`https://owner.example${path}`, init),
    { ...testEnv, ASSETS: assetsAlways404() },
    createExecutionContext(),
  );

  const moved = await read("/notes/moved-post");
  expect(moved.status).toBe(200);
  const page = await moved.text();
  expect(page).toContain("Made on workers.dev");
  expect(page).toContain('class="u-url" href="https://owner.example/notes/moved-post"');
  expect(await (await read("/notes/reused-path")).text()).toContain("The newer one");
  expect((await read("/notes/moved")).status).toBe(404);
  expect((await read("/notes/moved-post", {})).status).toBe(403);

  const feed = await (await read("/contacts/feed")).text();
  expect(feed).toContain('href="https://owner.example/notes/moved-post"');
  expect(feed).not.toContain("workers.dev/notes");

  // A deleted post stays deleted, also when an older one has its path.
  await store.setDeleted("https://owner.example/notes/reused-path", true, 4_000);
  expect((await read("/notes/reused-path")).status).toBe(404);
});

// --- MCP server endpoint (#1576) ----------------------------------------------------------

test("handleMcp: 404 when experimental.mcp is disabled", async () => {
  const handleMcp = createHandleMcp({ enabled: false, feedPaths: [] });
  const kv = makeFakeKV();
  const request = new Request("https://example.com/mcp", { method: "POST" });
  const response = await handleMcp(request, { ...testEnv, SOCIAL_KV: kv }, createExecutionContext());
  expect(response.status).toBe(404);
});

/** A JSON-RPC `tools/call` POST to `/mcp` — the only shape the rate limiter meters. `baseUrl`
 *  defaults to the read-only tools' fixture origin; owner-tool tests pass `https://owner.example`
 *  to match the origin `mintAccessToken`'s issued tokens are scoped to. */
function mcpToolCallRequest(
  name: string,
  args: Record<string, unknown> = {},
  extraHeaders: Record<string, string> = {},
  baseUrl = "https://example.com",
): Request {
  return new Request(`${baseUrl}/mcp`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
      ...extraHeaders,
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
  });
}

test("handleMcp: 429 when the rate limit is exceeded", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const kv = makeFakeKV();
  const env = { ...testEnv, SOCIAL_KV: kv, ASSETS: makeFakeAssets({}) };
  const ip = "203.0.113.7";
  for (let i = 0; i < 60; i++) {
    const response = await handleMcp(
      mcpToolCallRequest("list_feeds", {}, { "CF-Connecting-IP": ip }),
      env,
      createExecutionContext(),
    );
    expect(response.status).not.toBe(429);
  }
  const limited = await handleMcp(
    mcpToolCallRequest("list_feeds", {}, { "CF-Connecting-IP": ip }),
    env,
    createExecutionContext(),
  );
  expect(limited.status).toBe(429);
});

test("handleMcp: non-tool-call traffic costs no KV write and is never rate-limited", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const kv = makeFakeKV();
  const env = { ...testEnv, SOCIAL_KV: kv, ASSETS: makeFakeAssets({}) };
  const ip = "203.0.113.8";

  // A bare GET (what worker.ts mirrors HEAD into) and a tools/list handshake, well past the
  // 60/window threshold — neither may increment the mcp-tool-call: counter.
  for (let i = 0; i < 70; i++) {
    await handleMcp(
      new Request("https://example.com/mcp", { method: "GET", headers: { "CF-Connecting-IP": ip } }),
      env,
      createExecutionContext(),
    );
    await handleMcp(
      new Request("https://example.com/mcp", {
        method: "POST",
        headers: {
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
          "CF-Connecting-IP": ip,
        },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
      }),
      env,
      createExecutionContext(),
    );
  }
  expect([...kv.store.keys()].filter((k) => k.startsWith("mcp-tool-call:"))).toEqual([]);

  // …and a real tool call from the same IP still goes through, because nothing was counted.
  const toolCall = await handleMcp(
    mcpToolCallRequest("list_feeds", {}, { "CF-Connecting-IP": ip }),
    env,
    createExecutionContext(),
  );
  expect(toolCall.status).toBe(200);
});

test("isMcpToolCallRequest: only a JSON-RPC tools/call POST counts", async () => {
  expect(await isMcpToolCallRequest(mcpToolCallRequest("list_feeds"))).toBe(true);
  expect(await isMcpToolCallRequest(new Request("https://example.com/mcp", { method: "GET" }))).toBe(false);
  expect(
    await isMcpToolCallRequest(
      new Request("https://example.com/mcp", {
        method: "POST",
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
      }),
    ),
  ).toBe(false);
  expect(
    await isMcpToolCallRequest(new Request("https://example.com/mcp", { method: "POST", body: "not json" })),
  ).toBe(false);
  // A JSON-RPC batch counts when any member is a tools/call.
  expect(
    await isMcpToolCallRequest(
      new Request("https://example.com/mcp", {
        method: "POST",
        body: JSON.stringify([
          { jsonrpc: "2.0", id: 1, method: "tools/list" },
          { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "list_feeds" } },
        ]),
      }),
    ),
  ).toBe(true);
});

test("isMcpRateLimited: a failing KV write fails closed rather than throwing", async () => {
  const throwingKV = {
    async get() {
      return null;
    },
    async put() {
      throw new Error("KV PUT failed: 429 daily write quota exceeded");
    },
  } as unknown as WorkerEnv["SOCIAL_KV"];
  const limited = await isMcpRateLimited(
    new Request("https://example.com/mcp", { method: "POST" }),
    { ...testEnv, SOCIAL_KV: throwingKV },
  );
  expect(limited).toBe(true);
});

test("isMcpRateLimited: fails closed (rate-limited) when SOCIAL_KV is unbound", async () => {
  const request = new Request("https://example.com/mcp");
  const limited = await isMcpRateLimited(request, { ...testEnv, SOCIAL_KV: undefined });
  expect(limited).toBe(true);
});

test("mcpRateLimitKey: distinct IPs produce distinct keys with the mcp-tool-call: prefix", async () => {
  const a = await mcpRateLimitKey(new Request("https://example.com/mcp", { headers: { "CF-Connecting-IP": "1.1.1.1" } }));
  const b = await mcpRateLimitKey(new Request("https://example.com/mcp", { headers: { "CF-Connecting-IP": "2.2.2.2" } }));
  expect(a).not.toBe(b);
  expect(a.startsWith("mcp-tool-call:")).toBe(true);
});

/**
 * `@dwk/mcp`'s `createMcp` (#1578) answers every JSON-RPC POST with a plain `application/json`
 * body — no SSE framing, unlike phase 1's Cloudflare-`agents`-backed engine this replaced. Parses
 * both a success (`result`) and an error (`error`, e.g. `InsufficientScope`) response.
 */
function parseJsonRpcResult(body: string): {
  result?: { tools?: Array<{ name: string }>; content?: Array<{ type: string; text: string }> };
  error?: { code: number; message: string };
} {
  return JSON.parse(body);
}

/** Drives one `tools/call` all the way through the real dispatcher and returns the joined text of
 *  the tool's `content` blocks — the real integration path `tools/list` alone never exercises. */
async function callMcpTool(
  handleMcp: ReturnType<typeof createHandleMcp>,
  env: WorkerEnv,
  name: string,
  args: Record<string, unknown> = {},
): Promise<string> {
  const response = await handleMcp(mcpToolCallRequest(name, args), env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  return (body.result?.content ?? []).map((c) => c.text).join("\n");
}

test("handleMcp: enabled with a bound ASSETS responds to a tools/list JSON-RPC request", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml", "/atom.xml"] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const request = new Request("https://example.com/mcp", {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json, text/event-stream" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
  });
  const response = await handleMcp(request, env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  const names = (body.result?.tools ?? []).map((t) => t.name);
  expect(names).toEqual(expect.arrayContaining(["search_posts", "fetch_page_content", "list_feeds"]));
});

test("handleMcp: tools/list omits owner tools when Micropub isn't provisioned", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: [] };
  const handleMcp = createHandleMcp(config);
  const { MICROPUB_DB: _unusedDB, MEDIA: _unusedMedia, ...envWithoutMicropub } = testEnv;
  const env = { ...envWithoutMicropub, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const request = new Request("https://example.com/mcp", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
  });
  const response = await handleMcp(request, env as WorkerEnv, createExecutionContext());
  const body = parseJsonRpcResult(await response.text());
  const names = (body.result?.tools ?? []).map((t) => t.name);
  expect(names).toEqual(["search_posts", "fetch_page_content", "list_feeds"]);
});

test("handleMcp: micropub_publish with no bearer token at all is rejected as insufficient scope", async () => {
  // No token means zero granted scopes (`optionalDpopAuthenticator`), not a 401 — matching
  // `ToolRegistry`'s "scope check, never a perimeter check" design: an anonymous call and a
  // present-but-wrong-scope call are indistinguishable from the registry's point of view, both
  // rejected the same way tools/call. Only a *present-but-invalid* token gets a real 401 (see
  // the replay test below).
  const config: McpConfigArtifact = { enabled: true, feedPaths: [] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const request = mcpToolCallRequest(
    "micropub_publish",
    { type: "h-entry", properties: { content: ["hi"] } },
    {},
    "https://owner.example",
  );
  const response = await handleMcp(request, env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  expect(body.error?.message).toContain('requires the "create" scope');
});

test("handleMcp: micropub_publish rejects a token without the create scope", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: [] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const { token, keyPair } = await mintAccessToken("read");
  const url = "https://owner.example/mcp";
  const request = new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name: "micropub_publish", arguments: { type: "h-entry", properties: { content: ["hi"] } } },
    }),
  });
  const response = await handleMcp(request, env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  expect(body.error?.message).toContain('requires the "create" scope');
});

test("handleMcp: micropub_publish with a valid create-scoped token publishes a post", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: [] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/mcp";
  const request = new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {
        name: "micropub_publish",
        arguments: { type: ["h-entry"], properties: { content: ["Published from an MCP client"] } },
      },
    }),
  });
  const response = await handleMcp(request, env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  expect(body.error).toBeUndefined();
  const text = (body.result?.content ?? []).map((c) => c.text).join("\n");
  expect(text).toContain("https://owner.example/notes/");
});

test("handleMcp: a replayed DPoP proof is rejected on a second /mcp call", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: [] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const { token, keyPair } = await mintAccessToken("create");
  const url = "https://owner.example/mcp";
  const proof = await dpopProof(url, "POST", keyPair, token);
  const makeRequest = () =>
    new Request(url, {
      method: "POST",
      headers: { "content-type": "application/json", authorization: `DPoP ${token}`, DPoP: proof },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
    });
  const first = await handleMcp(makeRequest(), env, createExecutionContext());
  expect(first.status).toBe(200);
  const second = await handleMcp(makeRequest(), env, createExecutionContext());
  expect(second.status).toBe(401);
});

/** Calls `micropub_media_upload` as a tool that has the `media` scope. */
async function uploadMedia(content: string, contentType: string) {
  const handleMcp = createHandleMcp({ enabled: true, feedPaths: [] });
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const { token, keyPair } = await mintAccessToken("media");
  const url = "https://owner.example/mcp";
  const request = new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `DPoP ${token}`,
      DPoP: await dpopProof(url, "POST", keyPair, token),
    },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name: "micropub_media_upload", arguments: { contentBase64: btoa(content), contentType } },
    }),
  });
  const response = await handleMcp(request, env, createExecutionContext());
  expect(response.status).toBe(200);
  const body = parseJsonRpcResult(await response.text());
  expect(body.error).toBeUndefined();
  return body.result as {
    isError?: boolean;
    content: { type: string; text?: string; name?: string; mimeType?: string }[];
  };
}

test("handleMcp: micropub_media_upload with a valid media-scoped token stores the file", async () => {
  const result = await uploadMedia("\xff\xd8\xff\xe0 picture", "image/jpeg");
  expect(result.isError).toBeFalsy();
  const { name, mimeType } = result.content[0];
  expect(name).toMatch(/\.jpg$/);
  expect(mimeType).toBe("image/jpeg");
  expect((await testEnv.MEDIA!.head(name!))?.httpMetadata?.contentType).toBe("image/jpeg");
});

test("micropub_media_upload: saves a picture as what it is, not as what the tool says", async () => {
  const result = await uploadMedia("\x89PNG\r\n\x1a\n picture", "image/jpeg");
  const { name, mimeType } = result.content[0];
  expect(name).toMatch(/\.png$/);
  expect(mimeType).toBe("image/png");
  expect((await testEnv.MEDIA!.head(name!))?.httpMetadata?.contentType).toBe("image/png");
});

test("micropub_media_upload: refuses a file that is no media, and saves nothing", async () => {
  const before = (await testEnv.MEDIA!.list()).objects.length;
  const result = await uploadMedia("<!doctype html><script>alert(1)</script>", "image/png");
  expect(result.isError).toBe(true);
  expect(result.content[0].text).toContain("This file isn't image/png");
  expect(result.content[0].text).toContain("Nothing was saved");
  expect((await testEnv.MEDIA!.list()).objects.length).toBe(before);
});

test("tools/call fetch_page_content: serves the .md mirror when one exists", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const env = {
    ...testEnv,
    SOCIAL_KV: makeFakeKV(),
    ASSETS: makeFakeAssets({
      "/blog/welcome-to-your-blog.md": { status: 200, body: "---\ntitle: \"Welcome\"\n---\n\nMirror body text." },
      // The HTML fallback must NOT win when the .md mirror is present.
      "/blog/welcome-to-your-blog": { status: 200, body: "<html><body><p>HTML fallback</p></body></html>" },
    }),
  };
  // Trailing slash normalization is part of the same path this exercises.
  const text = await callMcpTool(handleMcp, env, "fetch_page_content", { path: "/blog/welcome-to-your-blog/" });
  expect(text).toContain("Mirror body text.");
  expect(text).not.toContain("HTML fallback");
});

test("tools/call fetch_page_content: falls back to plain text from the built HTML page", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const env = {
    ...testEnv,
    SOCIAL_KV: makeFakeKV(),
    ASSETS: makeFakeAssets({ "/about": { status: 200, body: "<html><body><h1>About</h1><p>Hello there.</p></body></html>" } }),
  };
  const text = await callMcpTool(handleMcp, env, "fetch_page_content", { path: "/about" });
  expect(text).toContain("Hello there.");
  expect(text).not.toContain("<p>");
});

test("tools/call fetch_page_content: returns the Not found shape for an unknown path", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const text = await callMcpTool(handleMcp, env, "fetch_page_content", { path: "/nope" });
  expect(text).toBe("Not found: /nope");
});

test("tools/call search_posts: returns a blog hit from the built search index", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  // The exact shape src/pages/[index].json.ts emits — a blog entry included, which is
  // what the endpoint's ENTRY_COLLECTIONS-only iteration used to make impossible (#1576 review).
  const index = [
    {
      title: "Welcome to your blog",
      url: "/blog/welcome-to-your-blog",
      excerpt: "This is your blog's first post.",
      collection: "blog",
      tags: [],
      date: "2026-01-01T00:00:00.000Z",
    },
  ];
  const env = {
    ...testEnv,
    SOCIAL_KV: makeFakeKV(),
    ASSETS: makeFakeAssets({ "/mcp-search-index.json": { status: 200, body: JSON.stringify(index) } }),
  };
  const text = await callMcpTool(handleMcp, env, "search_posts", { query: "welcome" });
  expect(text).toContain("Welcome to your blog");
  expect(text).toContain("/blog/welcome-to-your-blog");
});

test("tools/call search_posts: reports no results rather than throwing on an unparseable index", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  // With the feature off, a site made with an older template ships a 0-byte mcp-search-index.json
  // with a 200 status.
  const env = {
    ...testEnv,
    SOCIAL_KV: makeFakeKV(),
    ASSETS: makeFakeAssets({ "/mcp-search-index.json": { status: 200, body: "" } }),
  };
  const text = await callMcpTool(handleMcp, env, "search_posts", { query: "welcome" });
  expect(text).toBe('No results for "welcome".');
});

test("tools/call list_feeds: returns the build-time feed path list", async () => {
  const config: McpConfigArtifact = { enabled: true, feedPaths: ["/rss.xml", "/blog/rss.xml"] };
  const handleMcp = createHandleMcp(config);
  const env = { ...testEnv, SOCIAL_KV: makeFakeKV(), ASSETS: makeFakeAssets({}) };
  const text = await callMcpTool(handleMcp, env, "list_feeds");
  expect(text).toContain("/rss.xml");
  expect(text).toContain("/blog/rss.xml");
});

// --- Syndicating a post published outside the build (#2168) ----------------------------------
// An EmDash article goes live in EmDash, not through Publish Site, so its Worker sends it out.

const emdashArticle: PublishedPost = {
  url: "https://owner.example/articles/council-vote/",
  type: "Article",
  name: "Council approves budget",
  summary: "The vote was 5–2.",
  // Only links to the site itself: nothing here may reach the network.
  contentHtml: '<p>The council voted 5–2. <a href="/articles/earlier/">Earlier</a>.</p>',
  published: "2026-10-27T09:00:00.000Z",
};

test("syndication: a published article reaches followers through the outbox, and the hub is told", async () => {
  const ctx = createExecutionContext();
  const outcome = await syndicatePublishedPost(emdashArticle, testEnv, ctx, { origin: "https://owner.example", federation: { kind: "create", objectId: newPostObjectIri("https://owner.example", testEnv) } });
  await waitOnExecutionContext(ctx);
  expect(outcome).toMatchObject({ activityPub: "published", webmentions: { targets: 0, delivered: 0 }, websub: "notified" });

  const page = await fetchWorker(new Request("https://owner.example/users/site/outbox?page=1"));
  const items = (await page.json() as { orderedItems?: Array<{ object?: { type?: string; name?: string; url?: string; published?: string } }> }).orderedItems ?? [];
  const article = items.find((item) => item.object?.name === "Council approves budget")?.object;
  expect(article?.type).toBe("Article");
  // The article's own URL, with the site's Fediverse UTM tags if it has any.
  expect(article?.url?.startsWith(emdashArticle.url)).toBe(true);
  expect(article?.published).toBe("2026-10-27T09:00:00.000Z");
});

test("syndication: an article already federated isn't posted again; a site without ActivityPub skips it", async () => {
  const skipped = await syndicatePublishedPost(emdashArticle, testEnv, createExecutionContext(), { origin: "https://owner.example", federation: null });
  expect(skipped.activityPub).toBe("skipped");

  const { AP_PUBLISH_TOKEN: _token, ...withoutActivityPub } = testEnv;
  const unavailable = await syndicatePublishedPost(emdashArticle, withoutActivityPub as WorkerEnv, createExecutionContext(), { origin: "https://owner.example", federation: { kind: "create", objectId: newPostObjectIri("https://owner.example", testEnv) } });
  expect(unavailable.activityPub).toBe("unavailable");
  const { WEBSUB_QUEUE: _queue, ...withoutWebSub } = testEnv;
  expect((await syndicatePublishedPost(emdashArticle, withoutWebSub as WorkerEnv, createExecutionContext(), { origin: "https://owner.example", federation: null })).websub).toBe("unavailable");
});

test("syndication: Webmention targets are the post's distinct links to other hosts", async () => {
  const html = [
    '<p><a href="https://other.example/a">A</a> <a href="https://other.example/a">again</a>',
    '<a href="/articles/earlier/">own, relative</a> <a href="https://owner.example/x">own</a>',
    '<a href="https://www.owner.example/y">www is another host</a> <a href="mailto:a@b.example">mail</a>',
    '<img src="https://cdn.example/p.jpg"></p>',
  ].join(" ");
  expect(await webmentionTargets(html, emdashArticle.url, "https://owner.example")).toEqual([
    "https://other.example/a",
    "https://www.owner.example/y",
    "https://cdn.example/p.jpg",
  ]);
});

test("syndication: Webmentions go to the post's targets with the D1 sent-log, and a failing sender sinks no other step", async () => {
  const post = { ...emdashArticle, contentHtml: '<p><a href="https://other.example/a">A</a></p>' };
  const calls: Array<{ source: string; targets: readonly string[]; sentLog: boolean }> = [];
  const sent = await syndicatePublishedPost(post, testEnv, createExecutionContext(), {
    origin: "https://owner.example",
    federation: null,
    sendWebmentions: async (source, targets, options) => {
      calls.push({ source, targets, sentLog: options?.sentLog !== undefined });
      return targets.map((target) => ({ target, endpoint: `${target}/webmention`, delivered: true, status: 202 }));
    },
  });
  expect(calls).toEqual([{ source: post.url, targets: ["https://other.example/a"], sentLog: true }]);
  expect(sent.webmentions).toEqual({ targets: 1, delivered: 1 });

  const failing = await syndicatePublishedPost(post, testEnv, createExecutionContext(), {
    origin: "https://owner.example",
    federation: null,
    sendWebmentions: async () => {
      throw new Error("D1 unavailable");
    },
  });
  expect(failing).toEqual({ activityPub: "skipped", webmentions: { targets: 1, delivered: 0, failed: true }, websub: "notified" });
});

test("syndication: a removed post's linked sites are re-sent its Webmentions from the sent-log (#2221)", async () => {
  const url = "https://owner.example/articles/withdrawn/";
  const calls: Array<{ source: string; sentLog: boolean }> = [];
  const resent = await notifyLinkedSitesOfRemoval(url, testEnv, {
    resend: async (source, options) => {
      calls.push({ source, sentLog: options.sentLog !== undefined });
      return [
        { target: "https://other.example/a", endpoint: "https://other.example/wm", delivered: true, status: 202 },
        { target: "https://third.example/b", endpoint: null, delivered: false, status: 0 },
      ];
    },
  });
  expect(calls).toEqual([{ source: url, sentLog: true }]);
  expect(resent).toEqual({ targets: 2, delivered: 1 });

  expect(await notifyLinkedSitesOfRemoval(url, testEnv, { resend: async () => { throw new Error("D1 down"); } }))
    .toEqual({ targets: 0, delivered: 0, failed: true });
  const { WEBMENTION_INBOX: _inbox, ...withoutSentLog } = testEnv;
  expect(await notifyLinkedSitesOfRemoval(url, withoutSentLog as WorkerEnv)).toBe("unavailable");
});

test("syndication: an edit reaches followers as an Update of the same object, and an unpublish as a Delete (#2174)", async () => {
  const post = { ...emdashArticle, name: "Council vote, draft", url: "https://owner.example/articles/council-vote-2174/" };
  const objectId = newPostObjectIri("https://owner.example", testEnv);
  expect(objectId).toMatch(/^https:\/\/owner\.example\/users\/site\/outbox\/[0-9a-f-]{36}\/object$/);
  const created = await syndicatePublishedPost(post, testEnv, createExecutionContext(), { origin: "https://owner.example", federation: { kind: "create", objectId } });
  expect(created.activityPub).toBe("published");
  // The post is served under the IRI chosen before it was posted.
  const posted = await fetchWorker(new Request(objectId, { headers: { accept: "application/activity+json" } }));
  expect(await posted.json()).toMatchObject({ id: objectId, name: "Council vote, draft" });

  const ctx = createExecutionContext();
  const edited = await syndicatePublishedPost(
    { ...post, name: "Council approves budget, 5–2", updated: "2026-10-28T10:00:00.000Z" },
    testEnv, ctx, { origin: "https://owner.example", federation: { kind: "update", objectId } },
  );
  await waitOnExecutionContext(ctx);
  expect(edited.activityPub).toBe("updated");

  // The object followers fetch is the edited one, under the IRI they already have.
  const accept = { accept: "application/activity+json" };
  const served = await fetchWorker(new Request(objectId, { headers: accept }));
  expect(served.status).toBe(200);
  expect(await served.json()).toMatchObject({ id: objectId, name: "Council approves budget, 5–2", updated: "2026-10-28T10:00:00.000Z" });

  expect(await retractFromFollowers(objectId, testEnv, createExecutionContext(), "https://owner.example")).toBe("retracted");
  const gone = await fetchWorker(new Request(objectId, { headers: accept }));
  expect(gone.status).toBe(410);
  expect(await gone.json()).toMatchObject({ type: "Tombstone", formerType: "Article" });

  const { AP_PUBLISH_TOKEN: _token, ...withoutActivityPub } = testEnv;
  expect(await retractFromFollowers(objectId, withoutActivityPub as WorkerEnv, createExecutionContext(), "https://owner.example")).toBe("unavailable");
});

test("syndication: followers on one server share one delivery of a post, an edit and a delete (#2969)", async () => {
  // Its own actor, so that the followers here get nothing from the other tests.
  const siteEnv = { ...testEnv, AP_ACTOR_SLUG: "shared-delivery" } as WorkerEnv;
  const origin = "https://owner.example";
  const actorIRI = `${origin}/users/shared-delivery`;
  const actor = siteEnv.ACTOR as unknown as DurableObjectNamespace;
  const stub = actor.get(actor.idFromName(actorIRI));
  const bigServer = "https://big.example/inbox";
  const smallServer = "https://small.example/inbox";

  const received: Array<{ inbox: string; type: string }> = [];
  const receivedOf = (type: string) => received.filter((one) => one.type === type).map((one) => one.inbox).sort();
  const runAlarmUntil = (check: () => void) => vi.waitFor(async () => {
    await runDurableObjectAlarm(stub);
    check();
  }, { timeout: 10_000, interval: 50 });

  const originalFetch = globalThis.fetch;
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(input, init);
    if (request.method === "POST") {
      received.push({ inbox: request.url, type: (await request.json() as { type: string }).type });
      return new Response(null, { status: 202 });
    }
    const id = request.url.split("#")[0];
    return Response.json({
      id,
      type: "Person",
      inbox: `${id}/inbox`,
      endpoints: { sharedInbox: `${new URL(id).origin}/inbox` },
      publicKey: { id: `${id}#main-key`, owner: id, publicKeyPem: testEnv.AP_PUBLIC_KEY },
    }, { headers: { "content-type": "application/activity+json" } });
  }) as typeof fetch;
  try {
    for (const follower of ["https://big.example/users/ana", "https://big.example/users/bo", "https://small.example/users/cy"]) {
      const body = new TextEncoder().encode(JSON.stringify({
        "@context": "https://www.w3.org/ns/activitystreams",
        id: `${follower}/follows/1`,
        type: "Follow",
        actor: follower,
        object: actorIRI,
      }));
      const signed = await signRequest(`${actorIRI}/inbox`, body, {
        keyId: `${follower}#main-key`,
        privateKeyPem: testEnv.AP_PRIVATE_KEY!,
      });
      const followed = await worker.fetch(
        new Request(`${actorIRI}/inbox`, { method: "POST", headers: signed.headers, body }), siteEnv, createExecutionContext());
      expect(followed.status, follower).toBe(202);
    }
    // Each follower gets an answer of its own, and the site then knows each inbox.
    await runAlarmUntil(() => expect(receivedOf("Accept")).toHaveLength(3));

    const objectId = newPostObjectIri(origin, siteEnv);
    await syndicatePublishedPost(emdashArticle, siteEnv, createExecutionContext(), { origin, federation: { kind: "create", objectId } });
    await runAlarmUntil(() => expect(receivedOf("Create")).toContain(smallServer));
    await syndicatePublishedPost({ ...emdashArticle, name: "Retitled" }, siteEnv, createExecutionContext(), { origin, federation: { kind: "update", objectId } });
    await runAlarmUntil(() => expect(receivedOf("Update")).toContain(smallServer));
    expect(await retractFromFollowers(objectId, siteEnv, createExecutionContext(), origin)).toBe("retracted");
    await runAlarmUntil(() => expect(receivedOf("Delete")).toContain(smallServer));
    // One more pass, for a copy that waits behind the others.
    await runDurableObjectAlarm(stub);

    for (const type of ["Create", "Update", "Delete"]) {
      expect(receivedOf(type), type).toEqual([bigServer, smallServer]);
    }
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("syndication: an Update always says when, so servers refresh the post (#2174)", async () => {
  const objectId = newPostObjectIri("https://owner.example", testEnv);
  await syndicatePublishedPost(emdashArticle, testEnv, createExecutionContext(), { origin: "https://owner.example", federation: { kind: "create", objectId } });
  const before = Date.now();
  await syndicatePublishedPost({ ...emdashArticle, name: "Retitled" }, testEnv, createExecutionContext(), { origin: "https://owner.example", federation: { kind: "update", objectId } });
  const served = await (await fetchWorker(new Request(objectId, { headers: { accept: "application/activity+json" } }))).json() as { name?: string; updated?: string };
  expect(served.name).toBe("Retitled");
  expect(Date.parse(served.updated ?? "")).toBeGreaterThanOrEqual(before - 1000);
});
