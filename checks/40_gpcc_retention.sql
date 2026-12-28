-- name: gpcc.retention
-- category: GPCC 쿼리 분석
-- profile: weekly
-- gp: 6,7
-- db: gpcc
WITH r AS (
  SELECT min({{EVENT}})::text AS oldest, max({{EVENT}})::text AS newest,
         extract(epoch FROM now() - min({{EVENT}})) AS age_sec
  FROM {{SRC}}
)
SELECT
  CASE WHEN age_sec IS NULL THEN 'WARN'
       WHEN age_sec::numeric / 86400.0 < :gpcc_retention_days - 1 THEN 'WARN' ELSE 'OK' END AS severity,
  CASE WHEN age_sec IS NULL THEN 'GPCC 이력 테이블에 데이터가 없음'
       ELSE 'GPCC 이력 보존 ' || round(age_sec::numeric / 86400.0, 1) || '일 (요구 ' || :gpcc_retention_days || '일)'
            || CASE WHEN age_sec::numeric / 86400.0 < :gpcc_retention_days - 1 THEN ' - 요청 분석 기간보다 짧음' ELSE '' END END AS message,
  round(age_sec::numeric / 86400.0, 1)::text AS value,
  '>=' || :gpcc_retention_days || '일' AS threshold,
  CASE WHEN age_sec IS NULL THEN 'GPCC 메트릭 수집(gpmon_agents/gpcc 서비스) 상태 확인'
       WHEN age_sec::numeric / 86400.0 < :gpcc_retention_days - 1
       THEN 'GPCC 이력 보존 설정 확인. 주간/월간 비교 분석 결과가 잘릴 수 있음' ELSE '' END AS recommendation,
  '{{MAPPING}} / oldest=' || coalesce(oldest, '-') || ' newest=' || coalesce(newest, '-')
    || ' / table_size=' || round(pg_total_relation_size('{{SRC}}'::regclass) / 1024.0 / 1024, 1) || 'MB' AS evidence
FROM r
