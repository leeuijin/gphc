-- name: report.a11_catalog_xid
-- title: 트랜잭션(XID) Age 점검
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_table: gpmetrics.gpcc_table_info
-- columns: kind state dbname target value detail
-- headers: 구분|상태|DB|대상|값|상세
-- wide: detail
-- default: gpcc_table_n=30 xid_age_warn=1000000000 xid_age_crit=1500000000 table_age_warn=50 table_age_crit=80
-- (1) DB 별 XID age: pg_database 의 datfrozenxid (마스터 + 세그먼트 최대).
-- (2) 테이블 age: GPCC DB 의 gpmetrics.gpcc_table_info.age_percent 상위 N건 (GPCC 가 계산한 wraparound 대비 비율).
--     age_percent 의 기준은 GPCC 설정을 따르므로 첫 실행 때 값을 확인하고 TH_table_age_* 로 조정한다.
WITH x AS (
  SELECT datname::text AS datname, age(datfrozenxid)::bigint AS m,
         (SELECT max(age(s.datfrozenxid)) FROM gp_dist_random('pg_database') s WHERE s.datname = d.datname)::bigint AS s
  FROM pg_database d
  WHERE datallowconn AND datname <> 'template0'
), t AS (
  SELECT DISTINCT ON (i.dbid, i.relid)
         coalesce(d.datname::text, i.dbid::text) AS dbname,
         quote_ident(i."schema"::text) || '.' || quote_ident(i.table_name::text) AS tbl,
         i.age_percent::numeric AS age_pct, i.size::bigint AS size, i.relkind::text AS relkind, i.ctime
  FROM gpmetrics.gpcc_table_info i
  LEFT JOIN pg_database d ON d.oid = i.dbid
  ORDER BY i.dbid, i.relid, i.ctime DESC
)
SELECT kind, state, dbname, target, value, detail FROM (
  SELECT 1 AS ord, 'DB XID age'::text AS kind,
         CASE WHEN greatest(m, coalesce(s, 0)) >= :xid_age_crit THEN 'CRIT'
              WHEN greatest(m, coalesce(s, 0)) >= :xid_age_warn THEN 'WARN' ELSE 'OK' END AS state,
         datname AS dbname, datname AS target, greatest(m, coalesce(s, 0))::text AS value,
         ('master=' || m || ' / segments 최대=' || coalesce(s::text, '-') ||
          CASE WHEN greatest(m, coalesce(s, 0)) >= :xid_age_warn THEN ' (VACUUM FREEZE 검토, wraparound 위험)' ELSE '' END)::text AS detail,
         greatest(m, coalesce(s, 0))::numeric AS sortkey
  FROM x
  UNION ALL
  (SELECT 2, '테이블 age',
          CASE WHEN age_pct >= :table_age_crit THEN 'CRIT' WHEN age_pct >= :table_age_warn THEN 'WARN' ELSE 'OK' END,
          dbname, tbl, round(age_pct, 1) || '%',
          ('크기 ' || round(size / 1048576.0, 1) || ' MB / 수집 ' || to_char(ctime, 'YYYY-MM-DD HH24:MI'))::text,
          age_pct
   FROM t
   WHERE age_pct IS NOT NULL AND relkind = 'r'
   ORDER BY age_pct DESC LIMIT :gpcc_table_n)
) u
ORDER BY ord, sortkey DESC
