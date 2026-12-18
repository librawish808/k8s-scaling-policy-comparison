#!/usr/bin/env bash
# Run one web traffic test as a k6 Kubernetes Job on the measurement node (worker4).
#   ./experiments/web-traffic/run.sh --profile experiments/web-traffic/profiles/w1-shopping-event.json --tag BW1-1
# Options:
#   --profile <json>      traffic profile (required)
#   --tag <name>          run label used in file names (required)
#   --align <second|none> start when the UTC second equals this value (default 45: spike also starts at :45)
#   --no-wait-scale-in    do not wait for A, B and C to be back at 1 Pod before starting
#   --keep-job            keep the Job after copying results
# Results: experiments/web-traffic/results/<tag>-<run id>.{json,log,watch.txt,events.txt,hpa.txt,summary.md}
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
RESULT_DIR="$SCRIPT_DIR/results"
NAMESPACE="k8s-project"
K6_IMAGE="grafana/k6:2.4.0"
KUBECTL=(sudo k3s kubectl)
K=("${KUBECTL[@]}" -n "$NAMESPACE")
PROFILE=""; TAG=""; ALIGN=45; WAIT_SCALE_IN=1; KEEP_JOB=0

fail() { echo "오류: $*" >&2; exit 1; }
while (($#)); do
  case "$1" in
    --profile) PROFILE=$2; shift 2 ;;
    --tag) TAG=$2; shift 2 ;;
    --align) ALIGN=$2; shift 2 ;;
    --no-wait-scale-in) WAIT_SCALE_IN=0; shift ;;
    --keep-job) KEEP_JOB=1; shift ;;
    -h|--help) sed -n 2,12p "$0"; exit 0 ;;
    *) fail "알 수 없는 옵션: $1" ;;
  esac
done
[[ -f "$PROFILE" ]] || fail "--profile 파일이 없습니다: $PROFILE"
[[ "$TAG" =~ ^[A-Za-z0-9._-]+$ ]] || fail "--tag는 영문, 숫자, . _ - 만 씁니다."
command -v jq >/dev/null || fail "jq가 필요합니다."
command -v python3 >/dev/null || fail "python3가 필요합니다."

TOTAL=$(jq '.seconds.normal + .seconds.ramp + .seconds.spike + .seconds.recovery' "$PROFILE")
mkdir -p "$RESULT_DIR"

if [[ -n "$("${K[@]}" get pods -l app=k6-load-test --field-selector=status.phase=Running --no-headers 2>/dev/null)" ]]; then
  "${K[@]}" get pods -l app=k6-load-test
  fail "실행 중인 k6 Pod가 있습니다."
fi

if ((WAIT_SCALE_IN)); then
  # Each service must be back at its HPA minReplicas (1 unless the policy says otherwise).
  want=$(for s in a b c; do m=$("${K[@]}" get hpa "service-$s-hpa" -o jsonpath='{.spec.minReplicas}' 2>/dev/null || true); printf '%s %s ' "${m:-1}" "${m:-1}"; done)
  echo "A, B, C가 최소 Pod 수로 돌아올 때까지 기다립니다(최대 15분): $want"
  for i in $(seq 1 180); do
    counts=$(for s in a b c; do "${K[@]}" get deploy "service-$s" -o jsonpath='{.status.replicas}{" "}{.status.readyReplicas}{" "}'; done)
    [[ "$counts" == "$want" ]] && break
    ((i == 180)) && fail "Pod 수가 최소값으로 돌아오지 않았습니다: $counts (기대 $want)"
    sleep 5
  done
  sleep 30
fi

if [[ "$ALIGN" != none ]]; then
  echo "UTC 초가 $ALIGN이 될 때 시작합니다..."
  while [[ "$(date -u +%S)" != "$(printf %02d "$ALIGN")" ]]; do sleep 0.5; done
fi

RUN_ID=$(date -u +%Y%m%d-%H%M%S)
BASE="$RESULT_DIR/${TAG}-${RUN_ID}"
JOB_NAME="k6-web-$(echo "$TAG" | tr 'A-Z_.' 'a-z--')-${RUN_ID}"
JOB_NAME=${JOB_NAME:0:63}
RESULT_FILE="$(basename "$BASE").json"
POLICY=$(cat "$SCRIPT_DIR/state/current-policy" 2>/dev/null || echo unknown)

