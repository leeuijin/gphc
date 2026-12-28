-- name: storage.disk_free
-- category: 스토리지/용량
-- profile: daily
-- gp: 6,7
-- requires: relation:gp_toolkit.gp_disk_free
-- default: disk_free_gb_warn=100 disk_free_gb_crit=30
-- 참고: gp_disk_free 는 여유 공간(KB)만 제공한다. 사용률(%)은 OS 의 df 점검이 필요하다.
WITH d AS (
  SELECT dfsegment, dfhostname::text AS host, dfdevice::text AS dev,
         round(dfspace::bigint / 1024.0 / 1024.0, 1) AS free_gb
  FROM gp_toolkit.gp_disk_free
), c AS (
  SELECT count(*) AS n, min(free_gb) AS min_gb, max(free_gb) AS max_gb,
         sum(CASE WHEN free_gb <= :disk_free_gb_warn THEN 1 ELSE 0 END) AS low
  FROM d
), w AS (
  SELECT dfsegment, host FROM d ORDER BY free_gb LIMIT 1
)
SELECT
  CASE WHEN c.n = 0 THEN 'ERROR'
       WHEN c.min_gb <= :disk_free_gb_crit THEN 'CRIT'
       WHEN c.min_gb <= :disk_free_gb_warn THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN c.n = 0 THEN 'gp_disk_free 결과가 비어 있음'
       ELSE '세그먼트 최소 여유 ' || c.min_gb || 'GB (' || w.host || ', seg ' || w.dfsegment || ') / 최대 ' || c.max_gb || 'GB'
            || CASE WHEN c.low > 0 THEN ' / 임계치 이하 ' || c.low || '개' ELSE '' END END AS message,
  c.min_gb::text AS value,
  'warn<=' || :disk_free_gb_warn || 'GB crit<=' || :disk_free_gb_crit || 'GB' AS threshold,
  CASE WHEN c.n > 0 AND c.min_gb <= :disk_free_gb_warn
       THEN '대용량 테이블/로그/임시파일 정리 또는 용량 증설. 세그먼트 간 편차가 크면 데이터 skew 점검' ELSE '' END AS recommendation,
  (SELECT string_agg('seg ' || dfsegment || ' ' || host || ' ' || dev || ' free=' || free_gb || 'GB', ' | ' ORDER BY free_gb)
   FROM (SELECT * FROM d ORDER BY free_gb LIMIT 10) x) AS evidence
FROM c LEFT JOIN w ON true
