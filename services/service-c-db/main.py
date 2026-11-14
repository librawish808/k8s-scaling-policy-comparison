import socket
import time
from contextlib import asynccontextmanager

import psycopg
from fastapi import FastAPI, HTTPException, Query, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from psycopg_pool import PoolTimeout, TooManyRequests

import db_metrics
import dbpool
import metrics
import workload


@asynccontextmanager
async def lifespan(app: FastAPI):
    # 설정이 잘못되면 여기서 바로 실패한다. DB가 아직 준비되지 않은 것은 실패가 아니다.
    app.state.pool = dbpool.create_pool()
    try:
        yield
    finally:
        app.state.pool.close()


app = FastAPI(lifespan=lifespan)


@app.get("/health")
async def health():
    """프로세스가 살아 있으면 즉시 정상 응답한다. 계산이나 DB 조회를 하지 않는다."""
    return {"status": "ok"}


@app.get("/metrics")
async def metrics_endpoint():
    """Prometheus가 수집할 지표를 노출한다."""
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/work")
def work(rows: int = Query(default=workload.DEFAULT_ROWS)):
    """일반(동기) 함수. 스레드 풀에서 실행된다. DB를 기다리는 동안 GIL을 놓는다.

    한 트랜잭션에서 읽기 1회 + 쓰기 1회를 한다 (workload.run). rows는 읽기 범위, 즉 일의 양이다.
    DB 쪽 사정(풀 대기 시간 초과, 대기열 가득 참, 연결 실패, 표 없음)으로 못 하면 503을 돌려준다.
    이 503도 요청 실패이므로 지표에서는 status="error"로 센다 (성공률 계산).
    """
    if rows <= 0 or rows > workload.MAX_ROWS:
        raise HTTPException(status_code=400, detail=f"rows must be 1..{workload.MAX_ROWS}")

    pool = app.state.pool

    metrics.http_requests_in_progress.labels(path="/work").inc()
    start = time.perf_counter()
    try:
        digest = workload.run(pool, rows)
        status = "success"
    except PoolTimeout as exc:
        status = "error"
        db_metrics.errors_total.labels(reason="pool_timeout").inc()
        raise HTTPException(status_code=503, detail="db pool wait timeout") from exc
    except TooManyRequests as exc:
        status = "error"
        db_metrics.errors_total.labels(reason="pool_queue_full").inc()
        raise HTTPException(status_code=503, detail="db pool queue full") from exc
    except psycopg.errors.UndefinedTable as exc:
        # DB는 떠 있는데 init.sql이 적용되지 않은 경우. 앱의 버그가 아니라 배포 문제다.
        status = "error"
        db_metrics.errors_total.labels(reason="not_initialized").inc()
        raise HTTPException(status_code=503, detail="db not initialized") from exc
    except psycopg.OperationalError as exc:
        status = "error"
        db_metrics.errors_total.labels(reason="connection").inc()
        raise HTTPException(status_code=503, detail="db unavailable") from exc
    except Exception:
        status = "error"
        db_metrics.errors_total.labels(reason="other").inc()
        raise
    finally:
        elapsed = time.perf_counter() - start
        metrics.http_request_duration_seconds.labels(path="/work", status=status).observe(elapsed)
        metrics.http_requests_total.labels(path="/work", status=status).inc()
        metrics.http_requests_in_progress.labels(path="/work").dec()

    return {
        "service": workload.SERVICE_NAME,
        "rows": rows,
        "hash": digest,
        "server_time_ms": round(elapsed * 1000, 3),
        "pod": socket.gethostname(),
    }
