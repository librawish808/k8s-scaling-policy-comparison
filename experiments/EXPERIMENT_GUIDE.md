# 서비스 특성별 Kubernetes 확장 정책 통합 실험 가이드

## 1. 실험 목적

CPU, 메모리, DB 중심의 서비스에 다양한 Kubernetes 확장 정책을
적용하고, 서비스 특성에 따른 응답 성능과 자원 효율을 비교한다.

### 비교 대상

- 고정 Pod
- CPU 기반 HPA
- 메모리 기반 HPA
- DB 사용자 정의 지표 기반 HPA
- 수동 수직 Pod 크기 조정
- APP·DB CPU 자원 재분배
- 최소 Pod 수 및 수직 자원 조정을 결합한 정책

## 2. 실험 환경

- AWS EC2 기반 K3s 클러스터
- Manager Node 1대, Worker Node 4대
- Worker 1·2: 애플리케이션
- Worker 3: PostgreSQL
- Worker 4: 모니터링 및 k6 부하 생성
- Namespace: k8s-project
- 모니터링: Prometheus, Grafana
- 부하 생성: Kubernetes Job 기반 k6

모든 명령은 별도 표시가 없으면 manager의 저장소 최상위에서 실행한다.
공용 클러스터의 설정 변경은 다른 팀원과 협의한 후 수행한다.

## 3. 실험 전 상태 확인

```bash
sudo k3s kubectl get nodes -o wide
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl top nodes
sudo k3s kubectl top pods -n k8s-project
```

실험 전 Deployment, HPA, 자원 설정, 이미지 버전, DB 상태를 기록한다.
자원 변경 및 재시작이 필요한 경우 기존 설정을 백업한다.

PostgreSQL이 emptyDir를 사용하는 환경에서는 Pod 교체에 의해
데이터가 초기화될 수 있으므로 필요한 데이터를 별도로 보존한다.

## 4. 성능 평가 기준

| 지표 | 평가 기준 |
|---|---|
| Service A 급증 p95 | 200ms 미만 |
| Service B 급증 p95 | 2000ms 미만 |
| Service C 급증 p95 | 200ms 미만 |
| 급증 구간 오류율 | 0% |
| Dropped Iterations | 0건 |
| Pod 수 | 확장 및 축소 반응 관찰 |
| CPU·메모리 | 실제 사용량 및 할당량 비교 |
| Pod-seconds | Pod 사용량과 유지 시간 비교 |

엄격 판정은 p95, 오류율, Dropped Iterations 기준을
모두 만족하는 경우 PASS로 처리한다.

k6는 사용자 관점의 응답 성능 판정에 사용하고,
Grafana는 서버 내부 병목 및 확장 원인 분석에 사용한다.

## 5. 서비스별 기본 요청 API

| 서비스 | 병목 특성 | 요청 API |
|---|---|---|
| A | CPU | /work?iterations=25000 |
| B | 메모리 | /work?size_mb=20 |
| C | DB | /work?rows=100000 |

## 6. 고정 Pod 및 CPU 기반 HPA

### 고정 Pod 조건

HPA 최소·최대 Replica를 동일하게 설정하여 수평 확장을 제한한다.

Service A 적용 예시:

```bash
sudo k3s kubectl patch hpa service-a-hpa \
  -n k8s-project --type merge \
  -p '{"spec":{"minReplicas":1,"maxReplicas":1}}'

sudo k3s kubectl scale deployment service-a \
  -n k8s-project --replicas=1
```

### CPU 기반 HPA 조건

기본 비교 정책은 CPU 사용률 목표 60%,
최소 Pod 1개 및 최대 Pod 5개이다.

정책 파일:

- [Service A](../policies/hpa/service-a-hpa.yaml)
- [Service B](../policies/hpa/service-b-hpa.yaml)
- [Service C](../policies/hpa/service-c-hpa.yaml)

### 부하 실행 예시

```bash
bash monitoring/k6/run-job.sh \
  --service a \
  --endpoint '/work?iterations=25000' \
  --normal-rate 1 --spike-rate 17 --recovery-rate 1 \
  --normal-seconds 60 --spike-seconds 120 \
  --recovery-seconds 60 \
  --p95-limit-ms 200 --pre-vus 20 --max-vus 40
```

정책 비교 시 동일한 요청 조건을 적용하고 반복 실험을 수행한다.
서비스별 보정 실험 및 정책 비교의 부하는 각 실험 기록을 기준으로 한다.

특히 Service C는 실험 목적과 시기에 따라 요청률이 변경되었으므로
서로 다른 부하의 결과를 동일한 조건으로 비교하지 않는다.

