# AWS 정책 비교 실험 가이드

이 문서는 팀 AWS k3s 클러스터에서 고정 Pod와 HPA를 같은 조건으로 비교하기 위한 재현 절차입니다. 외부 NodePort가 아니라 클러스터 내부 Kubernetes Job에서 k6를 실행하여 한국–시드니 간 네트워크 지연을 측정값에서 제외합니다.

## 1. 실험 원칙

- 각 정책은 동일한 이미지, `requests/limits`, API 입력값, 부하와 실행 시간으로 비교합니다.
- k6 Job은 `node-role.kubernetes.io/monitoring=true` 역할 라벨이 있는 측정 도구 Node에 배치합니다.
- 서비스별 실험은 동시에 실행하지 않습니다.
- 각 조건을 3회 실행하며, 실행 사이에는 Pod 수와 CPU가 정상 상태로 돌아올 때까지 기다립니다.
- 사용자 관점의 판정값은 k6 급증 구간의 p95·오류율·dropped iteration입니다.
- Grafana 지표는 HPA 동작, 요청 분산과 병목 원인을 설명하는 보조 자료로 사용합니다.

## 2. manager 접속과 준비

로컬 PowerShell에서 AWS CLI 프로필을 사용해 manager에 접속합니다.

```powershell
aws ssm start-session `
  --target <MANAGER_INSTANCE_ID> `
  --region ap-southeast-2 `
  --profile k6-team
```

기본 셸에서 방향키·Backspace 입력이 불편하면 Bash를 시작합니다.

```bash
exec /bin/bash
cd ~/k8s-scaling-policy-comparison
```

실험 전 코드와 클러스터 상태를 확인합니다. 작업 트리에 로컬 수정이 있다면 덮어쓰지 말고 먼저 보존합니다.

```bash
git status --short
git branch --show-current
git pull --ff-only

sudo k3s kubectl get nodes -L project-node-name
sudo k3s kubectl get deployment -n k8s-project service-a service-b service-c
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl top nodes
```

현재 Node 별칭은 다음과 같습니다.

| Kubernetes Node | 별칭 | 용도 |
|---|---|---|
| `ip-172-31-38-107` | manager | control-plane 및 실험 명령 실행 |
| `ip-172-31-43-11` | worker1 | Service A·B·C 애플리케이션 실행 |
| `ip-172-31-43-126` | worker2 | Service A·B·C 애플리케이션 실행 |
| `ip-172-31-2-57` | worker3 | Service C PostgreSQL 실행 |
| `ip-172-31-4-204` | worker4 | Prometheus·Grafana·kube-state-metrics·operator·k6 실행 |

## 3. 공통 C1 부하 조건

보정 실험에서 오류율 0%, dropped iteration 0을 유지하면서 임계값을 통과한 부하를 정책 비교의 C1으로 사용합니다.

| 서비스 | API 입력값 | 정상 → 급증 → 복귀 | 구간 | p95 기준 | VU |
|---|---|---|---|---|---|
| A (CPU) | `/work?iterations=25000` | `1 → 17 → 1 RPS` (C1 후보) | `60 → 120 → 60초` | `200ms` | pre `20`, max `40` |
| B (Memory) | `/work?size_mb=20` | `5 → 10 → 5 RPS` | `60 → 120 → 60초` | `2000ms` | pre `30`, max `60` |
| C (DB) | `/work?rows=100000` | `5 → 17 → 5 RPS` | `60 → 120 → 60초` | `200ms` | pre `30`, max `100` |

Service A는 급증 `17 RPS`와 `20 RPS`를 각각 3회 측정한 뒤, p95 200ms 이하·오류율 0%·dropped iteration 0을 모두 만족하는 가장 높은 부하를 최종 C1으로 확정합니다.

`P95_LIMIT_MS`는 부하 강도를 바꾸지 않으며 k6의 통과·실패 종료 코드만 결정합니다. 종료 코드 99가 발생해도 스크립트가 먼저 저장한 JSON·로그·메타 파일은 분석 대상으로 보존합니다.

## 4. 고정 Pod 조건 준비

변경 전에 Deployment와 HPA를 백업합니다.

```bash
mkdir -p ~/k8s-backup

sudo k3s kubectl get deployment service-a -n k8s-project -o yaml \
  > ~/k8s-backup/service-a-deployment-before-fixed.yaml

