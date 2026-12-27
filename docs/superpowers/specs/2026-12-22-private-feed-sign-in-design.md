# Sign-in to a friend's private feed (#1571) — design

**Date:** 2026-12-22, §6 added 2026-12-24
**Status:** current
**Issue:** [#1571](https://github.com/Anglesite/Anglesite/issues/1571)
**Related:** [`2026-08-18-audience-limited-posting-decisions.md`](2026-08-18-audience-limited-posting-decisions.md) §2.5 (the deferral that #1571 lifts);
[`2026-08-18-worker-read-gate-design.md`](2026-08-18-worker-read-gate-design.md) (the gate this extends)

Slice 1 (#1891) added a Keychain slot for a token per followed feed. Slice 2 gets the token (§1 to
§5). Slice 3 makes the site's Microsub reader send it (§6).

## 1. What was missing

The owner's scope for slice 2 is the client: find the friend's authorization endpoint, run
IndieAuth with PKCE and a read scope, and store the token. Nothing on an Anglesite site could
answer that client:

- **No token for a contact.** `/contacts/feed` accepts only the browser cookie that
  `/contacts/signin` sets. `/authorize` and `/token` serve only the site owner, behind the owner's
  password.
- **No sign-in between two Anglesite sites.** `/contacts/signin` looked only for a
  `rel="authorization_endpoint"` link. Anglesite sites declare only `rel="indieauth-metadata"`.
- **Chrome stopped the approval.** Chrome applies `form-action` to every redirect after a form is
  sent. The owner's consent page and the visitor's sign-in form allowed only their own site, so
  the browser could not go on to the other one.

So slice 2 has two parts, and each works alone: the friend's side (Worker) and the app's side
(`AnglesiteCore`).

## 2. The flow

`me.example` follows `friend.example/contacts/feed`. Both are Anglesite sites.

1. The app fetches the feed with no credentials. The site refuses with 403 and names its reader
   authorization server in a `Link: <…>; rel="indieauth-metadata"` header.
2. The app opens the browser at `/contacts/authorize`, with PKCE (`S256`), `scope=read` and
   `me=https://me.example`.
3. The friend's site has no session for this browser, so it uses the sign-in it already has. The
   browser goes to `me.example`, the owner approves there with their own password, and the
   friend's site checks the identity and its contact list.
4. The friend's site asks: "Allow this app to read posts?" The owner allows it.
5. The app receives the code through its own site's `/indieauth/app-callback` bridge (#868), and
   redeems it at `/contacts/token` for a Bearer token.
6. The app opens the feed with the token once. If that works, the token goes into the slice 1
   Keychain slot.
7. The app sends the token to `me.example/microsub/private-feeds` and deletes its own copy. The
   Worker reads the feed at once, so the posts are there when the Reader loads.

## 3. Relation to AutoAuth

[AutoAuth](https://github.com/sknebel/AutoAuth/blob/master/AutoAuth.md) is a working draft with
server-to-server callbacks, so that a reader can get tokens with no person present. This design
keeps its result (a Bearer token for the reader, asked for per feed) and its rule that a reader
asks the user before each feed. It does not implement the callbacks. An ordinary IndieAuth
authorization-code flow does the same job here, because the owner is present when they follow a
feed, and it needs no new protocol on either side. Treat the interoperability of this step as
experimental: a site that supports only AutoAuth's callbacks will not work with it.

## 4. Security decisions: the friend's site

| Decision | Reason |
|---|---|
| A separate authorization server, with its own issuer (`https://site/contacts`) and its own secret derived from `TOKEN_SIGNING_KEY` | A contact's token must never work at `/micropub`, `/microsub` or `/mcp`, and an owner's token must never work here |
| The only scope is `read` | The token can't change anything |
| Consent is always asked, also with a live session | Any website can send a contact's browser to `/contacts/authorize`. A session alone must not give that website a token |
| The approval is signed, lasts 5 minutes, and is bound to the reader and the whole request | It can't be used for another app, redirect or PKCE challenge |
| Bearer, not DPoP | The token is obtained by the app and used by the reader Worker. DPoP would mean copying a private key between them |
| 30 days, no refresh token | The same lifetime as the browser session for the same sign-in |
| The contact list is read on every request that carries a token | Removing a contact ends their app's access at the next list push, not after 30 days |
| Revocation at `/contacts/revocation` (RFC 7009) | A leaked token can be ended early |
| The refusal stays 403, the same for every gated path | The read gate's rule that a stranger can't tell which posts exist |

Authorization codes share the `AUTH_DB` table with the owner's codes. So a contact can redeem a
code at the owner's `/token`. The result names the contact, not the owner. `/micropub` and
`/microsub` already reject that, and `/mcp` now checks it too.

## 5. Security decisions: the app

| Decision | Reason |
|---|---|
| Only the private feed's own response names the authorization server. The site's home page isn't used | A personal site's home page names the *owner's* sign-in. The reader would be asked for their friend's password |
| The feed, the metadata and all endpoints must be `https` on one origin, and the feed must not redirect to another | A feed that points at another site's authorization server would otherwise receive that site's token |
| The metadata `issuer` must be on the feed's origin, with a path that contains the metadata's path. `iss` in the callback must equal it (RFC 9207) | Stops a feed that relays the browser to another site's real sign-in. A plain string prefix isn't enough: `https://me.example` is a prefix of `https://me.example.evil.example/…`, and it is the issuer of the owner's own site |
| `state` and PKCE `S256` on every attempt | As in the app's other sign-ins (`SiteIndieAuthClient` is reused) |
| The app's `client_id` and `redirect_uri` are on the reader's own site | The code passes only through the reader's own site, and the friend sees a name they know |
| The token must be Bearer, carry `read`, and name the reader's own site as `me` | Anything else can't be used, or belongs to another person |
| The token is stored only after it opens the feed (a success on the feed's own site, with no challenge), and only in the platform secret store | No plist, no `Config/`, no git, no log. Errors carry no token, no code and nothing that the friend's token endpoint sent |

## 6. The reader's site (slice 3)

`@dwk/microsub` accepts an injected `fetch`, so it needed no change. `worker/private-feeds.ts` gives
it one that does two things: it adds the stored token to a request for that feed, and it records
which feeds ask for a sign-in. `/microsub/private-feeds` is the app's side of it: `GET` lists the
followed feeds that ask for a sign-in, and `POST` stores a token.

| Decision | Reason |
|---|---|
| The app sends the token to the owner's own Worker. It isn't a Cloudflare secret or a setting | No publish and no Cloudflare sign-in is needed. The Reader is already signed in to this Worker |
| The token is in `MICROSUB_DB`, encrypted with AES-GCM under a key derived from `TOKEN_SIGNING_KEY`, with the feed's address as authenticated data | It is a friend's credential. A copy of the database alone doesn't open their feed. It adds no binding |
| A token goes only to the exact `https` address it is for, checked again on each redirect | A redirect, another page of the same site, or another feed never receives it |
| Only the owner's DPoP-bound token with the `follow` scope can store one, and nothing reads one back. A plain Bearer token (#2686) isn't accepted here | Only Anglesite uses this address |
| The Keychain copy is deleted when the Worker has the token | One copy to lose. If the Worker can't be reached, the copy stays, and another try needs no browser |
| A feed asks for a sign-in when it refuses with a `Bearer` challenge or an `indieauth-metadata` link, or when it succeeds with that challenge. A plain 403 doesn't count | The same signs that the app follows. Sites also send a plain 403 to block bots |
| A refused token is kept and the feed is shown as ended. The next success clears that | A friend who removes a contact by mistake and adds them again needs nothing from them |
| The hourly poll deletes the tokens of feeds that are no longer followed under any address | Unfollowing also happens in other Microsub apps. One feed can be followed as `http://`, `www.` and the bare domain, so the Worker keeps every followed address that led to it |
| A new token clears the feed's `ETag` | A feed can show public posts to everyone. "Not modified" for that answer would hide the private ones |

In the Reader, each such feed has a notice above the timeline with **Sign In…** and **Unfollow**. The
second button is there because a friend can refuse for good, and the notice would never go away.

A site shows these notices only after its next publish, which updates its Worker.

**Not covered.** A feed that offers its sign-in only in HTML (`<link rel="indieauth-metadata">`), with
no challenge header, gets no notice. Following a friend's home page finds their public feed: the
private one is `/contacts/feed`, and no public page names it. The owner copies the address from
**Website ▸ Contacts…** and sends it (#2733). The app shows it only after the published site has
answered that a contact can sign in there.

The check on two published sites stays the acceptance criterion of #1571. The Worker tests run the
same path between two sites in one runtime (`private-feeds.test.ts`).
