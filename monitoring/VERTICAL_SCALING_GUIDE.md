# 수직 Pod 크기 조정 및 DB CPU 자원 재분배 실험 가이드

## 1. 실험 목적

서비스별 CPU 및 메모리 자원 조정에 따른 응답 성능과 자원 효율을 비교한다.
자동 VPA가 아닌 수동 자원 조정 방식으로 수행하며,
수평 확장의 영향을 통제하기 위해 대상 Pod 수를 1개로 고정한다.

## 2. 실험 환경

- AWS EC2 기반 K3s 클러스터
- Namespace: k8s-project
- 부하 생성: k6 Kubernetes Job
- 모니터링: Prometheus, Grafana
- 조건별 3회 반복, 총 15회
- 정상 60초 / 급증 120초 / 복귀 60초

기본 클러스터 접속은 SSM으로 manager 노드에 접속합니다. 실행 방법은 README.md를 참고합니다.

## 3. 실험 조건

| 조건 | APP CPU | DB CPU | APP 메모리 |
|---|---|---|---|
| Service A CPU 확대 | 1000m | 해당 없음 | 기존 유지 |
| Service B 메모리 확대 | 500m | 해당 없음 | 1Gi |
| Service C APP 확대 | 1000m | 500m | 기존 유지 |
| Service C DB 확대 | 500m | 1000m | 기존 유지 |
| Service C CPU 재분배 | 250m | 750m | 기존 유지 |

조정 대상 자원의 requests와 limits에는 동일한 값을 적용한다.

## 4. 실험 전 상태 확인 및 백업

```bash
k() {
  sudo k3s kubectl -n k8s-project "$@"
}

k get deployments
k get pods -o wide
k get hpa
k top pods

mkdir -p "$HOME/k8s-backup"

k get deployment service-a service-b service-c service-c-postgres \
  -o yaml > "$HOME/k8s-backup/vertical-deployments-$(date +%Y%m%d-%H%M%S).yaml"

k get hpa -o yaml \
  > "$HOME/k8s-backup/vertical-hpa-$(date +%Y%m%d-%H%M%S).yaml"

k get pods -o json \
  > "$HOME/k8s-backup/vertical-pods-$(date +%Y%m%d-%H%M%S).json"
```

Deployment 설정뿐 아니라 실행 중인 Pod의 실제 자원 설정과
HPA의 기존 minReplicas, maxReplicas를 기록한다.

## 5. 수평 확장 제한

실험 대상 서비스의 HPA만 변경한다.
Service A를 예로 들면 다음과 같다.

```bash
k patch hpa service-a-hpa --type merge \
  -p '{"spec":{"minReplicas":1,"maxReplicas":1}}'

k scale deployment service-a --replicas=1

k rollout status deployment/service-a
k get hpa
k get pods -o wide
```

Service B와 C는 해당 서비스의 HPA 및 Deployment 이름으로
변경하여 동일하게 수행한다.
Service C 실험에서는 PostgreSQL도 1개인지 확인한다.

## 6. 수직 자원 조정 방법

다음 명령어는 수동 수직 조정 실험을 재현하기 위한 예시이다.
In-place Resize를 지원하는 Kubernetes 환경에서 사용한다.

현재 실행 중인 Pod 이름과 컨테이너 이름을 먼저 확인한다.

```bash
k get pods -o custom-columns='POD:.metadata.name,CONTAINERS:.spec.containers[*].name'
```

아래 변수에는 위 명령어에서 확인한 실제 Pod 이름을 입력한다.

```bash
A_POD="<Service A Pod 이름>"
B_POD="<Service B Pod 이름>"
C_POD="<Service C Pod 이름>"
DB_POD="<PostgreSQL Pod 이름>"
```

각 대상이 단일 컨테이너 Pod인지 확인한 후
다음 함수로 requests와 limits를 변경한다.

```bash
resize_resource() {
  local pod="$1"
  local resource="$2"
  local value="$3"
  local container

  container=$(k get pod "$pod" \
    -o jsonpath='{.spec.containers[0].name}') || return 1

  k patch pod "$pod" --subresource resize \
    --type strategic \
    -p "{\"spec\":{\"containers\":[{\"name\":\"$container\",\"resources\":{\"requests\":{\"$resource\":\"$value\"},\"limits\":{\"$resource\":\"$value\"}}}]}}"
}
```

아래 조건들을 동시에 실행하지 않는다.
각 조건의 실험 종료 및 원복 후 다음 조건을 수행한다.

### 6.1 Service A CPU 확대

```bash
resize_resource "$A_POD" cpu 1000m
```

### 6.2 Service B 메모리 확대

```bash
resize_resource "$B_POD" memory 1Gi
```

### 6.3 Service C APP CPU 확대

```bash
resize_resource "$C_POD" cpu 1000m
resize_resource "$DB_POD" cpu 500m
```

### 6.4 Service C DB CPU 확대

```bash
resize_resource "$C_POD" cpu 500m
resize_resource "$DB_POD" cpu 1000m
```

### 6.5 Service C CPU 자원 재분배

```bash
resize_resource "$C_POD" cpu 250m
resize_resource "$DB_POD" cpu 750m
```

CPU 재분배 조건의 전체 CPU 할당량은 1000m로 유지한다.

## 7. 자원 적용 여부 확인

