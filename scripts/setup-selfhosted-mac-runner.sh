#!/usr/bin/env bash
# Installs the GitHub Actions runner that serves the `anglesite-ci` label on an Apple-silicon
# Mac: the machine macos-selfhosted-nightly.yml runs on, and the one ci.yml's macOS jobs move
# to when the SELFHOSTED_MAC_JOBS repository variable names them.
#
# The runner executes whatever a workflow in this repository tells it to, so it runs as a
# dedicated *standard* account, never as an admin or as the machine owner's own account: a
# job can then read that account's files and nothing else. It still has the network the Mac
# has. Create the account first (it asks for a new password):
#
#   sudo sysadminctl -addUser anglesite-ci -fullName "Anglesite CI" -password -
#
# The account must stay logged in. The test suite needs what only a login session gives it: a
# login keychain, the pasteboard and security-scoped bookmarks. Log in to it once from the
# login window (its first login creates its keychain), then switch back with Fast User
# Switching and leave it logged in. After a restart, log it in again: FileVault turns off
# automatic login, and the runner starts only when the account logs in.
#
# Then run this script as an admin, with a fresh registration token on stdin (tokens expire
# after an hour, and piping keeps it off the screen and out of shell history):
#
#   gh api -X POST repos/Anglesite/Anglesite/actions/runners/registration-token --jq .token \
#     | sudo bash scripts/setup-selfhosted-mac-runner.sh
#
# It unpacks the pinned runner release into the account's ~/actions-runner, registers it, and
# installs a LaunchAgent in the account's ~/Library/LaunchAgents that runs it in the account's
# login session. (An earlier version installed a LaunchDaemon, which runs with no login session;
# about 60 keychain, pasteboard and bookmark tests fail there. This script removes that daemon.)
# If the account is logged in now, the runner starts at once; otherwise at its next login. Safe
# to run again: an already registered runner is left registered and only the agent is
# reinstalled (no token needed then; pass `< /dev/null`). Running it again stops any job the
# runner is in the middle of.
#
# To remove, from an admin account while anglesite-ci is logged in:
#   sudo launchctl bootout gui/$(id -u anglesite-ci) /Users/anglesite-ci/Library/LaunchAgents/io.dwk.anglesite.ci-runner.plist
# (or log the account out instead), delete that plist, remove the runner under the
# repository's Settings ▸ Actions ▸ Runners, and delete the account. To remove only runner N>1,
# use io.dwk.anglesite.ci-runner-N.plist in those steps and keep the account, which runner 1
# still uses.
#
# A second runner on the same Mac, in the same account and with the same label, so two jobs
# run at once: set ANGLESITE_CI_RUNNER_INDEX=2 (with a new registration token on stdin):
#
#   gh api -X POST repos/Anglesite/Anglesite/actions/runners/registration-token --jq .token \
#     | sudo ANGLESITE_CI_RUNNER_INDEX=2 bash scripts/setup-selfhosted-mac-runner.sh
#
# Runner N>1 lives in ~/actions-runner-N, registers as <host>-anglesite-ci-N and runs as the
# LaunchAgent io.dwk.anglesite.ci-runner-N. Every runner gets its own scratch folder for the
# tests' UserDefaults suites (ANGLESITE_TEST_SCRATCH_DIR, _test-scratch/ in its folder), so one
# job's leak check (scripts/check-test-userdefaults-leak.sh) does not see the other job's live
# suites. Setting TMPDIR would not do it: Foundation on Darwin takes the per-user confstr
# folder first. build-test's test steps go through scripts/swift-test.sh, whose lock in /tmp
# makes them take turns across the whole Mac, the nightly included.
#
# `--print-plist` prints the LaunchAgent it would install (for `plutil -lint`) and exits.
set -euo pipefail

RUNNER_USER="${ANGLESITE_CI_USER:-anglesite-ci}"
RUNNER_VERSION=2.338.2
# SHA-256 of actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz, as published in that release's
# notes at https://github.com/actions/runner/releases. Bump both together. (The runner
# updates itself after that; this pin only covers the first install.)
RUNNER_SHA256=25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388
REPO_URL=https://github.com/Anglesite/Anglesite
RUNNER_LABEL=anglesite-ci
RUNNER_INDEX="${ANGLESITE_CI_RUNNER_INDEX:-1}"
case "$RUNNER_INDEX" in
  ''|*[!0-9]*|0*) echo "error: ANGLESITE_CI_RUNNER_INDEX must be 1, 2, 3, ..." >&2; exit 1 ;;
esac
# Runner 1 keeps the names it always had; runner N>1 gets "-N" on each.
suffix=""
[ "$RUNNER_INDEX" = 1 ] || suffix="-$RUNNER_INDEX"
RUNNER_DIR="actions-runner$suffix"
AGENT_LABEL="io.dwk.anglesite.ci-runner$suffix"
# Where the earlier versions of this script put the runner. Removed on install.
OLD_DAEMON_PLIST="/Library/LaunchDaemons/io.dwk.anglesite.ci-runner.plist"
tarball="actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz"

agent_plist() { # <home directory>
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_LABEL</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>WorkingDirectory</key><string>$1/$RUNNER_DIR</string>
  <key>ProgramArguments</key>
  <array><string>$1/$RUNNER_DIR/run.sh</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>$1</string>
    <key>USER</key><string>$RUNNER_USER</string>
    <key>LOGNAME</key><string>$RUNNER_USER</string>
    <key>PATH</key><string>/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin</string>
    <key>ANGLESITE_TEST_SCRATCH_DIR</key><string>$1/$RUNNER_DIR/_test-scratch</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$1/$RUNNER_DIR/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$1/$RUNNER_DIR/launchd.err.log</string>
</dict>
</plist>
PLIST
}

