import {
  createIndieAuth,
  createIndieAuthStore,
  type AuthorizationRequest,
  type IndieAuthEnv,
} from "@dwk/indieauth";
import {
  createWebmention,
  createWebmentionQueueConsumer,
  createD1Inbox,
  createD1SentLog,
  extractLinks,
  resendForDeletedSource,
  sendWebmentions,
  type WebmentionEnv,
  type WebmentionJob,
} from "@dwk/webmention";
import {
  createMicropub,
  createMicropubStore,
  type MicropubEnv,
} from "@dwk/micropub";
import { postUrls } from "./post-type-discovery.ts";
import {
  createActivityPub,
  createActivitypubMastodonApi,
  createRemoteInteraction,
  remoteInteractionLinks,
  ActivityPubObject,
  resolveConfig,
  verifyInboxSignature,
  type ActivityPubConfig,
  type ActivityPubEnv,
  type ActivitypubMastodonApiOptions,
} from "@dwk/activitypub";
import {
  createPublishNotifier,
  createWebSub,
  createWebSubQueueConsumer,
  type WebSubConfig,
  type WebSubEnv,
  type WebSubJob,
} from "@dwk/websub";
import {
  createMicrosub,
  createMicrosubPoller,
  createMicrosubQueueConsumer,
  type MicrosubEnv,
  type MicrosubJob,
} from "@dwk/microsub";
import { decodeEntities } from "@dwk/mf2";
import { createWebfinger } from "@dwk/webfinger";
import {
  createSolidOidc,
  type SolidOidcConfig,
  type SolidOidcEnv,
  type SolidOidcAuthorizationRequest,
  type Jwk,
} from "@dwk/solid-oidc";
import {
  createSolidPod,
  createSolidPodGc,
  createSolidPodWebdav,
  createSolidPodWebdavCredentials,
  SolidPodObject,
  type SolidPodConfig,
  type SolidPodEnv,
  type SolidPodGcEnv,
} from "@dwk/solid-pod";
import {
  handleExperimentPageRequest,
  applyGoalConversion,
  handleGoalBeaconRequest,
  matchesGoal,
  type ExperimentsArtifact,
} from "./experiments.ts";
import experimentsArtifact from "./experiments.json";
import utmCodesArtifact from "../utm-codes.json";
import { tagFediverseUrl } from "./utm-codes.ts";
import formsArtifact from "../forms.json";
import {
  answersText,
  checkAnswers,
  FORM_ID_FIELD,
  parseForms,
  replyAddress,
  TURNSTILE_FIELD,
  type FormAnswer,
  type SiteForm,
} from "../src/lib/form-fields.ts";
import { GOAL_ENDPOINT_PATH } from "../scripts/experiments-paths.ts";
import { base64url, decodeBase64url, deriveKey } from "./token-signing.ts";
import {
  escapeHTML,
  extractMf2Photos,
  extractMf2StringList,
  extractMf2Url,
  imageMediaTypeForUrl,
  mf2ContentHTML,
  type ExtractedPhoto,
} from "./render-utils.ts";
import { isSameOriginRequest } from "@dwk/atproto-oauth";
import { ATPROTO_LOGIN_PATH, handleAtprotoSignIn, offersAtprotoSignIn } from "./atproto-sign-in.ts";
import { handleReaderCallback, handleReaderSignin } from "./reader-auth.ts";
import {
  handleReaderAuthorizationServer,
  READER_AUTHORIZE_PATH,
  READER_METADATA_PATH,
  READER_REVOCATION_PATH,
  READER_TOKEN_PATH,
} from "./reader-token.ts";
import { handleGatedFallback, handlePrivateFeed } from "./gated-content.ts";
import { withSiteLook } from "./sign-in-look.ts";
import { handleMcp } from "./mcp-server.ts";
import {
  createPrivateFeedFetch,
  forgetUnfollowedFeeds,
  handlePrivateFeeds,
  PRIVATE_FEEDS_PATH,
} from "./private-feeds.ts";
import { isTrustedVouchDomain } from "./vouch-trust.ts";
import { EmailMessage } from "cloudflare:email";

/**
 * Per-site Cloudflare Worker entry point.
 *
 * Composes @dwk/* social endpoints (IndieAuth, inbound Webmention, Micropub) behind the site's
 * static assets, plus a runtime inbox-capture
 * endpoint (#587) that does NOT depend on any @dwk/* package — Webmention's link-verification
 * shape and Micropub's IndieAuth-gated shape don't fit a public "visitor sends us a message"
 * form, so this route is bespoke. It stages submissions into the `INBOX_KV` namespace for the
 * app to move to the owner's Mac, outside the site's git repository
 * (Sources/AnglesiteCore/Social/InboxSubmissionSync.swift).
 *
 * Static assets are served by the assets that cloudflare.config.ts sets; this Worker handles the
 * social + inbox endpoint paths, a running A/B experiment's routes, and (#1576) the read-only
 * MCP server. When none of those are enabled, this file is not referenced (the config has no
 * `entrypoint` and deploys static-only).
 *
 * Routing (#746): `ROUTES` below is a declarative table mirroring the generic HTTP route claims
 * the app's Worker catalog declares for the active workers; Anglesite generates matching
 * selective `[assets].run_worker_first` entries so only these routes bypass asset-first serving.
 * The dispatcher is generic: exact/prefix matching, `405` + `Allow` for undeclared methods, HEAD
 * mirroring GET where declared, queries passed through untouched, and a true (plain-text) 404 —
 * never an HTML page — for unclaimed `/.well-known/` names, the bare directory, malformed
 * encodings, and case/trailing-slash variants (RFC 8615: the namespace has no index and no
 * fallback representation). Every other unmatched path falls through to static assets.
 */

/** Minimal Workers KV surface shared by inbox capture and consent throttling. */
export interface InboxKV {
  get(key: string): Promise<string | null>;
  put(key: string, value: string, options?: { expirationTtl?: number }): Promise<void>;
}

export interface WorkerEnv extends IndieAuthEnv {
  ASSETS?: Fetcher;
  INBOX_KV?: InboxKV;
  SOCIAL_KV?: InboxKV;
  /**
   * Owner-email forwarding for `/inbox` submissions (#1570, reconciling #587 with the
   * email-as-DM decision) — additive to the `INBOX_KV` capture above, which stays the
   * structured record. Both optional: a site whose owner hasn't run email setup
   * (`EmailSetupPlanner`/`EmailSetupExecutor`) has neither bound, and `handleInbox` degrades to
   * KV-only capture rather than throwing. `SEND_EMAIL`'s `destination_address` (see
   * `WorkerComposition.compose`, Swift) restricts the binding to `INBOX_FORWARD_EMAIL`
   * specifically — the Worker can't be made to send anywhere else even if this env were
   * otherwise compromised.
   */
  SEND_EMAIL?: SendEmail;
  INBOX_FORWARD_EMAIL?: string;
  /** The secret of the site's Turnstile widget (#2946), sent with a publish. Without it the forms
   *  work without the check. */
  TURNSTILE_SECRET_KEY?: string;
  INDIEAUTH_OWNER_PASSWORD: string;
  /**
   * Inbound-Webmention bindings (V-3.1, #359). All optional: a site that hasn't provisioned
   * inbound Webmention has none of them bound, and the `/webmention` route + `queue` consumer
   * degrade gracefully (503 / ack-without-work) rather than throwing. Provisioning wires them —
   * a Cloudflare Queue for async verification, a D1 database for the verified-mention inbox, and
   * the site's canonical origin (the `queue` consumer has no request to derive it from).
   * See `WorkerComposition.compose` (Swift) for the binding generation. `SITE_URL` is
   * set for every site with a social feature, once the site has an address.
   */
  WEBMENTION_QUEUE?: Queue<WebmentionJob>;
  WEBMENTION_INBOX?: D1Database;
  SITE_URL?: string;
  /**
   * Lets in apps that can't make a DPoP proof, from this time on (`2026-12-23T23:45:00Z`, #2686) —
   * see `bearerTokensSince`. The owner's own setting, from `.site-config` through
   * `WorkerComposition.compose`.
   */
  INDIEAUTH_BEARER_TOKENS_SINCE?: string;
  /**
   * Domain proof for Anglesite's Workers Issues relay (#2095 slice 5): a one-way hash the relay
   * fetches from `/.well-known/anglesite-issues-proof` to confirm this site's owner registered
   * it. Set only while the owner has error reports turned on; the route 404s otherwise.
   */
  ANGLESITE_ISSUES_PROOF?: string;
  /**
   * Micropub bindings (V-3.2, #360). Both optional: a site that hasn't provisioned Micropub has
   * neither bound, and `/micropub`/`/media` degrade gracefully (503) rather than throwing.
   * `AUTH_DB`/`TOKEN_SIGNING_KEY` are already required by `IndieAuthEnv` above — Micropub's
   * catalog entry `requires: ["indieauth"]` (resolved by `WorkerActivation`) guarantees both are
   * provisioned together, so this handler still explicitly checks all four before dispatching,
   * matching `handleWebmentionReceive`'s defense-in-depth pattern rather than trusting reachability
   * alone. See `WorkerComposition.compose` (Swift) for the binding generation.
   */
  MICROPUB_DB?: D1Database;
  MEDIA?: R2Bucket;
  /**
   * ActivityPub actor bindings (V-4.1, #363). All optional: a site that hasn't provisioned
   * ActivityPub has none of them bound, and every actor route degrades to 503 rather than
   * letting @dwk/activitypub throw its own loud startup error. `ACTOR` is the per-actor Durable
   * Object namespace the package ships (`ActivityPubObject`, re-exported below so Cloudflare can
   * bind it). `AP_PRIVATE_KEY`/`AP_PUBLIC_KEY` are the actor's signing keypair (PKCS#8/SPKI PEM,
   * app-generated — see `ActivityPubKeyProvisioning.swift`). `AP_PUBLISH_TOKEN` gates the
   * owner-only publish endpoint the Micropub fan-out below calls internally.
   * `AP_DISPLAY_NAME` is the actor's `Person.name`, threaded from `SiteSettings.displayName`;
   * falls back to a generic name when unset. `AP_ACTOR_TYPE` selects the AS2 actor type
   * (V-5.1b, #907): `"Group"` hosts a community (member posts wrapped in `Announce` and fanned
   * out, moderation activities honored from `AP_MODERATORS`); anything else — including unset —
   * is an ordinary `Person`. `AP_MODERATORS` is a comma-joined list of moderator actor IRIs
   * (`SiteSettings.moderators`), ignored for a `Person` actor; comma-joined because a Worker's vars
   * have no native list type — a moderator IRI containing a literal comma is excluded entirely on
   * the Swift side (`WorkerComposition.compose`) rather than corrupting the join.
   * `AP_USERNAME` overrides the WebFinger-visible handle (#1239, design doc
   * `2026-08-04-fediverse-handle-design.md`) — see `resolvePreferredUsername` below; it never
   * changes the actor **IRI**, which is `/users/site`, or `/users/<AP_ACTOR_SLUG>` for a site that
   * came with an actor at that address (#2684) — see `resolveActorSlug` below. `AP_SHARED_INBOX`
   * set to `"true"` also serves that site's old shared inbox at `/inbox` (`isSharedInboxDelivery`),
   * and `AP_INTEGRITY_KEY` is its optional second key (`resolveIntegrityKey`).
   * `AP_ICON` is the actor's avatar (#1771) — an absolute `http(s)` URL or a root-relative path
   * resolved against the serving origin at request time (`resolveApIcon` below), surfaced as
   * the actor document's `icon`; the app defaults it to the site's `apple-touch-icon.png`.
   * Unset (or unusable) means no `icon`, and every platform shows its placeholder avatar.
   * `AP_ALSO_KNOWN_AS` is a comma-joined list of the owner's old accounts, as actor IRIs (#2568) —
   * see `resolveAlsoKnownAs` below. Unset means the actor document has no `alsoKnownAs`.
   * `AP_PROFILE` is the bio, banner and links (#2671), as one JSON object — see `resolveApProfile`
   * below. Unset means the one-line bio and no banner or links.
   * See `WorkerComposition.compose` (Swift) for the binding generation.
   */
  ACTOR?: DurableObjectNamespace<ActivityPubObject>;
  AP_PRIVATE_KEY?: string;
  AP_PUBLIC_KEY?: string;
  AP_PUBLISH_TOKEN?: string;
  AP_INTEGRITY_KEY?: string;
  AP_ACTOR_SLUG?: string;
  AP_SHARED_INBOX?: string;
  AP_DISPLAY_NAME?: string;
  AP_ACTOR_TYPE?: string;
  AP_MODERATORS?: string;
  AP_USERNAME?: string;
  AP_ICON?: string;
  AP_ALSO_KNOWN_AS?: string;
  AP_PROFILE?: string;
  /**
   * When the actor was made (ISO 8601), written by the app at the first publish with ActivityPub.
   * Other servers and the owner's Mastodon apps show it as the join date.
   */
  AP_PUBLISHED?: string;
  /** The P-256 private JWK that signs push notifications to Mastodon apps — see `resolveWebPush`. */
  WEB_PUSH_KEY?: string;
  /**
   * `"true"` while the owner lets Mastodon apps read this actor's account (#2687) — see
   * `handleMastodonApi`. The API has no binding of its own: `ACTOR` and `AUTH_DB` are there for
   * other features too, so they can't tell whether it is on.
   */
  MASTODON_API?: string;
  /**
   * Since when the owner lets Mastodon apps also post, follow and change the profile, as a UTC time
   * such as `2026-12-23T23:45:00Z`. Unset, the API is read-only. See `endReadOnlyApprovals`.
   */
  MASTODON_API_WRITES_SINCE?: string;
  /** `"true"` while contacts can sign in with a Bluesky handle (#1237) — see `atproto-sign-in.ts`. */
  ATPROTO_SIGN_IN?: string;
  /**
   * Solid-OIDC signing key (V-storage, identity layer for `@dwk/solid-pod`). Optional: a site
   * that hasn't provisioned Solid-OIDC has none of it bound, and every `/oidc/*` route degrades
   * to 503 rather than letting `@dwk/solid-oidc` throw its own loud startup error. A JSON-
   * serialized private EC P-256 JWK (RFC 7518 §6.2.2) — see
   * `SolidOidcKeyProvisioning.signingKeyJWK` (Swift) for generation, and
   * `WorkerComposition.compose` for the binding.
   */
  OIDC_SIGNING_KEY?: string;
  /**
   * Solid Pod bindings (V-storage). All optional: a site that hasn't provisioned solid-pod has
   * none of them bound, and every `/pod`/`/dav`/`/dav-credentials` route degrades to 503 rather
   * than letting `@dwk/solid-pod` throw its own loud startup error. `POD` is the per-pod Durable
   * Object namespace the package ships (`SolidPodObject`, re-exported below so Cloudflare can bind
   * it); `BLOBS` is its R2 bucket for oversized/binary bodies. See
   * `WorkerComposition.compose` (Swift) for the binding generation.
   */
  POD?: DurableObjectNamespace<SolidPodObject>;
  BLOBS?: R2Bucket;
  /**
   * `@dwk/webdav`'s app-password hashing pepper. Optional: a site with solid-pod active but not
   * webdav has this unbound, and `/dav`/`/dav-credentials` degrade to 503.
   */
  WEBDAV_PEPPER?: string;
  /**
   * D1 database tracking orphaned R2 blob keys for solid-pod's out-of-band garbage-collection
   * cron (`@dwk/solid-pod`'s `SolidPodGcEnv.GC_DB`). That package's own `createSolidPodGc`
   * handler declares this binding *required*, not optional, and throws the moment it runs
   * without it — but `WorkerComposition.compose` (Swift) does not currently
   * provision a GC_DB binding for solid-pod (only `POD`/`BLOBS`/`WEBDAV_PEPPER` are wired today).
   * Kept optional here so `handleSolidPodGcScheduled` below can guard on its absence and no-op
   * on every five-minute GC cron tick until that provisioning gap is closed, instead of throwing
   * an unhandled exception in every site with solid-pod active.
   */
  GC_DB?: D1Database;
  /**
   * WebSub hub bindings (V-3.3, #361). Optional like the Webmention set above: a site that
   * hasn't provisioned the hub has none of them bound, and the `/websub` route + queue
   * consumer degrade gracefully (503 / ack-without-work). Provisioning wires a D1 database
   * for the strongly-consistent subscription store and a dedicated Cloudflare Queue for
   * intent verification + per-subscriber delivery fan-out. `WEBSUB_CONTENT` (R2 staging for
   * snapshots too large to inline in a queue message) is deliberately not provisioned yet —
   * a feed that outgrows the ~64 KB inline limit fails the fan-out loudly rather than
   * truncating, and wiring the staging bucket (with its lifecycle expiration rule) is the
   * documented follow-up.
   */
  WEBSUB_DB?: D1Database;
  WEBSUB_QUEUE?: Queue<WebSubJob>;
  /**
   * Microsub reader bindings (V-4.3, #365). Both optional: a site that hasn't provisioned
   * Microsub has neither bound, and `/microsub` plus its scheduled poller/queue consumer degrade
   * gracefully (503 / no-op) rather than throwing. `AUTH_DB`/`TOKEN_SIGNING_KEY` are already
   * required by `IndieAuthEnv` above — Microsub's catalog entry `requires: ["indieauth"]`
   * (resolved by `WorkerActivation`) guarantees both are provisioned together, so this handler
   * still explicitly checks all four before dispatching, matching `handleMicropub`'s
   * defense-in-depth pattern rather than trusting reachability alone. See
   * `WorkerComposition.compose` (Swift) for the binding generation.
   */
  MICROSUB_DB?: D1Database;
  MICROSUB_QUEUE?: Queue<MicrosubJob>;
  /**
   * Edge A/B testing event counters (#1270 slice 1). Optional: an experiment can be configured
   * and served without this binding provisioned (assignment/serving still works), but impressions
   * and conversions silently don't count until it's bound — see `incrementExperimentCounter` in
   * `./experiments.ts`. Provisioning this alongside the other social D1 bindings is slice 3.
   */
  EXPERIMENTS_DB?: D1Database;
}

export { ActivityPubObject };
export { SolidPodObject };

const RATE_LIMIT_WINDOW_SECONDS = 3600;
const RATE_LIMIT_MAX_PER_WINDOW = 5;
/** For a form with Turnstile: people at one address, such as a school or a library, can then all send it. */
const CHECKED_RATE_LIMIT_MAX_PER_WINDOW = 30;
/** App registrations and token requests per address, and sign-outs. One sign-in to a Mastodon app takes two. */
const MASTODON_SIGN_IN_MAX_PER_WINDOW = 20;
/** Each start makes several requests to other servers. A visitor can need a few tries at a handle. */
const ACCOUNT_SIGN_IN_MAX_PER_WINDOW = 20;
const MAX_SUBJECT_LENGTH = 200;
const MAX_FROM_LENGTH = 200;
const MAX_MESSAGE_LENGTH = 10_000;
const MAX_CONSENT_BODY_BYTES = 16_384;
const CONSENT_TTL_SECONDS = 300;
const CONSENT_VERSION = 1;

interface ConsentGrant {
  v: 1;
  exp: number;
  clientId: string;
  redirectUri: string;
  state: string;
  codeChallenge: string;
  scope: string;
  resources: string[];
}

function grantFor(request: AuthorizationRequest, expiresAt: number): ConsentGrant {
  return {
    v: CONSENT_VERSION,
    exp: expiresAt,
    clientId: request.clientId,
    redirectUri: request.redirectUri,
    state: request.state,
    codeChallenge: request.codeChallenge,
    scope: request.scope,
    resources: [...(request.resources ?? [])],
  };
}

function isConsentGrant(value: unknown): value is ConsentGrant {
  if (typeof value !== "object" || value === null) return false;
  const grant = value as Record<string, unknown>;
  return grant.v === CONSENT_VERSION
    && typeof grant.exp === "number"
    && typeof grant.clientId === "string"
    && typeof grant.redirectUri === "string"
    && typeof grant.state === "string"
    && typeof grant.codeChallenge === "string"
    && typeof grant.scope === "string"
    && Array.isArray(grant.resources)
    && grant.resources.every((resource) => typeof resource === "string");
}

