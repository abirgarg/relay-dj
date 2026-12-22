#!/bin/bash
# Offline only. No djay connection, keyboard input or audio capture.
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "The Swift integration checks require macOS." >&2
    exit 2
fi
umask 077
scratch="$(mktemp -d "${TMPDIR:-/tmp}/relay-tests.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# Only Apple's precompiled modules are cached between runs, never Relay's code.
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/relay-swift-modules}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
export SWIFT_MODULECACHE_PATH="$CLANG_MODULE_CACHE_PATH"
export PYTHONDONTWRITEBYTECODE=1
swift=(xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH")
plutil -lint Mac/Info.plist
for script in *.command Tools/probe/*.sh; do bash -n "$script"; done
# Independent parts run side by side. Each keeps its own log and exit code.
# Builds finish before the tests start, so replays and time limits are
# measured without compilers competing for the CPU.
names=(); pids=()
part() {
    local name="$1"; shift
    ( set -e; SECONDS=0; trap 'echo "[$name] ${SECONDS}s"' EXIT; "$@" ) >"$scratch/$name.log" 2>&1 &
    names+=("$name"); pids+=("$!")
}
finish() {
    local failed=0 i
    for i in "${!pids[@]}"; do
        if wait "${pids[$i]}"; then tail -n 4 "$scratch/${names[$i]}.log"
        else failed=1; echo "FAILED: ${names[$i]}"; cat "$scratch/${names[$i]}.log"; fi
    done
    names=(); pids=()
    [[ $failed == 0 ]] || exit 1
}
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$scratch"' EXIT

# Bundle the real techniques in the same locations as the app. Link
# the production code except the GUI entry point. Never start a session.
bundle="$scratch/Runtime.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources/techniques"
cp Mac/Info.plist "$bundle/"
cp Mac/Planner.js "$bundle/Resources/"
cp Mac/techniques/*.js "$bundle/Resources/techniques/"
sources=()
for source in Mac/*.swift Mac/Aspects/*.swift; do
    if [[ "$source" != Mac/RelayDecks.swift ]]; then sources+=("$source"); fi
done
part typecheck "${swift[@]}" -typecheck Mac/*.swift Mac/Aspects/*.swift
part build-lanes "${swift[@]}" Mac/AX.swift Mac/Shortcuts.swift Mac/AutomationLanes.swift Tests/LaneRunner.swift -o "$scratch/Lanes"
part build-styles "${swift[@]}" Mac/AX.swift Mac/Shortcuts.swift Mac/MoveRunner.swift Mac/AutomationLanes.swift Tests/StyleRunner.swift -o "$scratch/Styles"
part build-runtime "${swift[@]}" "${sources[@]}" Tests/RuntimeRunner.swift -o "$bundle/MacOS/RelayMac"
part build-probe bash Tools/probe/build.sh "$scratch/probe"
finish

part node node --test Tests/*.test.js
part lanes "$scratch/Lanes"
part styles "$scratch/Styles" Mac/Planner.js
part runtime "$bundle/MacOS/RelayMac"
part mixqa python3 -B -m unittest discover -s Tools/mixqa
finish
echo "Relay offline checks passed. Live djay and listening checks are separate."
