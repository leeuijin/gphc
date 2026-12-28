-- name: session.idle_in_transaction
-- category: 세션/접속
-- profile: daily
-- gp: 6,7
-- requires: column:pg_catalog.pg_stat_activity.state_change
-- default: idle_in_xact_warn_min=10 idle_in_xact_crit_min=60
WITH r AS (
  SELECT pid, coalesce(sess_id::text, '') AS sess,
         coalesce(usename::text, '') AS usr, coalesce(datname::text, '') AS db,
         coalesce(application_name, '') AS app, coalesce(client_addr::text, '') AS ca,
         extract(epoch FROM now() - state_change)::bigint AS secs,
         left(regexp_replace(coalesce(query, ''), {{PWD_RE}}, {{PWD_REPL}}, 'gi'), 150) AS q
  FROM pg_stat_activity
  WHERE position('idle in transaction' IN state) = 1
    AND pid <> pg_backend_pid()
    AND now() - state_change > (:idle_in_xact_warn_min * 60) * interval '1 second'
  ORDER BY secs DESC
  LIMIT 20
), c AS (
  SELECT count(*) AS n, max(secs) AS worst FROM r
)
SELECT
  CASE WHEN n = 0 THEN 'OK' WHEN worst >= :idle_in_xact_crit_min * 60 THEN 'CRIT' ELSE 'WARN' END AS severity,
  CASE WHEN n = 0 THEN :idle_in_xact_warn_min || '분 이상 idle in transaction 세션 없음'
       ELSE 'idle in transaction ' || n || '건 (최장 ' || (worst / 60) || '분)' END AS message,
  n::text AS value,
  'warn=' || :idle_in_xact_warn_min || 'm crit=' || :idle_in_xact_crit_min || 'm' AS threshold,
  CASE WHEN n = 0 THEN ''
       ELSE '애플리케이션의 트랜잭션 종료 누락 확인. 락/bloat 유발 가능. 필요 시 pg_terminate_backend(pid) 검토 (본 프로그램은 실행하지 않음)' END AS recommendation,
  (SELECT string_agg('pid=' || pid || ' sess=' || sess || ' user=' || usr || ' db=' || db || ' app=' || app
                     || ' client=' || ca || ' idle=' || (secs / 60) || 'm query=' || q, ' | ' ORDER BY secs DESC)
   FROM r) AS evidence
FROM c
