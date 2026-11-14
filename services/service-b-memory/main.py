import hashlib
import os
import socket
import time

from fastapi import FastAPI, HTTPException, Query, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

import metrics

app = FastAPI()

SERVICE_NAME = "service-b-memory"
DEFAULT_SIZE_MB = 20  # 임시값, 클러스터 노드(4GB) 기준 예비 실험에서 재보정
# 상한 근거 (컨테이너 CPU 1코어 측정): 채우기(memset)는 GIL을 잡고 약 1ms/MB가 걸려
# 그동안 /health도 못 받는다. size 20은 동시 5개에서도 /health p99 약 2ms지만,
# size 50은 동시 5개에서 p50 약 50ms, size 100은 동시 5개에서 p50 약 200ms로 밀린다.
# 상한을 100으로 두면 채우기 시간(약 100ms)이 hold(100ms)를 넘지 않는다.
MAX_SIZE_MB = 100
# 보유 시간(처리 시간)과 메모리 사용량(size_mb)은 독립 변수로 분리한다.
# 단, 채우기 시간은 size_mb에 비례하므로 완전한 분리는 아니고 size가 클수록 약해진다.
# 통제 변수이므로 쿼리로 받지 않고 환경변수로만 바꿀 수 있게 한다 (기본 1000ms).
# 기본값 근거: Pod의 메모리는 약 50MB + size_mb x (동시에 처리 중인 요청 수)이고,
# 동시 처리 수는 초당 요청 수 x 처리 시간이다. hold가 100ms이면 5~15 req/s에서 동시 처리가
# 1~2개뿐이라 메모리가 거의 변하지 않아 메모리 기반 확장 정책을 비교할 수 없다.
# 1000ms로 늘리면 동시 처리 수가 요청률에 거의 비례해 메모리 신호가 생긴다.
# 대신 요청 처리 시간이 서비스 A(약 100ms)보다 길어진다. 임시값이며 예비 실험에서 재보정.
HOLD_MS = int(os.environ.get("HOLD_MS", "1000"))


def _allocate_and_fill(size_mb: int) -> bytearray:
    """지정한 크기(MB)를 실제로 할당한다.

    bytearray(n)는 생성할 때 CPython이 n바이트 전체를 memset(0)으로 직접 쓰므로
    모든 페이지가 즉시 물리 메모리로 확보된다 (리눅스에서 측정: 200MB 요청 → RSS +200MB).
    반대로 bytes(n)는 calloc을 써서 페이지를 처음 쓸 때까지 확보하지 않으므로
    (같은 측정에서 RSS +0MB) 절대 bytes로 바꾸면 안 된다.
    앞뒤에 서비스 이름과 크기만 적는 것은 응답 검증용일 뿐 메모리 확보와는 무관하다.
    size에 비례해 느려지는 Python 반복문은 넣지 않는다 (B3: 크기와 처리 시간을 분리).
    memset 시간은 size에 비례한다 (측정: 약 0.8ms/MB, 20MB ≈ 17ms, 200MB ≈ 160ms).
    """
    size_bytes = size_mb * 1024 * 1024
    buf = bytearray(size_bytes)
    header = SERVICE_NAME.encode()
    buf[: len(header)] = header
    footer = str(size_mb).encode()
    buf[-len(footer) :] = footer
    return buf


@app.get("/health")
async def health():
    """프로세스가 살아 있으면 즉시 정상 응답한다. 계산이나 DB 조회를 하지 않는다."""
    return {"status": "ok"}


@app.get("/metrics")
async def metrics_endpoint():
    """Prometheus가 수집할 지표를 노출한다."""
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/work")
def work(size_mb: int = Query(default=DEFAULT_SIZE_MB)):
    """일반(동기) 함수. 계산은 하지 않고 메모리만 할당·보유·해제한다."""
    if size_mb <= 0 or size_mb > MAX_SIZE_MB:
        raise HTTPException(status_code=400, detail=f"size_mb must be 1..{MAX_SIZE_MB}")

    metrics.http_requests_in_progress.labels(path="/work").inc()
    start = time.perf_counter()
    try:
        buf = _allocate_and_fill(size_mb)
        # 검증은 고정 크기 샘플(앞/뒤 일부)만 해싱한다. 버퍼 전체를 해싱하면
        # 그 자체가 size에 비례하는 비용이 되어 B3(크기·시간 분리)가 깨진다.
        sample = bytes(buf[:64]) + bytes(buf[-64:])
        digest_hex = hashlib.sha256(sample).hexdigest()
        time.sleep(HOLD_MS / 1000)  # 메모리를 들고 있는 시간. 계산이 아니므로 GIL을 풀어준다.
        status = "success"
    except Exception:
        status = "error"
        raise
    finally:
        buf = None  # 참조를 끊어 바로 해제되게 함 (순환 참조가 없어 즉시 회수됨)
        elapsed = time.perf_counter() - start
        metrics.http_request_duration_seconds.labels(path="/work", status=status).observe(elapsed)
        metrics.http_requests_total.labels(path="/work", status=status).inc()
        metrics.http_requests_in_progress.labels(path="/work").dec()

    return {
        "service": SERVICE_NAME,
        "size_mb": size_mb,
        "hash": digest_hex[:16],
        "server_time_ms": round(elapsed * 1000, 3),
        "pod": socket.gethostname(),
    }
