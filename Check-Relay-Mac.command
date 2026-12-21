#!/bin/bash
# Live check for Relay and djay. Options are passed to Relay:
#   --autostart                  start without a click (keep djay in front, hands off)
#   --extras                     paused control check including Gate, Echo and Reverb where free
#   --set "Playlist" --minutes N --style mainstage|auto|hypnotic|techno|latin|festival|edit|native|cut
#   --set-current                use the playlist selected in djay
#   --style fred|boris|charlotte|hugel also selects the corresponding inspired style
#   --background                 keep working while Relay mixes; djay is never brought forward
#   --hide-window                hide the Relay check window during an automatic background run
#   --pause-at-end               park after a manual timed test (automatic checks always park)
#   --start-test                 test startup with --autostart --background --hide-window --set-current
set -euo pipefail
cd "$(dirname "$0")"
umask 077
if [ "$(uname -s)" != Darwin ]; then echo "A local Mac is required for the live check."; exit 2; fi
minutes=0
prev=""
automatic=0; background=0; hidden=0; startup=0; park=0; source=0; extras=0
for arg in "$@"; do
    if [ -n "$prev" ]; then
        case "$prev" in
            --minutes)
                if [[ ! "$arg" =~ ^[1-9][0-9]{0,2}$ ]] || [ "$arg" -gt 120 ]; then echo "Choose a duration from 1 to 120 minutes." >&2; exit 2; fi
                minutes="$arg" ;;
            --style)
                case "$arg" in mainstage|auto|hypnotic|techno|latin|festival|edit|native|cut|charlotte|fred|boris|hugel) ;;
                    *) echo "Unknown mixing style." >&2; exit 2 ;; esac ;;
            --set)
                if [[ -z "$arg" || "$arg" == --* ]]; then echo "Provide a playlist name or use --set-current." >&2; exit 2; fi ;;
        esac
        prev=""
        continue
    fi
    case "$arg" in
        --set) prev="$arg"; source=$((source+1)) ;;
        --set-current) source=$((source+1)) ;;
        --minutes|--style) prev="$arg" ;;
        --autostart) automatic=1 ;;
        --background) background=1 ;;
        --hide-window) hidden=1 ;;
        --start-test) startup=1 ;;
        --pause-at-end) park=1 ;;
        --extras) extras=1 ;;
        --no-drops|--favorites) ;;
        *) echo "Unrecognised check option. No session started." >&2; exit 2 ;;
    esac
done
if [[ -n "$prev" ]] || (( source + extras > 1 || ((startup || park) && source != 1) || (hidden && (!automatic || !background)) )); then
    echo "Use one check mode. A hidden check needs --autostart --background. A startup test needs a playlist." >&2
    exit 2
fi
if pgrep -x RelayMac >/dev/null 2>&1; then echo "Quit the running Relay app with Command-Q first. Leave djay open."; exit 2; fi
bash Build-Relay-Mac.command --build-only
output="$(cd "${RELAY_BUILD_DIR:-$PWD}" && pwd -P)"
app="$output/Relay Decks 0.4.3.app"
# RELAY_CHECK_TOKEN lets a separate recorder be armed for this run's report path first.
if [ -n "${RELAY_CHECK_TOKEN:-}" ]; then
    if [[ ! "$RELAY_CHECK_TOKEN" =~ ^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$ ]]; then echo "RELAY_CHECK_TOKEN must be an upper-case UUID." >&2; exit 2; fi
    if [ -e "$output/Checks/$RELAY_CHECK_TOKEN" ]; then echo "That check folder already exists." >&2; exit 2; fi
    token="$RELAY_CHECK_TOKEN"
else
    token="$(uuidgen | tr '[:lower:]' '[:upper:]')"
fi
folder="$output/Checks/$token"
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
if (( background )); then quiet="-g"; fi
# Deck access belongs either to Relay itself (granted in System Settings) or,
# when Relay is launched from this terminal, to the terminal app.
open $quiet -W -n "$app" --args --trust-probe "$probe" 2>/dev/null || true
own="$(cat "$probe" 2>/dev/null || echo 0)"
rm -f "$probe"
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
    if (( automatic )); then
        blocked "No verified Accessibility access to djay from this launch session." "$@"
    fi
    echo "Relay needs deck access: System Settings → Privacy & Security → Accessibility → Relay Decks 0.4.3."
    open -n "$app" --args --verify-session "$token" "$@" || blocked "Launch Services could not open Relay." "$@"
fi
if (( background )); then
    echo "Relay is mixing in the background. Keep working; leave djay's crossfader and decks to Relay."
elif (( automatic )); then
    echo "The check starts automatically. Keep djay in front and leave the keyboard and mouse alone."
else
    echo "Choose Run live check in Relay when ready."
fi
echo "Results will be saved to $report"
limit=$(( minutes * 60 + 420 ))
[ "$limit" -lt 900 ] && limit=900
for ((i=0; i<limit; i++)); do
    if [ -s "$report" ]; then
        verdict="$(plutil -extract result raw -o - "$report")"
        echo "Relay check ➜ $verdict"
        plutil -extract history json -o - "$report" | tr ',' '\n' | tail -25
        # App flow measurements (absent keys print as "-").
        printf '\nFlow:'
        for key in timeToMusicSeconds confirmedMotionSeconds bothDecksReadySeconds musicStartSeconds musicEndSeconds finalPaused adoptedDeck windowRecoveries loadSkips runwayMoves hiddenWindow \
                   wakeLatenessMs.p99 tickJitterMs.p99 hudRenders jumpSizeUnrestored; do
            printf ' %s=%s' "$key" "$(plutil -extract "$key" raw -o - "$report" 2>/dev/null || echo -)"
        done
        echo
        printf '\nFull report: %s\n' "$report"
        expected="$(cat "$app/Contents/Resources/RelaySourceHash")"
        actual="$(plutil -extract buildHash raw -o - "$report" 2>/dev/null || echo none)"
        if [[ "$expected" != "$actual" ]]; then echo "Report belongs to a different build."; exit 2; fi
        if (( automatic )); then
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
