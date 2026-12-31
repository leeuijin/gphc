-- name: report.a08_database_size
-- title: 데이터베이스별 용량
-- profile: daily
-- gp: 6,7
-- columns: dbname owner encoding size_gb pct
-- headers: 데이터베이스|소유자|인코딩|크기(GB)|전체 대비(%)
-- pg_database_size 는 전체 세그먼트의 합계다. 마지막 행은 합계.
WITH d AS (
  SELECT datname::text AS datname, pg_get_userbyid(datdba)::text AS owner,
         pg_encoding_to_char(encoding)::text AS enc, pg_database_size(oid)::bigint AS bytes
  FROM pg_database
  WHERE datallowconn
), t AS (SELECT sum(bytes) AS total FROM d)
SELECT dbname, owner, encoding, size_gb, pct FROM (
  SELECT 1 AS ord, bytes AS sortkey, datname AS dbname, owner, enc AS encoding,
         round(bytes / 1073741824.0, 2) AS size_gb, round(bytes * 100.0 / nullif(t.total, 0), 1) AS pct
  FROM d, t
  UNION ALL
  SELECT 2, 0, '합계', '', '', round(total / 1073741824.0, 2), 100.0 FROM t
) x
ORDER BY ord, sortkey DESC
