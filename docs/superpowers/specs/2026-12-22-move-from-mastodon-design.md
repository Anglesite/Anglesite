# Move from Mastodon assistant

**Date:** 2026-12-22
**Status:** current
**Issue:** [#2671](https://github.com/Anglesite/Anglesite/issues/2671)

An owner moves the followers of a Mastodon account to their site, and the site then follows the same
accounts. The owner types the old handle, signs in, confirms once, and presses one button on the old
server. This page records the decisions that the code alone doesn't explain.

## Parts

| Part | Where |
|---|---|
| Old account: sign-in, profile, following list, `moved` | `MastodonAccountClient` |
| Place in the move, saved in `Config/mastodon-move.json` | `MastodonMoveRecord` |
| Moved From, picture, banner, `fediverse` section, Workers, commit | `MastodonMovePreparation` |
| Checks on the live site and the old server | `MastodonMoveChecker` |
| Follows after the move | `MastodonRefollow` |
| Places in the site that still name the old account | `OldAccountLinks` |
| Steps and resuming | `MastodonMoveModel`, shown by `MastodonMoveSheetView` |

Everything but the sheet is in AnglesiteCore, and its tests run on Linux with recorded answers.

## Decisions

- **No Cloudflare service is added.** The site's own Worker already has the Fediverse account, its
  outbox and its keys. The app drives the move, because only the app has the owner's sign-in.
- **The sign-in is never stored.** The issue asked to delete the token after the move. The app reads
  all that it needs at once, revokes the token, and saves only the results. The move is then watched
  through the public account lookup. If the revoke fails, the sheet tells the owner how to remove the
  app on the old server.
- **One confirmation.** The review step shows the number of follows and the things that can't be
  undone. Its one button covers the publish and the later follows. Nothing on the site changes, and
  no follow is sent, before it.
- **The checks run twice.** They run after the publish, and again just before the move page opens. A
  failed check never opens the page. Mastodon and each follower's server compare `alsoKnownAs` as an
  exact string, so the check does too.
- **A follow is saved as sent before it is sent.** A quit in between can lose one follow for a day,
  but never sends one twice. The second round, 24 hours later, covers it. There is no third round.
- **An answer that never came counts as sent,** and so does an error on the server. A clear refusal
  by the site puts the account back in the list. A refusal of one account skips it, so that it can't
  block the ones after it.
- **An account that moved is followed at its new address** ([#2694](https://github.com/Anglesite/Anglesite/issues/2694)).
  Mastodon refuses a follow of the old one. The old server's list has the new address. For an account
  from a file, and for one that didn't accept in a day, the app reads `movedTo` in the actor document,
  and the new account must list the old one. When a server is gone, or answers only signed requests,
  the app uses the old server's record of the account. The site's Worker makes the same check when it
  sends a follow (`@dwk/activitypub` 1.0.0-beta.22 and later). The app still needs its own: it must
  count the new address, not the old one, and not ask a second time.
- **The follows are unlisted.** Each one is addressed with `bto`, which keeps it out of the public
  outbox. Mastodon shows the outbox's total as the number of posts, so 500 follows would show as 500
  posts.
- **A server can hide the account from everyone who isn't signed in.** The app then can't see the
  move, so the sheet has a button for the owner to say that it is done. An account that has already
  moved can't sign in to any app, so the owner uses the exported file.
- **The profile goes to the Worker as one JSON variable,** `AP_PROFILE`. A bio has line breaks and
  quotes that each config format escapes in its own way. The Worker drops each part it can't use,
  because `@dwk/activitypub` refuses to serve the whole actor for one bad link.
- **The old server gets an end date** ([#2696](https://github.com/Anglesite/Anglesite/issues/2696)).
  It is the start of the first day that is 75 hours or more after the move. That is the longest that
  Mastodon can take for its [16 more tries of a delivery](https://github.com/mastodon/mastodon/blob/main/app/workers/activitypub/delivery_worker.rb).
  The date shows only when the second round of follows is complete, because that round can ask the old
  server for an account. The app counts from when it saw the move, which can only be later.
- **The app closes nothing.** It can't see who runs the old server, and the end of a server can't be
  undone. It lists the places that name the old account and changes none, because a post about the move
  can be right as it is. The Moved From list isn't in that list: it must keep the old account.

## Limits

- The follows go out only while the site is open in Anglesite.
- A site keeps the Worker code from its first publish
  ([#2642](https://github.com/Anglesite/Anglesite/issues/2642)). An older site may not serve
  `alsoKnownAs` or the copied profile. The check catches the first before the move, but another
  publish can't put it right until that issue is done.
- An account that moved can have a server that the app can't read, while the old server also hides its
  records. The app then asks for the old address two times. The Worker follows the new one, but the
  assistant shows the account as not accepted.
- Mutes, blocks, lists, bookmarks and old posts don't move.
