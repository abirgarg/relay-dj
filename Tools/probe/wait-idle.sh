#!/bin/bash
# Waits until both djay decks have been paused and unchanged for 3 minutes (read-only polling).
quiet=0; last=""
for i in $(seq 1 720); do
  s="$(./probe read 2>/dev/null | sed -n 2,4p)"
  if echo "$s" | grep -q "play=Active"; then quiet=0; else
    if [ "$s" = "$last" ]; then quiet=$((quiet+1)); else quiet=0; fi
  fi
  last="$s"
  if [ $quiet -ge 6 ]; then echo "IDLE at $(date +%H:%M:%S)"; echo "$s"; exit 0; fi
  sleep 30
done
echo "still busy after 6h"; exit 1
