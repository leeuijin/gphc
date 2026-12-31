-- name: report.a10_data_skew
-- title: Data Skew (세그먼트 간 데이터 편중)
-- profile: daily
-- gp: 6,7
-- db: gpcc
-- gpcc_table: gpmetrics.gpcc_table_info
-- columns: state dbname target size_mb rows skew distributed_by collected
-- headers: 상태|DB|테이블|크기(MB)|행 수|Skew|분산 키|수집 시각
-- wide: distributed_by
-- default: gpcc_table_n=30 skew_warn=20 skew_crit=50
-- GPCC DB(gpperfmon)의 gpmetrics.gpcc_table_info.skew 값을 읽는다 (GPCC 가 계산한 편중도). 크기순 상위 N(기본 30)개 테이블의 skew 를 표시한다.
-- skew 값의 단위는 GPCC 기준이므로 첫 실행 때 값을 확인하고 TH_skew_warn / TH_skew_crit 로 조정한다.
WITH t AS (
  SELECT DISTINCT ON (i.dbid, i.relid)
         coalesce(d.datname::text, i.dbid::text) AS dbname,
         quote_ident(i."schema"::text) || '.' || quote_ident(i.table_name::text) AS tbl,
         i.size::bigint AS size, i.row_cnt::numeric AS row_cnt, i.skew::numeric AS skew,
         i.distributed_by::text AS dist, i.relkind::text AS relkind, i.ctime
  FROM gpmetrics.gpcc_table_info i
  LEFT JOIN pg_database d ON d.oid = i.dbid
  ORDER BY i.dbid, i.relid, i.ctime DESC
)
SELECT CASE WHEN skew >= :skew_crit THEN 'CRIT' WHEN skew >= :skew_warn THEN 'WARN' ELSE 'OK' END AS state,
       dbname, tbl AS target, round(size / 1048576.0, 1) AS size_mb, round(row_cnt, 0) AS rows,
       round(skew, 2) AS skew, coalesce(dist, '') AS distributed_by, to_char(ctime, 'YYYY-MM-DD HH24:MI') AS collected
FROM t
WHERE skew IS NOT NULL AND relkind = 'r'
ORDER BY size DESC, skew DESC
LIMIT :gpcc_table_n
