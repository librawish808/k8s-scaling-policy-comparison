# 서비스 B (메모리)

| 자료 | 내용 |
| --- | --- |
| [`vertical-scaling/memory-scale-up/`](vertical-scaling/memory-scale-up/) | 메모리 512Mi → 1Gi, 3회 |
| [`memory-hpa/RESULTS.md`](memory-hpa/RESULTS.md) | 메모리 HPA 35%와 CPU HPA 60%, 고정 Pod 비교(팀 클러스터). [PDF](memory-hpa/memory-hpa-results.pdf), [캡처](memory-hpa/figures/) |
| [`memory-hpa/preliminary/`](memory-hpa/preliminary/) | 목표값을 정한 개인 클러스터 예비 실험의 k6 결과와 HPA 설정 |
| [`vertical-memory-with-hpa-log.pdf`](vertical-memory-with-hpa-log.pdf) | 768Mi 수직 조정과 메모리 HPA 결합 실험 기록 |
| [혼합 트래픽](../web-traffic/RESULTS.md) | W3: 메모리 중심 부하 |
