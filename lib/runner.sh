# shellcheck shell=bash
# 점검 실행기: 헤더 파싱 -> 필터 -> 버전/객체 확인 -> SQL 렌더 -> psql 실행 -> 결과 기록

# 헤더 값 읽기: hdr <file> <key>   ( "-- key: value" 형식 )
hdr() { sed -n "s/^-- $2:[[:space:]]*//p" "$1" | head -1; }

# 실행 대상 점검 파일 목록 (현재 GP 메이저에 맞는 variant 만)
list_check_files() {
  local f base m
  for f in "$ROOT"/checks/*.sql; do
    [ -f "$f" ] || continue
    base=${f##*/}
    case $base in
      *.gp[0-9].sql)
        m=${base%.sql}; m=${m##*.gp}
        [ "$m" = "$1" ] || continue ;;
    esac
    printf '%s\n' "$f"
  done
}

# 본문(주석 제거, 끝의 세미콜론 제거) + placeholder 치환
render_body() {
  local body n var v
  body=$(grep -v '^[[:space:]]*--' "$1")
  body=${body%"${body##*[![:space:]]}"}
  body=${body%;}
  for n in $PH_NAMES; do
    var="PH_$n"; v=${!var}
    body=${body//"{{$n}}"/"$v"}
  done
  printf '%s\n' "$body"
}

# 결과를 6개 text 컬럼으로 강제하고 개행/구분자를 제거하는 래퍼를 씌워 파일로 생성
build_sql_file() {  # <check name> <body> <outfile>
  {
    echo "-- gphc:check=$1"
    cat <<'EOS'
SELECT /*gphc*/
  coalesce(t.severity::text, ''),
  replace(replace(replace(coalesce(t.message::text, ''), E'\n', ' '), E'\r', ' '), E'\x1f', ' '),
  replace(replace(replace(coalesce(t.value::text, ''), E'\n', ' '), E'\r', ' '), E'\x1f', ' '),
  replace(replace(replace(coalesce(t.threshold::text, ''), E'\n', ' '), E'\r', ' '), E'\x1f', ' '),
  replace(replace(replace(coalesce(t.recommendation::text, ''), E'\n', ' '), E'\r', ' '), E'\x1f', ' '),
  replace(replace(replace(coalesce(t.evidence::text, ''), E'\n', ' '), E'\r', ' '), E'\x1f', ' ')
FROM (
EOS
    printf '%s\n' "$2"
    echo ") t(severity, message, value, threshold, recommendation, evidence)"
  } > "$3"
}

# 헤더의 "-- default: k=v k=v" 와 TH_<k> 설정을 합쳐 psql -v 인자를 PSQL_VARS 배열에 구성
build_psql_vars() {
  PSQL_VARS=(-v "lookback_days=$LOOKBACK_DAYS" -v "gp_major=$GP_MAJOR"
             -v "failed_statuses=$GPCC_FAILED_STATUSES" -v "gpcc_retention_days=$GPCC_RETENTION_DAYS")
  local pair k v ov
  for pair in $1; do
    k=${pair%%=*}; v=${pair#*=}
    ov="TH_$k"
    if [ -n "${!ov-}" ]; then v=${!ov}; fi
    is_number "$v" || die "임계치 $k 값이 숫자가 아닙니다: $v"
    PSQL_VARS+=(-v "$k=$v")
  done
}

run_all() {
  SEQ=0
  local f name category profile gps requires defaults needs db t0 elapsed
  local body sqlfile out errf rows sev msg val thr rec ev reason abort=0 n var rc

  case $PROFILE in daily) LOOKBACK_DAYS=1;; weekly) LOOKBACK_DAYS=7;; monthly) LOOKBACK_DAYS=30;; esac
  set_common_placeholders

  if [ -n "$VERSION_WARNINGS" ]; then
    while IFS= read -r msg; do
      [ -n "$msg" ] && emit_result "framework.version" "프레임워크" WARN "" "" "$msg" "" "" 0
    done <<< "$VERSION_WARNINGS"
  fi

  while IFS= read -r f; do
    name=$(hdr "$f" name); category=$(hdr "$f" category); profile=$(hdr "$f" profile)
    gps=$(hdr "$f" gp); requires=$(hdr "$f" requires); defaults=$(hdr "$f" default)
    needs=$(hdr "$f" gpcc_needs); db=$(hdr "$f" db)
    [ -n "$profile" ] || profile=daily
    [ -n "$gps" ] || gps="6,7"
    if [ -z "$name" ]; then log_warn "헤더에 name 이 없는 점검 파일: $f"; continue; fi

    # --- 필터 ---
    [ "$(profile_rank "$PROFILE")" -ge "$(profile_rank "$profile")" ] || continue
    if [ -n "$ONLY" ] && ! name_matches "$name" "$ONLY"; then continue; fi
    if [ -n "$EXCLUDE" ] && name_matches "$name" "$EXCLUDE"; then continue; fi
    if [ -n "$DISABLED_CHECKS" ] && name_matches "$name" "$DISABLED_CHECKS"; then continue; fi

    if [ "$abort" = 1 ]; then
      emit_result "$name" "$category" ERROR "" "" "DB 연결 끊김으로 실행하지 못함" "" "" 0
      continue
    fi
    t0=$(date +%s)

    # --- GPDB 버전 ---
    if ! in_list "$GP_MAJOR" "$gps"; then
      emit_result "$name" "$category" SKIP "" "" "GPDB $GP_MAJOR 미지원 항목 (지원: $gps)" "" "" 0
      continue
    fi

    # --- 필요 객체 ---
    reason=""
    for n in $requires; do
      if ! cap_check "$n"; then reason+="${CAP_REASON}; "; fi
      case $CAP_REASON in CONNERR:*) reason=$CAP_REASON; break;; esac
    done
    case $reason in
      CONNERR:*)
        if pq -c "SELECT 1" >/dev/null 2>"$WORK/err"; then :; else
          emit_result "$name" "$category" ERROR "" "" "DB 연결 오류: ${reason#CONNERR:}" "" "" 0
          abort=1; continue
        fi ;;
    esac
    if [ -n "$reason" ]; then
      emit_result "$name" "$category" SKIP "" "" "필요 객체 없음/권한 부족: ${reason%; }" "" "" 0
      continue
    fi

    # --- GPCC 소스 ---
    if [ "$db" = gpcc ]; then
      gpcc_init
      case $? in
        1) emit_result "$name" "$category" SKIP "" "" "$GPCC_MSG" "" "" 0; continue ;;
        2) emit_result "$name" "$category" ERROR "" "" "$GPCC_MSG" "" "" 0; continue ;;
      esac
      reason=""
      for n in $needs; do
        var="GPCC_HAS_$n"
        [ "${!var-0}" = 1 ] || reason+="$n "
      done
      if [ -n "$reason" ]; then
        emit_result "$name" "$category" SKIP "" "" "$GPCC_SOURCE 에 필요한 컬럼이 없음: ${reason% } (테이블 컬럼: ${GPCC_TABLE_COLS%,})" "" "" 0
        continue
      fi
    fi

    # --- SQL 렌더링 ---
    body=$(render_body "$f")
    if [[ $body == *"{{"* ]]; then
      emit_result "$name" "$category" ERROR "" "" "치환되지 않은 placeholder 가 남아 있음: $(printf '%s' "$body" | grep -o '{{[A-Z_]*}}' | sort -u | tr '\n' ' ')" "" "" 0
      continue
    fi
    sqlfile="$WORK/check.sql"; out="$WORK/check.out"; errf="$WORK/check.err"
    build_sql_file "$name" "$body" "$sqlfile"
    build_psql_vars "$defaults"

    # --- 실행 ---
    log_debug "run $name"
    if [ "$db" = gpcc ]; then
      pq_gpcc "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"
    else
      pq "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"
    fi
    rc=$?
    elapsed=$(( ($(date +%s) - t0) * 1000 ))
    if [ "$rc" -ne 0 ]; then
      # psql 오류
      if is_conn_error "$errf"; then
        if pq -c "SELECT 1" >/dev/null 2>&1; then
          emit_result "$name" "$category" ERROR "" "" "실행 오류: $(first_line "$errf")" "" "" "$elapsed"
        else
          emit_result "$name" "$category" ERROR "" "" "DB 연결 오류: $(first_line "$errf")" "" "" "$elapsed"
          abort=1
        fi
      else
        emit_result "$name" "$category" ERROR "" "" "실행 오류: $(first_line "$errf")" "" "$(head -c 600 "$errf" | tr '\n' ' ')" "$elapsed"
      fi
      continue
    fi

    rows=0
    while IFS="$US" read -r sev msg val thr rec ev || [ -n "$sev" ]; do
      [ -n "$sev$msg" ] || continue
      rows=$((rows + 1))
      case $sev in
        OK|WARN|CRIT|SKIP|ERROR) ;;
        *) msg="점검 SQL 이 잘못된 severity 를 반환함: '$sev'"; sev=ERROR ;;
      esac
      emit_result "$name" "$category" "$sev" "$val" "$thr" "$msg" "$rec" "$ev" "$elapsed"
    done < "$out"
    if [ "$rows" -eq 0 ]; then
      emit_result "$name" "$category" ERROR "" "" "점검 결과가 비어 있음 (SQL 이 행을 반환하지 않음)" "" "" "$elapsed"
    fi
  done < <(list_check_files "$GP_MAJOR")
}

