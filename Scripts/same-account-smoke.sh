#!/usr/bin/env bash
# Real-iCloud smoke test of MY TWO DEVICES: the Owner simulator and a second device signed
# in to the same test Apple ID, with the Partner simulator looking on. It covers what
# dev-pairing-smoke.sh (one device each) can't: my devices agreeing with each other.
#
# Prerequisites:
#   - Owner and Partner are paired: dev-pairing-smoke.sh passed on them before.
#   - The second device is signed in to the Owner's Apple ID, with iCloud Calendar on.
# Usage:
#   Scripts/same-account-smoke.sh [--skip-build]
#     The second device is the simulator named "OurDays Owner Second" (or SECOND_DEVICE=<udid>).
#   SECOND_DEVICE=mac Scripts/same-account-smoke.sh [--skip-build]
#     The second device is the Mac app, in a separate macOS user signed in to the Owner's
#     Apple ID, where Scripts/same-account-mac-agent.sh is running.
# Setting either one up: docs/development.md.
#
# A second iPhone is not a Mac: on a Mac the app reads my whole zone every sync, names its
# own records differently and gives way to the iPhone's
# (pairing-sync-integrity decision 0017). Only SECOND_DEVICE=mac runs that code.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"

SECOND_SIMULATOR_NAME="OurDays Owner Second"
MAC_DERIVED="$ROOT_DIR/build/mac-dev"
MAC_SHARED="$ROOT_DIR/build/mac-second-device"   # requests to the agent, logs back
OTHER_TITLE="ShareCal E2E Smoke Test"            # the event in the ShareCal calendar

if [ -z "$SECOND_DEVICE" ]; then
  SECOND_DEVICE="$(xcrun simctl list devices available \
    | sed -n "s/^ *$SECOND_SIMULATOR_NAME (\([0-9A-F-]*\)) .*/\1/p" | head -1)"
  [ -n "$SECOND_DEVICE" ] || fail "no simulator named \"$SECOND_SIMULATOR_NAME\"; create it and sign it in first (docs/development.md)"
fi
[ "$SECOND_DEVICE" != "$OWNER_UDID" ] && [ "$SECOND_DEVICE" != "$PARTNER_UDID" ] \
  || fail "the second device must be neither the Owner nor the Partner simulator"

label() {
  case "$1" in
    "$OWNER_UDID") echo "Owner" ;;
    "$PARTNER_UDID") echo "Partner" ;;
    *) echo "Second" ;;
  esac
}
log_name() { echo "same-$2-$(label "$1" | tr '[:upper:]' '[:lower:]')"; } # log_name <device> <step>

# ---------- The Mac app as the second device ----------
# Another macOS user's app can't be launched from here, so its agent does that: a request
# file goes in (an ID, the log's name, then one launch argument per line), a log comes out.
launch_mac_app() { # launch_mac_app <console-log-name> [args...]
  local request_id log="$1"; shift
  request_id="$(date +%s)-$RANDOM"
  CONSOLE_LOG="$MAC_SHARED/outbox/$request_id-$log.log"
  printf '%s\n' "$request_id" "$request_id-$log" "$@" > "$MAC_SHARED/inbox/request.new"
  mv "$MAC_SHARED/inbox/request.new" "$MAC_SHARED/inbox/request"
}
prepare_mac() { # prepare_mac [--skip-build]
  if [ "${1:-}" != "--skip-build" ]; then
    log "Building the Mac app (Debug, Development CloudKit)..."
    xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
      -configuration Debug -destination "platform=macOS,variant=Mac Catalyst" \
      -derivedDataPath "$MAC_DERIVED" \
      CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDaysMac.entitlements \
      "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
      build -quiet
  fi
  mkdir -p "$MAC_SHARED/inbox" "$MAC_SHARED/outbox"
  chmod 755 "$MAC_SHARED" "$MAC_SHARED/inbox"
  chmod 1777 "$MAC_SHARED/outbox"   # the other user writes its logs here
  printf '%s' "$OWNER_ID" | shasum -a 256 | cut -d ' ' -f 1 > "$MAC_SHARED/inbox/account"
  log "Waiting for Scripts/same-account-mac-agent.sh in the other macOS user (15 minutes at most)..."
  local deadline=$((SECONDS + 900)) beat
  until beat="$(stat -f %m "$MAC_SHARED/outbox/alive" 2>/dev/null)" && [ $(($(date +%s) - beat)) -lt 15 ]; do
    [ "$SECONDS" -lt "$deadline" ] || fail "the agent isn't running in the other macOS user"
    sleep 2
  done
}

