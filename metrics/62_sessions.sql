-- name: metric.sessions
-- profile: daily
-- gp: 6,7
-- 점검 시점의 세션 수 스냅샷 (자기 세션 제외)
WITH s AS (
  SELECT coalesce(state, 'unknown') AS st
  FROM pg_stat_activity
  WHERE pid <> pg_backend_pid()
)
SELECT 'sessions_total' AS metric, '전체 세션 수' AS label, 'all' AS mkey, count(*)::bigint AS value, 'count' AS unit FROM s
UNION ALL
SELECT 'sessions_active', '활성 세션 수', 'all', count(*)::bigint, 'count' FROM s WHERE st = 'active'
UNION ALL
SELECT 'sessions_idle_in_txn', 'idle in transaction 세션 수', 'all', count(*)::bigint, 'count' FROM s WHERE st LIKE 'idle in transaction%'
