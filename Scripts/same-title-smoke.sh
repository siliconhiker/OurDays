#!/usr/bin/env bash
# Real-iCloud smoke test of ONE INVITATION IN TWO CALENDARS WITH THE SAME TITLE, on the Owner
# simulator and the Mac app (one test Apple ID) and the Partner simulator looking on. One
# calendar is unchecked, the other's copy is deleted, and the first is checked again: its
# event must come back under its own record, with its own comment, and the deleted one must
# stay deleted (pairing-sync-integrity decision 0026).
#
# Two pairs of calendars go through it at once, so that the one coming back is the copy with
# the first record name (e1:) in one pair and the copy with the second (l1:) in the other. The
# rounds differ in which device wrote the withdrawn records and which one syncs first after
# the calendars are checked again.
#
# Prerequisites: the same as same-account-smoke.sh. A wrong result is written down and the
# run goes on; all of them are listed at the end.
# Usage: Scripts/same-title-smoke.sh [--skip-build]
#   ROUNDS="phone mac same"   phone: the iPhone writes them, the Mac is first; mac: the other
#                             way round; same: the iPhone writes them and is first
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"
source "$ROOT_DIR/Scripts/smoke-mac.sh"
source "$ROOT_DIR/Scripts/smoke-copies.sh"
# shellcheck disable=SC2034  # read by log_name
LOG_PREFIX="title"

quit_on() { # quit_on <device>: so that it can't sync by itself before its turn
  if [ "$1" = "$MAC" ]; then launch_mac_app quit; sleep 6; else xcrun simctl terminate "$1" "$BUNDLE_ID" 2>/dev/null || true; fi
}
twin_of() { case "$1" in *+) echo "${1%+}" ;; *) echo "$1+" ;; esac; }
line_of() { echo "$EXPECTED" | grep -F "$1.$2@" || true; }                   # line_of <calendar> <event>
record_of() { line_of "$1" "$2" | cut -d ';' -f 2; }                         # record_of <calendar> <event>
calendar_with() { echo "$EXPECTED" | sed -n "s/^\([^.]*\)\.$1@[^;]*;$2-.*/\1/p"; }   # calendar_with <event> <kind>
# fates_are <step> <fate of the two that come back> <fate of the two that are deleted>
fates_are() {
  local record found want
  for record in "$BACK1" "$BACK2" "$GONE1" "$GONE2"; do
    want="$2"
    [ "$record" = "$BACK1" ] || [ "$record" = "$BACK2" ] || want="$3"
    found="$(entries watched | grep "^$record;" | cut -d ';' -f 2 || true)"
    [ "$found" = "$want" ] || problem "$1: the record $record should be $want in my zone, it is '${found:-missing}'"
  done
}
move_switch() { # move_switch <step> <check-later|uncheck-later> <calendars>: on both, no sync yet
  local device
  for device in "$OWNER_UDID" "$MAC"; do
    act "$device" "$1-switch" "$2" _ "$3"
    quit_on "$device"
  done
}

