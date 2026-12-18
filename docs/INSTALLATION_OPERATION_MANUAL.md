# 시스템 설치 및 운영 매뉴얼

## 1. 시스템 개요

본 시스템은 AWS EC2 기반의 분산 Kubernetes 환경에서
서비스 특성별 확장 정책을 비교하도록 구성하였다.

## 2. 시스템 구성 환경

| 구분 | 구성 요소 |
|---|---|
| Infrastructure | AWS EC2 |
| Container Orchestration | K3s |
| Container Runtime | containerd |
| 배포 관리 | Helm |
| Application | Service A, B, C |
| Database | PostgreSQL |
| Monitoring | Prometheus, Grafana |
| Custom Metrics | Prometheus Adapter |
| Load Testing | k6 |
| Source Management | GitHub |

## 3. 클러스터 구성

총 5개의 EC2 인스턴스로 클러스터를 구성한다.

| 노드 | 역할 |
|---|---|
| Manager | Control Plane 및 클러스터 관리 |
| Worker 1 | 애플리케이션 실행 |
| Worker 2 | 애플리케이션 실행 |
| Worker 3 | PostgreSQL 실행 |
| Worker 4 | 모니터링 및 k6 부하 생성 |

실험 환경의 AWS 리전은 ap-southeast-2이다.

노드 간 통신 환경과 접근 권한을 구성하고,
외부 접근은 필요한 사용자에게만 허용한다.

## 4. K3s 클러스터 설치

신규 클러스터를 구성하는 경우 다음 절차를 참고한다.
이미 구성된 프로젝트 클러스터에서는 재설치하지 않는다.

### 4.1 Manager Node

~~~bash
curl -sfL https://get.k3s.io | sh -
sudo k3s kubectl get nodes
sudo k3s --version
~~~

Worker 등록에 필요한 토큰은 Manager의
/var/lib/rancher/k3s/server/node-token에서 관리한다.

토큰은 외부에 공개하거나 GitHub에 저장하지 않는다.

### 4.2 Worker Node

각 Worker에서 Manager 주소와 등록 토큰을 이용해
K3s Agent를 설치한다.

~~~bash
curl -sfL https://get.k3s.io | \
  K3S_URL=https://MANAGER_PRIVATE_IP:6443 \
  K3S_TOKEN="$K3S_TOKEN" sh -
~~~

MANAGER_PRIVATE_IP와 K3S_TOKEN은 실제 환경에 맞게 설정한다.

재현성을 확보하려면 기존 실험 환경의 K3s 버전을 확인하여
가능한 동일 버전을 설치한다.

### 4.3 설치 상태 확인

~~~bash
sudo k3s kubectl get nodes -o wide
sudo k3s kubectl get pods -A
~~~

모든 노드의 Ready 상태와 시스템 Pod의 정상 동작 여부를 확인한다.

## 5. 프로젝트 소스코드 준비

~~~bash
git clone https://github.com/librawish808/k8s-scaling-policy-comparison.git
cd k8s-scaling-policy-comparison
~~~

비공개 저장소인 경우 권한이 있는 GitHub 계정을 사용한다.

## 6. Namespace 및 노드 배치 설정

~~~bash
sudo k3s kubectl create namespace k8s-project \
  --dry-run=client -o yaml | sudo k3s kubectl apply -f -

sudo k3s kubectl get nodes --show-labels
~~~

서비스 및 DB의 노드 배치 조건은
각 Helm Chart의 nodeSelector 설정을 확인하여 적용한다.

모니터링 노드에는 다음 역할 라벨을 설정한다.

~~~bash
sudo k3s kubectl label node WORKER4_NODE_NAME \
  node-role.kubernetes.io/monitoring=true --overwrite
~~~

WORKER4_NODE_NAME은 실제 노드 이름으로 변경한다.

## 7. 애플리케이션 배포

Helm 설치 후 다음 명령으로 클러스터 접근 상태를 확인한다.