# 섹션(리포트 탭) 용 래퍼: -- columns 헤더의 컬럼 목록으로 N개 text 컬럼을 만들고 개행/구분자를 제거
build_section_sql_file() {  # <name> <columns> <body> <outfile> [setup SQL: SELECT 앞에 실행할 구문]
  local c sel="" cols=""
  for c in $2; do
    sel+="${sel:+,
  }replace(replace(replace(coalesce(t.$c::text, ''), E'\\n', ' '), E'\\r', ' '), E'\\x1f', ' ')"
    cols+="${cols:+, }$c"
  done
  {
    echo "-- gphc:check=$1"
    [ -z "${5-}" ] || printf '%s\n' "$5"
    echo "SELECT /*gphc*/"
    echo "  $sel"
    echo "FROM ("
    printf '%s\n' "$3"
    echo ") t($cols)"
  } > "$4"
}

# 섹션 헤더의 "-- os_table: <테이블명> | <범위> | <쉘 명령>" 들을 임시 외부 웹 테이블 생성 SQL 로 변환한다.
#   범위: ALL(모든 primary 세그먼트 인스턴스마다) | HOST(세그먼트 호스트마다 1회), 뒤에 +MASTER 를 붙이면
#         같은 명령을 마스터에서도 실행하는 <테이블명>_m 을 함께 만든다.
#   명령은 읽기 전용 조회 명령만 사용한다. 세그먼트에서는 GP_SEGMENT_ID, GP_SEG_DATADIR 등 환경변수가 설정된다.
#   명령의 각 출력 줄이 line 컬럼 1개 행이 된다. 명령이 실패해도 테이블 조회가 실패하지 않도록 exit 0 으로 끝낸다.
os_setup_sql() {  # <섹션 파일>
  local line rest name scope cmd esc where wheres
  while IFS= read -r line; do
    rest=${line#-- os_table:}
    name=${rest%%|*};  rest=${rest#*|}
    scope=${rest%%|*}; cmd=${rest#*|}
    name=${name//[[:space:]]/}; scope=${scope//[[:space:]]/}
    cmd=${cmd#"${cmd%%[![:space:]]*}"}
    if [[ $cmd == *"{{STANDBY_HOST}}"* ]]; then
      # standby master 호스트명을 카탈로그에서 읽어 치환 (없으면 빈 문자열). 호스트명 형식을 검증해 명령 주입을 막는다
      if [ -z "${STANDBY_HOST+x}" ]; then
        STANDBY_HOST=$(pq -c "SELECT hostname FROM gp_segment_configuration WHERE content = -1 AND role = 'm' LIMIT 1" 2>/dev/null | head -1)
        [[ -z $STANDBY_HOST || $STANDBY_HOST =~ ^[A-Za-z0-9_.-]+$ ]] || STANDBY_HOST=""
      fi
      cmd=${cmd//"{{STANDBY_HOST}}"/"\"$STANDBY_HOST\""}
    fi
    [[ $name =~ ^gphc_[a-z0-9_]+$ ]] || { log_warn "os_table 이름 형식 오류: $name"; return 1; }
    esc=${cmd//\\/\\\\}; esc=${esc//\'/\'\'}
    IFS=+ read -ra wheres <<< "$scope"
    for where in "${wheres[@]}"; do
      case $where in
        ALL)    printf "CREATE EXTERNAL WEB TEMP TABLE %s (line text) EXECUTE E'%s; exit 0' ON ALL FORMAT 'TEXT' (DELIMITER E'\\\\x01');\n" "$name" "$esc" ;;
        HOST)   printf "CREATE EXTERNAL WEB TEMP TABLE %s (line text) EXECUTE E'%s; exit 0' ON HOST FORMAT 'TEXT' (DELIMITER E'\\\\x01');\n" "$name" "$esc" ;;
        MASTER) printf "CREATE EXTERNAL WEB TEMP TABLE %s_m (line text) EXECUTE E'%s; exit 0' ON MASTER FORMAT 'TEXT' (DELIMITER E'\\\\x01');\n" "$name" "$esc" ;;
        *) log_warn "os_table 범위 오류: $where"; return 1 ;;
      esac
    done
  done < <(sed -n 's/^\(-- os_table:.*\)$/\1/p' "$1")
}

# OS 점검용 psql: 임시 외부 웹 테이블을 만들어야 하므로 이 연결에서만 읽기 전용을 해제한다 (실행 SQL 은 저장소의 섹션 파일뿐)
pq_os() {
  PGOPTIONS="-c statement_timeout=$((DB_STATEMENT_TIMEOUT_SEC * 1000))" \
    "$PSQL_BIN" -X -q -At -F "$US" -v ON_ERROR_STOP=1 "$@"
}

# 섹션 결과 기록. section_<key>.meta / section_<key>.dat
write_section_meta() {  # <key> <title> <headers> <columns> <wide> <state> <message> <rows>
  local m="$RUN_DIR/section_$1.meta" msg=$7
  msg=${msg//$'\n'/ }
  {
    echo "NAME=$1"
    echo "TITLE=$2"
    echo "HEADERS=$3"
    echo "COLUMNS=$4"
    echo "WIDE=$5"
    echo "STATE=$6"
    echo "MESSAGE=$msg"
    echo "ROWS=$8"
  } > "$m"
}

# 섹션 결과의 OID 컬럼을 실제 테이블명(schema.table)으로 치환한다.
# 헤더 "-- resolve_oid: <db컬럼>:<oid컬럼>" 지정 시 동작. OID 는 DB 별로 다르므로 행의 DB 에 접속해 pg_class 를 조회한다.
# 조회 불가/삭제된 객체는 "(OID n ...)" 로 표시한다.
resolve_section_oids() {  # <결과 파일> <columns> <db컬럼>:<oid컬럼>
  local f=$1 cols=$2 dbc=${3%%:*} oidc=${3#*:} c i=0 di=0 oi=0
  for c in $cols; do
    i=$((i + 1))
    [ "$c" = "$dbc" ] && di=$i
    [ "$c" = "$oidc" ] && oi=$i
  done
  [ "$di" -gt 0 ] && [ "$oi" -gt 0 ] || return 0
  [ -s "$f" ] || return 0
  local map="$WORK/oidmap.dat" bad="$WORK/oidmap.bad" db oids rowsf="$WORK/oidmap.pairs" res="$WORK/oidmap.res"
  : > "$map"; : > "$bad"
  # 존재하지 않는 DB(예: GPCC 이력의 db='unknown')에는 접속하지 않는다. 목록 조회 실패 시에는 점검 생략
  local alldb="$WORK/oidmap.alldb" nodb="$WORK/oidmap.nodb"
  : > "$nodb"
  if pq -c "SELECT datname FROM pg_database WHERE datallowconn" >"$alldb" 2>/dev/null && [ -s "$alldb" ]; then
    :
  else
    alldb=""
  fi
  awk -F"$US" -v d="$di" -v o="$oi" '$o ~ /^[0-9]+$/ { print $d "\t" $o }' "$f" | sort -u > "$rowsf"
  for db in $(cut -f1 "$rowsf" | sort -u); do
    if [ -n "$alldb" ] && ! grep -qxF -- "$db" "$alldb"; then echo "$db" >> "$nodb"; continue; fi
    if ! [[ $db =~ ^[A-Za-z0-9_.$-]+$ ]]; then echo "$db" >> "$bad"; continue; fi
    oids=$(awk -F'\t' -v d="$db" '$1 == d { printf "%s%s", (n++ ? "," : ""), $2 }' "$rowsf")
    if pq -d "$db" -c "SELECT c.oid::text, quote_ident(n.nspname) || '.' || quote_ident(c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.oid IN ($oids)" >"$res" 2>"$WORK/oidmap.err"; then
      awk -F"$US" -v d="$db" -v US="$US" '{ print d US $1 US $2 }' "$res" >> "$map"
    else
      log_debug "OID 해석 실패 db=$db: $(first_line "$WORK/oidmap.err")"
      echo "$db" >> "$bad"
    fi
  done
  awk -F"$US" -v OFS="$US" -v US="$US" -v d="$di" -v o="$oi" '
    FILENAME == m  { name[$1 US $2] = $3; next }
    FILENAME == b  { bad[$1] = 1; next }
    FILENAME == nd { nodb[$1] = 1; next }
    {
      if ($o ~ /^[0-9]+$/) {
        k = $d US $o
        if (k in name) $o = name[k]
        else if ($d in nodb) $o = "(OID " $o " - DB \047" $d "\047 없음)"
        else if ($d in bad) $o = "(OID " $o " - DB " $d " 접속/조회 불가)"
        else $o = "(OID " $o " - 삭제됨/임시 테이블)"
      }
      print
    }' m="$map" b="$bad" nd="$nodb" "$map" "$bad" "$nodb" "$f" > "$f.new" && mv "$f.new" "$f"
}

run_sections() {
  local f name key title profile gps db needs columns headers wide defaults
  local state msg body sqlfile out errf rc var reason n rows c resolve each_db setup db dbs fail okdb errf_msg gtable

  for f in "$ROOT"/sections/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); title=$(hdr "$f" title); profile=$(hdr "$f" profile)
    gps=$(hdr "$f" gp); db=$(hdr "$f" db); needs=$(hdr "$f" gpcc_needs)
    columns=$(hdr "$f" columns); headers=$(hdr "$f" headers); wide=$(hdr "$f" wide)
    defaults=$(hdr "$f" default); resolve=$(hdr "$f" resolve_oid); each_db=$(hdr "$f" each_db); gtable=$(hdr "$f" gpcc_table)
    [ -n "$profile" ] || profile=daily
    [ -n "$gps" ] || gps="6,7"
    [ -n "$name" ] || { log_warn "헤더에 name 이 없는 섹션 파일: $f"; continue; }
    key=${name#*.}
    [[ $key =~ ^[a-z0-9_]+$ ]] || { log_warn "섹션 이름 형식 오류: $name"; continue; }
    for c in $columns; do [[ $c =~ ^[a-z_][a-z0-9_]*$ ]] || { log_warn "섹션 컬럼명 형식 오류: $c ($name)"; continue 2; }; done

    [ "$(profile_rank "$PROFILE")" -ge "$(profile_rank "$profile")" ] || continue
    if [ -n "$ONLY" ] && ! name_matches "$name" "$ONLY"; then continue; fi
    if [ -n "$EXCLUDE" ] && name_matches "$name" "$EXCLUDE"; then continue; fi
    if [ -n "$DISABLED_CHECKS" ] && name_matches "$name" "$DISABLED_CHECKS"; then continue; fi

    state=OK; msg=""; rows=0; setup=""; errf_msg=""
    : > "$RUN_DIR/section_$key.dat"
    if grep -q '^-- os_table:' "$f"; then
      setup=$(os_setup_sql "$f") || { setup=""; state=ERROR; msg="os_table 헤더 오류"; }
    fi

    if [ "$state" = ERROR ]; then
      :
    elif ! in_list "$GP_MAJOR" "$gps"; then
      state=SKIP; msg="GPDB $GP_MAJOR 미지원 항목 (지원: $gps)"
    elif [ -n "$setup" ] && [ "$OS_CHECKS_ENABLED" != true ]; then
      state=SKIP; msg="OS 점검 비활성 (OS_CHECKS_ENABLED=false): 세그먼트 호스트에서 명령을 실행하는 항목"
    elif [ "$db" = gpcc ]; then
      gpcc_init
      case $? in
        1) state=SKIP; msg=$GPCC_MSG ;;
        2) state=ERROR; msg=$GPCC_MSG ;;
      esac
      if [ "$state" = OK ]; then
        reason=""
        for n in $needs; do var="GPCC_HAS_$n"; [ "${!var-0}" = 1 ] || reason+="$n "; done
        [ -z "$reason" ] || { state=SKIP; msg="$GPCC_SOURCE 에 필요한 컬럼이 없음: ${reason% }"; }
      fi
      # 헤더 "-- gpcc_table: schema.table" : GPCC DB 에 해당 테이블이 없으면 SKIP
      if [ "$state" = OK ] && [ -n "$gtable" ]; then
        if [[ $gtable =~ ^[a-z_]+\.[a-z_]+$ ]] && out=$(pq_gpcc -c "SELECT column_name FROM information_schema.columns WHERE table_schema = '${gtable%%.*}' AND table_name = '${gtable#*.}'" 2>/dev/null) && [ -n "$out" ]; then
          :
        else
          state=SKIP; msg="GPCC DB($GPCC_DBNAME) 에 $gtable 테이블이 없거나 조회 권한이 없음"
        fi
      fi
    fi

    if [ "$state" = OK ]; then
      body=$(render_body "$f")
      if [[ $body == *"{{"* ]]; then
        state=ERROR; msg="치환되지 않은 placeholder 가 남아 있음"
      else
        sqlfile="$WORK/section.sql"; out="$WORK/section.out"; errf="$WORK/section.err"
        build_section_sql_file "$name" "$columns" "$body" "$sqlfile" "$setup"
        build_psql_vars "$defaults"
        log_debug "section $name"
        if [ -n "$each_db" ] && [ "$each_db" != false ]; then
          # DB 마다 접속해 실행하고 첫 컬럼에 DB 이름을 붙인다 (gp_toolkit, 카탈로그 등 DB 단위 정보용)
          : > "$out"; fail=""; okdb=0
          dbs=$(pq -c "SELECT datname FROM pg_database WHERE datallowconn AND datname NOT IN ('template0', 'template1', '$GPCC_DBNAME') ORDER BY datname" 2>"$errf")
          rc=$?
          if [ "$rc" -eq 0 ]; then
            while IFS= read -r db; do
              [ -n "$db" ] || continue
              [[ $db =~ ^[A-Za-z0-9_.$-]+$ ]] || { fail+="$db: DB 이름 형식 제외; "; continue; }
              if pq -d "$db" "${PSQL_VARS[@]}" -f "$sqlfile" >"$out.db" 2>"$errf"; then
                okdb=$((okdb + 1))
                awk -v d="$db" -v US="$US" 'NF { print d US $0 }' "$out.db" >> "$out"
              else
                fail+="$db: $(first_line "$errf"); "
              fi
            done <<< "$dbs"
            if [ "$okdb" -eq 0 ]; then rc=1; else rc=0; fi
            [ -z "$fail" ] || errf_msg="${fail%; }"
          fi
          columns="dbname $columns"; headers="DB|$headers"
          [ "$rc" -eq 0 ] || errf_msg="${fail:-$(first_line "$errf")}"
        elif [ -n "$setup" ]; then
          pq_os "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"; rc=$?
        elif [ "$db" = gpcc ]; then
          pq_gpcc "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"; rc=$?
        else
          pq "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"; rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
          state=ERROR; msg="실행 오류: ${errf_msg:-$(first_line "$errf")}"
          [ -z "$setup" ] || msg+=" (OS 점검은 외부 웹 테이블 생성 권한이 필요: superuser 또는 CREATEEXTTABLE)"
        else
          [ -z "${errf_msg-}" ] || msg="일부 DB 실행 실패: $errf_msg"
          [ -z "$resolve" ] || resolve_section_oids "$out" "$columns" "$resolve"
          cp "$out" "$RUN_DIR/section_$key.dat"
          rows=$(grep -c . "$out")
          [ "$rows" -gt 0 ] || msg="${msg:+$msg / }분석 기간 내 해당하는 데이터가 없음"
        fi
      fi
    fi
    write_section_meta "$key" "$title" "$headers" "$columns" "$wide" "$state" "$msg" "$rows"
  done
}

# 실행하지 않고 목록만 출력
print_check_list() {
  local f name profile gps req base
  printf '%-34s %-8s %-6s %s\n' NAME PROFILE GP REQUIRES
  for f in "$ROOT"/checks/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); profile=$(hdr "$f" profile); gps=$(hdr "$f" gp)
    req="$(hdr "$f" requires)"; [ -n "$(hdr "$f" gpcc_needs)" ] && req+=" gpcc_needs:$(hdr "$f" gpcc_needs)"
    base=${f##*/}
    printf '%-34s %-8s %-6s %s  [%s]\n' "$name" "${profile:-daily}" "${gps:-6,7}" "$req" "$base"
  done
  for f in "$ROOT"/sections/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); profile=$(hdr "$f" profile); gps=$(hdr "$f" gp)
    req=""; [ -n "$(hdr "$f" gpcc_needs)" ] && req="gpcc_needs:$(hdr "$f" gpcc_needs)"
    base=${f##*/}
    printf '%-34s %-8s %-6s %s  [%s] (리포트 탭)\n' "$name" "${profile:-daily}" "${gps:-6,7}" "$req" "$base"
  done
  for f in "$ROOT"/metrics/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); profile=$(hdr "$f" profile); gps=$(hdr "$f" gp)
    req="$(hdr "$f" requires)"; [ -n "$(hdr "$f" gpcc_needs)" ] && req+=" gpcc_needs:$(hdr "$f" gpcc_needs)"
    printf '%-34s %-8s %-6s %s  [%s] (지표 수집)\n' "$name" "${profile:-daily}" "${gps:-6,7}" "$req" "${f##*/}"
  done
  for f in "$ROOT"/advice/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); profile=$(hdr "$f" profile); gps=$(hdr "$f" gp)
    printf '%-34s %-8s %-6s %s  [%s] (권고 진단)\n' "$name" "${profile:-daily}" "${gps:-6,7}" "$(hdr "$f" requires)" "${f##*/}"
  done
  printf '%-34s %-8s %-6s %s  (분석 탭: 이력 기반)\n' report.compare daily 6,7 ""
  printf '%-34s %-8s %-6s %s  (분석 탭: 이력 기반)\n' report.forecast daily 6,7 ""
  printf '%-34s %-8s %-6s %s  (분석 탭: 결과 종합)\n' report.advice daily 6,7 ""
}
