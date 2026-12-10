#!/usr/bin/env bash
# Memory HPA experiment series (team cluster, run on the manager from the repo root).
#   ./experiments/memory-hpa/run-series.sh check            # read-only: images, HPAs, idle memory use, nodes
#   ./experiments/memory-hpa/run-series.sh run ITEM...       # ITEM = TAG:SERVICE:POLICY[:SPIKE_RATE], e.g. M35-1:b:mem
#                                                            # SPIKE_RATE overrides the default spike (used for calibration)
#   ./experiments/memory-hpa/run-series.sh restore           # put back the HPAs saved before the first run
# POLICY: mem    -> policies/hpa/service-X-memory-hpa.yaml (B 35%, A/C 50%)
#         cpu    -> policies/hpa/service-X-hpa.yaml (CPU 60%)
#         fixedN -> CPU HPA file with minReplicas = maxReplicas = N (fixed N Pods)
# Load per service (fixed for this experiment):
#   b: 5 -> 35 -> 5 req/s, 60 / 240 / 420 s, VU 50/120, T 2000 ms
#   a: 5 -> 30 -> 5 req/s, 60 / 180 / 120 s, VU 50/120, T 200 ms
#   c: 5 -> 20 -> 5 req/s, 60 / 180 / 120 s, VU 50/120, T 200 ms
# MEMHPA_SECONDS=normal,spike,recovery (env) shortens phases for script tests only.
# Each run waits until the service is back at the expected Pod count, waits 30 s, starts at UTC second :45,
# records a 5 s watch log, and writes everything to experiments/memory-hpa/results/.
set -uo pipefail

DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$DIR/../.." && pwd)
OUT="$DIR/results"; STATE="$DIR/state"
K=(sudo k3s kubectl -n k8s-project)
mkdir -p "$OUT" "$STATE"

sel() { [[ $1 == a ]] && echo app=service-a || echo "app.kubernetes.io/name=service-$1"; }

check() {
  echo "== images and limits"
  "${K[@]}" get deploy -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,IMAGE:.spec.template.spec.containers[0].image,CPU:.spec.template.spec.containers[0].resources.limits.cpu,MEM:.spec.template.spec.containers[0].resources.limits.memory
  echo "== HPAs"; "${K[@]}" get hpa
  echo "== Pod memory (idle use vs request: B 512Mi, A/C 128Mi)"; "${K[@]}" top pods --no-headers | grep -E '^service-'
  echo "== nodes"; sudo k3s kubectl top nodes
  echo "== running k6"; "${K[@]}" get pods -l app=k6-load-test --field-selector=status.phase=Running --no-headers
  echo "== B budget"; ip=$("${K[@]}" get pod -l "$(sel b)" -o jsonpath='{.items[0].status.podIP}'); curl -s -m 3 "http://$ip:8000/metrics" | grep -E '^work_memory_budget_mb'
}

save_original() {
  [[ -f "$STATE/saved" ]] && return
  for s in a b c; do "${K[@]}" get hpa "service-$s-hpa" -o yaml > "$STATE/service-$s-hpa.yaml" 2>/dev/null || echo missing > "$STATE/service-$s-hpa.yaml"; done
  date -u +%FT%TZ > "$STATE/saved"; echo "saved original HPAs to $STATE"
}

restore() {
  for s in a b c; do
    f="$STATE/service-$s-hpa.yaml"; [[ -f $f ]] || continue
    if grep -qx missing "$f"; then "${K[@]}" delete hpa "service-$s-hpa" --ignore-not-found
    else python3 - "$f" <<'PY' | "${K[@]}" apply -f -
import sys, re
y = open(sys.argv[1]).read()
y = y.split("\nstatus:")[0]
y = re.sub(r"\n  (resourceVersion|uid|creationTimestamp|generation|managedFields):.*?(?=\n  \w|\nspec:)", "", y, flags=re.S)
print(y)
PY
    fi
  done
  rm -f "$STATE/saved"; "${K[@]}" get hpa
}

apply_policy() { # service policy -> echoes expected idle Pod count
  local s=$1 p=$2
  case $p in
    mem) "${K[@]}" apply -f "$ROOT/policies/hpa/service-$s-memory-hpa.yaml" >&2; echo 1 ;;
    cpu) "${K[@]}" apply -f "$ROOT/policies/hpa/service-$s-hpa.yaml" >&2; echo 1 ;;
    fixed*) n=${p#fixed}
      "${K[@]}" apply -f "$ROOT/policies/hpa/service-$s-hpa.yaml" >&2
      "${K[@]}" patch hpa "service-$s-hpa" --type=merge -p "{\"spec\":{\"minReplicas\":$n,\"maxReplicas\":$n}}" >&2; echo "$n" ;;
    *) echo "unknown policy $p" >&2; return 1 ;;
  esac
}