~~~bash
helm version
sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml list -A
~~~

신규 배포 시에는 각 Helm Chart의 values.yaml과
템플릿을 검토하여 이미지, 자원 및 노드 배치 조건을 확인한다.

~~~bash
helm template service-a ./helm/service-a
helm template service-b ./helm/service-b
helm template service-c ./helm/service-c
~~~

신규 배포 예시는 다음과 같다.

~~~bash
sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml \
  upgrade --install service-a ./helm/service-a -n k8s-project

sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml \
  upgrade --install service-b ./helm/service-b -n k8s-project

sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml \
  upgrade --install service-c ./helm/service-c -n k8s-project
~~~

Service C는 PostgreSQL과 연동하여 동작한다.

기존 Helm Release가 있는 경우 해당 설정을 확인하고,
일반 Kubernetes Manifest와 Helm Chart를 중복 배포하지 않는다.

~~~bash
sudo k3s kubectl get deployment -n k8s-project
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl get svc -n k8s-project
~~~

## 8. 모니터링 시스템 설치

세부 설정은 monitoring/README.md를 참고한다.

### 8.1 Prometheus 및 Grafana

~~~bash
sudo helm repo add prometheus-community \
  https://prometheus-community.github.io/helm-charts

sudo helm repo update

sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml \
  upgrade --install monitoring-stack \
  prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace \
  -f monitoring/values.yaml
~~~

### 8.2 서비스 메트릭 수집 설정

~~~bash
sudo k3s kubectl apply -f monitoring/service-metrics.yaml
~~~

### 8.3 Prometheus Adapter

사용자 정의 메트릭 기반 HPA를 사용하기 위해
Prometheus Adapter를 구성한다.

설치 전 monitoring/prometheus-adapter-values.yaml의
Prometheus 연결 주소를 확인한다.

~~~bash
sudo helm --kubeconfig /etc/rancher/k3s/k3s.yaml \
  upgrade --install prometheus-adapter \
  prometheus-community/prometheus-adapter \
  -n monitoring \
  -f monitoring/prometheus-adapter-values.yaml
~~~

### 8.4 모니터링 상태 확인

~~~bash
sudo k3s kubectl get pods -n monitoring
sudo k3s kubectl get svc -n monitoring
sudo k3s kubectl get apiservice
sudo k3s kubectl top nodes
sudo k3s kubectl top pods -n k8s-project
~~~

## 9. Grafana 대시보드 설정

다음 JSON 파일을 Grafana에 Import한다.

- monitoring/grafana/dashboards/load-test-dashboard.json
- monitoring/grafana/dashboards/service-c-db-dashboard.json
- monitoring/grafana/dashboards/node-resource-dashboard.json

Prometheus 데이터 소스를 설정하고
서비스별 메트릭이 정상적으로 표시되는지 확인한다.

프로젝트의 Grafana NodePort는 30300이며,
승인된 접속 환경에서만 접근하도록 관리한다.

## 10. 확장 정책 운영

확장 정책 설정 파일은 policies/hpa/에 위치한다.

| 정책 | 설정 대상 |
|---|---|
| CPU 기반 HPA | Service A, B, C |
| 메모리 기반 HPA | Service B |
| DB 지표 기반 HPA | Service C |
| 수직 자원 조정 | CPU 및 메모리 requests/limits |

실험 목적에 맞는 정책만 선택하여 적용한다.
동일한 Deployment에 여러 HPA가 중복 적용되지 않도록 주의한다.

~~~bash
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl describe hpa -n k8s-project
~~~

수직 조정 및 CPU 재분배의 세부 절차는
experiments/EXPERIMENT_GUIDE.md를 참고한다.

## 11. 부하 실험 운영

Manager Node에서 monitoring/k6/run-job.sh를 실행한다.

k6 Job은 모니터링 역할이 지정된 Worker Node에 배치한다.

실험 전 다음 항목을 확인한다.

