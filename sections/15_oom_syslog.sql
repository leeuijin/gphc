-- name: report.a06_oom_syslog
-- title: 시스템 로그 / OOM Killer 발생 여부
-- profile: daily
-- gp: 6,7
-- columns: state host source oom_cnt err_cnt last_event
-- headers: 상태|호스트|출처|OOM Killer 건수|커널 오류 건수|마지막 OOM 이벤트
-- wide: last_event
-- os_table: gphc_oom | HOST+MASTER | h=$(hostname); p="out of memory|oom-kill|killed process"; if d=$(dmesg -T 2>/dev/null || dmesg 2>/dev/null); then n=$(printf "%s\n" "$d" | grep -ciE "$p"); e=$(printf "%s\n" "$d" | grep -ciE "segfault|i/o error|call trace|hung task|ext4-fs error|xfs.*error"); l=$(printf "%s\n" "$d" | grep -iE "$p" | tail -1 | tr " " "_" | cut -c1-240); echo "$h dmesg ${n:-0} ${e:-0} ${l:--}"; else echo "$h unreadable 0 0 -"; fi
-- 세그먼트 호스트마다 1회(마스터 포함) dmesg 를 읽어 OOM Killer / 커널 오류 문구를 센다. 값은 마지막 부팅 이후 누적이다.
-- dmesg 를 읽을 수 없으면(kernel.dmesg_restrict 등) 출처가 unreadable 로 표시된다 (WARN).
WITH raw AS (
  SELECT line, 1 AS pr FROM gphc_oom UNION ALL SELECT line, 2 FROM gphc_oom_m
), p AS (
  SELECT string_to_array(line, ' ') AS a, pr FROM raw WHERE line ~ '^[^ ]+ (dmesg|unreadable) [0-9]+ [0-9]+ '
), r AS (
  SELECT DISTINCT ON (a[1]) a[1] AS host, a[2] AS src, a[3]::int AS oom, a[4]::int AS err,
         CASE WHEN a[5] = '-' THEN '' ELSE replace(a[5], '_', ' ') END AS last_event
  FROM p ORDER BY a[1], pr
)
SELECT CASE WHEN src = 'unreadable' THEN 'WARN' WHEN oom > 0 OR err > 0 THEN 'WARN' ELSE 'OK' END AS state,
       host, CASE WHEN src = 'unreadable' THEN 'dmesg 읽기 불가' ELSE 'dmesg (부팅 이후 누적)' END AS source,
       oom AS oom_cnt, err AS err_cnt, last_event
FROM r
ORDER BY (CASE WHEN src = 'unreadable' OR oom > 0 OR err > 0 THEN 0 ELSE 1 END), oom DESC, host
