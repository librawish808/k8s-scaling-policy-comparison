"""DB 지표 (db_ 접두사).

공통 metrics.py(http_ 지표 3종)는 A, B, C에서 같은 파일이라 건드리지 않고, 서비스 C 전용 지표는
이 파일에 따로 둔다. /work 요청만 영향을 주고 /health, /metrics는 DB를 쓰지 않으므로 집계되지 않는다.

지표
  db_pool_connections_in_use     (게이지)    요청이 지금 붙잡고 있는 연결 수
  db_pool_waiting_requests       (게이지)    풀에서 연결을 기다리는 요청 수
  db_pool_wait_seconds           (히스토그램) 풀에서 연결을 얻기까지 기다린 시간 (제한 시간 초과로
                                             실패한 요청도 기다린 시간을 기록한다)
  db_query_duration_seconds      (히스토그램) 쿼리 시간. 라벨 operation = read | write | commit
                                             (commit은 쓰기 내용을 디스크에 확정하는 시간)
  db_errors_total                (카운터)    DB 때문에 실패한 요청 수. 라벨 reason = pool_timeout |
                                             pool_queue_full | connection | not_initialized | other

게이지 2개는 풀의 통계(get_stats)를 읽지 않고 요청 처리 코드에서 직접 센다. 풀 통계는 DB 장애 때
부정확했다 (검증 결과):
  - pool_size는 다시 연결을 만드는 중인 연결도 포함해서, 연결이 끊겨도 줄지 않고
    pool_size - pool_available(=사용 중으로 계산)이 실제와 달라진다.
  - requests_waiting에는 제한 시간이 지나 이미 실패한 요청이 남아 있을 수 있다.
  - 풀은 연결이 실제로 쓰이기 전에는 DB가 죽은 것을 알지 못한다 (한참 동안 풀 통계가 정상으로 보임).
그래서 "풀이 열어 둔 연결 수" 게이지는 두지 않는다. DB 장애는 풀 게이지가 아니라
db_errors_total(connection, pool_timeout)과 http_requests_total{status="error"}로 본다.

환경변수
  DB_HISTOGRAM_BUCKETS   히스토그램 구간 (쉼표로 구분한 초 단위 숫자). 기본값은 아래 DEFAULT_BUCKETS.
                         http_ 지표의 HISTOGRAM_BUCKETS와 따로 둔다 (DB 시간은 ms 단위라 요청 시간과
                         스케일이 다르다). 잘못된 값이면 서버 시작 때 실패한다.
"""

import os
import time
from contextlib import contextmanager

from prometheus_client import Counter, Gauge, Histogram

DEFAULT_BUCKETS = (0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10)
OPERATIONS = ("read", "write", "commit")
ERROR_REASONS = ("pool_timeout", "pool_queue_full", "connection", "not_initialized", "other")


def _load_buckets() -> tuple:
    raw = os.environ.get("DB_HISTOGRAM_BUCKETS", "").strip()
    if not raw:
        return DEFAULT_BUCKETS
    buckets = tuple(float(x) for x in raw.split(","))
    if any(b <= 0 for b in buckets) or list(buckets) != sorted(set(buckets)):
        raise ValueError("DB_HISTOGRAM_BUCKETS must be strictly increasing positive numbers (seconds)")
    return buckets


BUCKETS = _load_buckets()

pool_connections_in_use = Gauge("db_pool_connections_in_use", "DB pool connections currently held by requests")

pool_waiting_requests = Gauge("db_pool_waiting_requests", "Requests currently waiting for a DB pool connection")

pool_wait_seconds = Histogram(
    "db_pool_wait_seconds",
    "Time spent waiting for a DB pool connection (includes waits that ended in a timeout)",
    buckets=BUCKETS,
)

query_duration_seconds = Histogram(
    "db_query_duration_seconds",
    "DB statement duration in seconds",
    ["operation"],
    buckets=BUCKETS,
)

errors_total = Counter(
    "db_errors_total",
    "Number of /work requests that failed because of the database",
    ["reason"],
)

# 값이 0인 채로도 처음부터 보이게 한다 (요청이 아직 없을 때 지표가 아예 없으면 알림·그래프가 끊김).
for _op in OPERATIONS:
    query_duration_seconds.labels(operation=_op)
for _reason in ERROR_REASONS:
    errors_total.labels(reason=_reason)


@contextmanager
def tracked(gauge):
    """with 블록이 실행되는 동안 게이지를 1 올려 둔다. 예외가 나도 반드시 내린다."""
    gauge.inc()
    try:
        yield
    finally:
        gauge.dec()


@contextmanager
def timed_query(operation: str):
    """with 블록의 실행 시간을 db_query_duration_seconds에 기록한다. 예외가 나도 기록한다."""
    start = time.perf_counter()
    try:
        yield
    finally:
        query_duration_seconds.labels(operation=operation).observe(time.perf_counter() - start)
