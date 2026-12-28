-- name: metric.db_size
-- profile: daily
-- gp: 6,7
-- 매 실행마다 지표(metrics.dat)로 저장되어 이전 점검 비교/용량 예측에 사용된다.
-- 컬럼: metric(지표 id) label(표시명) mkey(항목) value(숫자) unit(bytes|gb|count|sec)
SELECT 'db_size_bytes' AS metric, 'DB 크기' AS label, datname::text AS mkey,
       pg_database_size(datname)::bigint AS value, 'bytes' AS unit
FROM pg_database
WHERE datallowconn
