# shellcheck shell=bash
# psql 래퍼, 버전 감지, 객체 존재 확인, GPCC 스키마 감지

US=${US:-$'\037'}

init_conn_env() {
  command -v "$PSQL_BIN" >/dev/null 2>&1 || die "psql 을 찾을 수 없습니다 (PSQL_BIN=$PSQL_BIN). psql 클라이언트를 설치하거나, Greenplum 서버에서 'source <GPHOME>/greenplum_path.sh' 후 실행하거나, conf 의 PSQL_BIN 에 전체 경로를 지정하세요"
  export PGHOST=$DB_HOST PGPORT=$DB_PORT PGUSER=$DB_USER PGDATABASE=$DB_NAME
  export PGCONNECT_TIMEOUT=$DB_CONNECT_TIMEOUT PGAPPNAME=gp_healthcheck
  # libpq 12+ 가 구버전 서버(GPDB 6)에 GSS 암호화를 먼저 시도하다 실패하는 것을 방지 (구버전 libpq 는 무시)
  export PGGSSENCMODE=${PGGSSENCMODE:-disable}
  if [ -n "$DB_PASSWORD_ENV" ]; then
    local pw=${!DB_PASSWORD_ENV-}
    [ -n "$pw" ] || die "환경변수 $DB_PASSWORD_ENV 가 설정되어 있지 않습니다 (DB_PASSWORD_ENV)"
    export PGPASSWORD=$pw
  fi
  CHECK_PGOPTIONS="-c default_transaction_read_only=on -c statement_timeout=$((DB_STATEMENT_TIMEOUT_SEC * 1000))"
  GPCC_PGOPTIONS="-c default_transaction_read_only=on -c statement_timeout=$((GPCC_STATEMENT_TIMEOUT_SEC * 1000))"
}

# 점검용 psql: 읽기 전용 + statement_timeout
pq() {
  PGOPTIONS="$CHECK_PGOPTIONS" "$PSQL_BIN" -X -q -At -F "$US" -v ON_ERROR_STOP=1 "$@"
}

# GPCC 이력 DB 용 psql
pq_gpcc() {
  PGDATABASE="$GPCC_DBNAME" PGOPTIONS="$GPCC_PGOPTIONS" \
    "$PSQL_BIN" -X -q -At -F "$US" -v ON_ERROR_STOP=1 "$@"
}

# stderr 파일이 연결 문제인지
is_conn_error() {
  grep -qiE 'could not connect|connection refused|server closed the connection|connection to server .* failed|no route to host|timeout expired|could not translate host|terminating connection|connection .* lost' "$1" 2>/dev/null
}

first_line() { head -1 "$1" 2>/dev/null | cut -c1-300; }

# ---------------------------------------------------------------- 버전
detect_version() {
  local out re
  out=$(pq -c "SELECT version()" 2>"$WORK/err") || die "DB 접속 실패: $(first_line "$WORK/err")"
  re='Greenplum Database ([0-9]+)\.([0-9]+)\.([0-9]+)'
  [[ $out =~ $re ]] || die "Greenplum 버전을 인식할 수 없습니다 (Cloudberry 등 파생 제품 미지원): $out"
  GP_MAJOR=${BASH_REMATCH[1]}
  GP_FULL="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
  case $GP_MAJOR in 6|7) ;; *) die "지원하지 않는 Greenplum 메이저 버전: $GP_MAJOR (지원: 6, 7)";; esac
}

# config 와 정합성 확인. 경고는 VERSION_WARNINGS 에 줄바꿈으로 누적.
resolve_version() {
  VERSION_WARNINGS=""
  local msg gpcc_major allowed var
  if [ "$GP_VERSION" != auto ] && [ "$GP_VERSION" != "$GP_MAJOR" ]; then
    msg="설정 GP_VERSION=$GP_VERSION 이지만 실제 감지된 버전은 $GP_FULL 입니다"
    if [ "$GP_STRICT_VERSION_CHECK" = true ]; then die "$msg"; fi
    VERSION_WARNINGS+="$msg (감지값 사용)"$'\n'
  fi
  if [ "$GPCC_ENABLED" = true ]; then
    gpcc_major=$GPCC_VERSION
    [ "$gpcc_major" = auto ] && gpcc_major=6
    var="GPCC_COMPAT_$gpcc_major"
    allowed=${!var-}
    if [ -n "$allowed" ] && ! in_list "$GP_MAJOR" "$allowed"; then
      msg="GPCC $gpcc_major 는 GPDB [$allowed] 와만 호환되도록 설정되어 있습니다 (현재 GPDB $GP_MAJOR). GPCC 미사용 시 GPCC_ENABLED=false, 호환표가 다르면 $var 수정"
      if [ "$GP_STRICT_VERSION_CHECK" = true ]; then die "$msg"; fi
      VERSION_WARNINGS+="$msg"$'\n'
    fi
  fi
}

