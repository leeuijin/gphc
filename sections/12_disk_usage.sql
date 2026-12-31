-- name: report.a03_disk_usage
-- title: 세그먼트 디스크 사용량 (데이터 디렉터리 기준)
-- profile: daily
-- gp: 6,7
-- columns: state host seg datadir fs mount total_gb used_gb avail_gb used_pct
-- headers: 상태|호스트|세그먼트|데이터 디렉터리|파일시스템|마운트|전체(GB)|사용(GB)|여유(GB)|사용률(%)
-- default: disk_use_warn_pct=80 disk_use_crit_pct=90
-- os_table: gphc_disk | ALL+MASTER | df -Pk "$GP_SEG_DATADIR" 2>/dev/null | awk -v i="$GP_SEGMENT_ID" -v h="$(hostname)" -v p="$GP_SEG_DATADIR" 'NR==2{print i,h,$1,$2,$3,$4,$5,$6,p}'
-- 각 primary 세그먼트 인스턴스와 마스터에서 df -Pk <GP_SEG_DATADIR> 를 실행한다 (읽기 전용 명령).
-- mirror 전용 디렉터리는 포함되지 않는다. 응답이 없는 인스턴스는 WARN 으로 표시한다.
WITH raw AS (
  SELECT line FROM gphc_disk UNION ALL SELECT line FROM gphc_disk_m
), p AS (
  SELECT string_to_array(line, ' ') AS a FROM raw WHERE line ~ '^-?[0-9]+ [^ ]+ [^ ]+ [0-9]+ [0-9]+ [0-9]+ '
), d AS (
  SELECT a[1]::int AS seg, a[2] AS host, a[3] AS fs, a[4]::bigint AS tot, a[5]::bigint AS used, a[6]::bigint AS av,
         a[8] AS mount, array_to_string(a[9:50], ' ') AS datadir,
         round(a[5]::numeric * 100 / nullif(a[5]::numeric + a[6]::numeric, 0), 1) AS pct
  FROM p
), base AS (
  SELECT content AS seg, hostname::text AS host, datadir::text AS datadir
  FROM gp_segment_configuration
  WHERE role = 'p'
)
SELECT CASE WHEN d.seg IS NULL THEN 'WARN'
            WHEN d.pct >= :disk_use_crit_pct THEN 'CRIT'
            WHEN d.pct >= :disk_use_warn_pct THEN 'WARN' ELSE 'OK' END AS state,
       b.host, CASE WHEN b.seg = -1 THEN 'master' ELSE b.seg::text END AS seg,
       coalesce(d.datadir, b.datadir) AS datadir,
       coalesce(d.fs, '응답 없음') AS fs, coalesce(d.mount, '') AS mount,
       round(d.tot / 1048576.0, 1) AS total_gb, round(d.used / 1048576.0, 1) AS used_gb,
       round(d.av / 1048576.0, 1) AS avail_gb, d.pct AS used_pct
FROM base b LEFT JOIN d ON d.seg = b.seg
ORDER BY (CASE WHEN d.seg IS NULL THEN 1 WHEN d.pct >= :disk_use_crit_pct THEN 0 WHEN d.pct >= :disk_use_warn_pct THEN 1 ELSE 2 END),
         d.pct DESC NULLS FIRST, b.host, b.seg
