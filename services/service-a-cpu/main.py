import hashlib
import socket
import time

from fastapi import FastAPI, HTTPException, Query, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

import metrics

app = FastAPI()

SERVICE_NAME = "service-a-cpu"
DEFAULT_ITERATIONS = 100_000  # 로컬에서 약 100ms에 맞춰 추후 보정
MAX_ITERATIONS = 1_000_000  # 기본값의 10배. 선형성 확인 목적이므로 그 이상은 허용하지 않음 (약 0.5~1초 상한)


def _compute_hash(iterations: int) -> str:
    """작은 데이터를 해시 N회 반복. 같은 입력이면 항상 같은 결과."""
    digest = hashlib.sha256(SERVICE_NAME.encode()).digest()
    for _ in range(iterations - 1):
        digest = hashlib.sha256(digest).digest()
    return digest.hex()


@app.get("/health")
async def health():
    """프로세스가 살아 있으면 즉시 정상 응답한다. 계산이나 DB 조회를 하지 않는다."""
    return {"status": "ok"}


@app.get("/metrics")
async def metrics_endpoint():
    """Prometheus가 수집할 지표를 노출한다."""
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/work")
def work(iterations: int = Query(default=DEFAULT_ITERATIONS)):
    """일반(동기) 함수. 스레드 풀에서 실행되어 이벤트 루프를 막지 않는다."""
    if iterations <= 0 or iterations > MAX_ITERATIONS:
        raise HTTPException(status_code=400, detail=f"iterations must be 1..{MAX_ITERATIONS}")

    metrics.http_requests_in_progress.labels(path="/work").inc()
    start = time.perf_counter()
    try:
        digest_hex = _compute_hash(iterations)
        status = "success"
    except Exception:
        status = "error"
        raise
    finally:
        elapsed = time.perf_counter() - start
        metrics.http_request_duration_seconds.labels(path="/work", status=status).observe(elapsed)
        metrics.http_requests_total.labels(path="/work", status=status).inc()
        metrics.http_requests_in_progress.labels(path="/work").dec()

    return {
        "service": SERVICE_NAME,
        "iterations": iterations,
        "hash": digest_hex[:16],
        "server_time_ms": round(elapsed * 1000, 3),
        "pod": socket.gethostname(),
    }
