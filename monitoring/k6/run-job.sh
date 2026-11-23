#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
RESULT_DIR="$SCRIPT_DIR/results"
NAMESPACE="k8s-project"
K6_IMAGE="grafana/k6:2.4.0"
METHOD="GET"
NORMAL_RATE=5
SPIKE_RATE=15
RECOVERY_RATE=5
NORMAL_SECONDS=60
SPIKE_SECONDS=120
RECOVERY_SECONDS=60
PRE_ALLOCATED_VUS=40
MAX_VUS=100
CPU_REQUEST="250m"
CPU_LIMIT="1"
MEMORY_REQUEST="128Mi"
MEMORY_LIMIT="512Mi"
JOB_NODE=""
KEEP_JOB=0
SERVICE_KEY=""
ENDPOINT=""
P95_LIMIT_MS=""

usage() {
  cat <<'EOF'
AWS 클러스터 내부 worker Node에서 k6 Kubernetes Job을 실행합니다.

사용법:
  ./monitoring/k6/run-job.sh --service <a|b|c> [옵션]

필수:
  --service <a|b|c>          대상 서비스

부하 옵션:
  --endpoint <path>          기본값: A /work?iterations=50000,
                            B /work?size_mb=20, C /work?rows=100000
  --normal-rate <RPS>        기본값: 5
  --spike-rate <RPS>         기본값: 15
  --recovery-rate <RPS>      기본값: 5
  --normal-seconds <초>      기본값: 60
  --spike-seconds <초>       기본값: 120
  --recovery-seconds <초>    기본값: 60
  --p95-limit-ms <ms>        기본값: A/C 200, B 2000
  --pre-vus <수>             기본값: 40
  --max-vus <수>             기본값: 100

실행 환경 옵션:
  --job-node <Node명>        k6를 실행할 worker를 직접 지정
  --namespace <이름>         기본값: k8s-project
  --keep-job                 결과 회수 후 Job을 삭제하지 않음
  -h, --help                 도움말

예시 — Service A 작업량 보정:
  ./monitoring/k6/run-job.sh \
    --service a \
    --endpoint '/work?iterations=50000' \
    --normal-rate 1 --spike-rate 1 --recovery-rate 1 \
    --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
    --p95-limit-ms 100 --pre-vus 10 --max-vus 40
EOF
}

fail() {
  echo "오류: $*" >&2
  exit 1
}

require_value() {
  local option=$1
  local value=${2-}
  [[ -n "$value" && "$value" != --* ]] || fail "$option 값이 필요합니다."
}

require_positive_integer() {
  local name=$1
  local value=$2
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || fail "$name 값은 1 이상의 정수여야 합니다: $value"
}

while (($# > 0)); do
  case "$1" in
    --service)
      require_value "$1" "${2-}"
      SERVICE_KEY=$2
      shift 2
      ;;
    --endpoint)
      require_value "$1" "${2-}"
      ENDPOINT=$2
      shift 2
      ;;
    --normal-rate)
      require_value "$1" "${2-}"
      NORMAL_RATE=$2
      shift 2
      ;;
    --spike-rate)
      require_value "$1" "${2-}"
      SPIKE_RATE=$2
      shift 2
      ;;
    --recovery-rate)
      require_value "$1" "${2-}"
      RECOVERY_RATE=$2
      shift 2
      ;;
    --normal-seconds)
      require_value "$1" "${2-}"
      NORMAL_SECONDS=$2
      shift 2
      ;;
    --spike-seconds)
      require_value "$1" "${2-}"
      SPIKE_SECONDS=$2
      shift 2
      ;;
    --recovery-seconds)
      require_value "$1" "${2-}"
      RECOVERY_SECONDS=$2
      shift 2
      ;;
    --p95-limit-ms)
      require_value "$1" "${2-}"
      P95_LIMIT_MS=$2
      shift 2
      ;;
    --pre-vus)
      require_value "$1" "${2-}"
      PRE_ALLOCATED_VUS=$2
      shift 2
      ;;
    --max-vus)
      require_value "$1" "${2-}"
      MAX_VUS=$2
      shift 2
      ;;
    --job-node)
      require_value "$1" "${2-}"
      JOB_NODE=$2
      shift 2
      ;;
    --namespace)
      require_value "$1" "${2-}"
      NAMESPACE=$2
      shift 2
      ;;
    --keep-job)
      KEEP_JOB=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "알 수 없는 옵션입니다: $1"
      ;;
  esac
