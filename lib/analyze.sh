# shellcheck shell=bash
# 지표 수집(metrics/), 진단 권고 SQL(advice/), 그리고 이를 이용한 분석 탭:
#   report.compare  이전 점검 대비 비교
#   report.forecast 용량 예측 (임계치 도달 예상일)
#   report.advice   조치 권고 (자동 생성)
# 이력은 OUTPUT_DIR 아래의 이전 실행 디렉터리(metrics.dat / results.dat)를 읽어 사용한다 (저장소 DB 불필요).

# 임계치 값: TH_<name> 설정이 있으면 그 값, 없으면 기본값. 숫자만 허용.
th_get() {  # <name> <default>
  local ov="TH_$1" v
  v=${!ov-}
  [ -n "$v" ] || v=$2
  is_number "$v" || die "임계치 $1 값이 숫자가 아닙니다: $v"
  printf '%s' "$v"
}

# 파일 헤더의 "-- default: k=v ..." 에서 k 의 기본값
hdr_default() {  # <file> <key>
  local pair
  for pair in $(hdr "$1" default); do
    [ "${pair%%=*}" = "$2" ] && { printf '%s' "${pair#*=}"; return 0; }
  done
  return 1
}

# 분석 탭 허용 여부 (--only/--exclude/DISABLED_CHECKS)
tab_allowed() {  # <name>
  if [ -n "$EXCLUDE" ] && name_matches "$1" "$EXCLUDE"; then return 1; fi
  if [ -n "$DISABLED_CHECKS" ] && name_matches "$1" "$DISABLED_CHECKS"; then return 1; fi
  if [ -n "$ONLY" ] && ! name_matches "$1" "$ONLY"; then return 1; fi
  return 0
}

# metrics/advice 파일 실행 허용 여부. 분석 탭이 하나라도 허용되면 의존 데이터(dep=1)이므로 --only 와 무관하게 수집한다.
rowfile_allowed() {  # <name> <dep: 0|1>
  if [ -n "$EXCLUDE" ] && name_matches "$1" "$EXCLUDE"; then return 1; fi
  if [ -n "$DISABLED_CHECKS" ] && name_matches "$1" "$DISABLED_CHECKS"; then return 1; fi
  [ "$2" = 1 ] && return 0
  [ -z "$ONLY" ] && return 0
  name_matches "$1" "$ONLY"
}

