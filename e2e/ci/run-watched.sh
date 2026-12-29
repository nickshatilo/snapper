#!/bin/bash
# Runs the journeys on GitHub's Macs. If nothing is reported for five minutes,
# which no journey takes, records what everyone involved was doing and stops.
# A frozen run would otherwise leave nothing to go on.
set -uo pipefail
mkdir -p results/frozen
LOG=results/frozen/output.txt
: > "$LOG"
candidate/pilot run --out results > "$LOG" 2>&1 &
PILOT=$!
tail -n +1 -f "$LOG" &
TAIL=$!
while kill -0 "$PILOT" 2>/dev/null; do
  sleep 5
  [ $(( $(date +%s) - $(stat -f %m "$LOG") )) -lt 300 ] && continue
  echo "Nothing happened for five minutes. Recording what each process is doing."
  ps -axo pid,stat,etime,%cpu,comm | grep -E "Snapper|pilot|WindowServer|screencapture|replayd|tccd"
  for name in WindowServer Snapper pilot screencapture replayd; do
    for pid in $(pgrep -x "$name"); do
      sudo -n sample "$pid" 2 -file "results/frozen/$name-$pid.txt" > /dev/null 2>&1 &
    done
  done
  sleep 25
  kill "$TAIL"
  exit 1
done
wait "$PILOT"
STATUS=$?
sleep 1
kill "$TAIL" 2>/dev/null
rm -rf results/frozen
exit "$STATUS"
