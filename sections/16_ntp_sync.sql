-- name: report.a07_ntp_sync
-- title: NTP 시간 동기화 상태
-- profile: daily
-- gp: 6,7
-- columns: state host tool synced offset_ms detail
-- headers: 상태|호스트|도구|동기화|오프셋(ms)|상세
-- default: ntp_offset_warn_ms=100 ntp_offset_crit_ms=1000
-- os_table: gphc_ntp | HOST+MASTER | h=$(hostname); if command -v chronyc >/dev/null 2>&1; then chronyc tracking 2>/dev/null | awk -v h="$h" '/^Stratum/{s=$3} /^System time/{o=$4*1000} /^Leap status/{l=$4} END{y=(l=="Normal"&&s>0)?"yes":"no"; print h,"chrony",y,o+0,"stratum="s",leap="l}'; elif command -v ntpq >/dev/null 2>&1; then ntpq -pn 2>/dev/null | awk -v h="$h" '/^\*/{f=1;o=$9;s=$3} END{y=f?"yes":"no"; print h,"ntpd",y,o+0,"peer_stratum="s}'; elif command -v timedatectl >/dev/null 2>&1; then echo "$h timedatectl $(timedatectl show -p NTPSynchronized --value 2>/dev/null | sed "s/^$/unknown/") 0 -"; else echo "$h none unknown 0 -"; fi
-- 세그먼트 호스트마다 1회(마스터 포함) chronyc / ntpq / timedatectl 순으로 동기화 여부와 오프셋을 읽는다.
-- 동기화 안 됨 = CRIT, 도구 없음/확인 불가 = WARN, 오프셋이 임계치 이상이면 WARN/CRIT.
WITH raw AS (
  SELECT line, 1 AS pr FROM gphc_ntp UNION ALL SELECT line, 2 FROM gphc_ntp_m
), p AS (
  SELECT string_to_array(line, ' ') AS a, pr FROM raw WHERE line ~ '^[^ ]+ [a-z]+ [a-z]+ -?[0-9.eE+-]+ '
), r AS (
  SELECT DISTINCT ON (a[1]) a[1] AS host, a[2] AS tool, a[3] AS synced, abs(a[4]::numeric) AS off,
         array_to_string(a[5:50], ' ') AS detail
  FROM p ORDER BY a[1], pr
)
SELECT CASE WHEN synced = 'no' THEN 'CRIT'
            WHEN synced <> 'yes' THEN 'WARN'
            WHEN off >= :ntp_offset_crit_ms THEN 'CRIT'
            WHEN off >= :ntp_offset_warn_ms THEN 'WARN' ELSE 'OK' END AS state,
       host, tool,
       CASE synced WHEN 'yes' THEN '동기화됨' WHEN 'no' THEN '동기화 안 됨' ELSE '확인 불가' END AS synced,
       round(off, 3) AS offset_ms, detail
FROM r
ORDER BY (CASE WHEN synced = 'no' OR off >= :ntp_offset_crit_ms THEN 0 WHEN synced <> 'yes' OR off >= :ntp_offset_warn_ms THEN 1 ELSE 2 END), host
