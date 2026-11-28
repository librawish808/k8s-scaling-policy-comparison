# Kubernetes 서비스 부하 테스트 및 모니터링

CPU·메모리·DB 중심 서비스를 Kubernetes에 배포한 뒤, k6로 정상 → 급증 → 복귀 부하를 생성하고 Prometheus·Grafana로 성능 변화를 관측하는 환경입니다.

```text
worker4의 k6 Job ──ClusterIP──▶ Kubernetes 서비스 A·B·C
                                           │ /metrics
                                           ▼
                                  ServiceMonitor
                                           │
kube-state-metrics ────────────────────────┤
kubelet/cAdvisor ──────────────────────────┤
                                           ▼
                              클러스터 Prometheus ──▶ Grafana
```

## 디렉터리 구성

- `monitoring/k6/`
  - `smoke.js`: 서비스 연결, HTTP 상태 코드, 응답 서비스명 확인
  - `scenario.js`: 정상 → 급증 → 복귀 부하 실행
  - `run-smoke.ps1`, `run-scenario.ps1`: PowerShell 실행 스크립트
  - `run-job.sh`: AWS worker Node에서 Kubernetes k6 Job 실행 및 결과 회수
- `monitoring/EXPERIMENT_GUIDE.md`: C1 조건, 고정 Pod·HPA 비교, 반복·캡처·복구 절차
- `monitoring/grafana/`: 데이터 소스 설정과 기본 대시보드 JSON
- `monitoring/service-metrics.yaml`: A·B·C 메트릭 Service와 ServiceMonitor
- `monitoring/values.yaml`: kube-prometheus-stack 설치 설정
- `monitoring/prometheus.yml`: 단일 Pod 예비 확인용 로컬 Prometheus 수집 설정
- `monitoring/docker-compose.yml`: 선택적으로 사용하는 로컬 Prometheus·Grafana 환경
- `monitoring/mock/`: 실제 서비스 없이 도구 연결만 확인할 때 사용하는 선택적 Mock API

## 1. 서비스 접속 확인

외부에서는 AWS 공인 IP와 NodePort로 연결 상태를 확인합니다. 이 경로의 응답시간에는 한국과 시드니 사이의 네트워크 지연이 포함되므로 최종 성능 판정에는 사용하지 않습니다.

```powershell
Invoke-RestMethod "http://15.135.164.99:<NODEPORT>/health"
Invoke-WebRequest "http://15.135.164.99:<NODEPORT>/metrics"
```

- `/health`: 서비스 상태 확인
- `/work`: 부하를 발생시키는 작업 요청
- `/metrics`: Prometheus 애플리케이션 지표

현재 실험 환경은 다음 주소를 사용합니다.

| 서비스 | 주소 | 작업 API | k6 서비스명 |
|---|---|---|---|
| A (CPU) | `http://15.135.164.99:30254` | `/work?iterations=25000` (AWS 보정 후보) | `service-a-cpu` |
| B (Memory) | `http://15.135.164.99:30327` | `/work?size_mb=20` | `service-b-memory` |
| C (DB) | `http://15.135.164.99:31192` | `/work?rows=100000` | `service-c-db` |

최종 C1과 정책 비교에서는 `run-job.sh`가 서비스의 클러스터 내부 DNS 주소를 사용합니다. NodePort는 Smoke 테스트와 상태 확인에만 사용합니다.

## 2. 클러스터 Prometheus 수집 설정

본 실험에서는 kube-prometheus-stack 기반의 클러스터 Prometheus를 사용합니다.

- `monitoring/values.yaml`
  - Prometheus 수집 주기: 15초
  - 데이터 보관 기간: 3일
  - kube-state-metrics, kubelet, Node Exporter 활성화
  - Prometheus·Grafana requests/limits 설정
  - Prometheus·Grafana·kube-state-metrics·operator를 측정 도구 Node에 배치
- `monitoring/service-metrics.yaml`
  - A·B·C의 `/metrics`를 노출하는 전용 Service 생성
  - `ServiceMonitor`로 각 Pod의 애플리케이션 지표 수집

재구성 시 사용하는 명령 예시는 다음과 같습니다.

```powershell
helm upgrade --install monitoring-stack prometheus-community/kube-prometheus-stack `
  --namespace monitoring `
  --create-namespace `
  -f .\monitoring\values.yaml

