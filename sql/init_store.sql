-- Greenplum 점검 결과 저장소 초기화 (gpadmin DB 에서 DBA 가 직접 실행)
--   psql -d gpadmin -f sql/init_store.sql
-- 프로그램은 DDL 을 자동 실행하지 않는다.
-- 설계: 소량 INSERT 이므로 heap 테이블(AO 아님), 분산키는 run_id(text).

CREATE SCHEMA IF NOT EXISTS healthcheck;

CREATE TABLE healthcheck.schema_version (
    version     int         NOT NULL,
    applied_at  timestamptz NOT NULL DEFAULT now()
) DISTRIBUTED RANDOMLY;
INSERT INTO healthcheck.schema_version (version) VALUES (1);

CREATE TABLE healthcheck.run (
    run_id            text        NOT NULL,
    report_date       date        NOT NULL,
    profile           text        NOT NULL,   -- daily / weekly / monthly
    started_at        timestamptz NOT NULL,
    finished_at       timestamptz,
    gp_version        text,
    gpcc_version      text,
    tool_version      text,
    target_host       text,
    total_cnt         int,
    ok_cnt            int,
    warn_cnt          int,
    crit_cnt          int,
    skip_cnt          int,
    error_cnt         int,
    overall_severity  text
) DISTRIBUTED BY (run_id);

CREATE TABLE healthcheck.result (
    run_id          text NOT NULL,
    seq             int  NOT NULL,
    check_name      text NOT NULL,
    category        text,
    severity        text NOT NULL,   -- OK / WARN / CRIT / SKIP / ERROR
    value           text,
    threshold       text,
    message         text,
    recommendation  text,
    evidence        text,            -- JSON 문자열
    duration_ms     int
) DISTRIBUTED BY (run_id);

CREATE TABLE healthcheck.report_file (
    run_id   text NOT NULL,
    format   text NOT NULL,          -- html
    content  text
) DISTRIBUTED BY (run_id);

-- 날짜 + 프로파일별 마지막 실행만 조회
CREATE VIEW healthcheck.v_latest_daily AS
SELECT run_id, report_date, profile, started_at, finished_at, gp_version,
       total_cnt, ok_cnt, warn_cnt, crit_cnt, skip_cnt, error_cnt, overall_severity
FROM (
    SELECT r.*, row_number() OVER (PARTITION BY report_date, profile
                                   ORDER BY started_at DESC) AS rn
    FROM healthcheck.run r
) t
WHERE rn = 1;

-- 쓰기 전용 롤 (비밀번호는 별도로 설정)
-- CREATE ROLE gp_hc_writer LOGIN PASSWORD '...';
-- GRANT USAGE ON SCHEMA healthcheck TO gp_hc_writer;
-- GRANT SELECT, INSERT, DELETE ON healthcheck.run, healthcheck.result,
--       healthcheck.report_file TO gp_hc_writer;
-- GRANT SELECT ON healthcheck.schema_version TO gp_hc_writer;
