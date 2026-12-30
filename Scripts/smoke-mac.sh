#!/usr/bin/env bash
# My second device: the Mac app in a separate macOS user, for the smoke scripts that need
# two devices of one Apple ID (same-account, event-records). Sourced after smoke-common.sh.
# Setup of that user: docs/development.md.
MAC="mac"                                        # the Mac app, where a simulator has a UDID
MAC_DERIVED="$ROOT_DIR/build/mac-dev"
MAC_APP="$MAC_DERIVED/Build/Products/Debug-maccatalyst/OurDays.app"   # what the agent opens
MAC_SHARED="$ROOT_DIR/build/mac-second-device"   # requests to the agent, logs back

# ---------- The Mac app ----------
# Another macOS user's app can't be launched from here, so its agent does that: a request
# file goes in (an ID, the log's name, then one launch argument per line), a log comes out.
launch_mac_app() { # launch_mac_app <console-log-name> [args...]
  local request_id log="$1"; shift
  request_id="$(date +%s)-$RANDOM"
  CONSOLE_LOG="$MAC_SHARED/outbox/$request_id-$log.log"
  printf '%s\n' "$request_id" "$request_id-$log" "$@" > "$MAC_SHARED/inbox/request.new"
  mv "$MAC_SHARED/inbox/request.new" "$MAC_SHARED/inbox/request"
}
build_mac_app() {
  log "Building the Mac app (Debug, Development CloudKit)..."
  xcodebuild -project "$ROOT_DIR/OurDays.xcodeproj" -scheme OurDays \
    -configuration Debug -destination "platform=macOS,variant=Mac Catalyst" \
    -derivedDataPath "$MAC_DERIVED" \
    CODE_SIGN_ENTITLEMENTS=OurDays/App/OurDaysMac.entitlements \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" \
    build -quiet
}
wait_for_mac_agent() {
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