```bash
k get pods -o custom-columns='NAME:.metadata.name,CPU-REQ:.status.containerStatuses[*].resources.requests.cpu,CPU-LIMIT:.status.containerStatuses[*].resources.limits.cpu,MEM-REQ:.status.containerStatuses[*].resources.requests.memory,MEM-LIMIT:.status.containerStatuses[*].resources.limits.memory,RESTARTS:.status.containerStatuses[*].restartCount'

k get hpa
k get pods -o wide
k top pods
```

실제 적용된 자원과 목표 자원이 일치하는지 확인한다.
Pod 수, Ready 상태 및 재시작 횟수도 확인한다.
자원 변경이 완료되지 않았거나 Pod가 교체되었다면
실험을 시작하지 않고 적용 상태를 다시 확인한다.

## 8. k6 부하 실험 실행

프로젝트 루트에서 해당 서비스의 명령어를
조건별로 3회 실행한다.

### Service A

```bash
bash monitoring/k6/run-job.sh \
  --service a \
  --endpoint '/work?iterations=25000' \
  --normal-rate 1 --spike-rate 17 --recovery-rate 1 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 200 --pre-vus 20 --max-vus 40
```

### Service B

```bash
bash monitoring/k6/run-job.sh \
  --service b \
  --endpoint '/work?size_mb=20' \
  --normal-rate 5 --spike-rate 10 --recovery-rate 5 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 2000 --pre-vus 30 --max-vus 60
```

### Service C

APP 확대, DB 확대, CPU 재분배 모두 동일한 명령을 사용한다.

```bash
bash monitoring/k6/run-job.sh \
  --service c \
  --endpoint '/work?rows=100000' \
  --normal-rate 1 --spike-rate 10 --recovery-rate 1 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 200 --pre-vus 30 --max-vus 100
```

Service C의 수직 자원 조정 실험은 정상 1 RPS,
급증 10 RPS, 복귀 1 RPS 조건을 사용한다.

## 9. 모니터링 및 성능 판정

Grafana의 서비스 부하 및 Pod 모니터링 대시보드에서
다음 항목을 확인한다.

- 서비스별 초당 요청 수
- 평균 및 p95 처리시간
- HTTP 오류율
- Pod별 CPU 및 메모리 사용량
- Pod 수 및 HPA current/desired replicas
- CPU throttling 비율
- Pending Pod 수

Service C는 APP과 PostgreSQL의 자원 사용량을 함께 비교한다.

실험의 엄격한 통과 기준은 다음과 같다.

| 항목 | Service A | Service B | Service C |
|---|---|---|---|
| 급증 p95 | 200ms 미만 | 2000ms 미만 | 200ms 미만 |
| 급증 오류율 | 0% | 0% | 0% |
| Dropped Iterations | 0건 | 0건 | 0건 |

성능 통과 여부는 k6 결과를 기준으로 판정하며,
Grafana의 서버 측 지표는 병목 및 자원 사용 분석에 활용한다.

## 10. 실험 결과 저장

실험 결과는 monitoring/k6/results/에 저장된다.

- JSON: k6 원본 측정 결과
- LOG: 실행 로그
- META: 실험 환경 및 부하 조건
- SUMMARY: 핵심 성능 지표 및 판정 결과

기존 수직 자원 조정 결과는 다음 경로에 보존되어 있다.

experiments/service-a|b|c/vertical-scaling/

5개 조건별 3회 반복 결과와 전체 비교는 experiments/vertical-scaling.md에 있다.
재실험 시 기존 결과 파일을 덮어쓰지 않는다.

## 11. 실험 종료 및 원복

실험 종료 후 기존 자원 설정으로 복구한다.

실험 전 설정이 아래 기본값과 일치했던 경우에만
다음 명령어를 해당 실험 대상에 적용한다.

```bash
# Service A CPU 복구
resize_resource "$A_POD" cpu 500m

# Service B 메모리 복구
resize_resource "$B_POD" memory 512Mi

# Service C APP 및 DB CPU 복구
resize_resource "$C_POD" cpu 500m
resize_resource "$DB_POD" cpu 500m
```

실험 전 기록한 설정이 기본값과 다르다면
백업 및 실제 초기 설정을 기준으로 복구한다.

HPA 또한 실험 전 기록한 minReplicas와 maxReplicas로 복구한다.

기존 범위가 1~5였던 Service C의 복구 예시는 다음과 같다.

```bash
k patch hpa service-c-hpa --type merge \
  -p '{"spec":{"minReplicas":1,"maxReplicas":5}}'
```

마지막으로 다음 명령으로 운영 상태를 확인한다.

```bash
k get deployments
k get pods -o wide
k get hpa
k top pods
```

Pod가 교체되면 직접 수정한 Pod 자원 설정이 유지되지 않을 수 있으므로
Deployment 설정과 실제 Pod 설정을 함께 확인한다.

## 12. 실험의 한계 및 주의사항

- 자동 VPA가 아닌 수동 자원 조정 실험이다.
- 실험 당시의 적용 자원 및 환경 기록을 함께 확인해야 한다.
- Pod 교체, 노드 배치 및 DB 상태 차이가 성능에 영향을 줄 수 있다.
- 본 문서의 명령어는 기존 실험 조건을 바탕으로 정리한 재현 절차이며 추가 실행 검증은 수행하지 않았다.
- 인증정보, AWS Access Key, 비밀번호 및 개인 토큰은 저장소에 기록하지 않는다.