done

case "$SERVICE_KEY" in
  a)
    BASE_URL="http://service-a.${NAMESPACE}.svc.cluster.local:80"
    SERVICE_NAME="service-a-cpu"
    APP_LABEL="service-a"
    POD_SELECTOR="app=service-a"
    DEFAULT_ENDPOINT="/work?iterations=50000"
    DEFAULT_P95_LIMIT_MS=200
    ;;
  b)
    BASE_URL="http://service-b.${NAMESPACE}.svc.cluster.local:8000"
    SERVICE_NAME="service-b-memory"
    APP_LABEL="service-b"
    POD_SELECTOR="app.kubernetes.io/name=service-b"
    DEFAULT_ENDPOINT="/work?size_mb=20"
    DEFAULT_P95_LIMIT_MS=2000
    ;;
  c)
    BASE_URL="http://service-c.${NAMESPACE}.svc.cluster.local:8000"
    SERVICE_NAME="service-c-db"
    APP_LABEL="service-c"
    POD_SELECTOR="app.kubernetes.io/name=service-c"
    DEFAULT_ENDPOINT="/work?rows=100000"
    DEFAULT_P95_LIMIT_MS=200
    ;;
  *)
    fail "--service는 a, b, c 중 하나여야 합니다."
    ;;
esac

ENDPOINT=${ENDPOINT:-$DEFAULT_ENDPOINT}
P95_LIMIT_MS=${P95_LIMIT_MS:-$DEFAULT_P95_LIMIT_MS}

for item in \
  "normal-rate:$NORMAL_RATE" \
  "spike-rate:$SPIKE_RATE" \
  "recovery-rate:$RECOVERY_RATE" \
  "normal-seconds:$NORMAL_SECONDS" \
  "spike-seconds:$SPIKE_SECONDS" \
  "recovery-seconds:$RECOVERY_SECONDS" \
  "p95-limit-ms:$P95_LIMIT_MS" \
  "pre-vus:$PRE_ALLOCATED_VUS" \
  "max-vus:$MAX_VUS"; do
  require_positive_integer "${item%%:*}" "${item#*:}"
done

((MAX_VUS >= PRE_ALLOCATED_VUS)) || fail "--max-vus는 --pre-vus 이상이어야 합니다."
[[ "$ENDPOINT" != *$'\n'* && "$ENDPOINT" != *'"'* ]] || fail "endpoint에 줄바꿈이나 큰따옴표를 사용할 수 없습니다."
command -v sudo >/dev/null 2>&1 || fail "sudo 명령을 찾지 못했습니다."
command -v hostname >/dev/null 2>&1 || fail "hostname 명령을 찾지 못했습니다."
[[ -f "$SCRIPT_DIR/scenario.js" ]] || fail "scenario.js를 찾지 못했습니다: $SCRIPT_DIR/scenario.js"

KUBECTL=(sudo k3s kubectl)
"${KUBECTL[@]}" get namespace "$NAMESPACE" >/dev/null

MANAGER_NODE=$(hostname -s)
mapfile -t TARGET_NODES < <(
  "${KUBECTL[@]}" get pods \
    -n "$NAMESPACE" \
    -l "$POD_SELECTOR" \
    -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | \
    awk 'NF' | sort -u
)