export async function createConsentToken(
  request: AuthorizationRequest,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<string> {
  const payload = new TextEncoder().encode(JSON.stringify(grantFor(request, now + CONSENT_TTL_SECONDS)));
  const signature = await crypto.subtle.sign("HMAC", await deriveKey(signingKey, "consent-token"), payload);
  return `${base64url(payload)}.${base64url(new Uint8Array(signature))}`;
}

export async function verifyConsentToken(
  token: string,
  request: AuthorizationRequest,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<boolean> {
  if (token.length > 8_192) return false;
  const [payloadPart, signaturePart, extra] = token.split(".");
  if (!payloadPart || !signaturePart || extra !== undefined) return false;
  const payload = decodeBase64url(payloadPart);
  const signature = decodeBase64url(signaturePart);
  if (!payload || !signature) return false;
  if (!(await crypto.subtle.verify("HMAC", await deriveKey(signingKey, "consent-token"), signature, payload))) return false;

  let decoded: unknown;
  try {
    decoded = JSON.parse(new TextDecoder().decode(payload));
  } catch {
    return false;
  }
  if (!isConsentGrant(decoded) || decoded.exp <= now) return false;
  const expected = grantFor(request, decoded.exp);
  return JSON.stringify(decoded) === JSON.stringify(expected);
}

/**
 * Mirrors `ConsentGrant` above: binds the approved `webid` to the *entire* authorization request
 * (client, redirect target, PKCE challenge, scope, state, nonce), not just the webid. Without
 * this, a consent token minted for one `client_id`/`redirect_uri` could be replayed against a
 * different `client_id`/`redirect_uri` in the live query string — the pod owner only ever sees
 * and approves one authorization request, so the token must not be honorable for any other.
 */
interface SolidOidcConsentGrant {
  v: 1;
  exp: number;
  webid: string;
  clientId: string;
  redirectUri: string;
  scope: string;
  codeChallenge: string;
  state: string;
  nonce: string;
}

function isSolidOidcConsentGrant(value: unknown): value is SolidOidcConsentGrant {
  if (typeof value !== "object" || value === null) return false;
  const grant = value as Record<string, unknown>;
  return grant.v === 1
    && typeof grant.exp === "number"
    && typeof grant.webid === "string"
    && typeof grant.clientId === "string"
    && typeof grant.redirectUri === "string"
    && typeof grant.scope === "string"
    && typeof grant.codeChallenge === "string"
    && typeof grant.state === "string"
    && typeof grant.nonce === "string";
}

function solidOidcGrantFor(
  request: SolidOidcAuthorizationRequest,
  webid: string,
  expiresAt: number,
): SolidOidcConsentGrant {
  return {
    v: 1,
    exp: expiresAt,
    webid,
    clientId: request.clientId,
    redirectUri: request.redirectUri,
    scope: request.scope,
    codeChallenge: request.codeChallenge,
    state: request.state ?? "",
    nonce: request.nonce ?? "",
  };
}

/**
 * Signs a short-lived proof that the site owner approved a specific Solid-OIDC authorization
 * request (client, redirect target, PKCE challenge, scope, state, nonce) as `webid` — the same
 * "owner password gates this" bridge `@dwk/indieauth`'s consent flow uses (`createConsentToken`
 * above), adapted for Solid-OIDC's own (differently-shaped) `approveAuthorization` hook. Reuses
 * this file's `deriveKey`/HKDF pattern with its own purpose string so the two consent tokens'
 * derived keys are independent even though both start from `TOKEN_SIGNING_KEY`.
 */
export async function createSolidOidcConsentToken(
  request: SolidOidcAuthorizationRequest,
  webid: string,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<string> {
  const payload = new TextEncoder().encode(
    JSON.stringify(solidOidcGrantFor(request, webid, now + CONSENT_TTL_SECONDS)),
  );
  const signature = await crypto.subtle.sign("HMAC", await deriveKey(signingKey, "solid-oidc-consent-token"), payload);
  return `${base64url(payload)}.${base64url(new Uint8Array(signature))}`;
}

/**
 * Verifies a token from `createSolidOidcConsentToken` against the *current* `request`, returning
 * the full verified grant (never just the webid) — mirroring `verifyConsentToken`'s whole-grant
 * comparison above. Returns `null` when the signature doesn't verify, the token is expired, or
 * any field of the live `request` (client, redirect, scope, PKCE challenge, state, nonce) doesn't
 * match what was actually approved, so a token can't be replayed against a different request.
 */
export async function verifySolidOidcConsentToken(
  token: string,
  request: SolidOidcAuthorizationRequest,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<SolidOidcConsentGrant | null> {
  if (token.length > 8_192) return null;
  const [payloadSegment, signatureSegment, extra] = token.split(".");
  if (!payloadSegment || !signatureSegment || extra !== undefined) return null;
  const payloadBytes = decodeBase64url(payloadSegment);
  const signatureBytes = decodeBase64url(signatureSegment);
  if (!payloadBytes || !signatureBytes) return null;
  const valid = await crypto.subtle.verify(
    "HMAC",
    await deriveKey(signingKey, "solid-oidc-consent-token"),
    signatureBytes,
    payloadBytes,
  );
  if (!valid) return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(payloadBytes));
  } catch {
    return null;
  }
  if (!isSolidOidcConsentGrant(parsed) || parsed.exp <= now) return null;
  const expected = solidOidcGrantFor(request, parsed.webid, parsed.exp);
  return JSON.stringify(parsed) === JSON.stringify(expected) ? parsed : null;
}

async function secretsMatch(provided: string, expected: string, comparisonSecret: string): Promise<boolean> {
  const key = await deriveKey(comparisonSecret, "owner-password-compare");
  const encoder = new TextEncoder();
  const expectedMAC = await crypto.subtle.sign("HMAC", key, encoder.encode(expected));
  // Keep both passwords as message data under one server-controlled key and delegate the MAC
  // comparison to WebCrypto instead of comparing attacker-influenced bytes in JavaScript.
  return crypto.subtle.verify("HMAC", key, expectedMAC, encoder.encode(provided));
}

function consentPage(request: AuthorizationRequest, keepsAccess: boolean): Response {
  const hidden = [
    ["client_id", request.clientId],
    ["redirect_uri", request.redirectUri],
    ["state", request.state],
    ["response_type", "code"],
    ["code_challenge", request.codeChallenge],
    ["code_challenge_method", request.codeChallengeMethod],
    ["scope", request.scope],
    ...(request.me ? [["me", request.me]] : []),
    ...(request.resources ?? []).map((resource) => ["resource", resource]),
  ].map(([name, value]) => `<input type="hidden" name="${escapeHTML(name)}" value="${escapeHTML(value)}">`).join("\n");
  const scopes = request.scopes.length > 0 ? request.scopes.map(escapeHTML).join(", ") : "identity only";
  const body = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Approve sign-in</title></head><body><main>
<h1>Approve sign-in</h1>
<p><strong>${escapeHTML(request.clientId)}</strong> wants to sign in as this site.</p>
<p>Requested access: ${scopes}</p>
${keepsAccess && request.scopes.length > 0 ? "<p>The app can keep this access for 30 days.</p>\n" : ""}<form method="post" action="/indieauth/consent">
${hidden}
<label>Site owner password <input name="password" type="password" required autocomplete="current-password" maxlength="512"></label>
<button type="submit">Approve</button>
</form></main></body></html>`;
  // Chrome applies `form-action` to every redirect after the submit, and approval ends at the
  // client's `redirect_uri` — another site when the owner signs in at a friend's (#1571). The
  // library has already checked that `redirect_uri` is on the client's own origin.
  const formAction = `'self' ${new URL(request.redirectUri).origin}`;
  return new Response(body, {
    status: 200,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "content-security-policy": `default-src 'none'; style-src 'unsafe-inline'; form-action ${formAction}; base-uri 'none'; frame-ancestors 'none'`,
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff",
    },
  });
}

async function readBoundedForm(request: Request): Promise<URLSearchParams | null> {
  if (!(request.headers.get("content-type") ?? "").includes("application/x-www-form-urlencoded")) return null;
  const body = await readBoundedBody(request);
  return body && new URLSearchParams(new TextDecoder().decode(body));
}

/** The whole body of `request`, or `null` if it is longer than any sign-in request is. */
async function readBoundedBody(request: Request): Promise<Uint8Array | null> {
  if (!request.body) return new Uint8Array();
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > MAX_CONSENT_BODY_BYTES) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const body = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return body;
}

async function signInRateLimitKey(request: Request, name: string): Promise<string> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(ip));
  return `${name}:${base64url(new Uint8Array(digest)).slice(0, 32)}`;
}

function isConsentRateLimited(request: Request, env: WorkerEnv): Promise<boolean> {
  return isSignInRateLimited(request, env, "indieauth-login", RATE_LIMIT_MAX_PER_WINDOW);
}

/** Whether this address made more than `max` requests of the kind `name` in the last hour. */
async function isSignInRateLimited(request: Request, env: WorkerEnv, name: string, max: number): Promise<boolean> {
  if (!env.SOCIAL_KV) {
    // Fail closed: an unbound KV must never silently disable the limiter.
    console.warn(JSON.stringify({ event: "indieauth.consent_rate_limit_unavailable" }));
    return true;
  }
  const key = await signInRateLimitKey(request, name);
  const raw = await env.SOCIAL_KV.get(key);
  const count = raw ? Number.parseInt(raw, 10) : 0;
  if (count >= max) return true;
  await env.SOCIAL_KV.put(key, String(count + 1), { expirationTtl: RATE_LIMIT_WINDOW_SECONDS });
  return false;
}

export async function handleIndieAuthConsent(request: Request, env: WorkerEnv): Promise<Response> {
  if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405, headers: { allow: "POST" } });
  if (!env.INDIEAUTH_OWNER_PASSWORD || !env.TOKEN_SIGNING_KEY || !env.SOCIAL_KV) {
    return new Response("IndieAuth secrets are not configured", { status: 503 });
  }
  if (await isConsentRateLimited(request, env)) return new Response("Too Many Requests", { status: 429 });
  const form = await readBoundedForm(request);
  if (!form) return new Response("Invalid consent form", { status: 400 });
  if (!(await secretsMatch(
    form.get("password") ?? "",
    env.INDIEAUTH_OWNER_PASSWORD,
    env.TOKEN_SIGNING_KEY,
  ))) {
    console.warn(JSON.stringify({ event: "indieauth.consent_rejected", reason: "password_invalid" }));
    return new Response("Invalid site owner password", { status: 401 });
  }

  const origin = new URL(request.url).origin;
  const authorize = new URL("/authorize", origin);
  for (const name of ["client_id", "redirect_uri", "state", "response_type", "code_challenge", "code_challenge_method", "scope", "me"]) {
    const value = form.get(name);
    if (value !== null) authorize.searchParams.set(name, value);
  }
  for (const resource of form.getAll("resource")) authorize.searchParams.append("resource", resource);
  const grant: AuthorizationRequest = {
    clientId: form.get("client_id") ?? "",
    redirectUri: form.get("redirect_uri") ?? "",
    state: form.get("state") ?? "",
    codeChallenge: form.get("code_challenge") ?? "",
    codeChallengeMethod: form.get("code_challenge_method") ?? "",
    scope: form.get("scope") ?? "",
    scopes: (form.get("scope") ?? "").split(/\s+/).filter(Boolean),
    ...(form.get("me") ? { me: form.get("me") as string } : {}),
    ...(form.getAll("resource").length > 0 ? { resources: form.getAll("resource") } : {}),
  };
  authorize.searchParams.set("consent", await createConsentToken(grant, env.TOKEN_SIGNING_KEY));
  return Response.redirect(authorize.toString(), 303);
}

/**
 * The Anglesite app's IndieAuth callback bridge (#868). `ASWebAuthenticationSession` can only
 * capture a custom-scheme (or Associated-Domains https) redirect, while `@dwk/indieauth` only
 * accepts an https (or http-loopback) `redirect_uri` that shares the client_id's origin — so the
 * app signs in with `redirect_uri` pointing here, and this route immediately re-issues the
 * redirect into the app's custom scheme. The query string passes through byte-for-byte: the app
 * re-validates `state` and redeems `code` itself (PKCE makes an intercepted code useless without
 * the app's verifier, per RFC 8252 §8.1), and re-encoding could corrupt a percent-encoded code.
 */
export function handleIndieAuthAppCallback(request: Request): Response {
  const { search } = new URL(request.url);
  return new Response(null, {
    status: 302,
    headers: {
      location: `io.dwk.anglesite://indieauth-callback${search}`,
      // The query carries a one-time authorization code — never cacheable anywhere.
      "cache-control": "no-store",
    },
  });
}

/**
 * Solid-OIDC's login/consent bridge — reuses the exact same owner-password check
 * `handleIndieAuthConsent` gates on (`secretsMatch` against `INDIEAUTH_OWNER_PASSWORD`), so the
 * pod's owner authenticates with the same one credential IndieAuth already uses. On success,
 * redirects back to `/oidc/authorize` with a signed consent token `approveAuthorization` (below)
 * verifies — mirroring `handleIndieAuthConsent`'s redirect-with-a-signed-token shape, adapted for
 * Solid-OIDC's simpler (webid-only) grant.
 */
export async function handleSolidOidcConsent(request: Request, env: WorkerEnv): Promise<Response> {
  if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405, headers: { allow: "POST" } });
  if (!env.INDIEAUTH_OWNER_PASSWORD || !env.TOKEN_SIGNING_KEY || !env.SOCIAL_KV) {
    return new Response("Solid-OIDC secrets are not configured", { status: 503 });
  }
  if (await isConsentRateLimited(request, env)) return new Response("Too Many Requests", { status: 429 });
  const form = await readBoundedForm(request);
  if (!form) return new Response("Invalid consent form", { status: 400 });
  if (!(await secretsMatch(form.get("password") ?? "", env.INDIEAUTH_OWNER_PASSWORD, env.TOKEN_SIGNING_KEY))) {
    console.warn(JSON.stringify({ event: "solid_oidc.consent_rejected", reason: "password_invalid" }));
    return new Response("Invalid site owner password", { status: 401 });
  }
  const webid = form.get("webid") ?? "";
  const authorizationRequest: SolidOidcAuthorizationRequest = {
    clientId: form.get("client_id") ?? "",
    redirectUri: form.get("redirect_uri") ?? "",
    scope: form.get("scope") ?? "",
    codeChallenge: form.get("code_challenge") ?? "",
    ...(form.get("state") !== null ? { state: form.get("state") as string } : {}),
    ...(form.get("nonce") !== null ? { nonce: form.get("nonce") as string } : {}),
  };
  const origin = new URL(request.url).origin;
  const authorize = new URL("/oidc/authorize", origin);
  for (const name of ["client_id", "redirect_uri", "state", "response_type", "code_challenge", "code_challenge_method", "scope", "nonce"]) {
    const value = form.get(name);
    if (value !== null) authorize.searchParams.set(name, value);
  }
  authorize.searchParams.set(
    "consent",
    await createSolidOidcConsentToken(authorizationRequest, webid, env.TOKEN_SIGNING_KEY),
  );
  return Response.redirect(authorize.toString(), 303);
}

/**
 * Builds `@dwk/solid-oidc`'s config from `env`, or `null` when Solid-OIDC isn't fully
 * provisioned — `OIDC_SIGNING_KEY` unbound, the shared `INDIEAUTH_OWNER_PASSWORD`/
 * `TOKEN_SIGNING_KEY` secrets absent, `AUTH_DB` unbound (required by `SolidOidcEnv`, but checked
 * explicitly here too — `createSolidOidc`'s returned handler throws if it's missing, matching
 * `handleMicropub`'s defense-in-depth pattern rather than trusting the type alone), or
 * `OIDC_SIGNING_KEY` not parseable as JSON or not shaped like a usable EC P-256 private JWK.
 */
function solidOidcConfig(request: Request, env: WorkerEnv): SolidOidcConfig | null {
  if (!env.OIDC_SIGNING_KEY || !env.INDIEAUTH_OWNER_PASSWORD || !env.TOKEN_SIGNING_KEY || !env.AUTH_DB) return null;
  let signingKey: Jwk;
  try {
    const parsed: unknown = JSON.parse(env.OIDC_SIGNING_KEY);
    // `JSON.parse` succeeds on any valid JSON value, not just objects — `"null"`, `"3"`, and
    // `"\"x\""` all parse without throwing but aren't a usable JWK. A bare object check isn't
    // enough either: `{}` and `{"kty":"nonsense"}` both pass `typeof === "object"` but would
    // still reach `@dwk/solid-oidc`'s `importSigningKey` and throw uncaught there (it requires
    // `kty: "EC"`, `crv: "P-256"`, and a private `d`, plus the public `x`/`y` coordinates). This
    // mirrors those same checks so a malformed/incomplete key degrades to 503 here, never a 500
    // inside the library.
    if (typeof parsed !== "object" || parsed === null) return null;
    const candidate = parsed as Partial<Jwk>;
    if (
      candidate.kty !== "EC"
      || candidate.crv !== "P-256"
      || typeof candidate.d !== "string"
      || typeof candidate.x !== "string"
      || typeof candidate.y !== "string"
    ) {
      return null;
    }
    signingKey = candidate as Jwk;
  } catch {
    return null;
  }
  const baseUrl = new URL(request.url).origin;
  const webid = `${baseUrl}/profile/card#me`;
  return {
    issuer: baseUrl,
    signingKey,
    mountPath: "/oidc",
    audience: ["solid", baseUrl],
    async approveAuthorization(authorizationRequest: SolidOidcAuthorizationRequest, httpRequest: Request) {
      const consent = new URL(httpRequest.url).searchParams.get("consent");
      if (consent) {
        // Verified against the *live* `authorizationRequest` — a token minted for one
        // client_id/redirect_uri/scope/PKCE-challenge/state/nonce combination is rejected here
        // if replayed against a request with any field changed (Solid-OIDC consent-binding fix).
        const grant = await verifySolidOidcConsentToken(consent, authorizationRequest, env.TOKEN_SIGNING_KEY!);
        if (grant && grant.webid === webid) {
          return { webid: grant.webid, scope: grant.scope };
        }
      }
      // No (or invalid/expired/mismatched) consent proof yet — render the same owner-password
      // prompt `handleIndieAuthConsent`'s form posts to, targeting `/oidc/consent` instead. The
      // client_id/redirect_uri are shown as visible text (not just hidden inputs) so the owner
      // can actually see what they're approving before submitting.
      //
      // The hidden fields are rendered from `authorizationRequest` — the library's own parsed
      // object — rather than from the raw query string. `@dwk/solid-oidc`'s `handleAuthorize`
      // normalizes `redirectUri` (`new URL(...).toString()`, which e.g. adds a trailing slash to
      // a bare origin) and defaults `scope` when absent (`"openid webid"`) before calling this
      // hook; `handleSolidOidcConsent` mints the consent grant from whatever comes back in these
      // form fields, and `verifySolidOidcConsentToken` checks it against the *next* request's
      // freshly-normalized `authorizationRequest`. If the hidden fields echoed the raw query
      // values instead, mint time and verify time would build the grant from different
      // `redirectUri`/`scope` strings and never match — bouncing the owner back to this page
      // forever for any bare-origin `redirect_uri` or request that omits `scope`. Sourcing both
      // from `authorizationRequest` keeps mint and verify derived from the same normalization by
      // construction. `response_type`/`code_challenge_method` are hardcoded rather than echoed:
      // by the time this hook runs, `@dwk/solid-oidc` has already required them to be exactly
      // `"code"`/`"S256"`, so there's no raw value left to disagree with.
      const fields = [
        ["client_id", authorizationRequest.clientId],
        ["redirect_uri", authorizationRequest.redirectUri],
        ["response_type", "code"],
        ["code_challenge", authorizationRequest.codeChallenge],
        ["code_challenge_method", "S256"],
        ["scope", authorizationRequest.scope],
        ...(authorizationRequest.state !== undefined ? [["state", authorizationRequest.state]] : []),
        ...(authorizationRequest.nonce !== undefined ? [["nonce", authorizationRequest.nonce]] : []),
      ]
        .map(([name, value]) => `<input type="hidden" name="${escapeHTML(name)}" value="${escapeHTML(value)}">`)
        .join("\n");
      const body = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Approve sign-in</title></head><body><main>
<h1>Approve sign-in</h1>
<p><strong>${escapeHTML(authorizationRequest.clientId)}</strong> wants to sign in as this pod's owner.</p>
<p>Redirect target: <strong>${escapeHTML(authorizationRequest.redirectUri)}</strong></p>
<form method="post" action="/oidc/consent">
${fields}
<input type="hidden" name="webid" value="${escapeHTML(webid)}">
<label>Site owner password <input name="password" type="password" required autocomplete="current-password" maxlength="512"></label>
<button type="submit">Approve</button>
</form></main></body></html>`;
      return new Response(body, {
        status: 200,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
          "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
          "referrer-policy": "no-referrer",
          "x-content-type-options": "nosniff",
        },
      });
    },
  };
}

/**
 * Solid-OIDC OpenID Provider (identity layer for `@dwk/solid-pod`). Returns 503 when it isn't
 * fully provisioned (`OIDC_SIGNING_KEY` unbound, or the shared `INDIEAUTH_OWNER_PASSWORD`/
 * `TOKEN_SIGNING_KEY`/`AUTH_DB` bindings absent) rather than letting `@dwk/solid-oidc` throw its
 * own loud startup error, matching every other composed handler in this file.
 */
export function handleSolidOidc(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = solidOidcConfig(request, env);
  if (!config) {
    return Promise.resolve(new Response("Solid-OIDC is not configured", { status: 503 }));
  }
  const solidOidc = createSolidOidc(config);
  return solidOidc(request, env as unknown as SolidOidcEnv, ctx);
}

/**
 * Builds `@dwk/solid-pod`'s config from `env`, or `null` when solid-pod isn't fully provisioned
 * (`POD`/`BLOBS` unbound). `issuer`/`jwksUri` trust this same origin's Solid-OIDC identity
 * endpoint (`handleSolidOidc` above, Task 5's `/oidc/jwks`) — no separate cross-service secret,
 * just a URL string pointing back at this same Worker.
 */
function solidPodConfig(request: Request, env: WorkerEnv): SolidPodConfig | null {
  if (!env.POD || !env.BLOBS) return null;
  const baseUrl = new URL(request.url).origin;
  return {
    baseUrl,
    issuer: baseUrl,
    jwksUri: `${baseUrl}/oidc/jwks`,
    owner: `${baseUrl}/profile/card#me`,
  };
}

/**
 * Solid Pod (identity storage layer). Returns 503 when it isn't fully provisioned (`POD`/`BLOBS`
 * unbound) rather than letting `@dwk/solid-pod` throw its own loud startup error, matching every
 * other composed handler in this file.
 */
export function handleSolidPod(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = solidPodConfig(request, env);
  if (!config) {
    return Promise.resolve(new Response("Solid Pod is not configured", { status: 503 }));
  }
  const pod = createSolidPod(config);
  return pod(request, env as unknown as SolidPodEnv, ctx);
}

/**
 * WebDAV façade over the same Solid Pod (RFC 4918 Class 2 — mount as a network drive). Returns
 * 503 when solid-pod isn't provisioned or `WEBDAV_PEPPER` is unbound, matching every other
 * composed handler in this file.
 *
 * `@dwk/solid-pod`'s `SolidPodConfig` has no `pepper` field — unlike the app-password hashing
 * pepper's env-secret shape you might expect from other composed handlers, `WEBDAV_PEPPER` is
 * read directly by the per-pod Durable Object from its own bound `env` (a plain Cloudflare
 * Worker secret binding, visible to the DO regardless of what this front door passes through),
 * not threaded through `createSolidPodWebdav`'s config object. The check below still gates the
 * route on it being set: leaving it unbound is a valid (if weaker) runtime configuration for the
 * package itself, but this composition requires it before exposing `/dav` at all.
 */
export function handleWebdav(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = solidPodConfig(request, env);
  if (!config || !env.WEBDAV_PEPPER) {
    return Promise.resolve(new Response("WebDAV is not configured", { status: 503 }));
  }
  const webdav = createSolidPodWebdav(config);
  return webdav(request, env as unknown as SolidPodEnv, ctx);
}

/**
 * Owner-gated WebDAV app-password mint/list/revoke endpoint (`/dav-credentials`). Same 503
 * contract as `handleWebdav` above.
 */
export function handleWebdavCredentials(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = solidPodConfig(request, env);
  if (!config || !env.WEBDAV_PEPPER) {
    return Promise.resolve(new Response("WebDAV is not configured", { status: 503 }));
  }
  const credentials = createSolidPodWebdavCredentials(config);
  return credentials(request, env as unknown as SolidPodEnv, ctx);
}

/**
 * Solid Pod's R2 garbage-collection Cron Trigger — reclaims blobs orphaned by copy-on-write.
 * No-ops (rather than letting `@dwk/solid-pod`'s handler throw) when `BLOBS` or `GC_DB` is
 * unbound — see the `GC_DB` doc comment on `WorkerEnv` above for why the latter check exists
 * even though it isn't provisioned by anything yet.
 */
function handleSolidPodGcScheduled(
  controller: ScheduledController,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  if (!env.BLOBS || !env.GC_DB) return Promise.resolve();
  const baseUrl = env.SITE_URL ?? "https://example.invalid";
  const gc = createSolidPodGc({ baseUrl, gcSafetyWindowMs: 300_000 });
  return gc(controller, env as unknown as SolidPodGcEnv, ctx);
}

/**
 * Micropub's scopes ("create"/"update"/"delete"/"media") plus Microsub's ("follow"/"channels"/
 * "read", V-4.3 #365) — @dwk/indieauth's constrainScopes drops any requested scope absent from
 * this list, so a client authorizing for Microsub without "follow"/"channels" listed here would
 * silently be granted an empty scope and then fail every Microsub action with
 * `insufficient_scope`. Shared with the RFC 9728 protected-resource metadata (#1577) below so the
 * two documents can't silently drift.
 */
const INDIEAUTH_SCOPES_SUPPORTED = ["create", "update", "delete", "media", "follow", "channels", "read"] as const;

/**
 * How long a Bearer token works. Apps such as Quill never ask for a new one, so a short life would
 * sign the owner out again and again.
 */
const BEARER_TOKEN_LIFETIME_SECONDS = 30 * 24 * 60 * 60;

/**
 * When the owner let in apps that can't make a DPoP proof (#2686), in Unix seconds, or `undefined`
 * while they are kept out. Such an app gets a plain Bearer token, which works for whoever holds it,
 * for Micropub and Microsub only: `/mcp` and everything else still need a bound token. With the
 * setting off again, Micropub and Microsub refuse the Bearer tokens that are already out.
 */
function bearerTokensSince(env: Pick<WorkerEnv, "INDIEAUTH_BEARER_TOKENS_SINCE">): number | undefined {
  return settingSince(env.INDIEAUTH_BEARER_TOKENS_SINCE);
}

/** When the owner turned a setting on, in Unix seconds, from the time that the app writes for it. */
function settingSince(setting: string | undefined): number | undefined {
  const value = setting?.trim() ?? "";
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(value)) return undefined;
  const since = Date.parse(value) / 1000;
  // Also false for a date that doesn't exist (`NaN`).
  return since <= Date.now() / 1000 ? since : undefined;
}

