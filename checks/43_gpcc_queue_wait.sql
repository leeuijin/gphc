-- name: gpcc.queue_wait
-- category: GPCC 쿼리 분석
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_needs: tsubmit
-- default: gpcc_queue_wait_warn_sec=60 gpcc_queue_wait_crit_sec=600
-- 큐 대기 = tstart - tsubmit (실제 큐 대기를 뜻하는지는 데이터로 확인 필요)
WITH q AS (
  SELECT coalesce({{RSQ}}::text, 'N/A') AS queue, {{WAIT}} AS wt, {{USER}}::text AS usr
  FROM {{SRC}}
  WHERE {{EVENT}} >= now() - :lookback_days * interval '1 day'
    AND {{WAIT}} > :gpcc_queue_wait_warn_sec
), g AS (
  SELECT queue, count(*) AS cnt, avg(wt)::bigint AS avg_wait, max(wt)::bigint AS max_wait, count(DISTINCT usr) AS users
  FROM q
  GROUP BY queue
  ORDER BY max(wt) DESC
  LIMIT 20
), c AS (
  SELECT coalesce(sum(cnt), 0) AS total, coalesce(max(max_wait), 0) AS worst FROM g
)
SELECT
  CASE WHEN total = 0 THEN 'OK' WHEN worst >= :gpcc_queue_wait_crit_sec THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN total = 0 THEN '최근 ' || :lookback_days || '일간 ' || :gpcc_queue_wait_warn_sec || '초 이상 큐 대기한 쿼리 없음'
       ELSE '최근 ' || :lookback_days || '일 큐 대기 ' || :gpcc_queue_wait_warn_sec || '초 이상 쿼리 ' || total || '건 (최장 ' || (worst / 60) || '분)' END AS message,
  total::text AS value,
  'warn=' || :gpcc_queue_wait_warn_sec || 's crit=' || :gpcc_queue_wait_crit_sec || 's' AS threshold,
  CASE WHEN total = 0 THEN ''
       ELSE '대기가 몰린 큐의 ACTIVE_STATEMENTS/메모리 한도와 같은 시간대 장시간 쿼리 확인 (gp_toolkit.gp_resq_activity, gp_resgroup_status)' END AS recommendation,
  (SELECT string_agg('queue=' || queue || ' cnt=' || cnt || ' avg=' || avg_wait || 's max=' || max_wait || 's users=' || users, ' | ' ORDER BY max_wait DESC)
   FROM g) AS evidence
FROM c
