-- name: advice.stats_missing
-- profile: weekly
-- gp: 6,7
-- requires: relation:gp_toolkit.gp_stats_missing
-- default: advice_n=20
-- 접속한 DB(DB_NAME) 에서 통계가 없는 테이블. 통계가 없으면 옵티마이저가 잘못된 계획을 세워 느린 쿼리의 원인이 된다.
SELECT 2 AS priority,
       current_database()::text || '.' || smischema::text || '.' || smitable::text AS target,
       'ANALYZE 필요 - 통계 없음' AS action,
       '누락 컬럼 수=' || smicols AS reason,
       'ANALYZE ' || quote_ident(smischema::text) || '.' || quote_ident(smitable::text) || ';' AS command
FROM gp_toolkit.gp_stats_missing
WHERE smischema NOT IN ('pg_catalog', 'information_schema', 'gp_toolkit')
ORDER BY smicols DESC
LIMIT :advice_n
