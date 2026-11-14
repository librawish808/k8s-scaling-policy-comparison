FROM python:3.13.7-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py metrics.py ./

# 큰 버퍼(수십 MB)를 요청마다 할당/해제하면 glibc가 mmap 임계값을 동적으로 키워,
# 해제한 메모리를 OS에 돌려주지 않고 쥐고 있게 된다 (부하가 끝나도 RSS가 최고치로 유지됨).
# 임계값을 1MiB로 고정하면 동적 조정이 꺼져 큰 버퍼는 항상 mmap/munmap되고,
# 요청이 끝나는 즉시 메모리가 반환된다. 메모리 기반 스케일 인(Pod 감소)을 관찰하려면 필요하다.
ENV MALLOC_MMAP_THRESHOLD_=1048576

# 히스토그램 구간 (초). 서비스 B의 요청 처리 시간은 약 1.02초(HOLD_MS 1000ms + 채우기)라서
# 서비스 A용 기본 구간으로는 요청이 전부 (1, 1.5] 한 구간에 들어가 p95가 왜곡된다.
# 1.0~1.2초는 25~50ms 간격으로 촘촘하게, T 후보(1.5, 2.0, 2.5, 3.0)는 경계로 둔다.
# 임시 T = 2.0초 (기준 p95 약 1.02초의 2배). T를 바꾸면 이 경계 중 하나로 맞춘다.
# HOLD_MS를 바꾸면 이 구간도 함께 바꿔야 한다.
ENV HISTOGRAM_BUCKETS="0.1,0.5,1.0,1.025,1.05,1.075,1.1,1.15,1.2,1.3,1.5,2.0,2.5,3.0,5.0,10.0"

EXPOSE 8000

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
