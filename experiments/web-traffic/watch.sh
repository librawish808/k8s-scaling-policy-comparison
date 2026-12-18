#!/usr/bin/env bash
# Every INTERVAL seconds, write one line per sample:
#   time | HPA a/b/c target and current/desired | Pods per service (running/pending/restarts) | CPU(m)/memory(Mi) sums per service and PostgreSQL
# usage: watch.sh <output file> [interval seconds]
set -uo pipefail
OUT=$1
INTERVAL=${2:-5}
K=(sudo k3s kubectl -n k8s-project)

while true; do
  now=$(date -u +%T)
  # current/desired replicas and the current metric value (utilization % or average pool wait).
  hpa=$("${K[@]}" get hpa -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.currentReplicas}{" "}{.status.desiredReplicas}{" "}{.status.currentMetrics[0].resource.current.averageUtilization}{.status.currentMetrics[0].pods.current.averageValue}{"\n"}{end}' 2>/dev/null | awk '
    $1 ~ /^service-[abc]-hpa$/ { s=substr($1,9,1); printf "%s=%s/%s(%s) ", s, $2, $3, $4 }')
  pods=$("${K[@]}" get pods --no-headers -o custom-columns=N:.metadata.name,P:.status.phase,R:.status.containerStatuses[0].restartCount,RD:.status.containerStatuses[0].ready 2>/dev/null | awk '
    { n=$1; s="";
      if (n ~ /^service-c-postgres-/) s="pg"; else if (n ~ /^service-a-/) s="a"; else if (n ~ /^service-b-/) s="b"; else if (n ~ /^service-c-/) s="c"; else next;
      if ($2=="Running" && $4=="true") ready[s]++; else if ($2=="Pending") pend[s]++; else other[s]++;
      rs[s]+=$3 }
    END { split("a b c pg", L, " "); for (i=1;i<=4;i++){ s=L[i]; printf "%s=%d,p%d,o%d,r%d ", s, ready[s], pend[s], other[s], rs[s] } }')
  top=$("${K[@]}" top pods --no-headers 2>/dev/null | awk '
    { n=$1; s="";
      if (n ~ /^service-c-postgres-/) s="pg"; else if (n ~ /^service-a-/) s="a"; else if (n ~ /^service-b-/) s="b"; else if (n ~ /^service-c-/) s="c"; else next;
      c=$2; sub(/m$/,"",c); m=$3; sub(/Mi$/,"",m); cpu[s]+=c; mem[s]+=m }
    END { split("a b c pg", L, " "); for (i=1;i<=4;i++){ s=L[i]; printf "%s=%dm,%dMi ", s, cpu[s], mem[s] } }')
  echo "$now | hpa $hpa| ready $pods| top $top" >> "$OUT"
  sleep "$INTERVAL"
done
