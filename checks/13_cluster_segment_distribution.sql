-- name: cluster.segment_distribution
-- category: 클러스터
-- profile: daily
-- gp: 6,7
WITH h AS (
  SELECT hostname::text AS hostname,
         sum(CASE WHEN role = 'p' THEN 1 ELSE 0 END) AS p,
         sum(CASE WHEN role = 'm' THEN 1 ELSE 0 END) AS m,
         sum(CASE WHEN preferred_role = 'p' THEN 1 ELSE 0 END) AS pp
  FROM gp_segment_configuration
  WHERE content >= 0
  GROUP BY hostname
), c AS (
  SELECT count(*) AS hosts,
         sum(CASE WHEN p <> pp THEN 1 ELSE 0 END) AS skewed
  FROM h
)
SELECT
  CASE WHEN skewed > 0 THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN skewed > 0 THEN skewed || '개 호스트의 primary 수가 설계값과 다름 (failover 후 미복구 가능성)'
       ELSE '호스트별 primary/mirror 배치가 설계값과 일치 (' || hosts || '개 호스트)' END AS message,
  skewed::text AS value,
  '0' AS threshold,
  CASE WHEN skewed > 0 THEN '세그먼트 복구 후 gprecoverseg -r 로 원래 배치 복원 검토' ELSE '' END AS recommendation,
  (SELECT string_agg(hostname || ': primary=' || p || ' mirror=' || m || ' preferred_primary=' || pp, ' | ' ORDER BY hostname)
   FROM h) AS evidence
FROM c
