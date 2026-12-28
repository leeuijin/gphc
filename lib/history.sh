# shellcheck shell=bash
# 점검 이력 화면: $OUTPUT_DIR/index.html 생성 (과거 실행 목록 + 필터 + 상세 리포트 링크)
# 입력: $OUTPUT_DIR/*/healthcheck_*/run.meta, results.dat (run.meta 가 있는 완성된 실행만)

make_history_index() {
  local out="$OUTPUT_DIR/index.html" tmp d rel issues
  tmp=$(mktemp "$OUTPUT_DIR/.index.XXXXXX") || return 1
  {
    cat <<'EOS'
<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8"><title>Greenplum 점검 이력</title><style>
body{font-family:-apple-system,'Malgun Gothic',sans-serif;margin:24px;color:#222}
h1{font-size:20px}
table{border-collapse:collapse;width:100%;font-size:13px;margin-top:12px}
th,td{border:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top}
th{background:#f5f5f5;cursor:pointer;white-space:nowrap}
tr:hover td{background:#fafcff}
.b{color:#fff;padding:1px 8px;border-radius:10px;font-size:12px;font-weight:bold}
.OK{background:#2e7d32}.WARN{background:#ef6c00}.CRIT{background:#c62828}.SKIP{background:#757575}.ERROR{background:#6a1b9a}
.bar{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin:12px 0}
.f{border:1px solid #ccc;background:#f5f5f5;padding:5px 12px;border-radius:14px;cursor:pointer;font-size:13px}
.f.active{background:#1565c0;color:#fff;border-color:#1565c0}
input{padding:5px 8px;border:1px solid #ccc;border-radius:4px;font-size:13px}
.trend{display:flex;gap:2px;align-items:flex-end;height:36px;margin:8px 0}
.trend a{width:10px;display:block;border-radius:2px 2px 0 0}
small{color:#666}.num{text-align:right;white-space:nowrap}
details summary{cursor:pointer;color:#1565c0}
</style></head><body>
<h1>Greenplum 점검 이력</h1>
EOS
    echo "<p><small>생성: $(date '+%Y-%m-%d %H:%M:%S') / 경로: $(html_esc "$OUTPUT_DIR")</small></p>"
    echo '<div id="trend" class="trend" title="최근 실행 (오래된 것 → 최신), 막대 높이 = 조치 필요 건수"></div>'
    cat <<'EOS'
<div class="bar" id="fp"><b>프로파일</b>
<button class="f active" data-k="p" data-v="">전체</button>
<button class="f" data-k="p" data-v="daily">daily</button>
<button class="f" data-k="p" data-v="weekly">weekly</button>
<button class="f" data-k="p" data-v="monthly">monthly</button></div>
<div class="bar" id="fs"><b>종합</b>
<button class="f active" data-k="s" data-v="">전체</button>
<button class="f" data-k="s" data-v="OK">OK</button>
<button class="f" data-k="s" data-v="WARN">WARN</button>
<button class="f" data-k="s" data-v="CRIT">CRIT</button>
<button class="f" data-k="s" data-v="ERROR">ERROR</button>
<input id="q" placeholder="날짜/호스트/항목 검색"> <span id="cnt"></span></div>
<table id="t"><thead><tr><th>실행 시작</th><th>프로파일</th><th>종합</th><th>CRIT</th><th>ERROR</th><th>WARN</th><th>OK</th><th>SKIP</th><th>대상 / 버전</th><th>소요</th><th>조치 필요 항목</th><th>리포트</th></tr></thead><tbody>
EOS
    for d in $(ls -d "$OUTPUT_DIR"/*/healthcheck_*/ 2>/dev/null | sed 's#/$##' | sort -r); do
      [ -f "$d/run.meta" ] || continue
      rel=${d#"$OUTPUT_DIR"/}
      issues=""
      [ -f "$d/results.dat" ] && issues=$(awk -F"$US" '$4=="CRIT"||$4=="ERROR"||$4=="WARN"{printf "%s%s [%s]", (n++?"|":""), $2, $4}' "$d/results.dat")
      awk -F= -v rel="$rel" -v issues="$issues" '
        function esc(s) { gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s); gsub(/"/, "\\&quot;", s); return s }
        { k = $1; v = substr($0, length($1) + 2); m[k] = v }
        END {
          st = m["STARTED_AT"]; fi = m["FINISHED_AT"]
          printf "<tr data-p=\"%s\" data-s=\"%s\" data-n=\"%d\">", esc(m["PROFILE"]), esc(m["OVERALL"]), m["COUNT_CRIT"] + m["COUNT_ERROR"] + m["COUNT_WARN"]
          ds = substr(st, 1, 19); sub(/T/, " ", ds)
          printf "<td>%s</td><td>%s</td><td><span class=\"b %s\">%s</span></td>", esc(ds), esc(m["PROFILE"]), esc(m["OVERALL"]), esc(m["OVERALL"])
          printf "<td class=\"num\">%s</td><td class=\"num\">%s</td><td class=\"num\">%s</td><td class=\"num\">%s</td><td class=\"num\">%s</td>", m["COUNT_CRIT"], m["COUNT_ERROR"], m["COUNT_WARN"], m["COUNT_OK"], m["COUNT_SKIP"]
          printf "<td>%s<br><small>GPDB %s</small></td><td class=\"num\" data-fi=\"%s\" data-st=\"%s\"></td>", esc(m["TARGET_HOST"]), esc(m["GP_VERSION"]), esc(fi), esc(st)
          n = split(issues, a, "|")
          if (issues == "") printf "<td><small>없음</small></td>"
          else {
            printf "<td><details><summary>%d건</summary>", n
            for (i = 1; i <= n; i++) printf "%s%s", (i > 1 ? "<br>" : ""), esc(a[i])
            printf "</details></td>"
          }
          printf "<td><a href=\"%s/report.html\">HTML</a> · <a href=\"%s/report.txt\">TXT</a></td></tr>\n", esc(rel), esc(rel)
        }' "$d/run.meta"
    done
    cat <<'EOS'
</tbody></table>
<script>
(function () {
  var rows = [].slice.call(document.querySelectorAll('#t tbody tr')), sel = {p: '', s: ''};
  function dur(td) {
    var a = Date.parse(td.dataset.st), b = Date.parse(td.dataset.fi);
    if (isNaN(a) || isNaN(b)) return '-';
    var s = Math.round((b - a) / 1000);
    return s >= 60 ? Math.floor(s / 60) + '분 ' + (s % 60) + '초' : s + '초';
  }
  rows.forEach(function (r) { var t = r.querySelector('td[data-st]'); t.textContent = dur(t); });
  function apply() {
    var q = document.getElementById('q').value.toLowerCase(), n = 0;
    rows.forEach(function (r) {
      var show = (!sel.p || r.dataset.p === sel.p) && (!sel.s || r.dataset.s === sel.s) &&
                 (!q || r.textContent.toLowerCase().indexOf(q) >= 0);
      r.style.display = show ? '' : 'none'; if (show) n++;
    });
    document.getElementById('cnt').textContent = n + ' / ' + rows.length + '건';
  }
  document.querySelectorAll('.f').forEach(function (b) {
    b.onclick = function () {
      sel[b.dataset.k] = b.dataset.v;
      document.querySelectorAll('.f[data-k="' + b.dataset.k + '"]').forEach(function (x) { x.classList.remove('active'); });
      b.classList.add('active'); apply();
    };
  });
  document.getElementById('q').oninput = apply;
  // 정렬: 헤더 클릭
  document.querySelectorAll('#t th').forEach(function (th, i) {
    var asc = true;
    th.onclick = function () {
      var tb = document.querySelector('#t tbody');
      rows.sort(function (a, b) {
        var x = a.cells[i].textContent, y = b.cells[i].textContent, nx = parseFloat(x), ny = parseFloat(y);
        var c = (!isNaN(nx) && !isNaN(ny)) ? nx - ny : x.localeCompare(y);
        return asc ? c : -c;
      });
      asc = !asc; rows.forEach(function (r) { tb.appendChild(r); });
    };
  });
  // 추이: 최근 60건
  var tr = document.getElementById('trend'), col = {OK: '#2e7d32', WARN: '#ef6c00', CRIT: '#c62828', ERROR: '#6a1b9a'};
  rows.slice(0, 60).reverse().forEach(function (r) {
    var a = document.createElement('a'), n = +r.dataset.n;
    a.style.height = Math.min(36, 4 + n * 4) + 'px'; a.style.background = col[r.dataset.s] || '#757575';
    a.title = r.cells[0].textContent + ' ' + r.dataset.p + ' ' + r.dataset.s + ' (조치 ' + n + '건)';
    a.href = r.querySelector('a').getAttribute('href'); tr.appendChild(a);
  });
  apply();
})();
</script></body></html>
EOS
  } > "$tmp" && mv "$tmp" "$out" || { rm -f "$tmp"; return 1; }
}
