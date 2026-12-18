# 실험 결과

서비스별 결과는 서비스 폴더에, 세 서비스를 함께 다루는 실험은 별도 폴더에 있습니다.

| 경로 | 내용 |
| --- | --- |
| [`service-a/`](service-a/README.md) | A(CPU): 수직 CPU 확대, 지연 원인 조사 |
| [`service-b/`](service-b/README.md) | B(메모리): 수직 메모리 확대, 메모리 HPA |
| [`service-c/`](service-c/README.md) | C(DB): APP·DB CPU 수직 조정과 재분배, 분석 |
| [`web-traffic/`](web-traffic/README.md) | 혼합 트래픽 검증: 스크립트, 결과([RESULTS](web-traffic/RESULTS.md)) |
| [`memory-hpa/`](memory-hpa/README.md) | 메모리 HPA 실행 스크립트(결과는 `service-b/memory-hpa/`) |
| [`vertical-scaling.md`](vertical-scaling.md) | 수직 조정 5개 조건 전체 비교([PDF](vertical-scaling-report.pdf)) |
| [`preliminary-2026-11-30.md`](preliminary-2026-11-30.md) | 개인 클러스터 보조 실험 |
