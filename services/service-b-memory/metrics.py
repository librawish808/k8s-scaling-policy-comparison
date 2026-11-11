"""Prometheus 지표 정의.

/work 요청만 집계한다. /health, /metrics 요청은 집계하지 않는다.
이 파일은 서비스 B, C에서 복사해서 재사용한다. 바꾸면 세 서비스에 모두 반영하고 이력을 남긴다.
"""

import os

from prometheus_client import Counter, Gauge, Histogram

# 기본 구간: 서비스 A의 목표 처리 시간(약 0.1초) 근처는 촘촘하게, 과부하 구간은 넓게.
DEFAULT_BUCKETS = (0.05, 0.075, 0.1, 0.125, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.75, 1, 1.5, 2, 3, 5, 10)


def _load_buckets() -> tuple:
    """환경변수 HISTOGRAM_BUCKETS(쉼표로 구분한 초 단위 숫자)가 있으면 그 값을, 없으면 기본 구간을 쓴다.

    요청 처리 시간이 서비스마다 다르므로(A 약 0.1초, B 약 1.02초) 구간을 서비스별로 바꿀 수 있게 한다.
    이 파일은 세 서비스에서 동일하게 유지하고, 서비스별 값은 Dockerfile의 ENV나 배포 설정에서 준다.
    잘못된 값이면 서버 시작 때 바로 실패시킨다 (조용히 틀린 구간으로 도는 것을 막기 위함).
    """
    raw = os.environ.get("HISTOGRAM_BUCKETS", "").strip()
    if not raw:
        return DEFAULT_BUCKETS
    buckets = tuple(float(x) for x in raw.split(","))
    if any(b <= 0 for b in buckets) or list(buckets) != sorted(set(buckets)):
        raise ValueError("HISTOGRAM_BUCKETS must be strictly increasing positive numbers (seconds)")
    return buckets


# T(SLO 기준 시간)는 이 경계 중 하나와 정확히 일치해야 한다 (유효 요청 = 성공이면서 T 이하).
BUCKETS = _load_buckets()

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
