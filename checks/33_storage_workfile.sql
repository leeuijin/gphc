-- name: storage.workfile
-- category: 스토리지/용량
-- profile: daily
-- gp: 6,7
-- requires: relation:gp_toolkit.gp_workfile_usage_per_segment column:gp_toolkit.gp_workfile_usage_per_segment.segid column:gp_toolkit.gp_workfile_usage_per_segment.size column:gp_toolkit.gp_workfile_usage_per_segment.numfiles
-- default: workfile_gb_warn=20 workfile_gb_crit=100
-- spill(workfile) 사용량. GPDB 7 에서 뷰/컬럼이 다르면 requires 에서 자동 SKIP.
WITH w AS (
  SELECT segid, size::bigint AS bytes, numfiles::bigint AS numfiles
  FROM gp_toolkit.gp_workfile_usage_per_segment
), c AS (
  SELECT count(*) AS n, coalesce(sum(bytes), 0) AS total, coalesce(max(bytes), 0) AS worst FROM w
), x AS (
  SELECT segid FROM w ORDER BY bytes DESC LIMIT 1
)
SELECT
  CASE WHEN c.worst / 1024.0 / 1024 / 1024 >= :workfile_gb_crit THEN 'CRIT'
       WHEN c.worst / 1024.0 / 1024 / 1024 >= :workfile_gb_warn THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN c.n = 0 THEN 'workfile 사용 정보 없음'
       ELSE 'workfile 합계 ' || round(c.total / 1024.0 / 1024, 1) || 'MB / 세그먼트 최대 ' || round(c.worst / 1024.0 / 1024, 1)
            || 'MB (seg ' || x.segid || ')' END AS message,
  round(c.worst / 1024.0 / 1024 / 1024, 2)::text AS value,
  'warn=' || :workfile_gb_warn || 'GB crit=' || :workfile_gb_crit || 'GB (세그먼트당)' AS threshold,
  CASE WHEN c.worst / 1024.0 / 1024 / 1024 >= :workfile_gb_warn
       THEN 'spill 유발 쿼리 확인(GPCC), statement_mem/큐·그룹 메모리 설정과 skew 점검. 특정 세그먼트만 크면 데이터 skew 의심' ELSE '' END AS recommendation,
  (SELECT string_agg('seg ' || segid || ' ' || round(bytes / 1024.0 / 1024, 1) || 'MB files=' || numfiles, ' | ' ORDER BY bytes DESC)
   FROM (SELECT * FROM w ORDER BY bytes DESC LIMIT 10) y) AS evidence
FROM c LEFT JOIN x ON true
