#!/usr/bin/env bash
# W3 (memory-heavy web traffic): only Service B changes between arms.
#   base    : 512Mi, budget 400MB, CPU HPA 60%, 1~5
#   min2    : 512Mi, budget 400MB, memory HPA 35%, 2~4   (control for the size change)
#   v768    : 768Mi, budget 600MB, memory HPA 23%, 2~4
#   restore : 512Mi, budget 400MB, memory HPA 35%, 1~5
# A (CPU HPA), C (DB metric HPA) and PostgreSQL (500m) are the same in every arm.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
NAMESPACE="k8s-project"
K=(sudo k3s kubectl -n "$NAMESPACE")
ARM=${1:-}

case "$ARM" in
  base|min2|restore) MEM=512Mi; BUDGET=400 ;;
  v768) MEM=768Mi; BUDGET=600 ;;
  *) echo "usage: $0 <base|min2|v768|restore>" >&2; exit 1 ;;
esac

"${K[@]}" patch deployment service-b --type=strategic -p "{\"spec\":{\"template\":{\"spec\":{\"containers\":[{\"name\":\"service-b\",\"resources\":{\"requests\":{\"memory\":\"$MEM\"},\"limits\":{\"memory\":\"$MEM\"}},\"env\":[{\"name\":\"WORK_MEMORY_BUDGET_MB\",\"value\":\"$BUDGET\"}]}]}}}}"
"${K[@]}" apply -f "$SCRIPT_DIR/policies/w3/$ARM.yaml"
"${K[@]}" rollout status deployment/service-b --timeout=300s

if [[ "$ARM" == restore ]]; then
  "${K[@]}" get hpa
  exit 0
fi

"${K[@]}" apply -f "$SCRIPT_DIR/policies/proposed/service-a-hpa.yaml" -f "$SCRIPT_DIR/policies/proposed/service-c-hpa.yaml"
"${K[@]}" patch deployment service-c-postgres --type=strategic -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"web-traffic/restarted-at\":\"$(date -u +%Y%m%dT%H%M%SZ)\"}},\"spec\":{\"containers\":[{\"name\":\"postgres\",\"resources\":{\"requests\":{\"cpu\":\"500m\"},\"limits\":{\"cpu\":\"500m\"}}}]}}}}"
"${K[@]}" rollout status deployment/service-c-postgres --timeout=540s
"${K[@]}" rollout restart deployment/service-c
"${K[@]}" rollout status deployment/service-c --timeout=180s

want_b=1; [[ "$ARM" == base ]] || want_b=2
echo "waiting for Pods: a=1 b=$want_b c=1"
for i in $(seq 1 180); do
  counts=$(for s in a b c; do "${K[@]}" get deploy "service-$s" -o jsonpath='{.status.replicas}/{.status.readyReplicas} '; done)
  unknown=$("${K[@]}" get hpa service-b-hpa --no-headers | grep -c unknown || true)
  [[ "$counts" == "1/1 $want_b/$want_b 1/1 " && "$unknown" == 0 ]] && break
  ((i == 180)) && { echo "Pod count did not settle: $counts" >&2; exit 1; }
  sleep 5
done
sleep 30

mkdir -p "$SCRIPT_DIR/state"
echo "w3-$ARM" > "$SCRIPT_DIR/state/current-policy"
"${K[@]}" get hpa
"${K[@]}" get deploy service-b -o jsonpath='B memory={.spec.template.spec.containers[0].resources.limits.memory}{"\n"}'
