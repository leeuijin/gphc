-- name: gpcc.regression
-- category: GPCC 쿼리 분석
-- profile: weekly
-- gp: 6,7
-- db: gpcc
-- default: gpcc_top_n=20 gpcc_regression_ratio=3 gpcc_regression_min_avg_sec=30 gpcc_regression_min_count=3 gpcc_regression_floor_sec=10
-- 동일 패턴의 평균 실행시간이 직전 동일 기간 대비 크게 늘었는지 비교한다.
WITH prev AS (
  SELECT count(*) AS n
  FROM (SELECT 1 FROM {{SRC}}
        WHERE {{EVENT}} >= now() - (:lookback_days * 2) * interval '1 day'
          AND {{EVENT}} < now() - :lookback_days * interval '1 day'
        LIMIT 1) x
), w AS (
  SELECT {{PATTERN}} AS pat, {{DUR}} AS dur,
         ({{EVENT}} >= now() - :lookback_days * interval '1 day') AS is_cur,
         {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - (:lookback_days * 2) * interval '1 day'
    AND {{DUR}} >= :gpcc_regression_floor_sec
), g AS (
  SELECT pat,
         sum(CASE WHEN is_cur THEN 1 ELSE 0 END) AS cur_cnt,
         avg(CASE WHEN is_cur THEN dur END) AS cur_avg,
         sum(CASE WHEN NOT is_cur THEN 1 ELSE 0 END) AS prev_cnt,
         avg(CASE WHEN NOT is_cur THEN dur END) AS prev_avg,
         max(smp) AS smp
  FROM w
  GROUP BY pat
), r AS (
  SELECT * FROM g
  WHERE cur_cnt >= :gpcc_regression_min_count
    AND prev_cnt >= :gpcc_regression_min_count
    AND cur_avg >= :gpcc_regression_min_avg_sec
    AND cur_avg >= :gpcc_regression_ratio * prev_avg
  ORDER BY cur_avg DESC
  LIMIT :gpcc_top_n
), c AS (
  SELECT count(*) AS n,
         max(cur_avg / greatest(prev_avg, 1)) AS worst_x
  FROM r
)
SELECT
  CASE WHEN (SELECT n FROM prev) = 0 THEN 'SKIP' WHEN c.n = 0 THEN 'OK' ELSE 'WARN' END AS severity,
  CASE WHEN (SELECT n FROM prev) = 0
       THEN '직전 ' || :lookback_days || '일 데이터가 없어 비교 불가 (GPCC 보존기간이 ' || (:lookback_days * 2) || '일 미만일 수 있음)'
       WHEN c.n = 0 THEN '직전 ' || :lookback_days || '일 대비 ' || :gpcc_regression_ratio || '배 이상 느려진 패턴 없음'
       ELSE '직전 ' || :lookback_days || '일 대비 ' || :gpcc_regression_ratio || '배 이상 느려진 패턴 ' || c.n || '종 (최대 ' || round(c.worst_x::numeric, 1) || '배)' END AS message,
  c.n::text AS value,
  'x>=' || :gpcc_regression_ratio || ', 평균>=' || :gpcc_regression_min_avg_sec || 's, 건수>=' || :gpcc_regression_min_count AS threshold,
  CASE WHEN c.n > 0
       THEN '통계 오래됨(ANALYZE), 데이터량 증가, bloat, 같은 시간대 부하/큐 대기 변화 확인. plan 변경 여부는 GPCC 에서 이전/현재 plan 비교' ELSE '' END AS recommendation,
  (SELECT string_agg('[현재 ' || cur_cnt || '회 avg=' || round(cur_avg::numeric, 0) || 's / 직전 ' || prev_cnt || '회 avg=' || round(prev_avg::numeric, 0)
                     || 's / ' || round((cur_avg / greatest(prev_avg, 1))::numeric, 1) || '배 id=' || left(pat, 8) || '] '
                     || left(regexp_replace(coalesce(smp, '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi'), 150),
                     ' | ' ORDER BY cur_avg DESC)
   FROM r) AS evidence
FROM c
