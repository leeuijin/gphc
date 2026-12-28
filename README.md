# gphc

Readme.txt

Greenplum GPCC에서 가장 아쉬운 부분이 있어 다음과 같은 기능을 포함한 gphc 프로그램을 작성해보았습니다.

1. 특정 테아블용량 예측부분이나 과거 대비 세션수, 쿼리건수, 데이터베이스 크기, 디스크 여유, 쿼리 최장 실행 시간 , 평균 처리 시간, 액티브 세션 등 과거 점검 데이터와 비교해 보고 싶었습니다.
2. 데이터베이스 별로 과거 크기와 현재 크기의 차이를 확인하고 30일 후, 90후 용량 예측을 확인합니다.
3. 트랜젝션 락이 많이 발생되는 특정 테이블의 리스트를 작성합니다.
4. 실행시간 기준으로 톱10 쿼리를 리스트를 작성합니다.
5. 엑세스 건수/누적 실행 시간 기준으로 톱10 엑세스 쿼리 리스트를 작성합니다.
6. pg_log 파일도 분석을 진행하여 어떤 문제인지 해당 로그를 취합하여 근거 형태로 보여줍니다.

해당 프로그램은 원격지의 linux 서버 또는 Master 노드에서 실행 가능합니다.

실행하는 방법

tar -xvf gphc.tar 
cd gphc
./conf/gphc.conf 수정 

ex)
ul018219@FTJVDJWVMJ conf % cat gphc.conf
# Greenplum 정기점검 설정 (KEY=VALUE).
# 이 파일은 source 되지 않고 한 줄씩 파싱됩니다. 값에 공백이 있으면 따옴표로 감싸세요.
# 허용 키 접두사: GP_ GPCC_ DB_ STORE_ OUTPUT_ DISABLED_ TH_ PSQL_BIN

# ---- Greenplum 버전 (메이저만 분기. 마이너 차이는 객체 존재 확인 후 SKIP)
GP_VERSION=auto                  # auto | 6 | 7
GP_STRICT_VERSION_CHECK=true     # true: 지정값/감지값 불일치, 불가능한 GPCC 조합이면 중단

# ---- GPCC 이력(gpperfmon DB) 기반 문제 쿼리 분석
GPCC_ENABLED=true                # GPCC 를 쓰지 않으면 false (GPDB 7 은 현재 false 로 설정)
GPCC_VERSION=auto                # auto | 6   (기준 6.15, 7 미지원)
GPCC_SCHEMA=auto                 # auto | gpmetrics | gpperfmon (auto: 컬럼 감지)
GPCC_DBNAME=gpperfmon            # 점검 계정(DB_USER)이 이 DB 를 읽을 수 있어야 함
GPCC_RETENTION_DAYS=30           # 분석에 필요한 보존기간
GPCC_STATEMENT_TIMEOUT_SEC=300
GPCC_FAILED_STATUSES="ABORT,ERROR,CANCELING,CANCELED,CANCELLED"   # ./gphc.sh --gpcc-discover 로 실제 값 확인
GPCC_COMPAT_6="6"                # GPCC 메이저 6 -> 호환 GPDB 메이저 (공식 호환표 확인 후 수정)

# ---- 점검 대상 접속 (읽기 전용 점검)
DB_HOST=100.100.100.100
DB_PORT=5432
DB_NAME=postgres                 # DB 단위 점검(storage.top_tables 등) 대상 DB
DB_USER=gpmon
DB_PASSWORD_ENV="changeme"       # 비밀번호를 담은 환경변수 이름 (비우면 ~/.pgpass 사용)
DB_CONNECT_TIMEOUT=10
DB_STATEMENT_TIMEOUT_SEC=60

# ---- 결과 저장: 로컬 파일은 항상 저장, DB 적재는 선택
OUTPUT_DIR=./output
STORE_ENABLED=false              # sql/init_store.sql 실행 후 true
STORE_DBNAME=gpadmin
STORE_SCHEMA=healthcheck
STORE_HOST=100.100.100.100         # 비우면 DB_HOST
STORE_PORT=5432                  # 비우면 DB_PORT
STORE_USER=gpadmin          	 # 쓰기 전용 롤 (점검용 계정과 분리)
STORE_PASSWORD_ENV="changeme"
STORE_SAVE_HTML=true
STORE_RETENTION_DAYS=0           # 0 이면 삭제하지 않음