sudo k3s kubectl get hpa service-a-hpa -n k8s-project -o yaml \
  > ~/k8s-backup/service-a-hpa-before-fixed.yaml
```

HPA가 존재하는 서비스는 `minReplicas`와 `maxReplicas`를 모두 1로 고정한 뒤 Deployment를 1개로 맞춥니다. HPA를 삭제하지 않는 이유는 설정을 보존하면서 자동 확장만 비활성화하기 위해서입니다.

```bash
sudo k3s kubectl patch hpa service-a-hpa \
  -n k8s-project \
  --type merge \
  -p '{"spec":{"minReplicas":1,"maxReplicas":1}}'

sudo k3s kubectl scale deployment service-a \
  -n k8s-project \
  --replicas=1
```

B·C에 HPA가 아직 없다면 Deployment만 1개로 유지합니다. HPA 생성·변경은 클러스터 담당자가 확정한 설정을 사용하며, 비교 직전에 임의의 값을 새로 만들지 않습니다.

```bash
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl get deployment -n k8s-project service-a service-b service-c
sudo k3s kubectl get pods -n k8s-project -o wide
```

고정 Pod 조건의 확인 기준은 대상 Deployment `READY=1/1`이며 HPA가 존재하면 `MINPODS=1`, `MAXPODS=1`, `REPLICAS=1`입니다.

## 5. k6 실행 명령

프로젝트 루트에서 실행합니다. 실행 권한이 없다면 `bash monitoring/k6/run-job.sh` 형식을 그대로 사용합니다. 모든 k6 Job은 측정 도구 역할 라벨을 통해 worker4에 배치됩니다.

### Service A

```bash
bash monitoring/k6/run-job.sh \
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

### Service B

```bash
bash monitoring/k6/run-job.sh \
  --service b \
  --endpoint '/work?size_mb=20' \
  --normal-rate 5 \
  --spike-rate 10 \
  --recovery-rate 5 \
  --normal-seconds 60 \
  --spike-seconds 120 \
  --recovery-seconds 60 \
  --p95-limit-ms 2000 \
  --pre-vus 30 \
  --max-vus 60
```

### Service C

```bash
bash monitoring/k6/run-job.sh \
  --service c \
  --endpoint '/work?rows=100000' \
  --normal-rate 5 \
  --spike-rate 17 \
  --recovery-rate 5 \
  --normal-seconds 60 \
  --spike-seconds 120 \
  --recovery-seconds 60 \
  --p95-limit-ms 200 \
  --pre-vus 30 \
  --max-vus 100
```

각 명령을 같은 정책에서 3회 실행합니다. 파일명의 run ID와 터미널에 출력된 시작·종료 시각을 실험 기록에 남깁니다.

## 6. HPA 조건 준비와 실행

HPA 비교에서는 클러스터 담당자가 확정한 HPA를 적용한 뒤 `minReplicas`, `maxReplicas`, target utilization과 scale behavior를 기록합니다. 예를 들어 A의 기본 비교가 `1–5개`, CPU 목표 `60%`라면 다음과 같이 확인합니다.

```bash
sudo k3s kubectl get hpa service-a-hpa -n k8s-project
sudo k3s kubectl describe hpa service-a-hpa -n k8s-project
```

실행 전에는 현재 Pod가 1개이고 CPU가 안정된 상태인지 확인합니다. 이후 고정 Pod 실험과 **동일한 C1 명령**을 각각 3회 실행합니다. 부하를 높여 HPA를 억지로 확장시키면 동일 조건 비교가 아니므로, 별도의 확장 검증 실험으로 구분합니다.

HPA의 scale-down 안정화 때문에 다음 반복 전에 Pod가 바로 1개로 줄지 않을 수 있습니다. 임의로 Pod를 삭제하지 말고 HPA가 정상 상태로 복귀한 뒤 다음 반복을 시작합니다.

## 7. 실행 중·직후 확인

Grafana는 실험 시작 전 새로고침 주기를 5초로 설정하고, 실행 후에는 절대 시간 범위를 실험 전후 30초 정도까지 맞춰 캡처합니다.

필수 캡처:

1. `서비스 부하 및 Pod 모니터링`
   - 요청률, 평균·p95, 오류율
   - Pod CPU·메모리·실행 수
   - HPA current/desired replicas
   - Pod별 요청률, Pending Pod, CPU throttling
