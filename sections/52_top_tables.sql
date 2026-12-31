-- name: report.top_tables
-- title: Top 10 접근 테이블 (누적 실행시간)
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: access_tables_info
-- resolve_oid: dbname:tbl
-- columns: rnk dbname tbl qcnt total_sec avg_sec max_sec lock_sec failed hints
-- headers: 순위|DB|테이블|접근 횟수|누적 실행(초)|평균(초)|최대(초)|락 대기 합(초)|실패 수|분석 힌트
-- wide: hints
-- default: gpcc_top_queries_n=10 gpcc_chronic_count=10
-- 쿼리가 접근한 테이블별로 실행시간을 합산해 상위 N개. 한 쿼리가 같은 테이블을 여러 번 참조하면 중복 집계될 수 있음.
-- access_tables_info 는 테이블 OID 배열이다. 러너가 행의 DB 에 접속해 pg_class 로 schema.table 명으로 치환한다 (resolve_oid).
WITH x AS (
  SELECT unnest({{ACCTBL}})::text AS tbl, {{DB}}::text AS dbn, {{DUR}} AS dur, {{LOCKSEC}} AS lk, upper({{STATUS}}::text) AS st
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{ACCTBL}} IS NOT NULL
    AND {{NOSELF}}
    AND coalesce({{USER}}::text, '') <> 'gpmon'
    AND lower(coalesce({{DB}}::text, '')) <> 'unknown'
), g AS (
  SELECT dbn, tbl, count(*) AS qcnt, sum(dur) AS tot, avg(dur) AS av, max(dur) AS mx,
         sum(lk) AS lks,
         sum(CASE WHEN st = ANY (string_to_array(:'failed_statuses', ',')) THEN 1 ELSE 0 END) AS failed
  FROM x
  WHERE dur IS NOT NULL
  GROUP BY dbn, tbl
)
SELECT
  row_number() OVER (ORDER BY tot DESC),
  dbn, tbl, qcnt,
  round(tot::numeric, 0), round(av::numeric, 1), round(mx::numeric, 0),
  coalesce(lks, 0), failed,
  array_to_string(ARRAY[
    CASE WHEN qcnt >= :gpcc_chronic_count AND av >= 10
         THEN '자주 접근하면서 느림: 분산키/파티션 프루닝/통계(ANALYZE) 점검 우선 대상' END,
    CASE WHEN coalesce(lks, 0) >= 0.3 * tot AND lks > 0
         THEN '락 대기 비중 높음: 이 테이블에 대한 DDL/배치 쓰기 충돌 확인' END,
    CASE WHEN failed > 0
         THEN '실패 쿼리 ' || failed || '건 포함' END
  ], ' / ')
FROM g
ORDER BY tot DESC
LIMIT :gpcc_top_queries_n
