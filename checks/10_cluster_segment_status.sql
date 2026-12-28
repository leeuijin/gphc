-- name: cluster.segment_status
-- category: 클러스터
-- profile: daily
-- gp: 6,7
WITH s AS (
  SELECT dbid, content, role::text AS role, preferred_role::text AS preferred_role,
         mode::text AS mode, status::text AS status, hostname, port
  FROM gp_segment_configuration
), c AS (
  SELECT count(*) AS total,
         sum(CASE WHEN status = 'd' THEN 1 ELSE 0 END) AS down,
         sum(CASE WHEN role <> preferred_role THEN 1 ELSE 0 END) AS mism,
         sum(CASE WHEN status <> 'd' AND mode <> 's' THEN 1 ELSE 0 END) AS nosync
  FROM s
)
SELECT
  CASE WHEN down > 0 THEN 'CRIT' WHEN mism > 0 OR nosync > 0 THEN 'WARN' ELSE 'OK' END AS severity,
  '전체 ' || total || '개 인스턴스 / down ' || down || ' / role 불일치 ' || mism || ' / not in sync ' || nosync AS message,
  down::text AS value,
  'down=0' AS threshold,
  CASE WHEN down > 0 THEN 'gpstate -e 로 원인 확인 후 gprecoverseg 로 복구 (복구 후 gpstate -m 으로 동기화 확인)'
       WHEN mism > 0 THEN 'failover 이후 role 이 원복되지 않았음. 복구 완료 후 gprecoverseg -r 로 rebalance 검토'
       WHEN nosync > 0 THEN '미러 리싱크 진행 여부 확인 (gpstate -e, gpstate -m)'
       ELSE '' END AS recommendation,
  (SELECT string_agg('dbid=' || dbid || ' content=' || content || ' role=' || role || '/' || preferred_role
                     || ' mode=' || mode || ' status=' || status || ' host=' || hostname,
                     ' | ' ORDER BY content, dbid)
   FROM s
   WHERE status = 'd' OR role <> preferred_role OR (status <> 'd' AND mode <> 's')) AS evidence
FROM c
