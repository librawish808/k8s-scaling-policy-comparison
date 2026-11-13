# Kubernetes 서비스 부하 테스트 및 모니터링

CPU·메모리·DB 중심 서비스를 Kubernetes에 배포한 뒤, k6로 정상 → 급증 → 복귀 부하를 생성하고 Prometheus·Grafana로 성능 변화를 관측하는 환경입니다.

```text
k6 ──Tailscale/NodePort──▶ Kubernetes 서비스 A·B·C
                                    │ /metrics
                                    ▼
                              Prometheus ──▶ Grafana
```

## 디렉터리 구성

- `monitoring/k6/`
  - `smoke.js`: 서비스 연결, HTTP 상태 코드, 응답 서비스명 확인
  - `scenario.js`: 정상 → 급증 → 복귀 부하 실행
  - `run-smoke.ps1`, `run-scenario.ps1`: PowerShell 실행 스크립트
- `monitoring/grafana/`: 데이터 소스 설정과 기본 대시보드 JSON
- `monitoring/prometheus.yml`: Prometheus 수집 대상 설정
- `monitoring/docker-compose.yml`: 로컬 Prometheus·Grafana 실행 환경
- `monitoring/mock/`: 실제 서비스 없이 도구 연결만 확인할 때 사용하는 선택적 Mock API

## 1. 서비스 접속 확인

클러스터 담당자에게 서비스별 Tailscale IP, NodePort, 작업 API 정보를 전달받습니다. 테스트 전 다음 엔드포인트가 응답하는지 확인합니다.

```powershell
Invoke-RestMethod "http://<TAILSCALE_IP>:<NODEPORT>/health"
Invoke-WebRequest "http://<TAILSCALE_IP>:<NODEPORT>/metrics"
```

- `/health`: 서비스 상태 확인
- `/work`: 부하를 발생시키는 작업 요청
- `/metrics`: Prometheus 애플리케이션 지표

## 2. Prometheus 대상 설정

`monitoring/prometheus.yml`에 실제 서비스 대상을 등록합니다.

```yaml
- job_name: service-a-cpu
  scheme: http
  metrics_path: /metrics
  static_configs:
    - targets: ["<TAILSCALE_IP>:<NODEPORT>"]
      labels:
        service: service-a-cpu
```

서비스 B·C도 서로 다른 `job_name`, 주소, `service` 라벨로 추가합니다.

> 이 방식은 단일 Pod 예비 실험용입니다. HPA로 Pod가 여러 개가 되면 NodePort 뒤의 서로 다른 Pod 지표가 섞일 수 있으므로, 본 실험에서는 클러스터 내부 Prometheus와 PodMonitor 또는 ServiceMonitor를 이용해 각 Pod를 개별 수집해야 합니다.

## 3. 모니터링 환경 실행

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
  -Endpoint "/work?iterations=100000" `
  -Method "GET" `
  -ServiceName "service-a-cpu"
```

`ServiceName`은 서비스 응답의 `service` 필드와 일치해야 합니다. Smoke 테스트에서 상태 코드와 서비스명 검증이 모두 통과한 뒤 본 시나리오를 실행합니다.

## 5. 정상 → 급증 → 복귀 테스트

CPU 서비스의 예비 실험 예시는 다음과 같습니다.

```powershell
.\monitoring\k6\run-scenario.ps1 `
  -BaseUrl "http://<TAILSCALE_IP>:<NODEPORT>" `
  -Endpoint "/work?iterations=100000" `
  -Method "GET" `
  -ServiceName "service-a-cpu" `
  -NormalRate 5 `
  -SpikeRate 21 `
  -RecoveryRate 5 `
  -NormalSeconds 60 `
  -SpikeSeconds 60 `
  -RecoverySeconds 60 `
  -P95LimitMs 200
```

`P95LimitMs`는 부하 생성 방식에는 영향을 주지 않고 실행 종료 시 통과·실패만 판정합니다. 서비스별 예비 실험으로 단일 Pod 처리량과 SLO를 정한 뒤 같은 기준을 반복 실험에 사용합니다.

## 6. 결과 파일

결과는 `monitoring/k6/results/`에 JSON으로 저장되며 Git에는 포함되지 않습니다.

```text
<서비스명>-n<정상RPS>-s<급증RPS>-r<복귀RPS>-<실행시각>.json
```

JSON에는 다음 정보가 포함됩니다.

- 실행 주소, API, HTTP 방식
- 정상·급증·복귀 요청률과 구간 시간
- 전체 응답시간과 오류율
- 구간별 평균·p90·p95·최대 응답시간
- 구간별 오류율
- checks, VU, dropped iteration

반복 실험에서는 p95뿐 아니라 오류율, dropped iteration, 최대 VU와 복귀 구간 성능을 함께 확인합니다.

## 7. Grafana 대시보드

대시보드의 기본 패널은 다음과 같습니다.

- 초당 요청 수
- 서버 내부 평균 작업시간
- 서버 내부 p95 작업시간
- 오류율

정책 비교 실험에서는 다음 Kubernetes 지표도 추가합니다.

- Pod CPU·메모리 사용량
- 현재 Pod 수
- HPA current/desired replica 수
- Pending Pod와 CPU throttling

Grafana의 서버 처리시간은 애플리케이션 내부 지표이고, k6 응답시간은 네트워크와 서버 대기시간까지 포함합니다. 사용자 관점의 성능 비교에는 k6의 급증 구간 p95를 우선 사용합니다.

기본 대시보드 파일은 다음 위치에 있습니다.

```text
monitoring/grafana/dashboards/load-test-dashboard.json
```

다른 Grafana에서는 `Dashboards → New → Import`에서 JSON을 가져온 뒤 Prometheus 데이터 소스를 선택합니다.

## 8. 선택 사항: 로컬 Mock API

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