kubectl apply -f .\monitoring\service-metrics.yaml
```

클러스터 Prometheus에서는 다음 정보를 함께 수집합니다.

- 서비스 요청률, 평균·p95 처리시간, 오류율
- Pod별 CPU·메모리 사용량
- 실행 중인 Pod 수
- 서비스 C의 애플리케이션 Pod와 PostgreSQL Pod 자원 사용량

### 선택 사항: 로컬 Prometheus

단일 Pod 연결 확인이나 클러스터 모니터링 장애 시에는 `monitoring/prometheus.yml`의 정적 대상을 사용할 수 있습니다.

```yaml
- job_name: service-a-cpu
  scheme: http
  metrics_path: /metrics
  static_configs:
    - targets: ["<TAILSCALE_IP>:<NODEPORT>"]
      labels:
        service: service-a-cpu
```

이 방식은 NodePort 뒤의 Pod를 개별 식별하기 어려우므로 HPA 정책 비교의 주 수집 방식으로 사용하지 않습니다.

## 3. Grafana 접속과 로컬 모니터링 환경

### 원격 Grafana

본 실험의 AWS Grafana는 다음 주소에서 접속합니다.

```text
http://15.135.164.99:30300
```

대시보드 이름은 `서비스 부하 및 Pod 모니터링`입니다.

```text
http://15.135.164.99:30300/d/team09-load-monitoring/5f98f59
```

서비스 C의 DB 내부 병목을 확인할 때는 `서비스 C DB 상세 모니터링` 대시보드를 사용합니다.

```text
http://15.135.164.99:30300/d/team09-service-c-db/84a4d46
```

Node별 사용량과 새 Pod의 스케줄링 가능 용량을 확인할 때는 `Node 자원 및 스케줄링 용량` 대시보드를 사용합니다. 이 대시보드는 manager와 worker를 구분하고, CPU·메모리의 사용량, allocatable, Pod requests 합계와 남은 스케줄링 가능량을 함께 표시합니다.

Node 범례는 IP 대신 `project-node-name` 라벨을 사용합니다. 현재 실험 클러스터에서는 다음 값을 사용합니다.

```text
ip-172-31-38-107  manager
ip-172-31-43-11   worker1
ip-172-31-43-126  worker2
ip-172-31-2-57    worker3
ip-172-31-4-204   worker4
```

Node 라벨과 Prometheus 노출 설정은 다음과 같이 구성합니다.

```bash
sudo k3s kubectl label node ip-172-31-38-107 project-node-name=manager --overwrite
sudo k3s kubectl label node ip-172-31-43-11 project-node-name=worker1 --overwrite
sudo k3s kubectl label node ip-172-31-43-126 project-node-name=worker2 --overwrite
sudo k3s kubectl label node ip-172-31-2-57 project-node-name=worker3 --overwrite
sudo k3s kubectl label node ip-172-31-4-204 project-node-name=worker4 --overwrite
sudo k3s kubectl label node ip-172-31-4-204 node-role.kubernetes.io/monitoring=true --overwrite
```

`monitoring/values.yaml`의 `kube-state-metrics.metricLabelsAllowlist`는 이 라벨만 Prometheus의 `kube_node_labels` 메트릭으로 노출합니다. Helm으로 모니터링 스택을 재배포할 때도 이 values 파일을 함께 적용해야 별칭이 유지됩니다.

같은 원격 Grafana에 로그인한 팀원은 별도 Import 없이 대시보드를 볼 수 있습니다. 계정 정보는 저장소에 기록하지 않고 팀 내부에서 별도로 공유합니다.

### 선택 사항: 로컬 Prometheus·Grafana

Docker Desktop을 실행한 뒤 프로젝트 루트에서 다음 명령을 실행합니다.

```powershell
docker compose -f .\monitoring\docker-compose.yml up -d
docker compose -f .\monitoring\docker-compose.yml restart prometheus
```

- Prometheus: `http://localhost:9090`
- Prometheus Targets: `http://localhost:9090/targets`
- Grafana: `http://localhost:3000`
- Grafana 초기 계정: `admin / admin`

테스트 전에 Prometheus Targets에서 대상 서비스가 `UP`인지 확인합니다.

## 4. Smoke 테스트

CPU 중심 서비스 A의 예시는 다음과 같습니다.

