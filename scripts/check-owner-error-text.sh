#!/usr/bin/env bash
# Keeps raw error text out of owner-facing copy (#2292). Owner text says what happened, what is
# safe, and the one next step; an error's `localizedDescription` can hold file paths, codes, and
# tool names, so it belongs under Show Details (`OwnerFacingCopy.failure(_:safe:next:error:)` and
# `FailureDetailsView` / `FailureNote`) or in the Debug pane — not interpolated into a `Text`, an
# alert message, or a model's error string.
#
# A plain ban on the word `localizedDescription` in Sources/AnglesiteApp. It started as a per-file
# ratchet with a baseline file; #2292 cleared every entry, so the baseline is gone (#2428
# follow-up). For a Debug-pane or log line, prefer `OwnerPhrasing.technicalDetail(for:)`, which
# needs no exception. A line that must use `localizedDescription` for something other than owner
# text (an `os.Logger` line, a comparison) can opt out with the marker `owner-error-text: not
# shown` on the same line.
#
# Not a complete guard: it matches only the word `localizedDescription`. `"\(error)"` and
# `String(describing: error)` in owner text get past it, so a green run doesn't mean the app shows
# no raw errors — review those by eye.
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

marker="owner-error-text: not shown"

# Fail closed: `git grep` exits 1 for no matches but above 1 on an error, and an error must not
# pass as "zero uses".
set +e
found="$(git grep --untracked -n -F 'localizedDescription' -- 'Sources/AnglesiteApp/*.swift')"
rc=$?
set -e
if (( rc > 1 )); then
  echo "error: git grep failed (exit $rc); cannot check Sources/AnglesiteApp." >&2
  exit 1
fi
matches="$(grep -v -F "$marker" <<<"$found" || true)"

if [[ -n "$matches" ]]; then
  echo "error: localizedDescription in Sources/AnglesiteApp:" >&2
  sed 's/^/  /' <<<"$matches" >&2
  echo >&2
  echo "Owner-facing text must not quote an error's localizedDescription (#2292). Write what happened," >&2
  echo "what is safe, and the next step with OwnerFacingCopy.failure(_:safe:next:error:), and show the" >&2
  echo "error with FailureDetailsView or FailureNote. For a Debug-pane line use" >&2
  echo "OwnerPhrasing.technicalDetail(for:); a log-only line can carry the marker \"$marker\"." >&2
  exit 1
fi

echo "ok: no localizedDescription in owner-facing app code"