## 7. 메모리 기반 HPA 및 고부하 실험

Service B의 메모리 중심 부하에 적합한 확장 정책을 검증한다.

| 항목 | 설정 |
|---|---|
| 메모리 HPA 목표 | 35% |
| 비교 CPU HPA 목표 | 60% |
| HPA Pod 범위 | 1~5개 |
| B CPU | 500m |
| B 메모리 | 512Mi |
| B 이미지 | 0.3.0 |
| 메모리 예산 | 400MB |
| 정상/급증/복귀 | 5/35/5 RPS |
| 실행 시간 | 60/240/420초 |

### 사전 측정

```bash
./experiments/memory-hpa/run-series.sh check

./experiments/memory-hpa/run-series.sh run \
  CAL-15:b:fixed1:15 \
  CAL-20:b:fixed1:20 \
  CAL-25:b:fixed1:25
```

### 본 실험

```bash
./experiments/memory-hpa/run-series.sh run \
  M35-1:b:mem C60-1:b:cpu \
  M35-2:b:mem C60-2:b:cpu \
  M35-3:b:mem C60-3:b:cpu \
  F1:b:fixed1 F5:b:fixed5 \
  MA:a:mem MC:c:mem

./experiments/memory-hpa/run-series.sh restore
```

메모리 HPA와 CPU HPA를 각각 3회 비교하고,
고정 Pod 1개 및 5개 조건도 확인한다.
A와 C에는 메모리 HPA 50%를 적용하여
병목 특성과 확장 지표 간 관계를 확인한다.

메모리 HPA의 평균 급증 p95는 4.95초,
CPU HPA는 6.07초로 측정되었다.
메모리 HPA에서 상대적인 응답 성능 개선이 관찰되었지만,
고부하 단독 실험에서는 엄격 SLO 기준을 충족하지 못하였다.

- [실행 가이드](memory-hpa/README.md)
- [상세 실험 결과](service-b/memory-hpa/RESULTS.md)
- [768Mi 수직 조정 및 HPA 결합 실험](service-b/vertical-memory-with-hpa-log.pdf)

## 8. DB 지표 기반 HPA

Service C는 PostgreSQL 연결 풀 대기 상태를
사용자 정의 메트릭으로 활용한다.

- 메트릭: db_pool_waiting_requests
- 목표: Pod당 평균 1
- 최소 Pod: 1개
- 최대 Pod: 5개
- 연동: Prometheus Adapter

```bash
sudo k3s kubectl get --raw \
  /apis/custom.metrics.k8s.io/v1beta1

sudo k3s kubectl describe hpa service-c-hpa \
  -n k8s-project
```

관련 설정:

- [DB 기반 HPA](../policies/hpa/service-c-db-hpa.yaml)
- [Prometheus Adapter](../monitoring/prometheus-adapter-values.yaml)
- [Service C 결과 분석](service-c/service-c-analysis.pdf)

PostgreSQL 자체의 CPU 부족은 APP Pod 수 증가만으로
해결되지 않을 수 있으므로 DB CPU 확대 조건도 함께 비교한다.

## 9. 수직 Pod 크기 조정 및 CPU 재분배

자동 VPA가 아닌 수동 자원 조정 방식으로 수행한다.
수평 확장의 영향을 배제하기 위해 대상 Pod의 개수를 고정한다.

| 조건 | 기존 | 변경 |
|---|---|---|
| A CPU 확대 | 500m | 1000m |
| B 메모리 확대 | 512Mi | 1Gi |
| C APP CPU 확대 | APP 500m / DB 500m | APP 1000m / DB 500m |
| C DB CPU 확대 | APP 500m / DB 500m | APP 500m / DB 1000m |
| C CPU 재분배 | APP 500m / DB 500m | APP 250m / DB 750m |

CPU 및 조정 대상 메모리의 requests와 limits에는
동일한 값을 적용한다.

### 수직 조정 실험 부하

| 서비스 | 정상/급증/복귀 RPS | Pre VU / Max VU |
|---|---|---|
| A | 1/17/1 | 20/40 |
| B | 5/10/5 | 30/60 |
| C | 1/10/1 | 30/100 |

실험 시간은 정상 60초, 급증 120초, 복귀 60초이다.

### 실험 절차

1. 기존 자원 설정을 기록한다.
2. HPA 최소 및 최대 Replica를 1개로 제한한다.
3. 실험 대상의 자원 requests 및 limits를 변경한다.
4. 실제 적용된 자원 값과 재시작 여부를 확인한다.
5. 동일한 k6 부하를 적용한다.
6. 조건별 3회 실험을 반복한다.
7. 기존 자원 및 확장 정책으로 복구한다.

