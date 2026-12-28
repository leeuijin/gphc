# shellcheck shell=bash
# 결과 파일을 Greenplum(gpadmin DB)에 한 트랜잭션으로 배치 적재 (COPY FROM STDIN)

STORE_EXPECTED_SCHEMA_VERSION=1

# 저장용 psql: 쓰기 롤, autocommit 기본(스크립트 안에서 BEGIN/COMMIT 명시)
store_psql() {
  (
    export PGHOST=${STORE_HOST:-$DB_HOST} PGPORT=${STORE_PORT:-$DB_PORT}
    export PGDATABASE=$STORE_DBNAME PGUSER=$STORE_USER PGCONNECT_TIMEOUT=$DB_CONNECT_TIMEOUT
    export PGAPPNAME=gp_healthcheck_store
    unset PGOPTIONS
    if [ -n "$STORE_PASSWORD_ENV" ]; then
      pw=${!STORE_PASSWORD_ENV-}
      [ -n "$pw" ] || { echo "환경변수 $STORE_PASSWORD_ENV 가 설정되어 있지 않습니다" >&2; exit 1; }
      export PGPASSWORD=$pw
    fi
    exec "$PSQL_BIN" -X -q -At -F "$US" -v ON_ERROR_STOP=1 "$@"
  )
}

