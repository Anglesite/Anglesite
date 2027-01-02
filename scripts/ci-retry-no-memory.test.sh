#!/usr/bin/env bash
# Tests for ci-retry-no-memory.sh, with a stub command that fails as told.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/ci-retry-no-memory.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export ANGLESITE_RETRY_WAIT_SECONDS=0 RUNNER_TEMP="$WORK"
fail() { echo "FAIL: $*" >&2; exit 1; }

cat > "$WORK/stub" <<'STUB'
#!/usr/bin/env bash
# stub <runs file> <runs that fail> <message>
echo run >> "$1"
if [ "$(wc -l < "$1")" -le "$2" ]; then echo "$3" >&2; exit 74; fi
STUB
chmod +x "$WORK/stub"
no_memory='ld: file cannot be open()ed, errno=12 (Cannot allocate memory) path=libcache.tbd'

check() { # <name> <runs that fail> <message> <expected status> <expected runs>
  local status=0 runs
  "$script" "$WORK/stub" "$WORK/$1" "$2" "$3" >/dev/null 2>&1 || status=$?
  runs=$(($(wc -l < "$WORK/$1")))
  [ "$status" -eq "$4" ] || fail "$1: exit status $status, expected $4"
  [ "$runs" -eq "$5" ] || fail "$1: $runs runs, expected $5"
}
check passes 0 '' 0 1
check no-memory-once 1 "$no_memory" 0 2
check no-memory-always 9 "$no_memory" 74 2
check other-failure 1 'error: cannot find Foo in scope' 74 1

if "$script" >/dev/null 2>&1; then fail "a call with no command passed"; fi
echo "ci-retry-no-memory.test.sh: all cases passed"