In-place Resize는 지원되는 클러스터에서 사용한다.
실행 중 Pod의 자원만 변경한 경우 Deployment 템플릿과
설정이 다를 수 있으므로 실제 Pod 상태도 확인한다.

### 실험 결과

| 실험 | 평균 급증 p95 | 통과 |
|---|---:|---:|
| A CPU 확대 | 40.75ms | 3/3 |
| B 메모리 확대 | 1042.90ms | 3/3 |
| C APP CPU 확대 | 52.36ms | 3/3 |
| C DB CPU 확대 | 32.39ms | 3/3 |
| C CPU 재분배 | 28.97ms | 3/3 |

총 15회 모두 통과하였으며 오류율과 Dropped Iterations는 0이었다.

CPU 재분배는 총 CPU 1000m을 유지하면서
개별 CPU 확대 조건보다 적은 할당량을 사용하였다.
단, 실제 AWS 비용 절감을 측정한 결과는 아니다.

- [자원 변경 상세 명령 및 절차](../monitoring/VERTICAL_SCALING_GUIDE.md)
- [수직 자원 조정 결과 및 원본 위치](vertical-scaling.md)

## 10. Service C 고부하 추가 검증

APP 확장과 PostgreSQL CPU 확대의 효과를 구분하여 분석한다.

DB CPU 확대 전후의 응답시간, PostgreSQL CPU 사용량,
DB 연결 풀 대기 및 APP Pod 수를 확인한다.

기준 부하의 수직 자원 조정 결과와 고부하 추가 실험의
부하 조건은 구분하여 기록한다.

- [Service C 실험 분석 및 권장 정책](service-c/service-c-analysis.pdf)
- [혼합 트래픽용 Service C 실험 자료](service-c/web-traffic-reference.pdf)
- [DB 500m 및 DB HPA 추가 검증](web-traffic/RESULTS.md)

## 11. 합성 혼합 트래픽 검증

실제 웹 서비스 이용 패턴을 단순화한 합성 HTTP 트래픽을
Service A, B, C에 동시에 적용한다.

### 시나리오

| 시나리오 | 중심 병목 | A 급증 | B 급증 | C 급증 |
|---|---|---:|---:|---:|
| W1 | DB | 8 RPS | 8 RPS | 18 RPS |
| W2 | CPU | 40 RPS | 8 RPS | 10 RPS |
| W3 | 메모리 | 8 RPS | 35 RPS | 10 RPS |

정상 60초, 증가 120초, 급증 120초, 복귀 120초로
전체 420초 동안 수행한다.

주의: W1의 저장소 기본 JSON에는 C 급증 요청률이 22로 되어 있으나
최종 팀 클러스터 본 실험 결과는 18 RPS 기준이다.
재현 시에는 실제 실험 조건에 맞게 프로필을 별도로 준비한다.

### 기존 및 제안 정책

| 정책 | A | B | C | DB CPU |
|---|---|---|---|---|
| baseline | CPU 60% | CPU 60% | CPU 60% | 500m |
| proposed | CPU 60% | 메모리 35% | DB 지표 HPA | 1000m |

정책 변경 과정에서 PostgreSQL 및 Service C가 재시작될 수 있다.
DB 데이터 보호 및 다른 실험과의 충돌 방지를 먼저 확인한다.

### W1 실행

본 실험의 C 부하를 재현하려면 원본 프로필을 복사하여
C 증가 종료 요청률 10, 급증 요청률 18로 설정한다.
원본 JSON은 변경하지 않고 복사본을 사용한다.

```bash
python3 - <<'PY'
import json
from pathlib import Path
src = Path("experiments/web-traffic/profiles/w1-shopping-event.json")
dst = Path("/tmp/w1-final-18.json")
data = json.loads(src.read_text())
data["services"]["c"]["ramp_to"] = 10
data["services"]["c"]["spike"] = 18
dst.write_text(json.dumps(data, indent=2))
PY
```

```bash
./experiments/web-traffic/apply-policy.sh baseline

./experiments/web-traffic/run.sh \
  --profile experiments/web-traffic/profiles/warmup-c.json \
  --tag warmup --align none

./experiments/web-traffic/run.sh \
  --profile /tmp/w1-final-18.json --tag BW1-1

./experiments/web-traffic/restore.sh
```

제안 정책에서는 baseline 대신 proposed를 적용한다.
동일한 warm-up 및 부하 조건으로 각 정책을 3회 반복한다.

### W2 및 최소 Pod 수 개선 실험

```bash
./experiments/web-traffic/run-series.sh \
  baseline:w2-ai-launch:BW2-1 \
  proposed:w2-ai-launch:PW2-1
```