function acceptsBearerTokens(env: Pick<WorkerEnv, "INDIEAUTH_BEARER_TOKENS_SINCE">): boolean {
  return bearerTokensSince(env) !== undefined;
}

/** The `bearerTokensSince` whose earlier tokens this isolate has already revoked, per database. */
const bearerTokensEnded = new WeakMap<D1Database, number>();

/**
 * Revokes the Bearer tokens from before the owner last turned the setting on (#2686). Without this,
 * a copied token would work again as soon as the owner, who turned the setting off to stop it,
 * turned it back on. `/micropub` and `/microsub` wait for it before they read a token, and a failure
 * rejects the request instead of letting an old token through.
 *
 * `@dwk/indieauth` has no call for this, so it relies on that package's `access_tokens` table, in
 * which an unbound token has an empty `jkt`. The "turned off and on again" test in worker.test.ts
 * fails if a new version changes that.
 */
async function endEarlierBearerTokens(env: WorkerEnv): Promise<void> {
  const since = bearerTokensSince(env);
  if (since === undefined) return;
  const db = env.AUTH_DB;
  if (bearerTokensEnded.get(db) === since) return;
  // Creates the table on a site where no app has signed in yet.
  await createIndieAuthStore(env).init();
  await db
    .prepare("UPDATE access_tokens SET revoked = 1 WHERE jkt = '' AND revoked = 0 AND issued_at < ?")
    .bind(since)
    .run();
  bearerTokensEnded.set(db, since);
}

function indieAuthHandler(request: Request, env: WorkerEnv) {
  const baseUrl = new URL(request.url).origin;
  const bearerTokens = acceptsBearerTokens(env);
  return createIndieAuth({
    baseUrl,
    scopesSupported: INDIEAUTH_SCOPES_SUPPORTED,
    // The library ties a Bearer token's life to that of every token. An app that sends a proof
    // keeps the short life it always had.
    ...(bearerTokens && !request.headers.has("DPoP")
      ? {
          accessTokenLifetimeSeconds: BEARER_TOKEN_LIFETIME_SECONDS,
          bearerTokens: { scopes: INDIEAUTH_SCOPES_SUPPORTED },
        }
      : {}),
    resourceIndicatorPolicy(resource) {
      try {
        return new URL(resource).origin === baseUrl;
      } catch {
        return false;
      }
    },
    async approveAuthorization(authorization) {
      const consent = new URL(request.url).searchParams.get("consent");
      if (consent && await verifyConsentToken(consent, authorization, env.TOKEN_SIGNING_KEY)) {
        return {
          me: `${baseUrl}/`,
          scopes: authorization.scopes,
          profile: { url: `${baseUrl}/` },
        };
      }
      return consentPage(authorization, bearerTokens);
    },
  });
}

/**
 * RFC 9728 OAuth 2.0 Protected Resource Metadata (#1577, slice 2 of the #1326 Agent Readiness
 * ladder) — the resource-side counterpart to the RFC 8414 `/.well-known/oauth-authorization-server`
 * document `indieAuthHandler` already serves. Points an agent at this site's own IndieAuth
 * authorization server before it calls the IndieAuth-gated endpoints (Micropub, Microsub, the
 * media endpoint).
 *
 * IndieAuth's endpoints are always live for every site (`AUTH_DB`/`TOKEN_SIGNING_KEY` are
 * required, not optional, on `WorkerEnv`), so — like that document — this one is unconditional and
 * needs no binding checks.
 */
function handleOAuthProtectedResourceMetadata(request: Request, env: WorkerEnv): Response {
  const baseUrl = new URL(request.url).origin;
  const metadata = {
    resource: baseUrl,
    authorization_servers: [baseUrl],
    scopes_supported: INDIEAUTH_SCOPES_SUPPORTED,
    // `@dwk/indieauth` issues DPoP-bound tokens (`token_type: "DPoP"`), and plain Bearer ones only
    // when the owner lets them in (#2686). The algorithms mirror the list that the
    // authorization-server metadata document advertises. `/mcp`'s challenge names this document
    // too, and `/mcp` always needs a bound token: an MCP client that can't make one is refused there
    // even with this setting on.
    ...(acceptsBearerTokens(env)
      ? { bearer_methods_supported: ["header"] }
      : { dpop_bound_access_tokens_required: true }),
    dpop_signing_alg_values_supported: ["ES256", "ES384", "RS256", "PS256"],
  };
  return new Response(JSON.stringify(metadata), {
    headers: { "content-type": "application/json" },
  });
}

/**
 * RFC 9728 §5.1: a protected resource returning `401` should point back at its own
 * protected-resource metadata via `WWW-Authenticate`'s `resource_metadata` parameter — the
 * mechanism an agent uses to find `/.well-known/oauth-protected-resource` straight from a failed
 * request, without already knowing the URL. `@dwk/micropub`/`@dwk/microsub`'s own 401s don't
 * name it (micropub sets a `DPoP algs="…"` challenge without it; microsub sets no header), so
 * `handleMicropub`/`handleMicrosub` wrap their responses through this instead of patching the
 * upstream library. The scheme is `DPoP`, and also `Bearer` when the owner lets in Bearer tokens
 * (#2686), matching `handleOAuthProtectedResourceMetadata`. A non-401 response, or one whose
 * challenge already names `resource_metadata`, passes through unchanged.
 */
function withResourceMetadataChallenge(response: Response, baseUrl: string, env: WorkerEnv): Response {
  if (response.status !== 401) return response;
  const resourceMetadata = `resource_metadata="${baseUrl}/.well-known/oauth-protected-resource"`;
  const existing = response.headers.get("www-authenticate");
  if (existing?.includes("resource_metadata=")) return response;
  const headers = new Headers(response.headers);
  // `@dwk/micropub` 1.0.0-beta.9 sets its own challenge (`DPoP algs="…", error="…"`), so add
  // the parameter to that challenge instead of replacing it. With Bearer tokens on, the challenge
  // can end in a bare `Bearer`, whose first parameter takes a space and no comma.
  const added = existing && `${existing}${/(?:^|\s)Bearer$/.test(existing) ? "" : ","} ${resourceMetadata}`;
  const schemes = acceptsBearerTokens(env) ? ["DPoP", "Bearer"] : ["DPoP"];
  headers.set("www-authenticate", added || schemes.map((scheme) => `${scheme} ${resourceMetadata}`).join(", "));
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

/**
 * Inbound-Webmention receive endpoint (V-3.1, #359).
 *
 * Composes `@dwk/webmention`'s receiver: a form-encoded `POST` of `source` + `target` is
 * validated synchronously (both `http(s)` URLs, distinct, `target` under this origin) and, on
 * success, enqueued to `WEBMENTION_QUEUE` for asynchronous link-verification before a `202`.
 * The heavy work — fetching the source through an SSRF-safe wrapper and confirming it links to
 * the target — happens in the `queue` consumer, keeping the request path cheap and spam-resistant.
 *
 * Returns `503` when inbound Webmention isn't provisioned for this site (no `WEBMENTION_QUEUE`),
 * so a stray request to an un-provisioned site gets a clean "not configured" rather than the
 * library's loud throw. The `/webmention` route is only advertised (`<link rel="webmention">`)
 * once provisioning is on — that discovery wiring is the paired template/Swift follow-up.
 */
function handleWebmentionReceive(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  if (!env.WEBMENTION_QUEUE) {
    return Promise.resolve(new Response("Webmention receiving is not configured", { status: 503 }));
  }
  const baseUrl = new URL(request.url).origin;
  const receiver = createWebmention({ baseUrl });
  const webmentionEnv: WebmentionEnv = {
    WEBMENTION_QUEUE: env.WEBMENTION_QUEUE,
    WEBMENTION_INBOX: env.WEBMENTION_INBOX,
  };
  return receiver(request, webmentionEnv, ctx);
}

/**
 * Queue consumer for asynchronous Webmention verification (V-3.1, #359).
 *
 * For each queued `(source, target)` job, `@dwk/webmention` fetches the source through its
 * SSRF-safe wrapper and upserts a verified mention into the D1 inbox — or removes it when the
 * source no longer links. Acks-without-work (rather than throwing) when the inbox or the site
 * origin isn't provisioned, so an un-provisioned site's stray queue delivery can't wedge the
 * consumer. `SITE_URL` scopes which targets verification accepts; the consumer has no request to
 * derive the origin from, so provisioning supplies it as a plain var.
 */
function handleWebmentionQueue(
  batch: MessageBatch<WebmentionJob>,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  if (!env.WEBMENTION_QUEUE || !env.WEBMENTION_INBOX || !env.SITE_URL) {
    return Promise.resolve();
  }
  const consumer = createWebmentionQueueConsumer({
    baseUrl: env.SITE_URL,
    inbox: createD1Inbox(env.WEBMENTION_INBOX),
    isTrustedVouchDomain: (hostname) => isTrustedVouchDomain(env, hostname),
  });
  const webmentionEnv: WebmentionEnv = {
    WEBMENTION_QUEUE: env.WEBMENTION_QUEUE,
    WEBMENTION_INBOX: env.WEBMENTION_INBOX,
  };
  return consumer(batch, webmentionEnv, ctx);
}

/**
 * Micropub server (V-3.2, #360).
 *
 * Composes `@dwk/micropub`'s create/update/delete endpoint and its R2-backed media endpoint.
 * Requires `@dwk/indieauth` to be active on the same site (catalog `requires`, resolved by
 * `WorkerActivation`) — Micropub authorizes every request against `AUTH_DB`'s issued-token store
 * using the same `TOKEN_SIGNING_KEY` IndieAuth signs tokens with.
 *
 * Returns `503` when Micropub isn't fully provisioned (`MICROPUB_DB`/`MEDIA` unbound, or
 * IndieAuth's `AUTH_DB`/`TOKEN_SIGNING_KEY` unbound) rather than letting `@dwk/micropub` throw
 * its own loud startup error.
 */
function handleMicropub(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  if (!env.MICROPUB_DB || !env.MEDIA || !env.AUTH_DB || !env.TOKEN_SIGNING_KEY) {
    return Promise.resolve(new Response("Micropub is not configured", { status: 503 }));
  }
  const baseUrl = new URL(request.url).origin;
  const micropub = createMicropub({
    baseUrl,
    me: `${baseUrl}/`,
    acceptBearerTokens: acceptsBearerTokens(env),
    // #912: assign a type-aware URL at create time so a synced git file (written under
    // src/content/{collection}/, per MicropubContentSync) renders at the same URL this
    // response's Location header already promised — see post-type-discovery.ts and
    // docs/superpowers/specs/2026-07-24-micropub-content-sync-design.md §1.
    generatePostUrl: postUrls(env.MICROPUB_DB, baseUrl),
  });
  const micropubEnv: MicropubEnv = {
    MEDIA: env.MEDIA,
    MICROPUB_DB: env.MICROPUB_DB,
    AUTH_DB: env.AUTH_DB,
    TOKEN_SIGNING_KEY: env.TOKEN_SIGNING_KEY,
  };
  // Read a *clone taken before* `micropub()` ever reads the original request's body (V-4.1, #363).
  // Cloning an unconsumed Request is always spec-safe; cloning one whose body a library has already
  // read is not a documented-safe operation (workerd happens to tolerate it today, but a future
  // `@dwk/micropub` release that reads the body via a locked stream reader could silently break the
  // fan-out with no visible failure).
  const commandPromise = env.AP_PUBLISH_TOKEN && request.method === "POST"
    ? readMicropubCommand(request.clone())
    : Promise.resolve(null);
  // What the post was before the request: a change is sent to followers only by what it changes.
  const wasPublicPromise = commandPromise.then((command) =>
    command?.action === "change" ? isStoredPostPublic(command.url, env) : false);
  return Promise.all([wasPublicPromise, endEarlierBearerTokens(env)])
    .then(() => micropub(request, micropubEnv, ctx))
    .then(async (response) => {
      const command = response.ok ? await commandPromise : null;
      if (command?.action === "create" && response.status === 201) {
        ctx.waitUntil(fanOutMicropubCreateToActivityPub(command.post, baseUrl, response, env, ctx));
      } else if (command?.action === "change") {
        ctx.waitUntil(sendMicropubChangeToFollowers(command.url, await wasPublicPromise, baseUrl, env, ctx));
      }
      return withResourceMetadataChallenge(response, baseUrl, env);
    });
}

/** What followers get of a Micropub post. */
interface MicropubPost {
  /** The mf2 `content`, `name` and `in-reply-to` values, as the client sent them. */
  content: unknown;
  name: string;
  inReplyTo: string | undefined;
  photos: ExtractedPhoto[];
  /** The mf2 `post-status`: `draft`, or `published` when the client says nothing. */
  status: string;
  /** The mf2 `visibility`, `public` when the client says nothing. */
  visibility: string;
  btoTargets: string[];
}

/** `change` is an update, a delete or an undelete of the post at `url`. */
type MicropubCommand = { action: "create"; post: MicropubPost } | { action: "change"; url: string };

/** The Micropub request that `request` makes, or `null` if followers have nothing to hear about it. */
async function readMicropubCommand(request: Request): Promise<MicropubCommand | null> {
  try {
    if ((request.headers.get("content-type") ?? "").includes("application/json")) {
      const body = (await request.json()) as {
        action?: unknown;
        url?: unknown;
        properties?: Record<string, unknown[] | undefined>;
      };
      if (body.action !== undefined) return changeCommand(body.action, body.url);
      return { action: "create", post: micropubPost(body.properties ?? {}) };
    }
    const form = await request.formData();
    // `@dwk/micropub` takes a form with no action as a create, and a form can also say so itself.
    const action = form.get("action") ?? "create";
    if (action !== "create") return changeCommand(action, form.get("url"));
    // A client can send a property as `name`, `name[]`, `properties[name]` or `properties[name][]`.
    // One walk over the fields, and not one `getAll()` for each spelling, keeps the order in which
    // the client sent them (#1325 review). A photo here is a bare URL: a form has no shape for its
    // alt text (per `@dwk/micropub`'s own `parseFormBody`).
    const values = new Map<string, string[]>();
    for (const [key, value] of form.entries()) {
      if (typeof value !== "string" || value.length === 0) continue;
      const name = key.replace(/^properties\[([^\]]+)\]/, "$1").replace(/\[\]$/, "");
      values.set(name, [...(values.get(name) ?? []), value]);
    }
    const html = values.get("content[html]")?.[0];
    return {
      action: "create",
      post: micropubPost({ ...Object.fromEntries(values), ...(html === undefined ? {} : { content: [{ html }] }) }),
    };
  } catch {
    // Can't recover the post — skip the fan-out rather than publish an empty Note.
    return null;
  }
}

function changeCommand(action: unknown, url: unknown): MicropubCommand | null {
  return (action === "update" || action === "delete" || action === "undelete") && typeof url === "string" && url !== ""
    ? { action: "change", url }
    : null;
}

/** Reads a post from its mf2 properties, as a client sends them or as the database holds them. */
function micropubPost(properties: Readonly<Record<string, readonly unknown[] | undefined>>): MicropubPost {
  const text = (name: string) => {
    const value = properties[name]?.[0];
    return typeof value === "string" ? value.trim() : "";
  };
  return {
    content: properties.content?.[0],
    name: text("name"),
    inReplyTo: extractMf2Url(properties["in-reply-to"]?.[0]),
    photos: extractMf2Photos(properties.photo),
    status: text("post-status") || "published",
    visibility: text("visibility") || "public",
    btoTargets: extractMf2StringList(properties["mp-bto"]),
  };
}

/** The AS2 Public collection IRI — addressing a `to` value every server treats as "everyone". */
const AS2_PUBLIC = "https://www.w3.org/ns/activitystreams#Public";

/**
 * The `to`/`bto` addressing for a Micropub-originated fan-out Note (#1565, §2.4). A restricted
 * post (`visibility: contacts`) must never fall back to public `to` addressing — not even when
 * there is nobody to deliver it to. `@dwk/activitypub`'s outbox handler (`#asOutboxActivity`)
 * only withholds its own public-addressing default when the posted object already carries a
 * `bto` key at all (`input.bto !== undefined`); an *empty* `bto: []` would still satisfy that
 * check but produce an activity with no visible addressing, which the store then treats as
 * unrestricted (`blindRecipients` is empty, so `restricted` comes out `false`) — quietly
 * exposing the restricted post's content in the public outbox collection. So a restricted post
 * with zero linkable targets gets no `bto` key at all: the caller must skip the fan-out entirely
 * (`null`) rather than post an object this package would treat as public.
 *
 * Everything else that is not `published` and `public` is `null` too: a draft, and a post that is
 * `private` or `unlisted`. The outbox is a public list, so a post goes there only when its owner
 * made it public. A value that this function doesn't know counts as not public.
 */
export function resolveFanOutAddressing(
  status: string,
  visibility: string,
  btoTargets: readonly string[],
): { to: string[] } | { bto: string[] } | null {
  if (status !== "published") return null;
  if (visibility === "public") return { to: [AS2_PUBLIC] };
  if (visibility === "contacts" && btoTargets.length > 0) return { bto: [...btoTargets] };
  return null;
}

/**
 * Micropub-to-ActivityPub fan-out (V-4.1, #363): a successful Micropub create becomes a `Note`
 * activity, published through `@dwk/activitypub`'s owner-only publish endpoint
 * (`POST <actor>/outbox`) so it lands in the outbox and fans out to followers. In-process —
 * same Worker script, same invocation this request is already inside, no real network
 * round-trip. Only runs when ActivityPub is provisioned (`AP_PUBLISH_TOKEN` set); activating
 * Micropub alone never attempts to federate. Failure here must never fail the Micropub create
 * response (the post is already saved) — logged and swallowed.
 *
 * `photos` becomes AS2 `attachment` (#1240): media-only Fediverse clients such as Pixelfed
 * render only posts carrying an attachment, so a bare `Note` from `content` alone is invisible
 * to a Pixelfed follower. `@dwk/activitypub`'s outbox wraps the posted object with `{ ...input }`
 * (see its `#asOutboxActivity`), so `attachment` passes through to delivery unmodified — no
 * package-side change needed. Each `Image` also carries `mediaType` (#1770): Pixelfed's inbox
 * validator (`Helpers::verifyAttachments`, `'*.mediaType' => required|in(pixelfed.media_types)`)
 * drops the whole Note without it, while Mastodon, Misskey, and Friendica sniff or HEAD-fetch the
 * type themselves — so the field is derived from the photo URL's extension and omitted, never
 * guessed, when that extension is unknown (see `imageMediaTypeForUrl`). Known Pixelfed caveat,
 * recorded here rather than worked around (#1770's decision, no per-platform code per #1241):
 * Pixelfed's default `media_types` is `image/jpeg,image/jpg,image/png,image/gif`, so a correctly
 * typed `image/webp` attachment — the rendition `anglesite:optimize-images` prefers — is still
 * rejected by a default-configured instance (large instances widen the list). Photos that must
 * reach Pixelfed should be posted as JPEG/PNG; serving a JPEG rendition to the fan-out would need
 * the URL ↔ MIME mapping from the Micropub media endpoint to survive to fan-out time.
 *
 * `visibility`/`btoTargets` drive restricted (`visibility: contacts`) delivery (#1565, §2.4):
 * `btoTargets` are meant to be the actor IRIs of contacts with a linked ActivityPub actor — the
 * Worker has no access to the owner's private `ContactStore` itself (§2.3's deliberate privacy
 * boundary: linked-actor data is never pushed to Worker storage), so a caller resolves that list
 * client-side and carries it on the originating Micropub POST as the ephemeral `mp-bto` command
 * property (see `handleMicropub`'s extraction) — never persisted, since `mp-*` keys are stripped
 * before storage. No caller populates `mp-bto` yet, so restricted posts currently fan out to
 * nobody (see `resolveFanOutAddressing`'s null case) rather than leaking publicly; wiring an
 * actual source for it is follow-up work. Best-effort, honor-system distribution either way:
 * `bto` addressing is a delivery hint, not access control — the Worker's IndieAuth-gated read
 * stays the enforced, canonical copy.
 */
async function fanOutMicropubCreateToActivityPub(
  post: MicropubPost,
  baseUrl: string,
  micropubResponse: Response,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  if (!env.AP_PUBLISH_TOKEN) return;
  // A photo-only create (no caption) must still fan out (#1240, #1325 review) — requiring
  // `content` alone would drop exactly the case this issue exists to fix: a bare photo post
  // with no text is a normal, common shape, and Pixelfed only needs the `attachment` to render.
  if (!hasFediverseContent(post)) return;
  const addressing = resolveFanOutAddressing(post.status, post.visibility, post.btoTargets);
  // Restricted with nobody to deliver to (#1565): never federate this Note at all, rather than
  // let it fall through to any public-addressing default — see `resolveFanOutAddressing`.
  if (!addressing) return;
  const location = micropubResponse.headers.get("location");
  if (!location) return;

  const actorIRI = `${baseUrl}${actorPath(env)}`;
  const note = {
    "@context": "https://www.w3.org/ns/activitystreams",
    // A restricted post keeps the random id that the outbox makes, so nobody can work it out.
    ...("to" in addressing ? { id: await micropubObjectIri(location, actorIRI) } : {}),
    ...micropubNote(post, location, actorIRI),
    // No `cc` naming the followers collection: unlike the convention some AP implementations
    // use for "public post, also cc followers" addressing, @dwk/activitypub's owner-publish
    // outbox handler (`#publish` in its Durable Object) fans out to every current follower's
    // inbox for a *publicly* addressed activity — it never inspects `to`/`cc` beyond that to
    // decide delivery. A `bto`-only activity (no `to` at all, the restricted case above) is
    // delivered individually to its blind recipients instead, with no follower fan-out (#496).
    ...addressing,
  };
  try {
    await postToOutbox(actorIRI, env, ctx, note);
  } catch {
    // Swallow: the Micropub post is already saved; a federation hiccup must not surface as a
    // failure to the Micropub client.
  }
}

