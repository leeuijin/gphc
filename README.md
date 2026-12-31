# gphc - Greenplum 정기점검 (Bash + psql)

외부 패키지 없이 `bash` + `psql` 만으로 동작합니다. (Python 의존성 없음)

## 준비

```bash
source /usr/local/greenplum-db/greenplum_path.sh     # psql 을 PATH 에 올림 (또는 conf 의 PSQL_BIN 에 전체 경로)
vi conf/gphc.conf                                    # DB_HOST / DB_USER / DB_PASSWORD_ENV 등
export GP_PASSWORD='...'                             # 또는 ~/.pgpass (DB_PASSWORD_ENV 를 비움)
./gphc.sh --gpcc-discover                            # GPCC 이력 스키마 진단 (GPCC 사용 시)
./gphc.sh --profile daily
```

## 사용법

| 명령 | 설명 |
|---|---|
| `./gphc.sh --profile daily\|weekly\|monthly` | 점검 실행. weekly 는 daily 항목 포함, monthly 는 전체 |
| `--only cluster` / `--only storage.disk_free` | 카테고리 또는 항목만 실행 (여러 번 지정 가능) |
| `--exclude <이름>` | 제외. 상시 제외는 conf 의 `DISABLED_CHECKS` |
| `--list` | 점검 항목, 프로파일, 필요 객체 목록 |
| `--no-store` | DB 적재 없이 파일만 저장 |
| `--load-pending` | 점검 없이 미적재 결과만 DB 적재 |
| `--gpcc-discover` | GPCC DB 의 실제 테이블/컬럼/status 분포 진단 |

종료 코드: `0`=OK, `1`=WARN, `2`=CRIT 또는 ERROR, `3`=실행 불가(설정/접속/버전 오류)

분석 기간(GPCC 점검, config_history): daily=1일, weekly=7일, monthly=30일.

## 결과

`OUTPUT_DIR/YYYY-MM-DD/healthcheck_<profile>_<HHMMSS>_<id>/` 에 `report.html`, `report.txt`,
`results.dat`, `run.meta` 가 저장됩니다. `run.meta` 가 있으면 완성된 실행입니다.

DB 적재(`STORE_ENABLED=true`)는 파일 저장 이후 **미적재 실행 전체를 한 트랜잭션씩 `COPY`** 로 적재하고,
성공한 뒤에만 `.loaded` 를 남깁니다. 실패하면 다음 실행 때 자동 재적재합니다.
저장소 DDL 은 DBA 가 직접 실행합니다: `psql -d gpadmin -f sql/init_store.sql`

## 점검 추가/수정

점검 1개 = `checks/*.sql` 1개. 헤더 주석으로 메타데이터를 지정합니다.

```sql
-- name: session.example            (필수) 고유 이름: category.item
-- category: 세션/접속                (필수) 리포트 그룹
-- profile: daily                   daily | weekly | monthly (기본 daily)
-- gp: 6,7                          지원 GPDB 메이저 (기본 6,7)
-- requires: relation:s.n column:s.n.c function:s.n   없으면 SKIP (마이너 버전 차이 대응)
-- default: warn_pct=70 crit_pct=90  임계치 기본값 -> SQL 에서 :warn_pct 로 사용 (conf 의 TH_warn_pct 로 덮어쓰기)
-- db: gpcc                         GPCC 이력 DB 로 실행 ({{SRC}} 등 placeholder 사용 가능)
-- gpcc_needs: tsubmit skew_cpu     필요한 GPCC 논리 컬럼 (없으면 SKIP)
```

- 본문은 **SELECT 하나**, 끝에 세미콜론 금지, 결과 컬럼은 정확히 6개:
  `severity(OK|WARN|CRIT|SKIP|ERROR), message, value, threshold, recommendation, evidence`
- GPDB 6/7 SQL 이 다르면 `이름.gp6.sql` / `이름.gp7.sql` 로 분리 (예: `24_session_waiting.*`)
- 비밀번호 마스킹: `{{PWD_RE}}`, `{{PWD_REPL}}` (예: `regexp_replace(query, {{PWD_RE}}, {{PWD_REPL}}, 'gi')`)
- 프로그램은 조회만 합니다. VACUUM/kill 등은 권고 문구로만 출력합니다.

