FROM python:3.13.7-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# db/init.sql은 DB Pod용이라 앱 이미지에 넣지 않는다 (.dockerignore에서 제외).
COPY main.py metrics.py dbpool.py workload.py db_metrics.py ./

# 히스토그램 구간 (초). 서비스 C의 요청 처리 시간은 개발 PC 기준 수십 ms다. 서비스 A용 기본 구간은
# 최저가 0.05초라 요청이 첫 구간 하나에 몰려 p95가 왜곡되므로(서비스 B에서 확인한 문제) 낮은 쪽을
# 촘촘히 나눈다. 클러스터에서 실제 처리 시간이 이 범위와 다르면 Deployment의 env로 덮어쓴다.
# T가 정해지면 T는 이 경계 중 하나와 정확히 일치해야 한다. 임시값이며 예비 실험에서 확정한다.
ENV HISTOGRAM_BUCKETS="0.005,0.01,0.015,0.02,0.03,0.04,0.05,0.075,0.1,0.15,0.2,0.3,0.5,1.0,2.0,5.0,10.0"

# DB 접속 정보(DB_HOST, DB_NAME, DB_USER, DB_PASSWORD 등)는 이미지에 넣지 않는다.
# 배포 설정(Deployment env, 쿠버네티스 Secret)으로 받는다. 필수 항목이 없으면 서버가 시작 때 실패한다.

EXPOSE 8000

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
