-- name: metric.disk_free
-- profile: daily
-- gp: 6,7
-- requires: relation:gp_toolkit.gp_disk_free
-- 호스트/디바이스별 최소 여유 공간(GB). gp_disk_free.dfspace 는 KB 단위.
SELECT 'disk_free_gb' AS metric, '디스크 여유' AS label,
       dfhostname::text || ' ' || dfdevice::text AS mkey,
       round((min(dfspace::bigint) / 1024.0 / 1024.0)::numeric, 2) AS value, 'gb' AS unit
FROM gp_toolkit.gp_disk_free
GROUP BY dfhostname, dfdevice