/** Whether the post has something that a Fediverse server can show: text or a photo. */
function hasFediverseContent(post: MicropubPost): boolean {
  return mf2ContentHTML(post.content) !== "" || post.photos.length > 0;
}

/** The AS2 fields of the Micropub post at `location`, without its id and its addressing. */
function micropubNote(post: MicropubPost, location: string, actorIRI: string) {
  const { photos } = post;
  // The same post that the site shows as an article: `postUrls` has already decided which it is.
  const isArticle = post.name !== "" && new URL(location).pathname.startsWith("/articles/");
  return {
    type: isArticle ? "Article" : "Note",
    ...(isArticle ? { name: post.name } : {}),
    attributedTo: actorIRI,
    content: mf2ContentHTML(post.content),
    // Without it, other servers show a reply as a post of its own (#1241).
    ...(post.inReplyTo ? { inReplyTo: post.inReplyTo } : {}),
    url: tagFediverseUrl(location, utmCodesArtifact),
    ...(photos.length > 0
      ? {
          attachment: photos.map((photo) => {
            // `mediaType` is what Pixelfed's inbox validator requires on every attachment
            // (#1770) — without it the whole Note is dropped, the very outcome #1240 exists
            // to fix. Omitted (not guessed) when the URL's extension is unrecognized.
            const mediaType = imageMediaTypeForUrl(photo.url);
            return {
              type: "Image",
              url: photo.url,
              ...(mediaType !== undefined ? { mediaType } : {}),
              ...(photo.alt !== undefined ? { name: photo.alt } : {}),
            };
          }),
        }
      : {}),
  };
}

/**
 * The id in the outbox of the Micropub post at `postUrl`. It is made from the address, in the form of
 * the ids that the outbox makes itself, so a later delete finds the post again and nothing has to
 * store which is which. Each post has its own address, also after a delete (`postUrls`).
 */
async function micropubObjectIri(postUrl: string, actorIRI: string): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(postUrl)));
  // RFC 9562 version 8: a UUID with the site's own content.
  hash[6] = (hash[6] & 0x0f) | 0x80;
  hash[8] = (hash[8] & 0x3f) | 0x80;
  const hex = Array.from(hash.subarray(0, 16), (byte) => byte.toString(16).padStart(2, "0")).join("");
  const uuid = hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5");
  return `${actorIRI}/outbox/${uuid}/object`;
}

/** The Micropub post at `url` as the database holds it, or `null` when it is deleted or not there. */
async function storedMicropubPost(url: string, env: WorkerEnv): Promise<MicropubPost | null> {
  if (!env.MICROPUB_DB) return null;
  const record = await createMicropubStore({ MICROPUB_DB: env.MICROPUB_DB }).getPost(url);
  return record && !record.deleted ? micropubPost(record.properties) : null;
}

function isPublicPost(post: MicropubPost | null): post is MicropubPost {
  return post !== null && post.status === "published" && post.visibility === "public";
}

async function isStoredPostPublic(url: string, env: WorkerEnv): Promise<boolean> {
  try {
    return isPublicPost(await storedMicropubPost(url, env));
  } catch {
    return false;
  }
}

/**
 * Tells followers what an update, a delete or an undelete did to the Micropub post at `postUrl`:
 *
 * - The post is now public (the owner published a draft, for example): it goes out as a new post.
 * - The post was public and still is: followers get its new version.
 * - The post is not public now (deleted, a draft again, or for contacts only), or has no text and no
 *   photo left: it is taken back, as an EmDash site does for an article (`retractFromFollowers`).
 *
 * A change or a delete is sent only for a post that the outbox has. For any other, followers would
 * hear about a post that they never got; a post from before {@link micropubObjectIri} has another
 * id, so followers keep it as it is. A post that was taken back does not go out again: its id
 * is a `Tombstone`, and other servers refuse an id that they deleted.
 */
async function sendMicropubChangeToFollowers(
  postUrl: string,
  wasPublic: boolean,
  baseUrl: string,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  try {
    const post = await storedMicropubPost(postUrl, env);
    const actorIRI = `${baseUrl}${actorPath(env)}`;
    const id = await micropubObjectIri(postUrl, actorIRI);
    const outbox = await handleActivityPub(
      new Request(id, { headers: { accept: "application/activity+json" } }), env, ctx);
    const sent = outbox.ok ? ((await outbox.json()) as Record<string, unknown>) : null;
    if (!isPublicPost(post) || !hasFediverseContent(post)) {
      if (sent) await retractFromFollowers(id, env, ctx, baseUrl);
      return;
    }
    const object: Record<string, unknown> = { id, ...micropubNote(post, postUrl, actorIRI), to: [AS2_PUBLIC] };
    const context = { "@context": "https://www.w3.org/ns/activitystreams" };
    if (sent) {
      // The outbox merges an `Update` into the object that it has, field by field, so what the owner
      // removed must be sent as empty, or the outbox goes on serving it.
      const removed = [["attachment", []], ["inReplyTo", null], ["name", null]].filter(([field]) =>
        sent[field as string] !== undefined && object[field as string] === undefined);
      await postToOutbox(actorIRI, env, ctx, {
        ...context,
        type: "Update",
        object: { ...object, ...Object.fromEntries(removed), updated: new Date().toISOString() },
        to: [AS2_PUBLIC],
        cc: [`${actorIRI}/followers`],
      });
    } else if (outbox.status === 404 && !wasPublic) {
      await postToOutbox(actorIRI, env, ctx, { ...context, ...object });
    }
  } catch {
    // Swallow, as for a new post: the change itself is already saved.
  }
}

/**
 * A post published outside the static build, as syndication needs it: an EmDash article, which
 * goes live in EmDash rather than through Publish Site (#2168). `contentHtml` is the rendered
 * body, and its links are the Webmention targets.
 */
export interface PublishedPost {
  /** The post's absolute canonical URL. */
  url: string;
  type: "Article" | "Note";
  name?: string;
  summary?: string;
  contentHtml: string;
  /** ISO 8601. */
  published: string;
  /** ISO 8601: when the post was last changed. Sent with an `Update`. */
  updated?: string;
  image?: { url: string; name?: string };
}

/**
 * What to do with followers on this publish (#2174): post it (`create`), send the post they
 * already have its current version (`update`), or neither. Both name the post's object IRI, which
 * the caller chooses before posting (`newPostObjectIri`), so it can record it first.
 */
export type Federation = { kind: "create"; objectId: string } | { kind: "update"; objectId: string } | null;

/**
 * A new IRI for a post's object, in the actor's outbox like the ones the outbox makes itself
 * (`<outbox>/<uuid>/object`), so the outbox serves it, its `Update`s and its `Tombstone`.
 */
export function newPostObjectIri(origin: string, env: Pick<WorkerEnv, "AP_ACTOR_SLUG">): string {
  return `${origin}${actorPath(env)}/outbox/${crypto.randomUUID()}/object`;
}

/** What `syndicatePublishedPost` did, step by step, for the caller's log. */
export interface SyndicationOutcome {
  /** `skipped`: the caller said not to (already federated); `unavailable`: not provisioned. */
  activityPub: "published" | "updated" | "skipped" | "unavailable" | "failed";
  /**
   * Targets found in the post, and how many of their endpoints accepted the Webmention. `failed`
   * when sending itself threw (none are counted as delivered).
   */
  webmentions: { targets: number; delivered: number; failed?: true };
  websub: "notified" | "unavailable" | "failed";
}

/**
 * Sends a just-published post out (#2168), in-process, from the Worker that serves it: the
 * Worker-side equivalent of the app's post-deploy passes for a post the static build never
 * contained. Each step runs only when its feature is provisioned, and none throws: a step that
 * fails is reported in the outcome, and the others still run.
 *
 * - **ActivityPub:** through the actor's owner-only outbox, as `fanOutMicropubCreateToActivityPub`
 *   does, as `federation` says: a `Create` on the post's first publish, an `Update` of that object
 *   on a later one (#2174), so followers see the edit without being sent the post twice.
 * - **Webmention:** sent to every other site the post links to (`@dwk/webmention`'s sender,
 *   SSRF-guarded). Re-sent on every publish, as Webmention §3.1.4 asks of an updated source, and
 *   recorded in the D1 sent-log when the social database is bound, for a later deletion's resend.
 * - **WebSub:** the hub is told every site feed changed, so subscribers fetch them again.
 *
 * `origin` is the site's canonical origin: the actor IRI followers know, and the host whose own
 * links aren't Webmention targets. `sendWebmentions` replaces `@dwk/webmention`'s sender, for tests.
 */
export async function syndicatePublishedPost(
  post: PublishedPost,
  env: WorkerEnv,
  ctx: ExecutionContext,
  options: { origin: string; federation: Federation; sendWebmentions?: typeof sendWebmentions },
): Promise<SyndicationOutcome> {
  const { origin, federation } = options;
  // Each step reports its own failure, so one that throws never hides another's outcome; the
  // fallbacks are the backstop for a throw outside those reports.
  const [federated, webmentions, websub] = await Promise.all([
    federation
      ? settle(publishToFollowers(post, env, ctx, origin, federation), { activityPub: "failed" as const })
      : Promise.resolve({ activityPub: "skipped" as const }),
    settle(sendPostWebmentions(post, env, origin, options.sendWebmentions ?? sendWebmentions), {
      targets: 0, delivered: 0, failed: true as const,
    }),
    settle(notifyFeedSubscribers(env), "failed" as const),
  ]);
  return { ...federated, webmentions, websub };
}

/**
 * Takes a post back from followers (#2174): a `Delete` of the object its `Create` was given, for
 * an article that was unpublished or deleted. The outbox then serves that object as a
 * `Tombstone`. Never throws.
 */
export async function retractFromFollowers(
  objectId: string,
  env: WorkerEnv,
  ctx: ExecutionContext,
  origin: string,
): Promise<"retracted" | "unavailable" | "failed"> {
  if (!env.AP_PUBLISH_TOKEN || !env.ACTOR) return "unavailable";
  const actorIRI = `${origin}${actorPath(env)}`;
  try {
    const response = await postToOutbox(actorIRI, env, ctx, {
      "@context": "https://www.w3.org/ns/activitystreams",
      type: "Delete",
      // The form that Mastodon sends. Pixelfed ignores a `Delete` whose object is a plain address.
      object: { id: objectId, type: "Tombstone" },
      to: [AS2_PUBLIC],
      cc: [`${actorIRI}/followers`],
    });
    return response.ok ? "retracted" : "failed";
  } catch {
    return "failed";
  }
}

/**
 * Tells the sites a removed post linked to that it is gone (#2221): Webmention §3.1.5's re-send,
 * to every target the D1 sent-log recorded for `url` when it was syndicated. Call it once `url`
 * answers `410 Gone`, so each receiver that re-fetches it drops its mention. `unavailable` when
 * the social database (and so the sent-log) isn't bound. `resend` replaces `@dwk/webmention`'s,
 * for tests.
 */
export async function notifyLinkedSitesOfRemoval(
  url: string,
  env: WorkerEnv,
  options: { resend?: typeof resendForDeletedSource } = {},
): Promise<SyndicationOutcome["webmentions"] | "unavailable"> {
  if (!env.WEBMENTION_INBOX) return "unavailable";
  try {
    const results = await (options.resend ?? resendForDeletedSource)(url, { sentLog: createD1SentLog(env.WEBMENTION_INBOX) });
    return { targets: results.length, delivered: results.filter((result) => result.delivered).length };
  } catch {
    return { targets: 0, delivered: 0, failed: true };
  }
}

/** An owner activity (or bare object) posted to the actor's outbox, in-process. */
function postToOutbox(actorIRI: string, env: WorkerEnv, ctx: ExecutionContext, body: unknown): Promise<Response> {
  const request = new Request(`${actorIRI}/outbox`, {
    method: "POST",
    headers: {
      "content-type": "application/activity+json",
      authorization: `Bearer ${env.AP_PUBLISH_TOKEN}`,
    },
    body: JSON.stringify(body),
  });
  return handleActivityPub(request, env, ctx);
}

/** `promise`'s value, or `fallback` if it rejects. */
async function settle<T>(promise: Promise<T>, fallback: T): Promise<T> {
  try {
    return await promise;
  } catch {
    return fallback;
  }
}

/**
 * The Webmention targets in a post's HTML: its distinct http(s) links to other hosts. A link to
 * the site's own host isn't one; `www.` or another subdomain is a different host, and is.
 */
export async function webmentionTargets(html: string, baseUrl: string, origin: string): Promise<string[]> {
  const host = new URL(origin).host;
  const links = await extractLinks(html, baseUrl);
  return [...new Set(links)].filter((link) => {
    try {
      const url = new URL(link);
      return (url.protocol === "https:" || url.protocol === "http:") && url.host !== host;
    } catch {
      return false;
    }
  });
}

async function publishToFollowers(
  post: PublishedPost,
  env: WorkerEnv,
  ctx: ExecutionContext,
  origin: string,
  federation: NonNullable<Federation>,
): Promise<Pick<SyndicationOutcome, "activityPub">> {
  if (!env.AP_PUBLISH_TOKEN || !env.ACTOR) return { activityPub: "unavailable" };
  const actorIRI = `${origin}${actorPath(env)}`;
  const mediaType = post.image ? imageMediaTypeForUrl(post.image.url) : undefined;
  const object = {
    "@context": "https://www.w3.org/ns/activitystreams",
    id: federation.objectId,
    type: post.type,
    attributedTo: actorIRI,
    ...(post.name ? { name: post.name } : {}),
    ...(post.summary ? { summary: post.summary } : {}),
    content: post.contentHtml,
    url: tagFediverseUrl(post.url, utmCodesArtifact),
    published: post.published,
    ...(post.image
      ? {
          attachment: [
            {
              type: "Image",
              url: post.image.url,
              ...(mediaType !== undefined ? { mediaType } : {}),
              ...(post.image.name ? { name: post.image.name } : {}),
            },
          ],
        }
      : {}),
    // Public: an EmDash site offers no audience-limited posts (external-CMS ADR, Consequences).
    to: [AS2_PUBLIC],
  };
  try {
    if (federation.kind === "update") {
      // The whole current object, under the IRI followers already have; the outbox merges an
      // owner `Update` into the object it serves. Always with `updated`, which servers read as
      // "refresh this": EmDash's edit time, else now.
      const { "@context": _context, ...fields } = object;
      const response = await postToOutbox(actorIRI, env, ctx, {
        "@context": "https://www.w3.org/ns/activitystreams",
        type: "Update",
        object: { ...fields, updated: post.updated ?? new Date().toISOString() },
        to: [AS2_PUBLIC],
        cc: [`${actorIRI}/followers`],
      });
      return { activityPub: response.ok ? "updated" : "failed" };
    }
    const response = await postToOutbox(actorIRI, env, ctx, object);
    return { activityPub: response.ok ? "published" : "failed" };
  } catch {
    return { activityPub: "failed" };
  }
}

async function sendPostWebmentions(
  post: PublishedPost,
  env: WorkerEnv,
  origin: string,
  send: typeof sendWebmentions,
): Promise<SyndicationOutcome["webmentions"]> {
  let targets: string[];
  try {
    targets = await webmentionTargets(post.contentHtml, post.url, origin);
  } catch {
    return { targets: 0, delivered: 0, failed: true };
  }
  if (targets.length === 0) return { targets: 0, delivered: 0 };
  try {
    const results = await send(post.url, targets, {
      ...(env.WEBMENTION_INBOX ? { sentLog: createD1SentLog(env.WEBMENTION_INBOX) } : {}),
    });
    return { targets: targets.length, delivered: results.filter((result) => result.delivered).length };
  } catch {
    return { targets: targets.length, delivered: 0, failed: true };
  }
}

async function notifyFeedSubscribers(env: WorkerEnv): Promise<SyndicationOutcome["websub"]> {
  const origin = siteOrigin(env);
  if (!env.WEBSUB_QUEUE || !env.WEBSUB_DB || !origin) return "unavailable";
  const notify = createPublishNotifier(websubConfig(origin));
  const websubEnv: WebSubEnv = { WEBSUB_DB: env.WEBSUB_DB, WEBSUB_QUEUE: env.WEBSUB_QUEUE };
  try {
    await Promise.all(WEBSUB_TOPIC_PATHS.map((path) => notify(websubEnv, `${origin}${path}`)));
    return "notified";
  } catch {
    return "failed";
  }
}

/**
 * The last part of the actor **IRI** (`/users/site`) for this app's single-actor-per-site model
 * (V-4.1, #363), unless the site came with an actor of its own ({@link resolveActorSlug}).
 * Fixed forever, independent of the WebFinger-visible handle (#1239, design doc
 * `2026-08-04-fediverse-handle-design.md` §"Actor IRI stays /users/site — permanently"):
 * follows, signatures, and caches bind to the IRI, so it must never change even as the owner
 * renames their handle. `@dwk/activitypub` ties one `actor.username` to *both* the IRI and the
 * displayed `preferredUsername` (`resolveConfig`/`deriveIris`), so `activityPubConfig` below
 * always passes this fixed value and `resolvePreferredUsername`'s (possibly different) value
 * is patched onto the served actor document and WebFinger map separately, rather than handed to
 * the package at all. WebFinger (`.well-known/webfinger`, so `@<handle>@domain` search resolves)
 * is composed by `handleWebFinger` below (V-4.4, #366); Mastodon can still follow this actor by
 * pasting its URL directly into search even where WebFinger isn't active.
 */
const DEFAULT_ACTOR_SLUG = "site";

/**
 * RFC 7565 `acct:` userpart ∩ Mastodon remote-username grammar (#1239, design doc §"Owner-chosen
 * username"): case-insensitive `[a-z0-9_]` at both ends, `[a-z0-9_.-]` interior. No length cap
 * beyond WebFinger practicality.
 */
const AP_USERNAME_PATTERN = /^[a-z0-9_](?:[a-z0-9_.-]*[a-z0-9_])?$/i;

/** Whether `value` is a syntactically valid WebFinger local-part per {@link AP_USERNAME_PATTERN}. */
export function isValidApUsername(value: string): boolean {
  return AP_USERNAME_PATTERN.test(value);
}

/**
 * The last part of the actor's address: `env.AP_ACTOR_SLUG` for a site that already had an actor
 * when it came to Anglesite (#2684), else {@link DEFAULT_ACTOR_SLUG}. Other servers save the
 * address, and `@dwk/activitypub` keeps the followers in a Durable Object named after it, so a
 * wrong address is a new account with no followers. An unusable value is therefore `null`, and
 * {@link activityPubConfig} then serves no actor (`503`, which peers retry) instead of falling
 * back to the default. Never lowercased: a path is case-sensitive.
 */
export function resolveActorSlug(env: Pick<WorkerEnv, "AP_ACTOR_SLUG">): string | null {
  const slug = env.AP_ACTOR_SLUG?.trim();
  if (!slug) return DEFAULT_ACTOR_SLUG;
  return isValidApUsername(slug) ? slug : null;
}

/**
 * The path of the actor's address. With an unusable slug nothing is served or sent from it, since
 * every caller goes through {@link activityPubConfig}.
 */
function actorPath(env: Pick<WorkerEnv, "AP_ACTOR_SLUG">): string {
  return `/users/${resolveActorSlug(env) ?? DEFAULT_ACTOR_SLUG}`;
}

/**
 * The optional Ed25519 key from `env.AP_INTEGRITY_KEY` (#2684), a private JWK as JSON, for proofs
 * on what the actor sends (FEP-8b32). Anglesite doesn't make one; a site that came with one keeps
 * it. Followers don't depend on it, and `@dwk/activitypub` throws on a bad key, which would take
 * the whole actor down, so an unusable value only means no proofs.
 */
export function resolveIntegrityKey(env: Pick<WorkerEnv, "AP_INTEGRITY_KEY">): JsonWebKey | undefined {
  if (!env.AP_INTEGRITY_KEY) return undefined;
  try {
    const key = JSON.parse(env.AP_INTEGRITY_KEY) as JsonWebKey | null;
    const isKeyPart = (value: unknown) => typeof value === "string" && /^[A-Za-z0-9_-]{43}$/.test(value);
    if (key?.kty === "OKP" && key.crv === "Ed25519" && isKeyPart(key.x) && isKeyPart(key.d)) return key;
  } catch {
    // Not JSON: the same as any other unusable key.
  }
  console.error("activitypub: AP_INTEGRITY_KEY is not an Ed25519 private JWK, so posts carry no proof");
  return undefined;
}

/**
 * The options for push notifications to Mastodon apps, from `env.WEB_PUSH_KEY`. As with
 * {@link resolveIntegrityKey}, an unusable key means no notifications, and not a dead actor.
 */
export function resolveWebPush(env: Pick<WorkerEnv, "WEB_PUSH_KEY">, contact: string): ActivityPubConfig["webPush"] {
  if (!env.WEB_PUSH_KEY) return undefined;
  try {
    const key = JSON.parse(env.WEB_PUSH_KEY) as JsonWebKey | null;
    const isKeyPart = (value: unknown) => typeof value === "string" && /^[A-Za-z0-9_-]{43}$/.test(value);
    if (key?.kty === "EC" && key.crv === "P-256" && isKeyPart(key.x) && isKeyPart(key.y) && isKeyPart(key.d)) {
      return { privateKey: key, contact };
    }
  } catch {
    // Not JSON: the same as any other unusable key.
  }
  console.error("activitypub: WEB_PUSH_KEY is not a P-256 private JWK, so apps get no notifications");
  return undefined;
}

/** `env.AP_PUBLISHED`, when it is a date. */
function joinDate(env: Pick<WorkerEnv, "AP_PUBLISHED">): string | undefined {
  const time = Date.parse(env.AP_PUBLISHED ?? "");
  return Number.isNaN(time) ? undefined : new Date(time).toISOString();
}

/**
 * The default `preferredUsername`: the serving origin's hostname with a leading `www.` stripped
 * (design doc §"The default: domain as username"). Needs no configuration — the caller already
 * has `baseUrl`'s host from the request origin.
 */
