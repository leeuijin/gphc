-- name: cluster.version_uptime
-- category: 클러스터
-- profile: daily
-- gp: 6,7
-- default: restart_warn_hours=24
WITH u AS (
  SELECT extract(epoch FROM now() - pg_postmaster_start_time())::bigint AS up,
         version() AS ver
)
SELECT
  CASE WHEN up < :restart_warn_hours * 3600 THEN 'WARN' ELSE 'OK' END AS severity,
  'uptime ' || (up / 86400) || 'd ' || ((up % 86400) / 3600) || 'h'
    || CASE WHEN up < :restart_warn_hours * 3600
            THEN ' (최근 ' || :restart_warn_hours || '시간 내 재기동됨)' ELSE '' END AS message,
  (up / 3600) || 'h' AS value,
  '>=' || :restart_warn_hours || 'h' AS threshold,
  CASE WHEN up < :restart_warn_hours * 3600 THEN '재기동 사유 확인 (gpAdminLogs, pg_log)' ELSE '' END AS recommendation,
  ver AS evidence
FROM u
