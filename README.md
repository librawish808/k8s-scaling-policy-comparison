# k8s-scaling-policy-comparison

CPU/메모리/DB 중심 서비스를 Kubernetes에서 함께 운영하며, 서비스 자원 특성에 따른 확장 정책의 성능과 자원 효율을 비교하는 프로젝트입니다.

## 디렉터리 구성

| 경로 | 내용 |
| --- | --- |
| `services/` | 서비스 A(CPU)·B(메모리)·C(DB) 소스와 Dockerfile |
| `helm/` | 서비스별 Helm 차트 |
| `nodeports/` | 외부 확인용 NodePort Service |
| `policies/hpa/` | CPU·메모리·DB 지표 HPA 정책 |
| `monitoring/` | k6 부하 스크립트, Prometheus 설정, Grafana 대시보드 |
| `experiments/` | 서비스별 실험 결과와 혼합 트래픽·메모리 HPA 실험 스크립트 ([목록](experiments/README.md)) |

## 실험 결과

[`experiments/README.md`](experiments/README.md)에 서비스별로 정리했습니다.

## 실행 방법

- 모니터링과 부하 테스트: [`monitoring/README.md`](monitoring/README.md)
- 수직 확장 실험: [`monitoring/VERTICAL_SCALING_GUIDE.md`](monitoring/VERTICAL_SCALING_GUIDE.md)
- 혼합 트래픽 검증: [`experiments/web-traffic/README.md`](experiments/web-traffic/README.md)
- 메모리 HPA 실험: [`experiments/memory-hpa/README.md`](experiments/memory-hpa/README.md)

## Grafana

AWS 공용 Grafana의 `서비스 부하 및 Pod 모니터링` 대시보드에서 결과를 확인합니다. 최종 부하는 외부 네트워크 지연을 제외하기 위해 클러스터 내부 worker Node의 Kubernetes k6 Job으로 생성합니다.

```text
http://15.135.164.99:30300/d/team09-load-monitoring/5f98f59
```

## 프로젝트 최종 제출 문서

| 구분 | 문서 |
|---|---|
| 사용자 매뉴얼 | [USER_MANUAL.md](docs/USER_MANUAL.md) |
| 시스템 설치 및 운영 매뉴얼 | [INSTALLATION_OPERATION_MANUAL.md](docs/INSTALLATION_OPERATION_MANUAL.md) |
| 전체 확장 정책 통합 실험 가이드 | [EXPERIMENT_GUIDE.md](experiments/EXPERIMENT_GUIDE.md) |
| 전체 실험 결과 | [실험 결과 목록](experiments/README.md) |
| 소스코드 | [프로젝트 저장소](https://github.com/librawish808/k8s-scaling-policy-comparison) |