```powershell
.\monitoring\k6\run-smoke.ps1 `
  -BaseUrl "http://<TAILSCALE_IP>:<NODEPORT>" `
  -Endpoint "/work?iterations=25000" `
  -Method "GET" `
  -ServiceName "service-a-cpu"
```

`ServiceName`은 서비스 응답의 `service` 필드와 일치해야 합니다. Smoke 테스트에서 상태 코드와 서비스명 검증이 모두 통과한 뒤 본 시나리오를 실행합니다.

## 5. 정상 → 급증 → 복귀 테스트

CPU 서비스의 예비 실험 예시는 다음과 같습니다.

```powershell
.\monitoring\k6\run-scenario.ps1 `
  -BaseUrl "http://<TAILSCALE_IP>:<NODEPORT>" `
  -Endpoint "/work?iterations=25000" `
  -Method "GET" `
  -ServiceName "service-a-cpu" `
  -NormalRate 1 `
  -SpikeRate 17 `
  -RecoveryRate 1 `
  -NormalSeconds 60 `
  -SpikeSeconds 120 `
  -RecoverySeconds 60 `
  -P95LimitMs 200
```

`P95LimitMs`는 부하 생성 방식에는 영향을 주지 않고 실행 종료 시 통과·실패만 판정합니다. 서비스별 예비 실험으로 단일 Pod 처리량과 SLO를 정한 뒤 같은 기준을 반복 실험에 사용합니다.

### AWS worker Kubernetes Job

최종 AWS 실험에서는 manager의 메모리와 부하 생성기의 영향을 분리하기 위해 manager Docker를 사용하지 않습니다. SSM으로 manager에 접속한 뒤 저장소 루트에서 `run-job.sh`를 실행합니다. 스크립트는 `node-role.kubernetes.io/monitoring=true` 역할 라벨을 사용해 k6 Job을 worker4에 배치합니다.

- `scenario.js` ConfigMap 갱신
- 자원 `requests/limits`가 지정된 k6 Job 생성
- 결과 JSON·실행 로그·Node와 조건 메타데이터 및 핵심 지표 요약 회수
- 결과 회수 후 Job 정리

Service A의 AWS 작업량 보정 예시는 다음과 같습니다.

```bash
chmod +x monitoring/k6/run-job.sh

./monitoring/k6/run-job.sh \
  --service a \
  --endpoint '/work?iterations=25000' \
  --normal-rate 1 \
  --spike-rate 17 \
  --recovery-rate 1 \
  --normal-seconds 60 \
  --spike-seconds 120 \
  --recovery-seconds 60 \
  --p95-limit-ms 200 \
  --pre-vus 20 \
  --max-vus 40
