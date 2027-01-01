# Fediverse interop conformance — static and live passes (#1241)

- **Date:** 2026-09-02
- **Status:** Live pass done (2026-12-25): Misskey, Friendica and Akkoma work; posts don't reach Pixelfed yet
- **Issue:** [#1241 — Fediverse interop conformance pass](https://github.com/Anglesite/Anglesite/issues/1241)
- **Related:** the [Fediverse handle design](2026-08-04-fediverse-handle-design.md) (#1097,
  whose Decision 2 table this corrects), [#1239](https://github.com/Anglesite/Anglesite/issues/1239)
  (handle scheme), [#1240](https://github.com/Anglesite/Anglesite/issues/1240) (attachment fan-out),
  [#1242](https://github.com/Anglesite/Anglesite/issues/1242) (host-meta, closed: not required by
  any maintained server), defects filed from this pass: [#1770](https://github.com/Anglesite/Anglesite/issues/1770),
  [#1771](https://github.com/Anglesite/Anglesite/issues/1771)

## Results up front

The "arbitrary ActivityPub networks" story in the handle design rests on one conformant actor.
This pass checked that actor — as `worker.ts` + `@dwk/activitypub` 1.0.0-beta.4 actually serve
it — against the current default-branch **ingestion code** of Mastodon, Misskey, Sharkey,
Pixelfed, Friendica, and Akkoma (Pleroma's forge was unreachable; see §Method). Nothing here is a
live observation; §Live pass has those, from 2026-12-25, and they win where the two differ.

1. **The dotted handle is safe everywhere checked.** `preferredUsername: "example.com"` passes
   every remote-username validator: Mastodon, Misskey and every *key fork sharing its
   `ApPersonService`, Pixelfed, Friendica (no grammar at all), and Akkoma/Pleroma (email-shaped
   nickname). Only Misskey imposes a length cap (128 characters) — no registrable hostname
   approaches it.
2. **Follow → Accept is sound on paper for all of them.** Every platform delivers to the
   actor-specific inbox when `endpoints.sharedInbox` is absent; the package auto-accepts and
   answers with an `Accept` embedding the full `Follow`, which is the shape Pixelfed's strictest
   validator and Misskey's resolver both want.
3. **Text `Note`s render on Mastodon, Misskey, Friendica.** Pixelfed ignores text-only Notes by
   design (expected, per the design's Decision 2).
4. **Photo `Note`s are broken on Pixelfed — the #1240 fix does not reach it.** The fan-out emits
   `Image` attachments with no `mediaType`; Pixelfed's inbox validator makes `mediaType` required
   and drops the whole Note. Mastodon, Misskey, and Friendica tolerate the omission. Filed as
   [#1770](https://github.com/Anglesite/Anglesite/issues/1770).
5. **The actor has no `icon` and no `url`** — every platform shows a placeholder avatar and links
   "original profile" to the AS2 document. Filed as
   [#1771](https://github.com/Anglesite/Anglesite/issues/1771).

## Live pass (2026-12-25)

Each server ran from its project's own image, in containers on a closed network, beside the composed
`worker.ts` (`@dwk/activitypub` 1.0.0-beta.30) in workerd. The site was `https://my-site.test`, so its
handle, `@my-site.test@my-site.test`, has a dot and a hyphen. Posts went in through Micropub and
through the Mastodon API that the site offers to apps.

| | Misskey 2026.12.0 | Friendica 2026.05 | Akkoma 3.13.2 | Pixelfed 0.15.2 as shipped | Pixelfed, draft-cavage forced |
|---|---|---|---|---|---|
| Handle resolves and shows in full | yes | yes | yes | yes | – |
| Name, bio, avatar, link | yes | yes, but no link | yes | yes, but the link opens the AS2 document, and the banner and profile fields don't show | – |
| Follow → Accept, unfollow | yes | yes | yes | **no** (caveats 1 and 10) | yes |
| Follow again after an unfollow | yes | **no**, for 7 days (caveat 2) | yes | **no** | **no**, for 7 days (caveat 2) |
| Text and HTML posts | yes | yes | yes | not shown | not shown: Pixelfed shows only posts with a picture |
| Article | title and link in the text | title as the subject line | title as a link | not shown | not shown, as above |
| JPEG photo, with alt text | yes | yes | yes | **no** | yes |
| WebP photo | yes | yes | yes | **no** | **no** by default; yes with `image/webp` in `media_types` |
| Reply, both ways, in the thread | yes | yes | yes | site to Pixelfed: **no**; back: yes (caveat 9) | yes |
| Like and boost, from the server to the site | yes | yes | yes | like: yes (caveat 9); boost: **no**, because the site can't follow the booster (caveat 1) | yes; a boost only if the site follows the booster |
| Follow, from the site to the server | not recorded | not recorded | not recorded | **no** | yes |
| Like, from the site to the server | yes | **no** (caveat 1) | yes | **no** | yes |
| Boost, from the site to the server | yes | yes | yes | not tested (its undo: **no**) | yes |
| Edit of a site's post | no: Misskey ignores edits | **no** (caveat 1) | yes | **no** | yes, also when a photo is removed |
| Delete of a site's post | yes | yes | yes | **no** | yes (caveat 8) |
| Draft, private, unlisted and contacts-only posts stay on the site | yes | yes | yes | not tested | yes |

The pass found four faults in what the Worker sent for a Micropub post, all fixed with this table: a
reply didn't name the post it answered, so it showed as a post of its own; an article came without its
title; plain text was sent as if it were HTML, so it lost its line breaks; and a deleted post stayed
with followers.

Caveats:

1. **Posts don't reach Pixelfed, and Friendica drops likes and edits.** The package signs a delivery with RFC 9421
   first, and tries draft-cavage when the other server refuses. Friendica can't read RFC 9421, but it
   answers `202` and then ignores what it can't verify, so the second try never comes. New posts,
   boosts and deletes still arrive, because Friendica fetches the object itself. With draft-cavage
   forced in the test, the like and the edit arrived too. Pixelfed also
   [reads only draft-cavage](https://github.com/pixelfed/pixelfed/blob/v0.15.2/app/Util/ActivityPub/HttpSignature.php#L225).
   It answers `200` before it checks the signature, and it doesn't fetch the object, so nothing that the
   site sends has an effect there: no `Accept`, post, like or delete. The cause is in
   `@dwk/activitypub`, and the fix belongs there.

   The signature is what stops the posts: the package remembers for 7 days that a server took
   draft-cavage, and with that stored from the forced run, the unchanged Worker's posts and edits reached
   Pixelfed. A site can't get there by itself, because the package stores this only after a refused first
   try, and Pixelfed refuses none. The "as shipped" column was measured without it: on new storage, and
   again after the stored value was removed.
2. **A Friendica or Pixelfed user who unfollows can't follow again for 7 days.** Both give each `Follow` of
   one account the same id, and the package skips an activity whose id it saw in the last 7 days. It
   answers `202`, so the other server shows the follow, but the site has no such follower.
3. **A reply through Micropub goes to the site's followers only.** Someone who gets a reply and
   doesn't follow the site isn't told through ActivityPub. A reply from a Mastodon app does reach them.
4. **A post from before this change can't be taken back.** The Worker finds a deleted post by an id
   made from its address, and older posts have a random one.
5. **A post that was taken back doesn't come back for followers**, for example when its owner deletes
   it and then restores it, or makes it private and then public again. They got a `Delete`,
   and the outbox answers `410` for its id. To send it again would take a new id.
6. **Akkoma refuses forwarded activities** (`400`), such as another server's reply that the site passes
   on. It fetches the thread itself when it needs it.
7. **Only a published, public post goes to followers.** A draft, private, unlisted or contacts-only
   post stays on the site, because the outbox is a public list. A draft goes out when its owner
   publishes it, a later edit goes out as an `Update`, and a post that stops being public is taken back.
   Pixelfed gets none of this yet (caveat 1).
8. **Pixelfed takes a post back only for a `Delete` whose object is a `Tombstone`**
   ([code](https://github.com/pixelfed/pixelfed/blob/v0.15.2/app/Http/Controllers/FederationController.php#L176)).
   The Worker sent the object as a plain address, so a deleted post stayed there, also with
   draft-cavage forced. That form by hand removed the post, and the Worker now sends it. Misskey,
   Friendica and Akkoma accept it too. A second Pixelfed run on the same day, with this Worker and
   draft-cavage forced, removed a deleted post and a post that was made private.
9. **Pixelfed shows a site's post when a user searches for its address**, also as shipped, because it
   then fetches the post itself. The user can like it and comment on it, and both reach the site. A
   later edit or delete doesn't reach that copy (caveat 1).
10. **A Pixelfed user who cancels a follow stays a follower of the site.** As shipped, every Pixelfed
    follow stays at "requested" (caveat 1). When the user cancels it, Pixelfed 0.15.2 sends no `Undo`,
    so the site, which accepted the follow, keeps the follower.
11. **Corrected (#2969): the site sent one copy of a post, edit or delete for each follower**, also when the
    followers share one inbox: three followers on one Pixelfed server got three copies. Pixelfed showed the
    post once. Since `@dwk/activitypub` 1.0.0-beta.36, which the template now has, an inbox gets one copy.
    A test in `worker.test.ts` counts the requests. The run with Pixelfed was not done again.

What a closed network can't show: how a server treats a site it has no history with (blocklists, spam
limits, moderation queues), delivery under load, and Cloudflare's own edge in front of the actor. Four
settings were changed only to make the test possible: Misskey's federation switch, which is off on a new
server, and its allowance for private addresses; Pixelfed's check for private addresses; and Friendica's system account, which the image's
automatic setup leaves without a name. The Akkoma image is from June 2024, the newest that the project has
on Docker Hub.

`@dwk/activitypub`'s own conformance actor passed on pixelfed.social on 2026-07-20 (follow, photo, alt
text, content warning). That run had an earlier version of the package, a plain handle and not this
Worker, so it doesn't show that a site's posts reach Pixelfed today.

## What the actor actually serves

Reconstructed from `Resources/Template/worker/worker.ts` (`activityPubConfig`,
`withPreferredUsername`, `handleWebFinger`, `fanOutMicropubCreateToActivityPub`) and the pinned
package's `dist/as2.js` / `dist/object.js` / `dist/signature.js`. No deployed Anglesite actor was
reachable from this session (the only Anglesite-adjacent domain probed, `dwk.io`, forwards its
WebFinger to a Mastodon 4.7.1 instance), so this is the shape the code produces, not a capture.

**WebFinger** — `GET /.well-known/webfinger?resource=acct:example.com@example.com` →
`200 application/jrd+json`, `access-control-allow-origin: *`:

```json
{
  "subject": "acct:example.com@example.com",
  "links": [
    { "rel": "self", "type": "application/activity+json", "href": "https://example.com/users/site" }
  ]
}
```

The legacy `acct:site@example.com` (and, with an `AP_USERNAME` override, the hostname default)
resolve too, with `subject` set to the canonical handle. There is no `aliases` array and no
`profile-page` link; neither is required by any consumer checked. The composed worker does
**not** serve `/.well-known/host-meta`; #1242 established that no maintained server needs it
(Pleroma/Akkoma try the lrdd template first but fall back to the canonical WebFinger URL), and
the optional XRD lives in a separate catalog Worker, `@dwk/host-meta`, a site can activate.

**Actor** — `GET /users/site` with an AS2 `Accept`:

```json
{
  "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/security/v1",
    { "manuallyApprovesFollowers": "as:manuallyApprovesFollowers", "toot": "http://joinmastodon.org/ns#",
      "discoverable": "toot:discoverable",
      "webfinger": "https://purl.archive.org/socialweb/webfinger#webfinger",
      "showFeatured": "toot:showFeatured", "showMedia": "toot:showMedia", "showRepliesInMedia": "toot:showRepliesInMedia" }],
  "id": "https://example.com/users/site",
  "type": "Person",
  "preferredUsername": "example.com",
  "name": "<AP_DISPLAY_NAME, else the hostname>",
  "summary": "Posts from example.com",
  "inbox": "https://example.com/users/site/inbox",
  "outbox": "https://example.com/users/site/outbox",
  "followers": "https://example.com/users/site/followers",
  "following": "https://example.com/users/site/following",
  "manuallyApprovesFollowers": false,
  "discoverable": true,
  "publicKey": { "id": "https://example.com/users/site#main-key", "owner": "https://example.com/users/site", "publicKeyPem": "…" },
  "webfinger": "acct:example.com@example.com"
}
```

Notable absences, each checked against the consumers below: **no `endpoints`** (the worker sets
`sharedInbox: false` because `POST /inbox` is the visitor inbox-capture feature, #587); **no
`url`**; **no `icon`**; no `alsoKnownAs`, `featured`, or `attachment` (profile fields).
`type` is `Group` when `AP_ACTOR_TYPE=Group` (#907) — the Group path is outside this pass.

**A published post** — a Micropub create becomes, via the package's `#asOutboxActivity`:

```json
{
  "@context": "https://www.w3.org/ns/activitystreams",
  "id": "https://example.com/users/site/outbox/<uuid>",
  "type": "Create",
  "actor": "https://example.com/users/site",
  "published": "<ISO-8601>",
  "to": ["https://www.w3.org/ns/activitystreams#Public"],
  "cc": ["https://example.com/users/site/followers"],
  "object": {
    "type": "Note",
    "id": "https://example.com/users/site/outbox/<uuid>/object",
    "attributedTo": "https://example.com/users/site",
    "published": "<ISO-8601>",
    "to": ["https://www.w3.org/ns/activitystreams#Public"],
    "content": "<caption, may be empty for a photo-only post>",
    "url": "https://example.com/posts/<slug>?utm_…",
    "attachment": [ { "type": "Image", "url": "https://example.com/media/photo.jpg", "name": "<alt>" } ]
  }
}
```

`content` is the Micropub `content` as-is (plain text or HTML); there is no `summary`/`sensitive`,
no `tag` array, and — the defect — no `mediaType` on attachments.

**Delivery** — one signed `POST` per follower inbox (`(request-target) host date digest
content-type` covered, SHA-256 `Digest`, `content-type: application/activity+json`), which is the
header set every checked verifier requires (Mastodon and Misskey both insist on `digest` for
`POST`). Inbound `Follow`s are stored, auto-accepted (`manuallyApprovesFollowers: false`), and
answered with `{ "type": "Accept", "actor": <actor>, "object": <the Follow, verbatim> }`.

## Method

Static reading of each platform's remote-actor and inbox code on its default branch as of
2026-09-02, chosen for being what the platform's own follow/search path executes — not its docs:

| Platform | Code read (default branch) |
|---|---|
| Mastodon | `app/models/account.rb` (`USERNAME_RE`), `app/services/activitypub/process_account_service.rb`, `app/lib/activitypub/activity/create.rb`, `app/lib/activitypub/parser/media_attachment_parser.rb` |
| Misskey | `packages/backend/src/core/activitypub/models/ApPersonService.ts` (`validateActor`), `ApNoteService.ts`, `ApImageService.ts`, `ApInboxService.ts`, `RemoteUserResolveService.ts`, `WebfingerService.ts` |
| Sharkey | `…/models/ApPersonService.ts` (same `validateActor` regex) |
| Pixelfed | `app/Util/ActivityPub/Helpers.php`, `Inbox.php`, `Inbox/HandlesCreates.php`, `Inbox/HandlesFollows.php`, `Validator/{Follow,Accept}.php`, `config/pixelfed.php` |
| Friendica | `src/Model/APContact.php`, `src/Network/Probe.php`, `src/Core/Search.php`, `src/Protocol/ActivityPub/{Receiver,Processor}.php`, `src/Model/Post/Media.php` |
| Akkoma | `lib/pleroma/user.ex` (`remote_user_changeset`), `lib/pleroma/web/activity_pub/object_validators/user_validator.ex` |
| Pleroma | **not fetched** — `git.pleroma.social` returned 404 for raw files and its API from this network. Akkoma's two files above are Pleroma's, forked; treat the Pleroma row as inferred from that lineage until the live sweep confirms it. |

"Static" in the matrix means "the code path would accept this input"; it says nothing about
instance configuration (blocklists, media limits) or about rendering beyond what the ingestion
code stores.

## Platform × behavior matrix

This corrects and extends the handle design's Decision 2 table. The **Verified** column is the
whole point of #1241: "static" rows become "live" only by running §Live runbook.

| Platform | `@example.com@example.com` resolves | Follow → Accept | Text `Note` | Photo `Note` (as emitted today) | Verified |
|---|---|---|---|---|---|
| Mastodon | yes — `USERNAME_RE` allows interior `.`/`-`; hard limit 2048; `webfinger` back-link accepted with `acct:` prefix (`split_acct` strips it) and **supersedes** `preferredUsername`, so the worker's patched value must stay in sync (it does) | yes; auto-accept | renders | renders — `MediaAttachmentParser` infers the type from the URL and downloads the file | live (prior, per design doc) |
| Threads | yes (per design doc) | — | — | — | live (prior, per design doc) |
| Misskey | yes — `validateActor` requires `/^\w([\w-.]*\w)?$/`, ≤128 chars; search parses `user@host` on the first `@` | yes; `Accept` resolves the embedded `Follow` | renders (HTML → MFM) | renders — `ApImageService` needs only an `https` `url`; `name` becomes alt text | live 2026-12-25 |
| Sharkey / *key forks sharing `ApPersonService` | as Misskey (identical regex) | as Misskey | as Misskey | as Misskey | **static** |
| Pixelfed | yes — `extractUsername` accepts `[A-Za-z0-9_.-]`; actor needs `inbox`, `publicKey.{id,publicKeyPem}`, and `manuallyApprovesFollowers` (absent ⇒ treated as **private**; ours is `false`) | yes; `Accept` validator wants `object.{id,type,actor,object}` — satisfied by the verbatim embedded `Follow` | ignored by design (no attachment) | **dropped** — `verifyAttachments` requires `mediaType` (#1770); after the fix, only `image/jpeg`, `image/jpg`, `image/png`, `image/gif` pass a default-config instance (**no WebP**) | live 2026-12-25: resolves, but gets nothing that the site sends (caveat 1 of the live pass) |
| Friendica | yes — no username grammar; `Search` strips the leading `@`, `APContact::getByURL` accepts any `FILTER_VALIDATE_EMAIL`-shaped address, `nick` = `preferredUsername` | yes; per-actor inbox used when `sharedinbox` is empty | renders (HTML → BBCode) | renders — `Image` with null `mediaType` is stored as `TYPE_UNKNOWN`, then `Post\Media::fetchAdditionalData` HEAD-fetches the URL and upgrades it to an image | live 2026-12-25 |
| Akkoma | yes — `UserValidator` checks `preferredUsername` is valid UTF-8 only; `remote_user_changeset` validates `nickname` (`example.com@example.com`) against an email regex that allows `.` | yes | renders | renders | live 2026-12-25 |
| Pleroma | inferred as Akkoma (same validator lineage; upstream source not fetched) | inferred | inferred | inferred | **unverified** |
| PeerTube | n/a — follows a `Person` but renders `Video` only | — | not rendered | not rendered | out of scope (design doc) |
| Lemmy / PieFed / Mbin | n/a — group-only; v5 Communities path | — | — | — | out of scope (#1241 non-goal) |

### Per-platform notes

**Mastodon.** The FEP-2c59 `webfinger` property matters more than it looks: `ProcessAccountService`
reads it *before* `preferredUsername`, and if it names a handle whose WebFinger lookup does not
loop back to the actor IRI, account processing fails. The worker rewrites it to
`acct:<handle>@<host>` alongside `preferredUsername`, and the alias entries keep the legacy
`acct:site@<host>` resolving, so both forms loop back. Keep `withPreferredUsername` and
`handleWebFinger` deriving from the same `resolvePreferredUsername` — that invariant is what
`worker.test.ts`'s handle tests pin.

**Misskey.** Strictest validator of the set. Besides the username regex it requires `inbox`,
`outbox`, `followers`, `following` to share the actor's host (they do), silently *drops* a
`sharedInbox` on a different host (we send none), and rejects a `Note` whose `id` or
`attributedTo` host differs from the sender's (both are `/users/site/...`). It stores
`preferredUsername` verbatim, so the displayed handle is `@example.com@example.com`.

**Pixelfed.** Three gates in `HandlesCreates`: the object must carry `to` (ours does), must not
be a `Question`, and — for a non-reply `Note` — must pass `verifyNoteAttachment`. Only the last
fails today. Pixelfed also treats a missing `manuallyApprovesFollowers` as *private*; the package
always emits it, so follows show as following, not requested (but see caveats 1 and 10 of the live pass).

**Friendica.** The most forgiving reader and the only one that actively repairs a missing
`mediaType` by fetching the URL. It reads the FEP-2c59 back-link under the *older*
`https://webfinger.net/#` term, not the `purl.archive.org` one the package advertises, so it
falls back to `nick@host` — which is the same handle, so nothing is lost.

**Akkoma / Pleroma.** `preferredUsername` is only checked for UTF-8 validity at ingest; the real
constraint is the changeset's email-regex on `preferredUsername@host`, which a dotted local part
satisfies. Pleroma's own copy could not be fetched (its GitLab 404s raw/API requests from this
network); confirm on a live instance — it is the one row in this table with no primary source.

## Interop caveats for the handle design

Fold these into the design doc's Decision 2 (done in the same change as this document):

- **Pixelfed needs `mediaType`, and its default allow-list excludes WebP** — see #1770.
  Until fixed, "Pixelfed reach" (#1240) is not delivered.
- **No avatar, no profile link** on any platform — see #1771.
- **Misskey caps `preferredUsername` at 128 characters.** Not reachable by a real hostname
  (a registrable hostname is ≤253 characters but practically far shorter); noted for completeness.
- **`www.` hosts.** The username strips `www.` but the handle's domain half is the serving host,
  so a site served at `www.example.com` federates as `@example.com@www.example.com`. Cosmetic, but
  it means the apex should be the canonical origin when both answer.

## Live runbook

Needs: a deployed Anglesite site with ActivityPub active on its production domain, and one
account each on a Pixelfed, Friendica, and Misskey (or Sharkey) instance, plus a Pleroma or Akkoma
instance for the username sweep. Record outcomes by editing the **Verified** column above from
"static" to "live YYYY-MM-DD" and noting any deviation inline.

For each platform:

1. **Resolve.** Search `@example.com@example.com`. Confirm the profile appears with the handle
   shown as `@example.com` (truncated) / `@example.com@example.com` (full). Note the avatar
   (expected: placeholder, #1771) and what the profile link opens.
2. **Follow.** Follow the actor. On the site, confirm the follower appears in the Followers pane
   (`ActivityPubFollowersClient`). On the platform, confirm the state is *following*, not
   *requested* (an `Accept` reached the platform's per-actor inbox — `sharedInbox: false`).
3. **Text Note.** Publish a text-only post from the app. Record whether and how it renders
   (Pixelfed: expected absent). Note HTML handling (links, paragraphs) and whether the post's
   `url` is linked.
4. **Photo Note.** Publish a post with one JPEG photo and alt text, and one with a WebP photo.
   Record rendering, alt text, and — on Pixelfed — whether the JPEG appears only after
   #1770 ships and whether the WebP ever does.
5. **Unfollow.** Unfollow and confirm the site's follower count drops (the `Undo(Follow)` path).

Pleroma/Akkoma sweep: steps 1–2 only; the question is whether the dotted handle resolves and
displays. Record it in the Pleroma row, which is otherwise inferred.

Any deviation from the static prediction becomes its own issue against the actor/worker
composition (#1241 non-goals) — do not add platform-specific code here.

## Sources

- [W3C ActivityPub](https://www.w3.org/TR/activitypub/), [RFC 7033 WebFinger](https://www.rfc-editor.org/rfc/rfc7033.html),
  [FEP-2c59 Discovery of a Webfinger address from an ActivityPub actor](https://codeberg.org/fediverse/fep/src/branch/main/fep/2c59/fep-2c59.md)
- Mastodon: [`account.rb`](https://github.com/mastodon/mastodon/blob/main/app/models/account.rb),
  [`process_account_service.rb`](https://github.com/mastodon/mastodon/blob/main/app/services/activitypub/process_account_service.rb),
  [`media_attachment_parser.rb`](https://github.com/mastodon/mastodon/blob/main/app/lib/activitypub/parser/media_attachment_parser.rb)
- Misskey: [`ApPersonService.ts`](https://github.com/misskey-dev/misskey/blob/develop/packages/backend/src/core/activitypub/models/ApPersonService.ts),
  [`ApNoteService.ts`](https://github.com/misskey-dev/misskey/blob/develop/packages/backend/src/core/activitypub/models/ApNoteService.ts),
  [`ApImageService.ts`](https://github.com/misskey-dev/misskey/blob/develop/packages/backend/src/core/activitypub/models/ApImageService.ts)
- Sharkey: [`ApPersonService.ts`](https://activitypub.software/TransFem-org/Sharkey/-/blob/develop/packages/backend/src/core/activitypub/models/ApPersonService.ts)
- Pixelfed: [`Helpers.php`](https://github.com/pixelfed/pixelfed/blob/dev/app/Util/ActivityPub/Helpers.php),
  [`HandlesCreates.php`](https://github.com/pixelfed/pixelfed/blob/dev/app/Util/ActivityPub/Inbox/HandlesCreates.php),
  [`HandlesFollows.php`](https://github.com/pixelfed/pixelfed/blob/dev/app/Util/ActivityPub/Inbox/HandlesFollows.php),
  [`config/pixelfed.php`](https://github.com/pixelfed/pixelfed/blob/dev/config/pixelfed.php)
- Friendica: [`APContact.php`](https://github.com/friendica/friendica/blob/develop/src/Model/APContact.php),
  [`Receiver.php`](https://github.com/friendica/friendica/blob/develop/src/Protocol/ActivityPub/Receiver.php),
  [`Post/Media.php`](https://github.com/friendica/friendica/blob/develop/src/Model/Post/Media.php)
- Akkoma: [`user.ex`](https://akkoma.dev/AkkomaGang/akkoma/src/branch/develop/lib/pleroma/user.ex),
  [`user_validator.ex`](https://akkoma.dev/AkkomaGang/akkoma/src/branch/develop/lib/pleroma/web/activity_pub/object_validators/user_validator.ex)
- `@dwk/activitypub` 1.0.0-beta.4 and `@dwk/webfinger` 1.0.0-beta.2 as published on npm
  (`dist/as2.js`, `dist/object.js`, `dist/signature.js`, `dist/jrd.js`, `dist/handler.js`)
