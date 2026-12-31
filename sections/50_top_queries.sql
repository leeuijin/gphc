-- name: report.top_queries
-- title: Top 10 쿼리 (실행시간 기준)
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- columns: rnk status username dbname app queue ssid ccnt started finished dur_sec wait_sec skew_cpu skew_rows cost pattern_id pat_runs pat_avg_sec sql_text hints
-- headers: 순위|상태|사용자|DB|애플리케이션|큐|ssid|ccnt|시작|종료|실행(초)|큐대기(초)|CPU skew|행 skew|cost|패턴|동일패턴 실행수|패턴 평균(초)|쿼리|분석 힌트
-- wide: sql_text hints
-- default: gpcc_top_queries_n=10 gpcc_cpu_skew_min=50 gpcc_queue_wait_warn_sec=60 gpcc_chronic_count=10
-- 분석 기간은 프로파일을 따른다 (daily=1일, weekly=7일, monthly=30일). 종료된 쿼리(tfinish 있음)만 대상.
-- 동일 패턴 통계는 Top N 쿼리의 패턴에 대해서만 집계한다. 힌트는 GPCC 지표 기반 추정이다.
WITH w AS (
  SELECT {{PATTERN}} AS pat, {{DUR}} AS dur, {{WAIT}} AS wt, {{SKEW_CPU}} AS sk, {{SKEW_ROWS}} AS skr,
         {{COST}} AS cost, upper({{STATUS}}::text) AS st, {{USER}}::text AS usr, {{DB}}::text AS dbn,
         {{APP}}::text AS app, {{RSQ}}::text AS q, {{SSID}}::text AS ssid, {{CCNT}}::text AS ccnt,
         {{TSTART}} AS ts, {{TFINISH}} AS tf, {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{DUR}} IS NOT NULL
    AND {{NOSELF}}
    AND coalesce({{USER}}::text, '') <> 'gpmon'
    AND lower(coalesce({{DB}}::text, '')) <> 'unknown'
), top AS (
  SELECT w.*, row_number() OVER (ORDER BY dur DESC) AS rk
  FROM w
  ORDER BY dur DESC
  LIMIT :gpcc_top_queries_n
), ps AS (
  SELECT pat, count(*) AS cnt, avg(dur) AS avg_dur
  FROM w
  WHERE pat IN (SELECT pat FROM top)
  GROUP BY pat
)
SELECT
  t.rk,
  t.st,
  t.usr,
  t.dbn,
  t.app,
  t.q,
  t.ssid,
  t.ccnt,
  t.ts::text,
  t.tf::text,
  round(t.dur::numeric, 0),
  round(t.wt::numeric, 0),
  round(t.sk::numeric, 1),
  round(t.skr::numeric, 1),
  round(t.cost::numeric, 0),
  left(t.pat, 8),
  p.cnt,
  round(p.avg_dur::numeric, 0),
  regexp_replace(coalesce(t.smp, '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi'),
  array_to_string(ARRAY[
    CASE WHEN t.st = ANY (string_to_array(:'failed_statuses', ','))
         THEN '실패/취소된 쿼리: 해당 시각의 pg_log 확인 (ssid/ccnt 로 매칭)' END,
    CASE WHEN t.wt >= :gpcc_queue_wait_warn_sec AND t.wt >= 0.3 * (t.dur + t.wt)
         THEN '큐 대기 비중 높음 (' || round((100 * t.wt / (t.dur + t.wt))::numeric, 0) || '%): 큐/그룹 한도, 같은 시간대 동시 실행 쿼리 확인' END,
    CASE WHEN t.sk >= :gpcc_cpu_skew_min
         THEN 'CPU skew 높음: 분산키/조인키 편중 의심 (gp_toolkit.gp_skew_coefficients)' END,
    CASE WHEN t.skr >= :gpcc_cpu_skew_min
         THEN '행 skew 높음: 데이터 분포/조인 키 확인' END,
    CASE WHEN p.cnt >= 3 AND t.dur >= 3 * p.avg_dur
         THEN '동일 패턴 평균의 ' || round((t.dur / greatest(p.avg_dur, 1))::numeric, 1) || '배: 통계(ANALYZE)/데이터량/동시 부하 확인' END,
    CASE WHEN p.cnt >= :gpcc_chronic_count
         THEN '반복 실행(' || p.cnt || '회): 튜닝 효과가 큰 후보' END
  ], ' / ')
FROM top t LEFT JOIN ps p ON p.pat = t.pat
ORDER BY t.rk
