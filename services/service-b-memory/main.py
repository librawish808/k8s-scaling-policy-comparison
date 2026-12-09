import hashlib
import os
import socket
import threading
import time

from fastapi import FastAPI, HTTPException, Query, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, generate_latest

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

# 메모리 예산 (0.3.0에서 추가).
# 메모리는 CPU와 달리 한도를 넘으면 느려지는 대신 컨테이너가 즉시 종료된다(OOMKilled).
# 예산이 없으면 스레드 풀(약 40개)만큼 동시에 할당해 40 x 20MB = 800MB까지 쓸 수 있어
# 512Mi 한도를 넘는다. 처리가 잠깐 밀리면(매분 초반의 CPU steal 등) 바로 OOM이 나고,
# 진행 중 요청이 모두 실패하며, 재시작 동안 메모리 지표가 끊겨 HPA도 늦어진다
# (개인 클러스터 측정 2026-12-04, 12-09).
# 그래서 요청 처리에 쓸 수 있는 메모리를 WORK_MEMORY_BUDGET_MB로 제한한다.
# 예산이 모자라면 메모리를 잡지 않은 채 기다리고, WORK_WAIT_TIMEOUT_SECONDS를 넘으면 503을 준다.
# 서비스 C가 DB 연결 풀에서 기다리다 POOL_TIMEOUT_SECONDS(5초)를 넘으면 503을 주는 것과 같은 방식이다.
# 기본 400MB = 20MB 요청 20개. 기본 메모리 약 40MiB + 20 x 20.5MiB ≈ 450MiB로 512Mi 안에 든다.
# Pod 메모리 한도를 바꾸면 이 값도 비례해서 바꾼다. 0이면 예산 없음(0.2.0과 같은 동작).
WORK_MEMORY_BUDGET_MB = int(os.environ.get("WORK_MEMORY_BUDGET_MB", "400"))
WORK_WAIT_TIMEOUT_SECONDS = float(os.environ.get("WORK_WAIT_TIMEOUT_SECONDS", "5"))
if WORK_MEMORY_BUDGET_MB < 0 or (0 < WORK_MEMORY_BUDGET_MB < MAX_SIZE_MB):
    # 예산이 MAX_SIZE_MB보다 작으면 큰 요청은 영원히 자리를 못 얻으므로 시작 때 막는다.
    raise ValueError(f"WORK_MEMORY_BUDGET_MB must be 0 or >= {MAX_SIZE_MB}")
if WORK_WAIT_TIMEOUT_SECONDS <= 0:
    raise ValueError("WORK_WAIT_TIMEOUT_SECONDS must be positive")

# 서비스 B 전용 지표. metrics.py는 세 서비스가 같아야 하므로 여기에 둔다(C의 db_ 지표와 같은 방식).
work_memory_reserved_mb = Gauge(
    "work_memory_reserved_mb",
    "MB of the memory budget currently held by /work requests",
)
work_memory_budget_mb = Gauge(
    "work_memory_budget_mb",
    "Configured /work memory budget in MB (0 = no budget)",
)
work_waiting_requests = Gauge(
    "work_waiting_requests",
    "Number of /work requests waiting for the memory budget",
)
work_rejected_total = Counter(
    "work_rejected_total",
    "Number of /work requests rejected with 503 after waiting for the memory budget",
)
work_memory_budget_mb.set(WORK_MEMORY_BUDGET_MB)

_budget_lock = threading.Condition()
_reserved_mb = 0


def _reserve(size_mb: int) -> bool:
    """예산에서 size_mb를 잡는다. 제한 시간 안에 못 잡으면 False.

    순서를 보장하지 않는다(먼저 온 요청이 먼저 잡는다는 보장 없음).
    실험에서는 모든 요청의 크기가 같아(20MB) 큰 요청이 계속 밀리는 일은 없다.
    """
    global _reserved_mb
    if WORK_MEMORY_BUDGET_MB == 0:
        return True
    with _budget_lock:
        if _reserved_mb + size_mb <= WORK_MEMORY_BUDGET_MB:
            _reserved_mb += size_mb
            work_memory_reserved_mb.set(_reserved_mb)
            return True
        work_waiting_requests.inc()
        try:
            ok = _budget_lock.wait_for(
                lambda: _reserved_mb + size_mb <= WORK_MEMORY_BUDGET_MB,
                timeout=WORK_WAIT_TIMEOUT_SECONDS,
            )
        finally:
            work_waiting_requests.dec()
        if not ok:
            return False
        _reserved_mb += size_mb
        work_memory_reserved_mb.set(_reserved_mb)
        return True


def _release(size_mb: int) -> None:
    global _reserved_mb
    if WORK_MEMORY_BUDGET_MB == 0:
        return
    with _budget_lock:
        _reserved_mb -= size_mb
        work_memory_reserved_mb.set(_reserved_mb)
        _budget_lock.notify_all()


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
    # 기다린 시간도 사용자가 겪는 응답 시간이므로 측정은 예산을 기다리기 전부터 시작한다.
    start = time.perf_counter()
    reserved = False
    buf = None
    try:
        reserved = _reserve(size_mb)
        if not reserved:
            work_rejected_total.inc()
            # 503도 요청 실패이므로 지표에서는 status="error"로 센다 (C와 같음).
            raise HTTPException(status_code=503, detail="memory budget wait timeout")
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
        if reserved:
            _release(size_mb)  # 메모리를 실제로 놓은 뒤에 예산을 돌려준다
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
