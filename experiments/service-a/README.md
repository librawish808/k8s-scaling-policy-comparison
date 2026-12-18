# 서비스 A (CPU)

| 자료 | 내용 |
| --- | --- |
| [`vertical-scaling/cpu-scale-up/`](vertical-scaling/cpu-scale-up/) | CPU 500m → 1000m, 3회 |
| [`throttling-investigation.md`](throttling-investigation.md) | 팀 클러스터 꼬리 지연 원인 조사(스로틀링, 물리 서버, Prometheus 배치) |
| [메모리 HPA 확인](../service-b/memory-hpa/RESULTS.md) | A에는 메모리 HPA가 반응하지 않음(4.4절) |
| [혼합 트래픽](../web-traffic/RESULTS.md) | W2: A 최소 Pod 1개와 3개 비교 |
