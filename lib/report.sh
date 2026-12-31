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
#report{display:none}
.rpt-h3{font-size:14px;margin:16px 0 4px}.rpt-sum{margin:2px 0 6px;font-size:13px}.rpt-ok{color:#2e7d32;font-size:13px}
table.sortable th{cursor:pointer;user-select:none;white-space:nowrap}table.sortable th:hover{background:#e3f2fd}
table.sortable th.asc:after{content:' ▲';font-size:10px}table.sortable th.desc:after{content:' ▼';font-size:10px}
.pdfbtn{float:right;margin-left:6px;border:0;background:#c62828;color:#fff;padding:8px 14px;border-radius:6px;cursor:pointer;font-size:13px;font-weight:bold}
@media print{
  @page{size:A4 landscape;margin:10mm}
  body{margin:0}
  .tabbar,.pdfbtn{display:none!important}
  body.rpt>*:not(#report){display:none!important}
  body.rpt #report{display:block;page:rpt}
  @page rpt{size:A4 portrait;margin:12mm}
  #report table{font-size:11px}#report h2{page-break-after:avoid}#report .rpt-h3{page-break-after:avoid}
  .tab{display:block!important;page-break-before:always}
  .tab:first-of-type{page-break-before:auto}
  .b{-webkit-print-color-adjust:exact;print-color-adjust:exact}
  th{-webkit-print-color-adjust:exact;print-color-adjust:exact}
  tr{page-break-inside:avoid}
  td.wide{max-width:none}
}
</style></head><body>
EOS
    echo '<button class="pdfbtn" type="button" onclick="downloadPdf()">전체 PDF 다운로드</button>'
    echo '<button class="pdfbtn" type="button" onclick="downloadReport()" style="background:#1565c0">요약 보고서 PDF</button>'
    echo "<h1>Greenplum 정기점검 리포트 - $(html_esc "$(meta_get "$d" REPORT_DATE)") ($(html_esc "$(meta_get "$d" PROFILE)"))</h1>"
    echo "<p>대상: $(html_esc "$(meta_get "$d" TARGET_HOST)") / GPDB $(html_esc "$(meta_get "$d" GP_VERSION)") / 시작 $(html_esc "$(meta_get "$d" STARTED_AT)") / 종료 $(html_esc "$(meta_get "$d" FINISHED_AT)") / 종합 <span class=\"b $(meta_get "$d" OVERALL)\">$(meta_get "$d" OVERALL)</span></p>"
    echo "<p>CRIT $(meta_get "$d" COUNT_CRIT) / ERROR $(meta_get "$d" COUNT_ERROR) / WARN $(meta_get "$d" COUNT_WARN) / OK $(meta_get "$d" COUNT_OK) / SKIP $(meta_get "$d" COUNT_SKIP)</p>"
    html_tabbar "$d"
    echo '<div id="t_main" class="tab active">'
    html_sections "$d" main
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
    html_report_view "$d"
    html_tab_script
    echo "</body></html>"
  } > "$d/report.html"
}

# 요약 보고서(PDF 출력용). 화면에서는 숨겨져 있고 "요약 보고서 PDF" 버튼을 누르면 이것만 인쇄된다.
# 내용: 종합 판정 / 조치 필요 항목 / 인프라 탭(a01~a13)의 WARN·CRIT 항목(탭당 최대 10건) / 우선 조치 권고(긴급·권고 최대 10건)
html_report_view() {
  local d=$1 overall m key title state msg headers columns avail
  overall=$(meta_get "$d" OVERALL)
  echo '<div id="report">'
  echo "<h1>Greenplum 정기점검 요약 보고서</h1>"
  echo "<p class=\"rpt-sum\">점검일 $(html_esc "$(meta_get "$d" REPORT_DATE)") ($(html_esc "$(meta_get "$d" PROFILE)")) / 대상 $(html_esc "$(meta_get "$d" TARGET_HOST)") / GPDB $(html_esc "$(meta_get "$d" GP_VERSION)")<br>점검 시간 $(html_esc "$(meta_get "$d" STARTED_AT)") ~ $(html_esc "$(meta_get "$d" FINISHED_AT)")</p>"
  html_sections "$d" main
  echo "<h2>1. 종합 판정</h2>"
  echo "<p>종합 <span class=\"b $overall\">$overall</span> &nbsp; 전체 $(meta_get "$d" COUNT_TOTAL)건 : CRIT $(meta_get "$d" COUNT_CRIT) / ERROR $(meta_get "$d" COUNT_ERROR) / WARN $(meta_get "$d" COUNT_WARN) / OK $(meta_get "$d" COUNT_OK) / SKIP $(meta_get "$d" COUNT_SKIP)</p>"
  case $overall in
    CRIT)  echo "<p>즉시 조치가 필요한 항목(CRIT)이 있습니다. 아래 조치 필요 항목을 우선 확인하세요.</p>";;
    ERROR) echo "<p>실행 오류가 있어 일부 항목을 점검하지 못했습니다. 오류 항목을 확인하세요.</p>";;
    WARN)  echo "<p>주의가 필요한 항목(WARN)이 있습니다.</p>";;
    *)     echo "<p class=\"rpt-ok\">모든 점검 항목이 정상입니다.</p>";;
  esac
  echo "<h2>2. 조치 필요 항목</h2>"
  sorted_results "$d" | awk -F"$US" "$HTML_AWK_FUNCS"'
    BEGIN { print "<table><tr><th>상태</th><th>항목</th><th>결과</th><th>조치 권고</th></tr>" }
    $4=="CRIT" || $4=="ERROR" || $4=="WARN" {
      n++
      printf "<tr><td><span class=\"b %s\">%s</span></td><td>%s</td><td>%s</td><td class=\"rec\">%s</td></tr>\n", $4, $4, esc($2), esc($7), esc($8)
    }
    END { print "</table>"; if (!n) print "<p class=\"rpt-ok\">없음</p>" }'
  echo "<h2>3. 인프라 주요 점검 (이상 항목만)</h2>"
  avail=0
  for m in "$d"/section_a[0-9][0-9]_*.meta; do
    [ -f "$m" ] || continue
    avail=1
    key=$(section_get "$m" NAME); title=$(section_get "$m" TITLE); state=$(section_get "$m" STATE)
    msg=$(section_get "$m" MESSAGE); headers=$(section_get "$m" HEADERS); columns=$(section_get "$m" COLUMNS)
    echo "<h3 class=\"rpt-h3\">$(html_esc "$title")</h3>"
    if [ "$state" != OK ]; then
      echo "<p class=\"rpt-sum\"><span class=\"b $state\">$state</span> $(html_esc "$msg")</p>"
      continue
    fi
    awk -F"$US" -v US="$US" -v hdr="$headers" -v cols="$columns" -v max=10 "$HTML_AWK_FUNCS"'
      BEGIN { nh = split(hdr, hn, "|"); nc = split(cols, cn, " ")
              for (i = 1; i <= nc; i++) if (si == 0 && (cn[i] == "state" || cn[i] == "status")) si = i }
      { tot++
        if (si && $si == "CRIT") { c++; crit[c] = $0 }
        else if (si && $si == "WARN") { w++; warn[w] = $0 } }
      END {
        if (!si) { print "<p class=\"rpt-sum\">(상태 컬럼 없음)</p>"; exit }
        if (tot == 0) { print "<p class=\"rpt-ok\">데이터 없음</p>"; exit }
        printf "<p class=\"rpt-sum\">전체 %d건 중 <b>CRIT %d</b> / <b>WARN %d</b></p>\n", tot, c, w
        if (c + w == 0) { print "<p class=\"rpt-ok\">이상 없음</p>"; exit }
        printf "<table><tr>"
        for (i = 1; i <= nc; i++) printf "<th>%s</th>", esc(hn[i] != "" ? hn[i] : cn[i])
        print "</tr>"
        shown = 0
        for (k = 1; k <= c && shown < max; k++) { shown++; line(crit[k]) }
        for (k = 1; k <= w && shown < max; k++) { shown++; line(warn[k]) }
        print "</table>"
        if (c + w > shown) printf "<p class=\"rpt-sum\">외 %d건은 해당 탭에서 확인하세요.</p>\n", c + w - shown
      }
      function line(r,   f, i, v) {
        split(r, f, US)
        printf "<tr>"
        for (i = 1; i <= nc; i++) {
          v = esc(f[i])
          if (f[i] ~ /^(OK|WARN|CRIT|SKIP|ERROR)$/) v = "<span class=\"b " f[i] "\">" f[i] "</span>"
          printf "<td>%s</td>", v
        }
        print "</tr>"
      }' "$d/section_$key.dat"
  done
  [ "$avail" = 1 ] || echo "<p class=\"rpt-sum\">인프라 점검 탭이 없습니다 (--only 로 제외되었거나 미실행).</p>"
  if [ -s "$d/section_advice.dat" ]; then
    echo "<h2>4. 우선 조치 권고</h2>"
    awk -F"$US" "$HTML_AWK_FUNCS"'
      BEGIN { print "<table><tr><th>우선순위</th><th>출처</th><th>대상</th><th>권고 조치</th><th>근거</th></tr>" }
      $1 == "긴급" || $1 == "권고" { if (n < 10) { n++
        printf "<tr><td>%s</td><td>%s</td><td>%s</td><td class=\"rec\">%s</td><td>%s</td></tr>\n", esc($1), esc($2), esc($3), esc($4), esc($5) } }
      END { print "</table>"; if (!n) print "<p class=\"rpt-ok\">긴급/권고 항목 없음</p>" }' "$d/section_advice.dat"
  fi
  echo "<p class=\"rpt-sum\" style=\"margin-top:18px;color:#777\">자동 생성 보고서 (gphc $(html_esc "$(meta_get "$d" TOOL_VERSION)")). 상세 내용은 report.html 의 각 탭을 참고하세요.</p>"
  echo '</div>'
}