# metrics/*.sql 또는 advice/*.sql 실행. 각 파일은 고정 컬럼 N개를 반환하고, 결과 행을 <outfile> 에 모은다.
# 실패/SKIP 은 $RUN_DIR/analysis.log 에 기록하고 계속 진행한다 (점검 결과에는 영향 없음).
run_rowfiles() {  # <dir> <columns> <outfile> <dep 0|1> <numeric-col-index or 0>
  local dir=$1 columns=$2 outfile=$3 dep=$4 numcol=$5
  local f name profile gps requires defaults needs db body sqlfile out errf n var reason rc ncols
  : > "$outfile"
  ncols=$(printf '%s\n' $columns | wc -l | tr -d ' ')
  for f in "$ROOT/$dir"/*.sql; do
    [ -f "$f" ] || continue
    name=$(hdr "$f" name); profile=$(hdr "$f" profile); gps=$(hdr "$f" gp)
    requires=$(hdr "$f" requires); defaults=$(hdr "$f" default); needs=$(hdr "$f" gpcc_needs); db=$(hdr "$f" db)
    [ -n "$profile" ] || profile=daily
    [ -n "$gps" ] || gps="6,7"
    [ -n "$name" ] || { log_warn "헤더에 name 이 없는 파일: $f"; continue; }
    [ "$(profile_rank "$PROFILE")" -ge "$(profile_rank "$profile")" ] || continue
    rowfile_allowed "$name" "$dep" || continue
    if ! in_list "$GP_MAJOR" "$gps"; then echo "$name: GPDB $GP_MAJOR 미지원" >> "$RUN_DIR/analysis.log"; continue; fi

    reason=""
    for n in $requires; do
      cap_check "$n" || reason+="${CAP_REASON}; "
    done
    if [ -n "$reason" ]; then echo "$name: 필요 객체 없음/권한 부족: ${reason%; }" >> "$RUN_DIR/analysis.log"; continue; fi

    if [ "$db" = gpcc ]; then
      gpcc_init
      if [ $? -ne 0 ]; then echo "$name: $GPCC_MSG" >> "$RUN_DIR/analysis.log"; continue; fi
      reason=""
      for n in $needs; do var="GPCC_HAS_$n"; [ "${!var-0}" = 1 ] || reason+="$n "; done
      if [ -n "$reason" ]; then echo "$name: GPCC 컬럼 없음: ${reason% }" >> "$RUN_DIR/analysis.log"; continue; fi
    fi

    body=$(render_body "$f")
    if [[ $body == *"{{"* ]]; then echo "$name: 치환되지 않은 placeholder" >> "$RUN_DIR/analysis.log"; continue; fi
    sqlfile="$WORK/rowfile.sql"; out="$WORK/rowfile.out"; errf="$WORK/rowfile.err"
    build_section_sql_file "$name" "$columns" "$body" "$sqlfile"
    build_psql_vars "$defaults"
    log_debug "$dir $name"
    if [ "$db" = gpcc ]; then
      pq_gpcc "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"; rc=$?
    else
      pq "${PSQL_VARS[@]}" -f "$sqlfile" >"$out" 2>"$errf"; rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      echo "$name: 실행 오류: $(first_line "$errf")" >> "$RUN_DIR/analysis.log"
      log_debug "$name 실행 오류: $(first_line "$errf")"
      continue
    fi
    # 컬럼 수가 맞고 (numcol 지정 시) 해당 컬럼이 숫자인 행만 채택
    awk -F"$US" -v nc="$ncols" -v num="$numcol" '
      NF == nc && (num == 0 || $num ~ /^-?[0-9]+(\.[0-9]+)?$/) { print }' "$out" >> "$outfile"
  done
}

run_metrics() {
  METRICS_FILE="$RUN_DIR/metrics.dat"; : > "$METRICS_FILE"
  [ "$METRICS_ENABLED" = true ] || return 0
  local dep=0
  tab_allowed report.compare && dep=1
  tab_allowed report.forecast && dep=1
  tab_allowed report.advice && dep=1
  run_rowfiles metrics "metric label mkey value unit" "$METRICS_FILE" "$dep" 4
}

run_advice_sql() {
  ADVICE_SQL_FILE="$WORK/advice_sql.rows"; : > "$ADVICE_SQL_FILE"
  [ "$METRICS_ENABLED" = true ] || return 0
  local dep=0
  tab_allowed report.advice && dep=1
  run_rowfiles advice "priority target action reason command" "$ADVICE_SQL_FILE" "$dep" 0
}

# ---------------------------------------------------------------- 이력
# 완성된 이전 실행 + 현재 실행을 시간순으로 출력: "days<TAB>profile<TAB>dir"  (days = 1970-01-01 기준 일수, 소수 포함)
hist_list() {
  local d base date prof rest hms tab
  tab=$(printf '\t')
  for d in "$OUTPUT_DIR"/*/healthcheck_*; do
    [ -d "$d" ] || continue
    if [ "$d" != "$RUN_DIR" ]; then [ -f "$d/run.meta" ] || continue; fi
    base=${d##*/}; date=${d%/*}; date=${date##*/}
    [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
    rest=${base#healthcheck_}; prof=${rest%%_*}; rest=${rest#*_}; hms=${rest%%_*}
    [[ $hms =~ ^[0-9]{6}$ ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$date" "$hms" "$prof" "$d"
  done | sort -t "$tab" -k1,1 -k2,2 | awk -F'\t' '
    function dn(y, m, d,   era, yoe, doy, doe) {
      y -= (m <= 2); era = int(y / 400); yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return era * 146097 + doe - 719468
    }
    {
      split($1, a, "-")
      printf "%.5f\t%s\t%s\n", dn(a[1] + 0, a[2] + 0, a[3] + 0) + (substr($2, 1, 2) * 3600 + substr($2, 3, 2) * 60 + substr($2, 5, 2)) / 86400, $3, $4
    }'
}

# awk 공용: 값 서식 (단위별)
ANALYZE_AWK_FUNCS='
function absv(x) { return x < 0 ? -x : x }
function fmtv(v, u,   a, s) {
  a = absv(v); s = (v < 0) ? "-" : ""
  if (u == "bytes") {
    if (a >= 1073741824) return sprintf("%s%.2f GB", s, a / 1073741824)
    if (a >= 1048576) return sprintf("%s%.1f MB", s, a / 1048576)
    if (a >= 1024) return sprintf("%s%.1f KB", s, a / 1024)
    return sprintf("%s%d B", s, a)
  }
  if (u == "gb") return sprintf("%.1f GB", v)
  if (u == "sec") return sprintf("%.2f 초", v)
  if (v == int(v)) return sprintf("%d", v)
  return sprintf("%.2f", v)
}
function minabs(u) { return (u == "bytes") ? 104857600 : (u == "gb") ? 5 : (u == "sec") ? 1 : 5 }
function sevrank(s) { return (s == "CRIT") ? 3 : (s == "ERROR") ? 2 : (s == "WARN") ? 1 : 0 }'

# ---------------------------------------------------------------- 분석 탭 공통
write_analysis_section() {  # <key> <title> <headers> <columns> <wide> <state> <msg> <datfile>
  local rows=0
  if [ -s "$8" ]; then cp "$8" "$RUN_DIR/section_$1.dat"; rows=$(grep -c . "$8"); else : > "$RUN_DIR/section_$1.dat"; fi
  write_section_meta "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$rows"
}

# ---------------------------------------------------------------- 이전 점검 대비 비교
gen_compare() {
  local hist="$WORK/hist.tsv" prevline prevdir prevdays curdays warn_pct nrows msg
  local out="$WORK/compare.out" adv="$WORK/compare.adv"
  : > "$out"; : > "$adv"; : > "$WORK/compare.m"; : > "$WORK/compare.c"
  hist_list > "$hist"
  warn_pct=$(th_get compare_warn_pct 30); nrows=$(th_get compare_rows 60)
  curdays=$(awk -F'\t' -v c="$RUN_DIR" '$3 == c { print $1 }' "$hist")
  prevline=$(awk -F'\t' -v c="$RUN_DIR" -v p="$PROFILE" '$3 != c && $2 == p { l = $0 } END { print l }' "$hist")
  if [ -z "$prevline" ]; then
    write_analysis_section compare "이전 점검 대비 비교" "구분|항목|대상|이전|현재|증감|증감률(%)|판정|이전 점검 시각" \
      "cat label item prev cur delta pct flag prevtime" "" OK \
      "비교할 이전 점검 결과가 없습니다 (같은 프로파일 '$PROFILE' 의 이전 실행이 필요합니다. 다음 실행부터 비교됩니다)" "$out"
    return 0
  fi
  prevdays=${prevline%%$'\t'*}; prevdir=${prevline##*$'\t'}
  local prevname=${prevdir##*/} prevdate=${prevdir%/*}; prevdate=${prevdate##*/}
  msg="기준: 이전 점검 ${prevdate} ${prevname} (판정 기준 증감률 ${warn_pct}% 이상 & 최소 변화량 이상)"

  : > "$WORK/compare.rows"
  # 점검 상태 변화 (악화/개선/신규): sortkey1 sortkey2 cat label item prev cur delta pct flag
  if [ -f "$prevdir/results.dat" ]; then
    awk -F"$US" -v OFS="$US" "$ANALYZE_AWK_FUNCS"'
      FNR == NR { r = sevrank($4); if (!($2 in ps) || r > pr[$2]) { ps[$2] = $4; pr[$2] = r }; next }
      { r = sevrank($4); if (!($2 in cs) || r > cr[$2]) { cs[$2] = $4; cr[$2] = r } }
      END {
        for (n in cs) {
          if (!(n in ps)) { if (cr[n] > 0) print 0, 0, "점검", "점검 상태", n, "-", cs[n], "", "", "신규 이상"; continue }
          if (cr[n] == pr[n]) continue
          if (cr[n] > pr[n]) print 0, 0, "점검", "점검 상태", n, ps[n], cs[n], "", "", "악화"
          else print 0, 1, "점검", "점검 상태", n, ps[n], cs[n], "", "", "개선"
        }
      }' "$prevdir/results.dat" "$RUN_DIR/results.dat" >> "$WORK/compare.rows"
  fi

  # 지표 변화
  if [ -s "$prevdir/metrics.dat" ] && [ -s "$METRICS_FILE" ]; then
    awk -F"$US" -v OFS="$US" -v warn="$warn_pct" -v advf="$adv" "$ANALYZE_AWK_FUNCS"'
      FNR == NR { pv[$1 US $3] = $4; next }
      {
        k = $1 US $3; u = $5; cur = $4 + 0
        if (!(k in pv)) { print 1, 2000000, "지표", $2, $3, "-", fmtv(cur, u), "", "", "신규"; next }
        prev = pv[k] + 0; d = cur - prev
        pct = (prev != 0) ? 100 * d / absv(prev) : ""
        inv = ($1 == "disk_free_gb")
        bad = 0; note = ""
        if (pct != "" && absv(d) >= minabs(u)) {
          if (!inv && pct >= warn) { bad = 1; note = "▲ 급증(주의)" }
          else if (inv && pct <= -warn) { bad = 1; note = "▼ 급감(주의)" }
          else if (absv(pct) >= warn) note = (d > 0) ? "▲ 증가" : "▼ 감소"
        }
        sk = (pct == "") ? 0 : absv(pct)
        print 1, sprintf("%.3f", (bad ? 0 : 1000000) - sk), "지표", $2, $3, fmtv(prev, u), fmtv(cur, u), (d >= 0 ? "+" : "") fmtv(d, u), (pct == "" ? "-" : sprintf("%+.1f", pct)), note
        if (bad) {
          reason = fmtv(prev, u) " → " fmtv(cur, u) " (" sprintf("%+.1f", pct) "%)"
          act = inv ? "여유 공간 급감: 사용량 증가 원인(대용량 적재/임시파일/로그) 확인" : "이전 점검 대비 급증: 원인 확인"
          print 3, "이전 점검 대비", $2 " (" $3 ")", act, reason, "" > advf
        }
      }' "$prevdir/metrics.dat" "$METRICS_FILE" >> "$WORK/compare.rows"
  else
    msg="$msg / 이전 실행에 지표(metrics.dat)가 없어 지표 비교는 다음 실행부터 가능합니다"
  fi

  # 점검 상태 변화 먼저, 그 다음 지표(주의 항목 먼저, 변화율 큰 순)
  sort -t "$US" -k1,1n -k2,2n "$WORK/compare.rows" | cut -d "$US" -f3- \
    | awk -F"$US" -v OFS="$US" -v pt="$prevdate $prevname" '{ print $1, $2, $3, $4, $5, $6, $7, $8, pt }' \
    | head -n "$nrows" > "$out"
  [ -s "$out" ] || msg="$msg / 비교할 지표/점검 변화가 없음"
  write_analysis_section compare "이전 점검 대비 비교" "구분|항목|대상|이전|현재|증감|증감률(%)|판정|이전 점검 시각" \
    "cat label item prev cur delta pct flag prevtime" "" OK "$msg" "$out"
}

# ---------------------------------------------------------------- 용량 예측
gen_forecast() {
  local hist="$WORK/hist.tsv" now win minpts minspan critgb warngb critdays warndays nrows
  local out="$WORK/forecast.out" adv="$WORK/forecast.adv" msg
  : > "$out"; : > "$adv"
  [ -s "$hist" ] || hist_list > "$hist"
  now=$(awk -F'\t' -v c="$RUN_DIR" '$3 == c { print $1 }' "$hist")
  win=$(th_get forecast_window_days 30); minpts=$(th_get forecast_min_points 3); minspan=$(th_get forecast_min_span_days 1)
  critdays=$(th_get forecast_crit_days 14); warndays=$(th_get forecast_warn_days 30); nrows=$(th_get forecast_rows 40)
  critgb=$(th_get disk_free_gb_crit "$(hdr_default "$ROOT/checks/30_storage_disk_free.sql" disk_free_gb_crit || echo 30)")
  warngb=$(th_get disk_free_gb_warn "$(hdr_default "$ROOT/checks/30_storage_disk_free.sql" disk_free_gb_warn || echo 100)")

  awk -F'\t' -v OFS="$US" -v US="$US" -v now="$now" -v win="$win" -v minpts="$minpts" -v minspan="$minspan" \
      -v critgb="$critgb" -v warngb="$warngb" -v critdays="$critdays" -v warndays="$warndays" -v advf="$adv" "$ANALYZE_AWK_FUNCS"'
    function daysto(cur, thr, slope) {
      if (cur <= thr) return 0
      if (slope >= 0) return -1
      return (cur - thr) / (-slope)
    }
    function dtxt(dv, thr) {
      if (dv < 0) return "도달 안 함 (<=" thr "GB)"
      if (dv == 0) return "이미 도달 (<=" thr "GB)"
      return sprintf("%.0f일 후 (<=%sGB)", dv, thr)
    }
    $1 + 0 < now - win { next }
    {
      x = $1 - now; f = $3 "/metrics.dat"
      while ((getline line < f) > 0) {
        n = split(line, a, US)
        if (n < 5) continue
        if (a[1] != "db_size_bytes" && a[1] != "disk_free_gb" && a[1] != "table_size_bytes") continue
        k = a[1] US a[3]
        if (!(k in cnt)) { keys[++nk] = k; mt[k] = a[1]; lb[k] = a[2]; it[k] = a[3]; un[k] = a[5]; minx[k] = x; maxx[k] = x }
        y = a[4] + 0
        cnt[k]++; sx[k] += x; sy[k] += y; sxx[k] += x * x; sxy[k] += x * y; syy[k] += y * y
        if (x < minx[k]) minx[k] = x
        if (x >= maxx[k]) { maxx[k] = x; lastv[k] = y }
      }
      close(f)
    }
    END {
      for (i = 1; i <= nk; i++) {
        k = keys[i]
        if (absv(maxx[k]) > 0.000001) continue          # 이번 실행에 없는 항목(삭제된 DB 등)은 제외
        n = cnt[k]; cur = lastv[k]; u = un[k]; span = maxx[k] - minx[k]
        den = n * sxx[k] - sx[k] * sx[k]
        basis = sprintf("%d점 / %.1f일", n, span)
        if (n < minpts || span < minspan || den < 0.000000001) {
          lvl = 0; lvlt = "데이터 부족"; slope = ""; d30 = "-"; d90 = "-"; wt = "-"; ct = "-"; dd = 99999999
          st = "-"
        } else {
          slope = (n * sxy[k] - sx[k] * sy[k]) / den
          dy = n * syy[k] - sy[k] * sy[k]
          r2 = (dy > 0.000000001) ? ((n * sxy[k] - sx[k] * sy[k]) ^ 2) / (den * dy) : 1
          basis = basis sprintf(" / R²=%.2f", r2)
          p30 = cur + slope * 30; p90 = cur + slope * 90
          d30 = (u == "gb" && p30 < 0) ? "0 이하 (고갈)" : fmtv(p30, u)
          d90 = (u == "gb" && p90 < 0) ? "0 이하 (고갈)" : fmtv(p90, u)
          st = (slope >= 0 ? "+" : "") fmtv(slope, u) "/일"
          wt = "-"; ct = "-"; dd = 99999999; lvl = 1; lvlt = "참고"
          if (mt[k] == "disk_free_gb") {
            dw = daysto(cur, warngb, slope); dc = daysto(cur, critgb, slope)
            wt = dtxt(dw, warngb); ct = dtxt(dc, critgb)
            dd = (dc >= 0) ? dc : 99999999
            if (cur <= critgb || (dc >= 0 && dc <= critdays)) { lvl = 3; lvlt = "위험" }
            else if (cur <= warngb || (dw >= 0 && dw <= warndays) || (dc >= 0 && dc <= warndays)) { lvl = 2; lvlt = "주의" }
            else { lvl = 1; lvlt = "양호" }
            if (r2 < 0.5 && lvl > 1) lvlt = lvlt " (추세 불안정)"
            if (lvl >= 2) {
              reason = "현재 " fmtv(cur, u) ", 일 " fmtv(slope, u) " 변화, crit(" critgb "GB)까지 " (dc == 0 ? "이미 도달" : (dc > 0 ? sprintf("약 %.0f일", dc) : "도달 안 함")) " (" basis ")"
              print (lvl == 3 ? 1 : 2), "용량 예측", it[k], "디스크 여유 소진 예상: 불필요 데이터(오래된 파티션/임시 테이블/로그) 정리 또는 용량 증설 계획", reason, "" > advf
            }
          }
        }
        if (mt[k] != "disk_free_gb") { lvl = (lvl == 0) ? 0 : 1 }
        print 9 - lvl, sprintf("%.0f", (dd > 99999998 ? 99999999 : dd)), lb[k], it[k], fmtv(cur, u), (st == "" ? "-" : st), d30, d90, wt, ct, lvlt, basis
      }
    }' "$hist" | sort -t "$US" -k1,1n -k2,2n | cut -d "$US" -f3- | head -n "$nrows" > "$out"

  if [ ! -s "$out" ]; then
    msg="용량 예측에 사용할 지표 이력이 없습니다 (metric.* 수집이 꺼져 있거나 필요 객체가 없음: $RUN_DIR/analysis.log 참고)"
  elif ! grep -qv "데이터 부족" "$out"; then
    msg="예측에 필요한 이력이 부족합니다: 최소 ${minpts}회, ${minspan}일 이상 점검 결과가 쌓여야 합니다 (일 1회 daily 실행 권장)"
  else
    msg="최근 ${win}일 이력의 선형 추세로 계산한 추정치입니다. 임계치(여유 공간): warn<=${warngb}GB, crit<=${critgb}GB. 급격한 변화/계절성은 반영하지 못합니다"
  fi
  write_analysis_section forecast "용량 예측" "항목|대상|현재|일 변화량|30일 후|90일 후|warn 도달|crit 도달|판정|근거(이력)" \
    "label item cur slope d30 d90 warn_at crit_at level basis" "basis" OK "$msg" "$out"
}

# ---------------------------------------------------------------- 조치 권고
gen_advice() {
  local raw="$WORK/advice.raw" out="$WORK/advice.out" nrows msg total
  nrows=$(th_get advice_rows 50)
  : > "$raw"; : > "$out"
  # 1) 이번 점검 결과 (CRIT/ERROR/WARN)
  awk -F"$US" -v OFS="$US" '
    $4 == "CRIT" || $4 == "WARN" || $4 == "ERROR" {
      pri = ($4 == "CRIT") ? 1 : 2
      act = $8
      if (act == "" && $4 == "ERROR") act = "점검 실행 오류 원인 확인 (권한/객체/접속)"
      if (act == "") next
      print pri, "점검(" $4 ")", $2, act, $7, ""
    }' "$RUN_DIR/results.dat" >> "$raw"
  # 2) 진단 SQL (bloat, 통계 누락 등): priority target action reason command
  if [ -s "${ADVICE_SQL_FILE:-/dev/null}" ]; then
    awk -F"$US" -v OFS="$US" '{ p = ($1 ~ /^[123]$/) ? $1 : 3; print p, "진단", $2, $3, $4, $5 }' "$ADVICE_SQL_FILE" >> "$raw"
  fi
  # 3) 예측 / 이전 대비 비교
  [ -s "$WORK/forecast.adv" ] && cat "$WORK/forecast.adv" >> "$raw"
  [ -s "$WORK/compare.adv" ] && cat "$WORK/compare.adv" >> "$raw"

  awk -F"$US" -v OFS="$US" '
    !seen[$0]++ {
      lbl = ($1 == 1) ? "긴급" : ($1 == 2) ? "권고" : "참고"
      print $1, lbl, $2, $3, $4, $5, $6
    }' "$raw" | sort -s -t "$US" -k1,1n -k3,3 | cut -d "$US" -f2- | head -n "$nrows" > "$out"
  total=$(grep -c . "$out")
  if [ "$total" -eq 0 ]; then
    msg="자동 생성된 조치 권고가 없습니다 (이상 없음)"
  else
    msg="점검 결과, 진단 SQL, 용량 예측, 이전 점검 대비 비교에서 자동 생성한 권고입니다. 명령은 참고용이며 이 프로그램은 실행하지 않습니다. 실행 전 영향도와 시간대를 검토하세요"
  fi
  write_analysis_section advice "조치 권고" "우선순위|출처|대상|권고 조치|근거|참고 명령" \
    "pri source target action reason cmd" "action reason cmd" OK "$msg" "$out"
}

run_analysis() {
  tab_allowed report.compare && gen_compare
  # 예측/권고가 비교 결과를 참조하므로 순서 고정: compare -> forecast -> advice
  tab_allowed report.forecast && gen_forecast
  tab_allowed report.advice && gen_advice
  return 0
}
