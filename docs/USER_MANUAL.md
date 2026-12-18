# 사용자 매뉴얼

## 1. 시스템 소개

본 시스템은 서비스별 자원 사용 특성에 따른 Kubernetes 확장 정책의
성능 및 자원 효율을 비교하기 위한 실험 시스템이다.

CPU 중심, 메모리 중심, DB 중심 서비스를 대상으로 부하를 생성하고,
확장 정책에 따른 응답 성능과 자원 사용량을 분석할 수 있다.

## 2. 사용자 실행 환경

- AWS EC2 기반 K3s 클러스터
- AWS CLI 및 AWS Systems Manager
- Git
- 웹 브라우저
- Kubernetes 및 Grafana 접근 권한

## 3. 서비스 구성

| 서비스 | 특성 | 작업 API |
|---|---|---|
| Service A | CPU 연산 중심 | /work?iterations=25000 |
| Service B | 메모리 사용 중심 | /work?size_mb=20 |
| Service C | PostgreSQL 연동 중심 | /work?rows=100000 |

각 서비스는 상태 확인을 위한 /health와
모니터링 지표 제공을 위한 /metrics를 제공한다.

## 4. 실험 환경 접속

AWS Systems Manager를 통해 Manager Node에 접속한다.

접속 후 프로젝트 디렉터리로 이동한다.

~~~bash
cd ~/k8s-scaling-policy-comparison
sudo k3s kubectl get nodes
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl get hpa -n k8s-project
~~~

## 5. 실험 정책 선택

본 시스템의 비교 대상은 다음과 같다.

- 고정 Pod 정책
- CPU 기반 HPA
- 메모리 기반 HPA
- DB 지표 기반 HPA
- 수동 수직 Pod 크기 조정
- APP과 DB 간 CPU 자원 재분배

실험 목적에 따라 정책을 선택하고,
실험 전 자원 할당량과 Pod 수를 확인한다.

수직 Pod 크기 조정은 자동 VPA가 아닌 수동 방식으로 수행한다.

세부 설정 절차는 다음 문서를 참고한다.

- [정책 비교 실험 가이드](../experiments/EXPERIMENT_GUIDE.md)
- [수직 자원 조정 실험 가이드](../experiments/EXPERIMENT_GUIDE.md)

## 6. 부하 실험 실행

k6는 Kubernetes Job을 통해 클러스터 내부에서 실행한다.

### 6.1 수직 자원 조정 실험 조건

| 항목 | Service A | Service B | Service C |
|---|---|---|---|
| 정상 부하 | 1 RPS | 5 RPS | 1 RPS |
| 급증 부하 | 17 RPS | 10 RPS | 10 RPS |
| 복귀 부하 | 1 RPS | 5 RPS | 1 RPS |
| p95 기준 | 200ms 미만 | 2000ms 미만 | 200ms 미만 |
| 사전 VU | 20 | 30 | 30 |
| 최대 VU | 40 | 60 | 100 |

공통 실험 시간은 정상 60초, 급증 120초, 복귀 60초이다.

위 조건은 수직 자원 조정의 최종 비교 실험에 사용된 조건이다.
다른 정책 및 고부하 실험에서는 해당 실험의 설정과 메타데이터를 확인한다.

### 6.2 Service A 실행 예시

~~~bash
bash monitoring/k6/run-job.sh \
  --service a \
  --endpoint '/work?iterations=25000' \
  --normal-rate 1 --spike-rate 17 --recovery-rate 1 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 200 --pre-vus 20 --max-vus 40
~~~

### 6.3 Service B 실행 예시

~~~bash
bash monitoring/k6/run-job.sh \
  --service b \
  --endpoint '/work?size_mb=20' \
  --normal-rate 5 --spike-rate 10 --recovery-rate 5 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 2000 --pre-vus 30 --max-vus 60
~~~

### 6.4 Service C 실행 예시

~~~bash
bash monitoring/k6/run-job.sh \
  --service c \
  --endpoint '/work?rows=100000' \
  --normal-rate 1 --spike-rate 10 --recovery-rate 1 \
  --normal-seconds 60 --spike-seconds 120 --recovery-seconds 60 \
  --p95-limit-ms 200 --pre-vus 30 --max-vus 100
~~~

각 조건은 3회 반복하며 다음 실험 전 시스템이 안정된 상태인지 확인한다.

## 7. Grafana 모니터링

관리자가 제공한 Grafana 접속 주소를 이용한다.

| 대시보드 | 주요 확인 항목 |
|---|---|
| 서비스 부하 및 Pod 모니터링 | RPS, 응답시간, 오류율, CPU, 메모리, Pod 수 |
| Service C DB 상세 모니터링 | DB 연결 풀, 대기시간, 쿼리 시간 |
| Node 자원 및 스케줄링 용량 | 노드 자원 사용량, 할당 가능 자원 |

실험 종료 후 조회 시간 범위를 실험 시작 및 종료 시각에 맞춰 설정한다.

## 8. 실험 결과 확인

실험 결과는 monitoring/k6/results/에 저장된다.

| 파일 형식 | 설명 |
|---|---|
| .json | k6 측정 원본 및 설정 |
| .log | 실험 실행 로그 |
| .meta.txt | 부하 조건 및 실행 환경 |
| .summary.txt | 핵심 성능 지표 및 판정 |

엄격한 실험 통과 기준은 다음과 같다.

- 서비스별 급증 구간 p95 기준 충족
- 급증 구간 오류율 0%
- Dropped Iterations 0건

최종 판정에는 k6 결과를 사용하고,
Grafana 지표는 병목 및 성능 변화의 원인 분석에 활용한다.

## 9. 혼합 트래픽 검증

합성 HTTP 트래픽을 이용하여 다음 워크로드를 비교한다.

- W1: DB 중심 혼합 트래픽
- W2: CPU 중심 혼합 트래픽
- W3: 메모리 중심 혼합 트래픽

실제 사용자 트래픽을 수집한 것이 아니라,
웹 서비스 이용 패턴을 단순화하여 구성한 부하이다.

혼합 트래픽 실험은 개별 서비스 실험과 구분하여 수행하며,
해당 실험의 부하 설정과 실행 기록을 따른다.

## 10. 실험 종료 및 복구

실험 종료 후 변경한 자원 할당량과 HPA 설정을
실험 전의 운영 설정으로 복구한다.

~~~bash
sudo k3s kubectl get pods -n k8s-project
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl get jobs -n k8s-project
~~~

## 11. 실험 결과 참고자료

- [수직 자원 조정 실험 결과](../experiments/vertical-scaling.md)
- [모니터링 시스템 안내](../monitoring/README.md)


## 전체 확장 정책 실험 및 결과

- [통합 실험 가이드](../experiments/EXPERIMENT_GUIDE.md)
- [서비스별 실험 결과](../experiments/README.md)
- [메모리 HPA 실험](../experiments/memory-hpa/README.md)
- [혼합 트래픽 검증](../experiments/web-traffic/README.md)
- [수직 자원 조정 및 재분배 결과](../experiments/vertical-scaling.md)

실험별 부하 조건 및 정책 설정은 통합 실험 가이드와
해당 실험의 상세 기록을 기준으로 확인한다.
수직 자원 조정 조건과 고부하·혼합 트래픽 조건은 구분한다.