# ---------------------------------------------------------------- 객체 존재 확인
# spec: relation:schema.name | column:schema.name.col | function:schema.name
# 충족하면 빈 문자열, 아니면 사유를 stdout 으로. 연결 오류는 "CONNERR:..." 로 반환.
cap_compute() {
  local spec=$1 kind target s n c sql out
  kind=${spec%%:*}
  target=${spec#*:}
  local re_ident='^[A-Za-z0-9_]+$'
  IFS=. read -r s n c <<< "$target"
  [[ $s =~ $re_ident && $n =~ $re_ident ]] || { echo "잘못된 requires spec: $spec"; return 0; }
  case $kind in
    relation)
      sql="SELECT CASE WHEN count(*) = 0 THEN 'missing' WHEN bool_and(has_table_privilege(c.oid, 'SELECT')) THEN 'ok' ELSE 'denied' END FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = '$s' AND c.relname = '$n'"
      ;;
    column)
      [[ $c =~ $re_ident ]] || { echo "잘못된 requires spec: $spec"; return 0; }
      sql="SELECT CASE WHEN (SELECT count(*) FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = '$s' AND c.relname = '$n' AND a.attname = '$c' AND a.attnum > 0 AND NOT a.attisdropped) > 0 THEN 'ok' WHEN (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = '$s' AND c.relname = '$n') = 0 THEN 'missing' ELSE 'nocol' END"
      ;;
    function)
      sql="SELECT CASE WHEN count(*) = 0 THEN 'missing' ELSE 'ok' END FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = '$s' AND p.proname = '$n'"
      ;;
    *) echo "잘못된 requires spec: $spec"; return 0;;
  esac
  if ! out=$(pq -c "$sql" 2>"$WORK/err_cap"); then
    if is_conn_error "$WORK/err_cap"; then echo "CONNERR:$(first_line "$WORK/err_cap")"; else echo "$spec 확인 중 오류: $(first_line "$WORK/err_cap")"; fi
    return 0
  fi
  case $out in
    ok) echo "" ;;
    missing) if [ "$kind" = function ]; then echo "함수 $s.$n 없음"; else echo "$s.$n 없음"; fi ;;
    denied) echo "$s.$n SELECT 권한 없음" ;;
    nocol) echo "$s.$n.$c 컬럼 없음" ;;
    *) echo "$spec 확인 결과 해석 불가: $out" ;;
  esac
}

# 결과를 캐시. 충족=return 0, 미충족=return 1(+CAP_REASON)
cap_check() {
  local spec=$1 key f
  key=$(printf '%s' "$spec" | tr -c 'A-Za-z0-9' '_')
  f="$WORK/cap/$key"
  if [ ! -f "$f" ]; then
    CAP_REASON=$(cap_compute "$spec")
    case $CAP_REASON in CONNERR:*) return 1;; esac   # 연결 오류는 캐시하지 않음
    printf '%s\n' "$CAP_REASON" > "$f"
  else
    CAP_REASON=$(cat "$f")
  fi
  [ -z "$CAP_REASON" ]
}

# ---------------------------------------------------------------- GPCC
GPCC_LOGICALS="tmid ssid ccnt username db tsubmit tstart tfinish status query_hash query_text cost skew_cpu skew_rows rsqname application_name lock_seconds access_tables_info"
GPCC_REQUIRED="tstart tfinish status"

gpcc_candidates() {
  case $1 in
    username) echo "username usename user_name";;
    db) echo "db datname database";;
    *) echo "$1";;
  esac
}

gpcc_null_type() {
  case $1 in
    tsubmit|tstart|tfinish) echo timestamp;;
    cost|skew_cpu|skew_rows|lock_seconds) echo numeric;;
    access_tables_info) echo 'text[]';;
    *) echo text;;
  esac
}

# 공통 placeholder (비밀번호 마스킹). 모든 점검에서 사용 가능.
set_common_placeholders() {
  PH_PWD_RE="E'(passw(?:or)?d|secret|access_key[a-z_]*)([[:space:]]*(?:=|to)?[[:space:]]*)''[^'']*'''"
  PH_PWD_REPL="E'\\\\1\\\\2''***'''"
  PH_NAMES="PWD_RE PWD_REPL"
}

