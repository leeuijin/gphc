-- name: gpcc.cpu_skew
-- category: GPCC 쿼리 분석
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: skew_cpu
-- default: gpcc_top_n=20 gpcc_cpu_skew_min=50 gpcc_skew_min_duration_sec=60
-- skew_cpu 값의 스케일은 GPCC 버전에 따라 다를 수 있어 임계치 조정이 필요하다.
WITH w AS (
  SELECT {{PATTERN}} AS pat, {{SKEW_CPU}} AS sk, {{SKEW_ROWS}} AS skr, {{DUR}} AS dur,
         {{USER}}::text AS usr, {{EVENT}} AS ev, {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{SKEW_CPU}} >= :gpcc_cpu_skew_min
    AND {{DUR}} >= :gpcc_skew_min_duration_sec
), p AS (
  SELECT pat, count(*) AS cnt, max(sk) AS max_sk, max(skr) AS max_skr, avg(dur)::bigint AS avg_sec,
         count(DISTINCT usr) AS users, max(ev)::text AS last_seen,
         regexp_replace(coalesce(max(smp), '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi') AS smp
  FROM w
  GROUP BY pat
  ORDER BY max(sk) DESC
  LIMIT :gpcc_top_n
), c AS (
  SELECT count(*) AS patterns, coalesce(sum(cnt), 0) AS total, max(max_sk) AS worst FROM p
)
SELECT
  CASE WHEN patterns = 0 THEN 'OK' ELSE 'WARN' END AS severity,
  CASE WHEN patterns = 0
       THEN '최근 ' || :lookback_days || '일간 CPU skew >= ' || :gpcc_cpu_skew_min || ' (실행 ' || :gpcc_skew_min_duration_sec || '초 이상) 쿼리 없음'
       ELSE '최근 ' || :lookback_days || '일 CPU skew 높은 쿼리 ' || total || '건 / 패턴 ' || patterns || '종 (최대 skew ' || round(worst::numeric, 1) || ')' END AS message,
  total::text AS value,
  'skew_cpu>=' || :gpcc_cpu_skew_min || ', 실행>=' || :gpcc_skew_min_duration_sec || 's' AS threshold,
  CASE WHEN patterns = 0 THEN ''
       ELSE '분산키/조인키 편중 확인 (gp_toolkit.gp_skew_coefficients, gp_skew_idle_fractions), DISTRIBUTED BY 재설계 검토' END AS recommendation,
  (SELECT string_agg('[' || cnt || '회 skew_cpu=' || round(max_sk::numeric, 1) || coalesce(' skew_rows=' || round(max_skr::numeric, 1), '')
                     || ' avg=' || avg_sec || 's users=' || users || ' last=' || last_seen || ' id=' || left(pat, 8) || '] ' || left(smp, 150),
                     ' | ' ORDER BY max_sk DESC)
   FROM p) AS evidence
FROM c