export function defaultApUsername(host: string): string {
  return host.startsWith("www.") ? host.slice(4) : host;
}

/**
 * Resolve the WebFinger-visible `preferredUsername`: `env.AP_USERNAME`, re-validated at request
 * time — because `.site-config` is hand-editable, a stray edit must degrade to the default handle
 * rather than produce a malformed `acct:` resource or actor document (design doc §"Validation") —
 * falling back to {@link defaultApUsername} when unset, blank, or invalid. Never affects the actor
 * IRI; see {@link DEFAULT_ACTOR_SLUG}.
 *
 * Lowercased before returning: the grammar is explicitly case-insensitive (design doc
 * §"Validation"), but the WebFinger resource map below is a plain object keyed by the exact
 * `acct:` string, and `@dwk/webfinger`'s own resource normalization only lowercases the *host*
 * half of a queried `acct:` resource, deliberately leaving the local part case-sensitive per RFC
 * 7565 (`resource.ts`'s doc comment). Left un-normalized, a mixed-case override (`AP_USERNAME=Alice`)
 * would only resolve at that exact casing — undiscoverable via the lowercase `acct:` lookup
 * conventional Fediverse clients (and this file's own alias entries) use.
 */
export function resolvePreferredUsername(env: WorkerEnv, host: string): string {
  const fallback = defaultApUsername(host);
  const override = env.AP_USERNAME?.trim();
  if (!override || !isValidApUsername(override)) return fallback;
  return override.toLowerCase();
}

/**
 * Resolve the actor's avatar URL from `env.AP_ICON` (#1771): an absolute `http(s)` URL is passed
 * through, a root-relative path (the app's default, `/apple-touch-icon.png`) is resolved
 * against the serving origin — so the federated avatar always points at the host the actor is
 * being fetched from, even before the app has ever learned the site's public URL. Unset, blank,
 * unparseable, or any non-`http(s)` scheme yields `undefined` (no `icon` at all): `.site-config`
 * is hand-editable, so a stray `javascript:`/`data:` value must degrade to "no avatar" rather
 * than land in a document every peer fetches — the same request-time defense-in-depth posture
 * `resolvePreferredUsername` takes for `AP_USERNAME`.
 */
export function resolveApIcon(env: WorkerEnv, baseUrl: string): string | undefined {
  return resolveImageUrl(env.AP_ICON, baseUrl);
}

