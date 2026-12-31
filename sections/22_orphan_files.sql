-- name: report.a13_orphan_files
-- title: Orphaned Files (고아 파일) 확인
-- profile: daily
-- gp: 6,7
-- each_db: true
-- columns: state seg host orphan_cnt orphan_mb sample
-- headers: 상태|세그먼트|호스트|고아 파일 수|합계(MB)|파일 예시 (큰 순)
-- wide: sample
-- default: orphan_min_age_min=60 orphan_mb_crit=1024
-- DB 마다 접속해 각 primary 세그먼트의 base/<DB oid> 디렉터리 파일 중, 그 세그먼트 pg_class 의 relfilenode 에 없는 파일을 찾는다.
-- 진행 중 DDL 오탐을 줄이려고 수정 후 orphan_min_age_min 분 지난 파일만 본다. 후보일 뿐이므로 삭제 전 gpcheckcat -R orphaned_files 로 확인한다.
-- pg_ls_dir / pg_stat_file 을 쓰므로 superuser(또는 해당 함수 EXECUTE 권한)가 필요하다. mirror 는 포함하지 않는다.
WITH dbo AS (
  SELECT oid::text AS dboid FROM pg_database WHERE datname = current_database()
), f AS (
  SELECT x.seg, x.fn, x.sz, x.modified
  FROM (
    SELECT gp_segment_id AS seg, fn,
           (pg_stat_file('base/' || dboid || '/' || fn)).size AS sz,
           (pg_stat_file('base/' || dboid || '/' || fn)).modification AS modified
    FROM (SELECT gp_segment_id, (SELECT dboid FROM dbo) AS dboid,
                 pg_ls_dir('base/' || (SELECT dboid FROM dbo)) AS fn
          FROM gp_dist_random('gp_id')) l
  ) x
  WHERE x.fn ~ '^[0-9]+([.][0-9]+)?(_fsm|_vm|_init)?$'
    AND x.modified < now() - :orphan_min_age_min * interval '1 minute'
), r AS (
  SELECT gp_segment_id AS seg, pg_relation_filenode(oid)::text AS rfn
  FROM gp_dist_random('pg_class')
  WHERE pg_relation_filenode(oid) IS NOT NULL
), o AS (
  SELECT f.seg, f.fn, f.sz
  FROM f
  WHERE NOT EXISTS (SELECT 1 FROM r WHERE r.seg = f.seg AND r.rfn = substring(f.fn FROM '^[0-9]+'))
), g AS (
  SELECT seg, count(*) AS cnt, sum(sz) AS b,
         array_to_string((array_agg(fn ORDER BY sz DESC))[1:5], ', ') AS sample
  FROM o GROUP BY seg
)
SELECT CASE WHEN g.b >= :orphan_mb_crit * 1048576::bigint THEN 'CRIT' ELSE 'WARN' END AS state,
       g.seg::text AS seg, coalesce(c.hostname::text, '') AS host, g.cnt AS orphan_cnt,
       round(g.b / 1048576.0, 1) AS orphan_mb, g.sample
FROM g LEFT JOIN gp_segment_configuration c ON c.content = g.seg AND c.role = 'p'
UNION ALL
SELECT 'OK', '-', '', 0::bigint, 0::numeric, '고아 파일 후보 없음'
WHERE NOT EXISTS (SELECT 1 FROM g)
ORDER BY 1, 2
