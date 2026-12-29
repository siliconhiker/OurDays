#!/usr/bin/env bash
# Shared by the smoke scripts (dev-pairing-smoke.sh, same-account-smoke.sh): the test
# simulators, the build, launching the app with its console captured, and waiting for its
# log lines. Sourced, never run on its own.

OWNER_UDID="${OWNER_UDID:-AF9A93BC-6151-4C6D-B5F7-E4F5053351E2}"   # iPhone 17
PARTNER_UDID="${PARTNER_UDID:-244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6}" # iPhone 17 Pro
SECOND_DEVICE="${SECOND_DEVICE:-}"   # same-account-smoke.sh only: a simulator's UDID, or "mac"
BUNDLE_ID="com.leeberty.CoupleCalendar"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED="$ROOT_DIR/build/dev-smoke"
APP_PATH="$DERIVED/Build/Products/Debug-iphonesimulator/OurDays.app"

# Console-wait timeouts (seconds), tunable via env. Defaults are generous because a
# CKShare between iCloud accounts in DIFFERENT storage regions (e.g. China GCBD ↔
# US/global) must coordinate across data centers, so share acceptance and the first
# cross-zone read can take minutes. Bump these (or export them higher) for cross-region
# accounts; same-region pairs complete much faster.
SHARE_URL_TIMEOUT="${SHARE_URL_TIMEOUT:-300}"     # create share + log invite URL
SYNC_TIMEOUT="${SYNC_TIMEOUT:-300}"               # a foreground sync to finish
ACCEPT_TIMEOUT="${ACCEPT_TIMEOUT:-900}"           # accept a share (cross-region sensitive)
IMPORT_TIMEOUT="${IMPORT_TIMEOUT:-900}"           # import partner's mirror after accept
PARTICIPANT_TIMEOUT="${PARTICIPANT_TIMEOUT:-900}" # see partner as accepted participant
DIAG_TIMEOUT="${DIAG_TIMEOUT:-900}"               # invitation/comment diagnostic round-trip

# Every log line carries the time since the script started, so a run's output shows
# where the minutes went. Both go to stderr: most waits run inside `$(...)`, where a
# failure message on stdout would be swallowed by the capture.
elapsed_stamp() { printf '+%dm%02ds' $((SECONDS / 60)) $((SECONDS % 60)); }
log() { printf '\n\033[1;36m[smoke %s]\033[0m %s\n' "$(elapsed_stamp)" "$*" >&2; }
fail() { printf '\n\033[1;31m[smoke FAILED %s]\033[0m %s\n' "$(elapsed_stamp)" "$*" >&2; exit 1; }

# A diagnostic that gave up logs one of these and never logs its success marker, so
# waiting out the full timeout (15 min by default) only delays the failure.
DIAG_FAILURE_RE='ShareCalDiag [A-Za-z]+ failed|ShareCalDiag acceptInvitation none-pending|ShareCal prepare pairing share probe failed|ShareCal failed to seed calendar event'
POLL_INTERVAL="${POLL_INTERVAL:-1}"               # seconds between console checks

# CONSOLE_CAPTURE=logstream captures the app's output with `simctl spawn log stream`
# instead of `simctl launch --console-pty`, for hosts where the pty stays empty.
CONSOLE_DIR="$DERIVED/console"
mkdir -p "$CONSOLE_DIR" 2>/dev/null || true

