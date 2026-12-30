#!/usr/bin/env bash
# Real-iCloud smoke test of ONE RECORD PER EVENT, with the comments on it, on the Owner
# simulator and the Mac app (one test Apple ID) and the Partner simulator looking on:
#   - events and comments made on an older version stay where they are while the three
#     devices update one after the other;
#   - one invitation in two calendars stays two records, each with its own comment, through
#     unchecking, renaming, checking again, deleting, making it again, and hiding everything;
#   - an event made on one device, changed on the other and deleted never shows twice.
# It checks a new way of naming event records (pairing-sync-integrity decision 0025).
#
# It starts from empty iCloud data on both TEST accounts, like upgrade-smoke.sh, and needs
# the Mac agent, like same-account-smoke.sh. A wrong result is written down and the run goes
# on; all of them are listed at the end.
#
# Usage: OLD_REF=<commit> Scripts/event-records-smoke.sh [--skip-build]
#   OLD_REF   what the devices run first; needs `-ShareCalCopies`. Built once, in
#             build/from-<commit>.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"
source "$ROOT_DIR/Scripts/smoke-mac.sh"
# shellcheck disable=SC2034  # read by log_name
LOG_PREFIX="records"
OLD_COMMIT="$(git -C "$ROOT_DIR" rev-parse --verify "${OLD_REF:?set OLD_REF to the commit to update from}^{commit}")"
OLD_ROOT="$ROOT_DIR/build/from-${OLD_COMMIT:0:9}"
OLD_APP="$OLD_ROOT/build/dev-smoke/Build/Products/Debug-iphonesimulator/OurDays.app"
OLD_MAC_APP="$OLD_ROOT/build/mac-dev/Build/Products/Debug-maccatalyst/OurDays.app"
NEW_APP="$APP_PATH"
NEW_MAC_APP="$ROOT_DIR/build/mac-new/OurDays.app"
RUN="$(printf 'Copies %05d' "$RANDOM")"          # every event of this run is "$RUN <name>"
CALENDARS="OurDays Smoke Copy"                   # ... in the calendars "$CALENDARS <name>"
PROBLEMS="$CONSOLE_DIR/records-problems.txt"
PROBLEM_COUNT=0
: > "$PROBLEMS"
problem() {
  PROBLEM_COUNT=$((PROBLEM_COUNT + 1))
  printf '\n\033[1;31m[wrong %s]\033[0m %s\n' "$(elapsed_stamp)" "$*" >&2
  printf '%s\n\n' "$*" >> "$PROBLEMS"
}

