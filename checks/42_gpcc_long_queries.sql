-- name: gpcc.long_queries
-- category: GPCC 쿼리 분석
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- default: gpcc_top_n=20 gpcc_long_query_warn_min=30 gpcc_long_query_crit_min=120 gpcc_cpu_skew_min=50 gpcc_queue_wait_warn_sec=60 gpcc_chronic_count=10
WITH w AS (
  SELECT {{PATTERN}} AS pat, {{DUR}} AS dur, {{WAIT}} AS wt, {{SKEW_CPU}} AS sk, {{COST}} AS cost,
         {{USER}}::text AS usr, {{EVENT}} AS ev, {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{DUR}} > :gpcc_long_query_warn_min * 60
), p AS (
  SELECT pat, count(*) AS cnt, avg(dur)::bigint AS avg_sec, max(dur)::bigint AS max_sec,
         count(DISTINCT usr) AS users, avg(wt)::bigint AS avg_wait, max(sk) AS max_sk, max(cost) AS max_cost,
         max(ev)::text AS last_seen,
         regexp_replace(coalesce(max(smp), '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi') AS smp
  FROM w
  GROUP BY pat
  ORDER BY max(dur) DESC
  LIMIT :gpcc_top_n
), c AS (
  SELECT count(*) AS patterns, coalesce(sum(cnt), 0) AS total, coalesce(max(max_sec), 0) AS worst FROM p
)
SELECT
  CASE WHEN patterns = 0 THEN 'OK' WHEN worst >= :gpcc_long_query_crit_min * 60 THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN patterns = 0 THEN '최근 ' || :lookback_days || '일간 ' || :gpcc_long_query_warn_min || '분 이상 걸린 쿼리 없음'
       ELSE '최근 ' || :lookback_days || '일 장시간 쿼리 ' || total || '건 / 패턴 ' || patterns || '종 (최장 ' || (worst / 60) || '분)' END AS message,
  total::text AS value,
  'warn=' || :gpcc_long_query_warn_min || 'm crit=' || :gpcc_long_query_crit_min || 'm' AS threshold,
  CASE WHEN patterns = 0 THEN ''
       ELSE '패턴별 힌트 확인. GPCC UI 에서 plan node 별 skew/spill/motion 확인 후 ANALYZE, 분산키, SQL 튜닝 검토' END AS recommendation,
  (SELECT string_agg('[' || cnt || '회 avg=' || (avg_sec / 60) || 'm max=' || (max_sec / 60) || 'm users=' || users
                     || coalesce(' wait=' || avg_wait || 's', '') || coalesce(' skew=' || round(max_sk::numeric, 1), '') || coalesce(' cost=' || round(max_cost::numeric, 0), '')
                     || CASE WHEN max_sk >= :gpcc_cpu_skew_min THEN ' <CPU skew 높음: 분산키/조인키 편중 의심>' ELSE '' END
                     || CASE WHEN avg_wait >= :gpcc_queue_wait_warn_sec THEN ' <큐 대기 김: 큐/그룹 한도 확인>' ELSE '' END
                     || CASE WHEN cnt >= :gpcc_chronic_count THEN ' <반복 발생(만성)>' ELSE '' END
                     || ' last=' || last_seen || ' id=' || left(pat, 8) || '] ' || left(smp, 150),
                     ' | ' ORDER BY max_sec DESC)
   FROM p) AS evidence
FROM c
