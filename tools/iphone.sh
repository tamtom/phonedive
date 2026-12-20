#!/usr/bin/env bash
# Drive a connected iPhone from the Mac with the open-source idevice tools (no Device MCP).
# Uses the iPhone's developer services over CoreDevice: HID for touch and keys, DVT for screenshots.
#
# Usage:
#   tools/iphone.sh shot [file.png]        Screenshot (full size) plus a small copy for review.
#   tools/iphone.sh tap X Y                Tap at X, Y in screen points (as in the screenshot / 3).
#   tools/iphone.sh drag X1 Y1 X2 Y2       Drag in screen points.
#   tools/iphone.sh type "text"            Type ASCII text into the focused field.
#   tools/iphone.sh key return|backspace   Press one key.
#   tools/iphone.sh button home|lock|...   Press a hardware button.
#   tools/iphone.sh launch BUNDLE_ID       Launch an app.
#   tools/iphone.sh apps                   List the installed apps.
#   tools/iphone.sh log SECONDS [FILTER]   Device log for SECONDS (default filter: PhoneDive).
#   tools/iphone.sh pd "run open the App Store" ["do home" …]
#                                          Send commands to PhoneDive (debug build). It runs them through
#                                          its own session, which owns touch while it is connected.
#   tools/iphone.sh pdlog [prev] [file]    Copy the PhoneDive log file (this run, or the run before) to the Mac.
#
# Environment: IPHONE_UDID (default: the first connected iPhone), IPHONE_W / IPHONE_H in points.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/ios/.build/phonedive-native/Vendor/idevice"
BIN="$SRC/target/release/idevice-tools"
if [[ ! -x "$BIN" ]]; then
  echo "Building idevice-tools (one time)…" >&2
  (cd "$SRC" && RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-1.95.0}" cargo build --release -p idevice-tools --bin idevice-tools >&2)
fi

UDID="${IPHONE_UDID:-$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && /available|connected/ { for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')}"
[[ -n "$UDID" ]] || { echo "No iPhone found. Set IPHONE_UDID." >&2; exit 1; }
W="${IPHONE_W:-440}"
H="${IPHONE_H:-956}"
T=(timeout 40 "$BIN" --udid "$UDID")

norm() { # points -> 0..65535
  python3 -c "import sys; v=float(sys.argv[1]); m=float(sys.argv[2]); print(max(0,min(65535,round(v/m*65535))))" "$1" "$2"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  shot)
    out="${1:-${TMPDIR:-/tmp}/iphone-shot.png}"
    "${T[@]}" screenshot "$out" >/dev/null
    small="${out%.png}-small.png"
    sips -Z 760 "$out" --out "$small" >/dev/null
    echo "$small"
    ;;
  tap)   "${T[@]}" hid tap "$(norm "$1" "$W")" "$(norm "$2" "$H")" ;;
  drag)  "${T[@]}" hid drag "$(norm "$1" "$W")" "$(norm "$2" "$H")" "$(norm "$3" "$W")" "$(norm "$4" "$H")" ;;
  type)  printf '%s' "$1" | "${T[@]}" hid type @stdin ;;
  key)   "${T[@]}" hid key "$1" ;;
  button) "${T[@]}" hid button "$1" ;;
  launch) "${T[@]}" app_service launch "$1" ;;
  apps)  "${T[@]}" app_service list ;;
  log)
    secs="${1:-10}"; filter="${2:-PhoneDive}"
    timeout "$secs" "$BIN" --udid "$UDID" syslog_relay 2>/dev/null | grep --line-buffered -- "$filter" || true
    ;;
  pd)
    tmp="$(mktemp -d)"; mkdir -p "$tmp/debug"
    printf '%s\n' "$@" > "$tmp/debug/cmd.txt"
    xcrun devicectl device copy to --device "$UDID" --domain-type appDataContainer \
      --domain-identifier "${PHONEDIVE_BUNDLE:-com.omartamimi.phonedive}" \
      --source "$tmp/debug/cmd.txt" --destination Documents/debug/cmd.txt -q
    xcrun devicectl device notification post --device "$UDID" --name com.omartamimi.phonedive.debug -q
    rm -rf "$tmp"
    ;;
  pdlog)
    # Copies the PhoneDive log file (this run, or "prev" for the run before) and prints its end.
    name="phonedive.log"; [ "${1:-}" = "prev" ] && name="phonedive.prev.log"
    out="${2:-./$name}"
    xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer \
      --domain-identifier "${PHONEDIVE_BUNDLE:-com.omartamimi.phonedive}" \
      --source "Documents/$name" --destination "$out" -q && tail -n "${LINES_SHOWN:-60}" "$out"
    echo "(full file: $out)"
    ;;
  *) sed -n '2,21p' "$0"; exit 1 ;;
esac