csv_field() {  # 빈 값은 NULL(따옴표 없는 빈 필드)
  local s=$1
  if [ -z "$s" ]; then return 0; fi
  s=${s//\"/\"\"}
  printf '"%s"' "$s"
}

# 적재 대기 중인 실행 디렉터리 목록 (오래된 순)
find_pending() {
  local d
  for d in "$OUTPUT_DIR"/*/healthcheck_*/; do
    [ -d "$d" ] || continue
    d=${d%/}
    [ -f "$d/run.meta" ] && [ ! -f "$d/.loaded" ] && printf '%s\n' "$d"
  done
}

build_load_sql() {  # <run_dir> <outfile>
  local d=$1 out=$2 s=$STORE_SCHEMA rid
  rid=$(meta_get "$d" RUN_ID)
  {
    echo "BEGIN;"
    echo "COPY $s.run (run_id, report_date, profile, started_at, finished_at, gp_version, gpcc_version, tool_version, target_host, total_cnt, ok_cnt, warn_cnt, crit_cnt, skip_cnt, error_cnt, overall_severity) FROM STDIN WITH CSV;"
    {
      csv_field "$rid"; printf ','
      csv_field "$(meta_get "$d" REPORT_DATE)"; printf ','
      csv_field "$(meta_get "$d" PROFILE)"; printf ','
      csv_field "$(meta_get "$d" STARTED_AT)"; printf ','
      csv_field "$(meta_get "$d" FINISHED_AT)"; printf ','
      csv_field "$(meta_get "$d" GP_VERSION)"; printf ','
      csv_field "$(meta_get "$d" GPCC_VERSION)"; printf ','
      csv_field "$(meta_get "$d" TOOL_VERSION)"; printf ','
      csv_field "$(meta_get "$d" TARGET_HOST)"; printf ','
      printf '%s,%s,%s,%s,%s,%s,' "$(meta_get "$d" COUNT_TOTAL)" "$(meta_get "$d" COUNT_OK)" \
        "$(meta_get "$d" COUNT_WARN)" "$(meta_get "$d" COUNT_CRIT)" "$(meta_get "$d" COUNT_SKIP)" \
        "$(meta_get "$d" COUNT_ERROR)"
      csv_field "$(meta_get "$d" OVERALL)"; printf '\n'
    }
    echo '\.'
    echo "COPY $s.result (run_id, seq, check_name, category, severity, value, threshold, message, recommendation, evidence, duration_ms) FROM STDIN WITH CSV;"
    awk -F"$US" -v rid="$rid" '
      function q(s) { if (s == "") return ""; gsub(/"/, "\"\"", s); return "\"" s "\"" }
      { printf "%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n", q(rid), $1, q($2), q($3), q($4), q($5), q($6), q($7), q($8), q($9), $10 }
    ' "$d/results.dat"
    echo '\.'
    if [ "$STORE_SAVE_HTML" = true ] && [ -f "$d/report.html" ]; then
      echo "COPY $s.report_file (run_id, format, content) FROM STDIN WITH CSV;"
      awk -v rid="$rid" '
        BEGIN { printf "\"%s\",\"html\",\"", rid }
        { gsub(/"/, "\"\""); if ($0 == "\\.") $0 = "\\ ."; printf "%s%s", (NR > 1 ? "\n" : ""), $0 }
        END { print "\"" }
      ' "$d/report.html"
      echo '\.'
    fi
    echo "COMMIT;"
  } > "$out"
}

# 1건 적재. return 0=적재함/이미 있음, 1=실패, 2=스키마 문제(나머지도 중단)
store_load_dir() {
  local d=$1 rid ver exists
  rid=$(meta_get "$d" RUN_ID)
  [[ $rid =~ ^[A-Za-z0-9_-]+$ ]] || { log_warn "잘못된 RUN_ID: $d"; return 1; }

  if ! ver=$(store_psql -c "SELECT max(version) FROM $STORE_SCHEMA.schema_version" 2>"$WORK/err_store"); then
    log_warn "저장소 접속/스키마 확인 실패 ($STORE_SCHEMA.schema_version 없으면 sql/init_store.sql 을 먼저 실행): $(first_line "$WORK/err_store")"
    return 2
  fi
  if [ "$ver" != "$STORE_EXPECTED_SCHEMA_VERSION" ]; then
    log_warn "저장소 스키마 버전 불일치: DB=$ver, 프로그램=$STORE_EXPECTED_SCHEMA_VERSION"
    return 2
  fi
  if ! exists=$(store_psql -c "SELECT count(*) FROM $STORE_SCHEMA.run WHERE run_id = '$rid'" 2>"$WORK/err_store"); then
    log_warn "run 조회 실패: $(first_line "$WORK/err_store")"; return 1
  fi
  if [ "$exists" != 0 ]; then
    log_info "이미 적재된 run_id $rid - 건너뜀"
    : > "$d/.loaded"; return 0
  fi

  build_load_sql "$d" "$WORK/load.sql"
  # BEGIN..COMMIT 이 한 파일 -> 오류 시 ON_ERROR_STOP 으로 종료, 세션 종료로 롤백
  if store_psql -f "$WORK/load.sql" >/dev/null 2>"$WORK/err_store"; then
    : > "$d/.loaded"      # 커밋 성공 후에만 표시
    return 0
  fi
  log_warn "적재 실패 $d: $(first_line "$WORK/err_store")"
  return 1
}

# 미적재 전체 적재. STORE_OK / STORE_FAIL 에 건수 설정
store_load_pending() {
  STORE_OK=0; STORE_FAIL=0
  local d rc pend
  pend=$(find_pending)
  [ -n "$pend" ] || return 0
  while IFS= read -r d; do
    store_load_dir "$d"; rc=$?
    case $rc in
      0) STORE_OK=$((STORE_OK + 1)) ;;
      1) STORE_FAIL=$((STORE_FAIL + 1)) ;;
      2) STORE_FAIL=$((STORE_FAIL + 1)); break ;;
    esac
  done <<< "$pend"
}

store_purge() {
  [ "${STORE_RETENTION_DAYS:-0}" -gt 0 ] 2>/dev/null || return 0
  local s=$STORE_SCHEMA n=$STORE_RETENTION_DAYS
  if store_psql -c "BEGIN; DELETE FROM $s.result WHERE run_id IN (SELECT run_id FROM $s.run WHERE report_date < current_date - $n); DELETE FROM $s.report_file WHERE run_id IN (SELECT run_id FROM $s.run WHERE report_date < current_date - $n); DELETE FROM $s.run WHERE report_date < current_date - $n; COMMIT;" >/dev/null 2>"$WORK/err_store"; then
    log_info "보존기간(${n}일) 초과 이력 정리 완료"
  else
    log_warn "이력 정리 실패: $(first_line "$WORK/err_store")"
  fi
}