# ---------- A second simulator ----------
simulator_data() { echo "$HOME/Library/Developer/CoreSimulator/Devices/$1/data"; }
# The iCloud account a simulator is signed in to. Only ever compared, never printed.
simulator_apple_id() {
  sqlite3 -readonly "$(simulator_data "$1")/Library/Accounts/Accounts3.sqlite" \
    "SELECT lower(a.ZUSERNAME) FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON t.Z_PK = a.ZACCOUNTTYPE
     WHERE t.ZIDENTIFIER = 'com.apple.account.AppleAccount' AND a.ZPARENTACCOUNT IS NULL
       AND a.ZACTIVE = 1 AND a.ZUSERNAME <> '';" 2>/dev/null || true
}
sharecal_calendars_in_icloud() {
  sqlite3 -readonly "$(simulator_data "$1")/Library/Calendar/Calendar.sqlitedb" \
    "SELECT count(*) FROM Calendar c JOIN Store s ON s.ROWID = c.store_id
     WHERE c.title = 'ShareCal' AND s.type = 2;" 2>/dev/null || echo 0
}
prepare_second_simulator() {
  local owner_account second_account
  owner_account="$(simulator_apple_id "$OWNER_UDID")"
  second_account="$(simulator_apple_id "$SECOND_DEVICE")"
  [ -n "$owner_account" ] || fail "could not read which Apple ID the Owner simulator is signed in to"
  [ "$second_account" = "$owner_account" ] \
    || fail "the second simulator is not signed in to the Owner's Apple ID; nothing was installed on it"
  [ "${SKIP_ICLOUD_PRECHECK:-0}" = "1" ] || icloud_precheck "$SECOND_DEVICE" "Second" second

  # A device that starts before its calendars arrived would make a ShareCal calendar of its
  # own, and two of one name can't be told apart from then on. Opening Calendar fetches them.
  xcrun simctl launch "$SECOND_DEVICE" com.apple.mobilecal >/dev/null 2>&1 || true
  local deadline=$((SECONDS + SYNC_TIMEOUT))
  until [ "$(sharecal_calendars_in_icloud "$SECOND_DEVICE")" = "1" ]; do
    [ "$SECONDS" -lt "$deadline" ] \
      || fail "the second simulator has $(sharecal_calendars_in_icloud "$SECOND_DEVICE") ShareCal calendars from iCloud, expected 1 (is iCloud Calendar on in its Settings?)"
    sleep 2
  done
  xcrun simctl terminate "$SECOND_DEVICE" com.apple.mobilecal 2>/dev/null || true

  xcrun simctl uninstall "$SECOND_DEVICE" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl install "$SECOND_DEVICE" "$APP_PATH"
  xcrun simctl privacy "$SECOND_DEVICE" grant calendar "$BUNDLE_ID" 2>/dev/null || true
}

# ---------- Steps ----------
# flip <device> <step> <launch argument> <true|false>: moves the throwaway calendar's switch
# the way Settings does, syncs, and prints the app's line.
flip() {
  local line
  launch_app "$1" "$(log_name "$1" "$2")" "$3"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag selectSmokeCalendar succeeded" $DIAG_TIMEOUT "$(label "$1") runs $3" | tail -1)"
  echo "$line" | grep -q "selected=$4 keptAfterSync=true" || fail "$(label "$1"): its own sync undid $3. Log: $line"
  echo "$line"
}
# switch_follows <device> <step> <true|false>: this device must have taken over the switch
# position my other device chose. Prints the app's line.
switch_follows() {
  local line
  launch_app "$1" "$(log_name "$1" "$2-switch")" -ShareCalProbeSmokeCalendar "$CAL_TITLE"
  line="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag smokeCalendar selected=" $DIAG_TIMEOUT "$(label "$1") reads the calendar's switch" | tail -1)"
  echo "$line" | grep -q "selected=$3 " || fail "$2: $(label "$1") did not follow my other device (expected selected=$3). Log: $line"
  log "$2: $(label "$1") follows: ${line##*ShareCalDiag }"
  echo "$line"
}
record_is() { # record_is <device> <step> <shared|withdrawn>
  local line
  line="$(record_probe "$1" "$(log_name "$1" "$2")" "$2: $(label "$1") reads the event record")"
  "assert_record_$3" "$line" "$2: $(label "$1")"
  echo "$line" | grep -q " twins=0 " || fail "$2: the event has a second live record, so the partner sees it twice. Probe: $line"
}
# agree_on <step> <shared|withdrawn> <device that acted> <device that follows>: all three
# read the same record. The partner looks last, after both of my devices synced again, so
# one of them undoing what the other did would show.
agree_on() {
  record_is "$4" "$1" "$2"
  record_is "$3" "$1" "$2"
  record_is "$PARTNER_UDID" "$1" "$2"
  log "$1: Owner, second device and Partner agree: $2 ✓"
}
comments_are_back() { # comments_are_back <step>
  local device line
  for device in "$OWNER_UDID" "$SECOND_DEVICE" "$PARTNER_UDID"; do
    line="$(event_comments "$device" "$(log_name "$device" "$1-comments")" "$CAL_TITLE" "$1: $(label "$device") reads the thread")"
    echo "$line" | grep -qF "key=$CAL_KEY" && echo "$line" | grep -q "$CAL_COMMENT" && echo "$line" | grep -q "$CAL_REPLY" \
      || fail "$1: $(label "$device") did not get the same record back with both comments. Probe: $line"
  done
}
other_event_is() { # other_event_is <step> <there|gone>
  local line
  line="$(event_comments "$PARTNER_UDID" "$(log_name "$PARTNER_UDID" "$1-other")" "$OTHER_TITLE" "$1: Partner looks for the ShareCal calendar's event")"
  if [ "$2" = "there" ]; then
    echo "$line" | grep -q " key=" || fail "$1: the ShareCal calendar's event is gone from the partner. Probe: $line"
  else
    echo "$line" | grep -q "count=0 (no persisted mirror)" || fail "$1: the partner still has the ShareCal calendar's event. Probe: $line"
  fi
  echo "$line"
}

