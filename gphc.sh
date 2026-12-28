#!/usr/bin/env bash

export $DB_PASSWORD_ENV='changeme'

# Greenplum 정기점검 (Bash + psql)
#
#   ./gphc.sh --profile daily
#   ./gphc.sh --profile weekly --only storage --no-store
#   ./gphc.sh --list
#   ./gphc.sh --gpcc-discover      # GPCC 이력 DB 실제 스키마 진단
#   ./gphc.sh --load-pending       # 점검 없이 미적재 결과만 DB 적재
#   ./gphc.sh --history            # 점검 이력 화면(output/index.html) 재생성
#
# 종료 코드: 0=OK, 1=WARN, 2=CRIT 또는 ERROR, 3=실행 불가(설정/접속/버전 오류)

# `sh gphc.sh` 처럼 bash 가 아니거나 POSIX 모드로 실행되면 bash 로 다시 실행한다.
# (이 블록은 POSIX sh 문법만 사용해야 한다)
if [ -z "${BASH_VERSION:-}" ] || (set -o | grep -q 'posix[[:space:]]*on'); then
  if command -v bash >/dev/null 2>&1; then
    exec bash "$0" "$@"
  fi
  echo "오류: bash 가 필요합니다" >&2
  exit 3
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
. "$ROOT/lib/conf.sh"
. "$ROOT/lib/db.sh"
. "$ROOT/lib/runner.sh"
. "$ROOT/lib/analyze.sh"
. "$ROOT/lib/report.sh"
. "$ROOT/lib/store.sh"
. "$ROOT/lib/history.sh"

usage() {
  cat <<EOF
사용법: $0 [옵션]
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
EOF
}

PROFILE=daily
CONF="$ROOT/conf/gphc.conf"
ONLY=""; EXCLUDE=""; MODE=run; NO_STORE=0
while [ $# -gt 0 ]; do
  case $1 in
    --config)   [ $# -ge 2 ] || die "--config 값 필요"; CONF=$2; shift 2;;
    --profile)  [ $# -ge 2 ] || die "--profile 값 필요"; PROFILE=$2; shift 2;;
    --only)     [ $# -ge 2 ] || die "--only 값 필요"; ONLY="${ONLY:+$ONLY,}$2"; shift 2;;
    --exclude)  [ $# -ge 2 ] || die "--exclude 값 필요"; EXCLUDE="${EXCLUDE:+$EXCLUDE,}$2"; shift 2;;
    --list)     MODE=list; shift;;
    --no-store) NO_STORE=1; shift;;
    --load-pending) MODE=load; shift;;
    --gpcc-discover) MODE=discover; shift;;
    --history)  MODE=history; shift;;
    -v|--verbose) GPHC_VERBOSE=1; shift;;
    -h|--help)  usage; exit 0;;
    *) usage >&2; die "알 수 없는 옵션: $1";;
  esac
done

[ "$(profile_rank "$PROFILE")" -ge 0 ] || die "--profile 은 daily/weekly/monthly 중 하나여야 합니다: $PROFILE"

if [ "$MODE" = list ]; then
  print_check_list
  exit 0
fi

set_defaults
load_conf "$CONF"
validate_conf
setup_work
init_conn_env

case $OUTPUT_DIR in /*) ;; *) OUTPUT_DIR="$PWD/$OUTPUT_DIR";; esac

if [ "$MODE" = history ]; then
  [ -d "$OUTPUT_DIR" ] || die "출력 디렉터리가 없습니다: $OUTPUT_DIR"
  make_history_index || die "이력 화면 생성 실패"
  echo "점검 이력 화면: $OUTPUT_DIR/index.html"
  exit 0
fi

if [ "$MODE" = discover ]; then
  set_common_placeholders
  DISC_DIR="$OUTPUT_DIR/$(date +%F)"
  DISC_FILE="$DISC_DIR/gpcc_discover_$(date +%H%M%S).txt"
  mkdir -p "$DISC_DIR" || die "출력 디렉터리를 만들 수 없습니다: $DISC_DIR"
  {
    echo "# gpcc-discover $(date '+%Y-%m-%d %H:%M:%S') / 대상: $DB_HOST:$DB_PORT / GPCC DB: $GPCC_DBNAME"
    gpcc_discover
  } > "$DISC_FILE" 2>&1
  disc_rc=$?
  cat "$DISC_FILE"
  make_discover_html "$DISC_FILE" "${DISC_FILE%.txt}.html"
  echo
  echo "진단 결과 파일: $DISC_FILE"
  echo "               ${DISC_FILE%.txt}.html"
  exit $disc_rc
fi

if [ "$MODE" = load ]; then
  [ "$STORE_ENABLED" = true ] || die "STORE_ENABLED 가 false 입니다"
  store_load_pending
  echo "DB 적재: 성공 ${STORE_OK}건 / 실패 ${STORE_FAIL}건"
  [ "$STORE_FAIL" -eq 0 ] && exit 0 || exit 3
fi

# ------------------------------------------------------------------ 점검 실행
detect_version
resolve_version

RUN_ID="$(date +%Y%m%d%H%M%S)_$$_$RANDOM"
REPORT_DATE=$(date +%F)
STARTED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z' | sed -E 's/([+-][0-9]{2})([0-9]{2})$/\1:\2/')
RUN_DIR="$OUTPUT_DIR/$REPORT_DATE/healthcheck_${PROFILE}_$(date +%H%M%S)_${RUN_ID##*_}"
mkdir -p "$RUN_DIR" || die "출력 디렉터리를 만들 수 없습니다: $RUN_DIR"
RESULTS_FILE="$RUN_DIR/results.dat"
: > "$RESULTS_FILE"

log_info "GPDB $GP_FULL / profile=$PROFILE 점검 시작"
run_all
run_sections
run_metrics        # 지표 수집 (이력 비교/예측용)
run_advice_sql     # 진단 권고 SQL
run_analysis       # 비교/예측/조치 권고 탭

write_meta "$RUN_DIR"          # 결과/리포트 파일 작성 후 마지막에 run.meta (완성 표시)
make_reports "$RUN_DIR"
make_history_index || log_warn "이력 화면 생성 실패"

echo "종합 $(meta_get "$RUN_DIR" OVERALL) | CRIT $(meta_get "$RUN_DIR" COUNT_CRIT) / ERROR $(meta_get "$RUN_DIR" COUNT_ERROR) / WARN $(meta_get "$RUN_DIR" COUNT_WARN) / OK $(meta_get "$RUN_DIR" COUNT_OK) / SKIP $(meta_get "$RUN_DIR" COUNT_SKIP)"
echo "리포트: $RUN_DIR/report.html"
echo "        $RUN_DIR/report.txt"
echo "이력:   $OUTPUT_DIR/index.html"

if [ "$STORE_ENABLED" = true ] && [ "$NO_STORE" = 0 ]; then
  store_load_pending
  if [ "$STORE_OK" -gt 0 ] || [ "$STORE_FAIL" -gt 0 ]; then
    echo "DB 적재: 성공 ${STORE_OK}건 / 실패 ${STORE_FAIL}건"
  fi
  [ "$STORE_FAIL" -eq 0 ] && store_purge
fi

case $(meta_get "$RUN_DIR" OVERALL) in
  OK) exit 0;; WARN) exit 1;; *) exit 2;;
esac
