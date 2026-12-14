#!/usr/bin/env bash
# scripts/check-acceptance-evidence.sh 的行為測試（離線）。
#
# 每條規則都有一個會讓它失敗的 known-bad fixture，斷言離開碼與輸出裡的規則 id（不只看離開碼）；
# 「不該擋」的寫法（\| 跳脫、前後空白、對齊列的冒號、沒有首尾 |、欄位順序不同、CRLF）
# 放在正控組，由 exit 0 證明。
#
# Run: bash tests/check-acceptance-evidence.test.sh   (exit 0 = all pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-acceptance-evidence.sh"
pass=0; fail=0

bash -n "$CHECK" || { echo "SYNTAX ERROR in $CHECK"; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp:?}"' EXIT

# 斷言 helper 先定義，之後才有任何呼叫（未定義的函式會讓斷言靜默跳過）
ok() { pass=$((pass + 1)); }
ng() { echo "  FAIL  $1"; echo "        $2"; fail=$((fail + 1)); }
OUT=""; RC=0
run() { OUT="$(bash "$CHECK" "$@" 2>&1)"; RC=$?; }
# check_out <name> <期望 rc> [grep -E pattern...]：離開碼要對，輸出要含每個 pattern
check_out() {
  local name="$1" want="$2" p; shift 2
  if [ "$RC" != "$want" ]; then
    ng "$name" "期望 rc=$want，實得 $RC；輸出：$(printf '%s' "$OUT" | head -c 500)"; return
  fi
  for p in "$@"; do
    printf '%s\n' "$OUT" | grep -Eq -- "$p" || { ng "$name" "輸出缺少 /$p/；輸出：$(printf '%s' "$OUT" | head -c 500)"; return; }
  done
  ok
}
check_absent() { # check_absent <name> <pattern>
  if printf '%s\n' "$OUT" | grep -Eq -- "$2"; then ng "$1" "輸出不該含 /$2/；輸出：$(printf '%s' "$OUT" | head -c 500)"; else ok; fi
}
# doc <檔名>：stdin 寫成 $tmp/<檔名>，印出路徑
doc() { cat > "$tmp/$1"; printf '%s' "$tmp/$1"; }
# case_ <name> <期望 rc> <檔名> [--reviewed] [--review-only] [pattern...]：stdin 是文件內容
case_() {
  local name="$1" want="$2" f="$3" flags=(); shift 3
  while [ "${1:-}" = --reviewed ] || [ "${1:-}" = --review-only ]; do flags+=("$1"); shift; done
  f="$(doc "$f")"
  run ${flags[@]+"${flags[@]}"} "$f"
  check_out "$name" "$want" "$@"
}

# ---------------------------------------------------------------------
# 正控組
# ---------------------------------------------------------------------
case_ "好例子 → 0" 0 good.md <<'EOF'
# Summary

## Acceptance evidence

| criterion | source | evidence | status |
|---|---|---|---|
| 拒收空輸入 | owner | `bash t.sh` rc=0；RED：expected 2 got 0 | pass |
| 段落存在 | spec | logs/run.log | pass |
| 線上行為 | agent | | not-verified |
EOF

# \| 跳脫在 criterion：沒處理好的話 source 會變成「b」→ source-invalid
# 也涵蓋：沒有首尾 |、前後空白、對齊列帶冒號、表頭大小寫與順序不同、source／status 包反引號
case_ "跳脫、空白、對齊列、欄位順序 → 0" 0 tricky.md <<'EOF'
  Status | Evidence | Criterion | Source
:---|:---:|---:|---
   pass   |   `grep -c 'a\|b' f` rc=0   |  a \| b  |   `issue`
`not-verified` |  | c | owner
EOF
check_absent "跳脫：不該報 source-invalid" 'source-invalid'

