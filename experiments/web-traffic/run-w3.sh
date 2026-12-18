#!/usr/bin/env bash
# Run W3 items in order, then restore Service B. Each item is ARM:TAG.
#   ./experiments/web-traffic/run-w3.sh base:BW3-1 min2:MW3-1 v768:PW3-1
set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
(($#)) || { sed -n 2,3p "$0"; exit 1; }

for item in "$@"; do
  IFS=: read -r arm tag <<< "$item"
  echo "=== $(date -u +%FT%TZ) $item ==="
  # --no-wait-scale-in: apply-w3.sh already waits, and B keeps 2 Pods in two arms.
  "$SCRIPT_DIR/apply-w3.sh" "$arm" &&
  "$SCRIPT_DIR/run.sh" --profile "$SCRIPT_DIR/profiles/warmup-c.json" --tag "warmup-$tag" --align none --no-wait-scale-in &&
  "$SCRIPT_DIR/run.sh" --profile "$SCRIPT_DIR/profiles/w3-memory-upload.json" --tag "$tag" --no-wait-scale-in
  echo "=== $(date -u +%FT%TZ) $item exit=$? ==="
done
"$SCRIPT_DIR/apply-w3.sh" restore
echo "DONE $(date -u +%FT%TZ)"
