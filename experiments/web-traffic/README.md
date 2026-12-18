# 웹 트래픽 검증 (기말 목차 07)

A·B·C 단독 실험에서 얻은 "병목별 정책" 규칙표가 실제와 비슷한 웹 트래픽에서도 통하는지 확인합니다. 담당: 조상윤.

## 1. 무엇을 확인하나

1. **진단:** 성격이 다른 트래픽이 오면 먼저 차오르는 자원(A의 CPU, B의 메모리 예산, C의 DB 풀 대기)을 보고 정책을 고를 수 있는가
2. **효과:** 서비스별로 고른 정책 조합(제안)이 모든 서비스에 CPU HPA를 쓰는 조합(기존)보다 잘 견디는가
3. **섞였을 때의 문제:** 세 서비스가 동시에 늘 때의 노드 자원 경쟁(`Pending`)

원칙: **서비스는 그대로, 트래픽과 정책만 바꿉니다.** 새 서비스를 만들지 않습니다.

## 2. 트래픽

실제 웹 요청을 기존 서비스에 대응시켰습니다: AI 추론·이미지 처리 → A(CPU), 업로드·큰 응답 → B(메모리), 목록·검색·주문 → C(DB). 서비스별 요청률을 정해 동시에 보냅니다(응답이 느려져도 보내는 양이 줄지 않는 열린 모델).

| 프로필 | 상황 | A (정상/증가 끝/몰림/복귀) | B | C | 의도 |
| --- | --- | --- | --- | --- | --- |
| `w1-shopping-event` | 쇼핑몰 이벤트 | 2/5/8/2 | 2/4/8/2 | **2/10/18/2** | C가 DB 500m 한계(18 req/s)를 넘음 |
| `w2-ai-launch` | AI 기능 출시 | **5/20/40/5** | 2/4/8/2 | 2/5/10/2 | A가 Pod 1개 한계(약 20 req/s)의 2배 |

- 구간: 정상 60초 → 증가 120초(직선) → **몰림 120초(즉시)** → 복귀 120초, 전체 7분. 시작은 UTC 초 :45.
- 요청과 T는 `monitoring/k6/run-job.sh`와 같음: A `/work?iterations=25000` 200ms, B `/work?size_mb=20` 2000ms, C `/work?rows=100000` 200ms.
- 판정: 서비스별 **몰림 구간** p95 < T, 오류율 0, dropped 0 → PASS. 증가 구간은 "HPA가 따라가는가"의 보조 지표.
- k6 `grafana/k6:2.4.0`, `noConnectionReuse: true`, 측정 도구 노드(worker4)에서 Job으로 실행.

## 3. 정책 조합

| 조합 | A | B | C | PostgreSQL CPU |
| --- | --- | --- | --- | --- |
| `baseline` (기존) | CPU HPA 60% | CPU HPA 60% | CPU HPA 60% | 500m |
| `proposed` (제안) | CPU HPA 60% | 메모리 HPA 35% | DB 지표 HPA(`db_pool_waiting_requests` Pod 평균 1) | 1000m |

모두 최소 1 / 최대 5. `proposed-a3`는 `proposed`에서 A의 최소 Pod만 3으로 바꾼 조합입니다(W2 개선 확인). `run.sh`는 각 HPA의 최소 Pod 수가 될 때까지 기다립니다. HPA 이름이 기존 HPA와 같아(`service-{a,b,c}-hpa`) 적용하면 덮어씁니다. B는 두 조합 모두 메모리 예산이 있는 `service-b-memory:0.3.0`이어야 합니다. `proposed`는 Prometheus Adapter(`monitoring/prometheus-adapter-values.yaml`)가 필요합니다.

## 4. 실행 (manager 노드, repo 최상위에서)

```bash
# 한 회차: 정책 적용(PostgreSQL·C 재시작) → C warm-up → 본 실행
./experiments/web-traffic/apply-policy.sh baseline
./experiments/web-traffic/run.sh --profile experiments/web-traffic/profiles/warmup-c.json --tag warmup --align none
./experiments/web-traffic/run.sh --profile experiments/web-traffic/profiles/w1-shopping-event.json --tag BW1-1

# 여러 회차를 순서대로 (조합을 번갈아)
./experiments/web-traffic/run-series.sh \
  baseline:w1-shopping-event:BW1-1 proposed:w1-shopping-event:PW1-1 \
  baseline:w2-ai-launch:BW2-1 proposed:w2-ai-launch:PW2-1

# 끝나면 원래 HPA와 PostgreSQL CPU로 복구
./experiments/web-traffic/restore.sh
```

- `apply-policy.sh`는 처음 실행할 때 현재 HPA와 PostgreSQL CPU를 `experiments/web-traffic/state/original/`에 저장하고, `restore.sh`가 이것으로 되돌립니다.
- 두 조합 모두 PostgreSQL을 한 번 새로 띄우고 C를 다시 시작한 뒤 같은 warm-up(C만 1 → 14 → 1 req/s)을 합니다(캐시 상태 통제).
- `run.sh`는 A·B·C가 Pod 1개로 돌아온 뒤 30초 기다렸다가 시작합니다.
- 짧은 동작 확인: `./experiments/web-traffic/run.sh --profile experiments/web-traffic/profiles/smoke.json --tag smoke --align none --no-wait-scale-in`

## 5. 결과 파일 (`experiments/web-traffic/results/<tag>-<run id>.*`)

| 파일 | 내용 |
| --- | --- |
| `.summary.md` | 서비스·구간별 요청 수, 실제 req/s, p95, p99, 오류율, dropped, 몰림 판정 / 서비스별 최대 Pod 수와 도달 시각, Pod·초, `Pending`, PostgreSQL CPU 최대 |
| `.json` | k6 원본 요약(`test_config`에 프로필과 시작 시각) |
| `.watch.txt` | 5초마다 HPA(현재/목표 Pod, 지표 값), 서비스별 준비된 Pod·`Pending`·재시작, CPU·메모리 합 |
| `.hpa.txt` | 실행 직전 이미지·자원·HPA, 시작·끝 시각 |
| `.events.txt` | HPA 확장·축소, `FailedScheduling`, OOM 이벤트 |
| `.log` | k6 로그 |

`python3 experiments/web-traffic/analyze.py <json> <watch.txt>`로 요약을 다시 만들 수 있습니다. Grafana 캡처(서비스/HPA, 서비스 상세, Node 자원)는 `.hpa.txt`의 시작·끝 시각으로 찾습니다.
