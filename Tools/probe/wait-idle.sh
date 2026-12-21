#!/bin/bash
# Seven matching readings span at least three minutes. Never infer idle from
# an empty string, an inaccessible bridge or the absence of an Active label.
set -euo pipefail
cd "$(dirname "$0")"
probe="${1:-./probe}"
if [[ ! -x "$probe" ]]; then echo "Build the probe first." >&2; exit 2; fi
quiet=0
last=""
for ((i=0; i<720; i++)); do
    if state="$("$probe" idle)" && [[ "$state" == "IDLE "* ]]; then
        if [[ "$state" == "$last" ]]; then quiet=$((quiet+1)); else quiet=0; fi
        last="$state"
        if [[ "$quiet" -ge 6 ]]; then printf '%s\n' "$state"; exit 0; fi
    else
        quiet=0
        last=""
    fi
    sleep 30
done
echo "No verified three-minute idle window in six hours." >&2
exit 1
