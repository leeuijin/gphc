-- name: session.prepared_xacts
-- category: 세션/접속
-- profile: daily
-- gp: 6,7
-- default: prepared_xact_warn_min=5 prepared_xact_crit_min=60
WITH r AS (
  SELECT gid, owner::text AS owner, database::text AS db,
         extract(epoch FROM now() - prepared)::bigint AS secs
  FROM pg_prepared_xacts
  ORDER BY prepared
  LIMIT 20
), old AS (
  SELECT * FROM r WHERE secs >= :prepared_xact_warn_min * 60
), c AS (
  SELECT (SELECT count(*) FROM r) AS total,
         (SELECT count(*) FROM old) AS n,
         (SELECT max(secs) FROM old) AS worst
)
SELECT
  CASE WHEN n = 0 THEN 'OK' WHEN worst >= :prepared_xact_crit_min * 60 THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN n = 0 THEN '오래된 prepared transaction 없음 (전체 ' || total || '건)'
       ELSE '미완료 prepared transaction ' || n || '건 (최장 ' || (worst / 60) || '분)' END AS message,
  n::text AS value,
  'warn=' || :prepared_xact_warn_min || 'm crit=' || :prepared_xact_crit_min || 'm' AS threshold,
  CASE WHEN n = 0 THEN ''
       ELSE '2PC 잔존은 락/vacuum 지연을 유발. gid 확인 후 COMMIT/ROLLBACK PREPARED 검토' END AS recommendation,
  (SELECT string_agg('gid=' || gid || ' owner=' || owner || ' db=' || coalesce(db, '') || ' age=' || (secs / 60) || 'm', ' | ' ORDER BY secs DESC)
   FROM old) AS evidence
FROM c
