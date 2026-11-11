# 부하 테스트 및 모니터링 환경

실제 서비스와 Kubernetes 배포 환경이 준비되기 전에 k6, Prometheus, Grafana의 연결 과정을 먼저 확인하기 위해 만든 환경입니다.

현재는 로컬 Mock API를 대상으로 테스트합니다. 실제 서비스가 준비되면 주소, API 경로, 요청 본문과 Prometheus 쿼리를 서비스에 맞게 변경할 예정입니다.

## 구성

```text
k6 → 테스트 대상 API
             ↓ /metrics
         Prometheus → Grafana
```

- `monitoring/k6/`: k6 테스트 코드와 PowerShell 실행 스크립트
  - `smoke.js`: API 연결과 응답 형식을 짧게 확인
  - `scenario.js`: 정상 → 급증 → 복귀 부하 실행
- `monitoring/mock/`: 실제 서비스 대신 사용하는 로컬 API와 테스트 코드
- `monitoring/grafana/`: Grafana 데이터 소스 설정과 대시보드 JSON
- `monitoring/docker-compose.yml`: Prometheus, Grafana 실행 설정

Mock API는 실제 서비스가 준비되기 전에도 부하 생성부터 지표 수집, 시각화까지 전체 흐름을 확인하기 위해 사용합니다. 부하량과 서비스 주소 등은 실행 옵션으로 분리해 실제 서비스 연동 시 코드를 전부 수정하지 않도록 했습니다.

## 1. 모니터링 환경 실행

Docker Desktop을 실행한 뒤 프로젝트 루트에서 실행합니다.

```powershell
docker compose -f .\monitoring\docker-compose.yml up -d
```

- Prometheus: `http://localhost:9090`
- Grafana: `http://localhost:3000`
- Grafana 초기 계정: `admin / admin`

Prometheus와 Grafana 데이터는 Docker 볼륨에 저장됩니다. `docker compose down` 후 다시 실행해도 유지되지만, 볼륨까지 삭제하는 `down -v`는 사용하지 않는 것이 좋습니다.

## 2. Mock API 실행

별도의 PowerShell 창에서 실행합니다.

```powershell
python .\monitoring\mock\mock_server.py --port 8000
```

- 상태 확인: `GET http://localhost:8000/health`
- 작업 요청: `POST http://localhost:8000/work`
- Prometheus 지표: `GET http://localhost:8000/metrics`

기본 요청 본문은 다음과 같습니다.

```json
{"delay_ms": 20}
```

`delay_ms`로 처리시간을 조절할 수 있고, `"fail": true`를 추가하면 오류 상황을 확인할 수 있습니다.

## 3. Smoke 테스트

Mock API가 실행 중인 상태에서 다른 PowerShell 창을 사용합니다.

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\monitoring\k6\run-smoke.ps1
```

Smoke 테스트는 HTTP 상태 코드와 성공 응답 형식을 확인합니다. PC에 k6가 설치되어 있으면 로컬 k6를 사용하고, 설치되어 있지 않으면 Docker k6를 사용합니다.

## 4. 정상 → 급증 → 복귀 테스트

```powershell
.\monitoring\k6\run-scenario.ps1
```

현재 기본값은 환경 동작 확인을 위한 임시 설정입니다.

| 구간 | 요청률 | 시간 |
|---|---:|---:|
| 정상 | 5 req/s | 15초 |
| 급증 | 15 req/s | 15초 |
| 복귀 | 5 req/s | 20초 |

결과 요약은 `monitoring/k6/results/`에 JSON으로 저장됩니다. p95 1,000ms 미만과 오류율 1% 미만 기준도 현재는 환경 검증을 위한 임시값이며, 실제 기준은 서비스별 예비 실험 후 정합니다.

## 5. Grafana 대시보드

현재 대시보드에는 초당 요청 수, 평균 처리시간, 오류율 패널이 있습니다.

대시보드 백업 파일:

```text
monitoring/grafana/dashboards/load-test-dashboard.json
```

다른 Grafana에서 사용할 경우 `Dashboards -> New -> Import`에서 JSON 파일을 가져오고 Prometheus 데이터 소스를 선택합니다. 실제 서비스 연동 시에는 패널 배치와 단위는 그대로 사용하고, 서비스에서 제공하는 지표명과 라벨에 맞춰 Prometheus 쿼리를 변경합니다.

## 6. 실제 서비스 연결

서비스가 로컬 또는 Kubernetes에 준비되면 주소와 요청 정보를 실행 옵션으로 전달합니다.

```powershell
.\monitoring\k6\run-scenario.ps1 `
  -BaseUrl "http://서비스주소:포트" `
  -Endpoint "/API경로" `
  -Method "POST" `
  -Payload '{"요청":"값"}' `
  -ServiceName "서비스명"
```

실제 서비스 연동 시 확인하거나 변경할 항목은 다음과 같습니다.

- 서비스 주소와 포트
- API 경로와 HTTP 방식
- 요청 본문과 성공 응답 형식
- 정상 및 급증 요청률과 구간 시간
- p95와 오류율 기준
- Prometheus 지표명과 라벨

Payload는 Windows PowerShell에서 JSON 따옴표가 사라지는 문제를 피하기 위해 실행 스크립트에서 Base64로 변환해 k6에 전달합니다.

### CPU 중심 서비스 로컬 예시

CPU 중심 서비스를 로컬 8001번 포트에 실행한 경우 다음처럼 테스트합니다.

```powershell
.\monitoring\k6\run-smoke.ps1 `
  -BaseUrl "http://localhost:8001" `
  -Endpoint "/work?iterations=100000" `
  -Method "GET" `
  -ServiceName "service-a-cpu"
```

## 종료

```powershell
docker compose -f .\monitoring\docker-compose.yml down
```

Mock API는 실행 중인 PowerShell 창에서 `Ctrl+C`로 종료합니다.

