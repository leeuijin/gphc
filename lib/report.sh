# shellcheck shell=bash
# 리포트 생성 (awk 기반). 입력: $RUN_DIR/results.dat, $RUN_DIR/run.meta

meta_get() { sed -n "s/^$2=//p" "$1/run.meta" | head -1; }

write_meta() {  # <run_dir>  (모든 파일이 쓰여진 뒤 마지막에 호출: run.meta 존재 = 완성된 실행)
  local d=$1 c_ok c_warn c_crit c_skip c_err total overall="OK" r
  c_ok=$(awk -F"$US" '$4=="OK"' "$d/results.dat" | wc -l | tr -d ' ')
  c_warn=$(awk -F"$US" '$4=="WARN"' "$d/results.dat" | wc -l | tr -d ' ')
  c_crit=$(awk -F"$US" '$4=="CRIT"' "$d/results.dat" | wc -l | tr -d ' ')
  c_skip=$(awk -F"$US" '$4=="SKIP"' "$d/results.dat" | wc -l | tr -d ' ')
  c_err=$(awk -F"$US" '$4=="ERROR"' "$d/results.dat" | wc -l | tr -d ' ')
  total=$(wc -l < "$d/results.dat" | tr -d ' ')
  if [ "$c_crit" -gt 0 ]; then overall=CRIT
  elif [ "$c_err" -gt 0 ]; then overall=ERROR
  elif [ "$c_warn" -gt 0 ]; then overall=WARN; fi
  {
    echo "RUN_ID=$RUN_ID"
    echo "REPORT_DATE=$REPORT_DATE"
    echo "PROFILE=$PROFILE"
    echo "STARTED_AT=$STARTED_AT"
    echo "FINISHED_AT=$(date '+%Y-%m-%dT%H:%M:%S%z' | sed -E 's/([+-][0-9]{2})([0-9]{2})$/\1:\2/')"
    echo "GP_VERSION=$GP_FULL"
    echo "GPCC_VERSION=$([ "$GPCC_ENABLED" = true ] && echo "$GPCC_VERSION" || echo disabled)"
    echo "TOOL_VERSION=$GPHC_VERSION"
    echo "TARGET_HOST=$DB_HOST"
    echo "COUNT_TOTAL=$total"
    echo "COUNT_OK=$c_ok"
    echo "COUNT_WARN=$c_warn"
    echo "COUNT_CRIT=$c_crit"
    echo "COUNT_SKIP=$c_skip"
    echo "COUNT_ERROR=$c_err"
    echo "OVERALL=$overall"
  } > "$d/run.meta.tmp" && mv "$d/run.meta.tmp" "$d/run.meta"
  r=$overall; OVERALL=$r
}

# 심각도 순(CRIT, ERROR, WARN, SKIP, OK) 정렬 후 이름순
sorted_results() {
  awk -F"$US" -v US="$US" '{
    r = ($4=="CRIT")?0 : ($4=="ERROR")?1 : ($4=="WARN")?2 : ($4=="SKIP")?3 : 4
    print r US $0
  }' "$1/results.dat" | sort -s -t "$US" -k1,1n -k3,3 | cut -d "$US" -f2-
}

make_text_report() {  # <run_dir>
  local d=$1
  {
    echo "Greenplum 정기점검 리포트 - $(meta_get "$d" REPORT_DATE) ($(meta_get "$d" PROFILE))"
    echo "대상: $(meta_get "$d" TARGET_HOST) / GPDB $(meta_get "$d" GP_VERSION) / 시작 $(meta_get "$d" STARTED_AT) / 종료 $(meta_get "$d" FINISHED_AT)"
    echo "종합: $(meta_get "$d" OVERALL) | CRIT $(meta_get "$d" COUNT_CRIT) / ERROR $(meta_get "$d" COUNT_ERROR) / WARN $(meta_get "$d" COUNT_WARN) / OK $(meta_get "$d" COUNT_OK) / SKIP $(meta_get "$d" COUNT_SKIP)"
    echo
    echo "[조치 필요 항목]"
    sorted_results "$d" | awk -F"$US" '
      $4=="CRIT" || $4=="ERROR" || $4=="WARN" {
        n++
        printf "[%s] %s (%s)\n    %s\n", $4, $2, $3, $7
        if ($5 != "" || $6 != "") printf "    값/임계치: %s / %s\n", $5, $6
        if ($8 != "") printf "    조치: %s\n", $8
        if ($9 != "") printf "    근거: %s\n", substr($9, 1, 600)
      }
      END { if (!n) print "  없음" }'
    echo
    echo "[전체 결과]"
    sorted_results "$d" | awk -F"$US" '{ printf "%-5s %-34s %s\n", $4, $2, substr($7, 1, 110) }'
    text_sections "$d"
  } > "$d/report.txt"
}