/** The rules of {@link resolveApIcon}, for any picture on the actor. */
function resolveImageUrl(value: string | undefined, baseUrl: string): string | undefined {
  const raw = value?.trim();
  if (!raw) return undefined;
  let url: URL;
  try {
    url = new URL(raw, baseUrl);
  } catch {
    return undefined;
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") return undefined;
  return url.href;
}

/**
 * The owner's old accounts from `env.AP_ALSO_KNOWN_AS` (#2568), for the actor's `alsoKnownAs`.
 * Mastodon moves followers here only from an account on this list. Each IRI is passed through as
 * written, because peers compare it as an exact string. An entry that is not an absolute
 * `http(s)` URL is dropped: `.site-config` is hand-editable, and `@dwk/activitypub` throws on a
 * bad alias, which would take the whole actor down. No usable entry yields `undefined`.
 */
export function resolveAlsoKnownAs(env: WorkerEnv): string[] | undefined {
  const aliases = (env.AP_ALSO_KNOWN_AS ?? "")
    .split(",")
    .map((iri) => iri.trim())
    .filter((iri) => URL.canParse(iri) && /^https?:$/.test(new URL(iri).protocol));
  return aliases.length > 0 ? [...new Set(aliases)] : undefined;
}

/** The most links a profile can have. Mastodon shows four; some servers allow more. */
const MAX_PROFILE_FIELDS = 20;

/**
 * The bio, banner and links from `env.AP_PROFILE` (#2671): `{ summary, image, fields }`, where
 * `summary` is plain text, `image` follows {@link resolveApIcon}'s rules, and each field is
 * `{ name, value }`. The app writes it from `anglesite.json`, which can be edited by hand, and
 * `@dwk/activitypub` throws on a bad banner or field, which would take the whole actor down. So
 * anything unusable is left out, one part at a time.
 */
export function resolveApProfile(
  env: WorkerEnv,
  baseUrl: string,
): Pick<ActivityPubConfig["actor"], "summary" | "image" | "fields"> {
  let profile: Record<string, unknown>;
  try {
    const parsed: unknown = JSON.parse(env.AP_PROFILE ?? "{}");
    if (typeof parsed !== "object" || parsed === null) return {};
    profile = parsed as Record<string, unknown>;
  } catch {
    return {};
  }
  const text = (value: unknown) => (typeof value === "string" ? value.trim() : "");
  const hasCredentials = (value: string) => {
    if (!URL.canParse(value)) return false;
    const { username, password } = new URL(value);
    return username !== "" || password !== "";
  };

  const summary = text(profile.summary);
  const image = resolveImageUrl(text(profile.image), baseUrl);
  const fields = (Array.isArray(profile.fields) ? profile.fields : [])
    .map((field) => ({ name: text(field?.name), value: text(field?.value) }))
    .filter(({ name, value }) => name !== "" && value !== "" && !hasCredentials(value))
    .slice(0, MAX_PROFILE_FIELDS);
  return {
    ...(summary ? { summary: bioHtml(summary) } : {}),
    ...(image && !hasCredentials(image) ? { image } : {}),
    ...(fields.length > 0 ? { fields } : {}),
  };
}

/** Plain text as the HTML that a peer expects in `summary`: a blank line starts a paragraph. */
function bioHtml(bio: string): string {
  const escaped = bio
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
  return escaped
    .split(/\n[ \t]*\n\s*/)
    .map((paragraph) => `<p>${paragraph.replace(/\n/g, "<br>")}</p>`)
    .join("");
}

/**
 * Exported for `worker.test.ts` — a pure, synchronous mapping from `env` to
 * `@dwk/activitypub`'s config shape, so the `AP_ACTOR_TYPE`/`AP_MODERATORS` wiring (V-5.1b, #907),
 * the `AP_ICON` avatar (#1771), the `AP_ALSO_KNOWN_AS` list (#2568) and the `AP_PROFILE` text and
 * banner (#2671) are testable without standing up a real Durable Object.
 */
export function activityPubConfig(request: Request, env: WorkerEnv): ActivityPubConfig | null {
  const slug = resolveActorSlug(env);
  if (!env.ACTOR || !env.AP_PRIVATE_KEY || !env.AP_PUBLIC_KEY || !slug) return null;
  const baseUrl = new URL(request.url).origin;
  const isGroup = env.AP_ACTOR_TYPE === "Group";
  const config: ActivityPubConfig = {
    baseUrl,
    actor: {
      username: slug,
      name: env.AP_DISPLAY_NAME ?? new URL(baseUrl).hostname,
      summary: `Posts from ${new URL(baseUrl).hostname}`,
      type: isGroup ? "Group" : undefined,
      // @dwk/activitypub renders this as `icon: { type: "Image", url }` and omits `icon`
      // entirely when undefined.
      icon: resolveApIcon(env, baseUrl),
      alsoKnownAs: resolveAlsoKnownAs(env),
      published: joinDate(env),
      ...resolveApProfile(env, baseUrl),
    },
    // Only meaningful for a Group actor — @dwk/activitypub ignores this for a Person, but the
    // check here also guards against a stray AP_MODERATORS on an otherwise-Person site.
    moderators: isGroup && env.AP_MODERATORS
      ? env.AP_MODERATORS.split(",").filter((iri) => iri.length > 0)
      : undefined,
    publicKeyPem: env.AP_PUBLIC_KEY,
    privateKeyPem: env.AP_PRIVATE_KEY,
    publishToken: env.AP_PUBLISH_TOKEN,
    integrityKey: resolveIntegrityKey(env),
    // A profile change from a Mastodon app is stored with the actor, and wins over the values above.
    // When the owner turns the setting off, followers get the values above again.
    editableProfile: hasMastodonApi(env) && hasMastodonWrites(env),
    webPush: hasMastodonApi(env) && env.AUTH_DB ? resolveWebPush(env, `${baseUrl}/`) : undefined,
    // The package's shared-inbox route (POST /inbox at the origin root) collides with this
    // app's existing inbox-capture feature (#587, a public "visitor sends a message" form —
    // an unrelated concept already serving that exact path). Disabling it means inbound
    // federated deliveries go to the actor-specific /users/site/inbox instead, which is
    // equally valid ActivityPub — just without an optional batching optimization for
    // high-volume peers, irrelevant for a single-actor personal site. Only a site whose actor
    // already named a shared inbox keeps it (#2684): peers that follow it still send there, and
    // `isSharedInboxDelivery` tells the two kinds of request apart.
    sharedInbox: hasSharedInbox(env),
  };
  const signedUrl = originalUrls.get(request);
  if (!signedUrl) return config;
  return {
    ...config,
    // An RFC 9421 signature covers the whole address that the other server sent the delivery to.
    verifyInboxSignature: (inbox) => {
      const { keyResolver, clockSkewSeconds, now } = resolveConfig(config);
      return verifyInboxSignature({ ...inbox, url: signedUrl }, keyResolver, { clockSkewSeconds, now });
    },
  };
}

/** Whether this site keeps the shared inbox at `/inbox` that its actor had (#2684). */
function hasSharedInbox(env: Pick<WorkerEnv, "AP_SHARED_INBOX">): boolean {
  return env.AP_SHARED_INBOX?.trim() === "true";
}

/**
 * Whether a `POST /inbox` is another server's delivery and not a visitor's message (#2684). The
 * ActivityPub media types settle it: the visitor form sends none of them, and ActivityPub requires
 * one of them on a delivery.
 */
export function isSharedInboxDelivery(request: Request, env: Pick<WorkerEnv, "AP_SHARED_INBOX">): boolean {
  if (!hasSharedInbox(env)) return false;
  const mediaType = (request.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();
  return mediaType === "application/activity+json" || mediaType === "application/ld+json";
}

/**
 * Rewrites the served actor document's `preferredUsername` (and FEP-2c59 `webfinger` back-link)
 * from the actor's slug to the resolved, possibly-overridden handle (#1239). Necessary
 * because `@dwk/activitypub` derives both the actor IRI and these two fields from one
 * `actor.username` (see {@link DEFAULT_ACTOR_SLUG}'s doc comment) — this package has no seam to
 * decouple them, so the one JSON field pair is patched on the response rather than the package's
 * routing forked. A no-op for every other route (inbox, outbox, collections, NodeInfo, …), for a
 * non-`GET`/`HEAD` request, and for a non-2xx response.
 */
async function withPreferredUsername(
  request: Request,
  response: Response,
  actorPath: string,
  preferredUsername: string,
  host: string,
): Promise<Response> {
  const method = request.method.toUpperCase();
  if (
    new URL(request.url).pathname !== actorPath ||
    (method !== "GET" && method !== "HEAD") ||
    !response.ok
  ) {
    return response;
  }
  if (method === "HEAD") return response;
  const doc = (await response.json()) as Record<string, unknown>;
  setHandle(doc, preferredUsername, host);
  const headers = new Headers(response.headers);
  headers.delete("content-length");
  return new Response(JSON.stringify(doc), { status: response.status, headers });
}

function setHandle(actor: Record<string, unknown>, preferredUsername: string, host: string): void {
  actor.preferredUsername = preferredUsername;
  if (typeof actor.webfinger === "string") {
    actor.webfinger = `acct:${preferredUsername}@${host}`;
  }
}

type ActorNamespace = NonNullable<WorkerEnv["ACTOR"]>;

/** `withHandleInProfileReports`' results. `@dwk/activitypub` limits its reports per namespace object. */
const handleNamespaces = new WeakMap<ActorNamespace, Map<string, ActorNamespace>>();

/**
 * `actor`, with the handle in the profile that `@dwk/activitypub` stores through it (#2687). The
 * package sends that copy to all followers when the profile changes, and it has the same wrong
 * handle that {@link withPreferredUsername} corrects in the served document: followers would see
 * the account as `site`.
 */
export function withHandleInProfileReports(
  actor: ActorNamespace,
  preferredUsername: string,
  host: string,
): ActorNamespace {
  const handle = `${preferredUsername}@${host}`;
  const known = handleNamespaces.get(actor) ?? new Map<string, ActorNamespace>();
  handleNamespaces.set(actor, known);
  const existing = known.get(handle);
  if (existing) return existing;
  // The package's front door calls only these two methods, and only `fetch` on the stub.
  const wrapped = {
    idFromName: (name: string) => actor.idFromName(name),
    get: (id: DurableObjectId) => ({
      async fetch(request: Request): Promise<Response> {
        if (!new URL(request.url).pathname.endsWith("/__profile")) return actor.get(id).fetch(request);
        const report = (await request.json()) as { document: Record<string, unknown> };
        setHandle(report.document, preferredUsername, host);
        return actor.get(id).fetch(new Request(request, { body: JSON.stringify(report) }));
      },
    }),
  } as unknown as ActorNamespace;
  known.set(handle, wrapped);
  return wrapped;
}

/**
 * ActivityPub actor (V-4.1, #363).
 *
 * Composes `@dwk/activitypub`'s actor document, follower/following/outbox collections, and
 * signed server-to-server inbox — the Fediverse-facing half of this site. Returns 503 when
 * ActivityPub isn't fully provisioned (`ACTOR`/`AP_PRIVATE_KEY`/`AP_PUBLIC_KEY` unbound) rather
 * than letting `@dwk/activitypub` throw its own loud startup error, matching every other
 * composed handler in this file. The served actor document's `preferredUsername` is patched to
 * the resolved handle post hoc — see {@link withPreferredUsername}.
 */
function handleActivityPub(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = activityPubConfig(request, env);
  if (!config) {
    return Promise.resolve(new Response("ActivityPub is not configured", { status: 503 }));
  }
  const baseUrl = new URL(request.url).origin;
  const host = new URL(baseUrl).hostname;
  const preferredUsername = resolvePreferredUsername(env, host);
  const activitypub = createActivityPub(config);
  const namedEnv = { ...env, ACTOR: env.ACTOR && withHandleInProfileReports(env.ACTOR, preferredUsername, host) };
  return activitypub(request, namedEnv as unknown as ActivityPubEnv, ctx).then((response) =>
    withPreferredUsername(request, response, actorPath(env), preferredUsername, host),
  );
}

type MastodonConfig = ActivitypubMastodonApiOptions["mastodonConfig"];
type MastodonAuthorizationRequest = Parameters<MastodonConfig["approveAuthorization"]>[0];

/** Mastodon's redirect address for an app that has none: the page shows the code to copy. */
const MASTODON_OOB_REDIRECT = "urn:ietf:wg:oauth:2.0:oob";

/**
 * A Mastodon app's sign-in request, as the fields of the approval form. `@dwk/mastodon-api` leaves
 * the PKCE challenge out of what it gives its approval hook, so that one comes from the address.
 */
function mastodonGrantFields(
  request: MastodonAuthorizationRequest,
  codeChallenge: string,
  env: Pick<WorkerEnv, "MASTODON_API_WRITES_SINCE">,
): Record<string, string> {
  return {
    client_id: request.clientId,
    redirect_uri: request.redirectUri,
    response_type: "code",
    scope: request.scope,
    ...(request.state !== undefined ? { state: request.state } : {}),
    ...(codeChallenge ? { code_challenge: codeChallenge, code_challenge_method: "S256" } : {}),
    // What the page says that the app can do. When that is different by the time the owner approves,
    // the proof doesn't match and the owner sees the page again.
    changes_since: mastodonWritesSince(env),
  };
}

function mastodonConsentMessage(expiresAt: number, fields: Record<string, string>) {
  const names = ["client_id", "redirect_uri", "scope", "state", "code_challenge", "changes_since"];
  return new TextEncoder().encode(JSON.stringify([expiresAt, ...names.map((name) => fields[name] ?? "")]));
}

/**
 * Signs a short-lived proof that the owner approved exactly the sign-in in `fields`. It has a key
 * of its own, so a proof for this server can't approve a sign-in at the site's other two.
 */
export async function createMastodonConsentToken(
  fields: Record<string, string>,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<string> {
  const expiresAt = now + CONSENT_TTL_SECONDS;
  const key = await deriveKey(signingKey, "mastodon-consent-token");
  const signature = await crypto.subtle.sign("HMAC", key, mastodonConsentMessage(expiresAt, fields));
  return `${expiresAt}.${base64url(new Uint8Array(signature))}`;
}

/** Whether `token` from `createMastodonConsentToken` is for exactly the sign-in in `fields`. */
export async function verifyMastodonConsentToken(
  token: string,
  fields: Record<string, string>,
  signingKey: string,
  now = Math.floor(Date.now() / 1000),
): Promise<boolean> {
  const match = /^(\d{1,12})\.([A-Za-z0-9_-]{43})$/.exec(token);
  const signature = match && decodeBase64url(match[2]);
  if (!match || !signature || Number(match[1]) <= now) return false;
  const key = await deriveKey(signingKey, "mastodon-consent-token");
  return crypto.subtle.verify("HMAC", key, signature, mastodonConsentMessage(Number(match[1]), fields));
}

/** Whether an app asks for one of Mastodon's scopes for changes, whole or in parts such as `write:statuses`. */
const asksForChanges = (scopes: readonly string[]) => scopes.some((scope) => /^(?:write|follow)(?::|$)/.test(scope));

/** What an app with these scopes can do, for the approval page. */
function mastodonAccess(scopes: readonly string[], env: Pick<WorkerEnv, "MASTODON_API_WRITES_SINCE">): string {
  if (scopes.length > 0 && scopes.every((scope) => scope === "profile")) {
    return "see this account's name, address and picture. It can't read posts or change anything.";
  }
  const reads = "read this site's fediverse account: its timeline, notifications and posts";
  return hasMastodonWrites(env) && asksForChanges(scopes)
    ? `${reads}. It also wants to <strong>post, reply, follow, report, block accounts or whole servers, and change the profile</strong> as this account.`
    : `${reads}. It can't post or change anything.`;
}

/** The page where the owner approves a Mastodon app (#2687). */
function mastodonConsentPage(
  request: MastodonAuthorizationRequest,
  fields: Record<string, string>,
  env: Pick<WorkerEnv, "MASTODON_API_WRITES_SINCE">,
): Response {
  const hidden = Object.entries(fields)
    .map(([name, value]) => `<input type="hidden" name="${escapeHTML(name)}" value="${escapeHTML(value)}">`)
    .join("\n");
  const isOutOfBand = request.redirectUri === MASTODON_OOB_REDIRECT;
  // Any app can register here under any name, so the page also says where the approval goes.
  const target = isOutOfBand
    ? "You will get a code to copy into the app."
    : `You will be sent back to <strong>${escapeHTML(request.redirectUri)}</strong>.`;
  const body = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Approve sign-in</title></head><body><main>
<h1>Approve sign-in</h1>
<p>An app that calls itself <strong>${escapeHTML(request.clientName)}</strong> wants to ${mastodonAccess(request.scopes, env)}</p>
<p>${target}</p>
<p>The app keeps this access until it signs out, or until you sign out every app with the box below.</p>
<form method="post" action="/oauth/consent">
${hidden}
<p><label><input name="sign_out_others" type="checkbox" value="1"> Sign out every other app that uses this account</label></p>
<label>Site owner password <input name="password" type="password" required autocomplete="current-password" maxlength="512"></label>
<button type="submit">Approve</button>
</form></main></body></html>`;
  // Chrome applies `form-action` to each redirect after the submit, and approval ends at the app's
  // own address. A phone app's is a scheme such as `icecubesapp:`, which has no origin to name.
  let formAction = "'self'";
  if (!isOutOfBand) {
    const { origin, protocol } = new URL(request.redirectUri);
    formAction += ` ${origin === "null" ? protocol : origin}`;
  }
  return new Response(body, {
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "content-security-policy": `default-src 'none'; form-action ${formAction}; base-uri 'none'; frame-ancestors 'none'`,
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff",
    },
  });
}

/** Sign-in for a contact with a Bluesky handle (#1237). A plain 404 while the owner has it off. */
async function handleAccountSignIn(request: Request, env: WorkerEnv, ctx: ExecutionContext): Promise<Response> {
  const { origin, pathname } = new URL(request.url);
  if (
    offersAtprotoSignIn(request, env)
    && pathname === ATPROTO_LOGIN_PATH
    // The package refuses a form of another website. Not counted, or that website could use up the
    // visitor's attempts.
    && isSameOriginRequest(request, origin)
    && await isSignInRateLimited(request, env, "atproto-sign-in", ACCOUNT_SIGN_IN_MAX_PER_WINDOW)
  ) {
    return new Response("Too Many Requests", { status: 429 });
  }
  return (await handleAtprotoSignIn(request, env, ctx)) ?? notFound();
}

/** Whether the owner lets Mastodon apps in (#2687). */
function hasMastodonApi(env: Pick<WorkerEnv, "MASTODON_API">): boolean {
  return env.MASTODON_API?.trim() === "true";
}

/** Since when a Mastodon app can also make changes, as the app wrote it. Empty while it can't. */
function mastodonWritesSince(env: Pick<WorkerEnv, "MASTODON_API_WRITES_SINCE">): string {
  return settingSince(env.MASTODON_API_WRITES_SINCE) === undefined ? "" : (env.MASTODON_API_WRITES_SINCE ?? "").trim();
}

/** Whether a Mastodon app can also make changes, if the owner approved it for `write` or `follow`. */
function hasMastodonWrites(env: Pick<WorkerEnv, "MASTODON_API_WRITES_SINCE">): boolean {
  return mastodonWritesSince(env) !== "";
}

/** The databases that have `anglesite_settings_seen`, as far as this isolate knows. */
const hasSettingsSeen = new WeakSet<D1Database>();

/** The table with the last value of a setting that the Worker acted on. */
async function ensureSettingsSeen(db: D1Database): Promise<void> {
  if (hasSettingsSeen.has(db)) return;
  await db.prepare("CREATE TABLE IF NOT EXISTS anglesite_settings_seen (name TEXT PRIMARY KEY, value TEXT NOT NULL)").run();
  hasSettingsSeen.add(db);
}

/**
 * Signs out the apps that the owner approved while the API was read-only (or before the owner last
 * turned changes on). Most apps ask for `write` at every sign-in, and the approval page then said
 * that they can't change anything, so such an approval must not become one for changes. An app that
 * asked only to read stays signed in.
 *
 * It runs once for each value of the setting, at the first request after the publish that brings it,
 * and the database remembers the value. The time itself can't be the limit: the owner can turn the
 * setting on long before that publish. Every request asks the database, not this isolate's memory,
 * because an earlier version of the site, with its setting, can come back. A failure rejects the
 * request.
 *
 * `@dwk/mastodon-api` has no call for this, so it relies on that package's tables. A test in
 * worker.test.ts fails if a new version changes them.
 */
async function endReadOnlyApprovals(db: D1Database, setting: string): Promise<void> {
  await ensureSettingsSeen(db);
  const seen = await db
    .prepare("SELECT value FROM anglesite_settings_seen WHERE name = 'mastodon-writes'")
    .first<string>("value");
  if (seen === setting) return;
  const isNew = "NOT EXISTS (SELECT 1 FROM anglesite_settings_seen WHERE name = 'mastodon-writes' AND value = ?)";
  const { results: tables } = await db
    .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('mastodon_tokens', 'mastodon_codes')")
    .all<{ name: string }>();
  // One transaction, so two first requests can't sign out an app that was approved between them.
  await db.batch([
    // Neither table is there on a site where no app has signed in yet.
    ...(tables.length === 2
      ? [
          db.prepare(
            `UPDATE mastodon_tokens SET revoked = 1
              WHERE revoked = 0 AND account_id IS NOT NULL
                AND (scope LIKE '%write%' OR scope LIKE '%follow%') AND ${isNew}`,
          ).bind(setting),
          db.prepare(`UPDATE mastodon_codes SET used = 1 WHERE used = 0 AND ${isNew}`).bind(setting),
        ]
      : []),
    db.prepare("INSERT OR REPLACE INTO anglesite_settings_seen (name, value) VALUES ('mastodon-writes', ?)").bind(setting),
  ]);
}

/**
 * Makes every value of the setting new again, for {@link endReadOnlyApprovals}. The Worker calls it
 * before an approval while the API is read-only. Without it, the value from before could come back
 * with an earlier version of the site, and that approval would be one for changes.
 */
async function forgetMastodonWrites(db: D1Database): Promise<void> {
  await ensureSettingsSeen(db);
  await db.prepare("DELETE FROM anglesite_settings_seen WHERE name = 'mastodon-writes'").run();
}

/**
 * Whether the owner can sign in, to approve a Mastodon app or on `/authorize_interaction`: the owner's
 * password, the signing key, and the store for the limit on attempts.
 */
function canSignInOwner<E extends WorkerEnv>(
  env: E,
): env is E & Required<Pick<WorkerEnv, "INDIEAUTH_OWNER_PASSWORD" | "TOKEN_SIGNING_KEY" | "SOCIAL_KV">> {
  return Boolean(env.INDIEAUTH_OWNER_PASSWORD && env.TOKEN_SIGNING_KEY && env.SOCIAL_KV);
}

/**
 * The owner's answer on {@link mastodonConsentPage}, with the owner password that approves every
 * other sign-in to this site. It goes back to `/oauth/authorize` with a signed proof.
 */
export async function handleMastodonConsent(request: Request, env: WorkerEnv): Promise<Response> {
  if (!hasMastodonApi(env)) return notFound();
  if (!canSignInOwner(env) || !env.AUTH_DB) {
    return new Response("Sign-in for Mastodon apps is not configured", { status: 503 });
  }
  if (await isConsentRateLimited(request, env)) return new Response("Too Many Requests", { status: 429 });
  if (hasMastodonWrites(env)) await endReadOnlyApprovals(env.AUTH_DB, mastodonWritesSince(env));
  const form = await readBoundedForm(request);
  if (!form) return new Response("Invalid consent form", { status: 400 });
  if (!(await secretsMatch(form.get("password") ?? "", env.INDIEAUTH_OWNER_PASSWORD, env.TOKEN_SIGNING_KEY))) {
    console.warn(JSON.stringify({ event: "mastodon_api.consent_rejected", reason: "password_invalid" }));
    return new Response("Invalid site owner password", { status: 401 });
  }
  if (form.get("sign_out_others") === "1") {
    // The tokens have no end date and `/oauth/revoke` needs the token itself, so this is how the
    // owner stops a copied one. `@dwk/mastodon-api` has no call for it. Its table is there: it made
    // it when the app registered. An approved app that has not yet fetched its token has a code.
    await env.AUTH_DB.batch([
      env.AUTH_DB.prepare("UPDATE mastodon_codes SET used = 1 WHERE used = 0"),
      env.AUTH_DB.prepare("UPDATE mastodon_tokens SET revoked = 1 WHERE revoked = 0"),
    ]);
  }

  const fields: Record<string, string> = {};
  for (const name of ["client_id", "redirect_uri", "response_type", "scope", "state", "code_challenge", "code_challenge_method"]) {
    const value = form.get(name);
    if (value !== null) fields[name] = value;
  }
  const changesSince = form.get("changes_since") ?? "";
  const authorize = new URL("/oauth/authorize", new URL(request.url).origin);
  authorize.search = new URLSearchParams({
    ...fields,
    consent: await createMastodonConsentToken({ ...fields, changes_since: changesSince }, env.TOKEN_SIGNING_KEY),
  }).toString();
  return Response.redirect(authorize.toString(), 303);
}

/**
 * Mastodon's client API (#2687): lets the owner read this actor's timeline, notifications and
 * posts in a Mastodon app such as Ice Cubes. With `MASTODON_API_WRITES_SINCE`, an app that the
 * owner approved for it can also post, follow and change the profile. Such a post is on the
 * fediverse only; a post for the site itself comes through Micropub or the Anglesite app.
 *
 * It answers 404 while it is off, unlike the other handlers in this file: other servers and apps
 * try `/api/v1/instance` on any address, and a 503 tells them to come back.
 */
async function handleMastodonApi(request: Request, env: WorkerEnv, ctx: ExecutionContext): Promise<Response> {
  if (!hasMastodonApi(env)) return notFound();
  const config = activityPubConfig(request, env);
  if (!config || !env.ACTOR || !env.AUTH_DB || !canSignInOwner(env)) {
    return new Response("The Mastodon API is not configured", { status: 503 });
  }
  if (hasMastodonWrites(env)) await endReadOnlyApprovals(env.AUTH_DB, mastodonWritesSince(env));
  // Anyone can call these, before any sign-in, and an app's registration adds a row to the site's
  // database. Sign-outs have their own count: an app that can't sign in must still be able to end
  // its token, which has no end date.
  const { pathname } = new URL(request.url);
  if (request.method === "POST" && ["/api/v1/apps", "/oauth/token", "/oauth/revoke"].includes(pathname)) {
    const limit = pathname === "/oauth/revoke" ? "mastodon-sign-out" : "mastodon-sign-in";
    if (await isSignInRateLimited(request, env, limit, MASTODON_SIGN_IN_MAX_PER_WINDOW)) {
      return new Response("Too Many Requests", { status: 429 });
    }
  }
  // A form with a picture is larger. The package checks the token before it reads one, and has its
  // own limit for the size.
  const isPictureForm = hasMastodonWrites(env)
    && /^multipart\/form-data\b/i.test(request.headers.get("content-type") ?? "")
    && /^\/api\/v(?:[12]\/media(?:\/|$)|1\/(?:accounts\/update_credentials|profile)$)/.test(pathname);
  if (request.body && !isPictureForm) {
    const body = await readBoundedBody(request);
    if (!body) return new Response("Payload Too Large", { status: 413 });
    request = new Request(request, { body });
  }
  const { baseUrl, actor } = config;
  const host = new URL(baseUrl).hostname;
  const signingKey = env.TOKEN_SIGNING_KEY;
  const authDB = env.AUTH_DB;
  const mastodonApi = createActivitypubMastodonApi({
    config: resolveConfig(config),
    actor: env.ACTOR,
    mastodonConfig: {
      baseUrl,
      allowWrites: hasMastodonWrites(env),
      instance: { title: actor.name ?? host, description: `Posts from ${host}` },
      account: {
        // The handle people see, which can differ from the actor's address (#1239).
        username: resolvePreferredUsername(env, host),
        displayName: actor.name,
        note: actor.summary,
        url: `${baseUrl}/`,
        avatar: actor.icon,
        header: actor.image,
        createdAt: actor.published,
      },
      async approveAuthorization(authorization, httpRequest) {
        const params = new URL(httpRequest.url).searchParams;
        const fields = mastodonGrantFields(authorization, params.get("code_challenge") ?? "", env);
        const consent = params.get("consent");
        if (consent && (await verifyMastodonConsentToken(consent, fields, signingKey))) {
          if (!hasMastodonWrites(env) && asksForChanges(authorization.scopes)) await forgetMastodonWrites(authDB);
          return { approved: true };
        }
        return mastodonConsentPage(authorization, fields, env);
      },
    },
  });
  return mastodonApi(request, env as unknown as ActivityPubEnv & { AUTH_DB: D1Database }, ctx);
}

/** Where another fediverse site sends the owner to follow, reply, like or boost from here. */
const INTERACTION_PATH = "/authorize_interaction";
const INTERACTION_COOKIE = "__Host-interaction";
/** The owner stays signed in on that page for a day. */
const INTERACTION_SESSION_SECONDS = 24 * 60 * 60;

/** The signed part of the session cookie. It ends when the owner changes the password. */
function interactionMessage(expiresAt: number, password: string) {
  return new TextEncoder().encode(JSON.stringify([expiresAt, password]));
}

async function createInteractionSession(signingKey: string, password: string): Promise<string> {
  const expiresAt = Math.floor(Date.now() / 1000) + INTERACTION_SESSION_SECONDS;
  const key = await deriveKey(signingKey, "remote-interaction-session");
  const signature = await crypto.subtle.sign("HMAC", key, interactionMessage(expiresAt, password));
  return `${expiresAt}.${base64url(new Uint8Array(signature))}`;
}

async function hasInteractionSession(request: Request, signingKey: string, password: string): Promise<boolean> {
  const cookies = (request.headers.get("cookie") ?? "").split(";").map((cookie) => cookie.trim());
  const value = cookies.find((cookie) => cookie.startsWith(`${INTERACTION_COOKIE}=`))?.slice(INTERACTION_COOKIE.length + 1);
  const match = /^(\d{1,12})\.([A-Za-z0-9_-]{43})$/.exec(value ?? "");
  const signature = match && decodeBase64url(match[2]);
  if (!match || !signature || Number(match[1]) <= Math.floor(Date.now() / 1000)) return false;
  const key = await deriveKey(signingKey, "remote-interaction-session");
  return crypto.subtle.verify("HMAC", key, signature, interactionMessage(Number(match[1]), password));
}

/** The sign-in page before {@link handleRemoteInteraction}. Nothing about the address is fetched yet. */
function interactionSignInPage(search: string): Response {
  const body = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Sign in</title></head><body><main>
<h1>Sign in to go on</h1>
<p>Another site sent you here to follow an account, or to answer a post, as this site.</p>
<form method="post" action="${INTERACTION_PATH}/sign-in">
<input type="hidden" name="query" value="${escapeHTML(search)}">
<label>Site owner password <input name="password" type="password" required autocomplete="current-password" maxlength="512"></label>
<button type="submit">Sign in</button>
</form></main></body></html>`;
  return new Response(body, {
    status: 401,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "content-security-policy": "default-src 'none'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff",
    },
  });
}

/** The owner's answer on {@link interactionSignInPage}. */
export async function handleInteractionSignIn(request: Request, env: WorkerEnv): Promise<Response> {
  if (!canSignInOwner(env)) return new Response("Sign-in is not configured", { status: 503 });
  if (await isConsentRateLimited(request, env)) return new Response("Too Many Requests", { status: 429 });
  const form = await readBoundedForm(request);
  if (!form) return new Response("Invalid sign-in form", { status: 400 });
  if (!(await secretsMatch(form.get("password") ?? "", env.INDIEAUTH_OWNER_PASSWORD, env.TOKEN_SIGNING_KEY))) {
    console.warn(JSON.stringify({ event: "remote_interaction.sign_in_rejected", reason: "password_invalid" }));
    return new Response("Invalid site owner password", { status: 401 });
  }
  const back = new URL(INTERACTION_PATH, new URL(request.url).origin);
  // Only a query, so the form can't send the owner to another page.
  back.search = new URLSearchParams(form.get("query") ?? "").toString();
  const session = await createInteractionSession(env.TOKEN_SIGNING_KEY, env.INDIEAUTH_OWNER_PASSWORD);
  return new Response(null, {
    status: 303,
    headers: {
      location: back.href,
      "cache-control": "no-store",
      "set-cookie": `${INTERACTION_COOKIE}=${session}; Path=/; Max-Age=${INTERACTION_SESSION_SECONDS}; HttpOnly; Secure; SameSite=Lax`,
    },
  });
}

/**
 * `@dwk/activitypub`'s page to follow an account, or to answer a post, from another
 * fediverse site. The address comes from a stranger, so the package does nothing with it until the
 * owner is signed in, and it checks a token of its own on each form.
 */
async function handleRemoteInteraction(request: Request, env: WorkerEnv): Promise<Response> {
  const config = activityPubConfig(request, env);
  if (!config || !env.ACTOR || !canSignInOwner(env)) {
    return new Response("Remote interaction is not configured", { status: 503 });
  }
  const { ACTOR: actor, INDIEAUTH_OWNER_PASSWORD: password, TOKEN_SIGNING_KEY: signingKey } = env;
  const interaction = createRemoteInteraction({
    config: resolveConfig(config),
    actor,
    signingKey,
    authenticateOwner: async (asked) =>
      (await hasInteractionSession(asked, signingKey, password)) || interactionSignInPage(new URL(asked.url).search),
  });
  return interaction(request, env);
}

/**
 * WebFinger discovery (V-4.4, #366): resolves `acct:<username>@<host>` to this site's
 * ActivityPub actor, so `@<handle>@domain` search works in Mastodon and other fediverse clients.
 * `@dwk/webfinger`'s handler is RFC 7033-conformant on its own (query validation, CORS, JRD
 * body, 400/404); this function only supplies the resource map. The actor is WebFinger's only
 * controlled resource today, so — like every other composed handler in this file — this
 * returns 503 when ActivityPub isn't provisioned rather than constructing an always-empty
 * endpoint.
 *
 * Serves the canonical `acct:<preferredUsername>@<host>` plus aliases (#1239, design doc
 * §"Migration for already-federated sites"): `acct:<slug>@<host>`, `acct:site@<host>` by default (so an
 * already-federated actor's old handle keeps resolving after this site adopts the new default)
 * and, when an override is active, the hostname-derived default (so a stale reference to the
 * pre-override handle also resolves). Each alias's JRD `subject` is the canonical handle, not the
 * alias itself, so a client that follows the alias still learns the actor's real handle.
 */
function handleWebFinger(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const config = activityPubConfig(request, env);
  if (!config) {
    return Promise.resolve(new Response("WebFinger is not configured", { status: 503 }));
  }
  const baseUrl = new URL(request.url).origin;
  const host = new URL(baseUrl).hostname;
  const preferredUsername = resolvePreferredUsername(env, host);
  const actorHref = `${baseUrl}${actorPath(env)}`;
  const canonicalAcct = `acct:${preferredUsername}@${host}`;
  const selfLink = {
    rel: "self",
    type: "application/activity+json",
    href: actorHref,
  };
  // Where another site sends the owner to follow or answer from here. Without a sign-in, that page
  // could only refuse.
  const links = canSignInOwner(env)
    ? [selfLink, ...remoteInteractionLinks(`${baseUrl}${INTERACTION_PATH}`)]
    : [selfLink];
  const resources: Record<string, { subject?: string; links: typeof links }> = {
    [canonicalAcct]: { links },
  };
  const aliasLocals = new Set<string>();
  const slug = config.actor.username;
  if (slug !== preferredUsername) aliasLocals.add(slug);
  const hostDefault = defaultApUsername(host);
  if (hostDefault !== preferredUsername) aliasLocals.add(hostDefault);
  for (const local of aliasLocals) {
    resources[`acct:${local}@${host}`] = { subject: canonicalAcct, links };
  }
  const webfinger = createWebfinger({ resources });
  return webfinger(request, {}, ctx);
}

/**
 * Microsub reader (V-4.3, #365).
 *
 * Composes `@dwk/microsub`'s single endpoint: channel/feed subscriptions, following (with
 * immediate timeline population from the discovery fetch), and the normalised JF2 timeline
 * (mark read/unread, remove, per-channel unread counts). Requires `@dwk/indieauth` to be active
 * on the same site (catalog `requires`, resolved by `WorkerActivation`) — Microsub authorizes
 * every request against `AUTH_DB`'s issued-token store with a DPoP-bound access token, the same
 * as `@dwk/micropub`.
 *
 * Returns `503` when Microsub isn't fully provisioned (`MICROSUB_DB`/`MICROSUB_QUEUE` unbound,
 * or IndieAuth's `AUTH_DB`/`TOKEN_SIGNING_KEY` unbound) rather than letting `@dwk/microsub` throw
 * its own loud startup error.
 */
function handleMicrosub(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  if (!env.MICROSUB_DB || !env.MICROSUB_QUEUE || !env.AUTH_DB || !env.TOKEN_SIGNING_KEY) {
    return Promise.resolve(new Response("Microsub is not configured", { status: 503 }));
  }
  const baseUrl = new URL(request.url).origin;
  const microsubEnv: MicrosubEnv = {
    MICROSUB_DB: env.MICROSUB_DB,
    MICROSUB_QUEUE: env.MICROSUB_QUEUE,
    AUTH_DB: env.AUTH_DB,
    TOKEN_SIGNING_KEY: env.TOKEN_SIGNING_KEY,
  };
  const microsub = createMicrosub({
    baseUrl,
    me: `${baseUrl}/`,
    acceptBearerTokens: acceptsBearerTokens(env),
    fetch: createPrivateFeedFetch(microsubEnv),
  });
  return endEarlierBearerTokens(env)
    .then(() => microsub(request, microsubEnv, ctx))
    .then((response) => withResourceMetadataChallenge(response, baseUrl, env));
}

/**
 * The site and its owner's address for Microsub's background work, which has no request to read
 * them from. `null` when `SITE_URL` isn't usable. The owner's address always ends in one slash,
 * whether or not `SITE_URL` was typed with it (#2667).
 */
export function microsubSite(env: Pick<WorkerEnv, "SITE_URL">): { baseUrl: string; me: string } | null {
  const baseUrl = siteOrigin(env);
  return baseUrl ? { baseUrl, me: `${baseUrl}/` } : null;
}

/**
 * The Reader's sign-ins to friends' private feeds (#1571) — see `private-feeds.ts`. A new token is
 * tried at once, through the same consumer that the hourly poll uses.
 */
async function handleMicrosubPrivateFeeds(
  request: Request,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<Response> {
  const { MICROSUB_DB, AUTH_DB, TOKEN_SIGNING_KEY } = env;
  if (!MICROSUB_DB || !env.MICROSUB_QUEUE || !AUTH_DB || !TOKEN_SIGNING_KEY || !microsubSite(env)) {
    return new Response("Microsub is not configured", { status: 503 });
  }
  const response = await handlePrivateFeeds(request, { MICROSUB_DB, AUTH_DB, TOKEN_SIGNING_KEY }, (feedUrl) => {
    const message = { body: { kind: "poll", feedUrl }, attempts: 1, ack() {}, retry() {} };
    return handleMicrosubQueue({ messages: [message] } as unknown as MessageBatch<MicrosubJob>, env, ctx);
  });
  return withResourceMetadataChallenge(response, new URL(request.url).origin, env);
}

/**
 * Cron-triggered feed poller for Microsub (V-4.3, #365): enqueues one poll job per followed
 * feed onto `MICROSUB_QUEUE`. Runs off the read path — `handleMicrosub`'s timeline action only
 * ever serves stored entries. No-ops when Microsub isn't provisioned.
 */
function handleMicrosubScheduled(
  controller: ScheduledController,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  if (!env.MICROSUB_DB || !env.MICROSUB_QUEUE || !env.AUTH_DB || !env.TOKEN_SIGNING_KEY) {
    return Promise.resolve();
  }
  const site = microsubSite(env);
  if (!site) return Promise.resolve();
  const poll = createMicrosubPoller(site);
  const microsubEnv: MicrosubEnv = {
    MICROSUB_DB: env.MICROSUB_DB,
    MICROSUB_QUEUE: env.MICROSUB_QUEUE,
    AUTH_DB: env.AUTH_DB,
    TOKEN_SIGNING_KEY: env.TOKEN_SIGNING_KEY,
  };
  return poll(controller, microsubEnv, ctx).then(() => forgetUnfollowedFeeds(microsubEnv));
}

/**
 * Queue consumer for Microsub's feed-poll fan-out (V-4.3, #365): fetches + parses each polled
 * feed and appends new entries to the following channel's timeline. Acks-without-work when
 * Microsub isn't provisioned — same contract as `handleWebmentionQueue`/`handleWebSubQueue`.
 */
function handleMicrosubQueue(
  batch: MessageBatch<MicrosubJob>,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  const site = microsubSite(env);
  if (!env.MICROSUB_DB || !env.MICROSUB_QUEUE || !env.AUTH_DB || !env.TOKEN_SIGNING_KEY || !site) {
    return Promise.resolve();
  }
  const microsubEnv: MicrosubEnv = {
    MICROSUB_DB: env.MICROSUB_DB,
    MICROSUB_QUEUE: env.MICROSUB_QUEUE,
    AUTH_DB: env.AUTH_DB,
    TOKEN_SIGNING_KEY: env.TOKEN_SIGNING_KEY,
  };
  const consume = createMicrosubQueueConsumer({ ...site, fetch: createPrivateFeedFetch(microsubEnv) });
  return consume(batch, microsubEnv, ctx);
}

/**
 * The template's root feeds (src/pages/{rss.xml,atom.xml,feed.json}.ts), which the WebSub hub
 * always serves. They cover everything the site publishes, so a subscriber to any of them sees
 * every update. The `rel="hub"` advertisement in the generated feeds (src/lib/feeds.ts) names the
 * same paths. A site can have its feeds at other addresses: see {@link linkedFeeds}.
 */
export const WEBSUB_TOPIC_PATHS = ["/rss.xml", "/atom.xml", "/feed.json"] as const;

/** The types a page gives the links to its feeds: RSS, Atom and JSON Feed. */
const FEED_TYPES = new Set(["application/rss+xml", "application/atom+xml", "application/feed+json"]);

/**
 * The feeds on `origin` that the site's home page links to (`rel="alternate"` with a feed type),
 * such as the `/feed.xml` of an imported site (#2774). Anglesite's publish ping reads the same links
 * (`WebSubPublishPing.linkedFeeds`), so both must follow the same rules.
 *
 * Empty when the static files have no home page, as on an EmDash site, whose feeds are the
 * template's own.
 */
async function linkedFeeds(env: Pick<WorkerEnv, "ASSETS">, origin: string): Promise<string[]> {
  if (!env.ASSETS) return [];
  const feeds = new Set<string>();
  try {
    const home = await env.ASSETS.fetch(new Request(`${origin}/`));
    if (!home.ok) return [];
    const base = home.url || `${origin}/`;
    await new HTMLRewriter()
      .on("link, a", {
        element(el) {
          const rels = (el.getAttribute("rel") ?? "").toLowerCase().split(/\s+/);
          const type = (el.getAttribute("type") ?? "").trim().toLowerCase();
          const href = decodeEntities(el.getAttribute("href") ?? "");
          if (!rels.includes("alternate") || !FEED_TYPES.has(type) || !href || !URL.canParse(href, base)) return;
          const feed = new URL(href, base);
          feed.hash = "";
          if (feed.origin === origin) feeds.add(feed.href);
        },
      })
      .transform(home)
      .text();
  } catch {
    // The template's own feeds still work without the home page.
  }
  return [...feeds];
}

/**
 * WebSub hub configuration for a given canonical site origin. Topics are the root feeds on
 * that origin and `feeds`, the site's other ones; the hub endpoint itself is `/websub` on the same
 * origin.
 */
function websubConfig(origin: string, feeds: readonly string[] = []): WebSubConfig {
  return {
    baseUrl: origin,
    hubUrl: `${origin}/websub`,
    allowedTopics: [...WEBSUB_TOPIC_PATHS.map((path) => `${origin}${path}`), ...feeds],
  };
}

/**
 * The site's canonical origin, or `null` when `SITE_URL` isn't provisioned or isn't a valid URL.
 * WebSub's hub route and queue consumer both require this — subscriptions are keyed on exact topic
 * URLs, and a hub that fell back to the request's origin could accept a subscription the queue
 * consumer (which has no request to derive an origin from, and always requires `SITE_URL`) would
 * then silently never fan out to. Failing the hub route closed here keeps both sides of the same
 * feature agreeing on what "provisioned" means.
 */
function siteOrigin(env: Pick<WorkerEnv, "SITE_URL">): string | null {
  if (!env.SITE_URL) return null;
  try {
    return new URL(env.SITE_URL).origin;
  } catch {
    return null;
  }
}

/** The address each request had before {@link atMainAddress} moved it, for its signature. */
const originalUrls = new WeakMap<Request, string>();

/** A host only a local preview answers on: an IP address, a name without a dot, or a local name. */
function isLocalHost(hostname: string): boolean {
  return !hostname.includes(".") || /^[\d.]+$/.test(hostname) || /\.(localhost|local)$/.test(hostname);
}

/**
 * The Solid pod, its WebDAV mount and its sign-in. The pod's files are stored under the address
 * they were saved at, so {@link atMainAddress} would hide those of a site that later got a domain.
 */
const POD_PATHS = /^\/(?:pod|dav|dav-credentials|oidc)(?:\/|$)|^\/\.well-known\/openid-configuration$/;

/**
 * The site's main origin, when `request` came in on another address that this Worker also answers
 * on, such as `www.` or `workers.dev` (#2688). `null` when the request needs no change.
 *
 * A `workers.dev` main address is a temporary one. Until the first publish after a site gets its own
 * domain, `SITE_URL` still has it, and people who find the site on its domain must not be sent back.
 */
export function otherAddressMainOrigin(request: Request, env: Pick<WorkerEnv, "SITE_URL">): string | null {
  const origin = siteOrigin(env);
  const url = new URL(request.url);
  if (!origin || url.origin === origin || isLocalHost(url.hostname) || POD_PATHS.test(url.pathname)) return null;
  const main = new URL(origin).hostname;
  return main.endsWith(".workers.dev") || isLocalHost(main) ? null : origin;
}

/** Whether a browser asks for a page to show, and not a script or another server for data. */
function isPageRequest(request: Request): boolean {
  if (request.method !== "GET" && request.method !== "HEAD") return false;
  const accept = request.headers.get("accept") ?? "";
  // Mastodon names HTML as its last choice when it asks for an actor or a post.
  return accept.includes("text/html") && !/application\/(?:activity|ld)\+json/.test(accept);
}

/**
 * `request` as if it had been sent to `origin`, the site's main address, so that every handler
 * names one actor, one sign-in server and one set of posts, whichever address was used (#2688).
 *
 * `Origin` and `Referer` move too when they name the address the request came in on: a form on the
 * site's own page stays a same-site request. `Host` stays, and {@link originalUrls} keeps the
 * address, because another server's signature covers them. A WebFinger lookup for
 * `@name@www.example.com` finds the same account.
 */
function atMainAddress(request: Request, origin: string): Request {
  const from = new URL(request.url);
  const to = new URL(`${origin}${from.pathname}${from.search}`);
  if (to.pathname === "/.well-known/webfinger") {
    const resource = to.searchParams.get("resource");
    const at = resource?.lastIndexOf("@") ?? -1;
    if (resource && /^acct:/i.test(resource) && at > 0 && resource.slice(at + 1).toLowerCase() === from.host) {
      to.searchParams.set("resource", `${resource.slice(0, at)}@${to.host}`);
    }
  }
  const moved = new Request(to.href, request);
  originalUrls.set(moved, request.url);
  for (const name of ["origin", "referer"]) {
    const value = request.headers.get(name);
    if (value && URL.canParse(value) && new URL(value).origin === from.origin) {
      const { pathname, search } = new URL(value);
      moved.headers.set(name, name === "origin" ? origin : `${origin}${pathname}${search}`);
    }
  }
  return moved;
}

/**
 * WebSub hub endpoint (V-3.3, #361).
 *
 * Composes `@dwk/websub`'s hub: a form-encoded `POST` of `hub.mode=subscribe|unsubscribe`
 * is validated synchronously and a verification-of-intent job enqueued (202);
 * `hub.mode=publish` for one of this site's feeds enqueues a distribution job (202) — the
 * consumer fetches the feed once and POSTs it to every verified subscriber, HMAC-signing
 * the body (`X-Hub-Signature`) for subscribers that registered a secret. Returns 503 when
 * the hub isn't provisioned for this site (no queue/store binding, or no canonical `SITE_URL`
 * — see `siteOrigin`), mirroring `handleWebmentionReceive`'s degrade-gracefully contract.
 */
async function handleWebSubHub(request: Request, env: WorkerEnv, ctx: ExecutionContext): Promise<Response> {
  const origin = siteOrigin(env);
  if (!env.WEBSUB_QUEUE || !env.WEBSUB_DB || !origin) {
    return new Response("WebSub hub is not configured", { status: 503 });
  }
  const hub = createWebSub(websubConfig(origin, await linkedFeeds(env, origin)));
  const websubEnv: WebSubEnv = {
    WEBSUB_DB: env.WEBSUB_DB,
    WEBSUB_QUEUE: env.WEBSUB_QUEUE,
  };
  return hub(request, websubEnv, ctx);
}

/**
 * Queue consumer for WebSub verification + distribution + per-subscriber delivery (V-3.3,
 * #361). Acks-without-work when the hub or the canonical site origin isn't provisioned —
 * same contract as `handleWebmentionQueue`.
 */
function handleWebSubQueue(
  batch: MessageBatch<WebSubJob>,
  env: WorkerEnv,
  ctx: ExecutionContext,
): Promise<void> {
  const origin = siteOrigin(env);
  if (!env.WEBSUB_QUEUE || !env.WEBSUB_DB || !origin) {
    return Promise.resolve();
  }
  const consumer = createWebSubQueueConsumer(websubConfig(origin));
  const websubEnv: WebSubEnv = {
    WEBSUB_DB: env.WEBSUB_DB,
    WEBSUB_QUEUE: env.WEBSUB_QUEUE,
  };
  return consumer(batch, websubEnv, ctx);
}

export interface InboxFields {
  subject: string;
  from: string;
  message: string;
}

/** Validates and trims the three required fields; null if any is missing or too long. */
export function validateInboxFields(fields: Record<string, string>): InboxFields | null {
  const subject = (fields.subject ?? "").trim();
  const from = (fields.from ?? "").trim();
  const message = (fields.message ?? "").trim();
  if (!subject || !from || !message) return null;
  if (
    subject.length > MAX_SUBJECT_LENGTH ||
    from.length > MAX_FROM_LENGTH ||
    message.length > MAX_MESSAGE_LENGTH
  ) {
    return null;
  }
  return { subject, from, message };
}

/** True (and records the hit) once `ip` has submitted `RATE_LIMIT_MAX_PER_WINDOW` times within
 *  the current hour-long window. A simple KV counter, not a sliding window — good enough for a
 *  single-owner-site abuse gate; Cloudflare's own Rate Limiting Rules remain the escalation path
 *  for anything more sophisticated.
 *
 *  The get-then-put below is NOT atomic: two concurrent requests from the same IP can both read
 *  the same stale count before either write lands, so both get admitted, and Workers KV's
 *  eventual consistency (writes can take up to ~60s to propagate globally) makes this worse under
 *  a distributed burst. This makes the cap soft/best-effort — enough to deter casual abuse — not
 *  a hard guarantee; a true hard limit would need an atomic counter (e.g. a Durable Object). */
export async function isRateLimited(kv: InboxKV, ip: string, max = RATE_LIMIT_MAX_PER_WINDOW): Promise<boolean> {
  const key = `ratelimit:${ip}`;
  const raw = await kv.get(key);
  const count = raw ? Number.parseInt(raw, 10) : 0;
  if (count >= max) return true;
  await kv.put(key, String(count + 1), { expirationTtl: RATE_LIMIT_WINDOW_SECONDS });
  return false;
}

/**
 * Whether Turnstile found that a person sent the form. A result counts one time only and for five
 * minutes, and only Cloudflare can say if it is real. No answer from Cloudflare counts as no, and the
 * visitor can send the form again.
 * https://developers.cloudflare.com/turnstile/get-started/server-side-validation/
 */
async function passesTurnstile(secret: string, token: string | undefined, ip: string | null): Promise<boolean> {
  if (!token) return false;
  const body = new URLSearchParams({ secret, response: token });
  if (ip) body.set("remoteip", ip);
  try {
    const response = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST",
      body,
      signal: AbortSignal.timeout(10_000),
    });
    return ((await response.json()) as { success?: boolean }).success === true;
  } catch (error) {
    console.error("inbox: no answer from Turnstile", error);
    return false;
  }
}

/** The values of each field in the request, or null for a content type that no form has. A form sends
 *  a field several times when a visitor chooses several answers; JSON has a list there. */
async function parseRequestFields(request: Request): Promise<Map<string, string[]> | null> {
  const contentType = request.headers.get("content-type") ?? "";
  if (contentType.includes("application/json")) {
    const body = (await request.json()) as Record<string, unknown>;
    return new Map(
      Object.entries(body).map(([name, value]) => [name, (Array.isArray(value) ? value : [value]).map(String)]),
    );
  }
  if (
    contentType.includes("application/x-www-form-urlencoded") ||
    contentType.includes("multipart/form-data")
  ) {
    const fields = new Map<string, string[]>();
    for (const [name, value] of (await request.formData()).entries()) {
      // No form here asks for a file.
      if (typeof value === "string") fields.set(name, [...(fields.get(name) ?? []), value]);
    }
    return fields;
  }
  return null;
}

/** What the Worker keeps of a message, besides its id and time. A form with the owner's own fields
 *  (#2946) has its answers in `answers`. `subject`, `from` and `message` hold the same as text, for
 *  the email and for a version of the app from before such forms. */
export interface InboxMessage extends InboxFields {
  /** The form's id. Its name is the `subject`. */
  form?: string;
  answers?: FormAnswer[];
}

/** The forms of this site. A build puts them in the Worker, so a change needs a publish. */
const siteForms = parseForms(formsArtifact);

/** The message in `fields`, or the reason why there is none, for a visitor whose browser shows it. */
function readMessage(fields: Map<string, string[]>, forms: SiteForm[]): InboxMessage | { problem: string } {
  const formId = fields.get(FORM_ID_FIELD)?.at(-1);
  if (formId === undefined) {
    const last = Object.fromEntries([...fields].map(([name, values]) => [name, values.at(-1) ?? ""]));
    return validateInboxFields(last) ?? { problem: "Missing or invalid field: subject, from, message" };
  }
  const form = forms.find(({ id }) => id === formId);
  if (!form) return { problem: "This form isn't on the site any more." };
  const check = checkAnswers(form, fields);
  if (!check.ok) return { problem: `These answers are missing or can't be right: ${check.problems.join("; ")}` };
  return {
    subject: form.name,
    from: replyAddress(form, check.answers),
    message: answersText(check.answers),
    form: form.id,
    answers: check.answers,
  };
}

/** Max payload bytes per RFC 2047 "B" encoded-word: the spec caps a whole encoded-word
 *  (`=?UTF-8?B?...?=`) at 75 characters. `"=?UTF-8?B?"` (10) + `"?="` (2) leaves 63 for the
 *  base64 portion; 60 of those (a multiple of 4, so no padding) decode to exactly 45 bytes —
 *  keeping each word at 72 characters, under the cap with room to spare. */
const MAX_ENCODED_WORD_PAYLOAD_BYTES = 45;

/** RFC 2047 "B" (base64) encoded-word(s), folded per RFC 2047 §2's 75-char-per-word cap (a
 *  near-`MAX_SUBJECT_LENGTH` subject would otherwise produce one oversized word some strict
 *  MTAs reject or mangle) — consecutive words separated only by folding whitespace (`\r\n `),
 *  which RFC 2047 defines as insignificant between adjacent encoded-words, so decoders
 *  reconstruct the original value across the fold. Every byte of `value` round-trips through
 *  the base64 alphabet only, so an anonymous submitter's raw subject can never inject a CR/LF —
 *  or anything else — into the header it's placed in, regardless of content (#1570). Each word's
 *  payload ends on a UTF-8 character boundary so no chunk decodes to invalid UTF-8. */
function encodeMimeHeaderValue(value: string): string {
  const bytes = new TextEncoder().encode(value);
  const words: string[] = [];
  let start = 0;
  do {
    let end = Math.min(start + MAX_ENCODED_WORD_PAYLOAD_BYTES, bytes.length);
    // Back off while the next byte is a UTF-8 continuation byte (10xxxxxx) so a multi-byte
    // character never splits across two encoded-words.
    while (end < bytes.length && (bytes[end]! & 0xc0) === 0x80) end--;
    let binary = "";
    for (const byte of bytes.slice(start, end)) binary += String.fromCharCode(byte);
    words.push(`=?UTF-8?B?${btoa(binary)}?=`);
    start = end;
  } while (start < bytes.length);
  return words.join("\r\n ");
}

/** Builds the raw RFC 5322 message `forwardInboxSubmissionByEmail` hands to `EmailMessage`.
 *  `submission.from`/`.message` are anonymous, unvalidated user input — they appear only in the
 *  body (after the blank line separating headers from body), never in a header, so unlike
 *  `.subject` they need no encoding: there's no header-injection surface for body content
 *  regardless of what it contains. Exported for direct unit testing of that injection-safety
 *  property. */
export function buildInboxForwardRaw(
  fromAddress: string,
  toAddress: string,
  submission: InboxFields & { id: string; receivedAt: string },
): string {
  const headers = [
    `From: "Site Inbox" <${fromAddress}>`,
    `To: <${toAddress}>`,
    `Subject: ${encodeMimeHeaderValue(`[Inbox] ${submission.subject}`)}`,
    "MIME-Version: 1.0",
    'Content-Type: text/plain; charset="utf-8"',
    "Content-Transfer-Encoding: 8bit",
  ];
  const body = [
    "New /inbox submission — replies go directly to the sender, this address doesn't relay them.",
    "",
    `From: ${submission.from}`,
    `Subject: ${submission.subject}`,
    "",
    submission.message,
    "",
    "—",
    `Submission ID: ${submission.id}`,
    `Received: ${submission.receivedAt}`,
  ];
  return `${headers.join("\r\n")}\r\n\r\n${body.join("\r\n")}\r\n`;
}

/** Best-effort — callers must swallow rejections; see `handleInbox`'s comment on why an email
 *  failure must never affect the KV capture path. */
async function forwardInboxSubmissionByEmail(
  sendEmail: SendEmail,
  toAddress: string,
  siteHostname: string,
  submission: InboxFields & { id: string; receivedAt: string },
): Promise<void> {
  const fromAddress = `inbox@${siteHostname}`;
  const raw = buildInboxForwardRaw(fromAddress, toAddress, submission);
  await sendEmail.send(new EmailMessage(fromAddress, toAddress, raw));
}

/** The answer to an accepted submission. A script gets 202. A plain form post (no JavaScript) would
 *  leave the visitor on an empty page, so the browser goes back to the page with the form, at its
 *  thank-you line: `#contact-sent` (`integrations/components/ContactForm.astro`), or the one of a form
 *  with the owner's fields (`src/components/SiteForm.astro`). Only a page of this site counts, so the
 *  endpoint can't send anyone elsewhere. */
function inboxAccepted(request: Request, form?: string): Response {
  const referer = request.headers.get("Referer");
  if (request.headers.get("Sec-Fetch-Mode") === "navigate" && referer && URL.canParse(referer)) {
    const page = new URL(referer);
    if (page.origin === new URL(request.url).origin) {
      page.hash = form === undefined ? "contact-sent" : `form-${form}-sent`;
      return new Response(null, { status: 303, headers: { Location: page.href } });
    }
  }
  return new Response(null, { status: 202 });
}

export async function handleInbox(
  request: Request,
  env: Pick<WorkerEnv, "INBOX_KV" | "SEND_EMAIL" | "INBOX_FORWARD_EMAIL" | "TURNSTILE_SECRET_KEY">,
  forms: SiteForm[] = siteForms,
): Promise<Response> {
  if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405 });
  if (!env.INBOX_KV) return new Response("Inbox capture not configured", { status: 500 });

  const fields = await parseRequestFields(request);
  if (!fields) return new Response("Unsupported Content-Type", { status: 400 });
  // Only a form of this site, because its id goes into the address that the browser opens.
  const form = forms.find(({ id }) => id === fields.get(FORM_ID_FIELD)?.at(-1));
  const turnstileSecret = form?.turnstile ? env.TURNSTILE_SECRET_KEY : undefined;

  const ip = request.headers.get("CF-Connecting-IP");
  const limit = turnstileSecret ? CHECKED_RATE_LIMIT_MAX_PER_WINDOW : RATE_LIMIT_MAX_PER_WINDOW;
  if (await isRateLimited(env.INBOX_KV, ip ?? "unknown", limit)) {
    return new Response(null, { status: 429 });
  }

  // Honeypot: a hidden form field real visitors never fill in. Silently accept-and-drop so bots
  // get no signal they were caught, rather than a 4xx they could learn from.
  if (fields.get("website")?.some((value) => value.trim() !== "")) {
    return inboxAccepted(request, form?.id);
  }

  const message = readMessage(fields, forms);
  if ("problem" in message) return new Response(message.problem, { status: 400 });
  // After the answers, because a result of Turnstile counts one time only.
  if (turnstileSecret && !(await passesTurnstile(turnstileSecret, fields.get(TURNSTILE_FIELD)?.at(-1), ip))) {
    return new Response("The check for robots wasn't complete. Go back and send the form again.", { status: 403 });
  }

  const id = crypto.randomUUID();
  const submission = { id, ...message, receivedAt: new Date().toISOString() };
  await env.INBOX_KV.put(`inbox:${id}`, JSON.stringify(submission));

  // #1570: additionally forwards to the owner's email, reconciling #587 with the email-as-DM
  // decision — KV above (→ the owner's Mac via `InboxSubmissionSync`) stays the structured
  // record regardless of whether this succeeds. Best-effort only: a bounced/misconfigured
  // destination address or an Email Routing binding that isn't fully verified yet must never
  // roll back the KV write or turn a successfully captured submission into an error response.
  if (env.SEND_EMAIL && env.INBOX_FORWARD_EMAIL) {
    try {
      await forwardInboxSubmissionByEmail(
        env.SEND_EMAIL, env.INBOX_FORWARD_EMAIL, new URL(request.url).hostname, submission,
      );
    } catch (error) {
      console.error("inbox: failed to forward submission by email", error);
    }
  }

  return inboxAccepted(request, message.form);
}

