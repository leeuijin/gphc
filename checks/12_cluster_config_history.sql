-- name: cluster.config_history
-- category: 클러스터
-- profile: daily
-- gp: 6,7
-- requires: column:pg_catalog.gp_configuration_history.time column:pg_catalog.gp_configuration_history.desc
WITH c AS (
  SELECT count(*) AS n
  FROM gp_configuration_history
  WHERE time > now() - :lookback_days * interval '1 day'
)
SELECT
  CASE WHEN n = 0 THEN 'OK' ELSE 'WARN' END AS severity,
  CASE WHEN n = 0 THEN '최근 ' || :lookback_days || '일간 failover/구성 변경 이력 없음'
       ELSE '최근 ' || :lookback_days || '일간 구성 변경(failover 등) 이력 ' || n || '건' END AS message,
  n::text AS value,
  '0' AS threshold,
  CASE WHEN n = 0 THEN '' ELSE '이력 시각 전후의 pg_log 와 FTS 로그로 세그먼트 장애 원인 확인' END AS recommendation,
  (SELECT string_agg(time::text || ' dbid=' || dbid || ' ' || coalesce("desc", ''), ' | ' ORDER BY time DESC)
   FROM (SELECT time, dbid, "desc"
         FROM gp_configuration_history
         WHERE time > now() - :lookback_days * interval '1 day'
         ORDER BY time DESC LIMIT 20) h) AS evidence
FROM c