# 섹션 meta 에서 값 읽기: section_get <meta파일> <KEY>
section_get() { sed -n "s/^$2=//p" "$1" | head -1; }

html_tabbar() {
  local d=$1 m key title
  echo '<div class="tabbar"><button class="tb active" data-t="main">종합결과</button>'
  for m in "$d"/section_*.meta; do
    [ -f "$m" ] || continue
    key=$(section_get "$m" NAME); title=$(section_get "$m" TITLE)
    case $key in main_*) continue;; esac
    echo "<button class=\"tb\" data-t=\"s_$(html_esc "$key")\">$(html_esc "$title")</button>"
  done
  echo '</div>'
}

# html_sections <run_dir> [main]: main 이면 main_ 섹션만 래퍼 없이(종합결과 탭 상단용), 아니면 main_ 제외 전체를 탭으로 출력
html_sections() {
  local d=$1 mode=${2:-tabs} m key title state msg rows headers columns wide
  for m in "$d"/section_*.meta; do
    [ -f "$m" ] || continue
    key=$(section_get "$m" NAME); title=$(section_get "$m" TITLE); state=$(section_get "$m" STATE)
    case $key in main_*) [ "$mode" = main ] || continue;; *) [ "$mode" != main ] || continue;; esac
    msg=$(section_get "$m" MESSAGE); rows=$(section_get "$m" ROWS)
    headers=$(section_get "$m" HEADERS); columns=$(section_get "$m" COLUMNS); wide=$(section_get "$m" WIDE)
    [ "$mode" = main ] || echo "<div id=\"t_s_$(html_esc "$key")\" class=\"tab\">"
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
          printf "<table class=\"sortable\"><tr>"
          for (i = 1; i <= nc; i++) printf "<th>%s</th>", esc(hn[i] != "" ? hn[i] : cn[i])
          print "</tr>"
        }
        {
          printf "<tr>"
          for (i = 1; i <= nc; i++) {
            w = (index(" " wide " ", " " cn[i] " ") > 0) ? " class=\"wide\"" : ""
            v = esc($i)
            if ($i ~ /^(OK|WARN|CRIT|SKIP|ERROR)$/) v = "<span class=\"b " $i "\">" $i "</span>"
            printf "<td%s>%s</td>", w, v
          }
          print "</tr>"
        }
        END { print "</table>" }' "$d/section_$key.dat"
    fi
    [ "$mode" = main ] || echo "</div>"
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
// 섹션 표: 헤더 클릭으로 정렬 (숫자/문자 자동 판별, 다시 클릭하면 오름/내림 전환)
document.querySelectorAll('table.sortable').forEach(function (t) {
  var ths = t.rows[0].cells;
  Array.prototype.forEach.call(ths, function (th, i) {
    th.title = '클릭하여 정렬';
    th.onclick = function () {
      var asc = !th.classList.contains('asc');
      Array.prototype.forEach.call(ths, function (x) { x.classList.remove('asc', 'desc'); });
      th.classList.add(asc ? 'asc' : 'desc');
      var rows = Array.prototype.slice.call(t.rows, 1);
      function val(r) { return r.cells[i] ? r.cells[i].textContent.trim() : ''; }
      function num(v) { var n = parseFloat(v.replace(/,/g, '')); return (v !== '' && /^-?[0-9][0-9,]*\.?[0-9]*%?$/.test(v)) ? n : NaN; }
      rows.sort(function (a, b) {
        var x = val(a), y = val(b), nx = num(x), ny = num(y), c;
        if (!isNaN(nx) && !isNaN(ny)) c = nx - ny; else c = x.localeCompare(y, 'ko', { numeric: true });
        return asc ? c : -c;
      });
      rows.forEach(function (r) { t.tBodies[0].appendChild(r); });
    };
  });
});
// PDF 다운로드: 인쇄 대화상자에서 "PDF로 저장" 선택. 인쇄 시 모든 탭 표시 + 근거(details) 펼침
var _opened = [], _title = document.title;
window.addEventListener('beforeprint', function () {
  _opened = [];
  document.querySelectorAll('details').forEach(function (d) { if (!d.open) { d.open = true; _opened.push(d); } });
  var h = document.querySelector('h1');
  document.title = (h ? h.textContent : _title).replace(/[\\\/:*?"<>|]/g, '_').trim();
});
window.addEventListener('afterprint', function () {
  _opened.forEach(function (d) { d.open = false; });
  document.title = _title;
});
function downloadPdf() { window.print(); }
// 요약 보고서: 종합 판정 + 조치 필요 항목 + 인프라 주요 이상 항목만 출력
function downloadReport() {
  document.body.classList.add('rpt');
  window.print();
}
window.addEventListener('afterprint', function () { document.body.classList.remove('rpt'); });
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