# ---------- The app's one line about this run's events ----------
# STATE is what the calendars of my devices hold; a device first waits until iCloud Calendar
# has brought it there. EXPECTED is what everyone should see, one line per event:
#   <calendar>.<event>@<start>;<record>;<comments>
STATE=""
EXPECTED=""
LINE=""
part() { echo "$LINE" | sed -n "s/.* $1=\[\([^]]*\)\].*/\1/p"; }          # part <state|records|stored|opened|checked>
entries() { part "$1" | tr '|' '\n' | grep . | LC_ALL=C sort || true; }
copies() { # copies <device> <step> <action> [event] [calendar] [new name]: sets LINE
  local device="$1" step="$2" attempt args; shift 2
  args=(-ShareCalCopies "$RUN" "$@")
  [ "$device" = "$PARTNER_UDID" ] || [ -z "$STATE" ] || args+=(-ShareCalCopiesAwait "$STATE")
  for attempt in 1 2 3; do
    launch_app "$device" "$(log_name "$device" "$step-try$attempt")" "${args[@]}"
    if LINE="$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag copies action=.* opened=\[[^]]*\]" $DIAG_TIMEOUT "$step: $(label "$device") does $*" | tail -1 | tr -d '\r')"; then
      return 0
    fi
    # Only a sync that failed is worth another try; the change itself is made by then.
    grep -q "ShareCalDiag copies failed: \(iCloud Calendar\|missing\)" "$CONSOLE_LOG" && break
    args=(-ShareCalCopies "$RUN" probe)
    sleep 20
  done
  fail "$step: $(label "$device") could not do $*"
}
act() { # act <device> <step> <action> [event] [calendar] [new name]
  log "$2: $(label "$1") does ${*:3}"
  copies "$@"
  STATE="$(part state)"
}
compare() { # compare <who and what> <expected lines> <lines found>
  [ "$2" = "$3" ] && return 0
  problem "$1:
$(diff <(echo "$2") <(echo "$3") | sed -n 's/^< /  missing: /p; s/^> /  instead: /p')"
}
# settle <step>: my devices sync twice each, then the partner. All three must have exactly
# EXPECTED, my zone must hold those records only, and the second round must write nothing.
settle() {
  local step="$1" round device tags="" names
  names="$(echo "$EXPECTED" | cut -d ';' -f 2 | grep . | LC_ALL=C sort || true)"
  for round in 1 2; do
    for device in "$OWNER_UDID" "$MAC"; do
      copies "$device" "$step-$round" probe
      [ "$round" = 2 ] || continue
      compare "$step: $(label "$device") stores" "$EXPECTED" "$(entries stored)"
      compare "$step: $(label "$device")'s own calendar opens" "$EXPECTED" "$(entries opened)"
      compare "$step: my zone, read by $(label "$device")" "$names" "$(entries records | cut -d '#' -f 1)"
    done
    [ "$round" = 1 ] || [ "$tags" = "$(part records)" ] || problem "$step: records are still being rewritten: '$tags' became '$(part records)'"
    tags="$(part records)"
  done
  copies "$PARTNER_UDID" "$step" probe
  compare "$step: the partner sees" "$EXPECTED" "$(entries stored)"
  log "$step: checked on all three; $PROBLEM_COUNT thing(s) wrong so far"
}
comment() { # comment <device> <step> <event> <calendar> <text> [launch argument...]
  local device="$1" step="$2" event="$3" calendar="$4" text="$5"; shift 5
  launch_app "$device" "$(log_name "$device" "$step")" -ShareCalAddEventComment "$text" \
    -ShareCalEventCommentTitle "$RUN $event" -ShareCalEventCommentCalendar "$CALENDARS $calendar" "$@"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "$step: $(label "$device") comments on $calendar.$event" >/dev/null
}
# learn <step> <number of events>: the partner's view becomes EXPECTED, once every text
# "<calendar>-<event>-..." is on the event it was written for.
learn() {
  local step="$1" line label
  copies "$PARTNER_UDID" "$step" probe
  EXPECTED="$(entries stored)"
  [ "$(echo "$EXPECTED" | grep -c .)" = "$2" ] || problem "$step: the partner should have $2 events:
$EXPECTED"
  while IFS= read -r line; do
    label="$(echo "${line%%@*}" | tr '.' '-')"
    case "$line" in *";$label-"* | *".series@"*) ;; *) problem "$step: no comment, or another event's: $line" ;; esac
    case "${line##*;}" in *+*) problem "$step: more than one comment: $line" ;; esac
  done <<< "$EXPECTED"
  log "$step: the partner sees
$EXPECTED"
}
named() { # named <step> <event> <kind of record name, or a|b>: every copy of the event
  local line
  while IFS= read -r line; do
    [[ "$(echo "$line" | cut -d ';' -f 2)" =~ ^($3)- ]] || problem "$1: expected a record name of kind $3: $line"
  done <<< "$(echo "$EXPECTED" | grep "\.$2@" || true)"
}
drop() { EXPECTED="$(echo "$EXPECTED" | grep -v "^$1" || true)"; }          # drop <calendar>.[<event>@]
renamed() { EXPECTED="$(echo "$EXPECTED" | sed "s/^$1\./$2./" | LC_ALL=C sort)"; }

# ---------- 0. Both versions, the agent, empty iCloud data ----------
if [ ! -d "$OLD_APP" ] || [ ! -d "$OLD_MAC_APP" ]; then
  [ -d "$OLD_ROOT" ] || git -C "$ROOT_DIR" worktree add --detach "$OLD_ROOT" "$OLD_COMMIT" >&2
  log "Building the old version (${OLD_COMMIT:0:9})..."
  xcodebuild -project "$OLD_ROOT/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=iOS Simulator,id=$OWNER_UDID" \
    -derivedDataPath "$OLD_ROOT/build/dev-smoke" \
    CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDays.entitlements \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    build -quiet
  (ROOT_DIR="$OLD_ROOT" MAC_DERIVED="$OLD_ROOT/build/mac-dev"; build_mac_app)
fi
build_smoke_app "${1:-}"
if [ "${1:-}" != "--skip-build" ]; then
  build_mac_app
  rm -rf "$NEW_MAC_APP"
  mkdir -p "$(dirname "$NEW_MAC_APP")"
  ditto "$MAC_APP" "$NEW_MAC_APP"
fi
[ -d "$NEW_MAC_APP" ] || fail "no $NEW_MAC_APP; run without --skip-build"
[ "${BUILD_ONLY:-0}" != "1" ] || { log "Built both versions."; exit 0; }

log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
if [ "${SKIP_ICLOUD_PRECHECK:-0}" != "1" ]; then
  icloud_precheck "$OWNER_UDID" "Owner" owner
  icloud_precheck "$PARTNER_UDID" "Partner" partner
fi
log_app_info
OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
[ "$OWNER_ID" != "(none)" ] || fail "the Owner has no member ID; run Scripts/dev-pairing-smoke.sh first"