((${#TARGET_NODES[@]} > 0)) || fail "$APP_LABEL Pod의 실행 Node를 찾지 못했습니다."

if [[ -z "$JOB_NODE" ]]; then
  mapfile -t ALL_NODES < <(
    "${KUBECTL[@]}" get nodes \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
  )

  for node in "${ALL_NODES[@]}"; do
    [[ "$node" == "$MANAGER_NODE" ]] && continue
    shared=0
    for target_node in "${TARGET_NODES[@]}"; do
      [[ "$node" == "$target_node" ]] && shared=1
    done
    if ((shared == 0)); then
      JOB_NODE=$node
      break
    fi
  done

  if [[ -z "$JOB_NODE" ]]; then
    for node in "${ALL_NODES[@]}"; do
      if [[ "$node" != "$MANAGER_NODE" ]]; then
        JOB_NODE=$node
        echo "경고: 대상 서비스와 분리된 worker가 없어 $JOB_NODE 를 사용합니다." >&2
        break
      fi
    done
  fi
fi

[[ -n "$JOB_NODE" ]] || fail "k6를 실행할 worker Node를 찾지 못했습니다."
"${KUBECTL[@]}" get node "$JOB_NODE" >/dev/null
[[ "$JOB_NODE" != "$MANAGER_NODE" ]] || fail "manager Node에서는 k6 Job을 실행하지 않습니다: $JOB_NODE"

RUN_ID=$(date -u +%Y%m%d-%H%M%S)
JOB_NAME="k6-${SERVICE_KEY}-${RUN_ID}"
RESULT_FILE="${SERVICE_NAME}-n${NORMAL_RATE}-s${SPIKE_RATE}-r${RECOVERY_RATE}-${RUN_ID}.json"
LOG_FILE="${RESULT_FILE%.json}.log"
META_FILE="${RESULT_FILE%.json}.meta.txt"
TOTAL_SECONDS=$((NORMAL_SECONDS + SPIKE_SECONDS + RECOVERY_SECONDS))
WAIT_TIMEOUT=$((TOTAL_SECONDS + 300))

mkdir -p "$RESULT_DIR"

echo "=== k6 Kubernetes Job ==="
echo "대상:             $SERVICE_NAME"
echo "요청:             $BASE_URL$ENDPOINT"
echo "부하:             $NORMAL_RATE -> $SPIKE_RATE -> $RECOVERY_RATE RPS"
echo "구간:             $NORMAL_SECONDS -> $SPIKE_SECONDS -> $RECOVERY_SECONDS 초"
echo "대상 Service Node: ${TARGET_NODES[*]}"
echo "k6 Job Node:      $JOB_NODE"
echo "Job:              $JOB_NAME"
echo "결과:             $RESULT_DIR/$RESULT_FILE"

"${KUBECTL[@]}" top nodes || true

"${KUBECTL[@]}" create configmap k6-scenario \
  -n "$NAMESPACE" \
  --from-file="scenario.js=$SCRIPT_DIR/scenario.js" \
  --dry-run=client \
  -o yaml | "${KUBECTL[@]}" apply -f -

cat <<EOF | "${KUBECTL[@]}" apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB_NAME}
  namespace: ${NAMESPACE}
  labels:
    app: k6-load-test
    experiment-service: ${SERVICE_KEY}
spec:
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: k6-load-test
        experiment-service: ${SERVICE_KEY}
    spec:
      restartPolicy: Never
      nodeName: ${JOB_NODE}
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
              echo "K6_FINISHED exit_code=\$code"
              while [ ! -f /results/COPIED ]; do sleep 2; done
              exit "\$code"
          env:
            - name: BASE_URL
              value: "${BASE_URL}"
            - name: ENDPOINT
              value: "${ENDPOINT}"
            - name: METHOD
              value: "${METHOD}"
            - name: SERVICE_NAME
              value: "${SERVICE_NAME}"
            - name: NORMAL_RATE
              value: "${NORMAL_RATE}"
            - name: SPIKE_RATE
              value: "${SPIKE_RATE}"
            - name: RECOVERY_RATE
              value: "${RECOVERY_RATE}"
            - name: NORMAL_SECONDS
              value: "${NORMAL_SECONDS}"
            - name: SPIKE_SECONDS
              value: "${SPIKE_SECONDS}"
            - name: RECOVERY_SECONDS
              value: "${RECOVERY_SECONDS}"
            - name: P95_LIMIT_MS
              value: "${P95_LIMIT_MS}"
            - name: PRE_ALLOCATED_VUS
              value: "${PRE_ALLOCATED_VUS}"
            - name: MAX_VUS
              value: "${MAX_VUS}"
            - name: RESULT_FILE
              value: "/results/${RESULT_FILE}"
          resources:
            requests:
              cpu: "${CPU_REQUEST}"
              memory: "${MEMORY_REQUEST}"
            limits:
              cpu: "${CPU_LIMIT}"
              memory: "${MEMORY_LIMIT}"
          volumeMounts:
            - name: scripts
              mountPath: /scripts
              readOnly: true
            - name: results
              mountPath: /results
      volumes:
        - name: scripts
          configMap:
            name: k6-scenario
        - name: results
          emptyDir: {}
EOF

"${KUBECTL[@]}" wait \
  -n "$NAMESPACE" \
  --for=condition=Ready \
  pod \
  -l "job-name=$JOB_NAME" \
  --timeout=180s || {
    "${KUBECTL[@]}" describe job -n "$NAMESPACE" "$JOB_NAME" || true
    fail "k6 Pod가 Ready 상태가 되지 않았습니다. Job은 조사할 수 있도록 남겨 둡니다."
  }

POD_NAME=$("${KUBECTL[@]}" get pod \
  -n "$NAMESPACE" \
  -l "job-name=$JOB_NAME" \
  -o jsonpath='{.items[0].metadata.name}')

echo "k6 Pod:           $POD_NAME"
"${KUBECTL[@]}" get pod -n "$NAMESPACE" "$POD_NAME" -o wide
echo "k6 실행 완료를 기다립니다. 최대 ${WAIT_TIMEOUT}초..."

deadline=$((SECONDS + WAIT_TIMEOUT))
while ! "${KUBECTL[@]}" exec \
  -n "$NAMESPACE" \
  -c k6 \
  "$POD_NAME" \
  -- test -f /results/k6-exit-code >/dev/null 2>&1; do
  if ((SECONDS >= deadline)); then
    "${KUBECTL[@]}" logs -n "$NAMESPACE" "$POD_NAME" > "$RESULT_DIR/$LOG_FILE" 2>&1 || true
    fail "k6 완료 대기 시간이 초과됐습니다. Job은 조사할 수 있도록 남겨 둡니다: $JOB_NAME"
  fi
  sleep 5
done

"${KUBECTL[@]}" exec \
  -n "$NAMESPACE" \
  -c k6 \
  "$POD_NAME" \
  -- cat "/results/$RESULT_FILE" > "$RESULT_DIR/$RESULT_FILE"

"${KUBECTL[@]}" logs \
  -n "$NAMESPACE" \
  "$POD_NAME" > "$RESULT_DIR/$LOG_FILE"

K6_EXIT=$("${KUBECTL[@]}" exec \
  -n "$NAMESPACE" \
  -c k6 \
  "$POD_NAME" \
  -- cat /results/k6-exit-code)

{
  printf 'run_id=%s\n' "$RUN_ID"
  printf 'job=%s\n' "$JOB_NAME"
  printf 'pod=%s\n' "$POD_NAME"
  printf 'namespace=%s\n' "$NAMESPACE"
  printf 'service=%s\n' "$SERVICE_NAME"
  printf 'base_url=%s\n' "$BASE_URL"
  printf 'endpoint=%s\n' "$ENDPOINT"
  printf 'target_service_nodes=%s\n' "${TARGET_NODES[*]}"
  printf 'k6_node=%s\n' "$JOB_NODE"
  printf 'normal_rate=%s\n' "$NORMAL_RATE"
  printf 'spike_rate=%s\n' "$SPIKE_RATE"
  printf 'recovery_rate=%s\n' "$RECOVERY_RATE"
  printf 'normal_seconds=%s\n' "$NORMAL_SECONDS"
  printf 'spike_seconds=%s\n' "$SPIKE_SECONDS"
  printf 'recovery_seconds=%s\n' "$RECOVERY_SECONDS"
  printf 'p95_limit_ms=%s\n' "$P95_LIMIT_MS"
  printf 'pre_allocated_vus=%s\n' "$PRE_ALLOCATED_VUS"
  printf 'max_vus=%s\n' "$MAX_VUS"
  printf 'k6_cpu_request=%s\n' "$CPU_REQUEST"
  printf 'k6_cpu_limit=%s\n' "$CPU_LIMIT"
  printf 'k6_memory_request=%s\n' "$MEMORY_REQUEST"
  printf 'k6_memory_limit=%s\n' "$MEMORY_LIMIT"
  printf 'k6_exit_code=%s\n' "$K6_EXIT"
} > "$RESULT_DIR/$META_FILE"

"${KUBECTL[@]}" exec \
  -n "$NAMESPACE" \
  -c k6 \
  "$POD_NAME" \
  -- touch /results/COPIED

sleep 3

echo "=== 결과 저장 완료 ==="
echo "JSON: $RESULT_DIR/$RESULT_FILE"
echo "로그: $RESULT_DIR/$LOG_FILE"
echo "메타: $RESULT_DIR/$META_FILE"
echo "k6 exit code: $K6_EXIT"

if ((KEEP_JOB == 0)); then
  "${KUBECTL[@]}" delete job -n "$NAMESPACE" "$JOB_NAME" --wait=false
else
  echo "Job 보존: $JOB_NAME"
fi

exit "$K6_EXIT"
