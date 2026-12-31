-- name: report.a09_bloat_stats
-- title: 테이블 Bloat / Missing Stats
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_table: gpmetrics.gpcc_table_info
-- columns: kind state dbname target size_mb value collected
-- headers: 구분|상태|DB|테이블|크기(MB)|값|수집 시각
-- default: gpcc_table_n=30 bloat_warn=2 bloat_crit=5 bloat_min_mb=10
-- GPCC DB(gpperfmon)의 gpmetrics.gpcc_table_info(GPCC 가 수집한 테이블 통계)를 읽는다. 대상 DB 에 직접 접속하지 않는다.
-- BLOAT: bloat 컬럼 값(배수)이 bloat_warn 이상이고 크기가 bloat_min_mb 이상인 테이블 (값의 단위는 GPCC 기준이므로 첫 실행 때 확인하고 TH_bloat_* 로 조정).
-- gpperfmon DB 의 테이블은 제외한다.
-- STATS 누락: last_analyze 가 없는 일반 테이블. 구분별 최대 gpcc_table_n 건.
WITH t AS (
  SELECT DISTINCT ON (i.dbid, i.relid)
         coalesce(d.datname::text, i.dbid::text) AS dbname,
         quote_ident(i."schema"::text) || '.' || quote_ident(i.table_name::text) AS tbl,
         i.size::bigint AS size, i.bloat::numeric AS bloat, i.last_analyze, i.relkind::text AS relkind,
         i."schema"::text AS sch, i.ctime
  FROM gpmetrics.gpcc_table_info i
  LEFT JOIN pg_database d ON d.oid = i.dbid
  WHERE d.datname IS DISTINCT FROM 'gpperfmon'
  ORDER BY i.dbid, i.relid, i.ctime DESC
)
SELECT kind, state, dbname, target, size_mb, value, collected FROM (
  (SELECT 'BLOAT'::text AS kind,
          CASE WHEN bloat >= :bloat_crit THEN 'CRIT' WHEN bloat >= :bloat_warn THEN 'WARN' ELSE 'OK' END AS state,
          dbname, tbl AS target, round(size / 1048576.0, 1) AS size_mb, round(bloat, 2)::text AS value,
          to_char(ctime, 'YYYY-MM-DD HH24:MI') AS collected, 1 AS ord, bloat AS sortkey
   FROM t
   WHERE bloat >= :bloat_warn AND size >= :bloat_min_mb * 1048576::bigint AND relkind = 'r'
   ORDER BY bloat DESC LIMIT :gpcc_table_n)
  UNION ALL
  (SELECT 'STATS 누락'::text, 'WARN', dbname, tbl, round(size / 1048576.0, 1), 'ANALYZE 이력 없음',
          to_char(ctime, 'YYYY-MM-DD HH24:MI'), 2, size::numeric
   FROM t
   WHERE last_analyze IS NULL AND relkind = 'r' AND size > 0
     AND sch NOT IN ('pg_catalog', 'information_schema', 'gp_toolkit') AND sch !~ '^pg_'
   ORDER BY size DESC LIMIT :gpcc_table_n)
) u
ORDER BY ord, sortkey DESC