round() { # round <name> <device that writes the withdrawn records> <first after checking again>
  local step="$1" writer="$2" first="$3" event1="$1-h" event2="$1-w" reader="$MAC" back1 back2 gone1 gone2 all where
  [ "$writer" != "$MAC" ] || reader="$OWNER_UDID"
  log "$step: one invitation in Home and Home+, another in Work and Work+; $(label "$writer") will withdraw..."
  WATCH=""
  # Without a reference to its calendar only the device that wrote a record withdraws it.
  act "$writer" "$step-seed1" seed "$event1" Home Home+
  act "$writer" "$step-seed2" seed "$event2" Work Work+
  # No reference names one of two calendars with the same title, so each device is told.
  act "$reader" "$step-check" check _ "Home,Home+,Work,Work+"
  copies "$PARTNER_UDID" "$step-import" probe
  comment "$OWNER_UDID" "$step-c1" "$event1" Home "Home-$event1-$RANDOM"
  comment "$PARTNER_UDID" "$step-c2" "$event1" Home+ "Home+-$event1-$RANDOM"
  comment "$PARTNER_UDID" "$step-c3" "$event2" Work "Work-$event2-$RANDOM"
  comment "$OWNER_UDID" "$step-c4" "$event2" Work+ "Work+-$event2-$RANDOM"
  learn "$step-learn" 4
  settle "$step-start"

  back1="$(calendar_with "$event1" e1)"; back2="$(calendar_with "$event2" l1)"
  [ -n "$back1" ] && [ -n "$back2" ] || fail "$step: each pair should have one e1 and one l1 record:
$EXPECTED"
  gone1="$(twin_of "$back1")"; gone2="$(twin_of "$back2")"
  BACK1="$(record_of "$back1" "$event1")"; GONE1="$(record_of "$gone1" "$event1")"
  BACK2="$(record_of "$back2" "$event2")"; GONE2="$(record_of "$gone2" "$event2")"
  WATCH="$BACK1,$BACK2,$GONE1,$GONE2"
  all="$EXPECTED"
  log "$step: $back1 ($BACK1) and $back2 ($BACK2) will be unchecked and come back; the copies in $gone1 ($GONE1) and $gone2 ($GONE2) will be deleted"

  move_switch "$step-off" uncheck-later "$back1,$back2"
  copies "$writer" "$step-off-first" probe
  EXPECTED="$(printf '%s\n%s\n' "$(line_of "$gone1" "$event1")" "$(line_of "$gone2" "$event2")" | LC_ALL=C sort)"
  settle "$step-off"

  act "$writer" "$step-delete1" delete "$event1" "$gone1"
  act "$writer" "$step-delete2" delete "$event2" "$gone2"
  EXPECTED=""
  settle "$step-delete"
  copies "$writer" "$step-before" probe
  fates_are "$step-before" withdrawn deleted
  where="$(entries watched | grep -e "^$BACK1;" -e "^$BACK2;" | cut -d ';' -f 3 | sort -u | tr '\n' ' ')"
  [ "$where" = "here " ] || log "Note: $step: $(label "$writer") should have written both withdrawn records last, but: $(part watched)"

  move_switch "$step-on" check-later "$back1,$back2"
  copies "$first" "$step-on-first" probe
  EXPECTED="$(printf '%s\n%s\n' "$(echo "$all" | grep -F "$back1.$event1@")" "$(echo "$all" | grep -F "$back2.$event2@")" | LC_ALL=C sort)"
  settle "$step-on"
  copies "$OWNER_UDID" "$step-after" probe
  fates_are "$step-after" live deleted

  act "$OWNER_UDID" "$step-end1" delete "$event1" "$back1"
  act "$OWNER_UDID" "$step-end2" delete "$event2" "$back2"
  copies "$MAC" "$step-end" probe
}

# ---------- 0. Build, check who is signed in, install ----------
build_smoke_app "${1:-}"
[ "${1:-}" = "--skip-build" ] || build_mac_app
[ "${BUILD_ONLY:-0}" != "1" ] || { log "Built."; exit 0; }
log "Booting simulators..."
xcrun simctl bootstatus "$OWNER_UDID" -b >/dev/null
xcrun simctl bootstatus "$PARTNER_UDID" -b >/dev/null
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
wait_for_mac_agent
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  xcrun simctl install "$udid" "$APP_PATH"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
done
act "$OWNER_UDID" "leftovers" remove      # a run that stopped halfway leaves its calendars

# ---------- 1. The rounds ----------
for name in ${ROUNDS:-phone mac same}; do
  case "$name" in
    phone) round phone "$OWNER_UDID" "$MAC" ;;
    mac) round mac "$MAC" "$OWNER_UDID" ;;
    same) round same "$OWNER_UDID" "$OWNER_UDID" ;;
    *) fail "ROUNDS knows phone, mac and same, not $name" ;;
  esac
done

# ---------- 2. Clean up ----------
log "Removing the throwaway calendars..."
WATCH=""
act "$OWNER_UDID" "cleanup" remove
STATE=""      # the empty calendars may stay on the Mac for more than ten minutes
EXPECTED=""
settle "cleanup"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true; done
launch_mac_app quit

if [ -s "$PROBLEMS" ]; then
  log "Everything that was wrong ($PROBLEMS):"
  cat "$PROBLEMS" >&2
  fail "an event did not come back under its own record; see the list above"
fi
log "✅ PASS: with one invitation in two calendars of one title, a calendar unchecked and checked again gets its own record and comment back after the other copy was deleted, whichever record name it has and whichever device wrote it last."
