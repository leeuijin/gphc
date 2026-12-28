-- name: metric.query_stats
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: tstart tfinish status
-- 분석 기간(프로파일 기준)의 쿼리 통계. 이전 점검 대비 쿼리 시간 변화 비교용.
WITH q AS (
  SELECT {{DUR}} AS dur, upper({{STATUS}}::text) AS st
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{NOSELF}}
), f AS (
  SELECT * FROM q WHERE dur IS NOT NULL
)
SELECT 'query_count' AS metric, '쿼리 건수' AS label, 'all' AS mkey, count(*)::bigint AS value, 'count' AS unit FROM f
UNION ALL
SELECT 'query_failed', '실패 쿼리 건수', 'all', count(*)::bigint, 'count' FROM q WHERE st = ANY (string_to_array(:'failed_statuses', ','))
UNION ALL
SELECT 'query_avg_sec', '쿼리 평균 시간', 'all', round(avg(dur)::numeric, 3), 'sec' FROM f HAVING count(*) > 0
UNION ALL
SELECT 'query_max_sec', '쿼리 최대 시간', 'all', round(max(dur)::numeric, 3), 'sec' FROM f HAVING count(*) > 0
