#!/usr/bin/env bash
# Apply one policy combination for the web traffic validation.
#   ./experiments/web-traffic/apply-policy.sh baseline   # CPU HPA 60% for A, B, C + PostgreSQL CPU 500m
#   ./experiments/web-traffic/apply-policy.sh proposed   # A CPU HPA 60%, B memory HPA 35%, C DB HPA (pool wait 1) + PostgreSQL CPU 1000m
#   ./experiments/web-traffic/apply-policy.sh proposed-a3  # same as proposed, but Service A minReplicas 3
# Both combinations restart PostgreSQL and Service C so that every run starts from the same cache state.
# The first run saves the current HPAs and PostgreSQL CPU to state/original/ for restore.sh.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
NAMESPACE="k8s-project"
KUBECTL=(sudo k3s kubectl)
K=("${KUBECTL[@]}" -n "$NAMESPACE")
POLICY=${1:-}

fail() { echo "오류: $*" >&2; exit 1; }
[[ "$POLICY" == baseline || "$POLICY" == proposed || "$POLICY" == proposed-a3 ]] || fail "사용법: $0 <baseline|proposed|proposed-a3>"
POLICY_DIR="$SCRIPT_DIR/policies/$POLICY"
PG_CPU=$(tr -d '[:space:]' < "$POLICY_DIR/postgres-cpu")

if [[ "$POLICY" == proposed* ]]; then
  available=$("${KUBECTL[@]}" get apiservice v1beta1.custom.metrics.k8s.io \
    -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)
  [[ "$available" == True ]] || fail "사용자 정의 메트릭 API가 없습니다. Prometheus Adapter(monitoring/prometheus-adapter-values.yaml)가 필요합니다."
fi

B_IMAGE=$("${K[@]}" get deploy service-b -o jsonpath='{.spec.template.spec.containers[0].image}')
echo "B 이미지: $B_IMAGE"
[[ "$B_IMAGE" == *:0.3.0* ]] || echo "경고: B는 메모리 예산이 있는 0.3.0이어야 합니다(두 조합 모두 같은 이미지)."

ORIG="$SCRIPT_DIR/state/original"
if [[ ! -d "$ORIG" ]]; then
  mkdir -p "$ORIG"
  for s in a b c; do
    "${K[@]}" get hpa "service-$s-hpa" -o yaml 2>/dev/null | \
      sed '/^status:/,$d' | \
      grep -v -E '^\s+(resourceVersion|uid|creationTimestamp|generation):' > "$ORIG/service-$s-hpa.yaml" || \
      echo "(service-$s-hpa 없음)" > "$ORIG/service-$s-hpa.missing"
  done
  "${K[@]}" get deploy service-c-postgres \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="postgres")].resources.requests.cpu}{" "}{.spec.template.spec.containers[?(@.name=="postgres")].resources.limits.cpu}{"\n"}' \
    > "$ORIG/postgres-cpu"
  echo "원래 상태를 저장했습니다: $ORIG"
fi

echo "=== 정책 적용: $POLICY ==="
"${K[@]}" apply -f "$POLICY_DIR/"

# CPU change and restart in one rollout, so both combinations get exactly one fresh PostgreSQL Pod.
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
"${K[@]}" patch deployment service-c-postgres --type=strategic -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"web-traffic/restarted-at\":\"$STAMP\"}},\"spec\":{\"containers\":[{\"name\":\"postgres\",\"resources\":{\"requests\":{\"cpu\":\"$PG_CPU\"},\"limits\":{\"cpu\":\"$PG_CPU\"}}}]}}}}"
"${K[@]}" rollout status deployment/service-c-postgres --timeout=540s

# Service C reconnects its pool to the new PostgreSQL Pod (Service C web validation guide 5.5).
"${K[@]}" rollout restart deployment/service-c
"${K[@]}" rollout status deployment/service-c --timeout=180s

if [[ "$POLICY" == proposed* ]]; then
  echo "C HPA 지표가 숫자로 보일 때까지 기다립니다..."
  for _ in $(seq 1 60); do
    t=$("${K[@]}" get hpa service-c-hpa --no-headers | awk '{print $3}')
    [[ "$t" != *unknown* ]] && break
    sleep 5
  done
fi

"${K[@]}" get hpa
"${K[@]}" get deploy service-c-postgres \
  -o jsonpath='postgres cpu={.spec.template.spec.containers[?(@.name=="postgres")].resources.limits.cpu}{"\n"}'
echo "$POLICY $STAMP" > "$SCRIPT_DIR/state/current-policy"
echo "다음: C warm-up → ./experiments/web-traffic/run.sh --profile experiments/web-traffic/profiles/warmup-c.json --tag warmup --align none"
