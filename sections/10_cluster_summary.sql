-- name: report.a01_cluster_summary
-- title: 전체 클러스터 상태 요약
-- profile: daily
-- gp: 6,7
-- columns: category item value status detail
-- headers: 구분|항목|값|상태|설명
-- wide: detail
-- default: connection_warn_pct=70 connection_crit_pct=90
-- gp_segment_configuration / pg_stat_activity 기반 요약. 상세 판정은 종합결과 탭의 cluster.* 점검을 참고한다.
WITH s AS (
  SELECT dbid, content, role::text AS role, preferred_role::text AS preferred_role,
         mode::text AS mode, status::text AS status, hostname::text AS hostname, port
  FROM gp_segment_configuration
), c AS (
  SELECT count(*) FILTER (WHERE content >= 0) AS inst,
         count(*) FILTER (WHERE content >= 0 AND role = 'p') AS prim,
         count(*) FILTER (WHERE content >= 0 AND role = 'm') AS mirr,
         count(*) FILTER (WHERE status = 'd') AS down,
         count(*) FILTER (WHERE role <> preferred_role) AS mism,
         count(*) FILTER (WHERE status <> 'd' AND mode <> 's') AS nosync,
         count(DISTINCT hostname) FILTER (WHERE content >= 0) AS hosts
  FROM s
), sb AS (
  SELECT count(*) AS n, count(*) FILTER (WHERE status = 'd') AS down,
         count(*) FILTER (WHERE status <> 'd' AND mode <> 's') AS nosync,
         max(hostname) AS host
  FROM s WHERE content = -1 AND role = 'm'
), ms AS (
  SELECT hostname, port FROM s WHERE content = -1 AND preferred_role = 'p' LIMIT 1
), cn AS (
  SELECT count(*) AS n, current_setting('max_connections')::int AS mx
  FROM pg_stat_activity
)
SELECT category, item, value, status, detail FROM (
  SELECT 1 AS ord, '버전'::text AS category, 'Greenplum'::text AS item,
         coalesce(substring(version() from 'Greenplum Database [0-9.]+'), version())::text AS value,
         'OK'::text AS status, version()::text AS detail
  UNION ALL
  SELECT 2, '버전', '기동 시각 / 가동 시간',
         to_char(pg_postmaster_start_time(), 'YYYY-MM-DD HH24:MI'),
         'OK', extract(day FROM now() - pg_postmaster_start_time())::int || '일 ' ||
               extract(hour FROM now() - pg_postmaster_start_time())::int || '시간 경과'
  UNION ALL
  SELECT 3, '구성', '마스터', ms.hostname || ':' || ms.port, 'OK', 'master 인스턴스' FROM ms
  UNION ALL
  SELECT 4, '구성', 'Standby 마스터',
         CASE WHEN sb.n = 0 THEN '미구성' WHEN sb.down > 0 THEN 'DOWN' ELSE sb.host END,
         CASE WHEN sb.n = 0 THEN 'WARN' WHEN sb.down > 0 THEN 'CRIT' WHEN sb.nosync > 0 THEN 'WARN' ELSE 'OK' END,
         CASE WHEN sb.n = 0 THEN 'standby master 가 없음 (gpinitstandby 로 구성 권장)'
              WHEN sb.nosync > 0 THEN 'standby 가 동기화되지 않음 (gpstate -f 확인)' ELSE '' END
  FROM sb
  UNION ALL
  SELECT 5, '구성', '세그먼트 호스트 수', hosts::text, 'OK', '' FROM c
  UNION ALL
  SELECT 6, '구성', '세그먼트 인스턴스', inst::text, 'OK', 'primary ' || prim || ' / mirror ' || mirr FROM c
  UNION ALL
  SELECT 7, '상태', 'Down 인스턴스', down::text, CASE WHEN down > 0 THEN 'CRIT' ELSE 'OK' END,
         CASE WHEN down > 0 THEN 'gpstate -e 로 원인 확인 후 gprecoverseg 로 복구' ELSE '' END
  FROM c
  UNION ALL
  SELECT 8, '상태', 'Role 불일치 (preferred_role 과 다름)', mism::text, CASE WHEN mism > 0 THEN 'WARN' ELSE 'OK' END,
         CASE WHEN mism > 0 THEN 'failover 이후 미복구. 복구 완료 후 gprecoverseg -r 로 rebalance 검토' ELSE '' END
  FROM c
  UNION ALL
  SELECT 9, '상태', '미동기화 (not in sync)', nosync::text, CASE WHEN nosync > 0 THEN 'WARN' ELSE 'OK' END,
         CASE WHEN nosync > 0 THEN '미러 리싱크 진행 여부 확인 (gpstate -m)' ELSE '' END
  FROM c
  UNION ALL
  SELECT 10, '세션', '현재 접속 수 / max_connections',
         cn.n || ' / ' || cn.mx,
         CASE WHEN cn.n * 100.0 / cn.mx >= :connection_crit_pct THEN 'CRIT'
              WHEN cn.n * 100.0 / cn.mx >= :connection_warn_pct THEN 'WARN' ELSE 'OK' END,
         '사용률 ' || round(cn.n * 100.0 / cn.mx, 1) || '%'
  FROM cn
) x
ORDER BY ord
