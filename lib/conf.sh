# shellcheck shell=bash
# 설정 파일 로드: KEY=VALUE 형식. 파일을 source 하지 않고 한 줄씩 파싱한다(코드 실행 방지).

set_defaults() {
  GP_VERSION=auto                 # auto | 6 | 7
  GP_STRICT_VERSION_CHECK=true

  GPCC_ENABLED=true
  GPCC_VERSION=auto               # auto | 6
  GPCC_SCHEMA=auto                # auto | gpmetrics | gpperfmon
  GPCC_DBNAME=gpperfmon
  GPCC_RETENTION_DAYS=30
  GPCC_STATEMENT_TIMEOUT_SEC=300
  GPCC_FAILED_STATUSES="ABORT,ERROR,CANCELING,CANCELED,CANCELLED"
  GPCC_COMPAT_6="6"               # GPCC 메이저 6 -> 호환 GPDB 메이저 목록

  DB_HOST=localhost
  DB_PORT=5432
  DB_NAME=postgres
  DB_USER=gpadmin
  DB_PASSWORD_ENV=
  DB_CONNECT_TIMEOUT=10
  DB_STATEMENT_TIMEOUT_SEC=60

  STORE_ENABLED=false
  STORE_DBNAME=gpadmin
  STORE_SCHEMA=healthcheck
  STORE_HOST=
  STORE_PORT=
  STORE_USER=
  STORE_PASSWORD_ENV=
  STORE_SAVE_HTML=true
  STORE_RETENTION_DAYS=0          # 0 이면 삭제하지 않음

  OUTPUT_DIR=./output
  OS_CHECKS_ENABLED=true          # 세그먼트 호스트에서 읽기 전용 OS 명령(df/free/dmesg 등)을 외부 웹 테이블로 실행하는 점검 탭
  METRICS_ENABLED=true            # 지표 수집/비교/예측/권고 탭 (이력은 OUTPUT_DIR 의 이전 실행 결과)
  DISABLED_CHECKS=""
  PSQL_BIN=psql
}

load_conf() {
  local file=$1 line key val re_kv re_dq re_sq
  [ -r "$file" ] || die "설정 파일을 읽을 수 없습니다: $file"
  re_kv='^([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
  re_dq='^"([^"]*)"'
  re_sq="^'([^']*)'"
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#"${line%%[![:space:]]*}"}"
    case $line in ''|'#'*) continue;; esac
    if [[ $line =~ $re_kv ]]; then
      key=${BASH_REMATCH[1]}
      val=${BASH_REMATCH[2]}
      case $key in
        GP_*|GPCC_*|DB_*|STORE_*|OUTPUT_*|DISABLED_*|METRICS_*|OS_*|TH_*|PSQL_BIN) ;;
        *) die "설정 파일에 허용되지 않은 키: $key" ;;
      esac
      if [[ $val =~ $re_dq ]]; then
        val=${BASH_REMATCH[1]}
      elif [[ $val =~ $re_sq ]]; then
        val=${BASH_REMATCH[1]}
      else
        val=${val%%#*}
        val="${val%"${val##*[![:space:]]}"}"
      fi
      printf -v "$key" '%s' "$val"
    else
      die "설정 파일 형식 오류 (KEY=VALUE 형식이어야 함): $line"
    fi
  done < "$file"
}

validate_conf() {
  case $GP_VERSION in auto|6|7) ;; *) die "GP_VERSION 은 auto/6/7 중 하나여야 합니다: $GP_VERSION";; esac
  case $GPCC_VERSION in auto|6) ;; *) die "GPCC_VERSION=$GPCC_VERSION 은 지원하지 않습니다 (auto/6). GPCC 미사용 시 GPCC_ENABLED=false";; esac
  case $GPCC_SCHEMA in auto|gpmetrics|gpperfmon) ;; *) die "GPCC_SCHEMA 는 auto/gpmetrics/gpperfmon 중 하나";; esac
  case $GP_STRICT_VERSION_CHECK in true|false) ;; *) die "GP_STRICT_VERSION_CHECK 는 true/false";; esac
  case $GPCC_ENABLED in true|false) ;; *) die "GPCC_ENABLED 는 true/false";; esac
  case $METRICS_ENABLED in true|false) ;; *) die "METRICS_ENABLED 는 true/false";; esac
  case $OS_CHECKS_ENABLED in true|false) ;; *) die "OS_CHECKS_ENABLED 는 true/false";; esac
  case $STORE_ENABLED in true|false) ;; *) die "STORE_ENABLED 는 true/false";; esac
  [[ $STORE_SCHEMA =~ ^[a-z_][a-z0-9_]*$ ]] || die "STORE_SCHEMA 는 소문자/숫자/_ 만 허용: $STORE_SCHEMA"
  [[ $GPCC_DBNAME =~ ^[A-Za-z0-9_.-]+$ ]] || die "GPCC_DBNAME 형식 오류"
  is_number "$STORE_RETENTION_DAYS" || die "STORE_RETENTION_DAYS 는 숫자"
  is_number "$DB_STATEMENT_TIMEOUT_SEC" || die "DB_STATEMENT_TIMEOUT_SEC 는 숫자"
  is_number "$GPCC_STATEMENT_TIMEOUT_SEC" || die "GPCC_STATEMENT_TIMEOUT_SEC 는 숫자"
  is_number "$GPCC_RETENTION_DAYS" || die "GPCC_RETENTION_DAYS 는 숫자"
  [[ $GPCC_FAILED_STATUSES =~ ^[A-Za-z_,]+$ ]] || die "GPCC_FAILED_STATUSES 는 영문/_/콤마만 허용"
}
