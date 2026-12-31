-- name: report.main_versions
-- title: 버전 및 Failover 정보 (Greenplum / GPCC / PXF / gpfailover)
-- profile: daily
-- gp: 6,7
-- columns: item version state detail
-- headers: 구성요소|버전|상태|상세
-- wide: detail
-- os_table: gphc_gpcc | MASTER | g=$(command -v gpcc 2>/dev/null || ls -d /usr/local/greenplum-cc*/bin/gpcc 2>/dev/null | tail -1); if [ -n "$g" ]; then v=$("$g" --version 2>&1 | head -1 | tr " " "_"); d=$(readlink -f /usr/local/greenplum-cc 2>/dev/null | tr " " "_"); echo "gpcc ok ${v:--} ${d:--}"; else echo "gpcc notfound - -"; fi
-- os_table: gphc_pxf | HOST+MASTER | h=$(hostname); p=$(command -v pxf 2>/dev/null || ls -d /usr/local/pxf*/bin/pxf 2>/dev/null | tail -1); if [ -n "$p" ]; then v=$("$p" version 2>&1 | head -1 | tr " " "_"); echo "$h pxf ok ${v:--}"; else echo "$h pxf notfound -"; fi
-- os_table: gphc_fo | MASTER | s={{STANDBY_HOST}}; if [ -z "$s" ]; then echo "failover nostandby - -"; else r=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$s" "echo \$(systemctl is-active gpfailover.service 2>/dev/null) \$(systemctl is-enabled gpfailover.service 2>/dev/null)" 2>/dev/null | head -1 | tr " " "_"); echo "failover ok $s ${r:-ssh_failed}"; fi
-- Failover: 마스터에서 ssh 로 standby master(smdw) 호스트에 접속해 systemctl is-active/is-enabled gpfailover.service 를 확인한다 (BatchMode, 비밀번호 입력 없음).
-- ssh 키 설정이 안 되어 있으면 '확인 불가'(WARN), standby 가 없으면 SKIP, active 가 아니면 CRIT.
-- 종합결과 탭 맨 위에 표시된다 (섹션 이름이 main_ 으로 시작하면 별도 탭 대신 종합결과 탭에 들어간다).
-- GPCC / PXF 버전은 마스터(PXF 는 세그먼트 호스트 포함)에서 gpcc --version / pxf version 을 실행해 읽는다 (읽기 전용 명령).
-- 명령이 PATH 에 없으면 /usr/local/greenplum-cc*, /usr/local/pxf* 를 찾는다. 못 찾으면 SKIP 으로 표시한다.
WITH gc AS (
  SELECT string_to_array(line, ' ') AS a FROM gphc_gpcc_m WHERE line ~ '^gpcc (ok|notfound) '
), px AS (
  SELECT string_to_array(line, ' ') AS a
  FROM (SELECT line FROM gphc_pxf UNION ALL SELECT line FROM gphc_pxf_m) r
  WHERE line ~ '^[^ ]+ pxf (ok|notfound) '
), pv AS (
  SELECT replace(a[4], '_', ' ') AS ver, count(DISTINCT a[1]) AS hosts
  FROM px WHERE a[3] = 'ok' GROUP BY 1
), fo AS (
  SELECT string_to_array(line, ' ') AS a FROM gphc_fo_m WHERE line ~ '^failover (ok|nostandby) '
), pn AS (
  SELECT count(DISTINCT a[1]) AS n FROM px WHERE a[3] = 'notfound'
)
SELECT item, version, state, detail FROM (
  SELECT 1 AS ord, 'Greenplum Database'::text AS item,
         coalesce(substring(version() from 'Greenplum Database ([0-9.]+)'), version())::text AS version,
         'OK'::text AS state, version()::text AS detail
  UNION ALL
  SELECT 2, 'GPCC (Command Center)',
         coalesce((SELECT CASE WHEN a[2] = 'ok' THEN replace(a[3], '_', ' ') ELSE '확인 불가' END FROM gc LIMIT 1), '확인 불가'),
         coalesce((SELECT CASE WHEN a[2] = 'ok' THEN 'OK' ELSE 'SKIP' END FROM gc LIMIT 1), 'SKIP'),
         coalesce((SELECT CASE WHEN a[2] = 'ok' THEN '설치 경로 ' || replace(a[4], '_', ' ')
                               ELSE 'gpcc 명령을 찾지 못함 (PATH 또는 /usr/local/greenplum-cc* 확인)' END FROM gc LIMIT 1), '마스터 응답 없음')
  UNION ALL
  SELECT 3, 'PXF',
         coalesce((SELECT string_agg(ver, ' / ' ORDER BY ver) FROM pv), '확인 불가'),
         CASE WHEN (SELECT count(*) FROM pv) > 1 THEN 'WARN'
              WHEN (SELECT count(*) FROM pv) = 1 THEN 'OK' ELSE 'SKIP' END,
         coalesce((SELECT string_agg(ver || ': ' || hosts || '개 호스트', ', ' ORDER BY ver) FROM pv), 'pxf 명령을 찾지 못함 (PATH 또는 /usr/local/pxf* 확인)')
         || CASE WHEN (SELECT count(*) FROM pv) > 1 THEN ' (호스트 간 버전 불일치)' ELSE '' END
         || CASE WHEN (SELECT n FROM pn) > 0 AND (SELECT count(*) FROM pv) > 0 THEN ' / 미설치 ' || (SELECT n FROM pn) || '개 호스트' ELSE '' END
         || coalesce((SELECT ' / pxf extension ' || extversion FROM pg_extension WHERE extname = 'pxf'), '')
  UNION ALL
  SELECT 4, 'Failover (gpfailover.service)',
         coalesce((SELECT CASE WHEN a[2] = 'nostandby' THEN 'standby master 없음'
                               WHEN a[4] = 'ssh_failed' THEN '확인 불가'
                               ELSE replace(split_part(a[4], '_', 1), '_', ' ') ||
                                    CASE WHEN split_part(a[4], '_', 2) <> '' THEN ' (' || split_part(a[4], '_', 2) || ')' ELSE '' END END
                  FROM fo LIMIT 1), '확인 불가'),
         coalesce((SELECT CASE WHEN a[2] = 'nostandby' THEN 'SKIP'
                               WHEN a[4] = 'ssh_failed' THEN 'WARN'
                               WHEN split_part(a[4], '_', 1) = 'active' THEN 'OK' ELSE 'CRIT' END FROM fo LIMIT 1), 'WARN'),
         coalesce((SELECT CASE WHEN a[2] = 'nostandby' THEN 'standby master 가 구성되어 있지 않음'
                               WHEN a[4] = 'ssh_failed' THEN 'standby(' || a[3] || ') ssh 접속/systemctl 확인 실패: 마스터에서 gpadmin 의 ssh 키 설정 확인'
                               WHEN split_part(a[4], '_', 1) = 'active' THEN 'standby master ' || a[3] || ' 에서 정상 구동 중'
                               ELSE 'standby master ' || a[3] || ' 에서 gpfailover.service 가 active 가 아님: systemctl status gpfailover.service 확인' END
                  FROM fo LIMIT 1), '마스터 응답 없음')
) x
ORDER BY ord
