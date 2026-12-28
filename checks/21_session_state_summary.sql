-- name: session.state_summary
-- category: 세션/접속
-- profile: daily
-- gp: 6,7
WITH s AS (
  SELECT coalesce(state, 'unknown') AS state, count(*) AS c
  FROM pg_stat_activity
  WHERE pid <> pg_backend_pid()
  GROUP BY 1
), u AS (
  SELECT coalesce(usename::text, '-') AS usename, count(*) AS c
  FROM pg_stat_activity
  WHERE pid <> pg_backend_pid()
  GROUP BY 1
  ORDER BY 2 DESC
  LIMIT 10
)
SELECT
  'OK' AS severity,
  '세션 상태: ' || coalesce((SELECT string_agg(state || '=' || c, ', ' ORDER BY c DESC) FROM s), '세션 없음') AS message,
  coalesce((SELECT sum(c) FROM s), 0)::text AS value,
  '' AS threshold,
  '' AS recommendation,
  'top_users: ' || coalesce((SELECT string_agg(usename || '=' || c, ', ' ORDER BY c DESC) FROM u), '-') AS evidence
