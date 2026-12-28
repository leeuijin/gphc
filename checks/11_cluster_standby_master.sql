-- name: cluster.standby_master
-- category: 클러스터
-- profile: daily
-- gp: 6,7
WITH m AS (
  SELECT dbid, mode::text AS mode, status::text AS status, hostname
  FROM gp_segment_configuration
  WHERE content = -1 AND role = 'm'
), x AS (
  SELECT (SELECT count(*) FROM m) AS n,
         (SELECT status FROM m LIMIT 1) AS st,
         (SELECT mode FROM m LIMIT 1) AS md,
         (SELECT hostname FROM m LIMIT 1) AS h
)
SELECT
  CASE WHEN n = 0 THEN 'WARN' WHEN st = 'd' THEN 'CRIT' WHEN md <> 's' THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN n = 0 THEN 'Standby master 가 구성되어 있지 않음'
       WHEN st = 'd' THEN 'Standby master down (' || h || ')'
       WHEN md <> 's' THEN 'Standby master 가 동기화 상태가 아님 (mode=' || md || ', ' || h || ')'
       ELSE 'Standby master 정상 동기화 (' || h || ')' END AS message,
  '' AS value,
  '' AS threshold,
  CASE WHEN n = 0 THEN 'gpinitstandby 로 standby master 구성 검토'
       WHEN st = 'd' THEN 'standby 호스트 확인 후 gpinitstandby -n 으로 재기동/재동기화'
       WHEN md <> 's' THEN 'gpstate -f 로 WAL 복제 상태 확인'
       ELSE '' END AS recommendation,
  '' AS evidence
FROM x
