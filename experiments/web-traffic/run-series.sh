#!/usr/bin/env bash
# Run several web traffic tests in order. Each item is POLICY:PROFILE_NAME:TAG, for example
#   ./experiments/web-traffic/run-series.sh baseline:w1-shopping-event:BW1-1 proposed:w1-shopping-event:PW1-1
# For each item: apply-policy.sh POLICY (restarts PostgreSQL and C) -> C warm-up -> run.sh (waits for 1 Pod each, starts at :45).
# The series log goes to results/series-<time>.log. restore.sh is NOT run at the end; run it yourself when finished.
set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$SCRIPT_DIR/results"
LOG="$SCRIPT_DIR/results/series-$(date -u +%Y%m%d-%H%M%S).log"
(($#)) || { sed -n 2,6p "$0"; exit 1; }

for item in "$@"; do
  IFS=: read -r policy profile tag <<< "$item"
  {
    echo "=== $(date -u +%FT%TZ) $item ==="
    "$SCRIPT_DIR/apply-policy.sh" "$policy" &&
    "$SCRIPT_DIR/run.sh" --profile "$SCRIPT_DIR/profiles/warmup-c.json" --tag "warmup-$tag" --align none &&
    "$SCRIPT_DIR/run.sh" --profile "$SCRIPT_DIR/profiles/$profile.json" --tag "$tag"
    echo "=== $(date -u +%FT%TZ) $item exit=$? ==="
  } >> "$LOG" 2>&1
done
echo "DONE $(date -u +%FT%TZ)" >> "$LOG"
echo "$LOG"
