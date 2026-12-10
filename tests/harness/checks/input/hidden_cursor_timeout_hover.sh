#!/usr/bin/env bash
# A cursor hidden by `hide_timeout_ms` keeps pointer focus. the surface under it receives no pointer-leave, so its hover
# state and tooltips survive, and the next motion shows the cursor without a fresh pointer-enter. Typing afterwards
# still releases focus, and a compositor warp while hidden must not hand pointer-enter to the window it lands on.
set -euo pipefail

readonly POINTER="${UMBRIEL_POINTER_CLIENT:-./build-debug/tests/pointer-client}"
readonly SEAT_LOG="${UMBRIEL_SEAT_LOG_CLIENT:-./build-debug/tests/seat-log-client}"
readonly KEY_A=30

windows() { "$UMBRIEL" windows --json; }
window() { windows | jq -c --arg title "$1" '.[] | select(.title == $title)'; }
field() { window "$1" | jq -r ".$2"; }
pointer() { "$POINTER" 1280 720 "$@"; }

spawn() {
  LOG_POINTER_INPUT=1 "$SEAT_LOG" "$1" >"$UMBRIEL_RUNTIME_DIR/$1.log" 2>&1 &
  for _ in $(seq 60); do
    [[ -n $(window "$1") ]] && return 0
    sleep 0.1
  done
  echo "window $1 did not map: $(windows)"
  exit 1
}

events() { grep -c "^$2" "$UMBRIEL_RUNTIME_DIR/$1.log" || true; }

cat >>"$UMBRIEL_CONFIG" <<'EOF'

[animation]
enabled = false

[input.cursor]
hide_when_typing = true
hide_timeout_ms = 100
EOF
"$UMBRIEL" msg config-reload >/dev/null

spawn timeout-hover-a
spawn timeout-hover-b
"$UMBRIEL" settle

# Hover window A so it owns pointer focus, then let the inactivity timer hide the cursor.
read -r a_x a_y < <(windows | jq -r '.[] | select(.title == "timeout-hover-a") | "\(.x + .w / 2 | floor) \(.y + .h / 2 | floor)"')
pointer move "$a_x" "$a_y"
"$UMBRIEL" settle
[[ $(events timeout-hover-a pointer-enter) -ge 1 ]] || {
  echo "window A never received pointer-enter"
  exit 1
}
enters=$(events timeout-hover-a pointer-enter)

sleep 0.3
"$UMBRIEL" settle
[[ $(events timeout-hover-a pointer-leave) -eq 0 ]] || {
  echo "the inactivity hide released pointer focus on window A"
  exit 1
}

# moving the cursor shows the cursor again over the surface that kept focus.
pointer relative 3 2
"$UMBRIEL" settle
[[ $(events timeout-hover-a pointer-enter) -eq "$enters" ]] || {
  echo "showing the cursor re-entered window A"
  exit 1
}

# Typing after the inactivity hide still disables the cursor and releases focus.
sleep 0.3 # real time: the pointer hides after hide_timeout_ms
pointer tap "$KEY_A"
"$UMBRIEL" settle
[[ $(events timeout-hover-a pointer-leave) -ge 1 ]] || {
  echo "typing after the inactivity hide kept pointer focus on window A"
  exit 1
}

# Restore hover on A, hide by inactivity again, then warp: the landing window must not gain pointer focus, and A,
# no longer under the cursor, loses it.
pointer relative -3 -2
"$UMBRIEL" settle
leaves=$(events timeout-hover-a pointer-leave)
sleep 0.3 # real time: the pointer hides after hide_timeout_ms
"$UMBRIEL" msg window-focus-warp "$(field timeout-hover-b id)" >/dev/null
"$UMBRIEL" settle
if [[ $(events timeout-hover-b pointer-enter) -ne 0 || $(events timeout-hover-b pointer-motion) -ne 0 ]]; then
  echo "the hidden cursor interacted with window B after the warp: $(cat "$UMBRIEL_RUNTIME_DIR/timeout-hover-b.log")"
  exit 1
fi
[[ $(events timeout-hover-a pointer-leave) -gt "$leaves" ]] || {
  echo "window A kept pointer focus after a warp away"
  exit 1
}

echo "an inactivity-hidden cursor keeps pointer focus until typing or a warp releases it"
