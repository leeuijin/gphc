-- name: report.a12_catalog_integrity
-- title: 시스템 카탈로그 무결성 체크
-- profile: daily
-- gp: 6,7
-- each_db: true
-- columns: kind state target value detail
-- headers: 구분|상태|점검 항목|값|상세
-- wide: detail
-- DB 마다 접속해 SQL 로 가능한 간이 무결성 점검을 한다. gpcheckcat 전체 점검을 대체하지 않는다.
--  1) 마스터 대비 세그먼트의 카탈로그 행 수 일치 (불일치 = WARN)
--  2) 고아 레코드: 대응하는 pg_class 없는 pg_attribute, pg_namespace 없는 pg_class (마스터+세그먼트, 있으면 CRIT)
--  3) 분산 정책(gp_distribution_policy) 누락/잔존 (있으면 CRIT)
WITH m AS (
  SELECT 'pg_namespace'::text AS t, count(*) AS n FROM pg_namespace
  UNION ALL SELECT 'pg_class', count(*) FROM pg_class
  UNION ALL SELECT 'pg_attribute', count(*) FROM pg_attribute
  UNION ALL SELECT 'pg_type', count(*) FROM pg_type
  UNION ALL SELECT 'pg_proc', count(*) FROM pg_proc
  UNION ALL SELECT 'pg_index', count(*) FROM pg_index
), s AS (
  SELECT 'pg_namespace'::text AS t, gp_segment_id AS seg, count(*) AS n FROM gp_dist_random('pg_namespace') GROUP BY gp_segment_id
  UNION ALL SELECT 'pg_class', gp_segment_id, count(*) FROM gp_dist_random('pg_class') GROUP BY gp_segment_id
  UNION ALL SELECT 'pg_attribute', gp_segment_id, count(*) FROM gp_dist_random('pg_attribute') GROUP BY gp_segment_id
  UNION ALL SELECT 'pg_type', gp_segment_id, count(*) FROM gp_dist_random('pg_type') GROUP BY gp_segment_id
  UNION ALL SELECT 'pg_proc', gp_segment_id, count(*) FROM gp_dist_random('pg_proc') GROUP BY gp_segment_id
  UNION ALL SELECT 'pg_index', gp_segment_id, count(*) FROM gp_dist_random('pg_index') GROUP BY gp_segment_id
), cmp AS (
  SELECT m.t, m.n AS mn, count(*) AS segs,
         count(*) FILTER (WHERE s.n <> m.n) AS bad,
         min(s.n) AS smin, max(s.n) AS smax,
         string_agg('seg' || s.seg || '=' || s.n, ', ' ORDER BY s.seg) FILTER (WHERE s.n <> m.n) AS badlist
  FROM m JOIN s ON s.t = m.t
  GROUP BY m.t, m.n
), orphan AS (
  SELECT 'pg_attribute 에 대응하는 pg_class 없음'::text AS item,
         (SELECT count(*) FROM pg_attribute a WHERE NOT EXISTS (SELECT 1 FROM pg_class c WHERE c.oid = a.attrelid)) AS mcnt,
         (SELECT count(*) FROM gp_dist_random('pg_attribute') a
           WHERE NOT EXISTS (SELECT 1 FROM gp_dist_random('pg_class') c WHERE c.oid = a.attrelid AND c.gp_segment_id = a.gp_segment_id)) AS scnt
  UNION ALL
  SELECT 'pg_class 에 대응하는 pg_namespace 없음',
         (SELECT count(*) FROM pg_class c WHERE NOT EXISTS (SELECT 1 FROM pg_namespace n WHERE n.oid = c.relnamespace)),
         (SELECT count(*) FROM gp_dist_random('pg_class') c
           WHERE NOT EXISTS (SELECT 1 FROM gp_dist_random('pg_namespace') n WHERE n.oid = c.relnamespace AND n.gp_segment_id = c.gp_segment_id))
  UNION ALL
  SELECT '분산 정책이 없는 사용자 테이블',
         (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE c.relkind = 'r' AND n.nspname !~ '^pg_' AND n.nspname NOT IN ('information_schema', 'gp_toolkit')
             AND NOT EXISTS (SELECT 1 FROM gp_distribution_policy p WHERE p.localoid = c.oid)
             AND NOT EXISTS (SELECT 1 FROM pg_exttable e WHERE e.reloid = c.oid)),
         0
  UNION ALL
  SELECT 'pg_class 에 없는 테이블의 분산 정책 잔존',
         (SELECT count(*) FROM gp_distribution_policy p WHERE NOT EXISTS (SELECT 1 FROM pg_class c WHERE c.oid = p.localoid)),
         0
)
SELECT kind, state, target, value, detail FROM (
  SELECT 1 AS ord, '행 수 일치'::text AS kind,
         CASE WHEN bad > 0 THEN 'WARN' ELSE 'OK' END AS state,
         t AS target, mn::text AS value,
         ('세그먼트 ' || segs || '개 / 범위 ' || smin || '~' || smax ||
          CASE WHEN bad > 0 THEN ' / 불일치: ' || badlist || ' (gpcheckcat 으로 정밀 점검)' ELSE '' END)::text AS detail
  FROM cmp
  UNION ALL
  SELECT 2, '고아 레코드 / 정책',
         CASE WHEN mcnt + scnt > 0 THEN 'CRIT' ELSE 'OK' END,
         item, (mcnt + scnt)::text,
         ('master ' || mcnt || ' / segments 합계 ' || scnt ||
          CASE WHEN mcnt + scnt > 0 THEN ' (카탈로그 손상 가능: gpcheckcat -A 로 확인, 지원팀 문의)' ELSE '' END)::text
  FROM orphan
  UNION ALL
  SELECT 3, '안내', 'OK', 'gpcheckcat', '-',
         '이 점검은 SQL 로 가능한 간이 점검이다. 전체 무결성은 서버에서 gpcheckcat -A -O (읽기 전용) 로 확인한다.'
) u
ORDER BY ord, CASE state WHEN 'CRIT' THEN 0 WHEN 'WARN' THEN 1 ELSE 2 END, target
