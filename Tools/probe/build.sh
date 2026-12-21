#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
dest="${1:-$PWD/Tools/probe/probe}"
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Mac/AX.swift Mac/Shortcuts.swift Mac/AutomationLanes.swift Mac/DjayLink.swift Mac/DjayControls.swift Tools/probe/probe.swift -o "$dest"