text_sections() {
  local d=$1 m key state rows headers columns wide
  for m in "$d"/section_*.meta; do
    [ -f "$m" ] || continue
    key=$(section_get "$m" NAME); state=$(section_get "$m" STATE); rows=$(section_get "$m" ROWS)
    headers=$(section_get "$m" HEADERS); columns=$(section_get "$m" COLUMNS); wide=$(section_get "$m" WIDE)
    echo
    echo "[$(section_get "$m" TITLE)]"
    if [ "$state" != OK ]; then
      echo "  $state: $(section_get "$m" MESSAGE)"
    elif [ "${rows:-0}" -eq 0 ]; then
      echo "  $(section_get "$m" MESSAGE)"
    else
      [ -z "$(section_get "$m" MESSAGE)" ] || echo "  * $(section_get "$m" MESSAGE)"
      awk -F"$US" -v hdr="$headers" -v cols="$columns" -v wide="$wide" '
        BEGIN { nh = split(hdr, hn, "|"); nc = split(cols, cn, " ") }
        {
          line = ""
          for (i = 1; i <= nc; i++) {
            if (index(" " wide " ", " " cn[i] " ") > 0) continue
            if ($i == "") continue
            line = line (line == "" ? "" : " | ") (hn[i] != "" ? hn[i] : cn[i]) "=" $i
          }
          printf "  %s\n", line
          for (i = 1; i <= nc; i++)
            if (index(" " wide " ", " " cn[i] " ") > 0 && $i != "")
              printf "      %s: %s\n", (hn[i] != "" ? hn[i] : cn[i]), substr($i, 1, 300)
        }' "$d/section_$key.dat"
    fi
  done
}

