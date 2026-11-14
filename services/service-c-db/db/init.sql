-- 서비스 C(DB 중심)용 스키마와 시드 데이터.
--
-- DB Pod의 /docker-entrypoint-initdb.d 에 마운트해서 쓴다. 공식 PostgreSQL 이미지는
-- 데이터 디렉터리가 비어 있을 때 처음 한 번만 이 파일을 실행한다.
-- 앱(서비스 C)은 시작할 때 스키마를 만들지 않는다. 앱 Pod가 여러 개 뜰 때 중복 실행과
-- 경쟁이 생겨 확장 시간이 왜곡되기 때문이다.
--
-- 이 파일에는 비밀번호나 접속 정보를 넣지 않는다 (공통 규칙).
-- 크기(행 수)는 개발 PC 기준 임시값이며 예비 실험(클러스터)에서 확정한다.

-- 읽기용 표: 읽는 값은 갱신하지 않는다. 그래서 같은 입력이면 항상 같은 결과가 나온다.
--   value는 id로부터 계산되는 결정적인 값이다 (bigint로 계산해 int 범위 초과를 막는다).
--   filler는 행 크기를 현실적으로 만들기 위한 고정 문자열이다.
CREATE TABLE items (
    id     integer PRIMARY KEY,
    value  integer NOT NULL,
    filler text    NOT NULL
);

INSERT INTO items (id, value, filler)
SELECT g,
       ((g::bigint * 7919) % 1000)::integer,
       repeat('x', 20)
FROM generate_series(1, 1000000) AS g;

-- 쓰기용 표: 갱신은 여기에서만 한다. 행을 여러 개로 나눠 둬서 요청들이 한 행에 몰려
-- 행 잠금 대기가 병목이 되는 일을 피한다.
CREATE TABLE counters (
    id   integer PRIMARY KEY,
    hits bigint  NOT NULL DEFAULT 0
);

INSERT INTO counters (id)
SELECT g FROM generate_series(1, 1000) AS g;

-- 실행 계획이 일정하도록 통계를 갱신한다.
ANALYZE items;
ANALYZE counters;
