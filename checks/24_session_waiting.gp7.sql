-- name: session.waiting
-- category: 세션/접속
-- profile: daily
-- gp: 7
-- requires: column:pg_catalog.pg_stat_activity.wait_event_type
-- default: waiting_warn_sec=60 waiting_crit_sec=600
WITH r AS (
  SELECT pid, coalesce(sess_id::text, '') AS sess,
         coalesce(usename::text, '') AS usr, coalesce(datname::text, '') AS db,
         coalesce(client_addr::text, '') AS ca,
         extract(epoch FROM now() - query_start)::bigint AS secs,
         left(regexp_replace(coalesce(query, ''), {{PWD_RE}}, {{PWD_REPL}}, 'gi'), 150) AS q
  FROM pg_stat_activity
  WHERE wait_event_type = 'Lock'
    AND pid <> pg_backend_pid()
    AND now() - query_start > :waiting_warn_sec * interval '1 second'
  ORDER BY secs DESC
  LIMIT 20
), c AS (
  SELECT count(*) AS n, max(secs) AS worst FROM r
)
SELECT
  CASE WHEN n = 0 THEN 'OK' WHEN worst >= :waiting_crit_sec THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN n = 0 THEN :waiting_warn_sec || '초 이상 락 대기 중인 세션 없음'
       ELSE '락 대기 세션 ' || n || '건 (최장 ' || worst || '초)' END AS message,
  n::text AS value,
  'warn=' || :waiting_warn_sec || 's crit=' || :waiting_crit_sec || 's' AS threshold,
  CASE WHEN n = 0 THEN ''
       ELSE 'blocker 세션 확인 (pg_locks, gp_toolkit.gp_locks_on_relation). 리소스 그룹 대기는 이 점검에 포함되지 않음' END AS recommendation,
  (SELECT string_agg('pid=' || pid || ' sess=' || sess || ' user=' || usr || ' db=' || db || ' client=' || ca
                     || ' waiting=' || secs || 's query=' || q, ' | ' ORDER BY secs DESC)
   FROM r) AS evidence
FROM c
