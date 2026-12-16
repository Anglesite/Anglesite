#!/usr/bin/env bash
# Installs the GitHub Actions runner that serves the `anglesite-ci` label on an Apple-silicon
# Mac: the machine macos-selfhosted-nightly.yml runs on, and the one ci.yml's macOS jobs move
# to when the SELFHOSTED_MAC_JOBS repository variable names them.
#
# The runner executes whatever a workflow in this repository tells it to, so it runs as a
# dedicated *standard* account, never as an admin or as the machine owner's own account: a
# job can then read that account's files and nothing else. It still has the network the Mac
# has. Create the account first (it asks for a new password; the account never needs to log
# in):
#
#   sudo sysadminctl -addUser anglesite-ci -fullName "Anglesite CI" -password -
#
# Then run this script as an admin, with a fresh registration token on stdin (tokens expire
# after an hour, and piping keeps it off the screen and out of shell history):
#
#   gh api -X POST repos/Anglesite/Anglesite/actions/runners/registration-token --jq .token \
#     | sudo bash scripts/setup-selfhosted-mac-runner.sh
#
# It unpacks the pinned runner release into the account's ~/actions-runner, registers it, and
# installs a LaunchDaemon that runs it as that account from boot. A LaunchDaemon rather than
# the runner's own `svc.sh` LaunchAgent, because an agent only runs while its user is logged
# in at the screen. Safe to run again: an already registered runner is left registered and
# only the daemon is reinstalled (no token needed then; pass `< /dev/null`).
#
# To remove: `sudo launchctl bootout system /Library/LaunchDaemons/io.dwk.anglesite.ci-runner.plist`,
# delete that plist, remove the runner under the repository's Settings ▸ Actions ▸ Runners,
# and delete the account.
#
# `--print-plist` prints the LaunchDaemon it would install (for `plutil -lint`) and exits.
set -euo pipefail

RUNNER_USER="${ANGLESITE_CI_USER:-anglesite-ci}"
RUNNER_VERSION=2.338.2
# SHA-256 of actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz, as published in that release's
# notes at https://github.com/actions/runner/releases. Bump both together. (The runner
# updates itself after that; this pin only covers the first install.)
RUNNER_SHA256=25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388
REPO_URL=https://github.com/Anglesite/Anglesite
RUNNER_LABEL=anglesite-ci
DAEMON_LABEL=io.dwk.anglesite.ci-runner
DAEMON_PLIST="/Library/LaunchDaemons/$DAEMON_LABEL.plist"
tarball="actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz"

daemon_plist() { # <home directory>
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$DAEMON_LABEL</string>
  <key>UserName</key><string>$RUNNER_USER</string>
  <key>WorkingDirectory</key><string>$1/actions-runner</string>
  <key>ProgramArguments</key>
  <array><string>$1/actions-runner/run.sh</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>$1</string>
    <key>USER</key><string>$RUNNER_USER</string>
    <key>LOGNAME</key><string>$RUNNER_USER</string>
    <key>PATH</key><string>/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$1/actions-runner/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$1/actions-runner/launchd.err.log</string>
</dict>
</plist>
PLIST
}

if [ "${1:-}" = --print-plist ]; then
  daemon_plist "/Users/$RUNNER_USER"
  exit 0
fi

die() { echo "error: $*" >&2; exit 1; }

[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || die "this installs the Apple-silicon macOS runner; this machine is $(uname -s) $(uname -m)."
[ "$(id -u)" = 0 ] || die "run with sudo (it installs a LaunchDaemon and acts as the '$RUNNER_USER' account)."
id "$RUNNER_USER" >/dev/null 2>&1 || die "no '$RUNNER_USER' account. Create it first: sudo sysadminctl -addUser $RUNNER_USER -fullName \"Anglesite CI\" -password -"
if dseditgroup -o checkmember -m "$RUNNER_USER" admin >/dev/null 2>&1; then
  die "'$RUNNER_USER' is an administrator. CI jobs would run with admin rights; use a standard account."
fi

home=$(dscl . -read "/Users/$RUNNER_USER" NFSHomeDirectory | awk '{print $2}')
[ -n "$home" ] || die "could not find the home directory of '$RUNNER_USER'."
[ -d "$home" ] || createhomedir -c -u "$RUNNER_USER" >/dev/null
as_runner() { sudo -u "$RUNNER_USER" -H "$@"; }

if [ -f "$home/actions-runner/.runner" ]; then
  echo "Runner already registered in $home/actions-runner; leaving the registration as is."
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

  as_runner mkdir -p "$home/actions-runner"
  # Fed on stdin: root opens the verified file, the runner account only unpacks the bytes.
  # (root's temp directory sits under a path that account cannot traverse.)
  as_runner tar -xzf - -C "$home/actions-runner" < "$staging/$tarball"
  # --disableupdate is deliberately absent: GitHub stops sending jobs to runners that fall
  # too far behind, and an unattended machine will.
  (cd "$home/actions-runner" && as_runner ./config.sh --unattended --url "$REPO_URL" --token "$token" \
      --name "$(scutil --get LocalHostName 2>/dev/null || hostname -s)-$RUNNER_LABEL" \
      --labels "$RUNNER_LABEL" --work _work --replace)
fi

daemon_plist "$home" > "$DAEMON_PLIST"
chown root:wheel "$DAEMON_PLIST"
chmod 644 "$DAEMON_PLIST"
launchctl bootout system "$DAEMON_PLIST" 2>/dev/null || true
launchctl bootstrap system "$DAEMON_PLIST"

echo "Runner installed and started as '$RUNNER_USER'."
echo "Check it is online:  gh api repos/Anglesite/Anglesite/actions/runners --jq '.runners[] | \"\\(.name) \\(.status)\"'"
echo "Its log:             $home/actions-runner/launchd.out.log and $home/actions-runner/_diag/"
