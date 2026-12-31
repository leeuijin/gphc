-- name: report.a02_segment_history
-- title: 세그먼트 설정 및 다운 이력
-- profile: daily
-- gp: 6,7
-- columns: kind evt_time state dbid content role pref_role mode status host port detail
-- headers: 구분|발생 시각|판정|dbid|content|role|preferred|mode|status|호스트|포트|상세 (datadir / 이력 내용)
-- wide: detail
-- default: config_history_days=30 config_history_n=100
-- 현재 gp_segment_configuration 전체 + gp_configuration_history 의 최근 N일 이력.
-- 이력 판정은 desc 문구에 "<role>, d" (status=down 으로 전환) 가 있는지 보는 휴리스틱이다.
WITH cur AS (
  SELECT 1 AS ord, '현재 설정'::text AS kind, NULL::timestamptz AS evt_time,
         CASE WHEN status = 'd' THEN 'CRIT'
              WHEN role <> preferred_role THEN 'WARN'
              WHEN status <> 'd' AND mode <> 's' THEN 'WARN' ELSE 'OK' END AS state,
         dbid::text AS dbid, content::text AS content, role::text AS role, preferred_role::text AS pref_role,
         mode::text AS mode, status::text AS status, hostname::text AS host, port::text AS port,
         datadir::text AS detail
  FROM gp_segment_configuration
), hist AS (
  SELECT 2 AS ord, '변경 이력'::text AS kind, "time"::timestamptz AS evt_time,
         CASE WHEN "desc" ~ '[pm], d[, ]' THEN 'WARN' ELSE 'OK' END AS state,
         dbid::text, ''::text AS content, ''::text AS role, ''::text AS pref_role, ''::text AS mode, ''::text AS status, ''::text AS host, ''::text AS port,
         "desc"::text AS detail
  FROM gp_configuration_history
  WHERE "time" > now() - :config_history_days * interval '1 day'
  ORDER BY "time" DESC
  LIMIT :config_history_n
)
SELECT kind, evt_time, state, dbid, content, role, pref_role, mode, status, host, port, detail
FROM (SELECT * FROM cur UNION ALL SELECT * FROM hist) u
ORDER BY ord,
         CASE WHEN ord = 1 THEN content::int END,
         role DESC,
         evt_time DESC