mac_runs() { # mac_runs <app>: the agent always opens the same path
  launch_mac_app quit
  sleep 8
  rm -rf "$MAC_APP"
  ditto "$1" "$MAC_APP"
}
wait_for_mac_agent
mac_runs "$OLD_MAC_APP"
start_empty() { # start_empty <udid> [launch argument...]
  local udid="$1"; shift
  xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl install "$udid" "$OLD_APP"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
  launch_app "$udid" "$(log_name "$udid" empty)" -ShareCalPurgeSmokeTestData -ShareCalDeleteICloudData "$@"
  wait_for_console "$CONSOLE_LOG" "ShareCalDiag deleteICloudData succeeded" $SYNC_TIMEOUT "$(label "$udid") starts with empty iCloud data" >/dev/null
}
log "Deleting both test accounts' OurDays data from iCloud..."
start_empty "$PARTNER_UDID"
start_empty "$OWNER_UDID"

# ---------- 1. Everyone on the old version ----------
log "Pairing on the old version..."
APP_PATH="$OLD_APP" pair_devices
launch_app "$MAC" "records-join-mac" -ShareCalRecoverExistingICloudData
JOINED=$(wait_for_console "$CONSOLE_LOG" "ShareCalDiag recoverExistingICloudData result" $DIAG_TIMEOUT "the Mac joins" | tail -1)
[[ "$JOINED" == *"phase=idle partner=$PARTNER_ID hasStartedPairing=1"* ]] \
  || fail "the Mac did not take over the pairing. Log: $JOINED"
act "$OWNER_UDID" "leftovers" remove      # a run that stopped halfway leaves its calendars
act "$OWNER_UDID" "old-seed" seed old
act "$OWNER_UDID" "old-own" create phone Phone
act "$OWNER_UDID" "old-series" create-series series Phone
act "$MAC" "old-mac" create mac Desk
copies "$PARTNER_UDID" "old-import" probe
comment "$OWNER_UDID" "old-c1" old Home "Home-old-$RANDOM"
comment "$PARTNER_UDID" "old-c2" old Work "Work-old-$RANDOM"
comment "$OWNER_UDID" "old-c3" phone Phone "Phone-phone-$RANDOM"
comment "$PARTNER_UDID" "old-c4" series Phone "Phone-series-$RANDOM" -ShareCalEventCommentOccurrence 3
comment "$MAC" "old-c5" mac Desk "Desk-mac-$RANDOM"
learn "old" 9
for event in old phone series mac; do named "old" "$event" "old|mac"; done
[[ "$EXPECTED" == *";mac-"* ]] || log "Note: no record started by the Mac (mac:...), so the update is not tested with one."
settle "old"
[[ "$LINE" == *" names=calendar-ids "* ]] || fail "the old app is not the old version. Log: $LINE"

# ---------- 2. The three devices update, one after the other ----------
update_simulator() {
  xcrun simctl install "$1" "$NEW_APP"
  copies "$1" "update" probe
  [[ "$LINE" == *" names=opaque "* ]] || fail "$(label "$1") does not run the new version. Log: $LINE"
}
log "Only the Owner updates..."
update_simulator "$OWNER_UDID"
settle "update-owner"
log "The Mac updates..."
mac_runs "$NEW_MAC_APP"
copies "$MAC" "update" probe
[[ "$LINE" == *" names=opaque "* ]] || fail "the Mac does not run the new version. Log: $LINE"
settle "update-mac"
log "The Partner updates..."
update_simulator "$PARTNER_UDID"
settle "update-partner"

# ---------- 3. Uncheck, rename the other calendar, check again ----------
log "New events, and a comment on each..."
act "$OWNER_UDID" "new-seed" seed new
act "$MAC" "new-mac" create pad Desk
copies "$PARTNER_UDID" "new-import" probe
comment "$PARTNER_UDID" "new-c1" new Home "Home-new-$RANDOM"
comment "$OWNER_UDID" "new-c2" new Work "Work-new-$RANDOM"
comment "$MAC" "new-c3" pad Desk "Desk-pad-$RANDOM"
BEFORE="$EXPECTED"
learn "new" 12
compare "new: the events from before" "$BEFORE" "$(echo "$EXPECTED" | grep -vF -e '.new@' -e '.pad@')"
named "new" new "e1|l1"
named "new" pad e1
settle "new"
uncheck_rename_check() { # uncheck_rename_check <step> <device> <calendar> <the other one> <its new name>
  local all="$EXPECTED"
  act "$2" "$1-off" uncheck _ "$3"
  drop "$3\."
  settle "$1-off"
  act "$2" "$1-rename" rename _ "$4" "$5"
  renamed "$4" "$5"
  settle "$1-rename"
  act "$2" "$1-on" check _ "$3"
  EXPECTED="$all"
  renamed "$4" "$5"
  settle "$1-on"
}
uncheck_rename_check "owner" "$OWNER_UDID" Home Work Office
uncheck_rename_check "mac" "$MAC" Office Home House

