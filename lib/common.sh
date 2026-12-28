# shellcheck shell=bash
# 공통 함수. (bash 3.2+ 호환: 연관배열/mapfile 등을 쓰지 않는다)

GPHC_VERSION="0.1.0"
US=$'\037'   # 필드 구분자 (psql -F 및 results.dat 공용)

log_info() { [ "${GPHC_QUIET:-0}" = 1 ] || echo "$(date '+%F %T') INFO $*" >&2; }
log_warn() { echo "$(date '+%F %T') WARN $*" >&2; }
log_debug() { [ "${GPHC_VERBOSE:-0}" = 1 ] && echo "$(date '+%F %T') DEBUG $*" >&2; return 0; }
die() { echo "오류: $*" >&2; exit 3; }

# 콤마/공백 구분 목록에 값이 있는지
in_list() {
  local needle=$1 list=$2 t
  list=${list//,/ }
  for t in $list; do [ "$t" = "$needle" ] && return 0; done
  return 1
}

# 이름이 목록의 항목과 일치하는지: 전체 이름 또는 prefix(카테고리) 일치
name_matches() {
  local name=$1 list=$2 t
  list=${list//,/ }
  for t in $list; do
    if [ "$name" = "$t" ]; then return 0; fi
    case $name in "$t".*) return 0;; esac
  done
  return 1
}

# 숫자만 허용 (임계치가 psql 변수로 SQL 에 그대로 들어가므로 검증 필수)
is_number() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; }

sev_rank() {  # 종합 판정용 (SKIP 은 OK 와 동일)
  case $1 in CRIT) echo 3;; ERROR) echo 2;; WARN) echo 1;; *) echo 0;; esac
}

profile_rank() {
  case $1 in daily) echo 0;; weekly) echo 1;; monthly) echo 2;; *) echo -1;; esac
}

# 임시 작업 디렉터리 (종료 시 삭제)
setup_work() {
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/gphc.XXXXXX") || die "임시 디렉터리를 만들 수 없습니다"
  mkdir -p "$WORK/cap"
  trap 'rm -rf "$WORK"' EXIT
}

# 결과 1건을 results.dat 에 추가.
# 인자: name category severity value threshold message recommendation evidence duration_ms
emit_result() {
  SEQ=$((SEQ + 1))
  local f line="$SEQ"
  for f in "$@"; do
    f=${f//$'\n'/ }
    f=${f//$'\r'/ }
    f=${f//$US/ }
    line+="$US$f"
  done
  printf '%s\n' "$line" >> "$RESULTS_FILE"
}
