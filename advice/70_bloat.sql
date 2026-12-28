-- name: advice.bloat
-- profile: weekly
-- gp: 6,7
-- requires: relation:gp_toolkit.gp_bloat_diag
-- default: advice_n=20
-- 접속한 DB(DB_NAME) 의 bloat 의심 테이블. gp_bloat_diag 는 최근 ANALYZE 통계를 기준으로 하므로 통계가 오래되면 부정확하다.
-- 컬럼: priority(1 긴급, 2 권고, 3 참고) target action reason command
SELECT CASE WHEN bdidiag ILIKE 'significant%' THEN 1 ELSE 2 END AS priority,
       current_database()::text || '.' || bdinspname::text || '.' || bdirelname::text AS target,
       'VACUUM FULL(또는 테이블 재구성) 필요 - bloat 의심' AS action,
       bdidiag::text || ' (실제 ' || bdirelpages || ' pages / 기대 ' || bdiexppages || ' pages)' AS reason,
       'VACUUM FULL ' || quote_ident(bdinspname::text) || '.' || quote_ident(bdirelname::text) || ';  -- 배타적 락, 업무 시간 외 실행' AS command
FROM gp_toolkit.gp_bloat_diag
ORDER BY bdirelpages DESC
LIMIT :advice_n
