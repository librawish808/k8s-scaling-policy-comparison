# k8s-scaling-policy-comparison

CPU/메모리/DB 중심 서비스를 Kubernetes에서 함께 운영하며, 서비스 자원 특성에 따른 확장 정책의 성능과 자원 효율을 비교하는 프로젝트입니다.

## 모니터링 및 부하 테스트

- k6 정상 → 급증 → 복귀 부하 시나리오
- Prometheus 애플리케이션 및 Kubernetes 지표 수집
- Grafana 서비스 성능 및 Pod 자원 모니터링

실행 방법과 지표 설명은 [`monitoring/README.md`](monitoring/README.md)를 참고 부탁드립니다.

Tailscale 연결 후 공용 Grafana의 `서비스 부하 및 Pod 모니터링` 대시보드에서 결과를 확인할 수 있습니다.

```text
http://100.122.38.87:30300/d/team09-load-monitoring/5f98f59
```