2. `Node 자원 및 스케줄링 용량`
   - Node CPU·메모리 사용량
   - allocatable, requests 합계, 남은 스케줄링 가능량
3. Service C는 `서비스 C DB 상세 모니터링`도 추가
   - 풀 사용·대기, DB 풀 대기 p95
   - 연산별 쿼리 p95, 오류 원인
   - 애플리케이션·PostgreSQL CPU

실행 직후 다음 명령으로 HPA와 실제 Pod 배치를 텍스트로도 남깁니다. 나중에 조회하면 scale-down 이후 상태만 보일 수 있으므로 즉시 확인해야 합니다.

```bash
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl top pods -n k8s-project
```

## 8. Pod별 요청 분산 확인

`Pod별 초당 처리 요청 수` 패널에서 확장 전 기존 Pod와 확장 후 새 Pod의 시계열을 비교합니다.

확인 이유는 HPA가 Pod 수만 늘렸더라도 실제 요청이 기존 Pod에만 남아 있다면 성능 개선을 확장 효과로 해석할 수 없기 때문입니다. 다음을 함께 확인합니다.

- 새 Pod가 `Ready`가 된 뒤 해당 Pod의 요청률이 0보다 커지는가
- 전체 요청률이 여러 Pod에 분산되는가
- 기존 Pod의 CPU와 throttling이 감소하는가
- Pending 상태나 Node 자원 부족으로 새 Pod가 늦게 준비되지는 않는가

## 9. `noConnectionReuse` 결정

주 정책 비교에는 k6 기본값인 연결 재사용을 유지하며 `noConnectionReuse`를 적용하지 않습니다.

이유:

- 실제 HTTP 클라이언트의 keep-alive 동작에 더 가깝습니다.
- 요청마다 TCP 연결을 새로 만들 때 생기는 handshake 비용이 p95에 섞이는 것을 방지합니다.
- 고정 Pod와 HPA 모두 같은 설정을 사용하므로 정책 간 비교 조건이 일치합니다.

다만 연결 재사용으로 새 Pod가 요청을 받지 못하는지 별도로 진단해야 한다면 `noConnectionReuse: true`인 보조 실험을 수행할 수 있습니다. 이 결과는 연결 비용이 달라지므로 주 성능 비교표에 섞지 않고 요청 분산 확인용으로만 기록합니다.

## 10. 결과 파일과 반복 기록

`run-job.sh`는 manager 저장소의 `monitoring/k6/results/`에 네 파일을 저장합니다.

```text
<run-id>.json      k6 측정 원본과 test_config
<run-id>.log       k6 실행 로그
<run-id>.meta.txt  부하 조건, 배치 Node, VU, 종료 코드와 판정값
<run-id>.summary.txt  급증 p95·오류율·dropped·최대 VU·엄격 판정
```

실행 종료 시 핵심 값과 `PASS`/`FAIL` 엄격 판정이 터미널에 출력됩니다. 엄격 판정은 급증 p95가 기준 미만이고 급증 오류율과 dropped iteration이 모두 0일 때만 `PASS`입니다. `dropped_iterations`는 k6 threshold에도 `count<1`로 설정되어 1건이라도 발생하면 종료 코드가 실패로 바뀝니다.

`.summary.txt`는 빠른 비교용이며 재현 자료를 공유할 때는 원본인 대응 `.json`과 실행 조건이 담긴 `.meta.txt`도 함께 전달합니다.

각 반복에서는 다음 표를 채웁니다.

| 정책 | 서비스 | 반복 | 급증 p95 | 오류율 | dropped | 최대 Pod 수 | 추가 OOM | run ID |
|---|---|---:|---:|---:|---:|---:|---|---|
| 고정 Pod/HPA | A/B/C | 1–3 |  |  |  |  |  |  |

## 11. 실험 종료와 복구

실험이 끝나면 백업 파일과 현재 설정을 비교하고 클러스터 담당자가 정한 운영 상태로 복구합니다. 특히 HPA가 고정 Pod 실험을 위해 `maxReplicas=1`로 남아 있지 않은지 확인합니다.

```bash
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl get deployment -n k8s-project service-a service-b service-c
sudo k3s kubectl get pods -n k8s-project -o wide
```

저장소에는 인증정보, AWS access key, Grafana 비밀번호와 개인 토큰을 기록하지 않습니다.
