-- name: session.long_running_queries
-- category: 세션/접속
-- profile: daily
-- gp: 6,7
-- default: long_query_warn_min=30 long_query_crit_min=120
WITH r AS (
  SELECT pid, coalesce(sess_id::text, '') AS sess,
         coalesce(usename::text, '') AS usr, coalesce(datname::text, '') AS db,
         coalesce(application_name, '') AS app, coalesce(client_addr::text, '') AS ca,
         extract(epoch FROM now() - query_start)::bigint AS secs,
         left(regexp_replace(coalesce(query, ''), {{PWD_RE}}, {{PWD_REPL}}, 'gi'), 150) AS q
  FROM pg_stat_activity
  WHERE state = 'active'
    AND pid <> pg_backend_pid()
    AND now() - query_start > (:long_query_warn_min * 60) * interval '1 second'
  ORDER BY secs DESC
  LIMIT 20
), c AS (
  SELECT count(*) AS n, max(secs) AS worst FROM r
)
SELECT
  CASE WHEN n = 0 THEN 'OK' WHEN worst >= :long_query_crit_min * 60 THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN n = 0 THEN :long_query_warn_min || '분 이상 실행 중인 쿼리 없음'
       ELSE '장시간 실행 쿼리 ' || n || '건 (최장 ' || (worst / 60) || '분)' END AS message,
  n::text AS value,
  'warn=' || :long_query_warn_min || 'm crit=' || :long_query_crit_min || 'm' AS threshold,
  CASE WHEN n = 0 THEN ''
       ELSE 'GPCC 에서 해당 쿼리의 plan/skew/spill 확인. 정상 배치 작업이면 임계치 조정' END AS recommendation,
  (SELECT string_agg('pid=' || pid || ' sess=' || sess || ' user=' || usr || ' db=' || db || ' app=' || app
                     || ' client=' || ca || ' running=' || (secs / 60) || 'm query=' || q, ' | ' ORDER BY secs DESC)
   FROM r) AS evidence
FROM c
