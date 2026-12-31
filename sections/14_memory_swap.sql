-- name: report.a05_memory_swap
-- title: 세그먼트 호스트 메모리 / Swap 사용량
-- profile: daily
-- gp: 6,7
-- columns: state host mem_total_gb mem_used_gb mem_avail_gb mem_avail_pct swap_total_gb swap_used_gb swap_used_pct
-- headers: 상태|호스트|메모리 전체(GB)|사용(GB)|가용(GB)|가용률(%)|Swap 전체(GB)|Swap 사용(GB)|Swap 사용률(%)
-- default: mem_avail_warn_pct=10 mem_avail_crit_pct=5 swap_used_warn_pct=20 swap_used_crit_pct=50
-- os_table: gphc_mem | HOST+MASTER | free -m | awk -v h="$(hostname)" '/^Mem:/{a=($7==""?$4:$7); print h,"mem",$2,$3,a} /^Swap:/{print h,"swap",$2,$3}'
-- 세그먼트 호스트마다 1회(마스터 포함) free -m 실행. 가용 = available 컬럼(없으면 free).
WITH raw AS (
  SELECT line, 1 AS pr FROM gphc_mem UNION ALL SELECT line, 2 FROM gphc_mem_m
), p AS (
  SELECT string_to_array(line, ' ') AS a, pr FROM raw WHERE line ~ '^[^ ]+ (mem|swap) [0-9]+ [0-9]+'
), m AS (
  SELECT DISTINCT ON (a[1]) a[1] AS host, a[3]::numeric AS tot, a[4]::numeric AS used, a[5]::numeric AS av
  FROM p WHERE a[2] = 'mem' ORDER BY a[1], pr
), s AS (
  SELECT DISTINCT ON (a[1]) a[1] AS host, a[3]::numeric AS tot, a[4]::numeric AS used
  FROM p WHERE a[2] = 'swap' ORDER BY a[1], pr
), r AS (
  SELECT m.host, m.tot, m.used, m.av,
         round(m.av * 100 / nullif(m.tot, 0), 1) AS av_pct,
         coalesce(s.tot, 0) AS stot, coalesce(s.used, 0) AS sused,
         CASE WHEN coalesce(s.tot, 0) = 0 THEN 0 ELSE round(s.used * 100 / s.tot, 1) END AS spct
  FROM m LEFT JOIN s USING (host)
)
SELECT CASE WHEN av_pct <= :mem_avail_crit_pct OR spct >= :swap_used_crit_pct THEN 'CRIT'
            WHEN av_pct <= :mem_avail_warn_pct OR spct >= :swap_used_warn_pct THEN 'WARN' ELSE 'OK' END AS state,
       host, round(tot / 1024, 1) AS mem_total_gb, round(used / 1024, 1) AS mem_used_gb, round(av / 1024, 1) AS mem_avail_gb,
       av_pct AS mem_avail_pct, round(stot / 1024, 1) AS swap_total_gb, round(sused / 1024, 1) AS swap_used_gb, spct AS swap_used_pct
FROM r
ORDER BY (CASE WHEN av_pct <= :mem_avail_crit_pct OR spct >= :swap_used_crit_pct THEN 0
               WHEN av_pct <= :mem_avail_warn_pct OR spct >= :swap_used_warn_pct THEN 1 ELSE 2 END), host
