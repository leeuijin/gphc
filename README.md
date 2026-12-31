# gphc - Greenplum 정기점검 (Bash + psql)

# 보완된 내용 (2026.12.30 )

- 리포트 결과 사용자 매뉴얼 sorting 가능
- 요약/상세 pdf 출력 가능
- 세그먼트 다운 이력 정보 취합
- 시스템 OOM 발생 히스토리 취합
- 트랜잭션(XID) Age 체크
- 시스템 카탈로그 무결성 체크
- Orphaned Files 체크

외부 패키지 없이 `bash` + `psql` 만으로 동작합니다. (Python 의존성 없음)

# 작성한 이유 : Greenplum GPCC만으로 아쉬운 부분이 있어 다음과 같은 기능을 포함한 gphc 프로그램을 작성
@@ -46,59 +56,6 @@ DB 적재(`STORE_ENABLED=true`)는 파일 저장 이후 **미적재 실행 전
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

ul018219@FTJVDJWVMJ gphc % ./gphc.sh
2026-12-31 09:39:33 INFO GPDB 6.32.1 / profile=daily 점검 시작
종합 WARN | CRIT 0 / ERROR 0 / WARN 6 / OK 13 / SKIP 0
리포트: /Users/ul018219/workspace/gphc/./output/2026-12-31/healthcheck_daily_093933_18008/report.html
        /Users/ul018219/workspace/gphc/./output/2026-12-31/healthcheck_daily_093933_18008/report.txt
이력:   /Users/ul018219/workspace/gphc/./output/index.html

## 리포트 확인

<img width="1712" height="1298" alt="스크린샷 2026-12-31 오후 2 30 29" src="https://github.com/user-attachments/assets/9f526ee4-7583-4e99-9a65-9341b3d5df9a" />
<img width="1711" height="902" alt="스크린샷 2026-12-31 오후 2 30 50" src="https://github.com/user-attachments/assets/de420966-053f-4d3f-8099-60ad2cf5eabf" />
<img width="1717" height="951" alt="스크린샷 2026-12-31 오후 2 31 15" src="https://github.com/user-attachments/assets/9f514734-ab9b-4a91-8bbb-7c84e3d91a86" />
<img width="1709" height="998" alt="스크린샷 2026-12-31 오후 2 31 44" src="https://github.com/user-attachments/assets/1785ba2e-4756-4cbf-a4cc-e170bc5ebc73" />