/** One endpoint of a live API, as an RFC 9727 linkset member. */
interface APILink {
  anchor: string;
  "service-desc": { href: string }[];
}

/** An API this Worker serves for the site right now, described once for both catalogs. */
interface LiveAPI {
  /** Stable name for the AI Catalog identifier. Never change one: registries key entries on it. */
  name: string;
  displayName: string;
  description: string;
  /** What a person might ask an agent for that this API answers; ARD asks for 2 to 5. */
  representativeQueries: string[];
  links: APILink[];
}

/**
 * The site's agent-usable APIs that are actually live. Each gate mirrors the exact "actually live"
 * binding check the API's own handler already performs (`handleWebmentionReceive`,
 * `handleMicropub`, `handleWebSubHub`, `activityPubConfig`), so an un-provisioned protocol never
 * appears here — a catalog can never advertise capability this Worker doesn't actually serve.
 * IndieAuth is unconditional, mirroring `handleOAuthProtectedResourceMetadata`'s own reasoning:
 * its endpoints are always live for every site. `baseUrl` is the origin to name them on.
 */
function liveAPIs(baseUrl: string, request: Request, env: WorkerEnv): LiveAPI[] {
  const host = new URL(baseUrl).hostname;
  const link = (path: string, specification: string): APILink => ({
    anchor: `${baseUrl}${path}`,
    "service-desc": [{ href: specification }],
  });
  const apis: LiveAPI[] = [
    {
      name: "indieauth",
      displayName: "IndieAuth sign-in",
      description: `Lets the owner of ${host} sign in to other apps with their website address.`,
      representativeQueries: [
        `sign in to an app as the owner of ${host}`,
        `get permission from the owner of ${host} to post to their site`,
      ],
      links: [link("/.well-known/oauth-authorization-server", "https://indieauth.spec.indieweb.org/")],
    },
  ];
  if (env.WEBMENTION_QUEUE) {
    apis.push({
      name: "webmention",
      displayName: "Webmention",
      description: `Tells ${host} that another web page links to one of its pages.`,
      representativeQueries: [
        `tell ${host} that my post links to one of its pages`,
        `send my reply to a post on ${host}`,
      ],
      links: [link("/webmention", "https://www.w3.org/TR/webmention/")],
    });
  }
  if (env.MICROPUB_DB && env.MEDIA && env.AUTH_DB && env.TOKEN_SIGNING_KEY) {
    apis.push({
      name: "micropub",
      displayName: "Micropub publishing",
      description: `Lets the owner of ${host} publish and edit posts from other apps, after they sign in.`,
      representativeQueries: [`publish a note on ${host}`, `post a photo to ${host}`],
      links: [link("/micropub", "https://www.w3.org/TR/micropub/")],
    });
  }
  if (env.WEBSUB_QUEUE && env.WEBSUB_DB && siteOrigin(env)) {
    apis.push({
      name: "websub",
      displayName: "WebSub updates",
      description: `Notifies subscribers when ${host} publishes something new.`,
      representativeQueries: [
        `notify me when ${host} publishes a new post`,
        `subscribe to updates from ${host}`,
      ],
      links: [link("/websub", "https://www.w3.org/TR/websub/")],
    });
  }
  if (activityPubConfig(request, env)) {
    apis.push({
      name: "activitypub",
      displayName: "ActivityPub",
      description: `Lets people on Mastodon and other fediverse services follow ${host}.`,
      representativeQueries: [`follow ${host} from Mastodon`, `find the fediverse account of ${host}`],
      links: [
        link(actorPath(env), "https://www.w3.org/TR/activitypub/"),
        link("/.well-known/webfinger", "https://www.rfc-editor.org/rfc/rfc7033"),
        link("/.well-known/nodeinfo", "https://nodeinfo.diaspora.software/"),
      ],
    });
    if (hasMastodonApi(env) && env.AUTH_DB && canSignInOwner(env)) {
      apis.push({
        name: "mastodon-api",
        displayName: "Mastodon client API",
        description: `Lets the owner of ${host} use their fediverse account in a Mastodon app, after they sign in.`,
        representativeQueries: [
          `read the fediverse timeline of ${host}`,
          `show the fediverse notifications of ${host}`,
        ],
        links: [link("/api/v1/instance", "https://docs.joinmastodon.org/api/")],
      });
    }
  }
  return apis;
}

