-- name: metric.table_size
-- profile: weekly
-- gp: 6,7
-- default: metric_top_tables_n=20
-- 접속한 DB(DB_NAME)의 상위 테이블 크기. 전체 relation 크기를 계산하므로 weekly 이상에서만 수집.
SELECT 'table_size_bytes' AS metric, '테이블 크기' AS label,
       current_database()::text || '.' || sch || '.' || rel AS mkey, bytes AS value, 'bytes' AS unit
FROM (
  SELECT n.nspname::text AS sch, c.relname::text AS rel, pg_total_relation_size(c.oid)::bigint AS bytes
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind IN ('r', 'm')
    AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'gp_toolkit', 'pg_toast', 'pg_aoseg', 'pg_bitmapindex')
    AND n.nspname !~ '^pg_(toast_)?temp_'
  ORDER BY bytes DESC
  LIMIT :metric_top_tables_n
) t
