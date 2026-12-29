#!/usr/bin/env bash
# The Mac half of `SECOND_DEVICE=mac Scripts/same-account-smoke.sh`: launches the Mac app
# in THIS macOS user when that script, running in the checkout owner's user, asks for it.
#
# Run it in Terminal of a separate macOS user that is signed in to the Owner simulator's
# test Apple ID, with iCloud Calendar on. Leave it running; stop it with Control-C.
#
# It refuses to run in the checkout owner's own user (whose iCloud holds real data) and on
# any Apple ID but the Owner simulator's. It never signs anything in or out.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHARED="$ROOT_DIR/build/mac-second-device"
APP="$ROOT_DIR/build/mac-dev/Build/Products/Debug-maccatalyst/OurDays.app"

say() { printf '\033[1;36m[mac agent]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[mac agent]\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -un)" != "$(stat -f %Su "$ROOT_DIR")" ] \
  || die "This is the account that owns the checkout, with your own iCloud. Run it in the test user."
[ "$(id -u)" -ne 0 ] || die "Don't run this as root."
[ -d "$APP" ] || die "No Mac app yet: start 'SECOND_DEVICE=mac Scripts/same-account-smoke.sh' in the other user first."
[ -r "$SHARED/inbox/account" ] && [ -w "$SHARED/outbox" ] \
  || die "Not set up yet: start 'SECOND_DEVICE=mac Scripts/same-account-smoke.sh' in the other user first."

quit_app() {
  pkill -u "$(id -u)" -f "$APP/Contents/MacOS/OurDays" 2>/dev/null || return 0
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -u "$(id -u)" -f "$APP/Contents/MacOS/OurDays" >/dev/null || return 0
    sleep 0.5
  done
}
open_app() { # open_app <log file> [args...]; by full path, never the installed release
  local log="$1"; shift
  quit_app
  ( umask 022; : > "$log" )
  open -n -a "$APP" --env NSUnbufferedIO=YES --stdout "$log" --stderr "$log" --args "$@"
}

# ---------- Whose iCloud is this? ----------
# The app reports a hash of its CloudKit user and quits before it reads or writes anything.
check="$SHARED/outbox/account-$(date +%s)-$RANDOM.log"
open_app "$check" -ShareCalReportMemberIDAndExit
for _ in $(seq 1 60); do grep -q "ShareCalDiag memberID" "$check" && break; sleep 1; done
grep -q "ShareCalDiag memberID sha256=" "$check" \
  || die "Could not tell which iCloud account this user has. Sign in to iCloud first. ($check)"
grep -q "memberID sha256=$(cat "$SHARED/inbox/account")" "$check" \
  || die "This user is signed in to another Apple ID than the Owner simulator. Nothing was synced."

# ---------- Wait for requests ----------
trap 'rm -f "$SHARED/outbox/alive"; quit_app' EXIT
trap 'exit 0' INT TERM
request="$SHARED/inbox/request"
seen="$(head -1 "$request" 2>/dev/null || true)"   # left by an earlier run
say "Ready, on the test account. Waiting for the smoke script; leave this window open."
while true; do
  touch "$SHARED/outbox/alive"
  id="$(head -1 "$request" 2>/dev/null || true)"
  if [ -n "$id" ] && [ "$id" != "$seen" ]; then
    seen="$id"
    name="$(sed -n 2p "$request")"
    args=()
    while IFS= read -r arg; do args+=("$arg"); done < <(tail -n +3 "$request")
    if ! [[ "$name" =~ ^[0-9a-z-]+$ ]]; then
      say "Ignored a request with a bad log name."
    elif [ "${#args[@]}" -eq 0 ]; then
      say "Closing the app."
      quit_app
    elif [[ "${args[0]}" != -ShareCal* ]]; then
      say "Ignored a request that isn't a test launch."
    else
      say "$name"
      open_app "$SHARED/outbox/$name.log" "${args[@]}"
    fi
  fi
  sleep 1
done
