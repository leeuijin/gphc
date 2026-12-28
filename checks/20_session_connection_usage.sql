-- name: session.connection_usage
-- category: 세션/접속
-- profile: daily
-- gp: 6,7
-- default: connection_warn_pct=70 connection_crit_pct=90
WITH t AS (
  SELECT (SELECT count(*) FROM pg_stat_activity) AS total,
         current_setting('max_connections')::int AS mx,
         current_setting('superuser_reserved_connections')::int AS rsv
), p AS (
  SELECT total, mx, rsv, round(100.0 * total / mx, 1) AS pct FROM t
)
SELECT
  CASE WHEN pct >= :connection_crit_pct THEN 'CRIT' WHEN pct >= :connection_warn_pct THEN 'WARN' ELSE 'OK' END AS severity,
  '마스터 접속 ' || total || ' / max_connections ' || mx || ' (' || pct || '%, superuser 예약 ' || rsv || ')' AS message,
  pct || '%' AS value,
  'warn=' || :connection_warn_pct || '% crit=' || :connection_crit_pct || '%' AS threshold,
  CASE WHEN pct >= :connection_warn_pct
       THEN '사용자/클라이언트별 접속 분포 확인, 커넥션 풀링(pgbouncer) 도입 또는 max_connections 조정 검토' ELSE '' END AS recommendation,
  '' AS evidence
FROM p
