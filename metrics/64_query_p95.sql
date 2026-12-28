-- name: metric.query_p95
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: tstart tfinish
-- 쿼리 시간 95 퍼센타일 (ordered-set aggregate 미지원 환경에서는 이 지표만 건너뜀)
SELECT 'query_p95_sec' AS metric, '쿼리 시간 p95' AS label, 'all' AS mkey,
       round((percentile_cont(0.95) WITHIN GROUP (ORDER BY d))::numeric, 3) AS value, 'sec' AS unit
FROM (
  SELECT {{DUR}} AS d
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{NOSELF}}
) x
WHERE d IS NOT NULL
HAVING count(*) > 0