# CRLF：MSYS gawk 讀檔時自己會把 \r\n 當換行，不加 shim 在 Windows 量不到腳本裡的 sub(/\r$/)；
# shim 用 BINMODE=3 讓 \r 原樣保留（同 tests/check-plugin.test.sh 的 CRLF 節），任何平台都有鑑別力
REAL_AWK="$(command -v awk)"
mkdir -p "$tmp/awkshim"
printf '#!/bin/sh\nexec "%s" -v BINMODE=3 "$@"\n' "$REAL_AWK" > "$tmp/awkshim/awk"
chmod +x "$tmp/awkshim/awk"
OLD_PATH="$PATH"; PATH="$tmp/awkshim:$PATH"
printf '| criterion | source | evidence | status |\r\n|---|---|---|---|\r\n| a | owner | rc=0 | not-verified |\r\n| b | spec |  | not-verified |\r\n' > "$tmp/crlf.md"
run "$tmp/crlf.md"; check_out "CRLF → 0" 0
printf '| criterion | source | evidence | status |\r\n|---|---|---|---|\r\n| a | | rc=0 | pass |\r\n' > "$tmp/crlf-bad.md"
run "$tmp/crlf-bad.md"; check_out "CRLF 壞列仍抓得到 → 1" 1 'crlf-bad\.md:3: \[source-empty\]'
printf '| criterion | source | evidence | status |\r\n|---|---|---|---|\r\n| a | owner | rc=0 | pass |\r\n\r\n## 未處理的審查意見\r\n' > "$tmp/crlf-rv.md"
run --reviewed "$tmp/crlf-rv.md"; check_out "CRLF 的段落標題 → 0" 0
PATH="$OLD_PATH"

# ---------------------------------------------------------------------
# 負控組：每一類錯誤各一個 known-bad
# ---------------------------------------------------------------------
case_ "沒有表格 → 1" 1 none.md 'none\.md:0: \[evidence-table\]' <<'EOF'
# Summary

驗收都過了。
EOF

# 四欄各缺一次（其餘三欄加一個無關欄，欄數仍是 4）
for miss in criterion source evidence status; do
  hdr=""
  for c in criterion source evidence status; do
    if [ "$c" = "$miss" ]; then hdr="$hdr| note "; else hdr="$hdr| $c "; fi
  done
  case_ "表頭缺 $miss → 1" 1 "miss-$miss.md" "miss-$miss\\.md:0: \\[evidence-table\\]" \
    < <(printf '%s|\n|---|---|---|---|\n| a | owner | rc=0 | pass |\n' "$hdr")
done

case_ "表頭後沒有對齊列 → 1" 1 no-delim.md 'no-delim\.md:0: \[evidence-table\]' <<'EOF'
| criterion | source | evidence | status |
| a | owner | rc=0 | pass |
| b | owner | rc=0 | pass |
EOF

case_ "對齊列欄數與表頭不同 → 1" 1 delim-count.md 'delim-count\.md:0: \[evidence-table\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|
| a | owner | rc=0 | pass |
EOF

# 刻意的取捨（協調者 2026-12-10 裁定）：清單項內縮排 4 欄以上的表格不認，訊息要提示放回頂層，不能只說找不到。
case_ "清單項內縮排 4 欄的表格 → 1 並提示放回頂層" 1 list-4sp.md 'list-4sp\.md:0: \[evidence-table\].*頂層' <<'EOF'
- 驗收證據：

    | criterion | source | evidence | status |
    |---|---|---|---|
    | a | owner | rc=0 | pass |
EOF

case_ "表格只在 fenced block 裡 → 1" 1 fenced.md '\[evidence-table\]' <<'EOF'
```
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
```
EOF