- 대상 서비스의 정상 동작
- CPU 및 메모리 할당량
- HPA 정책 및 Replica 수
- 노드의 가용 자원
- 기존 부하 실험의 종료 여부

실험 조건과 실행 방법은 사용자 매뉴얼 및
정책 비교 실험 가이드에 따라 수행한다.

## 12. 운영 상태 점검

~~~bash
sudo k3s kubectl get nodes
sudo k3s kubectl get pods -n k8s-project -o wide
sudo k3s kubectl get hpa -n k8s-project
sudo k3s kubectl top nodes
sudo k3s kubectl top pods -n k8s-project
sudo k3s kubectl get events -n k8s-project
~~~

## 13. 장애 대응

| 문제 | 확인 및 대응 방법 |
|---|---|
| Pod Pending | 노드 가용 자원 및 배치 조건 확인 |
| OOMKilled | 메모리 사용량, Limit 및 재시작 이력 확인 |
| CPU Throttling | CPU Limit과 실제 사용량 확인 |
| HPA 미동작 | 대상 메트릭, 임계값, API 상태 확인 |
| DB 연결 오류 | PostgreSQL 상태 및 연결 설정 확인 |
| Grafana 데이터 누락 | Prometheus 수집 상태 및 조회 시간 확인 |
| k6 오류 발생 | Job 로그 및 서비스 상태 확인 |

## 14. 백업 및 복구

실험 전 Deployment와 HPA의 설정을 백업한다.

~~~bash
mkdir -p ~/k8s-backup

sudo k3s kubectl get deployment -n k8s-project -o yaml \
  > ~/k8s-backup/deployments-backup.yaml

sudo k3s kubectl get hpa -n k8s-project -o yaml \
  > ~/k8s-backup/hpa-backup.yaml
~~~

백업 파일은 기존 설정 확인 및 복구의 참고자료로 활용한다.

PostgreSQL Pod 교체 시 데이터 손실 가능성이 있으므로
저장소 유형을 확인하고 필요한 데이터는 별도로 백업한다.

실험 종료 후 기존 자원 할당 및 HPA 운영 설정으로 복구한다.

## 15. 보안 및 운영 유의사항

- AWS 인증정보와 GitHub 토큰을 저장소에 저장하지 않는다.
- K3s Node 등록 토큰을 외부에 공개하지 않는다.
- Grafana 및 PostgreSQL 접근 권한을 제한한다.
- 공유 클러스터의 자원 변경은 팀원과 협의한다.
- 실험 시작 전 기존 설정을 백업한다.
- 실험 결과 원본과 실행 조건을 함께 보존한다.

## 16. 관련 문서

- [사용자 매뉴얼](USER_MANUAL.md)
- [모니터링 설치 안내](../monitoring/README.md)
- [정책 비교 실험 가이드](../experiments/EXPERIMENT_GUIDE.md)
- [수직 자원 조정 가이드](../experiments/EXPERIMENT_GUIDE.md)
- [K3s 공식 문서](https://docs.k3s.io/quick-start)
- [Kubernetes 공식 문서](https://kubernetes.io/docs/)
- [Prometheus 공식 문서](https://prometheus.io/docs/)
- [Grafana 공식 문서](https://grafana.com/docs/)
- [k6 공식 문서](https://grafana.com/docs/k6/)


## 전체 확장 정책 실험 및 결과

- [통합 실험 가이드](../experiments/EXPERIMENT_GUIDE.md)
- [서비스별 실험 결과](../experiments/README.md)
- [메모리 HPA 실험](../experiments/memory-hpa/README.md)
- [혼합 트래픽 검증](../experiments/web-traffic/README.md)
- [수직 자원 조정 및 재분배 결과](../experiments/vertical-scaling.md)

실험별 부하 조건 및 정책 설정은 통합 실험 가이드와
해당 실험의 상세 기록을 기준으로 확인한다.
수직 자원 조정 조건과 고부하·혼합 트래픽 조건은 구분한다.