# ---------- 0. Build, check who is signed in, install ----------
build_smoke_app "${1:-}"
log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
[ "$SECOND_DEVICE" = "mac" ] || xcrun simctl bootstatus "$SECOND_DEVICE" -b >/dev/null
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi

OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
PARTNER_ID=$(read_default "$PARTNER_UDID" currentMemberID)
[ "$OWNER_ID" != "(none)" ] && [ "$PARTNER_ID" != "(none)" ] \
  && [ "$(read_default "$OWNER_UDID" partnerShareOwnerID)" = "$PARTNER_ID" ] \
  && [ "$(read_default "$PARTNER_UDID" partnerShareOwnerID)" = "$OWNER_ID" ] \
  || fail "Owner and Partner are not paired; run Scripts/dev-pairing-smoke.sh first"

if [ "$SECOND_DEVICE" = "mac" ]; then prepare_mac "${1:-}"; else prepare_second_simulator; fi
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  xcrun simctl install "$udid" "$APP_PATH"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
done

# ---------- 1. The second device joins ----------
log "Owner: an event in the ShareCal calendar, and a sync..."
launch_app "$OWNER_UDID" "same-start-owner" -ShareCalSeedCalendarEvent -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "owner's first sync" >/dev/null

log "Second device: carrying on with what is already in iCloud..."
JOIN_ARGS=(-ShareCalRecoverExistingICloudData)
# An iPhone looks for my other device's records only while a Mac of mine uploads
# (pairing-sync-integrity decision 0017). A second simulator stands in for that Mac, so it
# says there is one.
[ "$SECOND_DEVICE" = "mac" ] || JOIN_ARGS+=(-ShareCalStampMacUploads)
SMOKE_FRESH_INSTALL=1 launch_app "$SECOND_DEVICE" "same-start-second" "${JOIN_ARGS[@]}"
JOINED=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag recoverExistingICloudData result" $DIAG_TIMEOUT "the second device joins" | tail -1)
echo "$JOINED" | grep -q "phase=idle partner=$PARTNER_ID hasStartedPairing=1" \
  || fail "the second device did not take over the pairing. Log: $JOINED"
CAL_KEY=$(other_event_is "join" there | sed -n 's/.* key=//p' | tail -1)
for device in "$SECOND_DEVICE" "$PARTNER_UDID"; do
  line="$(record_probe "$device" "$(log_name "$device" "join")" "join: $(label "$device") reads the ShareCal event's record")"
  echo "$line" | grep -q " twins=0 cloud=\[live;" || fail "join: the second device started another record for the same event. Probe: $line"
done
log "The second device is paired and uses the record the Owner started ✓"

# ---------- 2. A calendar checked on one device is shared from both, once ----------
CAL_TITLE="Two Devices Event $RANDOM"
CAL_COMMENT="owner-on-two-devices-$RANDOM"
CAL_REPLY="partner-on-two-devices-$RANDOM"
log "Owner: a second calendar with an event ('$CAL_TITLE') and a comment..."
launch_app "$OWNER_UDID" "same-seed-owner" -ShareCalSeedSmokeCalendarEvent "$CAL_TITLE" \
  -ShareCalAddEventComment "$CAL_COMMENT" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "owner comments on the event" >/dev/null