# 圍欄要由同一種字元、長度不短於開頭、後面只剩空白的行關閉（2026-12-11 Codex 抓到：四反引號圍欄內的 ```
# 會提前關閉，整張表與審查段都在 code block 裡卻回 0）。GitHub GFM 渲染（gh api markdown）核對過。
case_ "四反引號圍欄內的 \`\`\` 不關閉圍欄 → 1" 1 fence4.md --reviewed 'fence4\.md:0: \[evidence-table\]' 'fence4\.md:0: \[review-section\]' <<'EOF'
````
```
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |

## 未處理的審查意見
無
````
EOF
case_ "~~~~ 圍欄內的 ~~~ 不關閉圍欄 → 1" 1 fence4t.md 'fence4t\.md:0: \[evidence-table\]' <<'EOF'
~~~~
~~~
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
~~~~
EOF
case_ "\`\`\`\`\` 後接文字不是結束圍欄 → 1" 1 fence-info.md 'fence-info\.md:0: \[evidence-table\]' <<'EOF'
```
```` x
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
```
EOF
case_ "較長的結束圍欄可以關閉 → 0" 0 fence-long.md <<'EOF'
```
code
`````
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
EOF

# 表格遇到另一種區塊（引言、清單項、分隔線）就結束，那一行不是資料列（2026-12-11 Codex 抓到：引言被當列誤報）。
# GitHub GFM 渲染核對過：> note、- x、1. x、2. x、***、--- 都會斷表；不帶 | 的一般文字行仍是資料列。
case_ "表格後緊接引言、清單、分隔線 → 0" 0 tbl-blocks.md <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
> Note from reviewer
EOF
for blk in '- item | x' '* item' '+ item' '1. one' '2) two' '***' '---' '  > note' '>' '-'; do
  OUT="$(printf '| criterion | source | evidence | status |\n|---|---|---|---|\n| a | owner | rc=0 | pass |\n%s\n' "$blk" | bash "$CHECK" - 2>&1)"; RC=$?
  check_out "表格後緊接 [$blk] → 0" 0
done
case_ "斷表後的壞列不再算資料列，但前面的壞列照抓 → 1" 1 tbl-blocks-bad.md 'tbl-blocks-bad\.md:3: \[source-empty\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a |  | rc=0 | pass |
> note
EOF
check_absent "斷表：引言行不報" 'tbl-blocks-bad\.md:4:'
case_ "不帶 | 的一般文字行仍是資料列 → 1" 1 tbl-text.md 'tbl-text\.md:4: \[source-empty\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
bar
EOF

# 不會渲染的表格：HTML 註解、indented code、清單項下縮排的圍欄（都不能算「有表」）
case_ "表格在跨行 HTML 註解裡 → 1" 1 cmt.md 'cmt\.md:0: \[evidence-table\]' <<'EOF'
Summary
<!--
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
-->
EOF

case_ "HTML 註解裡有空行（空行不結束註解）→ 1" 1 cmt-blank.md 'cmt-blank\.md:0: \[evidence-table\]' <<'EOF'
Summary
<!-- PR 模板說明

| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |

-->
EOF

case_ "單行 HTML 註解之後的表格照常檢查 → 1" 1 cmt-one.md 'cmt-one\.md:4: \[source-invalid\]' <<'EOF'
<!-- 填下表 -->
| criterion | source | evidence | status |
|---|---|---|---|
| a | reviewer | rc=0 | pass |
EOF

case_ "縮排 3 格的跨行註解結束後的好表格 → 0" 0 cmt-ok.md <<'EOF'
   <!-- x
-->
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
EOF

# <pre> 等原樣區塊（2026-12-11 Codex 第 2 輪）：裡面的表與標題不渲染，不能算數；空行不結束它
case_ "表格只在 <pre> 裡（中間有空行）→ 1" 1 pre.md 'pre\.md:0: \[evidence-table\]' <<'EOF'
Summary
<pre>

| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
</pre>
EOF

case_ "表格在大寫 <PRE class> 裡 → 1" 1 pre-uc.md 'pre-uc\.md:0: \[evidence-table\]' <<'EOF'
<PRE class="x">
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
</PRE>
EOF

case_ "圍欄裡的 <pre> 不開原樣區塊，圍欄後的好表格照常算 → 0" 0 pre-in-fence.md <<'EOF'
```html
<pre>
```
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
EOF

case_ "<pre> 關閉後的好表格照常算 → 0" 0 pre-ok.md <<'EOF'
<pre>log</pre>
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
EOF

case_ "頂層縮排 4 格的表格（indented code）→ 1" 1 icode.md 'icode\.md:0: \[evidence-table\]' <<'EOF'
Summary

    | criterion | source | evidence | status |
    |---|---|---|---|
    | a | owner | rc=0 | pass |
EOF

case_ "頂層 tab 縮排的表格 → 1" 1 itab.md 'itab\.md:0: \[evidence-table\]' \
  < <(printf 'Summary\n\n\t| criterion | source | evidence | status |\n\t|---|---|---|---|\n\t| a | owner | rc=0 | pass |\n')

case_ "表頭 3 格、對齊列 tab 縮排（對齊列是 code）→ 1" 1 idelim.md 'idelim\.md:0: \[evidence-table\]' \
  < <(printf '   | criterion | source | evidence | status |\n \t|---|---|---|---|\n| a | owner | rc=0 | pass |\n')

case_ "表頭縮排 4 格（code）、對齊列不縮排 → 1" 1 ihdr.md 'ihdr\.md:0: \[evidence-table\]' <<'EOF'
Summary

    | criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
EOF

case_ "縮排 3 格的表格 → 0" 0 i3.md <<'EOF'
   | criterion | source | evidence | status |
   |---|---|---|---|
   | a | owner | rc=0 | pass |
EOF

case_ "清單項下縮排 4 格的反引號圍欄裡的表格 → 1" 1 lfence.md 'lfence\.md:0: \[evidence-table\]' <<'EOF'
Summary

- item
    ```
    | criterion | source | evidence | status |
    |---|---|---|---|
    | a | owner | rc=0 | pass |

    ```
EOF

case_ "清單項下縮排 4 格的 ~~~ 圍欄裡的表格 → 1" 1 lfence2.md 'lfence2\.md:0: \[evidence-table\]' <<'EOF'
1. item
    ~~~
    | criterion | source | evidence | status |
    |---|---|---|---|
    | a | owner | rc=0 | pass |
    ~~~
EOF

case_ "表格沒有資料列 → 1" 1 empty-table.md 'empty-table\.md:1: \[evidence-table\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|

後文
EOF

case_ "source 空 → 1" 1 src-empty.md 'src-empty\.md:4: \[source-empty\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |
| b |  | rc=0 | pass |
EOF
check_absent "source 空：只報那一列" 'src-empty\.md:3:'

case_ "source 不在四種內 → 1" 1 src-bad.md 'src-bad\.md:3: \[source-invalid\].*reviewer' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | reviewer | rc=0 | pass |
EOF

case_ "evidence 空且 status 不是 not-verified → 1" 1 ev-empty.md 'ev-empty\.md:3: \[evidence-empty\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner |  | pass |
EOF

case_ "evidence 空但 status=not-verified → 0" 0 ev-nv.md <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner |  | not-verified |
EOF

case_ "短列（缺 evidence／status 儲存格）→ 1" 1 short.md '\[evidence-empty\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a | owner |
EOF

case_ "多個問題逐條列出 → 1" 1 multi.md 'multi\.md:3: \[source-empty\]' 'multi\.md:3: \[evidence-empty\]' 'multi\.md:4: \[source-invalid\]' <<'EOF'
| criterion | source | evidence | status |
|---|---|---|---|
| a |  |  | pass |
| b | Owner | rc=0 | pass |
EOF

# ---------------------------------------------------------------------
# --reviewed：未處理的審查意見段
# ---------------------------------------------------------------------
TABLE='| criterion | source | evidence | status |
|---|---|---|---|
| a | owner | rc=0 | pass |'

# 用 < <(...) 餵 stdin，不要 printf | case_：管線右側跑在子 shell，pass／fail 的計數會整個遺失
case_ "--reviewed 缺段 → 1" 1 rv-missing.md --reviewed 'rv-missing\.md:0: \[review-section\]' < <(printf '%s\n' "$TABLE")

case_ "--reviewed 有段 → 0" 0 rv-ok.md --reviewed < <(printf '%s\n\n## 未處理的審查意見\n\n無\n' "$TABLE")

case_ "--reviewed 有段（其他層級、收尾 #）→ 0" 0 rv-ok2.md --reviewed < <(printf '%s\n\n### 未處理的審查意見 ###\n\n- Nit：命名，與本次無關\n' "$TABLE")

case_ "--reviewed 段只在 fenced block 裡 → 1" 1 rv-fenced.md --reviewed '\[review-section\]' < <(printf '%s\n\n```\n## 未處理的審查意見\n```\n' "$TABLE")

