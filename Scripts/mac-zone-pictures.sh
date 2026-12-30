#!/usr/bin/env bash
# Scratch branch only: does a joint event in the MAC app say its new time when the zone changes
# while the app is open (#116)? The app runs in the separate macOS user of
# same-account-smoke.sh, takes pictures of its own window, and moves only itself (TZ).
# Neither this Mac's time zone nor the user's own OurDays is touched.
#
# Usage: Scripts/mac-zone-pictures.sh [--skip-build]   (MOVE_TO=Australia/Sydney)
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/smoke-common.sh"
LOG_PREFIX="macpic"
MOVE_TO="${MOVE_TO:-Australia/Sydney}"
MAC_DERIVED="$ROOT_DIR/build/mac-dev"
MAC_SHARED="$ROOT_DIR/build/mac-second-device"
SHOTS="$ROOT_DIR/.screenshots/mac-zone"

launch_mac_app() { # launch_mac_app <console-log-name> [args...]
  local request_id log="$1"; shift
  request_id="$(date +%s)-$RANDOM"
  CONSOLE_LOG="$MAC_SHARED/outbox/$request_id-$log.log"
  printf '%s\n' "$request_id" "$request_id-$log" "$@" > "$MAC_SHARED/inbox/request.new"
  mv "$MAC_SHARED/inbox/request.new" "$MAC_SHARED/inbox/request"
}

build_smoke_app "${1:-}"
if [ "${1:-}" != "--skip-build" ]; then
  log "Building the Mac app (Debug, Development CloudKit)..."
  xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=macOS,variant=Mac Catalyst" \
    -derivedDataPath "$MAC_DERIVED" \
    CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDaysMac.entitlements \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    build -quiet
fi
OWNER_ID=$(read_default "$OWNER_UDID" currentMemberID)
[ "$OWNER_ID" != "(none)" ] && [ "$(read_default "$PARTNER_UDID" partnerShareOwnerID)" = "$OWNER_ID" ] \
  || fail "Owner and Partner are not paired; run Scripts/dev-pairing-smoke.sh first"
for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  xcrun simctl install "$udid" "$APP_PATH"
  xcrun simctl privacy "$udid" grant calendar "$BUNDLE_ID" 2>/dev/null || true
done
mkdir -p "$MAC_SHARED/inbox" "$MAC_SHARED/outbox"
chmod 755 "$MAC_SHARED" "$MAC_SHARED/inbox"
chmod 1777 "$MAC_SHARED/outbox"
printf '%s' "$OWNER_ID" | shasum -a 256 | cut -d ' ' -f 1 > "$MAC_SHARED/inbox/account"
beat="$(stat -f %m "$MAC_SHARED/outbox/alive" 2>/dev/null || echo 0)"
[ $(($(date +%s) - beat)) -lt 15 ] || fail "the agent isn't running in the other macOS user"

log "The Mac registers for pushes, then quits..."
launch_mac_app "macpic-register" -ShareCalListDelivered -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "the Mac syncs" >/dev/null
sleep 10
grep -aE "ShareCalDiag delivered|remote notifications|authorization error|subscription setup error" "$CONSOLE_LOG" | sed 's/.*ShareCal/  ShareCal/' >&2 || true
launch_mac_app "macpic-closed"   # no arguments: the agent closes the app
sleep 5
PUSHES_FROM="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

JOINT_TITLE="Zone Joint Event $$"
log "Owner and Partner share a joint event..."
launch_app "$OWNER_UDID" "macpic-invite" -ShareCalSeedCalendarEvent -ShareCalSeedCalendarEventTitle "$JOINT_TITLE" \
  -ShareCalSeedInvitation -ShareCalSeedInvitationTitle "$JOINT_TITLE"
wait_for_console "$CONSOLE_LOG" "ShareCalDiag seedInvitation succeeded" $DIAG_TIMEOUT "Owner invites" >/dev/null
launch_app "$PARTNER_UDID" "macpic-accept" -ShareCalAcceptInvitation
wait_for_console "$CONSOLE_LOG" "ShareCalDiag acceptInvitation succeeded" $DIAG_TIMEOUT "Partner accepts" >/dev/null
launch_app "$PARTNER_UDID" "macpic-remind" -ShareCalSendZoneReminder
wait_for_console "$CONSOLE_LOG" "ShareCalDiag sendZoneReminder result=" $DIAG_TIMEOUT "Partner sends the reminder" | tail -1 | sed 's/.*ShareCalDiag /  /' >&2
sleep 60

log "The Mac opens again (it was closed since $PUSHES_FROM) and lists what macOS showed for it..."
launch_mac_app "macpic-sync" -ShareCalListDelivered -ShareCalForceSync
wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "the Mac syncs" >/dev/null
grep -a "ShareCalDiag delivered" "$CONSOLE_LOG" | sed 's/.*ShareCalDiag /  /' >&2 || true

for view in day week; do
  for build in fixed old; do
    log "$view view, $build: pictures before, in $MOVE_TO, and back..."
    args=(-ShareCalPictureMove "$MOVE_TO")
    [ "$view" = day ] || args+=(-ShareCalWeek)
    [ "$build" = fixed ] || args+=(-ShareCalWithoutZoneFix)
    launch_mac_app "macpic-$view-$build" "${args[@]}"
    wait_for_console "$CONSOLE_LOG" "ShareCalDiag pictureMove done" 180 "$view, $build: the app takes its pictures" >/dev/null
    grep -a "ShareCalDiag pictures" "$CONSOLE_LOG" | sed 's/.*ShareCalDiag /  /' >&2
    mkdir -p "$SHOTS/$view-$build"
    grep -a '^SHARECALPICTURE ' "$CONSOLE_LOG" | while read -r _ name data; do
      printf '%s' "$data" | base64 -d > "$SHOTS/$view-$build/$name.png"
    done
  done
done
launch_mac_app "macpic-quit"   # no arguments: the agent closes the app

for udid in "$OWNER_UDID" "$PARTNER_UDID"; do
  launch_app "$udid" "macpic-cleanup" -ShareCalDeleteCalendarEventTitled "$JOINT_TITLE" -ShareCalForceSync
  wait_for_console "$CONSOLE_LOG" "foregroundSync finished" $SYNC_TIMEOUT "$(label "$udid") deletes the joint event" >/dev/null
  xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
done
log "Pictures of '$JOINT_TITLE' are in $SHOTS. In 'fixed' its time must move; 'old' shows whether this test would notice."