event_comments "$PARTNER_UDID" "same-seed-partner1" "$CAL_TITLE" "partner imports the event" >/dev/null
launch_app "$PARTNER_UDID" "same-seed-partner2" -ShareCalAddEventComment "$CAL_REPLY" -ShareCalEventCommentTitle "$CAL_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "partner replies" >/dev/null
CAL_KEY=$(event_comments "$PARTNER_UDID" "same-seed-partner3" "$CAL_TITLE" "partner reads the thread" | sed -n 's/.* key=//p')
[ -n "$CAL_KEY" ] || fail "the event has no record on the partner"
switch_follows "$SECOND_DEVICE" "checked" true >/dev/null
agree_on "checked" shared "$OWNER_UDID" "$SECOND_DEVICE"
comments_are_back "checked"

# ---------- 3. Uncheck and check again, from either device (pairing-sync-integrity decision 0026) ----------
uncheck_and_recheck() { # uncheck_and_recheck <step> <device that acts> <device that follows>
  log "$1: $(label "$2") unchecks the calendar..."
  flip "$2" "$1-off" -ShareCalUncheckSmokeCalendar false >/dev/null
  switch_follows "$3" "$1-off" false >/dev/null
  agree_on "$1-off" withdrawn "$2" "$3"
  other_event_is "$1-off" there >/dev/null
  log "$1: $(label "$2") checks it again..."
  flip "$2" "$1-on" -ShareCalCheckSmokeCalendar true >/dev/null
  switch_follows "$3" "$1-on" true >/dev/null
  agree_on "$1-on" shared "$2" "$3"
  comments_are_back "$1-on"
}
uncheck_and_recheck "owner" "$OWNER_UDID" "$SECOND_DEVICE"
uncheck_and_recheck "second" "$SECOND_DEVICE" "$OWNER_UDID"

# ---------- 4. Uncheck the last calendar, from either device ----------
# With nothing left the app goes back to its own ShareCal calendar, on each device by
# itself; what my other device must learn is that this one was unchecked.
uncheck_last() { # uncheck_last <step> <device that acts> <device that follows>
  local line
  log "$1: only this calendar is checked, on both devices..."
  flip "$OWNER_UDID" "$1-only" -ShareCalCheckOnlySmokeCalendar true >/dev/null
  line="$(switch_follows "$SECOND_DEVICE" "$1-only" true)"
  echo "$line" | grep -q "selectedCount=1 " || fail "$1: the second device kept other calendars checked. Log: $line"
  agree_on "$1-only" shared "$OWNER_UDID" "$SECOND_DEVICE"
  other_event_is "$1-only" gone >/dev/null
  log "$1: $(label "$2") unchecks the last calendar..."
  line="$(flip "$2" "$1-none" -ShareCalUncheckSmokeCalendar false)"
  echo "$line" | grep -q "relayedCalendars=0" || fail "$1: the empty selection was not relayed. Log: $line"
  switch_follows "$3" "$1-none" false >/dev/null
  agree_on "$1-none" withdrawn "$2" "$3"
  other_event_is "$1-none" there >/dev/null
}
uncheck_last "owner-last" "$OWNER_UDID" "$SECOND_DEVICE"
uncheck_last "second-last" "$SECOND_DEVICE" "$OWNER_UDID"

# ---------- 5. Clean up ----------
log "Owner: removing the second calendar..."
launch_app "$OWNER_UDID" "same-cleanup-owner" -ShareCalRemoveSmokeCalendar
wait_for_console "$CONSOLE_LOG" "ShareCalDiag removeSmokeCalendar succeeded count=1" $DIAG_TIMEOUT "owner removes the calendar" >/dev/null
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
if [ "$SECOND_DEVICE" = "mac" ]; then
  launch_mac_app quit
else
  xcrun simctl terminate "$SECOND_DEVICE" "$BUNDLE_ID" 2>/dev/null || true
fi

if [ "$SECOND_DEVICE" = "mac" ]; then kind="the Mac app"; else kind="a second simulator (the Mac's own upload rules are not covered)"; fi
log "✅ PASS with $kind as my second device: one record per event, a calendar unchecked or checked again on either device follows on the other, its event leaves the partner and comes back with the comments, and unchecking the last calendar reaches the other device both ways."