watch_loop() { # service file
  local s=$1 f=$2
  while true; do
    pods=$("${K[@]}" get pods -l "$(sel "$s")" --no-headers -o custom-columns=N:.metadata.name,IP:.status.podIP,S:.status.phase,RS:.status.containerStatuses[0].restartCount,ND:.spec.nodeName 2>/dev/null)
    w=$(echo "$pods" | while read -r n ip st rs nd; do
      [[ -z ${n:-} ]] && continue
      m=$(curl -s -m 2 "http://$ip:8000/metrics" | awk '/^http_requests_total\{path="\/work"/{s+=$2} /^work_memory_reserved_mb /{r=$2} /^work_waiting_requests /{w=$2} /^work_rejected_total /{j=$2} /^db_pool_waiting_requests /{d=$2} END{printf "%d:res=%d:wait=%d:rej=%d:dbw=%d",s,r,w,j,d}')
      printf "%s:%s:r%s:%s:work=%s " "${n: -5}" "$st" "$rs" "${nd: -3}" "$m"; done)
    hpa=$("${K[@]}" get hpa "service-$s-hpa" --no-headers 2>/dev/null | awk '{print $3,$4,$5,$6,$7}')
    top=$("${K[@]}" top pod -l "$(sel "$s")" --no-headers 2>/dev/null | awk '{printf "%s=%s,%s ",substr($1,length($1)-4),$2,$3}')
    pend=$("${K[@]}" get pods --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l)
    echo "$(date -u +%T) $hpa | $w| $top| pending=$pend"
    sleep 5
  done > "$f"
}

run_one() { # TAG:SERVICE:POLICY
  IFS=: read -r tag s p rate <<< "$1"
  case $s in
    b) load=(--normal-rate 5 --spike-rate 35 --recovery-rate 5 --normal-seconds 60 --spike-seconds 240 --recovery-seconds 420) ;;
    a) load=(--normal-rate 5 --spike-rate 30 --recovery-rate 5 --normal-seconds 60 --spike-seconds 180 --recovery-seconds 120) ;;
    c) load=(--normal-rate 5 --spike-rate 20 --recovery-rate 5 --normal-seconds 60 --spike-seconds 180 --recovery-seconds 120) ;;
    *) echo "unknown service $s"; return 1 ;;
  esac
  [[ -n ${rate:-} ]] && load[3]=$rate
  # Test only: MEMHPA_SECONDS=normal,spike,recovery shortens the phases (not for the real runs).
  if [[ -n ${MEMHPA_SECONDS:-} ]]; then IFS=, read -r n1 s1 r1 <<< "$MEMHPA_SECONDS"; load[7]=$n1; load[9]=$s1; load[11]=$r1; fi
  echo "=== $(date -u +%FT%TZ) $tag service=$s policy=$p load=${load[*]}"
  want=$(apply_policy "$s" "$p") || return 1
  for i in $(seq 1 240); do
    ready=$("${K[@]}" get pods -l "$(sel "$s")" --no-headers | grep -c " 1/1 *Running"); total=$("${K[@]}" get pods -l "$(sel "$s")" --no-headers | wc -l)
    [[ $ready == "$want" && $total == "$want" ]] && break; sleep 5
  done
  echo "POD_COUNT_OK $(date -u +%FT%TZ) pods=$ready want=$want"; sleep 30
  "${K[@]}" get hpa "service-$s-hpa" -o yaml > "$OUT/$tag-hpa.yaml"
  "${K[@]}" get deploy "service-$s" -o jsonpath='image={.spec.template.spec.containers[0].image}{"\n"}' | tee "$OUT/$tag-meta.txt"
  while [[ $(date -u +%S) != 45 ]]; do sleep 0.5; done
  watch_loop "$s" "$OUT/$tag-watch.txt" & wp=$!
  echo "START_UTC $(date -u +%FT%TZ)" | tee -a "$OUT/$tag-meta.txt"
  bash "$ROOT/monitoring/k6/run-job.sh" --service "$s" "${load[@]}" --pre-vus 50 --max-vus 120 > "$OUT/$tag-k6.out" 2>&1
  code=$?
  echo "END_UTC $(date -u +%FT%TZ) k6_exit=$code" | tee -a "$OUT/$tag-meta.txt"
  sleep 20; kill "$wp" 2>/dev/null
  "${K[@]}" get pods -l "$(sel "$s")" -o jsonpath='{range .items[*]}{.metadata.name} node={.spec.nodeName} restarts={.status.containerStatuses[0].restartCount} last={.status.containerStatuses[0].lastState.terminated.reason}{"\n"}{end}' >> "$OUT/$tag-meta.txt"
  "${K[@]}" get events --sort-by=.lastTimestamp | grep -E "service-$s|HorizontalPodAutoscaler|FailedScheduling|OOM" | tail -40 > "$OUT/$tag-events.txt"
  r=$(grep -o '/[^ ]*\.summary\.txt' "$OUT/$tag-k6.out" | tail -1)
  if [[ -n $r && -f $r ]]; then cp "$r" "$OUT/$tag-summary.txt"; cp "${r%.summary.txt}.json" "$OUT/$tag-k6.json"; cat "$OUT/$tag-summary.txt"
  else echo "WARN: k6 summary not found for $tag"; fi
  echo "=== $(date -u +%FT%TZ) $tag done"
}

case ${1:-} in
  check) check ;;
  restore) restore ;;
  run) shift; (($#)) || { sed -n 2,16p "$0"; exit 1; }
       save_original
       for item in "$@"; do run_one "$item" 2>&1 | tee -a "$OUT/series.log"; done
       echo "SERIES_DONE $(date -u +%FT%TZ)" | tee -a "$OUT/series.log" ;;
  *) sed -n 2,16p "$0"; exit 1 ;;
esac