## 리포트 탭 추가 (sections/)

표 형태의 분석 결과는 `sections/*.sql` 로 만들고, HTML 리포트의 탭 1개가 됩니다. (점검 판정에는 포함되지 않음)
현재 제공: **Top 10 쿼리 (실행시간 기준)** — `report.top_queries`, 분석 기간은 프로파일을 따름(daily=1일, weekly=7일, monthly=30일).
개수는 `TH_gpcc_top_queries_n` 으로 변경, `--exclude report.top_queries` 또는 `DISABLED_CHECKS` 로 제외.

```sql
-- name: report.<key>                     (필수) report. 로 시작, key 는 소문자/숫자/_
-- title: 탭 제목                          (필수)
-- columns: col_a col_b col_c             (필수) SELECT 결과 컬럼 별칭 (순서/개수 일치)
-- headers: 가|나|다                       (필수) 표시용 헤더, | 구분, columns 와 개수 일치
-- wide: col_c                            긴 텍스트 컬럼 (줄바꿈/작은 글씨)
-- resolve_oid: dbname:tbl                 tbl 컬럼의 테이블 OID 를 schema.table 로 치환 (행의 DB 에 접속해 pg_class 조회)
-- profile / gp / db / default / gpcc_needs : 점검(checks)과 동일
```

## 인프라 점검 탭 (a01~a13)

리포트의 첫 탭은 **종합결과**(점검 판정 요약)이고, 그 다음에 아래 13개 탭이 순서대로 붙습니다. 탭의 `상태` 값은 OK/WARN/CRIT 배지로 표시되며 **종합 판정/종료 코드에는 포함되지 않습니다**.

| 탭 (`report.` 이름) | 내용 | 데이터 출처 |
|---|---|---|
| a01_cluster_summary | 전체 클러스터 상태 요약 (버전, 가동시간, standby, down/role/sync, 세션) | 카탈로그 |
| a02_segment_history | 세그먼트 설정 + 최근 N일 구성 변경(down) 이력 | gp_segment_configuration, gp_configuration_history |
| a03_disk_usage | 세그먼트/마스터 데이터 디렉터리 기준 디스크 사용량 | OS: `df -Pk $GP_SEG_DATADIR` |
| a04_cpu_load | 호스트별 Load 평균 (코어 수 대비) | OS: `/proc/loadavg` |
| a05_memory_swap | 호스트별 메모리/Swap 사용량 | OS: `free -m` |
| a06_oom_syslog | OOM Killer / 커널 오류 발생 여부 | OS: `dmesg` |
| a07_ntp_sync | NTP 동기화 여부/오프셋 | OS: `chronyc` / `ntpq` / `timedatectl` |
| a08_database_size | 데이터베이스별 용량 | pg_database_size |
| a09_bloat_stats | Bloat 의심 테이블 / 통계 누락(ANALYZE 이력 없음) 테이블 | GPCC `gpmetrics.gpcc_table_info` |
| a10_data_skew | 세그먼트 간 데이터 편중 (skew 상위 N개 테이블) | GPCC `gpmetrics.gpcc_table_info` |
| a11_catalog_xid | DB별 XID age, 테이블 age(age_percent) | pg_database + GPCC `gpcc_table_info` |
| a12_catalog_integrity | 마스터-세그먼트 카탈로그 행 수 일치, 고아 레코드, 분산 정책 누락 (간이 점검) | 카탈로그 (DB별) |
| a13_orphan_files | 카탈로그에 없는 데이터 파일 후보 | pg_ls_dir / pg_stat_file (DB별) |