make_html_report() {  # <run_dir>
  local d=$1
  {
    cat <<'EOS'
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Greenplum 점검 리포트</title><style>
body{font-family:-apple-system,'Malgun Gothic',sans-serif;margin:24px;color:#222}
h1{font-size:20px}h2{font-size:16px;margin-top:28px}
table{border-collapse:collapse;width:100%;font-size:13px}
th,td{border:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top}
th{background:#f5f5f5}
.b{color:#fff;padding:1px 8px;border-radius:10px;font-size:12px;font-weight:bold}
.OK{background:#2e7d32}.WARN{background:#ef6c00}.CRIT{background:#c62828}.SKIP{background:#757575}.ERROR{background:#6a1b9a}
pre{background:#fafafa;border:1px solid #eee;padding:8px;overflow:auto;font-size:12px;white-space:pre-wrap}
.rec{color:#1565c0}
.tabbar{margin-top:18px;border-bottom:2px solid #ddd}
.tb{border:0;background:#f5f5f5;padding:8px 16px;margin-right:4px;cursor:pointer;font-size:14px;border-radius:6px 6px 0 0}
.tb.active{background:#1565c0;color:#fff;font-weight:bold}
.tab{display:none}.tab.active{display:block}
td.wide{max-width:520px;white-space:pre-wrap;word-break:break-all;font-size:12px}
.msg{padding:10px;background:#fff8e1;border:1px solid #ffe082;border-radius:4px}
</style></head><body>
EOS
    echo "<h1>Greenplum 정기점검 리포트 - $(html_esc "$(meta_get "$d" REPORT_DATE)") ($(html_esc "$(meta_get "$d" PROFILE)"))</h1>"
    echo "<p>대상: $(html_esc "$(meta_get "$d" TARGET_HOST)") / GPDB $(html_esc "$(meta_get "$d" GP_VERSION)") / 시작 $(html_esc "$(meta_get "$d" STARTED_AT)") / 종료 $(html_esc "$(meta_get "$d" FINISHED_AT)") / 종합 <span class=\"b $(meta_get "$d" OVERALL)\">$(meta_get "$d" OVERALL)</span></p>"
    echo "<p>CRIT $(meta_get "$d" COUNT_CRIT) / ERROR $(meta_get "$d" COUNT_ERROR) / WARN $(meta_get "$d" COUNT_WARN) / OK $(meta_get "$d" COUNT_OK) / SKIP $(meta_get "$d" COUNT_SKIP)</p>"
    html_tabbar "$d"
    echo '<div id="t_main" class="tab active">'
    echo "<h2>조치 필요 항목</h2>"
    sorted_results "$d" | awk -F"$US" "$HTML_AWK_FUNCS"'
      BEGIN { print "<table><tr><th>상태</th><th>항목</th><th>결과</th><th>값 / 임계치</th><th>조치 권고</th></tr>" }
      $4=="CRIT" || $4=="ERROR" || $4=="WARN" { n++; row() }
      END { print "</table>"; if (!n) print "<p>없음</p>" }'
    echo "<h2>전체 결과</h2>"
    sorted_results "$d" | awk -F"$US" "$HTML_AWK_FUNCS"'
      BEGIN { print "<table><tr><th>상태</th><th>항목</th><th>결과</th><th>값 / 임계치</th><th>조치 권고</th></tr>" }
      { row() }
      END { print "</table>" }'
    echo '</div>'
    html_sections "$d"
    html_tab_script
    echo "</body></html>"
  } > "$d/report.html"
}

# 섹션 meta 에서 값 읽기: section_get <meta파일> <KEY>
section_get() { sed -n "s/^$2=//p" "$1" | head -1; }

html_tabbar() {
  local d=$1 m key title
  echo '<div class="tabbar"><button class="tb active" data-t="main">점검 결과</button>'
  for m in "$d"/section_*.meta; do
    [ -f "$m" ] || continue
    key=$(section_get "$m" NAME); title=$(section_get "$m" TITLE)
    echo "<button class=\"tb\" data-t=\"s_$(html_esc "$key")\">$(html_esc "$title")</button>"
  done
  echo '</div>'
}

html_sections() {
  local d=$1 m key title state msg rows headers columns wide
  for m in "$d"/section_*.meta; do
    [ -f "$m" ] || continue
    key=$(section_get "$m" NAME); title=$(section_get "$m" TITLE); state=$(section_get "$m" STATE)
    msg=$(section_get "$m" MESSAGE); rows=$(section_get "$m" ROWS)
    headers=$(section_get "$m" HEADERS); columns=$(section_get "$m" COLUMNS); wide=$(section_get "$m" WIDE)
    echo "<div id=\"t_s_$(html_esc "$key")\" class=\"tab\">"
    echo "<h2>$(html_esc "$title")</h2>"
    if [ "$state" != OK ]; then
      echo "<p class=\"msg\"><span class=\"b $state\">$state</span> $(html_esc "$msg")</p>"
    elif [ "${rows:-0}" -eq 0 ]; then
      echo "<p class=\"msg\">$(html_esc "$msg")</p>"
    else
      [ -z "$msg" ] || echo "<p class=\"msg\">$(html_esc "$msg")</p>"
      awk -F"$US" -v hdr="$headers" -v cols="$columns" -v wide="$wide" "$HTML_AWK_FUNCS"'
        BEGIN {
          nh = split(hdr, hn, "|"); nc = split(cols, cn, " ")
          printf "<table><tr>"
          for (i = 1; i <= nc; i++) printf "<th>%s</th>", esc(hn[i] != "" ? hn[i] : cn[i])
          print "</tr>"
        }
        {
          printf "<tr>"
          for (i = 1; i <= nc; i++) {
            w = (index(" " wide " ", " " cn[i] " ") > 0) ? " class=\"wide\"" : ""
            printf "<td%s>%s</td>", w, esc($i)
          }
          print "</tr>"
        }
        END { print "</table>" }' "$d/section_$key.dat"
    fi
    echo "</div>"
  done
}

html_tab_script() {
  cat <<'EOS'
<script>
document.querySelectorAll('.tb').forEach(function (b) {
  b.onclick = function () {
    document.querySelectorAll('.tb,.tab').forEach(function (e) { e.classList.remove('active'); });
    b.classList.add('active');
    document.getElementById('t_' + b.getAttribute('data-t')).classList.add('active');
  };
});
</script>
EOS
}

html_esc() {
  local s=$1
  # 치환 문자열을 따옴표로 감싸 bash 5.2 의 patsub_replacement(& 특수처리)와 무관하게 동작시킨다
  s=${s//&/"&amp;"}; s=${s//</"&lt;"}; s=${s//>/"&gt;"}
  printf '%s' "$s"
}

# awk 공용 함수 (HTML 이스케이프 + 표 행 출력)
HTML_AWK_FUNCS='
function esc(s) { gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s); return s }
function row(   ev) {
  ev = ""
  if ($9 != "") ev = "<details><summary>근거</summary><pre>" esc($9) "</pre></details>"
  printf "<tr><td><span class=\"b %s\">%s</span></td><td>%s<br><small>%s</small></td><td>%s%s</td><td>%s<br><small>%s</small></td><td class=\"rec\">%s</td></tr>\n", \
    $4, $4, esc($2), esc($3), esc($7), ev, esc($5), esc($6), esc($8)
}'

make_reports() {
  make_text_report "$1"
  make_html_report "$1"
}

# GPCC 진단 텍스트 -> HTML (<pre>)
make_discover_html() {  # <txt 파일> <html 파일>
  {
    echo '<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8"><title>GPCC 스키마 진단</title>'
    echo '<style>body{font-family:-apple-system,"Malgun Gothic",sans-serif;margin:24px;color:#222}h1{font-size:20px}pre{background:#f6f8fa;border:1px solid #ddd;padding:12px;overflow:auto;font-size:13px;line-height:1.5}</style>'
    echo '</head><body><h1>GPCC 스키마 진단</h1><pre>'
    html_esc "$(cat "$1")"; echo
    echo '</pre></body></html>'
  } > "$2"
}