/**
 * RFC 9727 API Catalog (#1659) — one of Cloudflare's Agent Readiness checks (#1278/#1326): the
 * endpoints in `liveAPIs` as a `linkset+json` document at `/.well-known/api-catalog`.
 */
function handleApiCatalog(request: Request, env: WorkerEnv): Response {
  const linkset = liveAPIs(new URL(request.url).origin, request, env).flatMap((api) => api.links);
  return new Response(JSON.stringify({ linkset }), {
    headers: { "content-type": "application/linkset+json" },
  });
}

/**
 * Agentic Resource Discovery catalog (#1661) at `/.well-known/ai-catalog.json`: the same APIs as
 * the API Catalog, one searchable entry each. Entry form: https://agenticresourcediscovery.org/
 *
 * An entry's artifact is that API's part of the API Catalog, inline. A `url` has to be a document
 * a registry can fetch, and most of these endpoints only answer a POST.
 *
 * Everything names the site's canonical origin, never the requested one: this Worker also answers
 * on its workers.dev address and `mta-sts.<domain>`, and a registry reads another host as another
 * publisher. With no canonical origin yet there is no lasting identifier to give, so it's a 404.
 */
function handleAiCatalog(request: Request, env: WorkerEnv): Response {
  const baseUrl = siteOrigin(env);
  if (!baseUrl) return notFound();
  const host = new URL(baseUrl).hostname;
  const entries = liveAPIs(baseUrl, request, env).map(({ name, displayName, description, representativeQueries, links }) => ({
    identifier: `urn:air:${host}:${name}`,
    displayName,
    type: "application/linkset+json",
    description,
    representativeQueries,
    data: { linkset: links },
  }));
  return new Response(JSON.stringify({ specVersion: "1.0", host: { displayName: host }, entries }), {
    headers: { "content-type": "application/ai-catalog+json" },
  });
}

/** One dynamic route this Worker serves — the handler-side mirror of a catalog route claim. */
export interface WorkerRoute {
  /** Absolute claimed path, e.g. `"/.well-known/oauth-authorization-server"`. */
  path: string;
  /** `exact` matches only `path`; `prefix` additionally matches `path` + `/…` descendants. */
  match: "exact" | "prefix";
  /** Declared methods. HEAD is served only when listed alongside GET — the dispatcher mirrors
   *  GET's status/headers without a body and never hands handlers a raw HEAD request (catalog
   *  claims enforce the same GET pairing app-side). */
  methods: readonly string[];
  handler: (request: Request, env: WorkerEnv, ctx: ExecutionContext) => Promise<Response> | Response;
  /** A person signs in or approves an app here, so its pages get the site's look (`sign-in-look.ts`). */
  signIn?: true;
}

export const ROUTES: readonly WorkerRoute[] = [
  {
    // RFC 8414 authorization-server metadata (linked via rel=indieauth-metadata in BaseLayout).
    path: "/.well-known/oauth-authorization-server",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => indieAuthHandler(request, env)(request, env, ctx),
  },
  {
    // RFC 9728 protected-resource metadata (#1577) — see handleOAuthProtectedResourceMetadata.
    path: "/.well-known/oauth-protected-resource",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env) => handleOAuthProtectedResourceMetadata(request, env),
  },
  {
    // RFC 9727 API Catalog (#1659) — see handleApiCatalog.
    path: "/.well-known/api-catalog",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env) => handleApiCatalog(request, env),
  },
  {
    // Agentic Resource Discovery catalog (#1661) — see handleAiCatalog.
    path: "/.well-known/ai-catalog.json",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env) => handleAiCatalog(request, env),
  },
  {
    // GET renders/redirects the authorization request; POST redeems an authorization code for
    // profile information (IndieAuth authorization-endpoint code exchange).
    path: "/authorize",
    match: "exact",
    signIn: true,
    methods: ["GET", "POST"],
    handler: (request, env, ctx) => indieAuthHandler(request, env)(request, env, ctx),
  },
  {
    // POST is the token grant; GET is IndieAuth token-endpoint access-token verification.
    path: "/token",
    match: "exact",
    methods: ["GET", "POST"],
    handler: (request, env, ctx) => indieAuthHandler(request, env)(request, env, ctx),
  },
  {
    path: "/revocation",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => indieAuthHandler(request, env)(request, env, ctx),
  },
  {
    path: "/indieauth/consent",
    match: "exact",
    signIn: true,
    methods: ["POST"],
    handler: (request, env) => handleIndieAuthConsent(request, env),
  },
  {
    // Bridges the IndieAuth redirect into the Anglesite app's custom scheme (#868) — see
    // `handleIndieAuthAppCallback`.
    path: "/indieauth/app-callback",
    match: "exact",
    methods: ["GET"],
    handler: (request) => handleIndieAuthAppCallback(request),
  },
  {
    // Solid-OIDC discovery (identity layer for `@dwk/solid-pod`). Authority-bound to this fixed
    // path regardless of `mountPath` — see `resolveConfig` in `@dwk/solid-oidc`.
    path: "/.well-known/openid-configuration",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleSolidOidc(request, env, ctx),
  },
  {
    path: "/oidc/jwks",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleSolidOidc(request, env, ctx),
  },
  {
    path: "/oidc/authorize",
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env, ctx) => handleSolidOidc(request, env, ctx),
  },
  {
    path: "/oidc/token",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleSolidOidc(request, env, ctx),
  },
  {
    path: "/oidc/consent",
    match: "exact",
    signIn: true,
    methods: ["POST"],
    handler: (request, env) => handleSolidOidcConsent(request, env),
  },
  {
    // Solid Pod LDP storage (identity storage layer). No separate exact entry — a single
    // `prefix` entry already matches the bare path too, per `matchRoute`'s
    // `pathname === route.path` check.
    path: "/pod",
    match: "prefix",
    methods: ["GET", "PUT", "POST", "PATCH", "DELETE", "OPTIONS", "HEAD"],
    handler: (request, env, ctx) => handleSolidPod(request, env, ctx),
  },
  {
    // WebDAV façade over the same pod (RFC 4918 Class 2 — mount as a network drive).
    path: "/dav",
    match: "prefix",
    methods: ["GET", "PUT", "DELETE", "PROPFIND", "PROPPATCH", "MKCOL", "COPY", "MOVE", "LOCK", "UNLOCK", "OPTIONS", "HEAD"],
    handler: (request, env, ctx) => handleWebdav(request, env, ctx),
  },
  {
    // Owner-gated WebDAV app-password mint/list/revoke endpoint.
    path: "/dav-credentials",
    match: "exact",
    methods: ["GET", "POST", "DELETE"],
    handler: (request, env, ctx) => handleWebdavCredentials(request, env, ctx),
  },
  {
    path: "/inbox",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) =>
      isSharedInboxDelivery(request, env) ? handleActivityPub(request, env, ctx) : handleInbox(request, env),
  },
  {
    // Inbound Webmention receiver (V-3.1, #359): POST source+target, validate, enqueue, 202.
    path: "/webmention",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleWebmentionReceive(request, env, ctx),
  },
  {
    // Micropub create/update/delete + q=config/q=source/q=syndicate-to queries (V-3.2, #360).
    path: "/micropub",
    match: "exact",
    methods: ["GET", "POST"],
    handler: (request, env, ctx) => handleMicropub(request, env, ctx),
  },
  {
    // Media endpoint upload (V-3.2, #360). GET-on-bare-/media is not served (matches
    // @dwk/micropub's default extensions.proposed: false — GET is only the media *retrieval*
    // path below, under /media/<key>, not the collection root).
    path: "/media",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleMicropub(request, env, ctx),
  },
  {
    // Media retrieval by key (V-3.2, #360).
    path: "/media",
    match: "prefix",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleMicropub(request, env, ctx),
  },
  {
    // Actor document + outbox/followers/following collections (V-4.1, #363). No trailing slash:
    // `matchRoute`'s prefix check appends its own `/` to `path` before comparing, so a `path` that
    // already ends in `/` would build a double-slash prefix ("/users//") that never matches
    // "/users/site" — see the other prefix entries above (e.g. "/media") for the same convention.
    path: "/users",
    match: "prefix",
    methods: ["GET", "POST", "HEAD"],
    handler: (request, env, ctx) => handleActivityPub(request, env, ctx),
  },
  {
    path: "/.well-known/nodeinfo",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleActivityPub(request, env, ctx),
  },
  {
    // No trailing slash — see the "/users" comment above for why.
    path: "/nodeinfo",
    match: "prefix",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleActivityPub(request, env, ctx),
  },
  // Mastodon's client API and its own sign-in server (#2687) — see `handleMastodonApi`. The package
  // answers a method or path it doesn't have in Mastodon's own form, and web apps send OPTIONS first.
  ...["/api/v1", "/api/v2"].map((path): WorkerRoute => ({
    path,
    match: "prefix",
    methods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"],
    handler: (request, env, ctx) => handleMastodonApi(request, env, ctx),
  })),
  {
    path: "/oauth/authorize",
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env, ctx) => handleMastodonApi(request, env, ctx),
  },
  {
    path: "/oauth/consent",
    match: "exact",
    signIn: true,
    methods: ["POST"],
    handler: (request, env) => handleMastodonConsent(request, env),
  },
  // An app asks it who the owner is.
  {
    path: "/oauth/userinfo",
    match: "exact",
    methods: ["GET", "POST", "OPTIONS"],
    handler: (request, env, ctx) => handleMastodonApi(request, env, ctx),
  },
  ...["/oauth/token", "/oauth/revoke"].map((path): WorkerRoute => ({
    path,
    match: "exact",
    methods: ["POST", "OPTIONS"],
    handler: (request, env, ctx) => handleMastodonApi(request, env, ctx),
  })),
  // Follow an account or answer a post from another fediverse site.
  {
    path: INTERACTION_PATH,
    match: "exact",
    signIn: true,
    methods: ["GET", "POST"],
    handler: (request, env) => handleRemoteInteraction(request, env),
  },
  {
    path: `${INTERACTION_PATH}/sign-in`,
    match: "exact",
    signIn: true,
    methods: ["POST"],
    handler: (request, env) => handleInteractionSignIn(request, env),
  },
  {
    // WebSub hub (V-3.3, #361): POST hub.mode=subscribe|unsubscribe|publish, validate, enqueue, 202.
    path: "/websub",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleWebSubHub(request, env, ctx),
  },
  {
    // Microsub reader (V-4.3, #365): action=channels|follow|unfollow|timeline|search|preview.
    path: "/microsub",
    match: "exact",
    methods: ["GET", "POST"],
    handler: (request, env, ctx) => handleMicrosub(request, env, ctx),
  },
  {
    // Friends' private feeds in the Reader (#1571): which ones ask for a sign-in, and their tokens.
    path: PRIVATE_FEEDS_PATH,
    match: "exact",
    methods: ["GET", "POST"],
    handler: (request, env, ctx) => handleMicrosubPrivateFeeds(request, env, ctx),
  },
  {
    // WebFinger discovery (V-4.4, #366): resolve acct:site@<host> to the ActivityPub actor.
    path: "/.well-known/webfinger",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleWebFinger(request, env, ctx),
  },
  {
    // IndieAuth relying-party sign-in for a visitor proving their own site's identity (#1568):
    // no `me` renders the form, `me` present discovers that site's authorization_endpoint and
    // redirects there. See gated-content.ts's design doc for the full flow.
    path: "/contacts/signin",
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env) => handleReaderSignin(request, env),
  },
  {
    // OAuth redirect target for the sign-in above: redeems the code, verifies identity, checks
    // the pushed allowlist, and starts a reader session (#1568).
    path: "/contacts/callback",
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env) => handleReaderCallback(request, env),
  },
  // Sign-in for a contact with a Bluesky handle (#1237). The first path is the site's client id at
  // the visitor's server.
  {
    path: "/oauth-client-metadata.json",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleAccountSignIn(request, env, ctx),
  },
  {
    path: "/atproto/login",
    match: "exact",
    signIn: true,
    methods: ["POST"],
    handler: (request, env, ctx) => handleAccountSignIn(request, env, ctx),
  },
  {
    path: "/atproto/callback",
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env, ctx) => handleAccountSignIn(request, env, ctx),
  },
  {
    path: "/atproto/logout",
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleAccountSignIn(request, env, ctx),
  },
  {
    path: "/atproto/session",
    match: "exact",
    methods: ["GET"],
    handler: (request, env, ctx) => handleAccountSignIn(request, env, ctx),
  },
  // Read tokens for contacts' feed readers (#1571) — a separate authorization server from the
  // owner's `/authorize` + `/token`; see reader-token.ts.
  {
    path: READER_METADATA_PATH,
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env, ctx) => handleReaderAuthorizationServer(request, env, ctx),
  },
  {
    path: READER_AUTHORIZE_PATH,
    match: "exact",
    signIn: true,
    methods: ["GET"],
    handler: (request, env, ctx) => handleReaderAuthorizationServer(request, env, ctx),
  },
  {
    path: READER_TOKEN_PATH,
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleReaderAuthorizationServer(request, env, ctx),
  },
  {
    path: READER_REVOCATION_PATH,
    match: "exact",
    methods: ["POST"],
    handler: (request, env, ctx) => handleReaderAuthorizationServer(request, env, ctx),
  },
  {
    // Private h-feed of restricted (`visibility: contacts`) posts, gated the same way as a
    // restricted permalink (#1568).
    path: "/contacts/feed",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (request, env) => handlePrivateFeed(request, env),
  },
  {
    // Workers Issues relay domain proof (#2095 slice 5) — see `WorkerEnv.ANGLESITE_ISSUES_PROOF`.
    // Not cached, so turning error reports off or rotating the proof takes effect at once.
    path: "/.well-known/anglesite-issues-proof",
    match: "exact",
    methods: ["GET", "HEAD"],
    handler: (_request, env) =>
      env.ANGLESITE_ISSUES_PROOF && /^[0-9a-f]{64}$/.test(env.ANGLESITE_ISSUES_PROOF)
        ? new Response(`${env.ANGLESITE_ISSUES_PROOF}\n`, {
            headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" },
          })
        : notFound(),
  },
  {
    // Read-only MCP server (#1576): gated behind experimental.mcp, degrades to a plain 404
    // when off — see worker/mcp-server.ts.
    path: "/mcp",
    match: "exact",
    methods: ["GET", "POST", "HEAD"],
    handler: (request, env, ctx) => handleMcp(request, env, ctx),
  },
];

export function matchRoute(pathname: string, routes: readonly WorkerRoute[] = ROUTES): WorkerRoute | null {
  for (const route of routes) {
    if (pathname === route.path) return route;
    if (route.match === "prefix" && pathname.startsWith(`${route.path}/`)) return route;
  }
  return null;
}

/** A protocol-grade 404: correct status, no HTML error page, nothing for a client to mis-parse. */
function notFound(): Response {
  return new Response("Not Found", {
    status: 404,
    headers: { "content-type": "text/plain; charset=utf-8", "x-content-type-options": "nosniff" },
  });
}

/** True for the bare `/.well-known` directory and anything under it, case-insensitively — the
 *  case fold exists so `/.Well-Known/...` variants get the namespace's true-404 policy instead
 *  of leaking to an HTML asset 404 (claimed routes themselves match case-sensitively). */
function isWellKnownNamespace(pathname: string): boolean {
  const lower = pathname.toLowerCase();
  return lower === "/.well-known" || lower === "/.well-known/" || lower.startsWith("/.well-known/");
}

const RUNNING_EXPERIMENT = (experimentsArtifact as ExperimentsArtifact).experiment;

export default {
  async fetch(incoming: Request, env: WorkerEnv, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(incoming.url);
    const pathname = url.pathname;

    // Malformed percent-encoding can't name any claimed route or asset; answer plainly instead
    // of handing it to an HTML 404 page.
    let decoded: string | null;
    try {
      decoded = decodeURIComponent(pathname);
    } catch {
      decoded = null;
    }
    if (decoded === null) {
      return notFound();
    }

    // One site, one identity (#2688): a request on another of the site's addresses is answered as
    // the main one. A page goes there instead, so sign-in cookies and forms stay on one address.
    // The redirect is temporary, because the main address can change. Pages that are static files
    // don't get here: they are served first, and their canonical link names the main address.
    const mainOrigin = otherAddressMainOrigin(incoming, env);
    if (mainOrigin && isPageRequest(incoming)) {
      return new Response(null, {
        status: 307,
        headers: { location: `${mainOrigin}${pathname}${url.search}`, "cache-control": "no-store" },
      });
    }
    const request = mainOrigin ? atMainAddress(incoming, mainOrigin) : incoming;

    // Experiment assignment + serving (#1270 slice 1): a request on the running experiment's own
    // page is fully owned by this branch — it never reaches ROUTES or asset-first serving.
    if (RUNNING_EXPERIMENT && pathname === RUNNING_EXPERIMENT.page) {
      return handleExperimentPageRequest(request, env, ctx, RUNNING_EXPERIMENT);
    }

    // Client-side goal beacon endpoint (#1270 slice 2): a fixed system path, not derived from
    // config, so it's checked unconditionally — `handleGoalBeaconRequest` itself no-ops when
    // there's no running experiment or its goal isn't client-side.
    if (pathname === GOAL_ENDPOINT_PATH) {
      return handleGoalBeaconRequest(request, env, ctx, RUNNING_EXPERIMENT);
    }

    let response: Response;
    const route = matchRoute(pathname);
    let asksForSignIn = route?.signIn === true;
    if (route) {
      const mirrorsGet = request.method === "HEAD" && route.methods.includes("HEAD") && route.methods.includes("GET");
      if (mirrorsGet) {
        // Query string rides along in `request.url`; only the method changes.
        const getResponse = await route.handler(
          new Request(request.url, { method: "GET", headers: request.headers }),
          env,
          ctx,
        );
        response = new Response(null, {
          status: getResponse.status,
          statusText: getResponse.statusText,
          headers: getResponse.headers,
        });
      } else if (!route.methods.includes(request.method)) {
        response = new Response("Method Not Allowed", {
          status: 405,
          headers: { allow: route.methods.join(", "), "content-type": "text/plain; charset=utf-8" },
        });
      } else {
        response = await route.handler(request, env, ctx);
      }
    } else if (isWellKnownNamespace(pathname) || isWellKnownNamespace(decoded)) {
      // Unclaimed well-known names, the bare directory, and case/trailing-slash or encoded
      // variants (checked post-decode so `/%2Ewell-known/...` can't slip past) return a true 404
      // rather than falling through to an HTML asset 404. Genuinely static well-known files (e.g.
      // security.txt) are served asset-first and never reach this Worker.
      return notFound();
    } else {
      const assets = env.ASSETS;
      if (!assets) {
        return new Response("No assets binding configured", { status: 500 });
      }
      response = await assets.fetch(request);
      // A restricted (`visibility: contacts`) post is never in the static build (#1568), so its
      // permalink always misses here — give the read gate a chance to serve it (or a uniform 403
      // for an unauthenticated/unauthorized visitor) before falling back to the plain asset 404.
      if (response.status === 404) {
        const gated = await handleGatedFallback(request, env, pathname);
        if (gated !== null) response = gated;
        asksForSignIn = gated?.status === 403;
      }
    }
    if (asksForSignIn) response = await withSiteLook(request, env, response);

    // Goal-signal conversion counting (#1270 slice 1): applied to whatever response the branches
    // above produced, so a pageview goal still renders its page normally and a route goal still
    // returns its handler's real response — this only ever adds a Set-Cookie header.
    if (RUNNING_EXPERIMENT && matchesGoal(RUNNING_EXPERIMENT, pathname, request.method)) {
      response = await applyGoalConversion(request, env, ctx, RUNNING_EXPERIMENT, response);
    }
    return response;
  },

  // Async queue work, present unconditionally; no-ops for sites without the matching feature
  // provisioned. Three queues deliver here — Webmention verification (V-3.1, #359), WebSub
  // verification/distribution/delivery (V-3.3, #361), and Microsub feed-poll fan-out (V-4.3,
  // #365) — dispatched on the queue's name: Anglesite provisions deterministic names
  // (`<site>-webmention`, `<site>-websub`, `<site>-microsub`). All matches are positive (rather
  // than "webmention = anything that isn't -websub") so a future queue-backed feature can't get
  // silently misrouted into another's consumer.
  async queue(
    batch: MessageBatch<WebmentionJob | WebSubJob | MicrosubJob>,
    env: WorkerEnv,
    ctx: ExecutionContext,
  ): Promise<void> {
    if (batch.queue.endsWith("-websub")) {
      return handleWebSubQueue(batch as MessageBatch<WebSubJob>, env, ctx);
    }
    if (batch.queue.endsWith("-webmention")) {
      return handleWebmentionQueue(batch as MessageBatch<WebmentionJob>, env, ctx);
    }
    if (batch.queue.endsWith("-microsub")) {
      return handleMicrosubQueue(batch as MessageBatch<MicrosubJob>, env, ctx);
    }
    return Promise.resolve();
  },

  // Cron Trigger, present unconditionally; dispatched by `controller.cron`, mirroring how
  // `queue()` above dispatches on the queue-name suffix. Two schedules land here today:
  // Microsub's feed poller (V-4.3, #365, "0 * * * *") and solid-pod's R2 garbage-collection
  // cron ("*/5 * * * *"). Both no-op for a site without the matching feature provisioned.
  async scheduled(
    controller: ScheduledController,
    env: WorkerEnv,
    ctx: ExecutionContext,
  ): Promise<void> {
    if (controller.cron === "*/5 * * * *") {
      return handleSolidPodGcScheduled(controller, env, ctx);
    }
    return handleMicrosubScheduled(controller, env, ctx);
  },
} satisfies ExportedHandler<WorkerEnv, WebmentionJob | WebSubJob | MicrosubJob>;