- **DB별(`each_db: true`)** 탭은 접속 가능한 모든 DB(template0/1, GPCC DB 제외)에 차례로 접속해 실행하고 첫 컬럼에 DB 이름을 붙입니다. 일부 DB 실패는 탭 메시지에 표시됩니다.
- **OS 탭(a03~a07)** 은 임시 *외부 웹 테이블*(`CREATE EXTERNAL WEB TEMP TABLE ... EXECUTE`)로 세그먼트 호스트에서 **읽기 전용 쉘 명령**(df/free/dmesg 등)을 실행합니다.
  - 점검 계정이 superuser 이거나 `CREATEEXTTABLE` 권한이 있어야 합니다. 이 탭들만 연결의 `default_transaction_read_only` 를 해제합니다(임시 테이블 생성 때문).
  - 명령은 gpadmin OS 계정으로 실행됩니다. 원하지 않으면 `OS_CHECKS_ENABLED=false` (탭은 SKIP).
  - primary 세그먼트 호스트와 마스터만 대상입니다. mirror 전용 호스트/디렉터리는 포함되지 않습니다.
- 임계치는 각 파일 헤더의 `-- default:` 값이며 `TH_<이름>` 으로 변경합니다 (예: `TH_disk_use_warn_pct=75`, `TH_skew_warn_pct=30`).
- a12/a13 은 SQL 로 가능한 간이 점검입니다. 전체 점검은 서버에서 `gpcheckcat` 을 사용하세요. a13 은 후보일 뿐이며 삭제하지 마세요.
- a09~a11 은 대상 DB 에 접속하지 않고 GPCC DB(`GPCC_DBNAME`)의 `gpmetrics.gpcc_table_info` 를 읽습니다(GPCC 활성 + 해당 테이블 필요, 없으면 SKIP). bloat/skew/age_percent 값의 단위는 GPCC 기준이므로 첫 실행 때 확인하고 `TH_bloat_warn`, `TH_skew_warn`, `TH_table_age_warn` 등으로 조정하세요.
- a12, a13 은 DB 수만큼 실행됩니다. 큰 클러스터에서 timeout 이 나면 해당 파일 헤더를 `-- profile: weekly` 로 바꾸세요.
- 탭 추가 문법: `-- each_db: true`, `-- gpcc_table: schema.table`(GPCC DB 에 없으면 SKIP), `-- os_table: gphc_<이름> | ALL|HOST[+MASTER] | <쉘 명령>` (`+MASTER` 는 `<이름>_m` 테이블을 추가로 생성). 출력 한 줄이 `line` 컬럼 1행이며 SQL 에서 공백 등으로 분해합니다.

## 비교 / 예측 / 조치 권고 탭

점검을 실행할 때마다 숫자 지표를 `metrics.dat` 로 저장하고(`metrics/*.sql`), 이전 실행 폴더들을 이력으로 읽어 3개 탭을 만듭니다. (DB 저장소 불필요)

| 탭 | 내용 |
|---|---|
| 이전 점검 대비 비교 | 같은 프로파일의 직전 실행과 비교: DB 크기, 디스크 여유, 세션 수, 쿼리 건수/평균/p95/최대 시간, 점검 상태 악화·개선 |
| 용량 예측 | 최근 30일 이력의 선형 추세로 30/90일 후 값, 디스크 여유가 warn/crit 임계치에 도달할 날짜 |
| 조치 권고 | 점검 결과의 조치 문구 + 진단 SQL(`advice/*.sql`: bloat→VACUUM FULL, 통계 누락→ANALYZE) + 예측/비교 이상을 우선순위(긴급/권고/참고)로 종합 |

- 이력이 쌓여야 의미가 있습니다: 예측은 최소 3회/1일 이상, 비교는 같은 프로파일의 이전 실행이 필요합니다.
- 지표 추가: `metrics/*.sql` 에 `metric label mkey value unit` 5컬럼을 반환하는 SELECT 를 추가 (예측 대상은 `lib/analyze.sh` 의 `gen_forecast`).
- 권고 규칙 추가: `advice/*.sql` 에 `priority(1~3) target action reason command` 5컬럼 SELECT.
- 끄기: `METRICS_ENABLED=false`, 또는 `--exclude report.forecast` 등. 임계치는 `conf/gphc.conf` 의 `TH_forecast_*`, `TH_compare_*`.
- 권고의 명령(VACUUM FULL 등)은 참고용이며 프로그램은 실행하지 않습니다.

## 테스트

```bash
./tests/run_tests.sh      # 가짜 psql 기반. 러너/설정/리포트/적재 로직 검증 (점검 SQL 의 실제 실행은 검증하지 않음)
```