# ---------- 4. Delete a copy and make it again; hide everything and show it again ----------
delete_recreate() { # delete_recreate <step> <device> <event> <calendar>
  local all="$EXPECTED"
  act "$2" "$1-delete" delete "$3" "$4"
  drop "$4\.$3@"
  settle "$1-delete"
  act "$2" "$1-again" recreate "$3" "$4"
  EXPECTED="$all"
  settle "$1-again"
}
delete_recreate "again-new" "$OWNER_UDID" new House
delete_recreate "again-old" "$OWNER_UDID" old Office
delete_recreate "again-mac" "$MAC" new Office
ALL="$EXPECTED"
act "$OWNER_UDID" "hide-off" uncheck _ House
drop "House\."
LEFT="$EXPECTED"
settle "hide-off"
act "$OWNER_UDID" "hide" hide
copies "$MAC" "hide-mac" probe
[[ "$LINE" == *" visibility=hidden "* ]] || problem "hide: the Mac did not take over the setting. Log: ${LINE##* names=}"
copies "$OWNER_UDID" "hide-owner" probe
compare "hide: my zone" "" "$(entries records)"
copies "$PARTNER_UDID" "hide-partner" probe
compare "hide: the partner sees" "" "$(entries stored)"
act "$OWNER_UDID" "show" show
EXPECTED="$LEFT"
settle "show"
act "$OWNER_UDID" "hide-on" check _ House
EXPECTED="$ALL"
settle "hide-on"

# ---------- 5. Made on one device, changed on the other, deleted ----------
make_move_delete() { # make_move_delete <step> <makes and deletes> <moves> <event>
  local others="$EXPECTED" before after
  act "$2" "$1-make" create "$4" Phone
  copies "$PARTNER_UDID" "$1-import" probe
  comment "$PARTNER_UDID" "$1-c" "$4" Phone "Phone-$4-$RANDOM"
  copies "$PARTNER_UDID" "$1-seen" probe
  before="$(entries stored | grep "^Phone\.$4@" || true)"
  [ "$(echo "$before" | grep -c .)" = 1 ] || problem "$1: the partner should see the new event once: $before"
  EXPECTED="$(printf '%s\n%s\n' "$others" "$before" | LC_ALL=C sort)"
  named "$1" "$4" e1
  settle "$1-made"
  act "$3" "$1-move" move "$4" Phone
  after="$(echo "$before" | awk -F '[@;]' -v OFS="" '{ print $1, "@", $2 + 3600, ";", $3, ";", $4 }')"
  EXPECTED="$(printf '%s\n%s\n' "$others" "$after" | LC_ALL=C sort)"
  settle "$1-moved"
  act "$2" "$1-delete" delete "$4" Phone
  EXPECTED="$others"
  settle "$1-deleted"
}
make_move_delete "phone-first" "$OWNER_UDID" "$MAC" five
make_move_delete "mac-first" "$MAC" "$OWNER_UDID" six
# In the launch that makes the event, most likely before any sync has seen it.
log "The Mac makes an event and comments on it at once..."
EARLY="Own Comment Event $RANDOM$RANDOM"
launch_app "$MAC" "records-early-mac" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$EARLY" \
  -ShareCalAddEventComment "early-mac" -ShareCalEventCommentTitle "$EARLY"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag addEventComment succeeded" $DIAG_TIMEOUT "the Mac comments at once" >/dev/null
EARLY_SEEN="$(event_comments "$PARTNER_UDID" "records-early-partner" "$EARLY" "Partner reads the early comment")"
[[ "$EARLY_SEEN" == *"bodies=[early-mac]"* ]] || problem "early: the comment is not on the event. Probe: ${EARLY_SEEN##*ShareCalDiag }"

# ---------- 6. Clean up ----------
log "Removing the throwaway calendars and events..."
launch_app "$MAC" "records-cleanup-early" -ShareCalDeleteCalendarEventTitled "$EARLY" -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "the Mac removes the early event" >/dev/null
act "$OWNER_UDID" "cleanup" remove
EXPECTED=""
settle "cleanup"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
launch_mac_app quit

if [ -s "$PROBLEMS" ]; then
  log "Everything that was wrong ($PROBLEMS):"
  cat "$PROBLEMS" >&2
  fail "one record per event did not hold everywhere; see the list above"
fi
log "✅ PASS: events and comments of ${OLD_COMMIT:0:9} keep their records while three devices update; one invitation in two calendars stays two records with their own comments through unchecking, renaming, deleting, making again and hiding; an event made on one device and changed on the other is one event for the partner."