W2 개선 실험에서는 proposed 정책과 proposed-a3 정책을 비교한다.
proposed-a3는 Service A의 최소 Pod 수만 3개로 변경한다.

```bash
./experiments/web-traffic/run-series.sh \
  proposed:w2-ai-launch:PW2-4 \
  proposed-a3:w2-ai-launch:A3W2-1
```

각 비교 조건을 3회씩 실행하고 결과를 구분한다.
실험 종료 후 restore.sh를 실행하여 설정을 복구한다.

### W3 메모리 중심 혼합 트래픽

| 조건 | B 메모리 | HPA | Pod 범위 |
|---|---|---|---|
| base | 512Mi | CPU 60% | 1~5 |
| min2 | 512Mi | 메모리 35% | 2~4 |
| v768 | 768Mi | 메모리 23% | 2~4 |

v768 조건은 메모리 예산 600MB를 사용한다.

```bash
./experiments/web-traffic/run-w3.sh \
  base:BW3-1 min2:MW3-1 v768:PW3-1 \
  base:BW3-2 min2:MW3-2 v768:PW3-2 \
  base:BW3-3 min2:MW3-3 v768:PW3-3
```

W3 스크립트는 각 조건을 적용하고 warm-up과
본 실험을 수행한 뒤 Service B 설정을 복구한다.
실행 로그 및 최종 복구 상태를 별도로 확인한다.

### 주요 결과

- W1: DB CPU 확대 조건에서 Service C의 지연이 크게 감소하였다.
- W2: A의 최소 Pod를 3개로 높이면 지연이 완화되었으나
  200ms 기준은 충족하지 못하였다.
- W3: B의 최소 Pod 수와 메모리 HPA를 조정한 조건에서
  B의 SLO 충족이 관찰되었다.
- W3의 일부 회차에서는 Service A 실패와 Pending도 관찰되었으므로
  전체 서비스가 모든 회차에서 통과했다고 일반화하지 않는다.

- [혼합 트래픽 실행 가이드](web-traffic/README.md)
- [세부 결과 및 추가 실험](web-traffic/RESULTS.md)

## 12. 결과 확인 및 모니터링

Grafana 주요 대시보드:

- 서비스 부하 및 Pod 모니터링
- Node 자원 및 스케줄링 용량
- Service C DB 상세 모니터링

주요 확인 항목:

- 초당 요청 수
- 평균 및 p95 처리시간
- 오류율 및 Dropped Iterations
- Pod별 CPU·메모리 사용량
- HPA current/desired replicas
- CPU throttling
- DB 연결 풀 대기 및 쿼리 처리시간
- Pending Pod 및 재시작 여부

## 13. 결과 파일 관리

| 경로 | 내용 |
|---|---|
| monitoring/k6/results/ | 단독 실험의 실행 결과 |
| experiments/service-a/ | A 실험 결과 |
| experiments/service-b/ | B 실험 결과 |
| experiments/service-c/ | C 실험 결과 |
| experiments/memory-hpa/ | 메모리 HPA 실행 스크립트 |
| experiments/web-traffic/ | 혼합 트래픽 스크립트 및 결과 |

실행 중 생성되는 일부 원본 결과는 Git 추적 대상에서
제외될 수 있으므로 필요한 자료를 별도로 보존한다.

전체 실험 자료는 [실험 결과 목록](README.md)을 참고한다.

## 14. 실험 종료 및 원복

실험 전 저장한 설정을 기준으로 HPA, Deployment,
Pod 자원 및 서비스 상태를 복구한다.

```bash
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl get deployment -n k8s-project
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl get jobs -n k8s-project
```

실험용 k6 Job이 남아 있지 않은지 확인하고,
서비스의 정상 응답 및 DB 상태를 검사한다.

## 15. 실험의 한계

- 수직 자원 조정은 자동 VPA가 아닌 수동 방식이다.
- 실험 간 이미지, 연결 재사용 설정, 노드 배치 및 부하가 다를 수 있다.
- 서로 다른 조건의 실험 결과를 직접 비교하지 않는다.
- 제한된 반복 횟수로 통계적 일반화에 한계가 있다.
- 합성 HTTP 트래픽은 실제 사용자 트래픽과 구분한다.
- CPU 할당량 및 Pod-seconds와 실제 운영 비용은 구분한다.

## 16. 관련 문서

- [사용자 매뉴얼](../docs/USER_MANUAL.md)
- [시스템 설치 및 운영 매뉴얼](../docs/INSTALLATION_OPERATION_MANUAL.md)
- [모니터링 가이드](../monitoring/README.md)
- [전체 실험 결과](README.md)
