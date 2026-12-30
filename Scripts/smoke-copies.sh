#!/usr/bin/env bash
# Events in throwaway calendars, and what the Owner simulator, the Mac app and the Partner
# simulator make of them (`-ShareCalCopies` in LaunchDiagnosticPolicies.swift). Sourced after
# smoke-mac.sh by event-records-smoke.sh and same-title-smoke.sh.
RUN="$(printf 'Copies %05d' "$RANDOM")"          # every event of this run is "$RUN <name>"
WATCH=""                                         # records to follow also once they are deleted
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
part() { echo "$LINE" | sed -n "s/.* $1=\[\([^]]*\)\].*/\1/p"; }          # part <state|records|stored|opened|checked|watched>
entries() { part "$1" | tr '|' '\n' | grep . | LC_ALL=C sort || true; }
copies() { # copies <device> <step> <action> [event] [calendar] [new name]: sets LINE
  local device="$1" step="$2" attempt args; shift 2
  args=(-ShareCalCopies "$RUN" "$@")
  [ "$device" = "$PARTNER_UDID" ] || [ -z "$STATE" ] || args+=(-ShareCalCopiesAwait "$STATE")
  [ -z "$WATCH" ] || args+=(-ShareCalCopiesWatch "$WATCH")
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
    -ShareCalEventCommentTitle "$RUN $event" -ShareCalEventCommentCalendar "$calendar" "$@"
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
    case "${line##*;}" in *"&"*) problem "$step: more than one comment: $line" ;; esac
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
