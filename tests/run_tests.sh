#!/usr/bin/env bash
# gphc 테스트: 가짜 psql(tests/mock/psql)로 러너/설정/리포트/적재 로직을 검증한다.
# 주의: 점검 SQL 자체의 실행 결과(문법/컬럼)는 실제 Greenplum 에서만 검증 가능하다.
TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$TESTS/.." && pwd)"
US=$'\037'
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
assert_eq() { [ "$1" = "$2" ] && ok || fail "$3 (기대='$2' 실제='$1')"; }
assert_contains() { case $1 in *"$2"*) ok;; *) fail "$3 ('$2' 없음 in '${1:0:300}')";; esac; }
assert_not_contains() { case $1 in *"$2"*) fail "$3 ('$2' 가 있으면 안 됨)";; *) ok;; esac; }
assert_file() { [ -e "$1" ] && ok || fail "파일 없음: $1"; }
assert_no_file() { [ ! -e "$1" ] && ok || fail "파일이 있으면 안 됨: $1"; }
section() { echo "== $1"; }

new_env() {  # $1.. = 추가 conf 라인
  T=$(mktemp -d "${TMPDIR:-/tmp}/gphc_test.XXXXXX")
  export MOCK_DIR=$T/mock OUT=$T/out; mkdir -p "$MOCK_DIR" "$OUT"
  CONF=$T/test.conf
  {
    echo "PSQL_BIN=$TESTS/mock/psql"
    echo "OUTPUT_DIR=$OUT"
    echo "GPCC_ENABLED=false"
    echo "DB_HOST=mock-host"
    for l in "$@"; do echo "$l"; done
  } > "$CONF"
}
g() { "$ROOT/gphc.sh" --config "$CONF" "$@" 2>"$T/stderr"; }
last_run() { ls -td "$OUT"/*/healthcheck_*/ 2>/dev/null | head -1 | sed 's#/$##'; }
sev_of() { awk -F"$US" -v n="$1" '$2==n{print $4; exit}' "$(last_run)/results.dat"; }
msg_of() { awk -F"$US" -v n="$1" '$2==n{print $7; exit}' "$(last_run)/results.dat"; }
row() { printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$1" "$2" "$3" "$4" "$5" "$6"; }  # sev msg val thr rec ev
mockout() { row "$2" "$3" "${4:-}" "${5:-}" "${6:-}" "${7:-}" > "$MOCK_DIR/$1.out"; }

# --------------------------------------------------------------------------
section "목록/인자"
new_env
out=$("$ROOT/gphc.sh" --list)
assert_contains "$out" "gpcc.regression" "--list 에 GPCC 포함"
assert_contains "$out" "24_session_waiting.gp6.sql" "waiting gp6 variant 표시"
assert_contains "$out" "report.top_queries" "--list 에 리포트 탭(섹션) 포함"
assert_contains "$out" "24_session_waiting.gp7.sql" "waiting gp7 variant 표시"
"$ROOT/gphc.sh" --profile bogus >/dev/null 2>&1; assert_eq $? 3 "잘못된 profile 은 exit 3"
"$ROOT/gphc.sh" --nope >/dev/null 2>&1; assert_eq $? 3 "알 수 없는 옵션은 exit 3"

# --------------------------------------------------------------------------
section "설정 파서"
new_env 'GPCC_FAILED_STATUSES="A,B"   # 주석' "TH_connection_warn_pct=50   # 주석" 'DISABLED_CHECKS=""'
mockout session.connection_usage OK "ok"
g --only session.connection_usage; assert_eq $? 0 "정상 실행 exit 0"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "failed_statuses=A,B" "따옴표+주석 값 파싱"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "connection_warn_pct=50" "TH_ 임계치 override 전달"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "connection_crit_pct=90" "헤더 기본 임계치 전달"

new_env 'EVIL=1'; g --only session.connection_usage; assert_eq $? 3 "허용되지 않은 키는 거부"
assert_contains "$(cat "$T/stderr")" "허용되지 않은 키" "거부 메시지"
new_env 'GP_VERSION=5'; g; assert_eq $? 3 "GP_VERSION=5 거부"
new_env 'GPCC_VERSION=7'; g; assert_eq $? 3 "GPCC_VERSION=7 거부"
new_env 'TH_connection_warn_pct=abc'; mockout session.connection_usage OK ok
g --only session.connection_usage; assert_eq $? 3 "숫자 아닌 임계치 거부 (SQL 주입 방지)"
new_env 'not a kv line'; g; assert_eq $? 3 "형식 오류 거부"

# --------------------------------------------------------------------------
section "심각도/종료코드/오류 격리/SKIP"
new_env
mockout cluster.segment_status CRIT "down 1" 1 "down=0" "gprecoverseg" "dbid=2"
mockout cluster.standby_master OK "ok"
echo "pg_catalog.gp_configuration_history.time" > "$MOCK_DIR/missing"
echo 'ERROR:  canceling statement due to statement timeout' > "$MOCK_DIR/cluster.xid_age.err"
mockout cluster.segment_distribution OK "ok"
mockout cluster.version_uptime OK "ok"
g --only cluster; rc=$?
assert_eq $rc 2 "CRIT 이 있으면 exit 2"
assert_eq "$(sev_of cluster.segment_status)" CRIT "CRIT 전달"
assert_eq "$(sev_of cluster.config_history)" SKIP "필요 컬럼 없으면 SKIP"
assert_contains "$(msg_of cluster.config_history)" "컬럼 없음" "SKIP 사유"
assert_eq "$(sev_of cluster.xid_age)" ERROR "SQL 오류는 ERROR"
assert_contains "$(msg_of cluster.xid_age)" "statement timeout" "오류 메시지 전달"
assert_eq "$(sev_of cluster.standby_master)" OK "다른 항목은 계속 진행"
assert_contains "$(cat "$(last_run)/run.meta")" "OVERALL=CRIT" "meta overall"

new_env; mockout cluster.segment_status WARN "w"; g --only cluster.segment_status; assert_eq $? 1 "WARN 만 있으면 exit 1"
new_env; mockout cluster.segment_status OK "ok"; g --only cluster.segment_status; assert_eq $? 0 "OK 만 있으면 exit 0"
new_env; g --only cluster.segment_status; assert_eq $? 2 "결과 없음은 ERROR"
assert_contains "$(msg_of cluster.segment_status)" "비어 있음" "빈 결과 메시지"
new_env; mockout cluster.segment_status BOGUS "x"; g --only cluster.segment_status
assert_eq "$(sev_of cluster.segment_status)" ERROR "잘못된 severity 는 ERROR"
new_env; mockout cluster.segment_status SKIP "건너뜀"; g --only cluster.segment_status
assert_eq "$(sev_of cluster.segment_status)" SKIP "SQL 이 SKIP 반환 가능"

new_env 'DISABLED_CHECKS="cluster.xid_age cluster.version_uptime"'
g --only cluster >/dev/null
assert_eq "$(sev_of cluster.xid_age)" "" "DISABLED_CHECKS 제외"
new_env; g --only cluster --exclude cluster.xid_age >/dev/null
assert_eq "$(sev_of cluster.xid_age)" "" "--exclude 제외"
assert_eq "$(sev_of storage.top_tables)" "" "--only 범위 밖은 실행 안 함"

section "프로파일 필터"
new_env; g --profile daily >/dev/null
assert_eq "$(sev_of storage.top_tables)" "" "daily 에서 weekly 항목 제외"
new_env; g --profile weekly >/dev/null
assert_contains "$(sev_of storage.top_tables)" "ERROR" "weekly 에서 weekly 항목 실행(출력 없음=ERROR)"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "lookback_days=7" "weekly lookback 7"
new_env; g --profile monthly --only cluster.xid_age >/dev/null
assert_contains "$(cat "$MOCK_DIR/vars.log")" "lookback_days=30" "monthly lookback 30"

# --------------------------------------------------------------------------
section "버전 분기"
new_env; mockout session.waiting OK ok; g --only session.waiting
assert_contains "$(cat "$MOCK_DIR/sent/session.waiting.sql")" "WHERE waiting" "GP6 는 waiting 컬럼 SQL"
new_env; echo "PostgreSQL 12.12 (Greenplum Database 7.1.0 build commit:abc) on x86_64" > "$MOCK_DIR/version"
mockout session.waiting OK ok; g --only session.waiting
assert_contains "$(cat "$MOCK_DIR/sent/session.waiting.sql")" "wait_event_type = 'Lock'" "GP7 는 wait_event SQL"
new_env 'GP_VERSION=7'; g --only session.waiting; assert_eq $? 3 "지정/감지 불일치 strict 중단"
new_env 'GP_VERSION=7' 'GP_STRICT_VERSION_CHECK=false'; mockout session.waiting OK ok
g --only session.waiting; rc=$?
assert_eq "$(sev_of framework.version)" WARN "strict=false 면 경고 후 진행"
assert_eq "$(sev_of session.waiting)" OK "감지값으로 실행"
echo "PostgreSQL 14 (Apache Cloudberry 1.5)" > "$MOCK_DIR/version"; g; assert_eq $? 3 "파생 제품 미지원"
new_env 'GPCC_ENABLED=true'; echo "PostgreSQL 12.12 (Greenplum Database 7.1.0 build commit:abc) on x86_64" > "$MOCK_DIR/version"
g --only cluster.xid_age; assert_eq $? 3 "GPCC6 + GPDB7 조합은 strict 에서 중단"
assert_contains "$(cat "$T/stderr")" "호환" "호환성 메시지"
new_env 'GPCC_ENABLED=true' 'GP_STRICT_VERSION_CHECK=false'
echo "PostgreSQL 12.12 (Greenplum Database 7.1.0 build commit:abc) on x86_64" > "$MOCK_DIR/version"
mockout cluster.xid_age OK ok; g --only cluster.xid_age
assert_eq "$(sev_of framework.version)" WARN "비-strict 는 호환성 경고"
new_env; echo "PostgreSQL 8.3 (Greenplum Database 5.29.0 build)" > "$MOCK_DIR/version"; g; assert_eq $? 3 "GPDB 5 미지원"

# --------------------------------------------------------------------------
section "연결 오류"
new_env; touch "$MOCK_DIR/dead"; g; assert_eq $? 3 "시작 시 접속 실패 exit 3"
assert_contains "$(cat "$T/stderr")" "DB 접속 실패" "접속 실패 메시지"
new_env
mockout cluster.segment_status OK ok; mockout cluster.standby_master OK ok
echo 4 > "$MOCK_DIR/dead_after"        # 1:version 2:segment_status 3:standby 4:config_history caps
g --only cluster; rc=$?
assert_eq $rc 2 "중간 연결 끊김은 ERROR (exit 2)"
assert_eq "$(sev_of cluster.segment_status)" OK "끊기기 전 결과 보존"
assert_eq "$(sev_of cluster.config_history)" ERROR "끊긴 항목 ERROR"
assert_contains "$(msg_of cluster.xid_age)" "연결 끊김" "남은 항목은 실행 안 하고 ERROR"
assert_file "$(last_run)/run.meta"

# --------------------------------------------------------------------------
section "GPCC 감지/치환"
FULL="gpmetrics.gpcc_queries_history"
mkcols() { for c in "$@"; do echo "$FULL.$c"; done > "$MOCK_DIR/gpcc_cols"; }
ALLC="tmid ssid ccnt username db cost tsubmit tstart tfinish status skew_cpu skew_rows query_hash query_text application_name rsqname"
new_env 'GPCC_ENABLED=true'; mkcols $ALLC
mockout gpcc.failed_queries OK "ok"; mockout gpcc.long_queries OK ok; mockout gpcc.queue_wait OK ok
mockout gpcc.cpu_skew OK ok; mockout gpcc.regression OK ok; mockout gpcc.retention OK ok
g --profile weekly --only gpcc; rc=$?
assert_eq "$(sev_of gpcc.failed_queries)" OK "GPCC 점검 실행"
for n in gpcc.failed_queries gpcc.long_queries gpcc.queue_wait gpcc.cpu_skew gpcc.regression gpcc.retention; do
  sent=$(cat "$MOCK_DIR/sent/$n.sql" 2>/dev/null)
  assert_not_contains "$sent" "{{" "$n placeholder 모두 치환"
  assert_contains "$sent" '"gpmetrics"."gpcc_queries_history"' "$n 소스 테이블 치환"
done
sent=$(cat "$MOCK_DIR/sent/gpcc.failed_queries.sql")
assert_contains "$sent" "NULLIF(\"query_hash\"::text, '0')" "query_hash 패턴"
assert_contains "$sent" "md5(regexp_replace(" "텍스트 정규화 폴백"
assert_contains "$sent" "E'\\\\1\\\\2''***'''" "마스킹 치환식의 역슬래시 보존"
assert_contains "$sent" "COALESCE(\"tfinish\", \"tstart\", \"tsubmit\")" "이벤트 시각 표현식"
assert_contains "$(cat "$MOCK_DIR/calls.log")" "db=gpperfmon" "GPCC 점검은 gpperfmon DB 로 접속"
assert_contains "$(cat "$MOCK_DIR/calls.log")" "statement_timeout=300000" "GPCC 전용 timeout"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "gpcc_top_n=20" "GPCC 임계치 전달"

new_env 'GPCC_ENABLED=true'; mkcols tstart tfinish status        # 선택 컬럼 없음
mockout gpcc.long_queries OK ok
g --only gpcc --profile weekly
assert_eq "$(sev_of gpcc.queue_wait)" SKIP "tsubmit 없으면 queue_wait SKIP"
assert_contains "$(msg_of gpcc.queue_wait)" "tsubmit" "SKIP 사유에 컬럼명"
assert_eq "$(sev_of gpcc.cpu_skew)" SKIP "skew_cpu 없으면 cpu_skew SKIP"
sent=$(cat "$MOCK_DIR/sent/gpcc.long_queries.sql")
assert_contains "$sent" "NULL::numeric" "없는 선택 컬럼은 타입 있는 NULL"
assert_contains "$sent" "'unknown'" "해시/텍스트 모두 없으면 unknown 패턴"
assert_eq "$(sev_of gpcc.long_queries)" OK "필수 컬럼만으로도 실행"

new_env 'GPCC_ENABLED=true'; : > "$MOCK_DIR/gpcc_cols"
g --only gpcc --profile weekly >/dev/null
assert_eq "$(sev_of gpcc.failed_queries)" SKIP "이력 테이블 없으면 SKIP"
assert_contains "$(msg_of gpcc.failed_queries)" "--gpcc-discover" "discover 안내"

new_env 'GPCC_ENABLED=true'; echo "gpmetrics.gpcc_queries_history.tstart" > "$MOCK_DIR/gpcc_cols"
g --only gpcc.failed_queries >/dev/null
assert_contains "$(msg_of gpcc.failed_queries)" "필수 컬럼 없음" "필수 컬럼 누락 사유"

new_env 'GPCC_ENABLED=true' 'GPCC_SCHEMA=gpperfmon'; mkcols $ALLC
g --only gpcc.failed_queries >/dev/null
assert_contains "$(msg_of gpcc.failed_queries)" "gpperfmon.queries_history 없음" "GPCC_SCHEMA 고정 시 해당 후보만 검사"

new_env 'GPCC_ENABLED=true' 'GPCC_SCHEMA=gpperfmon'
for c in $ALLC; do echo "gpperfmon.queries_history.$c"; done > "$MOCK_DIR/gpcc_cols"
mockout gpcc.failed_queries OK ok; g --only gpcc.failed_queries >/dev/null
assert_contains "$(cat "$MOCK_DIR/sent/gpcc.failed_queries.sql")" '"gpperfmon"."queries_history"' "gpperfmon 소스 지원"

new_env 'GPCC_ENABLED=true' 'GPCC_FAILED_STATUSES="A,B"'
out=$(g --gpcc-discover; echo "rc=$?")
assert_contains "$out" "감지 결과: 사용 불가" "discover: 테이블 없음"
mkcols $ALLC; mockout x OK x; echo "ABORT=2 DONE=9" > "$MOCK_DIR/gpcc_status"
out=$(g --gpcc-discover)
assert_contains "$out" "감지 결과: gpmetrics.gpcc_queries_history" "discover: 감지 결과"
assert_contains "$out" "status 값 분포" "discover: status 분포"
assert_contains "$out" "데이터 기간" "discover: 데이터 기간"
dfile=$(printf '%s\n' "$out" | sed -n 's/^진단 결과 파일: //p')
assert_contains "$out" "진단 결과 파일:" "discover: 결과 파일 경로 출력"
[ -f "$dfile" ] && ok "discover: 결과 파일 생성" || fail "discover: 결과 파일 없음 ($dfile)"
assert_contains "$(cat "$dfile" 2>/dev/null)" "감지 결과: gpmetrics" "discover: 파일에 진단 내용 저장"
[ -f "${dfile%.txt}.html" ] && ok "discover: html 생성" || fail "discover: html 없음"
assert_contains "$(cat "${dfile%.txt}.html" 2>/dev/null)" "감지 결과: gpmetrics" "discover: html 에 진단 내용"

new_env 'GPCC_ENABLED=true'; touch "$MOCK_DIR/dead"
out=$(g --gpcc-discover; echo "rc=$?")
assert_contains "$out" "접속/조회 실패" "discover: 접속 실패 표시"

# --------------------------------------------------------------------------
section "Top 10 쿼리 탭"
FULLC="gpmetrics.gpcc_queries_history"
topcols() { for c in tmid ssid ccnt username db cost tsubmit tstart tfinish status skew_cpu skew_rows query_hash query_text application_name rsqname; do echo "$FULLC.$c"; done > "$MOCK_DIR/gpcc_cols"; }
toprow() {  # rnk status username dbname app queue ssid ccnt started finished dur wait skew_cpu skew_rows cost pattern runs avg sql hints (20 필드)
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' "$@"
}
new_env 'GPCC_ENABLED=true'; topcols
{ toprow 1 DONE alice sales etl etl_q 123 456 "2026-11-30 01:00:00" "2026-11-30 02:00:00" 3600 120 80 60 5000 abc12345 12 600 "select * from t where x=<y> & z" "큐 대기 비중 높음 / 반복 실행(12회)"
  toprow 2 ABORT bob hr bi "" 124 457 "2026-11-30 03:00:00" "2026-11-30 03:30:00" 1800 "" "" "" "" def67890 1 1800 "select 2" "실패/취소된 쿼리"; } > "$MOCK_DIR/report.top_queries.out"
g --only report; d=$(last_run); html=$(cat "$d/report.html"); txt=$(cat "$d/report.txt")
assert_contains "$html" 'data-t="main"' "메인 탭 버튼"
assert_contains "$html" 'data-t="s_top_queries"' "Top 쿼리 탭 버튼"
assert_contains "$html" 'id="t_s_top_queries"' "Top 쿼리 탭 본문"
assert_contains "$html" "Top 10 쿼리" "탭 제목"
assert_contains "$html" "<th>순위</th>" "표 헤더(한글)"
assert_contains "$html" "<th>CPU skew</th>" "CPU skew 헤더"
assert_contains "$html" "<td>alice</td>" "데이터 행"
assert_contains "$html" 'class="wide">select * from t where x=&lt;y&gt; &amp; z' "wide 컬럼 + HTML 이스케이프"
assert_contains "$html" "큐 대기 비중 높음" "분석 힌트 표시"
assert_contains "$html" "tab active" "활성 탭 지정"
assert_contains "$html" "<script>" "탭 전환 스크립트"
assert_contains "$txt" "[Top 10 쿼리 (실행시간 기준)]" "텍스트 리포트 섹션"
assert_contains "$txt" "사용자=alice" "텍스트 리포트 행"
assert_contains "$txt" "분석 힌트: 큐 대기 비중 높음" "텍스트 리포트 wide 컬럼"
sent=$(cat "$MOCK_DIR/sent/report.top_queries.sql")
assert_not_contains "$sent" "{{" "섹션 placeholder 치환"
assert_contains "$sent" '"db"::text AS dbn' "db 컬럼 치환"
assert_contains "$sent" '"application_name"::text AS app' "application_name 치환"
assert_contains "$sent" '"ssid"::text AS ssid' "ssid 치환"
assert_contains "$sent" ") t(rnk, status, username, dbname, app, queue, ssid, ccnt, started, finished, dur_sec, wait_sec, skew_cpu, skew_rows, cost, pattern_id, pat_runs, pat_avg_sec, sql_text, hints)" "컬럼 별칭 래퍼"
assert_contains "$sent" "E'\\n'" "개행 제거 래퍼"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "gpcc_top_queries_n=10" "기본 Top N=10"
assert_contains "$(cat "$d/section_top_queries.meta")" "ROWS=2" "meta 행 수"
assert_contains "$(cat "$d/run.meta")" "COUNT_TOTAL=0" "섹션은 점검 카운트에 포함되지 않음"

new_env 'GPCC_ENABLED=true' 'TH_gpcc_top_queries_n=5'; topcols; : > "$MOCK_DIR/report.top_queries.out"
g --only report --profile weekly; d=$(last_run)
assert_contains "$(cat "$MOCK_DIR/vars.log")" "gpcc_top_queries_n=5" "TH_ 로 Top N 변경"
assert_contains "$(cat "$MOCK_DIR/vars.log")" "lookback_days=7" "weekly 는 7일 분석"
assert_contains "$(cat "$d/report.html")" "해당하는 데이터가 없음" "데이터 없음 안내"

new_env; g --only report; d=$(last_run)
assert_contains "$(cat "$d/report.html")" "GPCC_ENABLED=false" "GPCC 비활성 시 탭에 SKIP 사유"
assert_contains "$(cat "$d/report.html")" 'data-t="main"' "SKIP 이어도 메인 탭 유지"
assert_contains "$(cat "$d/section_top_queries.meta")" "STATE=SKIP" "SKIP 상태"

new_env 'GPCC_ENABLED=true'; topcols; echo 'ERROR:  canceling statement due to statement timeout' > "$MOCK_DIR/report.top_queries.err"
g --only report; d=$(last_run)
assert_contains "$(cat "$d/report.html")" "statement timeout" "SQL 오류는 탭에 ERROR 표시"
assert_contains "$(cat "$d/section_top_queries.meta")" "STATE=ERROR" "ERROR 상태"

new_env 'GPCC_ENABLED=true'; : > "$MOCK_DIR/gpcc_cols"; g --only report
assert_contains "$(cat "$(last_run)/report.html")" "--gpcc-discover" "이력 테이블 없으면 안내"

new_env; mockout cluster.xid_age OK ok; g --only cluster.xid_age; d=$(last_run)
assert_not_contains "$(cat "$d/report.html")" 's_top_queries' "--only 범위 밖이면 섹션 미실행"
assert_no_file "$d/section_top_queries.meta"
new_env 'GPCC_ENABLED=true'; topcols; mockout cluster.xid_age OK ok; g --only cluster.xid_age --exclude report
assert_no_file "$(last_run)/section_top_queries.meta"
new_env 'GPCC_ENABLED=true' 'DISABLED_CHECKS="report.top_queries"'; topcols; g --only report
assert_no_file "$(last_run)/section_top_queries.meta"

new_env 'GPCC_ENABLED=true' 'STORE_ENABLED=true' 'STORE_USER=w'; topcols; toprow 1 DONE a b c d 1 2 s f 9 1 1 1 1 p 1 1 sql h > "$MOCK_DIR/report.top_queries.out"
g --only report
assert_contains "$(cat "$MOCK_DIR/sent/load.sql")" "s_top_queries" "DB 에 저장되는 HTML 에 탭 포함"

# --------------------------------------------------------------------------
section "접근 테이블 탭 (OID -> 테이블명)"
new_env 'GPCC_ENABLED=true'
for c in tmid ssid ccnt username db cost tsubmit tstart tfinish status query_hash query_text access_tables_info lock_seconds; do echo "$FULLC.$c"; done > "$MOCK_DIR/gpcc_cols"
tr1() { printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' "$@"; }
{ tr1 1 sales 17629 40 3600 90 600 0 0 ""
  tr1 2 sales 99999 3 100 30 60 0 1 ""
  tr1 3 hr 555 2 50 25 30 0 0 ""
  tr1 4 secret 777 1 10 10 10 0 0 ""
  tr1 5 unknown 42 1 5 5 5 0 0 ""; } > "$MOCK_DIR/report.top_tables.out"
printf '17629\037public.orders\n' > "$MOCK_DIR/oidmap_sales"
printf '555\037"HR".emp\037\n' | sed 's/\x1f$//' > "$MOCK_DIR/oidmap_hr"
: > "$MOCK_DIR/oidfail_secret"
g --only report.top_tables; d=$(last_run)
dat=$(cat "$d/section_top_tables.dat")
assert_contains "$dat" "public.orders" "OID -> schema.table 치환"
assert_contains "$dat" '"HR".emp' "식별자 quote 유지"
assert_contains "$dat" "(OID 99999 - 삭제됨/임시 테이블)" "삭제된 OID 표시"
assert_contains "$dat" "(OID 777 - DB secret 접속/조회 불가)" "DB 접속 불가 표시"
assert_contains "$dat" "(OID 42 - DB 'unknown' 없음)" "존재하지 않는 DB 표시"
assert_not_contains "$(cat "$MOCK_DIR/oid.log")" "db=unknown" "없는 DB 에는 접속 안 함"
assert_not_contains "$dat" "17629" "치환 후 OID 숫자 미노출"
assert_contains "$(cat "$MOCK_DIR/oid.log")" "db=sales: " "행의 DB 로 접속해 조회"
assert_contains "$(cat "$MOCK_DIR/oid.log")" "IN (17629,99999)" "DB 별 OID 목록"

section "이전 점검 비교 / 용량 예측 / 조치 권고"
dago() { date -v-"$1"d +%F 2>/dev/null || date -d "-$1 day" +%F; }
mrow() { printf '%s\037%s\037%s\037%s\037%s\n' "$@"; }   # metric label key value unit
mkhist() {  # <일수전> <disk_free> <db_bytes> <sessions> <avg_sec> <segment_status sev>
  local d="$OUT/$(dago "$1")/healthcheck_daily_$(date +%H%M%S)_h$1"
  mkdir -p "$d"; echo "PROFILE=daily" > "$d/run.meta"
  { mrow disk_free_gb "디스크 여유" "sdw1 /data" "$2" gb
    mrow db_size_bytes "DB 크기" sales "$3" bytes
    mrow sessions_total "전체 세션 수" all "$4" count
    mrow query_avg_sec "쿼리 평균 시간" all "$5" sec; } > "$d/metrics.dat"
  printf '1\037cluster.segment_status\037클러스터\037%s\037\037\037m\037\037\037 0\n' "$6" > "$d/results.dat"
}
# 첫 실행: 이전 기록 없음
new_env
mockout cluster.segment_status OK "ok"
{ mrow disk_free_gb "디스크 여유" "sdw1 /data" 160 gb; mrow sessions_total "전체 세션 수" all 50 count; } > "$MOCK_DIR/metric.disk_free.out"
g --only cluster.segment_status --only report; d=$(last_run)
assert_file "$d/metrics.dat"
assert_contains "$(cat "$d/section_compare.meta")" "이전 실행이 필요" "이전 기록 없으면 안내"
assert_contains "$(cat "$d/section_forecast.meta")" "이력이 부족" "이력 부족 안내"
# 이력 4건 + 현재
new_env
mkhist 4 200 100000000000 10 2 OK; mkhist 3 190 101000000000 12 2 OK; mkhist 2 180 102000000000 11 2 OK; mkhist 1 170 103000000000 10 2 OK
mockout cluster.segment_status CRIT "seg down" 1 "" "gprecoverseg 실행"
mrow disk_free_gb "디스크 여유" "sdw1 /data" 160 gb > "$MOCK_DIR/metric.disk_free.out"
mrow db_size_bytes "DB 크기" sales 104000000000 bytes > "$MOCK_DIR/metric.db_size.out"
{ mrow sessions_total "전체 세션 수" all 50 count; } > "$MOCK_DIR/metric.sessions.out"
echo "GPCC_ENABLED=true" >> "$CONF"; topcols
{ mrow query_avg_sec "쿼리 평균 시간" all 3 sec; } > "$MOCK_DIR/metric.query_stats.out"
printf '2\037public.big\037VACUUM FULL 필요\037bloat\037VACUUM FULL public.big;\n' > "$MOCK_DIR/advice.bloat.out"
g --only cluster.segment_status --only report
d=$(last_run); cmp=$(cat "$d/section_compare.dat"); fc=$(cat "$d/section_forecast.dat"); adv=$(cat "$d/section_advice.dat")
assert_contains "$cmp" "전체 세션 수" "비교: 세션 수"
assert_contains "$cmp" "급증(주의)" "비교: 급증 판정"
assert_contains "$cmp" "+400.0" "비교: 증감률 계산 (10 -> 50)"
assert_contains "$cmp" "악화" "비교: 점검 상태 악화(OK -> CRIT)"
assert_not_contains "$cmp" "급감(주의)" "비교: 170->160(-5.9%)은 급감 아님"
assert_contains "$fc" "디스크 여유" "예측: 디스크 항목"
assert_contains "$fc" "-10.0 GB/일" "예측: 일 증가 추세(-10GB/일)"
assert_contains "$fc" "위험" "예측: crit 14일 이내 위험"
assert_contains "$fc" "13일 후" "예측: crit(30GB) 도달 13일 후"
assert_contains "$fc" "6일 후" "예측: warn(100GB) 도달 6일 후"
assert_contains "$fc" "DB 크기" "예측: DB 크기 항목"
assert_contains "$adv" "긴급" "권고: 긴급 항목"
assert_contains "$adv" "gprecoverseg 실행" "권고: 점검 결과의 조치 문구"
assert_contains "$adv" "디스크 여유 소진 예상" "권고: 용량 예측 기반"
assert_contains "$adv" "이전 점검 대비" "권고: 비교 기반"
assert_contains "$(cat "$d/report.html")" 'data-t="s_forecast"' "HTML 예측 탭"
assert_contains "$(cat "$d/report.txt")" "[용량 예측]" "텍스트 리포트 예측 섹션"
# 진단 SQL (weekly)
new_env; mockout cluster.segment_status OK ok
printf '2\037public.big\037VACUUM FULL 필요\037bloat\037VACUUM FULL public.big;\n' > "$MOCK_DIR/advice.bloat.out"
g --profile weekly --only report; d=$(last_run)
assert_contains "$(cat "$d/section_advice.dat")" "VACUUM FULL public.big;" "권고: 진단 SQL(bloat) 명령"
assert_contains "$(cat "$d/section_advice.dat")" "진단" "권고: 출처=진단"
g --profile daily --only report; d=$(last_run)
assert_not_contains "$(cat "$d/section_advice.dat")" "VACUUM FULL" "daily 에서는 weekly 진단 SQL 미실행"
# 끄기
new_env 'METRICS_ENABLED=false'; mockout cluster.segment_status OK ok
g --only cluster.segment_status --only report; d=$(last_run)
assert_eq "$(wc -c < "$d/metrics.dat" | tr -d ' ')" 0 "METRICS_ENABLED=false 면 지표 수집 안 함"
# --exclude 로 탭 제외
new_env; mockout cluster.segment_status OK ok
g --only cluster.segment_status --only report --exclude report.forecast; d=$(last_run)
assert_no_file "$d/section_forecast.meta"
assert_file "$d/section_compare.meta"

section "리포트"
new_env
mockout cluster.segment_status WARN '<b>"주의" & 확인</b>' "v" "t" "조치<script>" 'ev & 1'
g --only cluster.segment_status >/dev/null
d=$(last_run)
assert_file "$d/report.html"; assert_file "$d/report.txt"; assert_file "$d/results.dat"
html=$(cat "$d/report.html")
assert_contains "$html" "&lt;b&gt;" "HTML 이스케이프(<)"
assert_contains "$html" "&amp;" "HTML 이스케이프(&)"
assert_not_contains "$html" "조치<script>" "입력값의 스크립트 태그는 이스케이프됨"
assert_contains "$html" "조치&lt;script&gt;" "스크립트 태그가 이스케이프된 형태로 표시"
assert_contains "$(cat "$d/report.txt")" "[WARN] cluster.segment_status" "텍스트 리포트 조치 필요 섹션"
assert_contains "$(cat "$d/run.meta")" "COUNT_WARN=1" "meta 카운트"
assert_contains "$(cat "$d/run.meta")" "GP_VERSION=6.27.1" "meta 버전"

# --------------------------------------------------------------------------
section "DB 적재 (COPY, 한 트랜잭션)"
STORE=("STORE_ENABLED=true" "STORE_USER=gp_hc_writer")
new_env "${STORE[@]}"
mockout cluster.segment_status WARN 'a "quoted", comma msg' "" "" "조치" 'evidence "x"'
g --only cluster.segment_status; rc=$?
assert_eq $rc 1 "적재 후에도 종료코드는 점검 결과 기준"
d=$(last_run); load=$(cat "$MOCK_DIR/sent/load.sql")
assert_file "$d/.loaded"
assert_eq "$(head -1 "$MOCK_DIR/sent/load.sql")" "BEGIN;" "트랜잭션 시작"
assert_eq "$(tail -1 "$MOCK_DIR/sent/load.sql")" "COMMIT;" "트랜잭션 종료"
assert_contains "$load" "COPY healthcheck.run (" "run COPY"
assert_contains "$load" "COPY healthcheck.result (" "result COPY"
assert_contains "$load" "COPY healthcheck.report_file (" "report_file COPY"
assert_eq "$(grep -c '^\\\.$' "$MOCK_DIR/sent/load.sql")" 3 "COPY 데이터 종료 3회"
assert_contains "$load" '"a ""quoted"", comma msg"' "CSV 따옴표 이스케이프"
assert_contains "$load" ',,,' "빈 값은 NULL(따옴표 없는 빈 필드)"
assert_contains "$load" "$(meta=$(grep '^RUN_ID=' "$d/run.meta"); echo "${meta#RUN_ID=}")" "run_id 포함"
n=$(cat "$MOCK_DIR/count"); g --only cluster.segment_status >/dev/null   # 두 번째 실행: 새 run 만 적재
assert_eq "$(ls -d "$OUT"/*/healthcheck_*/ | wc -l | tr -d ' ')" 2 "실행 디렉터리 2개"
assert_eq "$(ls "$OUT"/*/healthcheck_*/.loaded | wc -l | tr -d ' ')" 2 "둘 다 적재됨"

new_env "${STORE[@]}" 'STORE_SAVE_HTML=false'; mockout cluster.segment_status OK ok
g --only cluster.segment_status
assert_not_contains "$(cat "$MOCK_DIR/sent/load.sql")" "report_file" "STORE_SAVE_HTML=false"

new_env "${STORE[@]}"; mockout cluster.segment_status OK ok; touch "$MOCK_DIR/store_fail"
g --only cluster.segment_status; rc=$?
assert_eq $rc 0 "적재 실패는 점검 종료코드에 영향 없음"
assert_no_file "$(last_run)/.loaded"
assert_contains "$(cat "$T/stderr")" "적재 실패" "적재 실패 경고"
rm "$MOCK_DIR/store_fail"
g --load-pending; assert_eq $? 0 "--load-pending 재적재"
assert_file "$(last_run)/.loaded"

new_env "${STORE[@]}"; mockout cluster.segment_status OK ok; echo 99 > "$MOCK_DIR/store_version"
g --only cluster.segment_status
assert_no_file "$(last_run)/.loaded"
assert_contains "$(cat "$T/stderr")" "스키마 버전 불일치" "스키마 버전 불일치 감지"
assert_no_file "$MOCK_DIR/sent/load.sql"

new_env "${STORE[@]}"; mockout cluster.segment_status OK ok; touch "$MOCK_DIR/store_exists"
g --only cluster.segment_status
assert_file "$(last_run)/.loaded"; assert_no_file "$MOCK_DIR/sent/load.sql"

new_env "${STORE[@]}" "STORE_RETENTION_DAYS=30"; mockout cluster.segment_status OK ok
g --only cluster.segment_status
assert_contains "$(cat "$MOCK_DIR/sent/purge.sql")" "current_date - 30" "보존기간 정리"
new_env "${STORE[@]}"; mockout cluster.segment_status OK ok
g --only cluster.segment_status
assert_no_file "$MOCK_DIR/sent/purge.sql"

new_env "${STORE[@]}"; mockout cluster.segment_status OK ok; g --no-store --only cluster.segment_status
assert_no_file "$MOCK_DIR/sent/load.sql"; assert_no_file "$(last_run)/.loaded"
new_env; g --load-pending; assert_eq $? 3 "STORE_ENABLED=false 면 --load-pending 거부"
new_env "${STORE[@]}" 'STORE_SCHEMA=x;drop'; g --load-pending; assert_eq $? 3 "STORE_SCHEMA 식별자 검증"
new_env "${STORE[@]}" 'STORE_PASSWORD_ENV=GPHC_NO_SUCH_ENV'; mockout cluster.segment_status OK ok
unset GPHC_NO_SUCH_ENV; g --only cluster.segment_status
assert_no_file "$(last_run)/.loaded"

# --------------------------------------------------------------------------
section "래퍼 SQL 구조"
new_env; mockout cluster.xid_age OK ok; g --only cluster.xid_age
s=$(cat "$MOCK_DIR/sent/cluster.xid_age.sql")
assert_eq "$(head -1 "$MOCK_DIR/sent/cluster.xid_age.sql")" "-- gphc:check=cluster.xid_age" "첫 줄 식별자"
assert_contains "$s" ") t(severity, message, value, threshold, recommendation, evidence)" "6컬럼 래퍼"
assert_not_contains "$s" "-- name:" "헤더 주석 제거"
prev=$(grep -B1 '^) t(severity' "$MOCK_DIR/sent/cluster.xid_age.sql" | head -1)
assert_not_contains "$prev" ";" "본문 끝 세미콜론 없음"

# --------------------------------------------------------------------------
section "종합결과 탭 / each_db / OS(os_table) 섹션"
new_env 'GPCC_ENABLED=true'; { topcols; echo "gpmetrics.gpcc_table_info.skew"; } > "$MOCK_DIR/gpcc_cols"
printf 'WARN\037tpch\037public.lineitem\0371024\0376000000\03735.5\037(l_orderkey)\0372026-12-30 01:00\n' > "$MOCK_DIR/report.a10_data_skew.out"
g --only report.a10_data_skew; d=$(last_run)
assert_contains "$(cat "$d/section_a10_data_skew.meta")" "STATE=OK" "gpcc_table_info 있으면 실행"
assert_contains "$(cat "$d/report.html")" "public.lineitem" "GPCC 테이블 정보 탭 표시"
assert_contains "$(cat "$d/report.html")" '<span class="b WARN">WARN</span>' "섹션 표의 상태 값은 배지로 표시"
assert_contains "$(cat "$MOCK_DIR/sent/report.a10_data_skew.sql")" "gpmetrics.gpcc_table_info" "SQL 이 gpcc_table_info 사용"

new_env
printf 'X\037Y\n' > "$MOCK_DIR/report.a12_catalog_integrity.out"
g --only report.a12_catalog_integrity; d=$(last_run)
assert_contains "$(cat "$d/section_a12_catalog_integrity.meta")" "COLUMNS=dbname kind state target value detail" "each_db: 첫 컬럼에 dbname 추가"
assert_contains "$(cat "$d/section_a12_catalog_integrity.meta")" "ROWS=4" "each_db: DB 4개 x 1행"
assert_contains "$(cat "$d/section_a12_catalog_integrity.dat")" "sales${US}X${US}Y" "each_db: DB 이름 접두"
assert_contains "$(cat "$MOCK_DIR/calls.log")" "-d sales" "each_db: 각 DB 접속 (-d)"

new_env
printf 'WARN\037gp1\0370\037/data/p0\037/dev/sda1\037/data\03710\03780\03720\03790.5\n' > "$MOCK_DIR/report.a03_disk_usage.out"
g --only report.a03_disk_usage; d=$(last_run)
sent=$(cat "$MOCK_DIR/sent/report.a03_disk_usage.sql")
assert_contains "$sent" "CREATE EXTERNAL WEB TEMP TABLE gphc_disk (line text) EXECUTE E'df -Pk" "os_table: 세그먼트용 외부 웹 테이블 생성"
assert_contains "$sent" "ON ALL FORMAT 'TEXT'" "os_table: ON ALL"
assert_contains "$sent" "CREATE EXTERNAL WEB TEMP TABLE gphc_disk_m" "os_table: 마스터용 _m 테이블"
assert_contains "$sent" "''NR==2{print" "os_table: 작은따옴표 이스케이프"
assert_contains "$sent" "exit 0' ON" "os_table: 명령 실패해도 조회가 실패하지 않도록 exit 0"
assert_contains "$(cat "$d/section_a03_disk_usage.meta")" "STATE=OK" "OS 섹션 실행"
assert_not_contains "$(grep 'section.sql' "$MOCK_DIR/calls.log")" "default_transaction_read_only" "OS 섹션만 읽기 전용 해제"
assert_contains "$(cat "$MOCK_DIR/calls.log")" "default_transaction_read_only=on" "일반 조회는 읽기 전용 유지"
assert_contains "$(cat "$d/report.html")" "90.5" "OS 섹션 표 값"

new_env 'OS_CHECKS_ENABLED=false'; g --only report.a03_disk_usage; d=$(last_run)
assert_contains "$(cat "$d/section_a03_disk_usage.meta")" "STATE=SKIP" "OS_CHECKS_ENABLED=false 이면 SKIP"
assert_no_file "$MOCK_DIR/sent/report.a03_disk_usage.sql"

new_env; echo 'ERROR:  permission denied to create external table' > "$MOCK_DIR/report.a07_ntp_sync.err"
g --only report.a07_ntp_sync; d=$(last_run)
assert_contains "$(cat "$d/section_a07_ntp_sync.meta")" "CREATEEXTTABLE" "OS 섹션 오류 시 권한 안내"

new_env; g --only report.a01_cluster_summary --only report.a13_orphan_files; d=$(last_run); html=$(cat "$d/report.html")
assert_contains "$html" 'data-t="main">종합결과</button>' "첫 탭은 종합결과"
first_tabs=$(printf '%s' "$html" | grep -o 'data-t="[a-z0-9_]*"' | head -3 | tr '\n' ' ')
assert_contains "$first_tabs" 'data-t="main" data-t="s_a01_cluster_summary" data-t="s_a13_orphan_files"' "요청한 순서대로 탭 배치"
new_env; assert_contains "$("$ROOT/gphc.sh" --list)" "report.a13_orphan_files" "--list 에 신규 탭 포함"

section "요약 보고서(PDF 출력용)"
new_env
printf 'WARN\037gp1\0370\037/data/p0\037/dev/sda1\037/data\03710\03780\03720\03790.5\nOK\037gp2\0371\037/data/p1\037/dev/sda1\037/data\03710\0371\03720\03710\n' > "$MOCK_DIR/report.a03_disk_usage.out"
mockout storage.disk_free CRIT "여유 부족" 5 30 "디스크 정리"
g --only report.a03_disk_usage --only storage.disk_free; d=$(last_run); html=$(cat "$d/report.html")
assert_contains "$html" 'id="report"' "요약 보고서 영역"
assert_contains "$html" 'onclick="downloadReport()"' "요약 보고서 PDF 버튼"
rep=$(printf '%s' "$html" | sed -n '/<div id="report">/,/^<script>/p')
assert_contains "$rep" "1. 종합 판정" "보고서: 종합 판정"
assert_contains "$rep" "디스크 정리" "보고서: 조치 필요 항목의 조치 권고"
assert_contains "$rep" "전체 2건 중 <b>CRIT 0</b> / <b>WARN 1</b>" "보고서: 탭별 이상 건수"
assert_contains "$rep" "<td>gp1</td>" "보고서: WARN 행 포함"
assert_not_contains "$rep" "<td>gp2</td>" "보고서: 정상(OK) 행은 제외"
assert_contains "$html" "body.rpt>*:not(#report)" "보고서 인쇄 CSS"

section "SQL 파일 정적 점검(lint)"
BUILTIN="lookback_days gp_major failed_statuses gpcc_retention_days"
PHS="PWD_RE PWD_REPL SRC TSTART TFINISH TSUBMIT STATUS USER COST SKEW_CPU SKEW_ROWS RSQ DB APP SSID CCNT EVENT DUR WAIT SAMPLE PATTERN NOSELF LOCKSEC ACCTBL MAPPING"
names=""
for f in "$ROOT"/checks/*.sql; do
  b=${f##*/}
  name=$(sed -n 's/^-- name:[[:space:]]*//p' "$f" | head -1)
  cat=$(sed -n 's/^-- category:[[:space:]]*//p' "$f" | head -1)
  gp=$(sed -n 's/^-- gp:[[:space:]]*//p' "$f" | head -1)
  [ -n "$name" ] && [ -n "$cat" ] && [ -n "$gp" ] && ok || fail "$b: name/category/gp 헤더 누락"
  case $b in *.gp[0-9].sql) m=${b%.sql}; m=${m##*.gp}; names+="$name@$m ";; *) names+="$name@6 $name@7 ";; esac
  defaults=$(sed -n 's/^-- default:[[:space:]]*//p' "$f" | head -1)
  body=$(grep -v '^[[:space:]]*--' "$f")
  trimmed=${body%"${body##*[![:space:]]}"}
  case $trimmed in *\;) fail "$b: 본문 끝에 세미콜론";; *) ok;; esac
  for v in $(printf '%s\n' "$body" | grep -oE "(^|[^:]):'?[a-z_][a-z0-9_]*" | sed -E "s/^[^:]?:'?//" | sort -u); do
    found=0
    for d in $BUILTIN; do [ "$v" = "$d" ] && found=1; done
    for d in $defaults; do [ "$v" = "${d%%=*}" ] && found=1; done
    [ $found = 1 ] && ok || fail "$b: psql 변수 :$v 의 기본값이 헤더에 없음"
  done
  for v in $defaults; do
    is=$(printf '%s' "${v#*=}" | grep -cE '^[0-9]+(\.[0-9]+)?$'); [ "$is" = 1 ] && ok || fail "$b: 기본값이 숫자가 아님 $v"
  done
  for p in $(printf '%s\n' "$body" | grep -o '{{[A-Z_]*}}' | sort -u | tr -d '{}'); do
    found=0; for d in $PHS; do [ "$p" = "$d" ] && found=1; done
    [ $found = 1 ] && ok || fail "$b: 알 수 없는 placeholder {{$p}}"
  done
  # gpcc 점검은 db: gpcc 헤더 필수
  if printf '%s' "$body" | grep -q '{{SRC}}'; then
    [ "$(sed -n 's/^-- db:[[:space:]]*//p' "$f" | head -1)" = gpcc ] && ok || fail "$b: {{SRC}} 사용하는데 db: gpcc 헤더 없음"
  fi
