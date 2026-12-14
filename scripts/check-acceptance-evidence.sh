#!/usr/bin/env bash
# check-acceptance-evidence.sh — PR 描述的確定性格式檢查（唯讀，只看格式，不判斷證據內容對不對）。
#
# 用法：
#   bash scripts/check-acceptance-evidence.sh [--reviewed [--review-only]] <PR 描述的 markdown 檔>
#   gh pr view N --json body -q .body | bash scripts/check-acceptance-evidence.sh [--reviewed [--review-only]] -
#   --reviewed     這次有審查：另外要求「## 未處理的審查意見」段存在（沒有未處理項就寫「無」）
#   --review-only  只做 review-section 檢查、不要求驗收證據表（給不帶驗收證據表的 PR）；
#                  必須和 --reviewed 一起用，單獨用是離開碼 2
#
# 格式（mao-execute「PR description」與 mao-review「Triaging Findings」引用同一份）：
#   驗收證據表：一張 markdown 表格，表頭四欄 criterion | source | evidence | status（不分大小寫、
#   順序不限、可多欄），下一行是對齊列（|---|）。表格上方建議放「## Acceptance evidence」，不檢查。
#   不修理由段：標題文字為「未處理的審查意見」的 markdown 標題（# 的層級不拘）。
#
# 只擋這幾件事（括號內是輸出裡的規則 id）：
#   (evidence-table)  找不到驗收證據表（表頭四欄齊全且下一行是對齊列），或表格沒有任何資料列
#   (source-empty)    某列 source 是空的
#   (source-invalid)  某列 source 不是 owner／issue／spec／agent（可包一對反引號）
#   (evidence-empty)  某列 evidence 是空的，而 status 不是 not-verified
#   (review-section)  帶 --reviewed 而沒有「未處理的審查意見」段
# 帶 --review-only 時只報 review-section，其餘四條都不檢查。
# 不檢查 status 的其他值、證據內容是否屬實、表格以外的段落。
# 表格到空行、標題、圍欄、HTML 註解，或引言／清單項／分隔線開頭的行為止（那一行不算資料列）；不帶 | 的
# 一般文字行仍是資料列（同 GFM）。
# 不會渲染成表格／標題的位置不算：fenced code block（``` 或 ~~~，行首 0-3 格空白；由同種字元、長度不短於
# 開頭、後面只剩空白的行關閉）裡、HTML 註解
# （行首 0-3 格空白的 <!-- 起，到含 --> 的那一行為止，中間可有空行）裡、<pre>／<script>／<style>／<textarea>
# 區塊（同樣行首 0-3 格空白起，到含對應結束標籤的那一行為止）裡；行首縮排 4 欄以上（tab 進到
# 下一個 4 的倍數）的行不當表頭、對齊列或標題（indented code block）。
# 限制（不追蹤清單語意）：清單項內縮排 4 欄以上的表格也不認（偏嚴，回 1；mao-execute 規定的格式是
# 頂層標題加頂層表格，所以這是刻意的取捨，錯誤訊息會提示把表格放回頂層）；清單項內縮排 4 欄以上的
# 圍欄不當圍欄，所以它裡面縮排不到 4 欄的內容仍會被當成一般 markdown。
# 儲存格內的 \| 是字面的 |；首尾的 | 可有可無。
#
# 離開碼（同 scripts/check-plugin.sh）：0 通過；1 有問題（逐條印 <輸入>:<行號>: [規則] 說明，
# 整份文件層級的問題行號為 0）；2 輸入或環境不足（沒給輸入、檔案讀不到、未知旗標、缺 awk），
# fail-closed，不當成通過。
set -u
export LC_ALL=C

SECTION='未處理的審查意見'

usage() { sed -n '2,/^set -u/p' "${BASH_SOURCE[0]}" | sed '$d;s/^# \{0,1\}//' >&2; }
die_env() { echo "check-acceptance-evidence: 輸入或環境不足：$*" >&2; exit 2; }

REVIEWED=0
REVIEW_ONLY=0
INPUT=""
HAVE_INPUT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --reviewed) REVIEWED=1 ;;
    --review-only) REVIEW_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    -) [ "$HAVE_INPUT" = 0 ] || die_env "只能給一個輸入"; INPUT=-; HAVE_INPUT=1 ;;
    -*) die_env "不認得的參數：$1（用 --help 看用法）" ;;
    *) [ "$HAVE_INPUT" = 0 ] || die_env "只能給一個輸入"; INPUT="$1"; HAVE_INPUT=1 ;;
  esac
  shift
done
[ "$REVIEW_ONLY" = 0 ] || [ "$REVIEWED" = 1 ] || die_env "--review-only 必須和 --reviewed 一起用"
[ "$HAVE_INPUT" = 1 ] || die_env "沒給輸入（檔案路徑，或 - 讀 stdin）"
command -v awk >/dev/null 2>&1 || die_env "缺 awk"
if [ "$INPUT" = - ]; then
  NAME='<stdin>'
