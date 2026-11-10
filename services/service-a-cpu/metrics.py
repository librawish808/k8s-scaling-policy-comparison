"""Prometheus 지표 정의.

/work 요청만 집계한다. /health, /metrics 요청은 집계하지 않는다.
이 파일은 서비스 B, C에서 복사해서 재사용한다. 바꾸면 세 서비스에 모두 반영하고 이력을 남긴다.
"""

from prometheus_client import Counter, Gauge, Histogram

# 목표 처리 시간(약 0.1초) 근처는 촘촘하게, 과부하 구간은 넓게.
# T가 정해지면 T가 이 경계 중 하나와 정확히 일치하도록 조정한다.
BUCKETS = (0.05, 0.075, 0.1, 0.125, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.75, 1, 1.5, 2, 3, 5, 10)

http_requests_total = Counter(
    "http_requests_total",
    "Total number of /work requests",
    ["path", "status"],
)

http_request_duration_seconds = Histogram(
    "http_request_duration_seconds",
    "/work request duration in seconds",
    ["path", "status"],
    buckets=BUCKETS,
)

http_requests_in_progress = Gauge(
    "http_requests_in_progress",
    "Number of /work requests currently being processed",
    ["path"],
)
