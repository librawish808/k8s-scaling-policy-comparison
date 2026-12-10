#!/usr/bin/env bash
# Put back the HPAs and PostgreSQL CPU saved by the first apply-policy.sh run (state/original/).
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
NAMESPACE="k8s-project"
K=(sudo k3s kubectl -n "$NAMESPACE")
ORIG="$SCRIPT_DIR/state/original"
[[ -d "$ORIG" ]] || { echo "저장된 원래 상태가 없습니다: $ORIG" >&2; exit 1; }

for s in a b c; do
  if [[ -s "$ORIG/service-$s-hpa.yaml" ]]; then
    "${K[@]}" apply -f "$ORIG/service-$s-hpa.yaml"
  elif [[ -f "$ORIG/service-$s-hpa.missing" ]]; then
    "${K[@]}" delete hpa "service-$s-hpa" --ignore-not-found
  fi
done

read -r PG_REQ PG_LIM < "$ORIG/postgres-cpu"
"${K[@]}" patch deployment service-c-postgres --type=strategic -p "{\"spec\":{\"template\":{\"spec\":{\"containers\":[{\"name\":\"postgres\",\"resources\":{\"requests\":{\"cpu\":\"$PG_REQ\"},\"limits\":{\"cpu\":\"$PG_LIM\"}}}]}}}}"
"${K[@]}" rollout status deployment/service-c-postgres --timeout=540s
"${K[@]}" get hpa
echo "복구했습니다. 다시 처음부터 하려면 state/original/을 지우십시오."
rm -f "$SCRIPT_DIR/state/current-policy"