case_ "--reviewed 段只在 <pre> 裡 → 1" 1 rv-pre.md --reviewed 'rv-pre\.md:0: \[review-section\]' < <(printf '%s\n\n<pre>\n## 未處理的審查意見\n\n無\n</pre>\n' "$TABLE")
case_ "--reviewed 段只在跨行 HTML 註解裡 → 1" 1 rv-cmt.md --reviewed 'rv-cmt\.md:0: \[review-section\]' < <(printf '%s\n\n<!--\n\n## 未處理的審查意見\n\n無\n-->\n' "$TABLE")

case_ "--reviewed 段只在 indented code 裡 → 1" 1 rv-icode.md --reviewed 'rv-icode\.md:0: \[review-section\]' < <(printf '%s\n\n    ## 未處理的審查意見\n\t## 未處理的審查意見\n' "$TABLE")

case_ "--reviewed 標題文字不完全相同 → 1" 1 rv-near.md --reviewed '\[review-section\]' < <(printf '%s\n\n## 未處理的審查意見之外\n' "$TABLE")

case_ "不帶 --reviewed 缺段 → 0" 0 nrv.md < <(printf '%s\n' "$TABLE")

# --review-only：不帶驗收證據表的 PR 也要檢查段落存在
case_ "--reviewed --review-only 無表有段 → 0" 0 ro-ok.md --reviewed --review-only < <(printf '# Summary\n\n## 未處理的審查意見\n\n無\n')

