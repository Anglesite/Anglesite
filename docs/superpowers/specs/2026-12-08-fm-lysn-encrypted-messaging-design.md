# Encrypted messaging at the owner's Bluesky DID (fm.lysn interop) — design

**Date:** 2026-12-08
**Status:** draft
**Issue:** #2349
**Related:** [`2026-08-18-audience-limited-posting-decisions.md`](2026-08-18-audience-limited-posting-decisions.md) (#963 — §4 puts 1:1 private messaging out of scope);
[`2026-08-20-atproto-oauth-dpop-par-design.md`](2026-08-20-atproto-oauth-dpop-par-design.md) (#1485 — the OAuth session this needs);
[fingrr](https://github.com/CreativeMayhemLtd/fingrr/tree/3f35b33f2a19309bbf5ba383c9a57824d1f485d6) @ `3f35b33` (the reference implementation read for this doc);
[Lysn.fm](https://lysn.fm) (the other implementation; not read — no public source was found)

This is a design for a feature that is **blocked**. It records what Anglesite would build and
what must be true first. The owner chose option B in §1 on 2026-12-08. Nothing here is approved
for implementation, and no code lands until the gates in §2 are met.

---

## 1. Owner decision: option B (2026-12-08)

The #963 decision record, §4 "Explicitly out of scope", says:

> 1:1 private messaging — **email is the IndieWeb DM protocol** (decided on the epic). The app
> publishes `u-email` in the h-card and delegates to the user's mail client.

§2.6 of the same record applies that decision to `/inbox` (#1570). This feature contradicts it,
so the owner had to pick one:

- **A. Keep the decision.** Close #2349 as "won't do" and keep this doc as `historical`.
- **B. Amend the decision.** Email stays the default DM path for everyone. fm.lysn messaging
  becomes an opt-in, contacts-only channel for owners who already use fingrr or Lysn. If chosen,
  the #963 record's §4 gets a one-line amendment pointing here.

**Decision: B**, by the owner on 2026-12-08. The #963 record's §4 carries the amendment, and
§2.6 is unchanged. The rest of this doc designs B.

**Product fit, stated plainly.** fm.lysn is a *contact-to-contact* protocol, not a "contact the
site owner" channel (§3.5): a recipient only polls the repos of people it already has as
contacts. A stranger who finds the owner's site cannot reach them this way. So this feature does
not replace `/inbox` or email for the public. It serves an owner who wants private conversations
with people they already know, at the identity their site already uses. That is a smaller
audience than #2349 first suggested, and it is why B is scoped as opt-in and contacts-only.

## 2. Gates

Unchanged from #2349, re-checked on 2026-12-08. None is met.

1. **External audit** of the protocol and of fingrr's implementation. fingrr: "Status: proof
   of concept. Not audited."
2. **A written, versioned protocol spec with public test vectors.** fingrr's README says the two
   implementations "verify this against shared test vectors". No vector files exist in the fingrr
   repo (it has round-trip tests only), and no Lysn.fm source or spec was found.
3. **Namespace governance.** The `fm.lysn.*` constants are shared and "neither project changes
   one unilaterally". A third implementation needs the two projects' agreement on how it joins
   and how changes are proposed.

Reading the code for this doc added protocol findings (§4). Each one is either fixed upstream or
handled on Anglesite's side as stated there, before implementation. They are inputs to gate 1,
not a substitute for it.

## 3. Protocol summary (as implemented by fingrr @ `3f35b33`)

Enough for this design; the spec in gate 2 replaces this section.

### 3.1 Records

All records are written to the **writer's own repo** and read without auth from the owner's PDS.

| Collection | rkey | Content | Lifecycle |
|---|---|---|---|
| `fm.lysn.keybundle` | `self` | Messaging identity (`did:key`, Ed25519), X25519 identity key and signed prekey, `inboxToken`, one-time prekeys, signatures | Overwritten on each app start |
| `fm.lysn.inbox` | `<recipient inboxToken>-<ms>-<hex>` | One sealed envelope (`payload` is a JSON string) | Sender prunes own records after 7 days |
| `fm.lysn.signal` | `<recipient inboxToken>-<ms>-<hex>` | Sealed, signed WebRTC signaling | Described as deleted after connect; never deleted in code (§4) |
| `fm.lysn.group`, `fm.lysn.groupmembership` | group id | Public group membership | Out of scope here (§6) |

### 3.2 Identity and keys

- A 32-byte random master key per device. `HKDF-SHA256(ikm: master, salt: none,
  info: "fingrr:<purpose>:<index>", 32)` derives the Ed25519 signing seed
  (`ed25519-identity:0`) and the X25519 identity key (`x25519-ik:0`).
- Signed prekeys (rotated every 7 days, 7-day grace) and one-time prekeys (topped up to 20) are
  random, not derived.
- `did:key` is `"did:key:z" + base58btc(0xed01 || ed25519Pub)`.
- Bundle signatures are Ed25519 over `domain || canonicalJSON(object)`. The domains are
  `lysn-prekey-bundle/v1\0` (keys and `inboxToken`) and `fingrr-otpk-batch/v1\0` (prekey batch,
  whose array is a *nested JSON string*). Signatures are bare base58btc; keys are lowercase hex.

### 3.3 Envelope v2

- **Outer layer (sealed sender):** ephemeral X25519 to the recipient's identity key,
  `HKDF(info: "lysn-envelope-v1")`, AES-256-GCM-wrapped content key. The wire form is
  `{v: 2, to: "", wrapped, ct}`, with no sender, recipient, or session id.
- **Session:** X3DH (`F = 0xFF×32`, `info: "fingrr-x3dh-v1"`) then a Double Ratchet:
  - root KDF `HKDF(salt: rk, info: "fingrr-dr-rk-v1", 64)`
  - chain KDF `HMAC(ck, 0x01 / 0x02)`
  - message key `HKDF(mk, info: "fingrr-dr-msg-v1", 44)` → AES-256-GCM key + nonce
  - associated data `"<dh hex>.<pn>.<n>"`
  - `MAX_SKIP` 1000, 2000 stored skipped keys
- **Inner message:** `{from, to, iat, body, sig}`, signed with domain `lysn-msg/message/v1\0`.
  The body is at most 32 KiB.

### 3.4 Primitives

Apple CryptoKit covers all of them: X25519, Ed25519, HKDF-SHA256, HMAC-SHA256, AES-256-GCM,
SHA-256. Anglesite writes only hex, base58btc and the exact canonical-JSON byte form.
CryptoKit's Ed25519 signatures are randomized, so tests check signatures by verifying them, not
by comparing bytes.

### 3.5 Delivery

- **Send:** fetch the recipient's keybundle fresh, write an `fm.lysn.inbox` record under their
  current `inboxToken` in your own repo. If a WebRTC data channel is open, send over it instead.
- **Receive:** for **each contact**, list that contact's `fm.lysn.inbox` records (every 8 s while
  fingrr is open), keep those whose rkey starts with your token, and dedupe by rkey. Non-contacts
  are never polled.
- **Inbox-only clients work.** A sender falls back to the inbox whenever no data channel is
  open, and nothing requires a peer to answer WebRTC offers.

## 4. Protocol findings

Found in fingrr's source while writing this doc. Severity is for an Anglesite owner.

| # | Finding | Effect | Anglesite position |
|---|---|---|---|
| F1 | `inboxToken` is regenerated on **every app start** (`setup.ts`). Records addressed to an old token never match again. | A message sent just before the recipient restarts is lost, without notice. | Anglesite keeps a **stable** token and rotates it only on an explicit owner action. This interoperates: senders fetch the token fresh. Ask upstream to define a grace window for old tokens. |
| F2 | If the keybundle fetch fails, the sender falls back to the contact's stored token, **then to the recipient's ATProto DID** as the rkey prefix (`inbox.ts`). | The record publicly names who the message is for. This defeats sealed sender. | Anglesite never writes a record without a freshly verified token; it fails the send and says why. Report upstream. |
| F3 | `deleteSignal` has no callers. Signal records, which carry sealed SDP and ICE with IP addresses, stay in the repo indefinitely. | Ciphertext with IP addresses stays public, protected only by the recipient's long-term identity key. | Anglesite sends no WebRTC signals (§6). Report upstream. |
| F4 | A one-time-prekey collision rejects the second session init, and the message is **dropped without notice**. README says "retry"; no retry exists. | Silent message loss. | Anglesite surfaces failed sends and retries after the recipient's bundle republishes. Ask upstream for a defined retry rule. |
| F5 | The prekey batch is republished only on app start, so used one-time prekeys stay published. | More collisions (F4). | Anglesite republishes after each consumed prekey. |
| F6 | The bundle signature does not cover `spkId`/`otpks` (they have their own batch signature), and the batch signature covers a re-stringified JSON array. | Interop depends on reproducing exact bytes; a malformed batch falls back to v1. | Swift must byte-match canonical JSON. Anglesite never falls back to v1 (§6). Needs test vectors (gate 2). |
| F7 | X3DH uses no associated data (`IK_A ‖ IK_B`), unlike the Signal X3DH spec. Identity binding rests on the signed inner message. | An audit question, not a known break. | Raise in the audit (gate 1). |
| F8 | A message from a non-contact that arrives over an open data channel is accepted and stored. A group invite auto-joins with no membership check. | Unsolicited content reaches the device. | Inbox-only (§6) avoids the data channel. Anglesite accepts messages only from contacts and does not do groups. |
| F9 | One keybundle per DID (`self`): a second device overwrites the first. | Running fingrr and Anglesite on the **same** Bluesky account breaks one of them. | v1 is one device per site (§5.4). The owner is told before setup if a keybundle already exists. |
| F10 | `src/crypto/pow.ts` (proof-of-work) is dead code. | No spam control besides "contacts only". | None needed while contacts-only. |

## 5. Design (once §2 is met)

### 5.1 Scope of v1

Mac only, one device per site, **send and receive 1:1 messages with contacts, inbox records
only**. No WebRTC, no groups, no envelope v1 send, no push relay.

### 5.2 Code layout

- New pure SwiftPM target **`AnglesiteMessaging`** (or `AnglesiteSocial/Messaging` if #1820 lands
  first). It depends on Foundation + CryptoKit only.
  - Contents: the codec (hex, base58btc, canonical JSON), the keybundle builder and verifier,
    X3DH, the Double Ratchet, the envelope, and safety numbers.
  - No network and no Keychain, so `swift test` runs it on macOS.
  - On Linux, CryptoKit does not exist, and swift-crypto would be a new dependency. Until #571
    decides how Linux does crypto, the target builds only where CryptoKit exists.
- **`AnglesiteCore`** gets the I/O around it:
  - `FmLysnRepoClient`, on top of the #1485 OAuth session (`AtprotoPutRecordClient` style)
  - `MessagingIdentityStore` (Keychain)
  - `ConversationStore` (§5.3)
  - `MessagingSync`, which polls
- **App:** a per-site Messages window and the contact-verification sheet (§5.7).

### 5.3 Where state lives

| Data | Location | Why |
|---|---|---|
| Master key | Keychain, `SecretAccounts` slot `messaging:<siteID>:master-key`, `AfterFirstUnlockThisDeviceOnly`, non-synchronizable | `KeychainStore` already writes every item this way. It must never rotate silently (same rule as the ActivityPub key). |
| Signed and one-time prekey private keys, ratchet state | `ConversationStore`, encrypted | Must be erasable for forward secrecy. |
| Message history | `ConversationStore`, encrypted | Private. |
| Contacts' messaging DIDs and verification state | `Config/contacts.json` (extend `Contact`) | Not secret, but private. Already per site. |

`ConversationStore` is **not** in `Config/`. Packages save to iCloud Drive by default (#865), so
`Config/` files sync between Macs as plain files. It lives in the app container
(`Application Support/Anglesite/Messaging/<siteID>/`), AES-GCM-encrypted with a key held in the
Keychain beside the master key. It is never in `Source/` (git), never in the `/inbox`
git-capture path (#587), and never forwarded by email (#1570). Deleting the site's messaging
setup deletes the store and the Keychain items together.

Consequence: messages are on one Mac. A second Mac, or a restored backup without the Keychain
items, starts empty. That matches F9 and is said to the owner at setup.

### 5.4 Identity

- One messaging identity **per site**. The site's Bluesky account (`SiteSettings.blueskyIdentifier`)
  is the address.
- At setup, Anglesite reads `fm.lysn.keybundle/self` on the owner's repo. If one exists (the owner
  runs fingrr or Lysn on this account), it stops and explains that only one app can receive
  messages for this account, and that continuing makes that app stop receiving them (F9).
- The token is stable (F1).

### 5.5 Delivery

- **Receive:**
  - When the site window opens, alongside the existing per-site syncs in `PreviewModel.open`.
  - Then every 60 s while that window is open. That is slower than fingrr's 8 s, to keep load on
    the contacts' PDSes low.
  - It polls only contacts that have a verified messaging DID.
- **No background receive in v1.** `AnglesiteRemote` (#1208) cannot read the main app's Keychain
  items yet (the shared access group is not wired), and a 24/7 poll of every contact's PDS
  needs its own decision. Owners are told that messages arrive when Anglesite is open.
- **Send:**
  1. Fetch the recipient's bundle fresh, verify both signatures, and pick a one-time prekey.
  2. Write the record.
  3. Prune your own records older than 7 days after each send, not only at start.
- A send that cannot get a verified token fails visibly (F2).

### 5.6 OAuth scope

The #2347 scope gains:

```
repo:fm.lysn.keybundle?action=create&action=update
repo:fm.lysn.inbox?action=create&action=delete
```

- `ATProtoOAuthScope` grows a per-feature split: the client metadata declares the union, and
  each sign-in requests only what the enabled features need. Messaging is asked for when the
  owner turns it on (incremental consent, noted on #2347).
- `ATProtoOAuthClientMetadataTests` already enforces that the grants trace to write call sites.

### 5.7 Owner experience

Follows `docs/mac-assed-app-spec.md`, §7 (system integration) and §8 (privacy and trust).

- **Words:** the UI says "private messages" and "verify this contact". It never says prekey,
  ratchet, envelope, or token. The Debug pane holds the technical detail.
- **Verification:**
  - Shows fingrr's 12-symbol safety emoji (the same table and derivation, so both sides match),
    with "show as numbers" for the 60-digit form.
  - Asks one consequence question: "Do these symbols match the ones on Jamie's phone? If they
    don't, someone may be reading your messages."
  - An unverified contact's messages carry a plain badge.
- **Key change:** if a contact's identity key changes, the app shows an alert and the contact
  returns to unverified. fingrr does not do this yet; Anglesite does.
- **Where it lives:**
  - Website ▸ Messages… opens a standard window with a conversation list and a transcript.
  - Undo and Redo work for drafts. VoiceOver labels every element.
  - Menu commands and keyboard shortcuts follow the spec's checklist.
- **Notifications:**
  - Only for a new message while the window is in the background.
  - They reuse `CompletionNotifier`'s rules: provisional authorization on first use, and nothing
    posted while the app is frontmost.
  - The content is "New private message from Jamie" with **no message text**, because
    notification content can show on the lock screen and sync to other devices.
- **Screening:** none in v1. Only contacts can deliver. Running the on-device screener over private
  messages needs "a clear feature-level reason and user-visible control"
  (`ios-ipados-assed-app-spec.md` §8). A blocked contact's messages are ignored.

### 5.8 Testing

- **Pure target (`AnglesiteMessaging`):**
  - The published test vectors from gate 2, for every KDF, the canonical JSON, signature
    verification, and the envelope.
  - Round-trip and property tests.
  - Tests for the F-findings, e.g. a send with no verified token fails.
- **Interop:**
  - A dev-only harness runs fingrr's pure TypeScript modules (`src/crypto/*`, which have no React
    Native imports) under Node at a pinned commit.
  - It exchanges messages with the Swift implementation in both directions.
  - This is a CI-only dependency, and it needs approval under CONTRIBUTING's dependency rule
    before it is added.
- **Live:** an opt-in suite against a real PDS, gated like the container suites, never in CI.

## 6. Out of scope for v1

- **Groups:** envelope v1, no forward secrecy, public membership.
- **Envelope v1, send or receive:** no forward secrecy, and it exposes the recipient on the wire.
- **WebRTC live transport and signal records:** F3, F8, and it would expose the owner's IP
  address to peers.
- **The push relay:** a third-party server, plus Expo, FCM and APNs metadata.
- **Multi-device, the iPhone app, and background receive.**
- **Messages from non-contacts, and any public "message me" entry point on the website.**

## 7. Asks for the fingrr and Lysn.fm authors

To be sent by the owner (§1 chose B):

1. Publish the protocol spec and the shared test vectors (gate 2).
2. Plan for the external audit, and share its scope (gate 1). Include F7.
3. Agree how a third implementation joins, and how constant changes are proposed (gate 3).
4. Fix or specify:
   - F1: a token grace window
   - F2: no DID fallback
   - F3: delete signal records
   - F4: a retry rule
   - F5: republish the bundle after a prekey is used
5. Confirm that an inbox-only client, which never answers WebRTC offers, is a supported peer.
6. Define a multi-device story, or state "one device per DID" as protocol (F9).

## 8. Open questions

- **Polling interval and limit:** what is the right interval, and the right number of contacts
  polled per run? fingrr lists every contact's whole collection on each poll, with no cursor.
- **Background receive:** should it ever run in `AnglesiteRemote` (#1208), and with what
  owner-visible control?
- **Linux (#571):** is CryptoKit-only acceptable, or does the Linux port get messaging later?
