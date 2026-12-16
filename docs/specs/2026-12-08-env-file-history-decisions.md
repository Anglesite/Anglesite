# Environment files in unpushed history: block, never rewrite, back up a snapshot

**Date:** 2026-12-08
**Status:** current
**Issue:** #2350, #2389, #2406 (follows #2306 "Remove It"; related: #1959 source push gate, #72 git is the source of truth)

## Context

"Remove It" (#2306) stops tracking an environment file (`.env`, `.env.*`) and adds it to
`.gitignore`. The source scan then passes, because it reads only the current files. But the
file is still in earlier commits. A backup (`BackupCommand`) and "Publish to GitHub"
(`RepoBootstrap.publish`) push the branch, so those commits, and the passwords or keys in the
file, would leave the Mac. A deploy is not affected: it sends the built site, not git history.

The owner answered four questions on 2026-12-08, and two more for #2389 the same day.

## Decisions

1. **Detect: block.** `SourcePublishGate` runs a history check (`EnvFileHistory`) after its
   integrity check. It reads only the commits `origin` does not have (reachable from `HEAD`,
   not from a tip `origin` advertises now — see decision 5). A commit that adds or changes an environment file that `HEAD` no
   longer has is a blocker (`.envFileInHistory`). A file still in `HEAD` is left to the source
   scan, which has its own repair. When the history cannot be read, the gate refuses; it never
   passes by default. File contents are never read.
2. **Repair: no rewrite.** Anglesite never rewrites history. Rewriting would fight iCloud sync
   (`SyncEngine` merges branches between Macs), and the owner must not adjudicate git.
3. **Unblock: snapshot backups.** The blocker's fix (`snapshot-backup`) is "Back Up Current
   Files Only" (or "Publish Current Files Only"). A snapshot (`SnapshotBackup`) makes one new
   commit: the tree of `HEAD`, the parent is the remote branch's tip after a fetch (none for a
   first publish), and the message ends with the trailer `Anglesite-Snapshot: <local HEAD>`. It
   is pushed as `<snapshot>:refs/heads/<branch>` (a fast-forward), and
   `refs/remotes/origin/<branch>` moves to it. `HEAD` and the local branch do not move, and iCloud
   sync is not touched. The gate skips the history check for a snapshot (it sends no history),
   but the source scan still checks every snapshot.
   - **Never over outside work.** A snapshot replaces the remote's files with this Mac's, so it
     is refused when the remote tip's content is not in local history (the tip is not an
     ancestor of `HEAD`, and its trailer names no local ancestor). That keeps commits pushed from
     somewhere else (#72).
   - **The mode persists.** A backup whose remote tip carries the trailer stays in snapshot mode,
     read without a fetch. A Mac whose normal push is rejected fetches and checks the trailer,
     then sends a snapshot. A first squash-to-one-commit design was dropped because iCloud sync
     would merge the old history back.
   - **Publish.** A snapshot publish creates the repository without a push
     (`RepoProvider.create`), then sends one root snapshot.
4. **Copy: a password hint.** The "Remove It" success text now says to change passwords or
   keys that were backed up or published before. Removing the file does not undo a copy that
   already left the Mac.
5. **Ask the remote (#2389).** The history check lists `origin`'s refs before every backup or
   publish (`git ls-remote`; libgit2 `git_remote_connect` + `git_remote_ls` on the Mac). It does
   not trust `refs/remotes/origin/*`: that view can be left from an earlier `origin` (a
   `set-url`, or a repository deleted and made again) and would hide commits the remote never
   had. Only an advertised tip that is a local commit hides history. A tip this Mac does not
   have hides nothing, so the range can only grow: a false block is possible, a missed file is
   not. A site with no `origin` has sent nothing.
6. **Offline: stop (#2389).** When `origin` cannot be listed (no network, an expired sign-in),
   the gate refuses with "Anglesite couldn't reach your backup copy to see what it already
   has." It never falls back to the old view.
   The listing has a 30 s deadline, and a cancelled backup returns at once. On the Mac,
   libgit2's own server timeouts (15 s to connect, 60 s per read or write; #2406) also end the
   stalled call itself.

## Consequences

- The remote branch of a snapshot site is a line of snapshots, one per backup. Its history is
  shorter than the local history; the local copy (and iCloud) keeps the full history.
- A remote that already holds the file (pushed before Anglesite knew) is out of scope: the
  history check ignores what the remote has. The password hint covers that case.
- Every backup and publish makes one more round trip to the remote, and needs the network
  before it can start. A backup could not finish offline before, so no new failure is added.
- A tip pushed from another Mac that this Mac has not fetched hides nothing. That can block an
  environment file the remote already has; the snapshot backup still unblocks it.
- Snapshot pushes use only fetch, a detached commit (`git_commit_create` with no ref update),
  push by refspec and a ref update — no new dependency.
