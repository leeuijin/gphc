# gphc - Greenplum 정기점검 (Bash + psql)

# 최근 보완된 내용 (2026.12.30 )

- 결과 sorting 가능
- 요약/상세 pdf 출력 가능
- 세그먼트 다운 이력 정보 취합
- 시스템 OOM 발생 히스토리 취합
- 트랜잭션(XID) Age 체크
- 시스템 카탈로그 무결성 체크
- Orphaned Files 체크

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