# Launches the app with its stdout captured to a log file. DEBUG builds print
# every sync/sharing log line, which is far more reliable than `log show`
# (info-level OSLog lines are not persisted on simulators).
launch_app() { # launch_app <udid> <console-log-name> [args...]
  local udid="$1" logname="$2"; shift 2
  # Seed the profile in the app's OWN UserDefaults so the first-run nickname /
  # existing-iCloud-data sheets never block automation. (seed_defaults writes the
  # device-level domain, which iOS does not reliably merge as the app's fallback.)
  # SMOKE_FRESH_INSTALL=1 skips the seeding: the reinstall step must look exactly like a
  # user's fresh install so the recovery path has to bring the nickname back itself.
  local profile_name="SmokeUser"
  [ "$udid" = "$OWNER_UDID" ] || [ "$udid" = "$SECOND_DEVICE" ] && profile_name="SmokeOwner"
  [ "$udid" = "$PARTNER_UDID" ] && profile_name="SmokePartner"
  local seed_args=(-ShareCalSeedProfileName "$profile_name")
  [ "${SMOKE_FRESH_INSTALL:-0}" = "1" ] && seed_args=()
  if [ "$udid" = "mac" ]; then
    launch_mac_app "$logname" ${seed_args[@]+"${seed_args[@]}"} "$@"
    return
  fi
  xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
  sleep 1
  CONSOLE_LOG="$CONSOLE_DIR/$logname.log"
  : > "$CONSOLE_LOG"
  if [ "${CONSOLE_CAPTURE:-pty}" = "logstream" ]; then
    # Some hosts get 0 bytes from --console-pty; stream the app's unified log instead.
    pkill -f "simctl spawn $udid log stream" 2>/dev/null || true
    (xcrun simctl spawn "$udid" log stream --level info --style compact \
       --predicate 'process == "OurDays"' > "$CONSOLE_LOG" 2>&1 &)
    sleep 2
    xcrun simctl launch "$udid" "$BUNDLE_ID" \
      ${seed_args[@]+"${seed_args[@]}"} "$@" >/dev/null 2>&1
  else
    (xcrun simctl launch --console-pty "$udid" "$BUNDLE_ID" \
       ${seed_args[@]+"${seed_args[@]}"} "$@" > "$CONSOLE_LOG" 2>&1 &)
  fi
}

wait_for_console() { # wait_for_console <console-log> <pattern> <timeout-seconds> <description>
  local logfile="$1" pattern="$2" timeout="$3" description="$4"
  local deadline=$((SECONDS + timeout))
  until [ "$SECONDS" -ge "$deadline" ]; do
    if grep -qE "$pattern" "$logfile" 2>/dev/null; then
      grep -E "$pattern" "$logfile" | tail -2
      return 0
    fi
    if grep -qE "$DIAG_FAILURE_RE" "$logfile" 2>/dev/null; then
      grep -E "$DIAG_FAILURE_RE" "$logfile" | tail -2 >&2
      fail "the app reported a failure while waiting for: $description (see $logfile)"
    fi
    sleep "$POLL_INTERVAL"
  done
  { echo "--- last console lines ($logfile) ---"; tail -5 "$logfile" 2>/dev/null; } >&2
  fail "timed out waiting for: $description"
}

# Reads from the app container's plist — the authoritative store for values the
# app wrote. (`simctl spawn defaults read` shows the device-level domain, which
# is only a fallback layer of the app's UserDefaults search list.)
read_default() { # read_default <udid> <key>
  local plist
  plist="$(xcrun simctl get_app_container "$1" "$BUNDLE_ID" data 2>/dev/null)/Library/Preferences/$BUNDLE_ID.plist"
  # plutil prints "missing file/key" errors on *stdout*, so test the exit code
  # instead of relying on `|| echo`.
  local value
  if value="$(plutil -extract "$2" raw "$plist" 2>/dev/null)"; then
    echo "$value"
  else
    echo "(none)"
  fi
}

# The project's Debug configuration is LOCAL_SIGNING (CloudKit disabled), so the
# smoke build overrides entitlements + compilation conditions on the command
# line to produce a Development-environment CloudKit build.
# `build-for-testing` also builds the UI-test runner, so dev-pairing-smoke.sh's two XCUITest
# steps start straight away (`test-without-building`) instead of each re-running the build.
# With --skip-build nothing is known about the test products, so those steps fall back
# to a plain `test`, which builds whatever is missing.
UI_TEST_ACTION="test"
build_smoke_app() { # build_smoke_app [--skip-build]
  if [ "${1:-}" != "--skip-build" ]; then
    log "Building Debug app and UI tests (Development CloudKit overrides)..."
    xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
      -configuration Debug -destination "platform=iOS Simulator,id=$OWNER_UDID" \
      -derivedDataPath "$DERIVED" \
      CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDays.entitlements \
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
      build-for-testing -quiet
    UI_TEST_ACTION="test-without-building"
  fi
  [ -d "$APP_PATH" ] || fail "app not found at $APP_PATH"
}

