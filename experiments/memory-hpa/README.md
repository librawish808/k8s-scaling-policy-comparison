# 메모리 HPA 실험 (팀 클러스터)

담당: 조상윤. 메모리가 병목인 서비스 B에 메모리 HPA가 맞는지, 그리고 CPU·DB가 병목인 A·C에는 맞지 않는지 확인합니다.

## 이 브랜치에서 바꾼 것

| 파일 | 변경 | 이유 |
| --- | --- | --- |
| `helm/service-b/values.yaml` | 이미지 `0.2.0` → `0.3.0` | 메모리 예산(400MB, 5초 대기 후 503). 예산이 없으면 HPA가 반응하기 전에 `OOMKilled` |
| `policies/hpa/service-b-memory-hpa.yaml` | 60% → 35% | 평소(정상 부하 사용률 26~29%)에는 늘지 않는 가장 낮은 값 |
| `policies/hpa/service-{a,c}-memory-hpa.yaml` | 새 파일, 50% | 쉬는 상태 사용률(A 32%, C 38%)보다 높은 값 |
| `monitoring/k6/scenario.js` | `noConnectionReuse: true` | 연결을 재사용하면 HPA로 늘어난 Pod가 요청을 받지 못함 |

목표값은 개인 클러스터 예비 실험으로 정했습니다. 팀 클러스터는 노드 성능이 다를 수 있으므로 **1단계 사전 측정으로 먼저 확인하고, 다르면 값을 다시 정한 뒤** 본 실험을 합니다.

## 실행 (manager, repo 최상위)

```bash
git fetch origin && git switch exp/memory-hpa && git pull
sudo k3s kubectl -n k8s-project get deploy service-b -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'   # 0.3.0 확인

./experiments/memory-hpa/run-series.sh check        # 조회만: 이미지, HPA, 쉬는 상태 메모리, 노드
# 1단계 사전 측정: B 고정 1개로 Pod 하나의 한계와 정상 부하 사용률
./experiments/memory-hpa/run-series.sh run CAL-15:b:fixed1:15 CAL-20:b:fixed1:20 CAL-25:b:fixed1:25
# 2단계 본 실험
./experiments/memory-hpa/run-series.sh run M35-1:b:mem C60-1:b:cpu M35-2:b:mem C60-2:b:cpu M35-3:b:mem C60-3:b:cpu F1:b:fixed1 F5:b:fixed5 MA:a:mem MC:c:mem
./experiments/memory-hpa/run-series.sh restore      # 실험 전 HPA로 복구
```

- 부하: B 5 → 35 → 5 req/s(60/240/420초), A 5 → 30 → 5, C 5 → 20 → 5(60/180/120초). VU 50/120. 항목 끝에 `:요청률`을 붙이면 급증 요청률만 바꿉니다.
- 매 회 서비스가 기대 Pod 수(HPA는 1, 고정 N은 N)로 돌아온 뒤 30초 기다렸다가 UTC :45초에 시작합니다.
- 결과: `experiments/memory-hpa/results/<TAG>-{summary.txt,meta.txt,watch.txt,events.txt,hpa.yaml,k6.out}`, 전체 로그 `series.log`. 원본 k6 결과는 `monitoring/k6/results/`.
- `watch.txt`(5초): HPA 목표/현재, Pod별 상태·재시작·노드·`/work` 누적 건수·예산 사용(`res`)·대기·거절, Pod CPU·메모리, 클러스터 `Pending` 수.

## 판정

k6 급증 구간 p95 < T(B 2000ms, A·C 200ms), 오류율 0, dropped 0 → PASS. 보조 지표: 최대 Pod 수와 도달 시간, Pod·초, OOM·재시작, `Pending`.