if [ "${1:-}" = --print-plist ]; then
  agent_plist "/Users/$RUNNER_USER"
  exit 0
fi

die() { echo "error: $*" >&2; exit 1; }

[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || die "this installs the Apple-silicon macOS runner; this machine is $(uname -s) $(uname -m)."
[ "$(id -u)" = 0 ] || die "run with sudo (it acts as the '$RUNNER_USER' account and removes the old system LaunchDaemon)."
id "$RUNNER_USER" >/dev/null 2>&1 || die "no '$RUNNER_USER' account. Create it first: sudo sysadminctl -addUser $RUNNER_USER -fullName \"Anglesite CI\" -password -"
if dseditgroup -o checkmember -m "$RUNNER_USER" admin >/dev/null 2>&1; then
  die "'$RUNNER_USER' is an administrator. CI jobs would run with admin rights; use a standard account."
fi

home=$(dscl . -read "/Users/$RUNNER_USER" NFSHomeDirectory | awk '{print $2}')
[ -n "$home" ] || die "could not find the home directory of '$RUNNER_USER'."
[ -d "$home" ] || createhomedir -c -u "$RUNNER_USER" >/dev/null
as_runner() { sudo -u "$RUNNER_USER" -H "$@"; }

if [ -f "$home/$RUNNER_DIR/.runner" ]; then
  echo "Runner already registered in $home/$RUNNER_DIR; leaving the registration as is."
else
  token=""
  if [ ! -t 0 ]; then IFS= read -r token || true; fi
  [ -n "$token" ] || die "no registration token on stdin. See the usage at the top of this script."

  # Use the tarball beside this script if someone already fetched it, else download it.
  # Either way it must match the pinned checksum before anything is unpacked.
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  staging=$(mktemp -d)
  trap 'rm -rf "$staging"' EXIT
  if [ -f "$here/pkg/$tarball" ]; then
    cp "$here/pkg/$tarball" "$staging/$tarball"
  else
    curl -fsSL -o "$staging/$tarball" "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
  fi
  echo "$RUNNER_SHA256  $staging/$tarball" | shasum -a 256 --check >/dev/null \
    || die "$tarball does not match the pinned SHA-256; not installing it."

  as_runner mkdir -p "$home/$RUNNER_DIR"
  # Fed on stdin: root opens the verified file, the runner account only unpacks the bytes.
  # (root's temp directory sits under a path that account cannot traverse.)
  as_runner tar -xzf - -C "$home/$RUNNER_DIR" < "$staging/$tarball"
  # --disableupdate is deliberately absent: GitHub stops sending jobs to runners that fall
  # too far behind, and an unattended machine will.
  (cd "$home/$RUNNER_DIR" && as_runner ./config.sh --unattended --url "$REPO_URL" --token "$token" \
      --name "$(scutil --get LocalHostName 2>/dev/null || hostname -s)-$RUNNER_LABEL$suffix" \
      --labels "$RUNNER_LABEL" --work _work --replace)
fi

# The LaunchDaemon from earlier versions: stop it before the agent starts, so only one runner
# process holds the registration.
if [ -f "$OLD_DAEMON_PLIST" ]; then
  launchctl bootout system "$OLD_DAEMON_PLIST" 2>/dev/null || true
  for _ in $(seq 1 30); do
    launchctl print "system/io.dwk.anglesite.ci-runner" >/dev/null 2>&1 || break
    sleep 1
  done
  rm -f "$OLD_DAEMON_PLIST"
  echo "Removed the old LaunchDaemon $OLD_DAEMON_PLIST."
fi

uid=$(id -u "$RUNNER_USER")
as_runner mkdir -p -m 700 "$home/$RUNNER_DIR/_test-scratch"
agent_dir="$home/Library/LaunchAgents"
agent_path="$agent_dir/$AGENT_LABEL.plist"
as_runner mkdir -p "$agent_dir"
agent_plist "$home" | as_runner tee "$agent_path" >/dev/null
chmod 644 "$agent_path"

# gui/<uid> exists only while the account is logged in (at the screen or behind Fast User Switching).
if launchctl print "gui/$uid" >/dev/null 2>&1; then
  launchctl bootout "gui/$uid" "$agent_path" 2>/dev/null || true
  # bootout can return before the old job has finished exiting (run.sh may be mid-job), and
  # bootstrapping the same label too soon fails with 5 (I/O error) or 37 (in progress).
  for _ in $(seq 1 30); do
    launchctl print "gui/$uid/$AGENT_LABEL" >/dev/null 2>&1 || break
    sleep 1
  done
  launchctl bootstrap "gui/$uid" "$agent_path" \
    || die "could not start the agent in the running session; log out of '$RUNNER_USER' and log in again to start it."
  echo "Runner installed and started in $RUNNER_USER's login session."
else
  echo "Runner installed. It starts when '$RUNNER_USER' logs in: log in to that account once"
  echo "from the login window, then switch back with Fast User Switching and leave it logged in."
fi
echo "Check it is online:  gh api repos/Anglesite/Anglesite/actions/runners --jq '.runners[] | \"\\(.name) \\(.status)\"'"
echo "Its log:             $home/$RUNNER_DIR/launchd.out.log and $home/$RUNNER_DIR/_diag/"