done
for f in "$ROOT"/metrics/*.sql "$ROOT"/advice/*.sql; do
  b=${f##*/}; dir=$(basename "$(dirname "$f")")
  name=$(sed -n 's/^-- name:[[:space:]]*//p' "$f" | head -1)
  case $name in "${dir%s}".*) ok;; *) fail "$dir/$b: name 은 ${dir%s}. 로 시작해야 함 ($name)";; esac
  defaults=$(sed -n 's/^-- default:[[:space:]]*//p' "$f" | head -1)
  body=$(grep -v '^[[:space:]]*--' "$f")
  trimmed=${body%"${body##*[![:space:]]}"}
  case $trimmed in *\;) fail "$dir/$b: 본문 끝에 세미콜론";; *) ok;; esac
  for v in $(printf '%s\n' "$body" | grep -oE "(^|[^:]):'?[a-z_][a-z0-9_]*" | sed -E "s/^[^:]?:'?//" | sort -u); do
    found=0
    for d in $BUILTIN; do [ "$v" = "$d" ] && found=1; done
    for d in $defaults; do [ "$v" = "${d%%=*}" ] && found=1; done
    [ $found = 1 ] && ok || fail "$dir/$b: psql 변수 :$v 의 기본값이 헤더에 없음"
  done
  for p in $(printf '%s\n' "$body" | grep -o '{{[A-Z_]*}}' | sort -u | tr -d '{}'); do
    found=0; for d in $PHS; do [ "$p" = "$d" ] && found=1; done
    [ $found = 1 ] && ok || fail "$dir/$b: 알 수 없는 placeholder {{$p}}"
  done
  if printf '%s' "$body" | grep -q '{{SRC}}'; then
    [ "$(sed -n 's/^-- db:[[:space:]]*//p' "$f" | head -1)" = gpcc ] && ok || fail "$dir/$b: {{SRC}} 사용하는데 db: gpcc 헤더 없음"
  fi
