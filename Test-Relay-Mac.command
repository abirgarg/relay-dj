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
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/modules}"
export SWIFT_MODULECACHE_PATH="$CLANG_MODULE_CACHE_PATH"
export PYTHONDONTWRITEBYTECODE=1
swift=(xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH")
plutil -lint Mac/Info.plist
for script in *.command Tools/probe/*.sh; do bash -n "$script"; done
"${swift[@]}" -typecheck Mac/*.swift Mac/Aspects/*.swift
node --test Tests/*.test.js
"${swift[@]}" Mac/AX.swift Mac/Shortcuts.swift Mac/AutomationLanes.swift Tests/LaneRunner.swift -o "$scratch/Lanes"
"$scratch/Lanes"
"${swift[@]}" Mac/AX.swift Mac/Shortcuts.swift Mac/MoveRunner.swift Mac/AutomationLanes.swift Tests/StyleRunner.swift -o "$scratch/Styles"
"$scratch/Styles" Mac/Planner.js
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
"${swift[@]}" "${sources[@]}" Tests/RuntimeRunner.swift -o "$bundle/MacOS/RelayMac"
"$bundle/MacOS/RelayMac"
bash Tools/probe/build.sh "$scratch/probe"
python3 -B -m unittest discover -s Tools/mixqa
echo "Relay offline checks passed. Live djay and listening checks are separate."
