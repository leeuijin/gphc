-- name: gpcc.failed_queries
-- category: GPCC 쿼리 분석
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- default: gpcc_top_n=20 gpcc_fail_rate_crit_pct=5 gpcc_chronic_count=10
-- 분석 기간은 프로파일을 따른다 (daily=1일, weekly=7일, monthly=30일). 패턴은 실패 행에 대해서만 계산한다.
WITH w AS (
  SELECT upper({{STATUS}}::text) AS st,
         CASE WHEN upper({{STATUS}}::text) = ANY (string_to_array(:'failed_statuses', ','))
              THEN {{PATTERN}} END AS pat,
         {{USER}}::text AS usr,
         {{EVENT}} AS ev,
         {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
), dist AS (
  SELECT coalesce(st, 'NULL') AS st, count(*) AS c FROM w GROUP BY 1
), tot AS (
  SELECT coalesce(sum(c), 0) AS total,
         coalesce(sum(CASE WHEN st = ANY (string_to_array(:'failed_statuses', ',')) THEN c ELSE 0 END), 0) AS failed
  FROM dist
), pats AS (
  SELECT pat, count(*) AS cnt, count(DISTINCT usr) AS users, max(ev)::text AS last_seen,
         regexp_replace(coalesce(max(smp), '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi') AS smp
  FROM w
  WHERE pat IS NOT NULL
  GROUP BY pat
  ORDER BY count(*) DESC
  LIMIT :gpcc_top_n
)
SELECT
  CASE WHEN total = 0 THEN 'SKIP'
       WHEN failed = 0 THEN 'OK'
       WHEN 100.0 * failed / total >= :gpcc_fail_rate_crit_pct THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN total = 0 THEN '최근 ' || :lookback_days || '일간 GPCC 쿼리 이력이 없음'
       WHEN failed = 0 THEN '최근 ' || :lookback_days || '일 쿼리 ' || total || '건 중 실패 0건'
       ELSE '최근 ' || :lookback_days || '일 쿼리 ' || total || '건 중 실패 ' || failed || '건 ('
            || round(100.0 * failed / total, 2) || '%), 실패 패턴 ' || (SELECT count(*) FROM pats) || '종 (만성 '
            || (SELECT count(*) FROM pats WHERE cnt >= :gpcc_chronic_count) || '종)' END AS message,
  CASE WHEN total = 0 THEN '' ELSE round(100.0 * failed / total, 2) || '%' END AS value,
  'crit>=' || :gpcc_fail_rate_crit_pct || '%' AS threshold,
  CASE WHEN failed > 0
       THEN '상위 실패 패턴의 에러 원인은 해당 시각의 pg_log 로 확인 (ssid/ccnt, 시간대 매칭). 만성 패턴부터 조치' ELSE '' END AS recommendation,
  'status 분포: ' || coalesce((SELECT string_agg(st || '=' || c, ', ' ORDER BY c DESC) FROM dist), '-')
    || ' / 실패 판정 status: ' || :'failed_statuses'
    || coalesce(' / 패턴: ' || (SELECT string_agg('[' || cnt || '회' || CASE WHEN cnt >= :gpcc_chronic_count THEN ' 만성' ELSE '' END
                                                  || ' users=' || users || ' last=' || last_seen || ' id=' || left(pat, 8) || '] ' || left(smp, 150),
                                                  ' | ' ORDER BY cnt DESC) FROM pats), '') AS evidence
FROM tot
