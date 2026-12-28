# gphc - Greenplum 정기점검 (Bash + psql)

외부 패키지 없이 `bash` + `psql` 만으로 동작합니다. (Python 의존성 없음)

# 작성한 이유 : Greenplum GPCC만으로 아쉬운 부분이 있어 다음과 같은 기능을 포함한 gphc 프로그램을 작성

1. 특정 테아블용량 예측부분이나 과거 대비 세션수, 쿼리건수, 데이터베이스 크기, 디스크 여유, 쿼리 최장 실행 시간 , 평균 처리 시간, 액티브 세션 등 과거 점검 데이터와 비교해 보고 싶었습니다.
2. 데이터베이스 별로 과거 크기와 현재 크기의 차이를 확인하고 30일 후, 90후 용량 예측을 확인합니다.
3. 트랜젝션 락이 많이 발생되는 특정 테이블의 리스트를 작성합니다.
4. 실행시간 기준으로 톱10 쿼리를 리스트를 작성합니다.
5. 엑세스 건수/누적 실행 시간 기준으로 톱10 엑세스 쿼리 리스트를 작성합니다.
6. pg_log 파일도 분석을 진행하여 어떤 문제인지 해당 로그를 취합하여 근거 형태로 보여줍니다.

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

```
$ gphc % ./gphc.sh --profile daily
2026-12-28 16:18:39 INFO GPDB 6.32.1 / profile=daily 점검 시작
종합 CRIT | CRIT 1 / ERROR 0 / WARN 3 / OK 15 / SKIP 0
리포트: /gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html
        /gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.txt
이력:   /gphc/./output/index.html
```
## 결과 확인
/gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html 을 그대로 카피하여 브라우져에 붙여넣기

<img width="1721" height="826" alt="07_스크린샷_Top10_엑세스빈도_실행시간순_테이블" src="https://github.com/user-attachments/assets/71460f4e-c9c5-4c77-b951-ebef58d8e4b8" />
<img width="1714" height="956" alt="06_스크린샷_Top10_쿼리_실행시간기준" src="https://github.com/user-attachments/assets/bc5ad284-27ee-42de-8db2-11810d30dc91" />
<img width="1719" height="811" alt="05_스크린샷_Top10_락유발쿼리" src="https://github.com/user-attachments/assets/558de810-d471-4ee1-8cdf-4a6dd46d96b0" />
<img width="1719" height="857" alt="04_스크린샷_용량예측" src="https://github.com/user-attachments/assets/848488c0-7ee1-48a3-b594-3168798a918d" />
<img width="1720" height="977" alt="03_스크린샷_이전점검대비비교" src="https://github.com/user-attachments/assets/12b074e8-e647-4e77-9dcf-7f1b235569f6" />
<img width="1721" height="854" alt="02_스크린샷_조치권고" src="https://github.com/user-attachments/assets/58244313-d542-4988-80e5-e2f02379a008" />
<img width="1717" height="1406" alt="01_스크린샷_점검결과" src="https://github.com/user-attachments/assets/40329142-61f2-4e4b-9416-3a854a3c6c95" />
