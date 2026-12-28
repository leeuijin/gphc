-- name: cluster.xid_age
-- category: 클러스터
-- profile: daily
-- gp: 6,7
-- default: xid_age_warn=1000000000 xid_age_crit=1500000000
WITH a AS (
  SELECT datname::text AS datname, max(xid_age)::bigint AS xid_age
  FROM (
    SELECT datname, age(datfrozenxid) AS xid_age FROM pg_database
    UNION ALL
    SELECT datname, age(datfrozenxid) FROM gp_dist_random('pg_database')
  ) t
  GROUP BY datname
), w AS (
  SELECT datname, xid_age FROM a ORDER BY xid_age DESC LIMIT 1
)
SELECT
  CASE WHEN xid_age >= :xid_age_crit THEN 'CRIT' WHEN xid_age >= :xid_age_warn THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN xid_age >= :xid_age_warn
       THEN 'XID age 가 높음: ' || datname || ' = ' || to_char(xid_age, 'FM999,999,999,999')
       ELSE '최대 XID age ' || to_char(xid_age, 'FM999,999,999,999') || ' (' || datname || ')' END AS message,
  xid_age::text AS value,
  'warn=' || :xid_age_warn || ' crit=' || :xid_age_crit AS threshold,
  CASE WHEN xid_age >= :xid_age_warn
       THEN '해당 DB 에 VACUUM FREEZE 수행 검토 (wraparound 위험, 마스터와 세그먼트 모두 확인됨)' ELSE '' END AS recommendation,
  (SELECT string_agg(datname || '=' || xid_age, ' | ' ORDER BY xid_age DESC)
   FROM (SELECT datname, xid_age FROM a ORDER BY xid_age DESC LIMIT 10) x) AS evidence
FROM w
