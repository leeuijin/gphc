-- name: storage.database_size
-- category: 스토리지/용량
-- profile: daily
-- gp: 6,7
WITH d AS (
  SELECT datname::text AS datname, pg_database_size(datname)::bigint AS bytes
  FROM pg_database
  WHERE datallowconn
)
SELECT
  'OK' AS severity,
  'DB ' || count(*) || '개 / 총 ' || round(sum(bytes) / 1024.0 / 1024 / 1024, 1) || 'GB' AS message,
  sum(bytes)::text AS value,
  '' AS threshold,
  '' AS recommendation,
  string_agg(datname || '=' || round(bytes / 1024.0 / 1024 / 1024, 2) || 'GB', ' | ' ORDER BY bytes DESC) AS evidence
FROM d