case_ "--reviewed --review-only 無表缺段 → 1" 1 ro-missing.md --reviewed --review-only 'ro-missing\.md:0: \[review-section\]' < <(printf '# Summary\n\n沒有表格。\n')
check_absent "--review-only 無表缺段：不報 evidence-table" 'evidence-table'

case_ "--reviewed --review-only 帶壞表有段 → 0（只檢查段落）" 0 ro-badtable.md --reviewed --review-only < <(printf '| criterion | source | evidence | status |\n|---|---|---|---|\n| a | reviewer |  | pass |\n\n## 未處理的審查意見\n\n無\n')

case_ "--review-only --reviewed（順序相反）無表有段 → 0" 0 ro-order.md --review-only --reviewed < <(printf '## 未處理的審查意見\n\n無\n')

# ---------------------------------------------------------------------
# stdin
# ---------------------------------------------------------------------
OUT="$(printf '%s\n' "$TABLE" | bash "$CHECK" - 2>&1)"; RC=$?
check_out "stdin 好例子 → 0" 0
OUT="$(printf '# x\n' | bash "$CHECK" --reviewed - 2>&1)"; RC=$?
check_out "stdin 壞例子 → 1" 1 '<stdin>:0: \[evidence-table\]' '<stdin>:0: \[review-section\]'

# ---------------------------------------------------------------------
# 輸入或環境不足 → 2（fail-closed）
# ---------------------------------------------------------------------
run "$tmp/does-not-exist.md"; check_out "檔案不存在 → 2" 2 '讀不到檔案'
run;                         check_out "沒給輸入 → 2" 2 '沒給輸入'
run --reviewed;              check_out "只有旗標沒給輸入 → 2" 2 '沒給輸入'
run --strict "$tmp/good.md"; check_out "未知旗標 → 2" 2 '不認得的參數'
run --review-only "$tmp/good.md"; check_out "--review-only 單獨用 → 2" 2 '必須和 --reviewed 一起用'
run "$tmp/good.md" "$tmp/good.md"; check_out "兩個輸入 → 2" 2 '只能給一個輸入'
run "$tmp";                  check_out "輸入是目錄 → 2" 2 '讀不到檔案'
OUT="$(PATH="$tmp/nopath" "$(command -v bash)" "$CHECK" "$tmp/good.md" 2>&1)"; RC=$?
check_out "缺 awk → 2" 2 '缺 awk'
# awk 自己出錯（語法錯誤是 rc 1、致命錯誤是 rc 2）不能被當成 findings（1）或通過（0）
mkdir -p "$tmp/badawk"
for code in 1 2; do
  printf '#!/bin/sh\nexit %s\n' "$code" > "$tmp/badawk/awk"; chmod +x "$tmp/badawk/awk"
  OUT="$(PATH="$tmp/badawk:$PATH" bash "$CHECK" "$tmp/good.md" 2>&1)"; RC=$?
  check_out "awk 本身 rc=$code → 2" 2 'awk 執行失敗'
done

# ---------------------------------------------------------------------
echo
echo "check-acceptance-evidence.test: $pass passed, $fail failed"
[ "$fail" = 0 ]