else
  [ -f "$INPUT" ] && [ -r "$INPUT" ] || die_env "讀不到檔案：$INPUT"
  NAME="$INPUT"
fi

# shellcheck disable=SC2016  # awk 程式本體，$ 是 awk 的欄位/錨點
AWK_PROG='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function unbt(s,   L) {
  s = trim(s); L = length(s)
  if (L >= 2 && substr(s, 1, 1) == "`" && substr(s, L, 1) == "`") s = trim(substr(s, 2, L - 2))
  return s
}
# 有沒有未跳脫的 |
function haspipe(line,   i, L, ch) {
  L = length(line)
  for (i = 1; i <= L; i++) {
    ch = substr(line, i, 1)
    if (ch == "\\" && substr(line, i + 1, 1) == "|") { i++; continue }
    if (ch == "|") return 1
  }
  return 0
}
# 把一列拆成 C[1..n]（已 trim），回傳 n；\| 是字面的 |，首尾的 | 可有可無
function splitrow(line,   s, n, i, L, ch, cur) {
  s = trim(line)
  if (substr(s, 1, 1) == "|") s = substr(s, 2)
  L = length(s)
  if (L > 0 && substr(s, L, 1) == "|" && !(L >= 2 && substr(s, L - 1, 1) == "\\")) s = substr(s, 1, L - 1)
  split("", C); n = 0; cur = ""; L = length(s)
  for (i = 1; i <= L; i++) {
    ch = substr(s, i, 1)
    if (ch == "\\" && i < L && substr(s, i + 1, 1) == "|") { cur = cur "|"; i++; continue }
    if (ch == "|") { C[++n] = trim(cur); cur = ""; continue }
    cur = cur ch
  }
  C[++n] = trim(cur)
  return n
}
function isdelim(line,   n, i) {
  if (!haspipe(line)) return 0
  n = splitrow(line)
  if (n != hn) return 0
  for (i = 1; i <= n; i++) if (C[i] !~ /^:?-+:?$/) return 0
  return 1
}
# 行首空白換算成欄數（tab 進到下一個 4 的倍數）；4 欄以上是 indented code（或清單內容），不當表頭、對齊列
function indentcol(s,   i, L, ch, col) {
  col = 0; L = length(s)
  for (i = 1; i <= L; i++) {
    ch = substr(s, i, 1)
    if (ch == " ") col++
    else if (ch == "\t") col += 4 - col % 4
    else break
  }
  return col
}
# 圍欄行（行首 0-3 格空白後接 3 個以上同種字元 ` 或 ~）回傳字元數，並把字元放 FC、其後的內容放 FREST；不是回 0
function fencelen(s,   t, n) {
  if (s !~ /^[ ]?[ ]?[ ]?(```|~~~)/) return 0
  t = s; sub(/^[ ]+/, "", t); FC = substr(t, 1, 1); n = 0
  while (substr(t, n + 1, 1) == FC) n++
  FREST = substr(t, n + 1)
  return n
}
# 會結束表格的其他區塊開頭（GFM：引言、清單項、分隔線；gh api markdown 核對過）。呼叫端已保證縮排 < 4 欄
function blockstart(s,   t, u) {
  t = s; sub(/^[ \t]+/, "", t)
  if (substr(t, 1, 1) == ">") return 1
  if (t ~ /^[-*+]([ \t]|$)/ || t ~ /^[0-9]+[.)]([ \t]|$)/) return 1
  u = t; gsub(/[ \t]/, "", u)
  return (u ~ /^([*][*][*]+|---+|___+)$/)
}
function finding(ln, rule, msg) {
  if (REVIEW_ONLY && rule != "review-section") return   # --review-only：只看段落，不要求表格
  printf "%s:%s: [%s] %s\n", NAME, ln, rule, msg; nf++ }
function closetable() {
  if (st == 2 && trows == 0) finding(hline, "evidence-table", "驗收證據表沒有任何資料列")
  st = 0
}
function checkrow(line, ln,   n, src, ev, stt) {
  n = splitrow(line)
  src = (cs <= n) ? unbt(C[cs]) : ""
  ev  = (ce <= n) ? C[ce] : ""
  stt = (ct <= n) ? unbt(C[ct]) : ""
  if (src == "") finding(ln, "source-empty", "source 是空的（要寫 owner／issue／spec／agent）")
  else if (src != "owner" && src != "issue" && src != "spec" && src != "agent")
    finding(ln, "source-invalid", "source「" src "」不是 owner／issue／spec／agent")
  if (ev == "" && stt != "not-verified")
    finding(ln, "evidence-empty", "evidence 是空的，status 卻不是 not-verified")
}
BEGIN { NAME = ENVIRON["CAE_NAME"]; SECTION = ENVIRON["CAE_SECTION"]; st = 0; tables = 0; nf = 0; infence = 0; incomment = 0; inraw = ""; seen = 0 }
{
  sub(/\r$/, "")
  line = $0
  if (incomment) { if (index(line, "-->")) incomment = 0; next }
  # GFM 第 1 類 HTML 區塊（<pre>、<script>、<style>、<textarea>，不分大小寫）：從開頭標籤那一行到含對應
  # 結束標籤的那一行（含）都是原樣文字，中間的空行不結束它，裡面的 | 與 # 不渲染成表格／標題
  # （2026-12-11 Codex 第 2 輪：<pre> 裡的表與標題被當成已滿足）
  lt = tolower(line)
  # 順序：先處理「已經在裡面」的區塊（原樣區塊、圍欄），才辨識新區塊的開頭——圍欄裡的 <pre> 不開原樣區塊，
  # 原樣區塊裡的 ``` 也不開圍欄（2026-12-11 Codex：開頭判斷排在 infence 之前時，圍欄內的 <pre> 吃掉後文）
  if (inraw != "") { if (index(lt, "</" inraw ">")) inraw = ""; next }
  fl = fencelen(line)
  if (infence) {
    # 結束圍欄：同種字元、長度不短於開頭、後面只剩空白（```` 開的區塊不會被裡面的 ``` 關掉）
    if (fl >= flen && FC == fch && trim(FREST) == "") infence = 0
    next
  }
  if (fl) { closetable(); infence = 1; fch = FC; flen = fl; next }
  if (lt ~ /^[ ]?[ ]?[ ]?<(pre|script|style|textarea)([ \t>]|$)/) {
    closetable(); t = lt; sub(/^[ ]*</, "", t); match(t, /^[a-z]+/); inraw = substr(t, 1, RLENGTH)
    if (index(lt, "</" inraw ">")) inraw = ""
    next
  }
  # HTML 註解區塊：行首 0-3 格空白的 <!-- 開始，到含 --> 的那一行（含）結束；中間的空行不會結束它
  if (line ~ /^[ ]?[ ]?[ ]?<!--/) { closetable(); if (!index(line, "-->")) incomment = 1; next }
  if (line ~ /^[ ]?[ ]?[ ]?#+[ \t]/ || line ~ /^[ ]?[ ]?[ ]?#+$/) {
    closetable()
    h = line; sub(/^[ \t]*#+/, "", h); h = trim(h); sub(/[ \t]+#+$/, "", h); sub(/^#+$/, "", h)
    if (h == SECTION) seen = 1
    next
  }
  if (st == 1) {
    if (indentcol(line) < 4 && isdelim(line)) { st = 2; tables++; trows = 0; next }
    st = 0                               # 不是對齊列：這行本身可能是另一張表的表頭，往下繼續判斷
  }
  if (st == 2) {
    if (trim(line) == "") { closetable(); next }
    if (indentcol(line) < 4 && blockstart(line)) { closetable(); next }   # 這行屬於下一個區塊，不是資料列
    trows++; checkrow(line, NR); next
  }
  if (indentcol(line) < 4 && haspipe(line)) {
    n = splitrow(line); cc = cs = ce = ct = 0
    for (i = 1; i <= n; i++) {
      k = tolower(C[i])
      if (k == "criterion") cc = i; else if (k == "source") cs = i
      else if (k == "evidence") ce = i; else if (k == "status") ct = i
    }
    if (cc && cs && ce && ct) { st = 1; hn = n; hline = NR }
  }
}
END {
  closetable()
  if (tables == 0) finding(0, "evidence-table", "找不到驗收證據表（表頭 criterion | source | evidence | status，下一行是對齊列 |---|；表格要放在頂層、行首縮排不超過 3 欄，清單項內縮排 4 欄以上的表不認）")
  if (REVIEWED && !seen) finding(0, "review-section", "帶 --reviewed，卻沒有「" SECTION "」段（沒有未處理項就寫「無」）")
  exit (nf > 0) ? 3 : 0                  # 3 = 有問題；awk 自己的語法／執行錯誤是 1 或 2，不會被誤當成 findings
}
'

# 名稱經 ENVIRON 傳入（-v 會解讀反斜線）；檔案以重新導向餵入（檔名含 = 時 awk 會把它當成變數指定）
if [ "$INPUT" = - ]; then
  CAE_NAME="$NAME" CAE_SECTION="$SECTION" awk -v "REVIEWED=$REVIEWED" -v "REVIEW_ONLY=$REVIEW_ONLY" "$AWK_PROG" >&2
else
  CAE_NAME="$NAME" CAE_SECTION="$SECTION" awk -v "REVIEWED=$REVIEWED" -v "REVIEW_ONLY=$REVIEW_ONLY" "$AWK_PROG" <"$INPUT" >&2
fi
rc=$?
case "$rc" in
  0) exit 0 ;;
  3) exit 1 ;;
  *) die_env "awk 執行失敗（rc=$rc）" ;;
esac
