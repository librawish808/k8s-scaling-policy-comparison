"""/work가 DB에서 하는 일.

한 요청은 풀에서 연결 하나를 빌려 **한 트랜잭션**에서 다음을 순서대로 한다 (설계 결정 D1).
  1. 읽기: items 표의 id 1..rows 범위를 집계한다 (기본 키 인덱스 범위 스캔).
  2. 쓰기: counters 표의 행 하나를 1 증가시킨다 (D6: 요청마다 서로 다른 행을 고른다).
모든 요청이 같은 종류의 일을 하고 입력값 rows만 일의 양을 정한다 ("요청당 일의 양 고정").

읽는 표(items)와 쓰는 표(counters)는 분리되어 있어서, 갱신이 읽기 결과에 영향을 주지 않는다.
그래서 같은 rows면 항상 같은 결과가 나온다.

환경변수 (통제 변수. 기본값은 개발 PC 기준 임시값이며 예비 실험에서 확정한다)
  WORK_DEFAULT_ROWS   rows를 생략했을 때 쓰는 값. 기본 100000
  WORK_MAX_ROWS       rows 상한. 이보다 크면 400. 기본 1000000 (기본값의 10배, 서비스 A와 같은 방식이고
                      items 표 크기와도 같다)

기본값 근거 (개발 PC에서 같은 부하로 앱과 DB의 CPU를 재서 비교한 결과, CPU 1코어 제한 앱 컨테이너):
  앱의 요청당 CPU는 rows와 무관하게 약 2~3ms로 일정하고 DB는 rows에 비례해 커진다.
  rows=10000이면 DB 1.3ms < 앱 2.4ms라 "DB 중심"이 아니고 앱이 먼저 CPU 한계에 닿는다.
  rows=100000이면 DB 약 11ms로 앱의 약 6배, 1000000이면 약 33배다.
  비율의 모양은 하드웨어가 달라도 비슷하겠지만 정확한 값은 예비 실험(클러스터)에서 확정한다.
"""

import hashlib
import os
import random
import time

from psycopg_pool import PoolTimeout, TooManyRequests

import db_metrics

SERVICE_NAME = "service-c-db"

# db/init.sql의 표 크기와 같아야 한다. init.sql을 바꾸면 여기도 바꾼다.
ITEMS_ROWS = 1_000_000
COUNTER_ROWS = 1_000

_READ_SQL = "SELECT count(*), sum(value) FROM items WHERE id BETWEEN 1 AND %s"
_WRITE_SQL = "UPDATE counters SET hits = hits + 1 WHERE id = %s"


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name, "").strip()
    try:
        return int(raw) if raw else default
    except ValueError:
        raise RuntimeError(f"environment variable {name} must be an integer, got {raw!r}") from None


def _load_limits() -> tuple[int, int]:
    default_rows = _env_int("WORK_DEFAULT_ROWS", 100_000)
    max_rows = _env_int("WORK_MAX_ROWS", 1_000_000)
    if default_rows < 1:
        raise RuntimeError(f"WORK_DEFAULT_ROWS must be >= 1, got {default_rows}")
    if max_rows < default_rows:
        raise RuntimeError(f"WORK_MAX_ROWS ({max_rows}) must be >= WORK_DEFAULT_ROWS ({default_rows})")
    if max_rows > ITEMS_ROWS:
        raise RuntimeError(f"WORK_MAX_ROWS ({max_rows}) must be <= the items table size ({ITEMS_ROWS})")
    return default_rows, max_rows


DEFAULT_ROWS, MAX_ROWS = _load_limits()


def run(pool, rows: int) -> str:
    """rows 크기의 일을 한 트랜잭션으로 수행하고 결과 요약(해시 앞 16자)을 돌려준다.

    pool.connection()은 컨텍스트 매니저다. 블록이 정상 종료되면 커밋하고, 예외가 나면
    롤백한 뒤 어느 쪽이든 연결을 풀로 반환한다 (연결 누수 없음).
    """
    counter_id = random.randint(1, COUNTER_ROWS)
    wait_start = time.perf_counter()
    db_metrics.pool_waiting_requests.inc()
    waiting = True
    try:
        with pool.connection() as conn:
            # 여기까지 걸린 시간이 풀 대기 시간이다 (연결을 얻은 순간).
            db_metrics.pool_waiting_requests.dec()
            waiting = False
            db_metrics.pool_wait_seconds.observe(time.perf_counter() - wait_start)
            with db_metrics.tracked(db_metrics.pool_connections_in_use):
                with db_metrics.timed_query("read"):
                    count, total = conn.execute(_READ_SQL, (rows,)).fetchone()
                with db_metrics.timed_query("write"):
                    conn.execute(_WRITE_SQL, (counter_id,))
                # 커밋을 직접 해서 시간을 따로 잰다. 블록이 끝날 때 컨텍스트 매니저는 이미 확정된
                # 트랜잭션을 다시 커밋하지 않는다. 예외가 나면 커밋하지 않고 롤백한다.
                with db_metrics.timed_query("commit"):
                    conn.commit()
    except (PoolTimeout, TooManyRequests):
        # 연결을 못 얻고 실패해도 기다린 시간은 기록한다 (빼면 대기 시간 분포의 꼬리가 사라진다).
        db_metrics.pool_wait_seconds.observe(time.perf_counter() - wait_start)
        raise
    finally:
        if waiting:  # 연결을 얻기 전에 실패한 경우에도 대기 중 수가 남지 않게 한다
            db_metrics.pool_waiting_requests.dec()
    summary = f"{SERVICE_NAME}:{rows}:{count}:{total}"
    return hashlib.sha256(summary.encode()).hexdigest()[:16]
