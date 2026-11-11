"""DB 연결 풀 설정.

접속 정보는 환경변수로만 받는다. 이미지에 비밀번호나 접속 정보를 넣지 않는다 (공통 규칙).
풀 크기와 대기 제한 시간은 통제 변수이므로 쿼리로 받지 않고 환경변수로만 바꾼다.
아래 기본값은 개발 PC 기준 임시값이며 예비 실험(클러스터)에서 확정한다.

환경변수
  DB_HOST, DB_NAME, DB_USER        필수. 없으면 서버 시작 때 바로 실패한다 (잘못된 곳에 조용히
                                   연결하는 것을 막기 위함).
  DB_PORT                          기본 5432
  DB_PASSWORD                      선택. 없으면 비밀번호 없이 접속 (로컬 개발용). 클러스터에서는
                                   쿠버네티스 Secret으로 준다.
  DB_CONNECT_TIMEOUT_SECONDS       연결 한 번 시도의 제한 시간. 기본 3
  POOL_SIZE                        풀 크기. 최소=최대로 고정해 연결 생성·해제 변동을 없앤다. 기본 5
  POOL_TIMEOUT_SECONDS             풀에서 연결을 기다리는 제한 시간. 넘으면 503. 기본 5
  POOL_MAX_WAITING                 풀 대기열 길이 제한. 0이면 제한 없음(시간 제한만 적용). 기본 0
"""

import os

from psycopg_pool import ConnectionPool


def _required(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise RuntimeError(f"environment variable {name} is required")
    return value


def _int(name: str, default: int, minimum: int) -> int:
    raw = os.environ.get(name, "").strip()
    try:
        value = int(raw) if raw else default
    except ValueError:
        raise RuntimeError(f"environment variable {name} must be an integer, got {raw!r}") from None
    if value < minimum:
        raise RuntimeError(f"environment variable {name} must be >= {minimum}, got {value}")
    return value


def _positive_float(name: str, default: float) -> float:
    raw = os.environ.get(name, "").strip()
    try:
        value = float(raw) if raw else default
    except ValueError:
        raise RuntimeError(f"environment variable {name} must be a number, got {raw!r}") from None
    if value <= 0:
        raise RuntimeError(f"environment variable {name} must be > 0, got {value}")
    return value


def create_pool() -> ConnectionPool:
    """풀을 만들고 백그라운드에서 연결을 채우기 시작한다. DB가 아직 없어도 기다리지 않고 돌려준다.

    open(wait=False): DB가 준비되기 전에 앱이 떠도 죽지 않는다. 연결은 풀이 백그라운드에서
    재시도하며 만든다. 그동안 /work는 대기 제한 시간 뒤 503을 돌려주고 /health는 정상이다.
    """
    kwargs = {
        "host": _required("DB_HOST"),
        "port": _int("DB_PORT", 5432, 1),
        "dbname": _required("DB_NAME"),
        "user": _required("DB_USER"),
        "connect_timeout": _int("DB_CONNECT_TIMEOUT_SECONDS", 3, 1),
    }
    password = os.environ.get("DB_PASSWORD", "")
    if password:
        kwargs["password"] = password

    size = _int("POOL_SIZE", 5, 1)
    pool = ConnectionPool(
        conninfo="",
        kwargs=kwargs,
        min_size=size,
        max_size=size,
        timeout=_positive_float("POOL_TIMEOUT_SECONDS", 5.0),
        max_waiting=_int("POOL_MAX_WAITING", 0, 0),
        open=False,
        name="db",
    )
    pool.open(wait=False)
    return pool
