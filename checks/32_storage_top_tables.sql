-- name: storage.top_tables
-- category: 스토리지/용량
-- profile: weekly
-- gp: 6,7
-- default: top_tables_n=20
-- 접속한 DB(DB_NAME)의 상위 테이블. 전체 relation 크기를 계산하므로 weekly 이상에서만 실행.
WITH t AS (
  SELECT n.nspname::text AS sch, c.relname::text AS rel, pg_total_relation_size(c.oid)::bigint AS bytes
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind IN ('r', 'm')
    AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'gp_toolkit', 'pg_toast', 'pg_aoseg', 'pg_bitmapindex')
    AND n.nspname !~ '^pg_(toast_)?temp_'
  ORDER BY bytes DESC
  LIMIT :top_tables_n
)
SELECT
  'OK' AS severity,
  CASE WHEN count(*) = 0 THEN '사용자 테이블 없음'
       ELSE '상위 ' || count(*) || '개 테이블 (1위 ' || (SELECT sch || '.' || rel FROM t ORDER BY bytes DESC LIMIT 1)
            || ' ' || round((SELECT max(bytes) FROM t) / 1024.0 / 1024 / 1024, 2) || 'GB) - DB: ' || current_database() END AS message,
  '' AS value,
  '' AS threshold,
  '' AS recommendation,
  string_agg(sch || '.' || rel || '=' || round(bytes / 1024.0 / 1024 / 1024, 2) || 'GB', ' | ' ORDER BY bytes DESC) AS evidence
FROM t
