#!/bin/bash
# Live check for Relay and djay. Options are passed to Relay:
#   --autostart                  start without a click (keep djay in front, hands off)
#   --extras                     feature check: sync, EQ, filter, loops, echo, jump, roll, brake
#   --set "Playlist" --minutes N --style auto|hypnotic|techno|latin|festival|edit|native|cut
#   --set-current                use the playlist selected in djay
#   --style fred|boris|charlotte|hugel also selects the corresponding inspired style
#   --background                 keep working while Relay mixes; djay is never brought forward
set -euo pipefail
cd "$(dirname "$0")"
umask 077
if [ "$(uname -s)" != Darwin ]; then echo "A local Mac is required for the live check."; exit 2; fi
if pgrep -x RelayMac >/dev/null 2>&1; then echo "Quit the running Relay app with Command-Q first. Leave djay open."; exit 2; fi
bash Build-Relay-Mac.command --build-only
app="$PWD/Relay Decks 0.4.3.app"
token="$(uuidgen | tr '[:lower:]' '[:upper:]')"
folder="$PWD/Checks/$token"
mkdir -p "$folder"
report="$folder/report.json"
probe="$folder/.trust"
blocked() {
    local reason="$1"
    shift
    echo "$reason" >&2
    "$app/Contents/MacOS/RelayMac" --verify-session "$token" --record-runner-block "$reason" "$@" || true
    echo "Runner diagnostics: $report" >&2
    exit 2
}
quiet=""
if [[ " $* " == *" --background "* ]]; then quiet="-g"; fi
# Deck access belongs either to Relay itself (granted in System Settings) or,
# when Relay is launched from this terminal, to the terminal app.
open $quiet -W -n "$app" --args --trust-probe "$probe" 2>/dev/null || true
own="$(cat "$probe" 2>/dev/null || echo 0)"
"$app/Contents/MacOS/RelayMac" --trust-probe "$probe" 2>/dev/null || true
inherited="$(cat "$probe" 2>/dev/null || echo 0)"
rm -f "$probe"
direct=""
if [ "$own" = 1 ]; then
    echo "Relay has deck access."
    open $quiet -n "$app" --args --verify-session "$token" "$@" || blocked "Launch Services could not open Relay." "$@"
elif [ "$inherited" = 1 ]; then
    echo "Running Relay from this terminal, which has Accessibility access."
    "$app/Contents/MacOS/RelayMac" --verify-session "$token" "$@" >/dev/null 2>&1 &
    direct=$!
else
    echo "Relay needs deck access: System Settings → Privacy & Security → Accessibility → Relay Decks 0.4.3."
    open -n "$app" --args --verify-session "$token" "$@" || blocked "Launch Services could not open Relay." "$@"
fi
if [[ " $* " == *" --background "* ]]; then
    echo "Relay is mixing in the background. Keep working; leave djay's crossfader and decks to Relay."
elif [[ " $* " == *" --autostart "* ]]; then
    echo "The check starts automatically. Keep djay in front and leave the keyboard and mouse alone."
else
    echo "Choose Run live check in Relay when ready."
fi
echo "Results will be saved to $report"
minutes=0
prev=""
for a in "$@"; do
    if [ "$prev" = "--minutes" ]; then minutes="$a"; fi
    prev="$a"
done
limit=$(( minutes * 60 + 420 ))
[ "$limit" -lt 900 ] && limit=900
for ((i=0; i<limit; i++)); do
    if [ -s "$report" ]; then
        verdict="$(plutil -extract result raw -o - "$report")"
        echo "Relay check ➜ $verdict"
        plutil -extract history json -o - "$report" | tr ',' '\n' | tail -25
        printf '\nFull report: %s\n' "$report"
        expected="$(cat "$app/Contents/Resources/RelaySourceHash")"
        actual="$(plutil -extract buildHash raw -o - "$report" 2>/dev/null || echo none)"
        if [[ "$expected" != "$actual" ]]; then echo "Report belongs to a different build."; exit 2; fi
        if [[ " $* " == *" --autostart "* ]]; then
            if [ -n "$direct" ]; then kill "$direct" 2>/dev/null || true; else pkill -f "RelayMac --verify-session $token" 2>/dev/null || true; fi
        fi
        case "$verdict" in
            PASS) exit 0 ;;
            BLOCKED) exit 2 ;;
            ASSISTED|INCONCLUSIVE) exit 3 ;;
            *) exit 1 ;;
        esac
    fi
    sleep 1
done
blocked "Timed out before a report was available. Check the Relay window." "$@"