# GPCC 소스 감지. return 0=사용 가능, 1=SKIP 사유(GPCC_MSG), 2=ERROR 사유(GPCC_MSG)
gpcc_init() {
  if [ "${GPCC_INIT_DONE:-0}" = 1 ]; then return "$GPCC_INIT_RC"; fi
  GPCC_INIT_DONE=1; GPCC_INIT_RC=0; GPCC_MSG=""
  if [ "$GPCC_ENABLED" != true ]; then GPCC_INIT_RC=1; GPCC_MSG="GPCC_ENABLED=false"; return 1; fi

  local colsfile="$WORK/gpcc_cols"
  if ! pq_gpcc -c "SELECT table_schema || '.' || table_name || '.' || lower(column_name) FROM information_schema.columns WHERE table_schema IN ('gpmetrics', 'gpperfmon') AND table_name IN ('gpcc_queries_history', 'queries_history') ORDER BY table_schema, table_name, ordinal_position" >"$colsfile" 2>"$WORK/err_gpcc"; then
    GPCC_INIT_RC=2; GPCC_MSG="GPCC DB($GPCC_DBNAME) 접속/조회 실패: $(first_line "$WORK/err_gpcc")"; return 2
  fi

  local cand schema table l n found missing notes="" ev
  for cand in gpmetrics.gpcc_queries_history gpperfmon.queries_history; do
    schema=${cand%%.*}; table=${cand#*.}
    if [ "$GPCC_SCHEMA" != auto ] && [ "$GPCC_SCHEMA" != "$schema" ]; then continue; fi
    if ! grep -q "^$cand\\." "$colsfile"; then notes+="$cand 없음/권한 없음; "; continue; fi
    GPCC_MAPPED=""; GPCC_UNMAPPED=""; GPCC_TABLE_COLS=$(grep "^$cand\\." "$colsfile" | sed "s/^$cand\\.//" | tr '\n' ',')
    for l in $GPCC_LOGICALS; do
      found=""
      for n in $(gpcc_candidates "$l"); do
        if grep -qx "$cand.$n" "$colsfile"; then found=$n; break; fi
      done
      if [ -n "$found" ]; then
        printf -v "GPCC_COL_$l" '%s' "\"$found\""
        printf -v "GPCC_HAS_$l" '%s' 1
        GPCC_MAPPED+="$l=$found "
      else
        printf -v "GPCC_COL_$l" '%s' "NULL::$(gpcc_null_type "$l")"
        printf -v "GPCC_HAS_$l" '%s' 0
        GPCC_UNMAPPED+="$l "
      fi
    done
    missing=""
    for l in $GPCC_REQUIRED; do
      n="GPCC_HAS_$l"; [ "${!n}" = 1 ] || missing+="$l "
    done
    if [ -n "$missing" ]; then notes+="$cand 필수 컬럼 없음: $missing; "; continue; fi

    GPCC_SOURCE="$schema.$table"
    PH_SRC="\"$schema\".\"$table\""
    PH_TSTART=$GPCC_COL_tstart; PH_TFINISH=$GPCC_COL_tfinish; PH_TSUBMIT=$GPCC_COL_tsubmit
    PH_STATUS=$GPCC_COL_status; PH_USER=$GPCC_COL_username; PH_COST=$GPCC_COL_cost
    PH_SKEW_CPU=$GPCC_COL_skew_cpu; PH_SKEW_ROWS=$GPCC_COL_skew_rows; PH_RSQ=$GPCC_COL_rsqname
    PH_DB=$GPCC_COL_db; PH_APP=$GPCC_COL_application_name; PH_SSID=$GPCC_COL_ssid; PH_CCNT=$GPCC_COL_ccnt
    PH_LOCKSEC=$GPCC_COL_lock_seconds; PH_ACCTBL=$GPCC_COL_access_tables_info
    ev=""
    for l in tfinish tstart tsubmit; do
      n="GPCC_HAS_$l"; [ "${!n}" = 1 ] || continue
      n="GPCC_COL_$l"; ev+="${ev:+, }${!n}"
    done
    PH_EVENT="COALESCE($ev)"
    PH_DUR="extract(epoch FROM ($PH_TFINISH - $PH_TSTART))"
    if [ "$GPCC_HAS_tsubmit" = 1 ]; then PH_WAIT="extract(epoch FROM ($PH_TSTART - $PH_TSUBMIT))"; else PH_WAIT="NULL::numeric"; fi
    if [ "$GPCC_HAS_query_text" = 1 ]; then PH_SAMPLE="left($GPCC_COL_query_text, 300)"; else PH_SAMPLE="NULL::text"; fi
    local norm=""
    if [ "$GPCC_HAS_query_text" = 1 ]; then
      norm="md5(regexp_replace(regexp_replace(left($GPCC_COL_query_text, 2000), '''[^'']*''', '?', 'g'), '[0-9]+', '?', 'g'))"
    fi
    if [ "$GPCC_HAS_query_hash" = 1 ]; then
      if [ -n "$norm" ]; then
        PH_PATTERN="COALESCE(NULLIF($GPCC_COL_query_hash::text, '0'), $norm)"
      else
        PH_PATTERN="COALESCE(NULLIF($GPCC_COL_query_hash::text, '0'), '0')"
      fi
    elif [ -n "$norm" ]; then
      PH_PATTERN=$norm
    else
      PH_PATTERN="'unknown'"
    fi
    # 점검 프로그램 자신의 쿼리 제외 조건 (application_name 또는 래퍼의 /*gphc*/ 마커)
    PH_NOSELF="coalesce($PH_APP::text, '') NOT IN ('gp_healthcheck', 'gphc')"
    if [ "$GPCC_HAS_query_text" = 1 ]; then
      PH_NOSELF="$PH_NOSELF AND coalesce($GPCC_COL_query_text, '') NOT LIKE '%/*gphc*/%' AND coalesce($GPCC_COL_query_text, '') NOT LIKE '%coalesce(t.severity::text%'"
    fi
    PH_MAPPING="source=$GPCC_SOURCE mapped: ${GPCC_MAPPED}/ unmapped: ${GPCC_UNMAPPED}"
    PH_NAMES="$PH_NAMES SRC TSTART TFINISH TSUBMIT STATUS USER COST SKEW_CPU SKEW_ROWS RSQ DB APP SSID CCNT EVENT DUR WAIT SAMPLE PATTERN NOSELF LOCKSEC ACCTBL MAPPING"
    return 0
  done
  GPCC_INIT_RC=1
  GPCC_MSG="GPCC 쿼리 이력 테이블을 사용할 수 없음 (${notes%; }). './gphc.sh --gpcc-discover' 로 실제 스키마를 확인하세요"
  return 1
}

# 진단 출력
gpcc_discover() {
  echo "== GPCC DB($GPCC_DBNAME) 스키마 진단 =="
  local out
  if ! out=$(pq_gpcc -c "SELECT table_schema || '.' || table_name || ' : ' || column_name || ' (' || data_type || ')' FROM information_schema.columns WHERE table_schema IN ('gpmetrics', 'gpperfmon') ORDER BY table_schema, table_name, ordinal_position" 2>"$WORK/err_gpcc"); then
    echo "접속/조회 실패: $(first_line "$WORK/err_gpcc")"; return 3
  fi
  if [ -z "$out" ]; then
    echo "gpmetrics / gpperfmon 스키마의 테이블이 보이지 않음 (GPCC_DBNAME, 계정 권한 확인)"
  else
    printf '%s\n' "$out"
  fi
  echo
  gpcc_init
  local rc=$?
  if [ $rc -ne 0 ]; then echo "감지 결과: 사용 불가 - $GPCC_MSG"; return 0; fi
  echo "감지 결과: $GPCC_SOURCE"
  echo "  매핑된 컬럼: $GPCC_MAPPED"
  echo "  없는 논리 컬럼(해당 점검은 SKIP): ${GPCC_UNMAPPED:--}"
  local st mm
  if st=$(pq_gpcc -c "SELECT upper($PH_STATUS::text) || '=' || count(*) FROM $PH_SRC GROUP BY upper($PH_STATUS::text) ORDER BY count(*) DESC LIMIT 20" 2>"$WORK/err_gpcc"); then
    echo "  status 값 분포(전체 기간): $(printf '%s' "$st" | tr '\n' ' ')"
  else
    echo "  (status 조회 실패: $(first_line "$WORK/err_gpcc"))"
  fi
  if mm=$(pq_gpcc -c "SELECT min($PH_EVENT)::text || ' ~ ' || max($PH_EVENT)::text FROM $PH_SRC" 2>"$WORK/err_gpcc"); then
    echo "  데이터 기간: $mm"
  else
    echo "  (기간 조회 실패: $(first_line "$WORK/err_gpcc"))"
  fi
  if [ "$GPCC_HAS_access_tables_info" = 1 ]; then
    if mm=$(pq_gpcc -c "SELECT $PH_ACCTBL::text FROM $PH_SRC WHERE $PH_ACCTBL IS NOT NULL AND array_length($PH_ACCTBL, 1) > 0 ORDER BY $PH_EVENT DESC LIMIT 2" 2>"$WORK/err_gpcc"); then
      echo "  access_tables_info 샘플: ${mm:-(비어 있음)}"
    else
      echo "  (access_tables_info 샘플 조회 실패: $(first_line "$WORK/err_gpcc"))"
    fi
  fi
  return 0
}