{
  echo "tag=$TAG"; echo "run_id=$RUN_ID"; echo "start_utc=$(date -u +%FT%TZ)"
  echo "policy=$POLICY"; echo "profile=$PROFILE"; echo "k6_image=$K6_IMAGE"
  "${K[@]}" get deploy -o custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,CPU:.spec.template.spec.containers[0].resources.limits.cpu,MEM:.spec.template.spec.containers[0].resources.limits.memory
  "${K[@]}" get hpa
} > "$BASE.hpa.txt"

"$SCRIPT_DIR/watch.sh" "$BASE.watch.txt" 5 &
WATCH_PID=$!
trap 'kill $WATCH_PID 2>/dev/null || true' EXIT

"${K[@]}" create configmap k6-web-scenario \
  --from-file="scenario.js=$SCRIPT_DIR/scenario.js" \
  --from-file="profile.json=$PROFILE" \
  --dry-run=client -o yaml | "${K[@]}" apply -f - >/dev/null

cat <<EOF | "${K[@]}" apply -f - >/dev/null
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB_NAME}
  labels: { app: k6-load-test, experiment-service: web }
spec:
  backoffLimit: 0
  template:
    metadata:
      labels: { app: k6-load-test, experiment-service: web }
    spec:
      restartPolicy: Never
      nodeSelector:
        node-role.kubernetes.io/monitoring: "true"
      tolerations:
        - { key: node-role.kubernetes.io/monitoring, operator: Equal, value: "true", effect: NoSchedule }
      containers:
        - name: k6
          image: ${K6_IMAGE}
          imagePullPolicy: IfNotPresent
          command: ["/bin/sh", "-c"]
          args:
            - |
              k6 run /scripts/scenario.js
              code=\$?
              echo "\$code" > /results/k6-exit-code
              while [ ! -f /results/COPIED ]; do sleep 2; done
              exit "\$code"
          env:
            - { name: NAMESPACE, value: "${NAMESPACE}" }
            - { name: PROFILE_FILE, value: "/scripts/profile.json" }
            - { name: RESULT_FILE, value: "/results/${RESULT_FILE}" }
          resources:
            requests: { cpu: "250m", memory: "256Mi" }
            limits: { cpu: "1", memory: "1Gi" }
          volumeMounts:
            - { name: scripts, mountPath: /scripts, readOnly: true }
            - { name: results, mountPath: /results }
      volumes:
        - name: scripts
          configMap: { name: k6-web-scenario }
        - name: results
          emptyDir: {}
EOF

echo "START tag=$TAG run_id=$RUN_ID policy=$POLICY profile=$(jq -r .name "$PROFILE") total=${TOTAL}s"
"${K[@]}" wait --for=condition=Ready pod -l "job-name=$JOB_NAME" --timeout=180s >/dev/null || fail "k6 Pod가 준비되지 않았습니다: $JOB_NAME"
POD=$("${K[@]}" get pod -l "job-name=$JOB_NAME" -o jsonpath='{.items[0].metadata.name}')

deadline=$((SECONDS + TOTAL + 300))
until "${K[@]}" exec -c k6 "$POD" -- test -f /results/k6-exit-code >/dev/null 2>&1; do
  ((SECONDS < deadline)) || fail "k6 완료 대기 시간 초과: $JOB_NAME"
  sleep 5
done
"${K[@]}" exec -c k6 "$POD" -- cat "/results/$RESULT_FILE" > "$BASE.json"
"${K[@]}" logs "$POD" > "$BASE.log"
K6_EXIT=$("${K[@]}" exec -c k6 "$POD" -- cat /results/k6-exit-code)
"${K[@]}" exec -c k6 "$POD" -- touch /results/COPIED
echo "END_UTC $(date -u +%FT%TZ) k6_exit=$K6_EXIT" | tee -a "$BASE.hpa.txt"

sleep 20
kill "$WATCH_PID" 2>/dev/null || true
"${K[@]}" get events --sort-by=.lastTimestamp 2>/dev/null | \
  grep -E 'service-[abc]|HorizontalPodAutoscaler|FailedScheduling|OOM|Killing' | tail -60 > "$BASE.events.txt" || true
((KEEP_JOB)) || "${K[@]}" delete job "$JOB_NAME" --wait=false >/dev/null

python3 "$SCRIPT_DIR/analyze.py" "$BASE.json" "$BASE.watch.txt" | tee "$BASE.summary.md"
echo "RESULT $BASE"
