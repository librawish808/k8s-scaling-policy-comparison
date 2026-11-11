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

EXPOSE 8000

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