done
for f in "$ROOT"/sections/*.sql; do
  b=${f##*/}
  name=$(sed -n 's/^-- name:[[:space:]]*//p' "$f" | head -1)
  title=$(sed -n 's/^-- title:[[:space:]]*//p' "$f" | head -1)
  columns=$(sed -n 's/^-- columns:[[:space:]]*//p' "$f" | head -1)
  headers=$(sed -n 's/^-- headers:[[:space:]]*//p' "$f" | head -1)
  wide=$(sed -n 's/^-- wide:[[:space:]]*//p' "$f" | head -1)
  defaults=$(sed -n 's/^-- default:[[:space:]]*//p' "$f" | head -1)
  [ -n "$name" ] && [ -n "$title" ] && [ -n "$columns" ] && [ -n "$headers" ] && ok || fail "$b: name/title/columns/headers 누락"
  case $name in report.*) ok;; *) fail "$b: 섹션 이름은 report. 로 시작";; esac
  nc=$(printf '%s\n' $columns | wc -l | tr -d ' ')
  nh=$(printf '%s' "$headers" | awk -F'|' '{print NF}')
  assert_eq "$nh" "$nc" "$b: headers 개수와 columns 개수 일치"
  for c in $columns; do printf '%s' "$c" | grep -qE '^[a-z_][a-z0-9_]*$' && ok || fail "$b: 컬럼명 형식 오류 $c"; done
  dupc=$(printf '%s\n' $columns | sort | uniq -d); [ -z "$dupc" ] && ok || fail "$b: 중복 컬럼명 $dupc"
  for w in $wide; do case " $columns " in *" $w "*) ok;; *) fail "$b: wide 컬럼 $w 가 columns 에 없음";; esac; done
  body=$(grep -v '^[[:space:]]*--' "$f")
  trimmed=${body%"${body##*[![:space:]]}"}
  case $trimmed in *\;) fail "$b: 본문 끝에 세미콜론";; *) ok;; esac
  for v in $(printf '%s\n' "$body" | grep -oE "(^|[^:]):'?[a-z_][a-z0-9_]*" | sed -E "s/^[^:]?:'?//" | sort -u); do
    found=0
    for d in $BUILTIN; do [ "$v" = "$d" ] && found=1; done
    for d in $defaults; do [ "$v" = "${d%%=*}" ] && found=1; done
    [ $found = 1 ] && ok || fail "$b: psql 변수 :$v 의 기본값이 헤더에 없음"
  done
  for p in $(printf '%s\n' "$body" | grep -o '{{[A-Z_]*}}' | sort -u | tr -d '{}'); do
    found=0; for d in $PHS; do [ "$p" = "$d" ] && found=1; done
    [ $found = 1 ] && ok || fail "$b: 알 수 없는 placeholder {{$p}}"
  done
  if printf '%s' "$body" | grep -q '{{SRC}}'; then
    [ "$(sed -n 's/^-- db:[[:space:]]*//p' "$f" | head -1)" = gpcc ] && ok || fail "$b: {{SRC}} 사용하는데 db: gpcc 헤더 없음"
  fi
  # SELECT 목록 컬럼 수 == columns 수 (최상위 SELECT 의 마지막 FROM 앞까지 단순 점검은 어려우므로 생략)
done
dups=$(printf '%s\n' $names | sort | uniq -d)
[ -z "$dups" ] && ok || fail "버전별 중복 점검 이름: $dups"

echo
echo "결과: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
