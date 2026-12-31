-- name: report.a04_cpu_load
-- title: 세그먼트 호스트 CPU Load 평균
-- profile: daily
-- gp: 6,7
-- columns: state host load1 load5 load15 ncpu load5_pct
-- headers: 상태|호스트|Load 1분|Load 5분|Load 15분|CPU 코어 수|5분 Load / 코어(%)
-- default: cpu_load_warn_pct=100 cpu_load_crit_pct=200
-- os_table: gphc_cpu | HOST+MASTER | echo "$(hostname) $(awk '{print $1,$2,$3}' /proc/loadavg) $(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo)"
-- 세그먼트 호스트마다 1회(마스터 포함) /proc/loadavg 를 읽는다. 판정은 5분 Load 를 코어 수로 나눈 값 기준.
WITH raw AS (
  SELECT line, 1 AS pr FROM gphc_cpu UNION ALL SELECT line, 2 FROM gphc_cpu_m
), p AS (
  SELECT string_to_array(line, ' ') AS a, pr FROM raw WHERE line ~ '^[^ ]+ [0-9.]+ [0-9.]+ [0-9.]+ [0-9]+$'
), r AS (
  SELECT DISTINCT ON (a[1]) a[1] AS host, a[2]::numeric AS l1, a[3]::numeric AS l5, a[4]::numeric AS l15, a[5]::int AS ncpu
  FROM p ORDER BY a[1], pr
)
SELECT CASE WHEN l5 * 100 / greatest(ncpu, 1) >= :cpu_load_crit_pct THEN 'CRIT'
            WHEN l5 * 100 / greatest(ncpu, 1) >= :cpu_load_warn_pct THEN 'WARN' ELSE 'OK' END AS state,
       host, l1 AS load1, l5 AS load5, l15 AS load15, ncpu, round(l5 * 100 / greatest(ncpu, 1), 1) AS load5_pct
FROM r
ORDER BY l5 / greatest(ncpu, 1) DESC, host