# ---- 실행 제어
DISABLED_CHECKS=""               # 예: "storage.top_tables cluster.config_history"
PSQL_BIN=psql                    # psql 이 PATH 에 없으면 전체 경로 (예: /usr/local/greenplum-db/bin/psql)

# ---- 임계치 (TH_<이름>=값, 숫자만). 미지정 시 각 점검 SQL 헤더의 기본값 사용.
# 첫 2~4주 베이스라인 수집 후 조정 권장.
# TH_connection_warn_pct=70
# TH_connection_crit_pct=90
# TH_long_query_warn_min=30
# TH_long_query_crit_min=120
# TH_idle_in_xact_warn_min=10
# TH_idle_in_xact_crit_min=60
# TH_waiting_warn_sec=60
# TH_waiting_crit_sec=600
# TH_prepared_xact_warn_min=5
# TH_prepared_xact_crit_min=60
# TH_xid_age_warn=1000000000
# TH_xid_age_crit=1500000000
# TH_restart_warn_hours=24
# TH_disk_free_gb_warn=100
# TH_disk_free_gb_crit=30
# TH_workfile_gb_warn=20
# TH_workfile_gb_crit=100
# TH_top_tables_n=20
# TH_gpcc_top_n=20
# TH_gpcc_long_query_warn_min=30
# TH_gpcc_long_query_crit_min=120
# TH_gpcc_fail_rate_crit_pct=5
# TH_gpcc_chronic_count=10
# TH_gpcc_queue_wait_warn_sec=60
# TH_gpcc_queue_wait_crit_sec=600
# TH_gpcc_cpu_skew_min=50
# TH_gpcc_skew_min_duration_sec=60
# TH_gpcc_regression_ratio=3
# TH_gpcc_regression_min_avg_sec=30
# TH_gpcc_regression_min_count=3
# TH_gpcc_regression_floor_sec=10

# --- 이전 점검 비교 / 용량 예측 / 조치 권고 (METRICS_ENABLED=true 일 때) ---
# 이력은 OUTPUT_DIR 의 이전 실행 결과를 사용합니다. 예측하려면 daily 를 하루 1회 이상 꾸준히 실행하세요.
# TH_compare_warn_pct=30          # 이전 대비 증감률이 이 값 이상이면 급증/급감으로 표시
# TH_compare_rows=60
# TH_forecast_window_days=30      # 예측에 사용할 최근 이력 기간(일)
# TH_forecast_min_points=3        # 최소 데이터 점 수
# TH_forecast_min_span_days=1     # 이력 최소 기간(일)
# TH_forecast_crit_days=14        # 디스크 crit 도달이 이 일수 이내면 "위험"
# TH_forecast_warn_days=30        # 이 일수 이내면 "주의"
# TH_advice_n=20                  # 진단 SQL(bloat/통계 누락)별 최대 건수
# TH_advice_rows=50
# TH_gpcc_top_queries_n=10

ul018219@FTJVDJWVMJ gphc % ./gphc.sh --help
사용법: ./gphc.sh [옵션]
  --config <파일>      설정 파일 (기본: conf/gphc.conf)
  --profile <p>        daily | weekly | monthly (기본 daily)
  --only <이름>        실행할 항목/카테고리 (예: cluster, storage.disk_free). 여러 번/콤마 지정 가능
  --exclude <이름>     제외할 항목/카테고리
  --list               점검 항목 목록
  --no-store           DB 적재 안 함 (파일만 저장)
  --load-pending       미적재 결과 파일만 DB 에 적재
  --gpcc-discover      GPCC 이력 DB 스키마 진단 출력
  --history            점검 이력 화면(OUTPUT_DIR/index.html) 재생성
  -v, --verbose        상세 로그
  -h, --help           도움말

실행 예)
./gphc.sh --profile daily (기본 daily)
./gphc.sh --profile weekly (기본 daily)
./gphc.sh --profile monthly (기본 daily)

결과 확인

ul018219@FTJVDJWVMJ gphc % ./gphc.sh --profile daily
2026-12-28 16:18:39 INFO GPDB 6.32.1 / profile=daily 점검 시작
종합 CRIT | CRIT 1 / ERROR 0 / WARN 3 / OK 15 / SKIP 0
리포트: /Users/ul018219/workspace/gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html
        /Users/ul018219/workspace/gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.txt
이력:   /Users/ul018219/workspace/gphc/./output/index.html

/Users/ul018219/workspace/gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html 을 그대로 카피하여 브라우져에 붙여넣기