```

Service A는 급증 17 RPS와 20 RPS를 각각 3회 측정하고, p95 200ms 이하·오류율 0%·dropped iteration 0을 만족하는 가장 높은 부하를 최종 C1으로 확정합니다. `dropped_iterations`는 1건이라도 발생하면 k6 threshold 실패로 처리합니다. k6가 threshold를 넘으면 스크립트도 0이 아닌 종료 코드를 반환하지만 결과 파일은 먼저 저장합니다.

## 6. 결과 파일

결과는 `monitoring/k6/results/`에 네 파일로 저장되며 Git에는 포함되지 않습니다.

```text
<run-id>.json         k6 측정 원본과 test_config
<run-id>.log          k6 실행 로그
<run-id>.meta.txt     부하 조건, 배치 Node, VU와 판정값
<run-id>.summary.txt  급증 p95·오류율·dropped·최대 VU·엄격 판정
```

JSON에는 다음 정보가 포함됩니다.

- 실행 주소, API, HTTP 방식
- 정상·급증·복귀 요청률과 구간 시간
- 전체 응답시간과 오류율
- 구간별 평균·p90·p95·최대 응답시간
- 구간별 오류율
- checks, VU, dropped iteration

반복 실험에서는 p95뿐 아니라 오류율, dropped iteration, 최대 VU와 복귀 구간 성능을 함께 확인합니다.
실행 종료 시 같은 핵심 값과 `PASS`/`FAIL` 엄격 판정을 터미널에도 출력하므로 별도의 `jq` 명령 없이 즉시 판정할 수 있습니다. 엄격 판정은 급증 p95가 기준 미만이고, 급증 오류율과 dropped iteration이 모두 0일 때만 `PASS`입니다.

## 7. Grafana 대시보드

프로젝트 대시보드는 위쪽에 서비스 성능 4개, 아래쪽에 Kubernetes 자원 3개 패널을 배치합니다.

- 서비스별 초당 요청 수
- 서비스별 평균 처리시간
- 서비스별 p95 처리시간
- 서비스별 오류율
- Pod별 CPU 사용량
- Pod별 메모리 사용량
- 서비스별 실행 중인 Pod 수
- HPA current/desired Pod 수
- Pod별 초당 처리 요청 수
- Pending Pod 수
- Pod별 CPU throttling 비율

서비스 C는 애플리케이션 Pod와 PostgreSQL Pod를 함께 사용하므로 CPU·메모리·Pod 수 패널에서 두 시계열로 표시됩니다.

애플리케이션 지표는 Prometheus의 `service` 라벨로 A·B·C를 구분하며, Grafana 쿼리는 `by (service)`로 집계합니다. Pod 지표는 `pod` 또는 파생한 `workload` 라벨로 구분합니다.

아래쪽 정책 비교 패널에서는 HPA가 계산한 현재·목표 Pod 수와 확장 후 Pod별 요청 분산을 확인합니다. Pending Pod와 CPU throttling 비율은 확장 실패가 HPA 자체가 아니라 Node 용량 또는 CPU limit 때문인지 구분하는 데 사용합니다.

Grafana의 서버 처리시간은 애플리케이션 내부 지표이고, k6 응답시간은 네트워크와 서버 대기시간까지 포함합니다. 사용자 관점의 성능 비교에는 k6의 급증 구간 p95를 우선 사용합니다.

대시보드 파일은 다음 위치에 있습니다.

```text
monitoring/grafana/dashboards/load-test-dashboard.json
monitoring/grafana/dashboards/service-c-db-dashboard.json
monitoring/grafana/dashboards/node-resource-dashboard.json
```

- `load-test-dashboard.json`: A·B·C의 요청 성능과 Pod CPU·메모리·Pod 수 비교
- `service-c-db-dashboard.json`: DB 풀 연결·대기, 쿼리 p95, 오류 원인과 PostgreSQL CPU 분석
- `node-resource-dashboard.json`: Node별 CPU·메모리 사용량, allocatable, requests와 남은 스케줄링 가능량

다른 Grafana에서는 `Dashboards → New → Import`에서 JSON을 가져온 뒤 Prometheus 데이터 소스를 선택합니다.

GitHub에 JSON을 올리는 것만으로 Grafana에 자동 반영되지는 않습니다. 같은 원격 Grafana에서는 서버에 저장된 대시보드를 사용하고, 다른 Grafana 인스턴스에서는 JSON을 직접 Import합니다. 원격 Grafana UI에서 패널을 수정한 경우 최신 구성을 다시 Export하여 JSON도 함께 갱신합니다.

## 8. 실험 결과 보존

클러스터 Prometheus의 보관 기간은 3일입니다. 각 실험 직후 다음 항목을 보존합니다.

- Grafana 시간 범위를 실험 구간에 맞춘 화면 캡처
- k6 JSON 결과 파일
- 서비스명, API 입력값, 정상·급증·복귀 RPS와 구간 시간
- 평균·p95·오류율·dropped iteration
- Pod 수, CPU·메모리 사용량과 HPA 설정

Grafana의 서버 처리시간은 애플리케이션 내부 지표이며, k6 응답시간은 네트워크와 애플리케이션 대기시간까지 포함합니다. SLO 통과 여부는 k6의 급증 구간 p95·오류율·dropped iteration을 우선 사용하고, Prometheus 지표는 원인 분석에 사용합니다.

## 9. 선택 사항: 로컬 Mock API

Kubernetes 서비스에 접속할 수 없을 때 k6·Prometheus·Grafana 자체 동작만 확인하는 용도입니다.

```powershell
python .\monitoring\mock\mock_server.py --port 8000
.\monitoring\k6\run-smoke.ps1
.\monitoring\k6\run-scenario.ps1
```

Mock 결과는 실제 서비스 성능 분석에 사용하지 않습니다.

## 종료

```powershell
docker compose -f .\monitoring\docker-compose.yml down
```

Prometheus와 Grafana 데이터는 Docker 볼륨에 유지됩니다. 데이터까지 삭제하는 `down -v`는 초기화가 필요한 경우에만 사용합니다.
