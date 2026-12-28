-- name: report.top_lock_wait
-- title: Top 10 락 대기 쿼리
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: lock_seconds
-- columns: rnk status username dbname app queue ssid ccnt started dur_sec lock_sec lock_pct sql_text hints
-- headers: 순위|상태|사용자|DB|애플리케이션|큐|ssid|ccnt|시작|실행(초)|락 대기(초)|락 비중(%)|쿼리|분석 힌트
-- wide: sql_text hints
-- default: gpcc_top_queries_n=10 gpcc_lock_wait_min_sec=5
-- 분석 기간 내 락 대기(lock_seconds)가 큰 쿼리 상위 N개. lock_seconds 가 gpcc_lock_wait_min_sec 미만이면 제외.
WITH w AS (
  SELECT {{LOCKSEC}} AS lk, {{DUR}} AS dur, upper({{STATUS}}::text) AS st, {{USER}}::text AS usr,
         {{DB}}::text AS dbn, {{APP}}::text AS app, {{RSQ}}::text AS q, {{SSID}}::text AS ssid,
         {{CCNT}}::text AS ccnt, {{TSTART}} AS ts, {{SAMPLE}} AS smp
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{LOCKSEC}} >= :gpcc_lock_wait_min_sec
    AND {{NOSELF}}
)
SELECT
  row_number() OVER (ORDER BY lk DESC),
  st, usr, dbn, app, q, ssid, ccnt,
  ts::text,
  round(dur::numeric, 0),
  lk,
  CASE WHEN dur > 0 THEN round((100 * lk / dur)::numeric, 0) END,
  regexp_replace(coalesce(smp, '(쿼리 텍스트 없음)'), {{PWD_RE}}, {{PWD_REPL}}, 'gi'),
  array_to_string(ARRAY[
    CASE WHEN dur > 0 AND lk >= 0.5 * dur
         THEN '실행시간의 절반 이상이 락 대기: 같은 시간대 DDL/UPDATE/DELETE/LOCK TABLE 충돌, 장시간 트랜잭션 확인 (pg_locks, pg_stat_activity)' END,
    CASE WHEN st = ANY (string_to_array(:'failed_statuses', ','))
         THEN '실패/취소된 쿼리: 데드락/락 타임아웃 여부를 pg_log 에서 확인 (ssid/ccnt)' END
  ], ' / ')
FROM w
ORDER BY lk DESC
LIMIT :gpcc_top_queries_n