# Simulator iCloud sessions expire on their own (Apple-side token policy; nothing
# local extends them). When that happens cloudd logs `AuthTokenError (2011)` for
# every CloudKit call and the app never logs a share URL, so the run only fails
# after the first console-wait timeout (~5-10 min). Look at cloudd's recent log
# first and fail fast with a re-login hint instead. The check is skipped when
# cloudd has no recent activity (fresh boot). SKIP_ICLOUD_PRECHECK=1 bypasses it.
ICLOUD_PRECHECK_WINDOW="${ICLOUD_PRECHECK_WINDOW:-15m}"
icloud_precheck() { # icloud_precheck <udid> <label> <role>
  local udid="$1" label="$2" role="$3" last
  local keychain_role="$role"
  [ "$role" = "second" ] && keychain_role="owner"   # my second device: the same Apple ID
  last=$(xcrun simctl spawn "$udid" log show --last "$ICLOUD_PRECHECK_WINDOW" \
           --style compact --predicate 'process == "cloudd"' 2>/dev/null \
         | grep -E 'AuthTokenError|Finished' | tail -1 || true)
  if [ -z "$last" ]; then
    log "$label: no cloudd activity in the last $ICLOUD_PRECHECK_WINDOW, skipping iCloud token check."
  elif printf '%s' "$last" | grep -q AuthTokenError; then
    # With the role's Apple ID stored in the Keychain (Scripts/sim-icloud-relogin.sh
    # store <role>), sign out and back in through Settings automatically.
    # AUTO_ICLOUD_RELOGIN=0 turns this off.
    if [ "${AUTO_ICLOUD_RELOGIN:-1}" = "1" ] \
       && security find-generic-password -s "OurDays smoke simulator iCloud ($keychain_role)" >/dev/null 2>&1; then
      log "$label simulator's iCloud session has expired (cloudd: AuthTokenError 2011); signing it out and back in..."
      OWNER_UDID="$OWNER_UDID" PARTNER_UDID="$PARTNER_UDID" SECOND_UDID="$SECOND_DEVICE" SIM_ICLOUD_DERIVED="$DERIVED" \
        "$ROOT_DIR/Scripts/sim-icloud-relogin.sh" "$role" \
        || fail "$label simulator: automatic iCloud re-login failed (see above). Sign in by hand in Settings, then rerun."
    else
      fail "$label simulator's iCloud session has expired (cloudd: AuthTokenError 2011). Run Scripts/sim-icloud-relogin.sh $role (after a one-time 'Scripts/sim-icloud-relogin.sh store $keychain_role'), or sign in again in Settings by hand, then rerun. Last line: $last"
    fi
  else
    log "$label: cloudd completed a CloudKit operation recently, iCloud token looks valid."
  fi
}

# The record of the throwaway calendar's event, set by the caller: CAL_KEY (its mirror
# key) and CAL_TITLE.
record_probe() { # record_probe <udid> <console-log-name> <description>
  launch_app "$1" "$2" -ShareCalProbeEventRecord "$CAL_KEY"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventRecord (key=|failed)" $DIAG_TIMEOUT "$3" | tail -1 | tr -d '\r'
}
assert_record_shared() { # assert_record_shared <probe line> <who>
  local copy
  for copy in cloud local; do
    echo "$1" | grep -qF "$copy=[live;visibility=fullDetails;title=$CAL_TITLE;calendar=OurDays Smoke Calendar;location=Smoke Location;notes=Smoke Notes;" \
      || fail "$2: the $copy copy is not the full event. Probe: $1"
  done
}
assert_record_withdrawn() { # assert_record_withdrawn <probe line> <who>
  local copy
  for copy in cloud local; do
    echo "$1" | grep -qF "$copy=[deleted;visibility=hidden;title=Busy;calendar=;location=;notes=;url=]" \
      || fail "$2: the $copy copy still says something about the event. Probe: $1"
  done
}
event_comments() { # event_comments <udid> <console-log-name> <title> <description>
  launch_app "$1" "$2" -ShareCalProbeEventComments -ShareCalEventCommentTitle "$3"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag eventComments title=" $DIAG_TIMEOUT "$4" | tail -1 | tr -d '\r'
}
