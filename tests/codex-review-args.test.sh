#!/usr/bin/env bash
# Table-driven tests for scripts/codex-review.sh doc mode.
# 測三類離線可驗證的行為(不需要 codex、不會真的跑 review):
#   1. exit-2 呼叫端合約
#   2. 輪數超限警示(預設上限 diff 2 輪、doc 3 輪;超過印「超限警示」但照常續跑,絕不 STOP)
#   3. rate limit 判定(直接抽腳本裡的 pattern 與函式來測,不另抄一份以免 drift)
# 合法呼叫的正向路徑由人工 E2E 覆蓋(stub 測不出 codex flag 錯誤——歷史教訓)。
# Run: bash tests/codex-review-args.test.sh   (exit 0 = all pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/codex-review.sh"
DOC="$ROOT/README.md"   # 任一存在的檔案即可
pass=0; fail=0
# === TMP-PREAMBLE-BEGIN ===
# 暫存目錄: TMPDIR 若設成 Windows 路徑(例如 D:/Temp),mktemp 會回「D:/Temp/tmp.xxx」,含冒號,
# 放進 PATH 會被切斷(見 need_tmp)。有 cygpath(Git Bash／MSYS)就轉成 /d/Temp/… 形式。
# 【轉換失敗不能讓路徑變成空字串】(2026-10-14 codex 收尾抓到): 舊版直接把 $(cygpath …) 賦值給路徑,
# cygpath 失敗或印空時 tmpd 仍回傳成功、路徑為空,於是 "$DIR/bin/codex" 變成 /bin/codex,stub 被寫進
# 系統目錄、覆寫既有程式。所以: 轉換成功【且非空】才取代原路徑;最終路徑必須是存在、且【空的】目錄
# (剛建立的暫存目錄一定是空的;非空代表轉換拿到了別的東西,例如 /bin),否則回非 0。
tmpd() { local d u; d="$(mktemp -d)" || return 1
  case "$d" in *:*)
    if command -v cygpath >/dev/null 2>&1; then
      u="$(cygpath -u "$d" 2>/dev/null)" && [ -n "$u" ] && d="$u"
    fi ;;
  esac
  [ -n "$d" ] && [ -d "$d" ] || return 1
  # ls 失敗時 stdout 也是空的，只看輸出會把「列不出來」誤判成「空目錄」——先確認 ls 成功。
  local listing; listing="$(ls -A "$d" 2>/dev/null)" || return 1
  [ -z "$listing" ] || return 1
  printf '%s\n' "$d"
}
# 在任何寫入之前檢查 tmpd 的結果: 空字串／不是目錄／含冒號一律 FATAL 中止。
# 含冒號: PATH 的分隔符是冒號,"$DIR:$PATH" 會被切斷,stub 不在 PATH 上,command -v codex 就會找到
# 【真的 codex】——測試會真的送出諮詢(A 層審查者就因此誤叫了真 codex 15 次)。
need_tmp() { # $1=tmpd 的結果 $2=變數名稱
  if [ -z "$1" ] || [ ! -d "$1" ]; then
    echo "FATAL: 暫存目錄 $2 建立或轉換失敗(值 '$1'),中止——空路徑會讓 \"\$$2/bin/codex\" 變成 /bin/codex" >&2; exit 1
  fi
  case "$1" in *:*) echo "FATAL: 暫存目錄 $2='$1' 含冒號,PATH 會被切斷、可能叫到真的 codex" >&2; exit 1 ;; esac
}
FIX="$(tmpd)"; need_tmp "$FIX" FIX
# === TMP-PREAMBLE-END ===
# 全檔預設【沒有】審查專用 home: 本機若真的有 ~/.codex-review(HOME 沒被換掉的案例),腳本會改用它,
# 測試結果就跟著主機走。要測專用 home 的案例自己覆寫 CODEX_REVIEW_HOME。
export CODEX_REVIEW_HOME="$FIX/no-review-home"
# 使用者的 codex home 也要導開: 腳本把 codex 子程序的 LOCALAPPDATA 指到 $CODEX_HOME 底下「不存在」的
# 路徑。讀到真實的 ~/.codex 時,Windows 元件一旦建出那個目錄,覆寫類斷言就跟著主機狀態全敗。
export CODEX_HOME="$FIX/no-codex-home"
# finding 帳本隔離(2026-12-10): 腳本每次走到「完成(」就寫 ~/.claude/cache/codex-review-findings.jsonl,
# 而多數 case 沒設 HOME——不導開的話,本檔每跑一次就往使用者真正的帳本灌一堆 stub 回覆。
# 在任何呼叫腳本之前 export,所有 case(含子 shell 與 env 前綴的呼叫)都吃得到;要驗帳本的 case 另行覆寫。
export CODEX_REVIEW_FINDINGS_LOG="$FIX/findings-default.jsonl"
# Gate 隔離: 不可依賴「PATH 上找不到 codex」——腳本的 fallback 清單裡有 /usr/local/bin/codex,
# 那是 Linux/macOS 的常見安裝位置,一旦命中這些 case 會拿 fixture 真的送出諮詢(花錢、打 API,
# 而且要等到斷言拿不到 SKIP 才會叫)。改成確定性地在 Gate 2 擋下: login status 回非零。
GATE="$(tmpd)"; need_tmp "$GATE" GATE
printf '#!/usr/bin/env bash
exit 1
' > "$GATE/codex"; chmod +x "$GATE/codex"
trap 'rm -rf "$FIX" "$GATE"' EXIT

# 【所有斷言 helper 都必須定義在這裡,任何測試呼叫之前】(2026-09-07 踩過):
# ok()/has()/hasnt() 原本定義在檔案中段(舊 306 行)。在它之前呼叫 `ok` 的話,bash 只會對
# stderr 印一行 command not found 就繼續——pass/fail 兩個計數都不動,於是那條斷言【完全沒有
# 執行過】而總結仍是 fail=0。實際踩到: 新加的 7 條 telemetry 斷言全部靜默失效,連 mutation
# 測試(故意改壞 pattern)都照樣綠,因為紅的只有另外用 check_e2e 寫的那兩條。
# 這正是「測試宣稱的覆蓋比實際驗到的大」——加測試在這個檔案裡不是零風險動作。
ok() { # $1=desc  $2..=條件(直接當指令跑)
  local desc="$1"; shift
  if "$@"; then pass=$((pass+1)); else echo "FAIL [$desc]"; fail=$((fail+1)); fi
}
has()  { printf '%s' "$2" | grep -q "$1"; }
hasnt() { ! printf '%s' "$2" | grep -q "$1"; }
# finding 帳本斷言用(2026-12-10)。只在測試裡用 python3 驗 JSON;腳本執行期不依賴 python/jq。
# 輸出一律 sys.stdout.write(不 print): Windows 的 python 文字模式會把 print 的換行寫成 \r\n,
# $( ) 只吃掉 \n,留下的 \r 會讓字串比較靜默失敗。
# 切列只認 \n(bytes 的 split),不用 str.splitlines: 後者也在 U+2028、U+0085、\x1c 等處切,
# 而那些在 JSON 字串裡合法、不必跳脫——用 splitlines 會把合法的一列切壞,誤報成 JSON 無效。
fl_n() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }   # $1=帳本 → 列數(不存在=0)
fl_get() { # $1=帳本 $2=key → 最後一列該欄位的值(只用於 ASCII 欄位)
  python3 -c 'import json,sys; sys.stdout.write(str(json.loads([l for l in sys.stdin.buffer.read().split(b"\n") if l][-1])[sys.argv[1]]))' "$2" < "$1" 2>/dev/null; }
fl_grep_f() { if [ -f "$2" ]; then grep -c -F -- "$1" "$2"; else echo 0; fi; }   # 固定字串版 fl_grep_n
fl_keys() { # $1=帳本 → 最後一列的欄位名(排序、逗號分隔)
  python3 -c 'import json,sys; sys.stdout.write(",".join(sorted(json.loads([l for l in sys.stdin.buffer.read().split(b"\n") if l][-1]))))' < "$1" 2>/dev/null; }
fl_valid() { # $1=帳本 → 每一列都能被 json.loads 解析(且至少一列)
  python3 -c 'import json,sys
ls = [l for l in sys.stdin.buffer.read().split(b"\n") if l]
assert ls
[json.loads(l) for l in ls]' < "$1" >/dev/null 2>&1; }
fl_reply_eq() { # $1=帳本 $2=檔案(UTF-8) → 最後一列 reply 與該檔內容(去掉一個結尾換行)逐字相同
  python3 -c 'import json,sys
want = open(sys.argv[1], "rb").read().decode("utf-8")
want = want[:-1] if want.endswith("\n") else want
got = json.loads([l for l in sys.stdin.buffer.read().split(b"\n") if l][-1])["reply"]
sys.exit(0 if want == got else 1)' "$2" < "$1" >/dev/null 2>&1; }
fl_grep_n() { if [ -f "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }    # $1=字樣 $2=帳本 → 含該字樣的列數

# === TMPD-SELFCHECK-BEGIN ===
# --- tmpd／need_tmp 自我檢查(2026-10-14 codex 收尾抓到) ---
# 舊版 cygpath 失敗或印空時 tmpd 仍回傳成功且路徑為空 → "$FIX/…/codex" 變成 /…/codex、/bin/codex。這裡用假
# mktemp(回一個含冒號、不存在的路徑)與各種壞掉的假 cygpath 驗證 tmpd 一律回非 0;探針目錄都在 $FIX 底下,
# 全程不碰系統目錄。TP 底下的 mk 放假 mktemp,cy-* 各放一種假 cygpath。
TP="$FIX/tmpd-probe"; mkdir -p "$TP/mk" "$TP/ok-dir" "$TP/busy-dir" "$TP/cy-empty" "$TP/cy-fail" "$TP/cy-gone" "$TP/cy-busy" "$TP/cy-ok"
printf 'x' > "$TP/busy-dir/file"
printf '#!/usr/bin/env bash\necho "D:/Temp/fake.dir"\n' > "$TP/mk/mktemp"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TP/cy-empty/cygpath"                     # 印空字串、exit 0
printf '#!/usr/bin/env bash\nexit 1\n' > "$TP/cy-fail/cygpath"                      # 失敗
printf '#!/usr/bin/env bash\necho "%s"\n' "$TP/gone-dir" > "$TP/cy-gone/cygpath"    # 回一個不存在的路徑
printf '#!/usr/bin/env bash\necho "%s"\n' "$TP/busy-dir" > "$TP/cy-busy/cygpath"    # 回一個存在但非空的目錄(不是新建的暫存目錄)
printf '#!/usr/bin/env bash\necho "%s"\n' "$TP/ok-dir" > "$TP/cy-ok/cygpath"        # 回一個存在的空目錄(正常轉換)
chmod +x "$TP"/mk/mktemp "$TP"/cy-*/cygpath
tmpd_probe() { # $1=假 cygpath 的目錄名 → 印「rc=<tmpd 的離開碼> path=<它印出的路徑>」
  ( export PATH="$TP/mk:$TP/$1:$PATH"; p=$(tmpd); echo "rc=$? path=<$p>" ); }
ok "tmpd: cygpath 印空字串 → 回非 0、不印路徑"      test "$(tmpd_probe cy-empty)" = 'rc=1 path=<>'
ok "tmpd: cygpath 失敗 → 回非 0、不印路徑"          test "$(tmpd_probe cy-fail)" = 'rc=1 path=<>'
ok "tmpd: cygpath 回不存在的路徑 → 回非 0"          test "$(tmpd_probe cy-gone)" = 'rc=1 path=<>'
ok "tmpd: cygpath 回非空的既有目錄 → 回非 0"        test "$(tmpd_probe cy-busy)" = 'rc=1 path=<>'
ok "tmpd: 對照組 cygpath 正常轉換 → 成功並回該路徑" test "$(tmpd_probe cy-ok)" = "rc=0 path=<$TP/ok-dir>"
need_tmp_rc() { ( need_tmp "$1" X ) >/dev/null 2>&1; echo $?; }
ok "need_tmp: 空字串 → 中止"                        test "$(need_tmp_rc "")" = 1
ok "need_tmp: 不存在的目錄 → 中止"                  test "$(need_tmp_rc "$TP/gone-dir")" = 1
ok "need_tmp: 含冒號 → 中止"                        test "$(need_tmp_rc "D:/Temp/x")" = 1
ok "need_tmp: 對照組 正常目錄 → 通過"               test "$(need_tmp_rc "$TP/ok-dir")" = 0
# 每個 tmpd 呼叫點都在【同一行】帶 need_tmp(寫入之前就檢查)。pattern 用跳脫寫法,不會比對到這一行自己
ok "每個 tmpd 呼叫點都帶 need_tmp"                  test "$(grep -E '="\$\(tmpd\)"' "$0" | grep -vc 'need_tmp')" -eq 0
# 端到端: 把檔頭【實際的】tmpd／need_tmp／呼叫點(TMP-PREAMBLE 標記之間)抽出來,在假 mktemp＋壞掉的假 cygpath
# 下執行,必須在印 REACHED(代表後面的寫入會開始)之前就 FATAL 中止。抽出的片段只有定義與賦值,不寫任何檔。
for bad in cy-empty cy-fail cy-gone cy-busy; do
  pre_out="$(PATH="$TP/mk:$TP/$bad:$PATH" bash -c "$(sed -n '/^# === TMP-PREAMBLE-BEGIN/,/^# === TMP-PREAMBLE-END/p' "$0"); echo REACHED" 2>&1)"; pre_rc=$?
  ok "檔頭在 $bad 下於寫入前 FATAL 中止"            test "$pre_rc" -ne 0 -a "$(printf '%s' "$pre_out" | grep -c 'FATAL')" -ge 1 -a "$(printf '%s' "$pre_out" | grep -c 'REACHED')" -eq 0
done
# === TMPD-SELFCHECK-END ===

check() {
  local desc="$1" expect="$2"; shift 2
  HOME="$FIX" PATH="$GATE:/usr/bin:/bin" CODEX_REVIEW_STATE="$FIX/state" CODEX_REVIEW_LOG="$FIX/usage.tsv" bash "$SCRIPT" "$@" >/dev/null 2>&1
  local rc=$?
  if [ "$rc" -eq "$expect" ]; then pass=$((pass+1))
  else echo "FAIL [$desc] expected exit=$expect got=$rc"; fail=$((fail+1)); fi
}

# 輪數警示行為: 警示(stderr)與環境 SKIP 同為 exit 0,須驗輸出內容區分。
# 所有案例用空 HOME + 精簡 PATH 讓 Gate 1 必定 SKIP,絕不真的呼叫 codex。
check_out() {
  local desc="$1" expect_rc="$2" pattern="$3"; shift 3
  local out rc
  out="$(HOME="$FIX" PATH="$GATE:/usr/bin:/bin" CODEX_REVIEW_STATE="$FIX/state" CODEX_REVIEW_LOG="$FIX/usage.tsv" bash "$SCRIPT" "$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$expect_rc" ] && printf '%s\n' "$out" | grep -q "$pattern"; then pass=$((pass+1))
  else echo "FAIL [$desc] rc=$rc out=$out"; fail=$((fail+1)); fi
}

check_absent() { # 同 check_out,但 pattern 必須「不」出現
  local desc="$1" expect_rc="$2" pattern="$3"; shift 3
  local out rc
  out="$(HOME="$FIX" PATH="$GATE:/usr/bin:/bin" CODEX_REVIEW_STATE="$FIX/state" CODEX_REVIEW_LOG="$FIX/usage.tsv" bash "$SCRIPT" "$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$expect_rc" ] && ! printf '%s\n' "$out" | grep -q "$pattern"; then pass=$((pass+1))
  else echo "FAIL [$desc] rc=$rc out=$out"; fail=$((fail+1)); fi
}

make_doc() { # $1=path $2=rounds
  local p="$1" n="$2" i=1
  { echo "# Fixture spec"; echo; echo "## Cross-Check Log"; } > "$p"
  while [ "$i" -le "$n" ]; do echo "### Round $i — 2026-07-23（sol/high）" >> "$p"; i=$((i+1)); done
}

bash -n "$SCRIPT" || { echo "SYNTAX ERROR in $SCRIPT"; exit 1; }

check "doc 檔不存在"        2 --doc "$ROOT/no-such-file.md" --kind spec --severity required
check "有 doc 缺 kind"      2 --doc "$DOC" --severity required
check "kind 非法值"         2 --doc "$DOC" --kind design --severity required
check "有 kind 缺 doc"      2 --kind spec --severity required
check "doc 與 base 互斥"    2 --doc "$DOC" --kind spec --base main --severity required
check "未知參數"            2 --bogus
check "--doc 缺值"          2 --doc
check "--kind 缺值"         2 --doc "$DOC" --kind
check "--severity 缺值"     2 --severity
check "help"                0 -h

check "--hard 不可用於 diff 模式"     2 --hard --severity required
check "--hard 與 --base 同傳也拒絕"   2 --hard --base main --severity required
check_out "拒絕理由要講明只用於 doc"  2 "[-]-hard 只用於" --hard --severity required
check_out "help 列出 --hard"          0 "[-]-hard" -h

make_doc "$FIX/r9.md" 9
make_doc "$FIX/r3.md" 3
make_doc "$FIX/r2.md" 2
make_doc "$FIX/r0.md" 0
# doc 上限 3 輪: Log 已有 3 輪 = 本次是第 4 輪,超限;已有 2 輪 = 本次是第 3 輪,仍在上限內
check_out    "Log 已 3 輪(本次第 4)→ 超限警示" 0 "超限警示" --doc "$FIX/r3.md" --kind spec --severity required
check_out    "超限 → 仍續跑"             0 "SKIP:"  --doc "$FIX/r3.md" --kind spec --severity required
check_absent "超限 → 絕不 STOP"          0 "STOP:"  --doc "$FIX/r3.md" --kind spec --severity required
check_out    "9 輪遠超上限 → 仍只警示"   0 "超限警示" --doc "$FIX/r9.md" --kind plan --severity critical
check_out    "doc 超限提示要講停止"      0 "已超過上限,停止" --doc "$FIX/r3.md" --kind spec --severity required
check_absent "doc 超限不得暗示可再加輪"  0 "最多就加這一輪"  --doc "$FIX/r3.md" --kind spec --severity required
check_out    "Log 已 2 輪(本次第 3)→ 續跑" 0 "SKIP:" --doc "$FIX/r2.md" --kind spec --severity required
check_absent "Log 已 2 輪 → 無警示"      0 "警示"   --doc "$FIX/r2.md" --kind spec --severity required
check_out    "無 Round 紀錄 → 續跑"      0 "SKIP:"  --doc "$FIX/r0.md" --kind plan --severity required

# 警示必須走 stderr——stdout 是 review 內容串流,污染即插入雜訊(fd 調度回歸點)
w_out="$(HOME="$FIX" PATH="/usr/bin:/bin" bash "$SCRIPT" --doc "$FIX/r9.md" --kind spec --severity required 2>/dev/null)"
if printf '%s\n' "$w_out" | grep -q "警示"; then echo "FAIL [警示不得進 stdout] out=$w_out"; fail=$((fail+1)); else pass=$((pass+1)); fi
w_err="$(HOME="$FIX" PATH="/usr/bin:/bin" bash "$SCRIPT" --doc "$FIX/r9.md" --kind spec --severity required 2>&1 1>/dev/null)"
if printf '%s\n' "$w_err" | grep -q "警示"; then pass=$((pass+1)); else echo "FAIL [警示必須在 stderr] err=$w_err"; fail=$((fail+1)); fi

# --- rate limit 判定 ---
# 從腳本抽出 pattern 常數與 is_rate_limited 本體,測的是實際生效的邏輯。
eval "$(sed -n '/^RATE_PAT_STRICT=/,/^}$/p' "$SCRIPT")"
if ! declare -f is_rate_limited >/dev/null; then
  echo "FAIL [抽取 is_rate_limited] sed 範圍失效,腳本結構可能已改"; fail=$((fail+1))
fi

check_rl() { # $1=desc $2=expect(yes|no) $3=rc $4=stderr內容 $5=stdout內容
  local desc="$1" expect="$2" rc="$3"
  printf '%s\n' "$4" > "$FIX/e.txt"; printf '%s\n' "$5" > "$FIX/o.txt"
  local got="no"
  is_rate_limited "$rc" "$FIX/e.txt" "$FIX/o.txt" && got="yes"
  if [ "$got" = "$expect" ]; then pass=$((pass+1))
  else echo "FAIL [rl/$desc] expected=$expect got=$got"; fail=$((fail+1)); fi
}

# 命中: codex 0.144.x binary 內實際的使用者可見字串
check_rl "hit usage limit (stderr)"    yes 1 "You've hit your usage limit." ""
check_rl "reached usage limit"         yes 1 "You've reached your usage limit." ""
check_rl "upgrade 變體"                yes 1 "You've hit your usage limit. Upgrade to Pro" ""
check_rl "workspace 沒額度"            yes 1 "Your workspace is out of credits." ""
check_rl "quota exceeded"              yes 1 "Quota exceeded" ""
check_rl "429 in stderr + 非零 rc"     yes 1 "HTTP 429 Too Many Requests" ""
check_rl "stdout 限制字樣 + rc 非零"   yes 1 "" "You've hit your usage limit."
check_rl "限制訊息落在 stdout(極短)"   yes 0 "" "You've hit your usage limit."

# 不命中: 接近上限、額度查詢、偏好設定,以及 review 內容裡的數字。
# 成功短路: rc=0 且 stdout >= 200 非空白字元且「尾端 1000 bytes 乾淨」(transcript
# 回顯 payload 的情境,2026-08-04 dogfood 兩次實測誤判)→ 含限制字樣也不得判為被擋。
PAD="$(printf 'x%.0s' $(seq 1 1200))"
check_rl "stdout 回顯限制字樣但諮詢成功" no 0 "" "You've hit your usage limit. $PAD"
check_rl "stderr 回顯限制字樣但諮詢成功" no 0 "You've hit your usage limit." "$PAD"
# 但書: 長回顯「之後」才被擋(訊息落在尾端)→ 仍要判為被擋(round 3 共議)
check_rl "長回顯後才被擋(訊息在尾端)"   yes 0 "" "$PAD You've hit your usage limit."
# 短版有效回覆(有合約行)+stderr 回顯限制字樣 → 不得誤判(round 4 共議)
check_rl "短回覆有合約行+stderr 回顯限制字樣" no 0 "diff: You've hit your usage limit." $'無重大遺漏\n收斂問句:無'
check_rl "approaching(仍可用)"          no  0 "Approaching rate limits" ""
check_rl "額度查詢字樣"                 no  0 "Remaining usage on the daily usage limit" ""
check_rl "提醒偏好設定"                 no  0 "Hide future rate limit reminders" ""
check_rl "review 提到行號 429"          no  0 "" "src/app.php:429 needs a null check"
check_rl "stdout 有 429 且 rc 非零"     no  1 "" "line 429: too many requests handled here"
check_rl "429 但 codex 正常結束"        no  0 "429" ""
check_rl "一般失敗非 rate limit"        no  1 "connection refused" ""
check_rl "正常完成"                     no  0 "" "無重大遺漏"

# --- rate limit 端到端(stub codex) ---
# 這裡的 stub 只驗「腳本收到 rate limit 訊息後怎麼分流」,不驗 codex flag 是否正確
# ——後者 stub 永遠測不出來(歷史教訓),仍由人工 E2E 覆蓋。
STUB="$(tmpd)"; need_tmp "$STUB" STUB
STUB_DOC="$STUB/spec.md"; printf '# Fixture\n\ncontent\n' > "$STUB_DOC"
mk_stub() { # $1 = exec 分支要跑的 shell 片段
  { echo '#!/usr/bin/env bash'
    echo 'case "$1" in'
    echo '  login) exit 0 ;;'
    echo "  exec)  $1 ;;"
    echo 'esac'
    echo 'exit 0'
  } > "$STUB/codex"
  chmod +x "$STUB/codex"
}
E2E_N=0
check_e2e() { # $1=desc $2=期望結束碼 $3=期望出現的字樣 $4=不該出現的字樣
  local desc="$1" expect_rc="$2" want="$3" unwanted="$4" out rc
  # 每個 case 都是獨立情境,不是同一條複查線的多輪 → 給各自的 ledger,否則第 2 個 case
  # 起會被「與上一輪內容完全相同」的去重攔截擋掉(那個攔截本身是對的,見腳本說明)。
  E2E_N=$((E2E_N+1))
  out="$(PATH="$STUB:$PATH" CODEX_REVIEW_STATE="$STUB/state$E2E_N"          CODEX_REVIEW_LOG="$STUB/usage.tsv"          bash "$SCRIPT" --doc "$STUB_DOC" --kind spec --severity required 2>&1)"; rc=$?
  if [ "$rc" -eq "$expect_rc" ] && printf '%s' "$out" | grep -q "$want" \
     && ! printf '%s' "$out" | grep -q "$unwanted"; then
    pass=$((pass+1))
  else
    echo "FAIL [e2e/$desc] rc=$rc(expect $expect_rc) out=$out"; fail=$((fail+1))
  fi
}

mk_stub 'echo "You'"'"'ve hit your usage limit. Upgrade to Pro" >&2; exit 1'
check_e2e "用量上限 → RATE_LIMITED" 0 "RATE_LIMITED" "完成("
mk_stub 'echo "Your workspace is out of credits." >&2; exit 1'
check_e2e "工作區沒額度 → RATE_LIMITED" 0 "RATE_LIMITED" "完成("
mk_stub 'echo "無重大補充"; exit 0'
check_e2e "正常回覆 → 完成且輸出有串流" 0 "無重大補充" "RATE_LIMITED"

# 收斂問句指示必須送達 codex——硬 gate 已移除,prompt 裡這一行是收斂協議唯一的機制載體
mk_stub 'printf "%s\n" "$@" > "'"$STUB"'/args.txt"; echo "無重大補充"'
check_e2e "prompt 送達且回覆正常" 0 "無重大補充" "RATE_LIMITED"
if grep -q "收斂問句" "$STUB/args.txt" 2>/dev/null; then pass=$((pass+1))
else echo "FAIL [prompt 缺收斂問句指示]"; fail=$((fail+1)); fi
# codex 的 memories 必須關掉(2026-10-08 實測: 注入 7.3k Memory 區塊、luna 會因此讀工作根以外的檔)
if grep -qx "features.memories=false" "$STUB/args.txt" 2>/dev/null; then pass=$((pass+1))
else echo "FAIL [exec 參數缺 -c features.memories=false]"; fail=$((fail+1)); fi

# 不讀使用者 config(2026-10-13: 桌面版注入的 MCP 拉起 node_repl.exe 與 sandbox setup 互鎖),
# 但 [windows] sandbox 要原值帶回。假 CODEX_HOME 的 config 在 [windows] 前面故意放一個別段的
# sandbox 鍵:段落判斷寫錯就會帶成 "wrong"。
CH="$STUB/codexhome"; mkdir -p "$CH"
printf 'notify = ["x.exe"]\n[other]\nsandbox = "wrong"\n[windows]\nsandbox = "elevated"\n[mcp_servers.node_repl]\ncommand = "x"\n' > "$CH/config.toml"
CODEX_HOME="$CH" check_e2e "隔離使用者 config" 0 "無重大補充" "RATE_LIMITED"
if grep -qx -- "--ignore-user-config" "$STUB/args.txt" 2>/dev/null && awk 'p=="--disable" && $0=="plugins"{f=1} {p=$0} END{exit !f}' "$STUB/args.txt"; then pass=$((pass+1))
else echo "FAIL [exec 參數缺 --ignore-user-config 或 --disable plugins]"; fail=$((fail+1)); fi
if grep -qx 'windows.sandbox="elevated"' "$STUB/args.txt" 2>/dev/null && ! grep -q 'wrong' "$STUB/args.txt"; then pass=$((pass+1))
else echo "FAIL [windows.sandbox 未從 [windows] 段原值帶回]"; fail=$((fail+1)); fi
# TOML 行尾註解(段落標頭與值後面都有):第一版 awk 會讀不到段落或把值讀成 elevated#chosen
printf 'developer_instructions = """\n[windows]\nsandbox = "unelevated"\n"""\n[windows] # backend\nsandbox = "elevated" # chosen\n' > "$CH/config.toml"
CODEX_HOME="$CH" check_e2e "config 帶行尾註解" 0 "無重大補充" "RATE_LIMITED"
if grep -qx 'windows.sandbox="elevated"' "$STUB/args.txt" 2>/dev/null; then pass=$((pass+1))
else echo "FAIL [行尾註解時 windows.sandbox 解析錯誤]"; fail=$((fail+1)); fi
printf 'model = "m"\n' > "$CH/config.toml"
CODEX_HOME="$CH" check_e2e "config 無 [windows] 段" 0 "無重大補充" "RATE_LIMITED"
if grep -qx -- "--ignore-user-config" "$STUB/args.txt" 2>/dev/null && ! grep -q '^windows.sandbox' "$STUB/args.txt"; then pass=$((pass+1))
else echo "FAIL [無 [windows] 段時不該帶 windows.sandbox]"; fail=$((fail+1)); fi

# 收斂問句在場檢查: 有行首行 → 不印注意;缺 → 注意但仍完成(不是 FAILED,findings 仍有效)
mk_stub 'printf "有一個發現\n收斂問句:無\n"; exit 0'
check_e2e "帶收斂問句 → 完成且無注意" 0 "完成(" "未附行首"
mk_stub 'echo "無重大補充"; exit 0'
check_e2e "缺收斂問句行 → 注意但完成" 0 "未附行首" "FAILED:"

# --- --hint-file: 只放位置資訊(2026-12-14 項目 444 C) ---
# 格式是「防錨定」的機械把關: 結論句子塞不進任何欄位。以下每一條拒絕都在呼叫 codex 之前(exit 2)。
H="$FIX/h.txt"
hint_rc() { printf '%b' "$1" > "$H"; check "$2" "$3" --severity required --hint-file "$H"; }
check "--hint-file 缺值"      2 --severity required --hint-file
check "--hint-file 檔不存在"  2 --severity required --hint-file "$FIX/no-such-hint"
hint_rc 'note: x\n'                          "hint: 未知欄位"            2
hint_rc '這裡的鎖順序有問題\n'               "hint: 自由文字"            2
hint_rc 'symbol: parse is broken\n'          "hint: symbol 帶句子"       2
hint_rc 'focus: the lock is wrong\n'         "hint: focus 不在詞彙內"    2
hint_rc 'file: a.go 這裡有 bug\n'            "hint: 路徑帶空白"          2
hint_rc 'file: /etc/passwd\n'                "hint: 絕對路徑"            2
hint_rc 'file: C:/x/y\n'                     "hint: 磁碟機路徑"          2
hint_rc 'file: src/../../x\n'                "hint: 含 .."               2
hint_rc 'file: config/.env\n'                "hint: 指向機密檔"          2
hint_rc 'schema: certs/server.pem\n'         "hint: 指向 pem"            2
hint_rc 'file: config/.ENV\n'                "hint: 機密檔名不分大小寫"  2
hint_rc "$(printf 'focus: tests\\\\n%.0s' $(seq 1 61))" "hint: 超過 60 條" 2
hint_rc "# $(printf 'x%.0s' $(seq 1 4100))\n" "hint: 超過 4000 bytes"    2
hint_rc '\xef\xbb\xbf# 註解\r\n\r\nfile: README.md\r\nsymbol: pkg.(*T).Run\r\nfocus: concurrency\r\nskip: dist\r\n' "hint: BOM＋CRLF 合法檔照常放行" 0

# --- 零查證偵測(2026-09-07) ---
# 命題: 「一個【已讀】都沒有、卻有【推論】」= codex 一個檔案都沒讀成,這一份不得當成已查證。
# 實測背景: gpt-5.6-terra 撞到相對路徑失敗後自行放棄、全篇改推論作答,而 stderr 沒有任何
# exec_command failed、exit 0、格式完整——既有的工具失敗偵測完全抓不到,recall 卻掉到 2/8。
# 斷言優先看 telemetry 的 status 欄(第 16 欄)而非訊息文字: 那是機器可讀的出口,措辭改了
# 也不會讓這幾條測試失去保護力。訊息只驗兩種模式共有的核心字樣。
st16() { awk -F'\t' 'END{print $16}' "$STUB/usage.tsv"; }

mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 可能有問題" "收斂問句:無"; exit 0'
check_e2e "全推論零已讀 → 觸發偵測" 0 "全標【推論】" "FAILED:"
ok "全推論零已讀 → telemetry=OK_NOVERIFY" test "$(st16)" = "OK_NOVERIFY"

# 【R1 回歸,2026-09-07 複查抓到】裸 grep -c '【已讀】' 會被回覆裡任何一次該字樣關掉,
# 包含「本輪未能讀取任何檔案,因此沒有任何一項達到【已讀】等級」這種【該情境下最自然的自白】。
# 判定必須錨在發現行上。這兩條各鎖一種關閉手法。
mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 可能有問題" "本輪未能讀取任何檔案,因此沒有任何一項達到【已讀】等級。" "收斂問句:無"; exit 0'
check_e2e "自白句含【已讀】不得關掉偵測" 0 "全標【推論】" "FAILED:"
ok "自白句情境 → telemetry 仍是 OK_NOVERIFY" test "$(st16)" = "OK_NOVERIFY"
mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 可能有問題" "標註說明: 【已讀】=已查證 / 【推論】=未查證" "收斂問句:無"; exit 0'
check_e2e "legend 行不得關掉偵測" 0 "全標【推論】" "FAILED:"
# 【codex 複查抓到,2026-09-07】第一版修正錨在「清單前綴」上,仍有兩個洞——legend 只要自己
# 帶清單前綴就又被算成發現;而標題式發現沒有清單前綴,兩個計數都會是 0。改錨嚴重度後兩者皆解。
mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 可能有問題" "- 標註說明: 【已讀】=已查證 / 【推論】=未查證" "收斂問句:無"; exit 0'
check_e2e "帶清單前綴的 legend 不得關掉偵測" 0 "全標【推論】" "FAILED:"
ok "清單式 legend → telemetry 仍是 OK_NOVERIFY" test "$(st16)" = "OK_NOVERIFY"
mk_stub 'printf "%s\n" "### Required【推論】 foo.go:1 可能有問題" "收斂問句:無"; exit 0'
check_e2e "標題式發現也要被計入" 0 "全標【推論】" "FAILED:"
ok "標題式發現 → telemetry=OK_NOVERIFY" test "$(st16)" = "OK_NOVERIFY"
# 嚴重度與標註之間允許一段路徑(實測最長的寫法),不得因此漏算成未查證。
# 【必須同時放一筆推論發現】(2026-09-07 codex 第二輪指出): 若只放已讀那一筆,萬一它被完全
# 漏算,兩個計數都會是 0 而狀態仍是 OK——斷言就分不出「正確算到已讀」與「什麼都沒算到」。
# 配一筆推論之後,已讀一旦漏算就會掉進 OK_NOVERIFY,測試才抓得到退化。
mk_stub 'printf "%s\n" "- Critical — \`internal/auth/token.go:57-58\`【已讀】: 有問題" "- Optional【推論】 bar.go:2 未查證" "收斂問句:無"; exit 0'
check_e2e "長路徑夾在嚴重度與標註之間 → 仍算已查證" 0 "完成(" "全標【推論】"
ok "長路徑情境 → telemetry=OK" test "$(st16)" = "OK"
# 【同一行提及另一種標註】(2026-09-07 codex 第二輪抓到): 發現行的自我說明若提到另一個標註,
# 不得讓兩種計數同時成立——那會讓全推論的回覆靜默通過。
mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 尚未讀檔,因此不能標為【已讀】" "收斂問句:無"; exit 0'
check_e2e "同一行提及另一標註 → 仍判零查證" 0 "全標【推論】" "FAILED:"
ok "同一行提及另一標註 → telemetry=OK_NOVERIFY" test "$(st16)" = "OK_NOVERIFY"

mk_stub 'printf "%s\n" "- Required【已讀】 foo.go:1 確認有問題" "收斂問句:無"; exit 0'
check_e2e "有已讀 → 不觸發" 0 "完成(" "全標【推論】"
ok "有已讀 → telemetry=OK" test "$(st16)" = "OK"
# 寧漏勿誤: codex 沒照協議標註時無法判斷,不得亂報——誤報幾次後這行警示就會被當雜訊略過。
mk_stub 'printf "%s\n" "- Required 完全沒有標註的發現" "收斂問句:無"; exit 0'
check_e2e "兩種標註都沒有 → 不觸發" 0 "完成(" "全標【推論】"
ok "兩種標註都沒有 → telemetry=OK" test "$(st16)" = "OK"
# 錯誤歸因的追加提示: 「沙箱拒絕」這類宣稱實測幾乎都是相對路徑造成的,不是真的沒有讀取權。
mk_stub 'printf "%s\n" "- Required【推論】 工作根的讀取權限被沙箱拒絕" "收斂問句:無"; exit 0'
check_e2e "宣稱沙箱拒絕 → 追加路徑歸因提示" 0 "相對路徑" "FAILED:"

# access_note 的路徑指引必須真的送到 codex(2026-09-07)。
# 只驗「有沒有送出」,不驗模型會不會照做——後者要花額度跑真 codex 才知道。
mk_stub 'printf "%s\n" "$@" > "'"$STUB"'/args_path.txt"; echo "無重大補充"'
check_e2e "prompt 送達(路徑指引)" 0 "無重大補充" "FAILED:"
if grep -q "絕對路徑" "$STUB/args_path.txt" 2>/dev/null; then pass=$((pass+1))
else echo "FAIL [access_note 缺絕對路徑指引]"; fail=$((fail+1)); fi
# 這一句是針對「存取被拒 ⇒ 我沒有讀取權」的錯誤歸因,缺了就等於沒修到 terra 那個失效模式。
if grep -q "不得.*判定自己沒有檔案存取權\|不是沙箱禁止你讀取" "$STUB/args_path.txt" 2>/dev/null; then pass=$((pass+1))
else echo "FAIL [access_note 缺「存取被拒≠沒有讀取權」]"; fail=$((fail+1)); fi
# 【零查證偵測的啟用條件,2026-09-07 複查抓到】: 偵測靠 codex 照 prompt 標【已讀】/【推論】。
# 若日後有人精簡 access_note 把標註要求拿掉,兩個計數恆為 0 → 偵測【永遠不觸發】,而所有測試
# 照樣全綠、status 一路是 OK。這正是安全鐵律 #4 說的「移除一層防護前先確認它是不是別處
# fail-closed 的啟用條件」——所以那個條款要有自己的測試,不能只靠偵測那端的測試。
if grep -q '【已讀】' "$STUB/args_path.txt" 2>/dev/null && grep -q '【推論】' "$STUB/args_path.txt" 2>/dev/null
then pass=$((pass+1))
else echo "FAIL [access_note 缺【已讀】/【推論】標註要求 → 零查證偵測會靜默失效]"; fail=$((fail+1)); fi

# transcript 回顯 prompt(內含行中「收斂問句」字樣)不得騙過在場檢查——需行首才算
mk_stub 'printf "%s\n" "${!#}"; echo "無重大補充"; exit 0'
check_e2e "回顯 prompt 但缺行首收斂問句 → 注意" 0 "未附行首" "FAILED:"
mk_stub 'printf "%s\n" "${!#}"; echo "收斂問句:無"; exit 0'
check_e2e "回顯 prompt 且有行首收斂問句 → 無注意" 0 "完成(" "未附行首"

# transcript 回顯含限制字樣且 rc=0、輸出量大且尾端乾淨(=諮詢成功)→ 不得誤判
# RATE_LIMITED(2026-08-04 dogfood 實測回歸;成功短路=200 非空白字元+尾端 1000 bytes)
mk_stub 'echo "quoted fixture: You have hit your usage limit."; for i in $(seq 1 50); do echo "review line $i padding-padding-padding"; done; echo "收斂問句:無"; exit 0'
check_e2e "回顯限制字樣但諮詢成功 → 不誤判" 0 "完成(" "RATE_LIMITED"

# 行首有「收斂問句」但缺冒號 → 不算合約行,仍要印注意
mk_stub 'printf "有發現\n收斂問句說明 這不是合約行\n"; exit 0'
check_e2e "行首收斂問句但缺冒號 → 注意" 0 "未附行首" "FAILED:"

# 冒號後空值 → 不算合約行(round 4 共議)
mk_stub 'printf "有發現\n收斂問句:\n"; exit 0'
check_e2e "收斂問句冒號後空值 → 注意" 0 "未附行首" "FAILED:"

# 短版有效回覆 + stderr 回顯 diff 中的限制字樣 → 不得誤判 RATE_LIMITED(round 4 共議)
mk_stub 'echo "diff 回顯: You have hit your usage limit." >&2; printf "無重大遺漏\n收斂問句:無\n"; exit 0'
check_e2e "短回覆+stderr 回顯限制字樣 → 不誤判" 0 "完成(" "RATE_LIMITED"
mk_stub 'echo "src/app.php:429 too many requests handled here"; exit 0'
check_e2e "review 提到 429 → 不誤判" 0 "完成(" "RATE_LIMITED"
mk_stub 'echo "Approaching rate limits" >&2; echo "無重大補充"; exit 0'
check_e2e "接近上限提醒 → 不誤判" 0 "完成(" "RATE_LIMITED"

# --- 靜默失效: 諮詢沒發生卻印「完成」(本組是本腳本最重要的斷言) ---
# 這四種舊版全部會印「完成(...)」並 exit 0,呼叫端因此以為第二意見已經取得。
# 第一種取自 codex 0.144.5 實測輸出(非信任目錄),不是想像的情境。
mk_stub 'echo "Not inside a trusted directory and --skip-git-repo-check was not specified." >&2; exit 1'
check_e2e "拒跑(非信任目錄) → FAILED" 1 "FAILED:" "完成("
mk_stub 'exit 0'
check_e2e "exit 0 但零輸出 → FAILED"   1 "FAILED:" "完成("
mk_stub 'printf "  \n \n"; exit 0'
check_e2e "只有空白輸出 → FAILED"       1 "FAILED:" "完成("
mk_stub 'echo "半份 review"; exit 3'
check_e2e "有輸出但非正常結束 → FAILED" 1 "FAILED:" "完成("

# 非信任目錄要給出針對性提示,不能只丟一句 FAILED
mk_stub 'echo "Not inside a trusted directory and --skip-git-repo-check was not specified." >&2; exit 1'
check_e2e "非信任目錄附具體處置" 1 "非信任目錄" "完成("

# 串流留存仍完整: stderr 內容要能被 rate limit 判定看到(fd 調度改寫後的回歸點)
mk_stub 'echo "progress line" >&2; echo "You'"'"'ve hit your usage limit." >&2; exit 1'
check_e2e "stderr 多行仍能判定 RATE_LIMITED" 0 "RATE_LIMITED" "FAILED:"
# --- 輸入過長(2026-08-12 實測誤判後新增) ---
# 背景: codex 0.144.x 把 transcript(含被回顯的整份 diff)寫到 stderr,而舊版的寬鬆 429 規則
# 對整份 stderr 比對,於是 diff 裡一行 hunk header `@@ -303,18 +429,23 @@` 就把
# input_too_large 誤判成 RATE_LIMITED——呼叫端因此以為「只是額度、等等再說」,實際上是
# 「這份 diff 永遠不會被複查」。兩者的處置相反,誤分類等於放行未複查的變更。
mk_stub 'echo "@@ -303,18 +429,23 @@ function f() {" >&2; echo "Error: turn/start failed: Input exceeds the maximum length of 1048576 characters. (code -32602), data: {\"input_error_code\":\"input_too_large\"}" >&2; exit 1'
check_e2e "input_too_large → FAILED(非 RATE_LIMITED)" 1 "FAILED:" "RATE_LIMITED"
mk_stub 'echo "@@ -303,18 +429,23 @@ function f() {" >&2; echo "Error: turn/start failed: Input exceeds the maximum length of 1048576 characters." >&2; exit 1'
check_e2e "input_too_large 附具體處置" 1 "縮小" "RATE_LIMITED"

# 負控組: diff 裡出現 429 但 codex 正常回覆,不可誤判成 RATE_LIMITED
mk_stub 'echo "@@ -1,5 +429,7 @@" >&2; echo "無重大遺漏"; echo "收斂問句:無"; exit 0'
check_e2e "diff 內的 429 不觸發 RATE_LIMITED" 0 "完成(" "RATE_LIMITED"

# 負控組: 真正的 429 出現在錯誤行上,仍必須判為 RATE_LIMITED(收窄不可改壞既有行為)
mk_stub 'echo "ERROR: request failed with status 429 Too Many Requests" >&2; exit 1'
check_e2e "錯誤行上的 429 仍判 RATE_LIMITED" 0 "RATE_LIMITED" "FAILED:"

# --- finding 帳本(2026-12-10) ---
# 命題: 只有「完成(」路徑寫一列合法 JSON;零查證標 noverify;沒發生的複查(FAILED／RATE_LIMITED)不寫;
# 可關閉;寫入時清掉超過保留期的列。「多一列」一律看前後列數差,不看檔案存不存在。
# 多數 stub 的回覆不走 -o(stub 忽略它),所以腳本的 OUT_FILE 是 stub 的 stdout——reply 斷言比的就是它;
# 正式的 -o 路徑另有「-o 檔路徑」一案。
FL="$STUB/findings.jsonl"
FL_HEAD_WANT="$(git rev-parse --verify -q HEAD 2>/dev/null)"   # 腳本在同一個 cwd 取 HEAD;不在 repo 時兩邊都是空字串

mk_stub 'printf "%s\n" "- Required【已讀】 foo.go:1 ledger-ok-marker" "收斂問句:無"; exit 0'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: 正常回覆 → 完成" 0 "完成(" "帳本沒寫成"
ok "帳本: 正常回覆 → 多一列"                 test "$(( $(fl_n "$FL") - fl0 ))" = 1
ok "帳本: 每列都是合法 JSON"                 fl_valid "$FL"
ok "帳本: verify=ok"                         test "$(fl_get "$FL" verify)" = "ok"
ok "帳本: reply 含 stub 回覆"                test "$(fl_grep_n ledger-ok-marker "$FL")" = 1
ok "帳本: mode=doc"                          test "$(fl_get "$FL" mode)" = "doc"
ok "帳本: doc 模式 base=文件路徑"            test "$(fl_get "$FL" base)" = "$STUB_DOC"
ok "帳本: severity=required"                 test "$(fl_get "$FL" severity)" = "required"
ok "帳本: round=1"                           test "$(fl_get "$FL" round)" = "1"
ok "帳本: head=完整 sha(或不在 repo 時空)"   test "$(fl_get "$FL" head)" = "$FL_HEAD_WANT"
ok "帳本: repo 非空"                         test -n "$(fl_get "$FL" repo)"
ok "帳本: model 與 effort 非空"              test -n "$(fl_get "$FL" model)" -a -n "$(fl_get "$FL" effort)"
ok "帳本: 寫完有放鎖(不留 .lock 目錄)"     test ! -e "$FL.lock"
ok "帳本: ts 是 UTC ISO8601"                 has '^[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$' "$(fl_get "$FL" ts)"

mk_stub 'printf "%s\n" "- Required【推論】 foo.go:1 ledger-noverify-marker" "收斂問句:無"; exit 0'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: 全推論 → 完成(零查證)" 0 "全標【推論】" "FAILED:"
ok "帳本: 全推論 → 仍多一列"                 test "$(( $(fl_n "$FL") - fl0 ))" = 1
ok "帳本: 全推論 → verify=noverify"          test "$(fl_get "$FL" verify)" = "noverify"

mk_stub 'echo "半份 review ledger-failed-marker"; exit 3'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: FAILED" 1 "FAILED:" "完成("
ok "帳本: FAILED → 不寫"                     test "$(( $(fl_n "$FL") - fl0 ))" = 0
ok "帳本: FAILED 的回覆沒有進帳本"           test "$(fl_grep_n ledger-failed-marker "$FL")" = 0

mk_stub 'echo "You'"'"'ve hit your usage limit." >&2; exit 1'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: RATE_LIMITED" 0 "RATE_LIMITED" "完成("
ok "帳本: RATE_LIMITED → 不寫"               test "$(( $(fl_n "$FL") - fl0 ))" = 0

mk_stub 'printf "%s\n" "- Required【已讀】 foo.go:1 ledger-off-marker" "收斂問句:無"; exit 0'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS=0 CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: 關閉" 0 "完成(" "帳本沒寫成"
ok "帳本: CODEX_REVIEW_FINDINGS=0 → 不寫"    test "$(( $(fl_n "$FL") - fl0 ))" = 0

# 保留期: 預先放一列 100 天前、一列昨天的(格式照腳本寫出的列),跑完舊的被清、昨天的與新的都在。
FLT="$STUB/findings-ttl.jsonl"
printf '{"ts":"%s","repo":"r","mode":"diff","base":"main","head":"","severity":"required","model":"m","effort":"e","round":1,"verify":"ok","reply":"ledger-old-row"}\n' \
  "$(date -u -d '-100 days' +%Y-%m-%dT%H:%M:%SZ)" > "$FLT"
printf '{"ts":"%s","repo":"r","mode":"diff","base":"main","head":"","severity":"required","model":"m","effort":"e","round":1,"verify":"ok","reply":"ledger-recent-row"}\n' \
  "$(date -u -d '-1 days' +%Y-%m-%dT%H:%M:%SZ)" >> "$FLT"
mk_stub 'printf "%s\n" "- Required【已讀】 foo.go:1 ledger-ttl-new" "收斂問句:無"; exit 0'
CODEX_REVIEW_FINDINGS_LOG="$FLT" check_e2e "帳本: 保留期" 0 "完成(" "帳本沒寫成"
ok "帳本: 100 天前的列被清掉"                test "$(fl_grep_n ledger-old-row "$FLT")" = 0
ok "帳本: 昨天的列還在"                      test "$(fl_grep_n ledger-recent-row "$FLT")" = 1
ok "帳本: 新列有寫入"                        test "$(fl_grep_n ledger-ttl-new "$FLT")" = 1
ok "帳本: 清理後共 2 列"                     test "$(fl_n "$FLT")" = 2

# 跳脫: 雙引號、反斜線、tab、ESC、行中 CR、CRLF 行尾、多行、中文——每列都要能 json.loads,
# 且 reply 與 stub 的原始輸出逐字相同(CR 被吃掉、反斜線少一層這類靜默變形都會轉紅)。
printf 'Required【已讀】 say "hi" at C:\\path\\to\\x.go\tTAB \033[0m esc cr\rmid\n第二行 中文 crlf\r\n收斂問句:無\n' > "$STUB/fl-reply.txt"
mk_stub 'cat "'"$STUB"'/fl-reply.txt"; exit 0'
fl0="$(fl_n "$FL")"
CODEX_REVIEW_FINDINGS_LOG="$FL" check_e2e "帳本: 特殊字元回覆" 0 "完成(" "帳本沒寫成"
ok "帳本: 特殊字元 → 多一列"                 test "$(( $(fl_n "$FL") - fl0 ))" = 1
ok "帳本: 特殊字元 → 每列可 json.loads"      fl_valid "$FL"
ok "帳本: 特殊字元 → reply 與原文逐字相同"   fl_reply_eq "$FL" "$STUB/fl-reply.txt"

# 非法 UTF-8(2026-12-10 review 抓到): 0xff、行中截斷與行尾截斷的多位元組序列、overlong、surrogate,
# 夾著合法的中文與 4 位元組 emoji。帳本每列都要能以 UTF-8【嚴格】解碼後 json.loads,合法字元原樣,
# fl_valid 的 json.loads(bytes) 以 surrogatepass 解碼、不夠嚴格,另用 fl_strict。
# 2026-12-11 R1 起非法 UTF-8 的回覆整段不寫(見下方),u8 的判斷表改由 findings_utf8_ok 逐一樣本直接測。
fl_strict() { python3 -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1], encoding="utf-8", errors="strict")]' "$1" >/dev/null 2>&1; }
eval "$(sed -n "/^FINDINGS_U8_AWK='/,/^'\$/p;/^findings_utf8_ok()/,/^}\$/p" "$SCRIPT")"
for fl_u in 'ok ascii' '中文' '\360\237\230\200 emoji' '\364\217\277\277 max' '\340\240\200 e0-min' '\355\237\277 ed-max'; do
  ok "UTF-8 判斷: 合法 [$fl_u]"   eval "printf '$fl_u\n' | findings_utf8_ok"
done
for fl_u in 'bad \377 byte' 'mid \344\270 x' 'tail \344\270' 'overlong \300\257' 'overlong3 \340\237\277' \
            'surrogate \355\240\200' 'over-max \364\220\200\200' 'f5 \365\200\200\200' 'lone-cont \200'; do
  ok "UTF-8 判斷: 非法 [$fl_u]"   eval "! printf '$fl_u\n' | findings_utf8_ok"
done
FLU="$STUB/findings-utf8.jsonl"
printf 'Required【已讀】 bad \377 byte\n截斷 \344\270 mid\n尾截 \344\270\n混合 中文 \300\257 overlong \355\240\200 surrogate \360\237\230\200 ok\n收斂問句:無\n' > "$STUB/fl-bad.txt"
fl_hex() { od -An -v -tx1 "$1" | tr -s ' \n' '  ' ; }   # $1=檔 → 以空白分隔的位元組 hex(一行)
ok "帳本: 非法 UTF-8 測資真的含 0xff"           has ' ff 20 62 79' "$(fl_hex "$STUB/fl-bad.txt")"
ok "帳本: 非法 UTF-8 測資的行中截斷"             has ' e4 b8 20 6d' "$(fl_hex "$STUB/fl-bad.txt")"
ok "帳本: 非法 UTF-8 測資的行尾截斷"             has ' e4 b8 0a' "$(fl_hex "$STUB/fl-bad.txt")"
mk_stub 'cat "'"$STUB"'/fl-bad.txt"; exit 0'
CODEX_REVIEW_FINDINGS_LOG="$FLU" check_e2e "帳本: 非法 UTF-8 回覆" 0 "完成(" "帳本沒寫成"
ok "帳本: 非法 UTF-8 → 寫了一列"             test "$(fl_n "$FLU")" = 1
ok "帳本: 非法 UTF-8 → 嚴格 UTF-8 解碼可 json.loads" fl_strict "$FLU"
# 2026-12-11 R1: 遮蔽後不是合法 UTF-8 也算遮蔽失敗(擁有者裁定「遮蔽失敗只存固定欄位」)——
# 不再以 U+FFFD 修補後照存回覆,改成只有固定欄位、標 redaction=failed。
ok "帳本: 非法 UTF-8 → redaction=failed"     test "$(fl_get "$FLU" redaction)" = "failed"
ok "帳本: 非法 UTF-8 → 只剩固定欄位"         test "$(fl_keys "$FLU")" = "locations,redaction,round,severity,ts"
ok "帳本: 非法 UTF-8 → 回覆文字沒有進帳本"   test "$(fl_grep_f "overlong" "$FLU")" = 0

# --- 帳本寫入前的秘密遮蔽(2026-12-11 R1) ---
# known-bad 回覆: 各種秘密格式。測資以片段拼接產生(本檔不含完整樣式,ISO hook 與 gitleaks 不會誤擋本檔)。
# 命題: 帳本裡看不到任何原值、看得到對應的 [REDACTED:<類別>]、一般內容(檔案:行號、中文、sha)原樣保留。
fl_secret_fixture() {
  local q16 q36 eq pk
  q16="QWERTYUIOPASDFGH"; q36="qwertyuiopasdfghjklzxcvbnm0123456789"; eq="="; pk="PRIV""ATE KEY"
  printf '%s\n' \
    "- Required【已讀】 foo.go:12 中文說明 sha 242624d0123456789abcdef" \
    "aws AK""IA${q16} end" \
    "google AI""za${q36:0:35} end" \
    "gh gh""p_${q36}AB end" \
    "db_pass""word ${eq} \"hunter2 with space\" end" \
    "API_K""EY${eq}'abcdef123456' end" \
    "tok""en: abc123def456 end" \
    "\"client_sec""ret\": \"s3cr3tvalue\"," \
    "Authorization: Bear""er abcdefghijklmnop.qrs end" \
    "url postgres://admin:pa55""word@db.internal:5432/x end" \
    "mail someone.name@exa""mple.co.uk end" \
    "tel 0912-345-678 and 0987654321 end" \
    "land (02)2345-6789 end" \
    "intl +886 912 345 678 end" \
    "-----BEGIN RSA ${pk}-----" \
    "MIIEowIBAAKCAQEAxyz" \
    "-----END RSA ${pk}-----" \
    "jwt ey""JhbGciOiJIUzI1NiJ9.ey""JzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijk end" \
    "env DB_PA""SS=hunter3value end" \
    "Authorization: Tok""en 9944b09199c62bcf end" \
    "py headers = {'Authorization': 'Token authsecretA'}" \
    "json {\"Authorization\": \"Basic authsecretB\"}" \
    "php 'Authorization' => 'Token authsecretC'," \
    "js {Authorization: \`Token authsecretD\`}" \
    "go req.Header.Set(\"Authorization\", \"Token authsecretE\")" \
    "php \$db['default']['pass""word'] = 'subsecretP';" \
    "py os.environ[\"API_TOK""EN\"] = \"subsecretQ\"" \
    "rb config[:secret_k""ey] = \"subsecretR\"" \
    "esc pass""word = \"exa\\\"ESCSUFFIX9\" end" \
    "esc2 api_k""ey = 'a\\'ESCSUFFIX8' end" \
    "bash pass""word='BSLASHVAL7\\'" \
    "bash2 pass""word='FIRSTVAL5\\' tok""en='SECONDVAL5 with spaces'" \
    "bash3 pass""word='CLOSEDVAL3' tok""en='BSVAL3\\' end" \
    "keep3 pass""word='CLOSEDVAL2' KEEPAFTER2 end" \
    "cat1 pass""word='CATPRE1'\\''CATSUF1' end" \
    "cat2 pass""word=\"CATPRE2\"'CATSUF2' end" \
    "cat3 pass""word='CATPRE3'\"CATSUF3\" end" \
    "cat4 tok""en=\`CATPRE4\`'CATSUF4' end" \
    "bsl1 pass""word=\\'BSLEAD1 end" \
    "go2 req.Header.Set(\"Authorization\", \"Token a\"'CATSUF5')" \
    "au1 Authorization: \\\"AUTHBS1 with space\\\"" \
    "au2 Authorization: \\'AUTHBS2 with space\\' end" \
    "au3 h.Set(\"Authorization\", \\\"Token AUTHBS3\\\")" \
    "ek1 {\\\"Authori""zation\\\": \\\"Token ESCKEY1\\\"}" \
    "ek2 h.Set(\\\"Authori""zation\\\", \\\"Token ESCKEY2\\\")" \
    "ek3 {\\\"pass""word\\\": \\\"ESCKEY3 with space\\\"}" \
    "ek4 {\\\"api_k""ey\\\": \\\"ESCKEY4\\\"}" \
    "sp1 API K""ey: SEPKEY1" \
    "sp2 api.k""ey=SEPKEY2" \
    "sp3 apiK""ey=SEPKEY3" \
    "sp4 API%5FK""EY=SEPKEY4" \
    "sp5 api\\u005fk""ey=SEPKEY5" \
    "sp6 PrIvAtE-K""eY: SEPKEY6" \
    "norm plain monkey keyring update keepme.go:7 改了 3 處 end" \
    "wrap pass""word = \"UNTERMVAL6" \
    "wrap2 pass""word = \"prefix\\\"TAILVALUE41" \
    "wrap3 pass""word = \"prefix'with spaces TAILVALUE42" \
    "py2 headers[\"Authorization\"] = \"Token subsecretS\"" \
    "Authorization: Bas""ic dXNlcjpw" \
    "X: Basic ""dXNlcjpwYXNzd29yZGxvbmc= end" \
    "md pass""word: \`bt-secret-val\` end" \
    "<smtpPass""word>xmlsecretval</smtpPassword>" \
    "curl -u admin:curlsecret9 https://x end" \
    "stripe s""k_live_${q16} end" \
    "slack xo""xb-1234567890-abcdef end" \
    "pat github_""pat_${q36} end" \
    "gl glp""at-${q36:0:20} end" \
    "npm np""m_${q36} end" \
    "oauth ya""29.${q36:0:20} end" \
    "openai s""k-proj-${q36} end" \
    "keep2 disk-usage-monitoring-service.go:12 end" \
    "-----BEGIN PGP ${pk} BLOCK-----" \
    "lQOYBGPGPBODY" \
    "-----END PGP ${pk} BLOCK-----" \
    "one -----BEGIN EC ${pk}-----MHcCAQEEIONELINE-----END EC ${pk}----- after" \
    "two -----BEGIN EC ${pk}-----INLINEBODY2-----END EC ${pk}----- then -----BEGIN RSA ${pk}-----" \
    "RANGEBODY2A" \
    "RANGEBODY2B" \
    "-----END RSA ${pk}-----" \
    "-----BEGIN RSA ${pk}-----" \
    "RANGEBODY3A" \
    "-----END RSA ${pk}----- x -----BEGIN EC ${pk}-----" \
    "RANGEBODY3B" \
    "-----END EC ${pk}-----" \
    "after3 keepme3.go:5 end" \
    "-----BEGIN SSH2 ENCRYPTED ${pk}-----" \
    "SSH2BODYLEAK" \
    "-----END SSH2 ENCRYPTED ${pk}-----" \
    "kw1 db_pw""d=PWDVAL1" \
    "kw2 my_creden""tial: CREDVAL1" \
    "kw3 ACCESS K""EY: ACCVAL1" \
    "kw4 Account""Key=ACCTVAL1" \
    "收斂問句:無" \
    "-----BEGIN OPENSSH ${pk}-----" \
    "b3BlbnNzaC1rZXktdjEAAAA"
}
# 原值清單(與上面一一對應);fl_leaks 回傳帳本裡出現幾個原值。最後一個私鑰沒有 END(被截斷)。
FL_SECRETS=("AK""IAQWERTYUIOPASDFGH" "AI""zaqwertyuiop" "gh""p_qwertyuiop" "hunter2 with space" "abcdef123456" \
  "abc123def456" "s3cr3tvalue" "abcdefghijklmnop.qrs" "pa55""word" "someone.name@" "0912-345-678" "0987654321" \
  "2345-6789" "+886 912" "MIIEowIBAAKCAQEAxyz" "ey""JhbGciOiJIUzI1NiJ9" "PRIV""ATE KEY" \
  "hunter3value" "9944b09199c62bcf" "authsecretA" "authsecretB" "authsecretC" "authsecretD" "authsecretE" "subsecretP" "subsecretQ" "subsecretR" "subsecretS" "ESCSUFFIX9" "ESCSUFFIX8" "BSLASHVAL7" "FIRSTVAL5" "SECONDVAL5" "CLOSEDVAL3" "BSVAL3" "CLOSEDVAL2" "CATPRE1" "CATSUF1" "CATPRE2" "CATSUF2" "CATPRE3" "CATSUF3" "CATPRE4" "CATSUF4" "BSLEAD1" "CATSUF5" "AUTHBS1" "AUTHBS2" "AUTHBS3" "ESCKEY1" "ESCKEY2" "ESCKEY3" "ESCKEY4" "SEPKEY1" "SEPKEY2" "SEPKEY3" "SEPKEY4" "SEPKEY5" "SEPKEY6" "UNTERMVAL6" "TAILVALUE41" "TAILVALUE42" "dXNlcjpw" "dXNlcjpwYXNzd29yZGxvbmc" "bt-secret-val" "xmlsecretval" \
  "curlsecret9" "s""k_live_QWERTY" "xo""xb-1234567890" "github_""pat_qwerty" "glp""at-qwerty" "np""m_qwerty" \
  "ya""29.qwerty" "s""k-proj-qwerty" "lQOYBGPGPBODY" "MHcCAQEEIONELINE" "INLINEBODY2" "RANGEBODY2A" "RANGEBODY2B" "RANGEBODY3A" "RANGEBODY3B" "SSH2BODYLEAK" "PWDVAL1" "CREDVAL1" "ACCVAL1" "ACCTVAL1" "b3BlbnNzaC1rZXktdjEAAAA")
fl_leaks() { local s n=0; for s in "${FL_SECRETS[@]}"; do [ "$(fl_grep_f "$s" "$1")" = 0 ] || n=$((n+1)); done; echo "$n"; }
fl_secret_fixture > "$STUB/fl-secret.txt"
ok "遮蔽: known-bad 測資真的含每一個原值"     test "$(fl_leaks "$STUB/fl-secret.txt")" = "${#FL_SECRETS[@]}"
mk_stub 'cat "'"$STUB"'/fl-secret.txt"; exit 0'
FLR="$STUB/findings-redact.jsonl"
CODEX_REVIEW_FINDINGS_LOG="$FLR" check_e2e "遮蔽: known-bad 回覆" 0 "完成(" "帳本沒寫成"
ok "遮蔽: known-bad → 寫了一列且是合法 JSON" fl_strict "$FLR"
ok "遮蔽: known-bad → redaction=ok"          test "$(fl_get "$FLR" redaction)" = "ok"
ok "遮蔽: known-bad → 帳本看不到任何原值"   test "$(fl_leaks "$FLR")" = 0
for fl_kind in aws-key google-key github-token line token userinfo email phone key-block jwt \
               google-oauth slack-token gitlab-token npm-token stripe-key api-key; do
  ok "遮蔽: known-bad → 有 [REDACTED:$fl_kind]" test "$(fl_grep_f "[REDACTED:$fl_kind]" "$FLR")" -ge 1
done
ok "遮蔽: known-bad → 一般內容原樣保留"     test "$(fl_grep_f "foo.go:12 中文說明 sha 242624d0123456789abcdef" "$FLR")" = 1
ok "遮蔽: sk- 有左邊界(檔名裡的 -sk- 不誤遮)" test "$(fl_grep_f "keep2 disk-usage-monitoring-service.go:12 end" "$FLR")" = 1
# 關鍵字整行遮蔽(擁有者 2026-12-11): 含關鍵字的行整行換掉,同一行的其他內容一併消失(接受的代價)
ok "遮蔽: 單行私鑰區塊整行遮掉"             test "$(fl_grep_f "----- after" "$FLR")" = 0 -a "$(fl_grep_f "one [REDACTED" "$FLR")" = 0
ok "遮蔽: 含關鍵字的行整行遮掉"             test "$(fl_grep_f "KEEPAFTER2" "$FLR")" = 0 -a "$(fl_grep_f "keep3" "$FLR")" = 0
# bash <= 4.2 的替換字串引號行為(senior-reviewer 2026-12-11: ${kw//@/"$sep"} 在 bash 3.2 讓複合關鍵字
# 全部比對不到)。BASH_COMPAT=42 在 bash 5.x 上重現同一行為,同一份回覆必須仍然零外洩。
FLR42="$STUB/findings-redact-compat42.jsonl"
BASH_COMPAT=42 CODEX_REVIEW_FINDINGS_LOG="$FLR42" check_e2e "遮蔽: known-bad 回覆(BASH_COMPAT=42)" 0 "完成(" "帳本沒寫成"
ok "遮蔽: BASH_COMPAT=42 → 帳本看不到任何原值" test "$(fl_leaks "$FLR42")" = 0
ok "遮蔽: 私鑰區塊結束後的正常行原樣保留"   test "$(fl_grep_f "after3 keepme3.go:5 end" "$FLR")" = 1
ok "遮蔽: 不含關鍵字的正常行原樣保留"       test "$(fl_grep_f "norm plain monkey keyring update keepme.go:7 改了 3 處 end" "$FLR")" = 1

# 負控: 把遮蔽呼叫換成 cat(等於拿掉遮蔽),同一份回覆寫進帳本後「看不到原值」的斷言必須轉紅。
# 證明上面的 fl_leaks=0 是遮蔽造成的,不是測資或斷言本身就看不到原值。
FL_NOREDACT="$STUB/codex-review-noredact.sh"
sed 's/red="$(redact_secrets < "$OUT_FILE")"/red="$(cat "$OUT_FILE")"/' "$SCRIPT" > "$FL_NOREDACT"
ok "遮蔽負控: 突變真的拿掉了遮蔽呼叫"       test "$(grep -c 'red="$(redact_secrets' "$FL_NOREDACT")" = 0 -a "$(grep -c 'red="$(cat "$OUT_FILE")"' "$FL_NOREDACT")" = 1
FLN="$STUB/findings-noredact.jsonl"
SCRIPT="$FL_NOREDACT" CODEX_REVIEW_FINDINGS_LOG="$FLN" check_e2e "遮蔽負控: 拿掉遮蔽" 0 "完成(" "帳本沒寫成"
ok "遮蔽負控: 拿掉遮蔽 → 每一個原值都出現(每條斷言都有鑑別力)" test "$(fl_leaks "$FLN")" = "${#FL_SECRETS[@]}"

# 遮蔽指令失敗: PATH 前面放一支 sed,遇到遮蔽用的樣式(含 REDACTED)就以 2 離開,其餘交給真的 sed。
# 期望: 仍印 完成(、離開碼 0;帳本只有固定欄位、redaction=failed、locations 有 foo.go:12、看不到任何原值。
FL_SEDDIR="$STUB/failsed"; mkdir -p "$FL_SEDDIR"
printf '#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in *REDACTED*) exit 2 ;; esac; done\nexec "%s" "$@"\n' "$(command -v sed)" > "$FL_SEDDIR/sed"
chmod +x "$FL_SEDDIR/sed"
FLF="$STUB/findings-redactfail.jsonl"
PATH="$FL_SEDDIR:$PATH" CODEX_REVIEW_FINDINGS_LOG="$FLF" check_e2e "遮蔽失敗: sed 錯誤" 0 "完成(" "帳本沒寫成"
ok "遮蔽失敗: 寫了一列且是合法 JSON"         fl_strict "$FLF"
ok "遮蔽失敗: redaction=failed"              test "$(fl_get "$FLF" redaction)" = "failed"
ok "遮蔽失敗: 只剩固定欄位"                  test "$(fl_keys "$FLF")" = "locations,redaction,round,severity,ts"
ok "遮蔽失敗: severity 與 round"             test "$(fl_get "$FLF" severity)/$(fl_get "$FLF" round)" = "required/1"
# 2026-12-11 Codex 第 2 輪: locations 只從遮蔽後的文字抽;遮蔽指令本身失敗時沒有可信的文字 → 空。
ok "遮蔽失敗: sed 失敗 → locations 是空的"   test "$(fl_get "$FLF" locations)" = "[]"
ok "遮蔽失敗: 帳本看不到任何原值"           test "$(fl_leaks "$FLF")" = 0

# 遮蔽成功但組 JSON 失敗: PATH 前面放一支 awk,遇到 findings_json_line 的程式(含 redaction)就以 2 離開。
# 期望: 不寫遮蔽後的回覆以外的任何東西——落到固定欄位列、redaction=failed。
FL_AWKDIR="$STUB/failawk"; mkdir -p "$FL_AWKDIR"
printf '#!/usr/bin/env bash\nfor a in "$@"; do case "$a" in *redaction*) exit 2 ;; esac; done\nexec "%s" "$@"\n' "$(command -v awk)" > "$FL_AWKDIR/awk"
chmod +x "$FL_AWKDIR/awk"
FLJ="$STUB/findings-jsonfail.jsonl"
PATH="$FL_AWKDIR:$PATH" CODEX_REVIEW_FINDINGS_LOG="$FLJ" check_e2e "遮蔽後組 JSON 失敗" 0 "完成(" "帳本沒寫成"
ok "組 JSON 失敗: redaction=failed 且只剩固定欄位" test "$(fl_get "$FLJ" redaction)/$(fl_keys "$FLJ")" = "failed/locations,redaction,round,severity,ts"
ok "組 JSON 失敗: 帳本看不到任何原值"       test "$(fl_leaks "$FLJ")" = 0
# locations 的抽取規則(直接測 findings_fixed_line): 賦值、IP:port、無副檔名的值都不抽。
eval "$(sed -n '/^findings_fixed_line()/,/^}$/p' "$SCRIPT")"
printf '%s\n' 'see a/b.test.sh:3 token=abc.def/ghi:99 10.0.0.5:6379 abc.def/ghi:98 C:/x/y.py:7' > "$STUB/fl-locs.txt"
# 遮蔽後非法 UTF-8 → 固定欄位列;值形狀像 檔案:行號 的密碼已被遮蔽,不能出現在 locations(Codex 第 2 輪)
# 檔案位置放在另一行: 含關鍵字的行會整行遮掉,同一行的位置也會消失
printf 'bad \377 byte\nsee app/config.php:8\n%s: "build.prod:1234"\n收斂問句:無\n' "pass""word" > "$STUB/fl-pathpw.txt"
mk_stub 'cat "'"$STUB"'/fl-pathpw.txt"; exit 0'
FLP="$STUB/findings-pathpw.jsonl"
CODEX_REVIEW_FINDINGS_LOG="$FLP" check_e2e "locations: 遮蔽後非法 UTF-8" 0 "完成(" "帳本沒寫成"
ok "locations: 像檔案:行號的密碼不進帳本"   test "$(fl_get "$FLP" redaction)/$(fl_get "$FLP" locations)/$(fl_grep_f build.prod "$FLP")" = "failed/['app/config.php:8']/0"
ok "locations: 只抽檔案:行號"               test "$(findings_fixed_line T required x < "$STUB/fl-locs.txt")" = '{"ts":"T","severity":"required","round":0,"locations":["a/b.test.sh:3","x/y.py:7"],"redaction":"failed"}'

# 正式路徑: OUT_FILE 是 codex -o 寫的檔(LAST_FILE),不是 stdout。上面的 stub 都不寫 -o、走 stdout 退回
# 分支,這裡讓 -o 與 stdout 內容不同,帳本 reply 必須等於 -o 的內容。
FLO="$STUB/findings-ofile.jsonl"
printf '%s\n' "- Required【已讀】 foo.go:1 ledger-ofile-marker" "收斂問句:無" > "$STUB/fl-ofile-want.txt"
mk_stub 'o=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && o="$a"; prev="$a"; done; [ -n "$o" ] && cat "'"$STUB"'/fl-ofile-want.txt" > "$o"; echo "ledger-stdout-marker"; exit 0'
CODEX_REVIEW_FINDINGS_LOG="$FLO" check_e2e "帳本: -o 檔路徑" 0 "完成(" "帳本沒寫成"
ok "帳本: -o 檔 → 寫了一列"                  test "$(fl_n "$FLO")" = 1
ok "帳本: -o 檔 → reply 等於 -o 的內容"      fl_reply_eq "$FLO" "$STUB/fl-ofile-want.txt"
ok "帳本: -o 檔 → stdout 的內容沒有進帳本"   test "$(fl_grep_n ledger-stdout-marker "$FLO")" = 0

# 陳舊鎖拿不掉(2026-12-10 review 抓到): 鎖目錄 mtime 3 分鐘前(陳舊)但裡面有檔、rmdir 失敗。舊寫法在陳舊
# 分支不檢查期限也不 sleep,永遠空轉。期望: 10 秒期限內放棄這一列、印注意、離開碼 0、完成( 照印。
# 外層 timeout 60 防測試本身卡死(卡死時 rc=124)。
FLS="$STUB/findings-stale.jsonl"
mkdir -p "$FLS.lock"; : > "$FLS.lock/held"; touch -d '-3 minutes' "$FLS.lock"
mk_stub 'printf "%s\n" "- Required【已讀】 foo.go:1 ledger-stale-marker" "收斂問句:無"; exit 0'
fls_t0="$(date +%s)"
O="$(PATH="$STUB:$PATH" CODEX_REVIEW_STATE="$STUB/state-stale" CODEX_REVIEW_LOG="$STUB/usage.tsv" CODEX_REVIEW_FINDINGS_LOG="$FLS" \
  timeout 60 bash "$SCRIPT" --doc "$STUB_DOC" --kind spec --severity required 2>&1)"; fls_rc=$?
fls_dt=$(( $(date +%s) - fls_t0 ))
ok "帳本: 陳舊鎖拿不掉 → 離開碼 0(不是 timeout 的 124)" test "$fls_rc" = 0
ok "帳本: 陳舊鎖拿不掉 → 40 秒內結束"        test "$fls_dt" -lt 40
ok "帳本: 陳舊鎖拿不掉 → 完成( 照印"         has '完成(' "$O"
ok "帳本: 陳舊鎖拿不掉 → 印注意"             has '帳本沒寫成' "$O"
ok "帳本: 陳舊鎖拿不掉 → 帳本沒多列"         test "$(fl_n "$FLS")" = 0
rm -rf "$STUB/findings-stale.jsonl.lock"

# --- 成本治理: 純函式(2026-08-24 新增) ---
# 直接抽腳本裡的函式本體來測,不另抄一份以免 drift(同 is_rate_limited 的做法)。
eval "$(sed -n '/^now_ts()/,/^}$/p;/^state_key()/,/^}$/p;/^state_get()/,/^}$/p;/^trim_crosscheck_log()/,/^}$/p;/^diff_delta_per_file()/,/^}$/p' "$SCRIPT")"
for fn in now_ts state_key state_get trim_crosscheck_log diff_delta_per_file; do
  if declare -f "$fn" >/dev/null; then pass=$((pass+1))
  else echo "FAIL [抽取 $fn] sed 範圍失效,腳本結構可能已改"; fail=$((fail+1)); fi
done
# declare -f 只證明「有東西被定義」,證明不了「定義的是對的東西」。
# 實際踩過: 腳本裡的單行函式(行尾 `; }`)沒有行首 `}` 可以終止 sed range,於是下一個函式被
# 包進上一個函式的定義裡 —— state_key 變成巢狀定義、呼叫回傳空字串,而 declare -f 照樣成功。
# 所以守門必須驗行為,不能只驗存在。
NT_VAL="$(now_ts)"   # bash -c 是新行程,看不到 eval 進來的函式,所以就地取值再驗
case "$NT_VAL" in ''|*[!0-9]*) echo "FAIL [now_ts 回傳整數] got=$NT_VAL"; fail=$((fail+1)) ;;
                  *) pass=$((pass+1)) ;; esac
ok "state_key 非空"             test -n "$(state_key a b c)"
ok "state_key 單行輸出"         test "$(state_key a b c | wc -l)" -eq 1
ok "state_key 同輸入同輸出"     test "$(state_key a b c)" = "$(state_key a b c)"
ok "state_key 不同輸入不同輸出" test "$(state_key a b c)" != "$(state_key a b d)"

CG="$FIX/cg"; mkdir -p "$CG"
{ echo "# S"; echo "body-line"; echo; echo "## Cross-Check Log"
  echo "### Round 1 — a"; echo "r1"; echo "### Round 2 — b"; echo "r2"
  echo "### Round 3 — c"; echo "r3"; } > "$CG/three.md"
TRIM="$(trim_crosscheck_log "$CG/three.md")"
ok "trim: 保留最後一輪"        has "### Round 3" "$TRIM"
ok "trim: 丟掉更早的輪次"      hasnt "### Round 1" "$TRIM"
ok "trim: 本文不得被裁掉"      has "body-line" "$TRIM"
ok "trim: 標明省略了幾輪"      has "前 2 輪" "$TRIM"
{ echo "# S"; echo "## Cross-Check Log"; echo "### Round 1 — a"; echo "only"; } > "$CG/one.md"
ok "trim: 只有一輪則原樣輸出"  test "$(trim_crosscheck_log "$CG/one.md")" = "$(cat "$CG/one.md")"
ok "trim: 只有一輪不加省略註記" hasnt "已省略" "$(trim_crosscheck_log "$CG/one.md")"
printf '# S\nplain\n' > "$CG/none.md"
ok "trim: 沒有 log 小節則原樣" test "$(trim_crosscheck_log "$CG/none.md")" = "$(cat "$CG/none.md")"

printf 'diff --git a/a.py b/a.py\n@@ -1 +1 @@\n-x\n+y\ndiff --git a/b.py b/b.py\n@@ -1 +1 @@\n-p\n+q\n' > "$CG/old.diff"
sed 's/+q/+QQ/' "$CG/old.diff" > "$CG/new.diff"
DLT="$(diff_delta_per_file "$CG/old.diff" "$CG/new.diff")"
ok "delta: 只送有變的檔案區塊" has "diff --git a/b.py" "$DLT"
ok "delta: 未變更的檔案不重送" hasnt "diff --git a/a.py" "$DLT"
ok "delta: 列出未變更檔名"     has "a.py" "$DLT"
ok "delta: 兩輪相同則無區塊"   hasnt "^diff --git" "$(diff_delta_per_file "$CG/old.diff" "$CG/old.diff")"

# --- 成本治理: 端到端(stub codex) ---
STUB2="$(tmpd)"; need_tmp "$STUB2" STUB2
mk_stub2() { { echo '#!/usr/bin/env bash'; echo 'case "$1" in'; echo '  login) exit 0 ;;'
               echo "  exec)  $1 ;;"; echo 'esac'; echo 'exit 0'; } > "$STUB2/codex"; chmod +x "$STUB2/codex"; }
mk_stub2 'echo "無重大補充"; echo "收斂問句:無"; exit 0'
LG="$STUB2/ledger"; TSV="$STUB2/usage.tsv"
D2="$STUB2/spec.md"; printf '# F\nv1\n' > "$D2"
run2() { PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG" CODEX_REVIEW_LOG="$TSV" \
         bash "$SCRIPT" --doc "$D2" --kind spec --severity required 2>&1; }

O1="$(run2)"
ok "ledger: 首次為 round=1 且 fresh" has "fresh round=1" "$O1"
printf '# F\nv2\n' > "$D2"
O2="$(run2)"
ok "ledger: 內容有變 → round=2"      has "round=2" "$O2"
ok "ledger: resume 關閉時即使有 session id 也走 fresh" has "fresh round=2" "$O2"
O3="$(run2)"; rc3=$?
ok "去重: 內容未變 → SKIP 不送出"    has "SKIP: 送出內容與上一輪" "$O3"
ok "去重: SKIP 不阻斷(exit 0)"       test "$rc3" -eq 0

ok "遙測: TSV 已產生"                test -s "$TSV"
ok "遙測: 有表頭"                    has "cache_hit_pct" "$(head -1 "$TSV")"
ok "遙測: 每次成功各一列"            test "$(grep -c '	OK	' "$TSV")" -eq 2

# ledger 損毀 → 當 0 續跑,不得阻斷
printf '# F\nv3\n' > "$D2"
for f in "$LG"/*.state; do printf 'rounds=???\nlast_ts=abc\n' > "$f"; done
O4="$(run2)"
ok "ledger 損毀 → 當 0 續跑"         has "round=1" "$O4"

# 輪數警示: doc 上限 3。把 ledger 推到「本次是第 3 次」不印,再推到「第 4 次」必須印超限警示
set_rounds() { # $1=ledger 目錄 $2=rounds   (不用 sed -i: BSD sed 需要備份後綴參數,在 macOS 會直接報錯)
  local f
  for f in "$1"/*.state; do { echo "rounds=$2"; grep -v '^rounds=' "$f"; } > "$f.tmp" && mv "$f.tmp" "$f"; done
}
printf '# F\nv4\n' > "$D2"; set_rounds "$LG" 2
O5a="$(run2)"
ok "doc 第 3 次(=上限)→ 不印超限"    hasnt "超限警示" "$O5a"
printf '# F\nv5\n' > "$D2"; set_rounds "$LG" 3
O5="$(run2)"
ok "doc 第 4 次 → ledger 印超限警示"  has "超限警示.*第 4 次諮詢.*上限 3" "$O5"
ok "警示仍不阻斷"                    has "完成(" "$O5"
ok "doc ledger 超限提示: 停止"        has "已超過上限,停止" "$O5"
ok "doc ledger 超限提示: 不給加輪"    hasnt "最多就加這一輪" "$O5"
ok "doc 超限提示: 不建議 --base 補審" hasnt "差異補審照做" "$O5"

# diff 模式排除清單: 用真的 git repo 驗 pathspec 組裝(組錯 git 會直接報錯)
GR="$STUB2/repo"; mkdir -p "$GR"
( cd "$GR" && git init -q . && git config user.email t@t.t && git config user.name t \
  && printf 'base\n' > f.txt && git add -A && git commit -qm i && git branch -M main ) >/dev/null 2>&1
printf 'changed\n' > "$GR/f.txt"; printf 'lockdata\n' > "$GR/package-lock.json"; mkdir -p "$GR/dist"; printf 'built
' > "$GR/dist/out.js"; printf 'SECRET=x
' > "$GR/.env"
( cd "$GR" && git add -N . >/dev/null 2>&1 )
O6="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg2" CODEX_REVIEW_LOG="$STUB2/u2.tsv" \
      bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 排除建置產物並回報"      has "字元未送出;其中建置產物" "$O6"
ok "diff: 排除清單點名檔案"        has "dist/out.js" "$O6"
# lockfile 不再預設排除: 它才記錄實際解析到的版本與 integrity hash,排掉等於開供應鏈盲點
ok "diff: lockfile 必須被送審"       hasnt "建置產物.*package-lock" "$O6"
# 疑似機密檔案: 不送出,但必須大聲講(安全鐵律 #1 —— secrets 不進版控)
ok "diff: 機密檔案不送出但要警示"    has "含疑似機密檔案" "$O6"
ok "diff: 警示點名機密檔案"          has "[.]env" "$O6"
ok "diff: 非排除檔仍送出"            has "fresh round=1" "$O6"
O7="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE= CODEX_REVIEW_STATE="$STUB2/lg3" \
      CODEX_REVIEW_LOG="$STUB2/u3.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 清空排除清單則不排除"      hasnt "已排除" "$O7"
ok "diff: 清空排除清單仍照常送出" has "fresh round=1" "$O7"
# 呼叫端自訂的排除規則沒命中要警示(2026-11-11: 空白分隔的五條規則被當成一條、整串沒排掉任何東西而無提示)
ok "diff: 預設排除清單沒命中的條目不警示"  hasnt "沒有排掉任何變更檔案" "$O6"
O7b="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE=':(exclude,glob)**/dist/** :(exclude)package-lock.json' \
      CODEX_REVIEW_STATE="$STUB2/lg3b" CODEX_REVIEW_LOG="$STUB2/u3b.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 空白分隔的自訂規則 → 警示沒命中"   has "沒有排掉任何變更檔案: :(exclude,glob)\*\*/dist/\*\* :(exclude)package-lock.json" "$O7b"
ok "diff: 空白分隔的自訂規則 → 點出換行分隔" has "以【換行】分隔" "$O7b"
ok "diff: 警示不阻斷"                       has "fresh round=1" "$O7b"
O7c="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE=$':(exclude,glob)**/dist/**\n:(exclude)package-lock.json' \
      CODEX_REVIEW_STATE="$STUB2/lg3c" CODEX_REVIEW_LOG="$STUB2/u3c.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 換行分隔的自訂規則 → 各自生效不警示" hasnt "沒有排掉任何變更檔案" "$O7c"
ok "diff: 換行分隔的自訂規則 → 確實排除"       has "dist/out.js" "$O7c"
O7d="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE=$':(exclude)package-lock.json\n:(exclude)no-such-file.txt' \
      CODEX_REVIEW_STATE="$STUB2/lg3d" CODEX_REVIEW_LOG="$STUB2/u3d.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 單條自訂規則沒命中 → 只點名那一條"   has "沒有排掉任何變更檔案: :(exclude)no-such-file.txt" "$O7d"
ok "diff: 單條自訂規則沒命中 → 有命中的那條不點名" hasnt "沒有排掉任何變更檔案: :(exclude)package-lock.json" "$O7d"
ok "diff: 單條沒命中 → 不誤判成空白分隔"        hasnt "以【換行】分隔" "$O7d"
# :! 短寫法以空白串成一條(最常見的排除寫法)也要點出換行分隔
O7e="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE=':!package-lock.json :!dist/out.js' \
      CODEX_REVIEW_STATE="$STUB2/lg3e" CODEX_REVIEW_LOG="$STUB2/u3e.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: :! 短寫法空白分隔 → 點出換行分隔"     has "以【換行】分隔" "$O7e"
# 開頭有縮排的規則: git 不認 magic → 警示,但提示要講開頭空白,不能誤診成空白分隔
O7f="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE='  :(exclude)package-lock.json' \
      CODEX_REVIEW_STATE="$STUB2/lg3f" CODEX_REVIEW_LOG="$STUB2/u3f.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 開頭縮排的規則 → 警示沒命中"           has "沒有排掉任何變更檔案" "$O7f"
ok "diff: 開頭縮排的規則 → 提示開頭空白"         has "開頭有空白" "$O7f"
ok "diff: 開頭縮排的規則 → 不誤診成空白分隔"     hasnt "以【換行】分隔" "$O7f"
# 把預設清單整份抄進來再加 lockfile(註解與 model-routing.md 建議的用法): 預設條目不得產生假警示
O7g="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE="$(sed -n "/^CODEX_REVIEW_EXCLUDE_DEFAULT='/,/'\$/p" "$SCRIPT" | sed "1s/^CODEX_REVIEW_EXCLUDE_DEFAULT='//; \$s/'\$//")"$'\n:(exclude)package-lock.json' \
      CODEX_REVIEW_STATE="$STUB2/lg3g" CODEX_REVIEW_LOG="$STUB2/u3g.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff: 抄預設清單＋lockfile → 預設條目不警示"  hasnt "沒有排掉任何變更檔案" "$O7g"
ok "diff: 抄預設清單＋lockfile → 抄來的清單確實生效" has "dist/out.js" "$O7g"

# git diff 的 stderr 不得混進 payload(2026-10-08 實際送出過一行 CRLF 警告給 codex):
# 排除清單非空時走 pathspec 那條 git diff,舊寫法用 2>&1 抓輸出。用 eol=lf + CRLF 工作檔讓
# git 必定印出 "CRLF will be replaced by LF" 警告,再看 ledger 存下的 payload 快照。
GW="$STUB2/repo-warn"; mkdir -p "$GW"
( cd "$GW" && git init -q . && git config user.email t@t.t && git config user.name t \
  && git config core.safecrlf warn \
  && printf '* text=auto eol=lf\n' > .gitattributes && printf 'base\n' > w.txt \
  && git add -A && git commit -qm i && git branch -M main ) >/dev/null 2>&1
printf 'changed\r\nline2\r\n' > "$GW/w.txt"
O8="$(cd "$GW" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-warn" CODEX_REVIEW_LOG="$STUB2/u-warn.tsv" \
      bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff stderr: 前提——git 確實印出 CRLF 警告"  has "CRLF will be replaced by LF" "$O8"
ok "diff stderr: 照常送出"                      has "fresh round=1" "$O8"
PW="$(cat "$STUB2"/lg-warn/*.payload 2>/dev/null)"
ok "diff stderr: payload 快照存在且是 diff"      has "^diff --git" "$PW"
# 比對字串與前提同一段: 舊版 git 的措辭是 "warning: CRLF will be replaced by LF in w.txt."
ok "diff stderr: 警告不得混進 payload"           hasnt "CRLF will be replaced by LF" "$PW"
# 失敗路徑: stderr 改存暫存檔後,pathspec 壞掉仍要 FAILED、exit 1,並帶出 git 的錯誤原文
O9="$(cd "$GW" && PATH="$STUB2:$PATH" CODEX_REVIEW_EXCLUDE=':(bogusmagic)x' CODEX_REVIEW_STATE="$STUB2/lg-bad" \
      CODEX_REVIEW_LOG="$STUB2/u-bad.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"; rc9=$?
ok "diff stderr: 無效 pathspec → exit 1"         test "$rc9" -eq 1
ok "diff stderr: 無效 pathspec → FAILED"         has "FAILED: 排除 pathspec 無效" "$O9"
ok "diff stderr: 帶出 git 錯誤原文"               has "git 訊息: .*magic" "$O9"

# diff 模式輪次警示: 上限 2 輪,第 3 次起超限。
# 每輪都改內容,避免被「與上一輪相同」的去重攔截擋掉。
LG6="$STUB2/lg6"; DIFF_OUT=""; DIFF_OUT2=""
for i in 1 2 3; do
  ( cd "$GR" && printf 'v%s\n' "$i" > f.txt )
  DIFF_OUT="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG6" CODEX_REVIEW_LOG="$STUB2/u6.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
  [ "$i" -eq 2 ] && DIFF_OUT2="$DIFF_OUT"
done
ok "diff 第 2 輪(=上限)→ 不印超限"   hasnt "超限警示" "$DIFF_OUT2"
ok "diff 第 2 輪確實送出"             has "fresh round=2" "$DIFF_OUT2"
ok "diff 第 3 輪 → 印超限警示"        has "超限警示.*第 3 次諮詢.*上限 2" "$DIFF_OUT"
ok "diff 超限仍不阻斷"                has "完成(" "$DIFF_OUT"
ok "diff 超限提示: 最多只加一輪"      has "超限後最多就加這一輪" "$DIFF_OUT"
ok "diff 第 3 輪尚未叫停"             hasnt "已超過上限,停止" "$DIFF_OUT"
ok "diff 超限提示: 保留 HEAD 差異補審" has "差異補審照做,用 --base" "$DIFF_OUT"
ok "diff 警示點名協議"               has "not per file or per fix" "$DIFF_OUT"
ok "diff 警示標的不重複前綴"         has "複查線(diff:main@" "$DIFF_OUT"
ok "diff 複查線含目前分支"           has "複查線(diff:main@main)" "$DIFF_OUT"
( cd "$GR" && printf 'v4\n' > f.txt )
DIFF_OUT4="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG6" CODEX_REVIEW_LOG="$STUB2/u6.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "diff 第 4 輪 → 叫停"              has "已超過上限,停止" "$DIFF_OUT4"
ok "diff 第 4 輪不得暗示可再加輪"     hasnt "最多就加這一輪" "$DIFF_OUT4"

# 輪次要能重置: 沒有重置的話,一個 repo 用滿警示線之後往後每次都警示,警示就退化成雜訊。
# 這裡把 last_ts 往前推到重置門檻之外,下一次必須從第 1 輪重新起算。
for f in "$LG6"/*.state; do
  { grep -v '^last_ts=' "$f"; echo "last_ts=1"; } > "$f.tmp" && mv "$f.tmp" "$f"
done
( cd "$GR" && printf 'reset-probe
' > f.txt )
RESET_OUT="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG6" CODEX_REVIEW_LOG="$STUB2/u6.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "閒置超過門檻 → 輪數歸零"         has "fresh round=1" "$RESET_OUT"
ok "輪數歸零後不再警示"              hasnt "次諮詢" "$RESET_OUT"

# 換分支 = 換複查線,輪數不該沿用上一條分支的累計
( cd "$GR" && git checkout -q -b probe-branch && printf 'on-branch
' > f.txt )
BR_OUT="$(cd "$GR" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG6" CODEX_REVIEW_LOG="$STUB2/u6.tsv" bash "$SCRIPT" --severity required --base main 2>&1)"
ok "換分支 → 另一條複查線"           has "fresh round=1" "$BR_OUT"
( cd "$GR" && git checkout -q main )

# --- 帳本 key 用 git common dir(2026-12-11 項目 444 G) ---
# 實例: 434 這條複查線每輪開新 worktree,帳本以 show-toplevel(每個 worktree 不同)為 key,4 次都是 round=1,
# 超限警示從沒印過。改用 common dir 之後,同一 repo 的 worktree 共用同一條線。
GC="$STUB2/repo-wt"; mkdir -p "$GC"
( cd "$GC" && git init -q . && git config user.email t@t.t && git config user.name t \
  && printf 'base\n' > f.txt && git add -A && git commit -qm i && git branch -M main \
  && git worktree add -q --detach "$STUB2/wt1" main && git worktree add -q --detach "$STUB2/wt2" main \
  && git worktree add -q -b feat-a "$STUB2/wt3" main && git worktree add -q -b feat-b "$STUB2/wt4" main ) >/dev/null 2>&1
for w in wt1 wt2 wt3 wt4; do printf '%s\n' "$w" > "$STUB2/$w/f.txt"; done
runw() { # $1=ledger 目錄 $2=工作目錄 其餘=額外參數
  local lg="$1" d="$2"; shift 2
  ( cd "$d" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$lg" CODEX_REVIEW_LOG="$STUB2/u-wt.tsv" \
      bash "$SCRIPT" --severity required --base main "$@" 2>&1 )
}
W1="$(runw "$STUB2/lg-wt" "$STUB2/wt1")"; W2="$(runw "$STUB2/lg-wt" "$STUB2/wt2")"
ok "worktree: 前提——第一個 worktree 是第 1 輪"               has "fresh round=1" "$W1"
ok "worktree: detached 各自成線——另一個 detached worktree 仍是第 1 輪" has "fresh round=1" "$W2"
ok "worktree: detached 沒帶 --line → 提示帶 --line"            has "帶同一個 --line" "$W2"
ok "worktree: detached 提示不阻斷"                              has "完成(" "$W2"
ok "worktree: ledger 記下本輪的工作根(resume 不跨工作根用)"    has "repo_root=.*wt2" "$(cat "$STUB2"/lg-wt/*.state)"
printf 'wt1-again\n' > "$STUB2/wt1/f.txt"
ok "worktree: 同一個 detached worktree 再送 → 照舊累計"        has "fresh round=2" "$(runw "$STUB2/lg-wt" "$STUB2/wt1")"
# 同一條具名分支換到另一個 worktree(前一個移掉後重開)仍是同一線——common dir key 的預設效果
git -C "$GC" worktree add -q -b feat-c "$STUB2/wt5" main >/dev/null 2>&1; printf 'wt5\n' > "$STUB2/wt5/f.txt"
N1="$(runw "$STUB2/lg-br" "$STUB2/wt5")"
git -C "$GC" worktree remove --force "$STUB2/wt5" >/dev/null 2>&1
git -C "$GC" worktree add -q "$STUB2/wt6" feat-c >/dev/null 2>&1; printf 'wt6\n' > "$STUB2/wt6/f.txt"
N2="$(runw "$STUB2/lg-br" "$STUB2/wt6")"
ok "worktree: 具名分支前提——第 1 輪"                           has "fresh round=1" "$N1"
ok "worktree: 同一具名分支換 worktree → 累計成第 2 輪"          has "fresh round=2" "$N2"
ok "worktree: 具名分支不印 --line 提示"                         hasnt "帶同一個 --line" "$N2"
# 具名分支照舊各算各的(既有裁定「換分支 = 換複查線」不因 worktree 改變)
W3="$(runw "$STUB2/lg-wt" "$STUB2/wt3")"; W4="$(runw "$STUB2/lg-wt" "$STUB2/wt4")"
ok "worktree: 具名分支 feat-a 自成一線"   has "fresh round=1" "$W3"
ok "worktree: 具名分支 feat-b 自成一線"   has "fresh round=1" "$W4"
# --line: 每輪換 --base(434 r3、r4 各用上一輪審過的 commit)的呼叫端宣告延續同一線
MAIN_SHA="$(git -C "$GC" rev-parse main)"
printf 'wt1-b\n' > "$STUB2/wt1/f.txt"; printf 'wt2-b\n' > "$STUB2/wt2/f.txt"
L1="$(runw "$STUB2/lg-line" "$STUB2/wt1" --line feat-x)"
L2="$(cd "$STUB2/wt2" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-line" CODEX_REVIEW_LOG="$STUB2/u-wt.tsv" \
      bash "$SCRIPT" --severity required --base "$MAIN_SHA" --line feat-x 2>&1)"
ok "--line: 第一次是第 1 輪"                    has "fresh round=1" "$L1"
ok "--line: 換 worktree 又換 base 仍累計成第 2 輪" has "fresh round=2" "$L2"
ok "--line: 複查線名稱印出 line id"             has "line=feat-x" "$L2"
ok "--line: detached 帶了 --line 不再提示"      hasnt "帶同一個 --line" "$L1$L2"
# 負控: 不帶 --line、base 字串不同 → 仍是不同的線(--line 才是把它們接起來的東西)
printf 'wt2-c\n' > "$STUB2/wt2/f.txt"
L3="$(cd "$STUB2/wt2" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-line" CODEX_REVIEW_LOG="$STUB2/u-wt.tsv" \
      bash "$SCRIPT" --severity required --base "$MAIN_SHA" 2>&1)"
ok "--line 負控: 不帶 --line 的另一個 base 自成一線" has "fresh round=1" "$L3"
# 去重不可跨工作根或跨基底(Codex r1): diff 逐位元相同時,沒出現在 diff 裡的呼叫端仍可能不同
printf 'same\n' > "$STUB2/wt1/f.txt"; printf 'same\n' > "$STUB2/wt2/f.txt"
ok "去重: 前提——兩個 worktree 的 diff 逐位元相同" test "$(git -C "$STUB2/wt1" diff main)" = "$(git -C "$STUB2/wt2" diff main)"
S1="$(runw "$STUB2/lg-dd" "$STUB2/wt1" --line dd)"; S2="$(runw "$STUB2/lg-dd" "$STUB2/wt2" --line dd)"
S3="$(runw "$STUB2/lg-dd" "$STUB2/wt2" --line dd)"
ok "去重: 第一個 worktree 完成"               has "fresh round=1" "$S1"
ok "去重: 另一個 worktree 同 diff → 不 SKIP"  has "fresh round=2" "$S2"
ok "去重: 對照組 同一工作根再送 → SKIP"       has "SKIP: 送出內容與上一輪" "$S3"
GB="$STUB2/repo-base"; mkdir -p "$GB"
( cd "$GB" && git init -q . && git config user.email t@t.t && git config user.name t \
  && printf 'base\n' > f.txt && git add -A && git commit -qm i && git branch -M main \
  && git commit -qm empty --allow-empty ) >/dev/null 2>&1
printf 'changed\n' > "$GB/f.txt"
runb() { ( cd "$GB" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-bs" CODEX_REVIEW_LOG="$STUB2/u-bs.tsv" \
           bash "$SCRIPT" --severity required --line bs --base "$1" 2>&1 ); }
ok "去重: 前提——兩個基底的 diff 逐位元相同"  test "$(git -C "$GB" diff main)" = "$(git -C "$GB" diff main~1)"
B1="$(runb main~1)"; B2="$(runb main)"; B3="$(runb main)"
ok "去重: 第一個基底完成"                     has "fresh round=1" "$B1"
ok "去重: 換基底同 diff → 不 SKIP"            has "fresh round=2" "$B2"
ok "去重: 對照組 同一基底再送 → SKIP"         has "SKIP: 送出內容與上一輪" "$B3"
# 呼叫端合約: --line 只用於 diff 模式、要有值
LD="$(PATH="$STUB2:$PATH" bash "$SCRIPT" --severity required --doc "$D2" --kind spec --line x 2>&1)"; rcld=$?
ok "--line 搭 --doc → exit 2"       test "$rcld" -eq 2
ok "--line 搭 --doc → 說明原因"     has "line 只用於 diff 模式" "$LD"   # 樣式不能以 -- 開頭: has 用 grep,會被當成選項
LE="$(PATH="$STUB2:$PATH" bash "$SCRIPT" --severity required --line 2>&1)"; rcle=$?
ok "--line 缺值 → exit 2"           test "$rcle" -eq 2
ok "diff 警示仍不阻斷"               has "完成(" "$DIFF_OUT"

# 軟性大小警示
printf '# F\n' > "$D2"; head -c 200 /dev/zero | tr '\0' 'x' >> "$D2"
O8="$(PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg4" CODEX_REVIEW_LOG="$STUB2/u4.tsv" \
      CODEX_WARN_CHARS=50 bash "$SCRIPT" --doc "$D2" --kind spec --severity required 2>&1)"
ok "軟性大小警示會觸發"              has "軟性警示線" "$O8"
ok "軟性大小警示不阻斷"              has "完成(" "$O8"

# RATE_LIMITED / FAILED 不得推進輪數(協議: 不計 round)
LG5="$STUB2/lg5"; D5="$STUB2/s5.md"; printf '# F\nv1\n' > "$D5"
run5() { PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG5" CODEX_REVIEW_LOG="$STUB2/u5.tsv" \
         bash "$SCRIPT" --doc "$D5" --kind spec --severity required 2>&1; }
mk_stub2 'echo "You'"'"'ve hit your usage limit." >&2; exit 1'
R1="$(run5)"
ok "RATE_LIMITED 仍記遙測"           has "RATE_LIMITED" "$R1"
mk_stub2 'echo "無重大補充"; echo "收斂問句:無"; exit 0'
R2="$(run5)"
ok "RATE_LIMITED 不推進輪數"         has "round=1" "$R2"
ok "遙測含 RATE_LIMITED 列"          has "RATE_LIMITED" "$(cat "$STUB2/u5.tsv")"


# review 內容與後續狀態行不得黏在同一行(-o 檔無結尾換行造成)
mk_stub2 'printf "無重大遺漏\n收斂問句:無"; exit 0'   # 刻意不給結尾換行
NL_OUT="$(PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg7" CODEX_REVIEW_LOG="$STUB2/u7.tsv" \
          bash "$SCRIPT" --doc "$D2" --kind spec --severity required 2>&1)"
ok "狀態行不得黏在 review 尾巴"      hasnt "收斂問句:無\[codex-review\]" "$NL_OUT"
ok "行首完成訊息仍在"                has "^\[codex-review\] 完成(" "$NL_OUT"


# 去重必須與 resume 開關解耦: resume 預設關閉,去重仍要生效(不然關掉 resume 等於關掉去重)
mk_stub2 'echo "無重大遺漏"; echo "收斂問句:無"; exit 0'
LG8="$STUB2/lg8"; D8="$STUB2/s8.md"; printf '# F
v1
' > "$D8"
run8() { PATH="$STUB2:$PATH" CODEX_REVIEW_RESUME=0 CODEX_REVIEW_STATE="$LG8"          CODEX_REVIEW_LOG="$STUB2/u8.tsv" bash "$SCRIPT" --doc "$D8" --kind spec --severity required 2>&1; }
D8_1="$(run8)"; D8_2="$(run8)"
ok "resume 關閉時首輪照常送出"       has "fresh round=1" "$D8_1"
ok "resume 關閉時去重仍生效"         has "SKIP: 送出內容與上一輪" "$D8_2"


# --- 遙測解析鏈 + resume 分支(先前完全零覆蓋) ---
# 用會吐 JSONL 的 stub。先前的 stub 只吐純文字,所以 jnum / emit_telemetry 的欄位解析、
# cache_hit_pct 計算、thread_id 擷取、以及整條 resume 路徑一行都沒被執行過——
# 既有的三條遙測斷言(TSV 存在/有表頭/OK 列數)在 jnum 全壞、欄位全 0 時照樣會綠。
ARGV="$STUB2/argv.txt"
LAA="$STUB2/laa.txt"   # stub 在 exec 當下看到的 LOCALAPPDATA(沒設則 <unset>),一次呼叫一行
HOMELOG="$STUB2/home.txt"   # stub 在 login／exec 當下看到的 CODEX_HOME
mk_stub_json() { # $1=thread_id $2=input $3=cached $4=output $5=reasoning
  # 忠實模擬真 codex 的 --json 行為: stdout 只有 JSONL,review 本體寫進 -o 指定的檔。
  # (先前版本把 review 印在 stdout,會被腳本正確判成「-o 落空」而 FAILED —— 那個判定是對的。)
  cat > "$STUB2/codex" <<STUBEOF
#!/usr/bin/env bash
case "\$1" in
  login)
    echo "login \${CODEX_HOME-<unset>}" >> "$HOMELOG"
    [ -f "\${CODEX_HOME:-}/nologin" ] && exit 1
    exit 0 ;;
  exec)
    printf '%s
' "\$@" >> "$ARGV"
    echo "\${LOCALAPPDATA-<unset>}" >> "$LAA"
    echo "exec \${CODEX_HOME-<unset>}" >> "$HOMELOG"
    o=""; prev=""
    for a in "\$@"; do [ "\$prev" = "-o" ] && o="\$a"; prev="\$a"; done
    [ -n "\$o" ] && printf '%s
' "無重大遺漏" "收斂問句:無" > "\$o"
    echo '{"type":"thread.started","thread_id":"$1"}'
    echo '{"type":"turn.completed","usage":{"input_tokens":$2,"cached_input_tokens":$3,"cache_write_input_tokens":0,"output_tokens":$4,"reasoning_output_tokens":$5}}'
    exit 0 ;;
esac
exit 0
STUBEOF
  chmod +x "$STUB2/codex"
}

TID="11111111-2222-3333-4444-555555555555"
LG7="$STUB2/lg7"; TSV7="$STUB2/u7.tsv"; D7="$STUB2/s7.md"
run7() { PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$LG7" CODEX_REVIEW_LOG="$TSV7" OS=Windows_NT \
         env "$@" bash "$SCRIPT" --doc "$D7" --kind spec --severity required 2>&1; }

# LOCALAPPDATA 覆寫(2026-10-14): codex 0.162.1 的 sandbox setup refresh 會走訪
# %LOCALAPPDATA%\OpenAI\Codex\runtimes,桌面版常駐的 helper 鎖住其中的 dll → os error 32 →
# shell 全失敗而腳本照印 完成(…)。Windows 上 codex 子程序必須拿到一個【不存在】的 LOCALAPPDATA,
# 【原本有沒有設都一樣】(沒設時上游退回 %USERPROFILE%\AppData\Local,又走回同一棵樹);非 Windows 不覆寫。
# 判斷看 OS／uname,所以 run7 預設帶 OS=Windows_NT(任何主機都走 Windows 分支;env 的後續參數
# 可用 -u OS 取消),非 Windows 分支用假 uname。run7 用 env 傳參,不依賴本機環境。
FAKE_LAA="C:/fake/Local/Windows"
mkdir -p "$STUB2/binlinux"
printf '#!/usr/bin/env bash\necho Linux\n' > "$STUB2/binlinux/uname"; chmod +x "$STUB2/binlinux/uname"
laa_overridden() { # $1=預期的 exec 呼叫次數: 每次的值都不是原值、以 eng-flow-no-localappdata 結尾、路徑不存在
  local n=0 v
  [ -f "$LAA" ] || return 1
  while IFS= read -r v; do
    v="${v%$'\r'}"; n=$((n+1))
    [ "$v" != "$FAKE_LAA" ] && [ "$v" != "<unset>" ] || return 1
    case "$v" in *eng-flow-no-localappdata) ;; *) return 1 ;; esac
    [ ! -e "$v" ] || return 1
  done < "$LAA"
  [ "$n" -eq "$1" ]
}

# 文件要有實際體積,delta 才會真的比全文小 —— 兩行的文件其 unified diff 比原文還長,
# 會(正確地)觸發「增量不比全文小 → 退 fresh」的守門,那樣就測不到 resume 了。
mk_doc7() { # $1=變動標記
  { echo "# Fixture spec"
    for i in $(seq 1 40); do echo "需求 $i: 系統必須在第 $i 個步驟驗證輸入並記錄稽核軌跡。"; done
    echo "變動標記: $1"
  } > "$D7"
}
mk_doc7 v1; : > "$ARGV"
mk_stub_json "$TID" 15348 9984 700 500
O_T="$(run7 IGNORE=1)"
fld() { awk -F'\t' -v c="$1" 'END{print $c}' "$TSV7"; }
ok "遙測: input_tokens 落欄"    test "$(fld 9)"  = "15348"
ok "遙測: cached 落欄"          test "$(fld 10)" = "9984"
ok "遙測: output 落欄"          test "$(fld 11)" = "700"
ok "遙測: reasoning 落欄"       test "$(fld 12)" = "500"
ok "遙測: hit rate 計算正確"    test "$(fld 13)" = "65.1"
ok "遙測: TSV 欄位數 = 19"      test "$(awk -F'\t' 'END{print NF}' "$TSV7")" -eq 19
ok "遙測: 沒有 shell 事件 → 指令數 0"   test "$(fld 18)" = "0"
ok "遙測: 沒有 shell 事件 → 輸出字元 0" test "$(fld 19)" = "0"
ok "用量行印出 hit rate"        has "cache hit 65.1%" "$O_T"
ok "ledger 記下 session_id"     has "session_id=$TID" "$(cat "$LG7"/*.state)"

# resume: 內容有變 + 開關開啟 + TTL 內 → 必須走 resume,且必須明確壓 read-only sandbox。
# 那個旗標是針對 config.toml 可能有 [windows] sandbox = "elevated" 的 fail-closed 處置
# (codex exec resume 沒有 -s/--sandbox),先前只靠人工 E2E 記憶保護,有人拿掉不會有任何反應。
mk_doc7 v2; : > "$ARGV"; : > "$LAA"
O_R="$(run7 CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 LOCALAPPDATA="$FAKE_LAA")"
ok "resume: 走 resume 分支"          has "resume(11111111)" "$O_R"
ok "resume: 用 exec resume 子指令"   has "^resume$" "$(cat "$ARGV")"
ok "resume: 必帶 read-only sandbox"  has "^sandbox_mode=read-only$" "$(cat "$ARGV")"
ok "resume: 必帶 memories off"       has "^features.memories=false$" "$(cat "$ARGV")"
ok "resume: 必帶 --ignore-user-config" has "^--ignore-user-config$" "$(cat "$ARGV")"
ok "resume: 必帶 --disable plugins"  has "^--disable$" "$(cat "$ARGV")"
ok "resume: --disable 後接 plugins"  test "$(awk 'p=="--disable" && $0=="plugins"{n++} {p=$0} END{print n+0}' "$ARGV")" -eq 1
ok "resume: codex 子程序拿到不存在的 LOCALAPPDATA" laa_overridden 1
ok "resume: 送 delta 不送全文"       test "$(printf '%s' "$O_R" | sed -n 's/.*delta \([0-9][0-9]*\)\/\([0-9][0-9]*\) 字元.*/\1 \2/p' | awk '{print ($1<$2)?"y":"n"}')" = "y"

# 去重與 resume 解耦的【真】命題: resume 開著時,相同內容仍要被擋
O_D="$(run7 CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999)"; RC_D=$?
ok "resume 開啟時去重仍生效"         has "SKIP: 送出內容與上一輪" "$O_D"
# SKIP 在 JSON_FILE 建立前就記遙測;沒有預設值時 set -u 讓它以 unbound variable 崩潰、exit 非 0
ok "去重 SKIP 路徑 exit 0"           test "$RC_D" -eq 0
ok "去重 SKIP 路徑不崩潰"            bash -c "! printf '%s' \"\$1\" | grep -q 'unbound variable'" _ "$O_D"
ok "去重 SKIP 記下遙測"              has "SKIP_DEDUP" "$(cat "$TSV7")"
ok "FORCE=1 可略過去重攔截"          has "完成(" "$(run7 CODEX_REVIEW_FORCE=1)"

# TTL 之外必須退回 fresh 並說明原因(resume 在窗口外比 fresh 更貴)
mk_doc7 v4; : > "$ARGV"; : > "$LAA"
O_E="$(run7 CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=0 LOCALAPPDATA="$FAKE_LAA")"
ok "resume: 超出窗口 → 明講並退 fresh" has "超出快取窗口" "$O_E"
ok "resume: 退 fresh 後照常完成"       has "fresh round=" "$O_E"
ok "resume: 退 fresh 不帶 resume 子指令" hasnt "^resume$" "$(cat "$ARGV")"
ok "fresh: codex 子程序拿到不存在的 LOCALAPPDATA" laa_overridden 1
# 覆寫只掛在 codex 子程序上、不外溢到腳本自己的環境: 用假 grep 當探針——腳本在 codex 呼叫【之後】
# 還會跑很多次 grep,它記下自己看到的 LOCALAPPDATA 再轉交真 grep。若有人把覆寫改成腳本層級的
# export LOCALAPPDATA=...,探針會看到被覆寫的值而變紅;同一輪 exec 子程序仍須被覆寫。
REAL_GREP="$(command -v grep)"
mkdir -p "$STUB2/binspy"
printf '#!/usr/bin/env bash\necho "${LOCALAPPDATA-<unset>}" >> "%s/laa-spy.log"\nexec "%s" "$@"\n' "$STUB2" "$REAL_GREP" > "$STUB2/binspy/grep"; chmod +x "$STUB2/binspy/grep"
mk_doc7 v4s; : > "$LAA"; rm -f "$STUB2/laa-spy.log"
run7 LOCALAPPDATA="$FAKE_LAA" PATH="$STUB2/binspy:$STUB2:$PATH" IGNORE=1 >/dev/null
ok "覆寫不外溢: 探針有被跑到(否則下一條沒意義)"        test -s "$STUB2/laa-spy.log"
ok "覆寫不外溢: 腳本自己的 grep 全程看到原 LOCALAPPDATA" test "$(tr -d '\r' < "$STUB2/laa-spy.log" | sort -u)" = "$FAKE_LAA"
ok "覆寫不外溢: 同一輪 exec 子程序確實被覆寫"           laa_overridden 1
# Windows 但 LOCALAPPDATA 沒設 → 仍要覆寫(判斷 Windows 不能看 LOCALAPPDATA 有沒有值)
mk_doc7 v4b; : > "$LAA"
run7 -u LOCALAPPDATA IGNORE=1 >/dev/null
ok "Windows 無 LOCALAPPDATA: codex 子程序仍被覆寫" laa_overridden 1
# 非 Windows(OS 沒有、uname=Linux)→ 不覆寫: 有值就原樣、沒值就仍是 unset,不憑空造一個
mk_doc7 v4c; : > "$LAA"
run7 -u OS LOCALAPPDATA="$FAKE_LAA" PATH="$STUB2/binlinux:$STUB2:$PATH" IGNORE=1 >/dev/null
ok "非 Windows 有 LOCALAPPDATA: 原值不動" test "$(tr -d '\r' < "$LAA")" = "$FAKE_LAA"
mk_doc7 v4d; : > "$LAA"
run7 -u OS -u LOCALAPPDATA PATH="$STUB2/binlinux:$STUB2:$PATH" IGNORE=1 >/dev/null
ok "非 Windows 無 LOCALAPPDATA: codex 子程序仍是 unset" test "$(tr -d '\r' < "$LAA")" = "<unset>"
# cygpath 失敗或印出空字串 → 保留原路徑、覆寫仍生效(直接賦值 $(cygpath …) 會讓 NO_LOCALAPPDATA
# 變空,codex_cmd 走不覆寫的分支,覆寫靜默失效)。假 cygpath 排在 PATH 最前面。
mkdir -p "$STUB2/bincyg-empty" "$STUB2/bincyg-fail"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB2/bincyg-empty/cygpath"; chmod +x "$STUB2/bincyg-empty/cygpath"
printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB2/bincyg-fail/cygpath";  chmod +x "$STUB2/bincyg-fail/cygpath"
mk_doc7 v4e; : > "$LAA"
run7 LOCALAPPDATA="$FAKE_LAA" PATH="$STUB2/bincyg-empty:$STUB2:$PATH" IGNORE=1 >/dev/null
ok "cygpath 印空字串: 覆寫仍生效(保留原路徑)" laa_overridden 1
mk_doc7 v4f; : > "$LAA"
run7 LOCALAPPDATA="$FAKE_LAA" PATH="$STUB2/bincyg-fail:$STUB2:$PATH" IGNORE=1 >/dev/null
ok "cygpath 失敗(exit 1): 覆寫仍生效(保留原路徑)" laa_overridden 1

# --- 審查專用 CODEX_HOME(項目 444 A) ---
# 使用者 home 帶 [windows] sandbox=elevated;專用 home 故意放一個 wrong,腳本若改從專用 home 讀就會帶到。
UH="$STUB2/user-home"; RH="$STUB2/review-home"; RHNO="$STUB2/review-nologin"
mkdir -p "$UH" "$RH" "$RHNO"
printf '[windows]\nsandbox = "elevated"\n' > "$UH/config.toml"
printf '[windows]\nsandbox = "wrong"\n' > "$RH/config.toml"
: > "$RHNO/nologin"
norm() { local p; p="$(cd "$1" && pwd)"; command -v cygpath >/dev/null 2>&1 && p="$(cygpath -m "$p")"; printf '%s' "$p"; }
RH_N="$(norm "$RH")"
homes() { tr -d '\r' < "$HOMELOG" | tr '\n' ' ' | sed 's/ $//'; }
disabled_of() { awk -v n="$1" 'p=="--disable" && $0==n{c++} {p=$0} END{print c+0}' "$ARGV"; }

mk_doc7 h1; : > "$ARGV"; : > "$HOMELOG"; : > "$LAA"
O_H="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME="$RH" CODEX_REVIEW_STATE="$STUB2/lgh" LOCALAPPDATA="$FAKE_LAA")"
ok "專用 home: login 與 exec 子程序都拿到它"     test "$(homes)" = "login $RH_N exec $RH_N"
ok "專用 home: windows.sandbox 仍從使用者 home 讀" has '^windows.sandbox="elevated"$' "$(cat "$ARGV")"
ok "專用 home: LOCALAPPDATA 覆寫在它底下"        test "$(tr -d '\r' < "$LAA")" = "$RH_N/eng-flow-no-localappdata"
ok "專用 home: 帶 --disable apps"                test "$(disabled_of apps)" -eq 1
ok "專用 home: --disable plugins 仍在"           test "$(disabled_of plugins)" -eq 1
ok "專用 home: 帶 skills.bundled.enabled=false"  has '^skills.bundled.enabled=false$' "$(cat "$ARGV")"
ok "專用 home: prompt 帶語言與安全鐵律"          has '作答語言與安全鐵律' "$(cat "$ARGV")"
ok "專用 home: ledger 記下它"                    has "codex_home=$RH_N" "$(cat "$STUB2"/lgh/*.state)"
ok "專用 home: 不印沿用提示"                     hasnt "沒有審查專用 home" "$O_H"

mk_doc7 h2; : > "$HOMELOG"
O_A="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME="$STUB2/no-such-home" CODEX_REVIEW_STATE="$STUB2/lgh2")"
ok "專用 home 不存在: 沿用原本的 CODEX_HOME"     test "$(homes)" = "login $UH exec $UH"
ok "專用 home 不存在: 印提示"                    has "沒有審查專用 home" "$O_A"
mk_doc7 h3; : > "$HOMELOG"
O_Z="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME= CODEX_REVIEW_STATE="$STUB2/lgh3")"
ok "CODEX_REVIEW_HOME 空字串: 停用、不印提示"    test "$(homes)" = "login $UH exec $UH"
ok "CODEX_REVIEW_HOME 空字串: 不印提示"          hasnt "沒有審查專用 home" "$O_Z"

mk_doc7 h4; : > "$HOMELOG"; : > "$ARGV"
O_N="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME="$RHNO" CODEX_REVIEW_STATE="$STUB2/lgh4")"; RC_N=$?
ok "專用 home 未登入: SKIP、exit 0"              test "$RC_N" -eq 0
ok "專用 home 未登入: 印 SKIP 與登入指令"        has "SKIP: codex 已安裝但未授權" "$O_N"
ok "專用 home 未登入: 完全沒呼叫 exec(不退回)"   test ! -s "$ARGV"

# 換 home 後不可 resume(session 存在另一個 home 的 session store);同一個 home 照常 resume
mk_doc7 h5a; : > "$ARGV"
run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME= CODEX_REVIEW_STATE="$STUB2/lgh5" CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 >/dev/null
mk_doc7 h5b; : > "$ARGV"
O_X="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME="$RH" CODEX_REVIEW_STATE="$STUB2/lgh5" CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999)"
ok "換 home: 明講並走 fresh"                     has "另一個 codex home" "$O_X"
ok "換 home: 不帶 resume 子指令"                 hasnt "^resume$" "$(cat "$ARGV")"
mk_doc7 h5c; : > "$ARGV"
O_Y="$(run7 CODEX_HOME="$UH" CODEX_REVIEW_HOME="$RH" CODEX_REVIEW_STATE="$STUB2/lgh5" CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999)"
ok "同一個 home: 照常 resume"                    has "resume(11111111)" "$O_Y"
ok "同一個 home: resume 也帶 --disable apps"     test "$(disabled_of apps)" -eq 1
ok "同一個 home: resume 也帶 skills 關閉"        has '^skills.bundled.enabled=false$' "$(cat "$ARGV")"

# resume 不跨工作根(項目 444 G): 用 --line(或同一分支換 worktree)接起來的線,上一個 session 可能綁在另一個
# worktree 的 --cd 上;續用它等於讓 codex 在舊工作根查證。放在 resume 判斷的第一關,
# 所以與 delta 大小、TTL 無關都要退 fresh。
printf 'rs1\n' > "$STUB2/wt1/f.txt"; printf 'rs2\n' > "$STUB2/wt2/f.txt"
runrs() { ( cd "$1" && PATH="$STUB2:$PATH" CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 CODEX_REVIEW_STATE="$STUB2/lg-rs" \
            CODEX_REVIEW_LOG="$STUB2/u-rs.tsv" bash "$SCRIPT" --severity required --base main --line rs 2>&1 ); }
RS1="$(runrs "$STUB2/wt1")"; : > "$ARGV"
RS2="$(runrs "$STUB2/wt2")"
ok "resume 不跨工作根: 前提——第一輪完成"   has "fresh round=1" "$RS1"
ok "resume 不跨工作根: 第二輪走 fresh"     has "fresh round=2" "$RS2"
ok "resume 不跨工作根: 明講原因"           has "另一個工作根" "$RS2"
ok "resume 不跨工作根: 沒帶 resume 子指令" hasnt "^resume$" "$(cat "$ARGV")"

# 遙測新欄位與舊表頭(項目 444 G): 既有的 17 欄 log 之後接 19 欄的列,要補一行新表頭讓報表與人工讀得懂
OLD_TSV="$STUB2/u-old.tsv"
printf 'ts\trepo\tmode\ttarget\tseverity\tmodel\teffort\tsent_chars\tinput_tokens\tcached_input_tokens\toutput_tokens\treasoning_tokens\tcache_hit_pct\tsession_mode\tround\tstatus\trc\n' > "$OLD_TSV"
printf '2026-12-01T00:00:00Z\t/r\tdiff\tmain@x\trequired\tm\tmedium\t10\t1000\t400\t10\t5\t40.0\tfresh\t1\tOK\t0\n' >> "$OLD_TSV"
mk_doc7 v-old
PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-old" CODEX_REVIEW_LOG="$OLD_TSV" \
  bash "$SCRIPT" --doc "$D7" --kind spec --severity required >/dev/null 2>&1
ok "舊表頭的 log: 補上新表頭"      test "$(grep -c '	shell_cmds	shell_output_chars$' "$OLD_TSV")" -eq 1
ok "舊表頭的 log: 新列是 19 欄"    test "$(awk -F'\t' 'END{print NF}' "$OLD_TSV")" -eq 19
mk_doc7 v-old2
PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lg-old" CODEX_REVIEW_LOG="$OLD_TSV" \
  bash "$SCRIPT" --doc "$D7" --kind spec --severity required >/dev/null 2>&1
ok "舊表頭的 log: 新表頭只補一次"  test "$(grep -c '	shell_cmds	shell_output_chars$' "$OLD_TSV")" -eq 1
# codex-usage.sh: 17 欄舊列與 19 欄新列混讀,兩種都計入總數,指令兩欄只算新列
UO="$(bash "$ROOT/scripts/codex-usage.sh" --log "$OLD_TSV" --decide-log "$STUB2/no-decide.tsv" 2>/dev/null)"
ok "codex-usage 混讀: 新舊列都計入"        has "呼叫 3 次" "$UO"
ok "codex-usage 混讀: 指令兩欄只算 19 欄列" has "有這兩欄的 2 次" "$UO"

# === LAUNCHFAIL-BEGIN ===
# --- codex shell 啟動失敗的結構化偵測(2026-10-14) ---
# 背景: codex 的 shell 全部起不來時它不會中止,拿送進去的內容繼續作答,輸出格式完整、exit 0,
# 腳本過去照印 完成(…)。stderr 的字樣掃描只是旁證,真正的訊號在 `codex exec --json` stdout 的
# 事件: 失敗的 command_execution item(樣本取自 codex 0.162.1 的真實 stdout,欄位順序同真實樣本)。
# 偵測只認【結構】——五個條件(item.completed／type=command_execution／status=failed／exit_code=-1／
# 輸出【以】啟動錯誤開頭)缺一不可,所以每個「不偵測」案例各自只違反其中一個條件,
# 負控組(拿掉對應條件)才會只紅對應那一則。
# review 本體固定帶一行【已讀】發現,免得內容式的零查證偵測(全標【推論】)干擾 telemetry 狀態欄。
LF="$(tmpd)"; need_tmp "$LF" LF   # 理由見檔頭 need_tmp: 空路徑會寫到 /bin,含冒號會讓 "$LF:$PATH" 被切斷而叫到真的 codex
cat > "$LF/codex" <<'LFSTUB'
#!/usr/bin/env bash
case "$1" in
  login) exit 0 ;;
  exec)
    o=""; prev=""
    for a in "$@"; do [ "$prev" = "-o" ] && o="$a"; prev="$a"; done
    # 失敗模式(LF_FAIL 是一行失敗事件): 不寫 -o 檔,stdout 只有事件流 + 該失敗事件,stderr 空,exit 1
    # ——忠實模擬 --json 下「額度被擋／失敗只出現在 stdout 事件」的形態
    if [ -n "${LF_FAIL:-}" ]; then cat "$LF_EVENTS"; printf '%s\n' "$LF_FAIL"; exit 1; fi
    [ -n "$o" ] && printf '%s\n' "${LF_REVIEW_LINE:-- Required【已讀】 foo.go:1 確認有問題}" "收斂問句:無" > "$o"
    cat "$LF_EVENTS"
    [ -n "${LF_STDERR:-}" ] && cat "$LF_STDERR" >&2
    exit 0 ;;
esac
exit 0
LFSTUB
chmod +x "$LF/codex"
ok "PATH 最前面的 codex 是 stub(不會叫到真的 codex)" test "$(PATH="$LF:$PATH" command -v codex)" = "$LF/codex"
printf '# Fixture\n\ncontent\n' > "$LF/spec.md"
LF_ERR='Failed to create unified exec process: helper_unknown_error: setup refresh had errors'
lf_item() { # $1=aggregated_output $2=exit_code $3=status [$4=item.type=command_execution] [$5=event type=item.completed]
  printf '{"type":"%s","item":{"id":"item_1","type":"%s","command":"pwsh -Command Get-Content x","aggregated_output":"%s","exit_code":%s,"status":"%s"}}\n' \
    "${5:-item.completed}" "${4:-command_execution}" "$1" "$2" "$3"
}
lf_events() { # stdin=item 行 → $LF/ev.jsonl(帶頭尾事件);回傳檔路徑
  { echo '{"type":"thread.started","thread_id":"t-1"}'; echo '{"type":"turn.started"}'; cat
    echo '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":50,"cache_write_input_tokens":0,"output_tokens":10,"reasoning_output_tokens":0}}'
  } > "$LF/ev.jsonl"
}
lf_run() { # 合併 stdout+stderr;每次獨立 ledger,免得被「內容與上一輪相同」的去重攔掉
  # (不能用計數器: lf_run 在 $(...) 子 shell 裡跑,計數不會回傳父 shell,所有案例會共用同一個 ledger)
  # LF_STATE: 呼叫端指定就沿用同一個 ledger 目錄(去重測試要連續跑兩次);沒指定則每次新建
  local st; st="${LF_STATE:-$(mktemp -d "$LF/st.XXXXXX")}"
  [ -d "$st" ] || { echo "LF_RUN-ABORT: 狀態目錄 '$st' 不存在"; return 1; }
  PATH="$LF:$PATH" LF_EVENTS="$LF/ev.jsonl" CODEX_REVIEW_STATE="$st" CODEX_REVIEW_LOG="$LF/usage.tsv" \
    bash "$SCRIPT" --doc "$LF/spec.md" --kind spec --severity required 2>&1
  echo $? > "$LF/rc"   # 子 shell 回不了離開碼: 寫檔,呼叫端用 $(cat "$LF/rc") 讀
}
lf_run_diff() { # 同 lf_run,但走 diff 模式(--base main)。LF_REPO 是一個有未提交變更的小 repo
  local st; st="$(mktemp -d "$LF/st.XXXXXX")"
  ( cd "$LF/repo" && PATH="$LF:$PATH" LF_EVENTS="$LF/ev.jsonl" CODEX_REVIEW_STATE="$st" CODEX_REVIEW_LOG="$LF/usage.tsv" \
      bash "$SCRIPT" --severity required --base main 2>&1 )
}
mkdir -p "$LF/repo"
( cd "$LF/repo" && git init -q . && git config user.email t@t.t && git config user.name t \
  && printf 'base\n' > f.txt && git add -A && git commit -qm i && git branch -M main && printf 'changed\n' > f.txt ) >/dev/null 2>&1
lf_zero() { printf '%s\n' "$1" | grep -c '警示: 本輪【零查證】'; }   # 零查證契約句出現幾次
lf_done() { printf '%s\n' "$1" | grep '^\[codex-review\] 完成('; }   # 完成那一行
lf_st16() { awk -F'\t' 'END{print $16}' "$LF/usage.tsv"; }
lf_marked() { lf_done "$1" | grep -q '警示=codex shell 啟動失敗'; }  # 完成行帶警示
lf_header() { printf '%s\n' "$1" | grep -q '警示: codex 的 shell 工具至少失敗過一次'; }  # 獨立警示塊在場
# 「不偵測」案例的斷言【必須先確認腳本真的跑完】(有完成行): 否則去重 SKIP、FAILED 之類的輸出
# 本來就沒有警示,會讓「不偵測」斷言恆真(測試宣稱的覆蓋比實際驗到的大)。
lf_ran_unmarked() { [ -n "$(lf_done "$1")" ] && ! lf_marked "$1"; }
lf_clean() { lf_ran_unmarked "$1" && ! lf_header "$1"; }   # 跑完,且完成行與警示塊都沒有啟動失敗警示

# (a) 真實形狀的失敗 item → 被偵測,且完成那一行同行就標出「全為推論」
lf_item "$LF_ERR" -1 failed | lf_events; O="$(CODEX_REVIEW_FINDINGS_LOG="$LF/findings.jsonl" lf_run)"
ok "(a) 啟動失敗 → 完成行同行標警示"      lf_marked "$O"
# finding 帳本(2026-12-10): shell 全部啟動失敗仍寫一列,標 noverify。回覆是【已讀】(內容式判定不觸發),
# 所以 noverify 只可能來自 SHELL_ALL_FAILED 這條結構化訊號。
ok "(a) 帳本: 全部啟動失敗 → 寫一列"      test "$(fl_n "$LF/findings.jsonl")" = 1
ok "(a) 帳本: 全部啟動失敗 → verify=noverify" test "$(fl_get "$LF/findings.jsonl" verify)" = "noverify"
ok "(a) 完成行寫出次數與「全為推論」"     test "$(lf_done "$O" | grep -c '啟動失敗 1 次、沒有任何一次正常啟動,本輪結論全為推論')" -eq 1
ok "(a) 獨立警示塊在場"                   lf_header "$O"
ok "(a) 警示塊帶錯誤類型"                 has 'helper_unknown_error: setup refresh had errors' "$O"
ok "(a) 完成行仍以「完成(」起頭且不是 FAILED" test "$(lf_done "$O" | wc -l)" -eq 1 -a "$(printf '%s' "$O" | grep -c 'FAILED:')" -eq 0
ok "(a) 全部失敗 → telemetry=OK_NOVERIFY"  test "$(lf_st16)" = "OK_NOVERIFY"
# (a2) 部分失敗(兩次失敗、一次正常) → 如實分開講,不謊稱全為推論,telemetry 不降級
{ lf_item "$LF_ERR" -1 failed; lf_item "PROBE-OK" 0 completed; lf_item "$LF_ERR" -1 failed; } | lf_events; O="$(lf_run)"
ok "(a2) 部分失敗 → 完成行標次數與正常啟動數" test "$(lf_done "$O" | grep -c '啟動失敗 2 次(另有 1 次正常啟動),部分結論為推論')" -eq 1
ok "(a2) 部分失敗 → 不說「全為推論」"        test "$(lf_done "$O" | grep -c '全為推論')" -eq 0
ok "(a2) 部分失敗 → telemetry 維持 OK"       test "$(lf_st16)" = "OK"
# 遙測新欄位(項目 444 G): 已完成的 command_execution 數(含啟動失敗的)與輸出字元合計
ok "(a2) 遙測: shell 指令數 = 3"           test "$(awk -F'\t' 'END{print $18}' "$LF/usage.tsv")" = "3"
ok "(a2) 遙測: 指令輸出字元 = 三則輸出加總" test "$(awk -F'\t' 'END{print $19}' "$LF/usage.tsv")" = "$(( ${#LF_ERR} * 2 + 8 ))"
# (a3) 第二種啟動錯誤字樣
lf_item "CreateProcessAsUserW failed: 5" -1 failed | lf_events; O="$(lf_run)"
ok "(a3) CreateProcess*W failed 也被偵測"     lf_marked "$O"
ok "(a3) 錯誤類型含 OS 錯誤碼"                has 'CreateProcessAsUserW failed: 5' "$O"

# (b) 成功的 item(completed、exit 0)輸出剛好以該字串開頭 → 不偵測
lf_item "$LF_ERR" 0 completed | lf_events; O="$(lf_run)"
ok "(b) 成功 item 印出該字串 → 完成行無警示" lf_clean "$O"
ok "(b) 成功 item 印出該字串 → telemetry=OK" test "$(lf_st16)" = "OK"
# (b') 只違反 status 條件(completed 但 exit_code -1) → 不偵測
lf_item "$LF_ERR" -1 completed | lf_events; O="$(lf_run)"
ok "(b') status=completed → 不偵測"          lf_clean "$O"

# (c) agent_message 的文字引用該字串(codex 失敗後的回覆真的會這樣) → 不偵測
{ echo '{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"SHELL-FAILED\nexec_command failed: CreateProcess { message: \"Rejected(\\\"Failed to create unified exec process: helper_unknown_error\\\")\" }"}}'
  echo '{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"{\"type\":\"command_execution\",\"aggregated_output\":\"Failed to create unified exec process\",\"exit_code\":-1,\"status\":\"failed\"}"}}'; } | lf_events
O="$(lf_run)"
ok "(c) agent_message 引用該字串 → 不偵測"    lf_clean "$O"
# (c') 只違反 type 條件(其餘欄位都像失敗的指令,但 item 類型是 agent_message) → 不偵測
lf_item "$LF_ERR" -1 failed agent_message | lf_events; O="$(lf_run)"
ok "(c') item 類型非 command_execution → 不偵測" lf_clean "$O"

# (d) 指令真的跑過、exit 1 失敗(輸出剛好以該字串開頭) → 不偵測
lf_item "$LF_ERR" 1 failed | lf_events; O="$(lf_run)"
ok "(d) exit_code=1 的失敗 → 不偵測"          lf_clean "$O"

# (e) 錯誤字串出現在輸出中段(前面還有別的輸出) → 不偵測
lf_item "warning: earlier attempt said Failed to create unified exec process" -1 failed | lf_events; O="$(lf_run)"
ok "(e) 字串在輸出中段 → 不偵測"              lf_clean "$O"

# (g) 只違反 event type 條件(item.started 帶失敗欄位) → 不偵測
lf_item "$LF_ERR" -1 failed command_execution item.started | lf_events; O="$(lf_run)"
ok "(g) item.started → 不偵測"                lf_clean "$O"

# (f) 警示不得含 cwd=／cmd=(命令列可能帶 token,安全鐵律 #2)。codex 在啟動錯誤之後以「 | 」附上它們
lf_item "$LF_ERR | cwd=C:\\\\Users\\\\markh\\\\secret-dir | cmd=pwsh -Command Get-Content token=abc123" -1 failed | lf_events; O="$(lf_run)"
ok "(f) 含 cwd／cmd 的失敗 → 仍被偵測"        lf_marked "$O"
ok "(f) 警示不含 cwd="                        test "$(printf '%s' "$O" | grep -c 'cwd=')" -eq 0
ok "(f) 警示不含 cmd="                        test "$(printf '%s' "$O" | grep -c 'cmd=')" -eq 0
ok "(f) 警示不含路徑與 token 內容"            test "$(printf '%s' "$O" | grep -cE 'secret-dir|abc123')" -eq 0
# (f3) 「 | 」之後不是 cwd=／cmd= 而是別的內容 → 一樣整段丟掉(只取錯誤類型,不是只擋已知欄位名)
lf_item "$LF_ERR | extra=secret-dir3" -1 failed | lf_events; O="$(lf_run)"
ok "(f3) 「 | 」之後的任何內容 → 仍被偵測"     lf_marked "$O"
ok "(f3) 「 | 」之後的任何內容 → 警示不含"      test "$(printf '%s' "$O" | grep -c 'secret-dir3')" -eq 0
# (f2) 沒有「 | 」分隔、直接黏著 cwd=／cmd= 的變體(縱深防禦)
lf_item "Failed to create unified exec process: boom cwd=C:\\\\secret-dir2 cmd=tool --token=zzz9" -1 failed | lf_events; O="$(lf_run)"
ok "(f2) 無分隔符的 cwd／cmd → 仍被偵測"      lf_marked "$O"
ok "(f2) 警示不含 cwd／cmd／token 內容"       test "$(printf '%s' "$O" | grep -cE 'cwd=|cmd=|secret-dir2|zzz9')" -eq 0

# (f4) JSON 逸出序列(2026-10-14 A 層審查抓到): 擷取若用 [^"]* 會跨過 \n 把後面的命令列與 token 整段印出。
# 錯誤類型只能停在第一個反斜線之前。fixture 內的 \n／\r\n／\" 都是 JSON 的字面逸出(兩個字元)。
lf_types() { printf '%s\n' "$1" | grep -E '^    [0-9]+ (Failed to create unified exec process|CreateProcess)'; }  # 警示塊的錯誤類型行
lf_item 'Failed to create unified exec process: boom\nrunning: pwsh -c Get-Secret --token=SEKRET99' -1 failed | lf_events; O="$(lf_run)"
ok "(f4) \\n 後接命令列與 token → 仍被偵測"        lf_marked "$O"
ok "(f4) 警示不含 \\n 之後的命令列與 token"        test "$(printf '%s' "$O" | grep -cE 'SEKRET99|Get-Secret|running:')" -eq 0
ok "(f4) 錯誤類型停在反斜線之前"                   test "$(lf_types "$O")" = '    1 Failed to create unified exec process: boom'
# (f5) 結尾的 \r\n 字面不得殘留
lf_item 'Failed to create unified exec process: helper_unknown_error: setup refresh had errors\r\n' -1 failed | lf_events; O="$(lf_run)"
ok "(f5) 結尾 \\r\\n 字面不殘留"                    test "$(lf_types "$O")" = '    1 Failed to create unified exec process: helper_unknown_error: setup refresh had errors'
# (f6) 跳脫引號 \" 不得在尾端殘留反斜線
lf_item 'Failed to create unified exec process: bad \"quote\"' -1 failed | lf_events; O="$(lf_run)"
ok "(f6) \\\" 尾端不殘留反斜線"                     test "$(lf_types "$O")" = '    1 Failed to create unified exec process: bad'
# (f7) 沒有反斜線、也沒有 cwd=/cmd=,但錯誤文字裡帶 key=value:值不得印出(停在 = 之前)
lf_item 'Failed to create unified exec process: spawn pwsh -c Get-Secret --token=SEKRET55' -1 failed | lf_events; O="$(lf_run)"
ok "(f7) 仍被偵測"                                lf_marked "$O"
ok "(f7) key=value 的值不印出"                    test "$(printf '%s' "$O" | grep -c 'SEKRET55')" -eq 0

# (h) 整合: 只有 stderr 有字樣、事件流沒有結構化失敗 → 既有警示塊照舊,完成行不加警示
lf_item "PROBE-OK" 0 completed | lf_events
printf 'ERROR codex_core::tools::router: error=exec_command failed: CreateProcess { message: "Rejected(\\"Failed to create unified exec process")" }\n' > "$LF/stderr.txt"
O="$(LF_STDERR="$LF/stderr.txt" lf_run)"
ok "(h) 只有 stderr 字樣 → 警示塊照舊在場"    lf_header "$O"
ok "(h) 只有 stderr 字樣 → 完成行不加結構化警示" lf_ran_unmarked "$O"
# (i) 整合: 兩個來源同時有 → 只有一個警示塊(不並存兩套),完成行帶警示
lf_item "$LF_ERR" -1 failed | lf_events
O="$(LF_STDERR="$LF/stderr.txt" lf_run)"
ok "(i) 兩個來源同時有 → 警示塊只出現一次"    test "$(printf '%s\n' "$O" | grep -c '警示: codex 的 shell 工具至少失敗過一次')" -eq 1
ok "(i) 兩個來源同時有 → 兩段證據都列出"      test "$(printf '%s\n' "$O" | grep -cE '結構化偵測|stderr 的失敗類型')" -eq 2
ok "(i) 兩個來源同時有 → 完成行帶警示"        lf_marked "$O"

# (z) 零查證契約(2026-10-14 A 層審查): skills/mao-review/SKILL.md 教呼叫端看到
# `警示: 本輪【零查證】` 就不得稱複查完成。shell 全部起不來時【呼叫端只認這一句】,不另發明第二種說法。
# 部分失敗時措辭維持現狀(不印這一句): 仍有指令真的起來。
# (z1) doc 模式、shell 全失敗 → 印一次(doc 模式的內容式判定只印較軟的「注意」,不會代勞)
lf_item "$LF_ERR" -1 failed | lf_events; O="$(lf_run)"
ok "(z1) doc 模式 shell 全失敗 → 印零查證契約句一次" test "$(lf_zero "$O")" -eq 1
ok "(z1) 契約句帶處置(不得稱已完成複查)"          has '不可據此對使用者稱「已完成 codex 複查」' "$O"
# (z2) diff 模式、shell 全失敗、review 本體標了【已讀】(內容式判定不會觸發) → 印一次
lf_item "$LF_ERR" -1 failed | lf_events; O="$(lf_run_diff)"
ok "(z2) diff 模式內容式未觸發 → 結構化補印一次"  test "$(lf_zero "$O")" -eq 1
ok "(z2) diff 模式確實走到完成"                   lf_marked "$O"
# (z3) diff 模式、shell 全失敗、review 本體全標【推論】(內容式判定也觸發) → 仍只印一次(不重複)
lf_item "$LF_ERR" -1 failed | lf_events
O="$(LF_REVIEW_LINE='- Required【推論】 foo.go:1 可能有問題' lf_run_diff)"
ok "(z3) 兩個判定都觸發 → 契約句只印一次"          test "$(lf_zero "$O")" -eq 1
ok "(z3) 兩個判定都觸發仍走到完成"                 lf_marked "$O"
# (z4) 部分失敗 → 不印(措辭維持現狀),但完成行仍標警示
{ lf_item "$LF_ERR" -1 failed; lf_item "PROBE-OK" 0 completed; } | lf_events; O="$(lf_run_diff)"
ok "(z4) 部分失敗 → 不印零查證契約句"             test "$(lf_zero "$O")" -eq 0
ok "(z4) 部分失敗 → 完成行仍標警示"               lf_marked "$O"
# (z5) 沒有失敗 → 不印
lf_item "PROBE-OK" 0 completed | lf_events; O="$(lf_run_diff)"
ok "(z5) 無失敗 → 不印零查證契約句"               test "$(lf_zero "$O")" -eq 0
ok "(z5) 無失敗 → 正常完成"                       lf_clean "$O"

# (q) --json 下失敗只出現在 stdout 的事件(stderr 空、-o 檔空)(2026-10-14 A 層審查):
# 先前 -o 落空＋stdout 是 JSONL 一律直接 FAILED,額度被擋永遠被分成 FAILED(exit 1)而不是
# RATE_LIMITED(exit 0);而 turn.failed 事件(error.message)也沒有併入判定。
lf_item "PROBE-OK" 0 completed | lf_events
# (q1) 只有 turn.failed 帶額度訊息 → RATE_LIMITED,exit 0
O="$(LF_FAIL='{"type":"turn.failed","error":{"message":"You'\''ve hit your usage limit. Upgrade to Pro"}}' lf_run)"
ok "(q1) 只有 turn.failed 帶額度訊息 → RATE_LIMITED"  has 'RATE_LIMITED:' "$O"
ok "(q1) RATE_LIMITED 離開碼 0"                        test "$(cat "$LF/rc")" = 0
ok "(q1) 不得是 FAILED"                                hasnt 'FAILED:' "$O"
# (q2) 獨立的 error 事件帶額度訊息 → 同上(這條路徑先前被 FAILED 分支預先攔掉,是死碼)
O="$(LF_FAIL='{"type":"error","message":"You'\''ve hit your usage limit. Upgrade to Pro"}' lf_run)"
ok "(q2) error 事件帶額度訊息 → RATE_LIMITED"          has 'RATE_LIMITED:' "$O"
ok "(q2) RATE_LIMITED 離開碼 0"                        test "$(cat "$LF/rc")" = 0
# (q3) 一般失敗(不是額度) → 仍是 FAILED exit 1
O="$(LF_FAIL='{"type":"error","message":"boom"}' lf_run)"
ok "(q3) 一般 error 事件 → FAILED"                     has 'FAILED: codex 有輸出但 -o 檔是空的' "$O"
ok "(q3) FAILED 離開碼 1"                              test "$(cat "$LF/rc")" = 1
ok "(q3) 不得是 RATE_LIMITED"                          hasnt 'RATE_LIMITED:' "$O"
ok "(q3) FAILED 的 stderr 末段帶 error 事件"           has 'boom' "$O"
# (q4) 只併 error／turn.failed 事件行,不併整份 JSONL: agent_message 引用額度字樣 + 一般失敗 → 仍是 FAILED
{ lf_item "PROBE-OK" 0 completed
  echo '{"type":"item.completed","item":{"id":"item_9","type":"agent_message","text":"You'\''ve hit your usage limit. Upgrade to Pro"}}'; } | lf_events
O="$(LF_FAIL='{"type":"turn.failed","error":{"message":"boom"}}' lf_run)"
ok "(q4) agent_message 引用額度字樣 → 不被當成額度被擋"  has 'FAILED: codex 有輸出但 -o 檔是空的' "$O"
ok "(q4) 不得是 RATE_LIMITED"                          hasnt 'RATE_LIMITED:' "$O"
# (q5) 輸入過長不是額度問題 → FAILED(不得被新的放行路徑吞成 RATE_LIMITED)
lf_item "PROBE-OK" 0 completed | lf_events
O="$(LF_FAIL='{"type":"error","message":"Input exceeds the maximum length of 1048576 characters."}' lf_run)"
ok "(q5) 輸入過長 → FAILED"                            has 'FAILED: codex 有輸出但 -o 檔是空的' "$O"
ok "(q5) 輸入過長不得是 RATE_LIMITED"                  hasnt 'RATE_LIMITED:' "$O"

# (d) shell 全部啟動失敗時不更新去重快照(2026-10-14 codex 收尾抓到): 這一輪沒有任何查證,若照樣記下
# 「這份內容審過了」,排除故障後以相同內容重跑會被「內容與上一輪完全相同」的去重 SKIP 擋下,永遠沒機會重新查證。
# 部分失敗仍有指令真的起來,維持原行為(照常記)。每組用自己的 ledger 目錄(LF_STATE)連續跑兩次相同內容。
lf_skipped() { printf '%s\n' "$1" | grep -q 'SKIP: 送出內容與上一輪'; }
lf_not_skipped() { ! lf_skipped "$1"; }
lf_state() { mktemp -d "$LF/st.XXXXXX"; }
# (d3) 對照組: shell 正常 → 連跑兩次,第二次被去重 SKIP(證明這個 harness 裡去重確實會觸發,否則 (d1) 恆真)
D3="$(lf_state)"; lf_item "PROBE-OK" 0 completed | lf_events
O1="$(LF_STATE="$D3" lf_run)"; O2="$(LF_STATE="$D3" lf_run)"
ok "(d3) 對照: 正常第一次 → 完成"                      lf_ran_unmarked "$O1"
ok "(d3) 對照: 正常第二次相同內容 → 去重 SKIP"         lf_skipped "$O2"
# (d1) 全失敗: 第一次印「不更新去重快照」且沒有寫下快照;第二次(相同內容)不得 SKIP,必須重新送審
D1="$(lf_state)"; lf_item "$LF_ERR" -1 failed | lf_events
O1="$(LF_STATE="$D1" lf_run)"; O2="$(LF_STATE="$D1" lf_run)"
ok "(d1) 全失敗 → 警示塊印出不更新去重快照"            has '本輪不更新去重快照' "$O1"
ok "(d1) 全失敗 → 沒有寫下 payload 快照"               test "$(ls "$D1"/*.payload 2>/dev/null | wc -l)" -eq 0
ok "(d1) 全失敗 → 沒有寫下 state"                      test "$(ls "$D1"/*.state 2>/dev/null | wc -l)" -eq 0
ok "(d1) 相同內容重跑 → 不得 SKIP"                     lf_not_skipped "$O2"
ok "(d1) 相同內容重跑 → 重新送審(完成行仍標警示)"      lf_marked "$O2"
# (d2) 部分失敗維持原行為: 照常記,相同內容第二次被 SKIP;警示塊不印「不更新去重快照」
D2="$(lf_state)"; { lf_item "$LF_ERR" -1 failed; lf_item "PROBE-OK" 0 completed; } | lf_events
O1="$(LF_STATE="$D2" lf_run)"; O2="$(LF_STATE="$D2" lf_run)"
ok "(d2) 部分失敗 → 不印「不更新去重快照」"            hasnt '本輪不更新去重快照' "$O1"
ok "(d2) 部分失敗 → 相同內容第二次照舊被 SKIP"         lf_skipped "$O2"
# (d4) 全失敗之後故障排除(同一份內容): 第二次正常完成而不是 SKIP;第三次才被 SKIP
D4="$(lf_state)"; lf_item "$LF_ERR" -1 failed | lf_events; O1="$(LF_STATE="$D4" lf_run)"
lf_item "PROBE-OK" 0 completed | lf_events; O2="$(LF_STATE="$D4" lf_run)"; O3="$(LF_STATE="$D4" lf_run)"
ok "(d4) 全失敗後故障排除 → 同內容正常完成(未被 SKIP)"  lf_clean "$O2"
ok "(d4) 正常完成之後才開始去重 → 第三次 SKIP"          lf_skipped "$O3"
rm -rf "$LF"
# === LAUNCHFAIL-END ===

# --- --hint-file 送進 prompt 的內容(444 C) ---
# 在自己的 repo 裡跑: 路徑存在與否以工作根為準。
HR="$STUB/hintrepo"; mkdir -p "$HR/src"; echo x > "$HR/src/a.go"; ( cd "$HR" && git init -q . )
printf 'spec\n' > "$HR/spec.md"
mk_stub 'printf "%s\n" "$@" > "'"$STUB"'/args_hint.txt"; cat > "'"$STUB"'/stdin_hint.txt"; printf "%s\n" "無重大補充" "收斂問句:無"'
hrun() { ( cd "$HR" && PATH="$STUB:$PATH" CODEX_REVIEW_STATE="$1" CODEX_REVIEW_LOG="$STUB/uh.tsv" \
             bash "$SCRIPT" --doc "$HR/spec.md" --kind spec --severity required "${@:2}" 2>&1 ); }
printf 'file: src/a.go\nfile: src/gone.go\nsymbol: Run\nfocus: security\n' > "$STUB/hint.txt"
HO="$(hrun "$STUB/hs1" --hint-file "$STUB/hint.txt")"; HA="$(cat "$STUB/args_hint.txt")"
ok "hint: 有定位資訊區塊與免責"      has "不限縮你的審查範圍" "$HA"
ok "hint: 存在的路徑送進 prompt"     has "file: src/a.go" "$HA"
ok "hint: symbol／focus 送進 prompt" has "symbol: Run" "$HA"
ok "hint: 不存在的路徑不送"          hasnt "src/gone.go" "$HA"
ok "hint: 不存在的路徑有講明"        has "略過: file: src/gone.go" "$HO"
ok "hint: 狀態行標出條數"            has "hint=3條" "$HO"
# 目錄提示等於引 codex 把整個目錄讀過一遍(裡面可能有 .env),而機密檔名檢查只看得到最後一段名稱。
# skip 是「不用讀」,照常收目錄。
mkdir -p "$HR/config"; echo 'K=v' > "$HR/config/.env"
for k in file test schema; do
  printf '%s: config\n' "$k" > "$STUB/hint-dir.txt"; rm -f "$STUB/args_hint.txt"
  DO="$(hrun "$STUB/hs-dir-$k" --hint-file "$STUB/hint-dir.txt")"; rcd=$?
  ok "hint: $k 指向目錄 → exit 2"        test "$rcd" -eq 2
  ok "hint: $k 指向目錄 → 沒叫到 codex"  test ! -e "$STUB/args_hint.txt"
done
printf 'skip: config\n' > "$STUB/hint-dir.txt"
DO="$(hrun "$STUB/hs-dir-skip" --hint-file "$STUB/hint-dir.txt")"
ok "hint: skip 收目錄"                 has "hint=1條" "$DO"
ok "hint: stdin payload 不含提示"    hasnt "定位資訊" "$(cat "$STUB/stdin_hint.txt")"
ok "hint: 收斂問句指示仍在最後"      test "$(grep -n '定位資訊' "$STUB/args_hint.txt" | head -1 | cut -d: -f1)" -lt "$(grep -n '收斂問句:<' "$STUB/args_hint.txt" | tail -1 | cut -d: -f1)"
# 去重只看 payload: 只換提示、內容沒變 → 仍 SKIP(重問用 CODEX_REVIEW_FORCE=1)
printf 'focus: tests\n' > "$STUB/hint2.txt"
ok "hint: 只換提示仍去重 SKIP"       has "SKIP: 送出內容與上一輪" "$(hrun "$STUB/hs1" --hint-file "$STUB/hint2.txt")"
HO="$(hrun "$STUB/hs2")"
ok "hint: 對照組 沒帶旗標就沒有區塊" hasnt "定位資訊" "$(cat "$STUB/args_hint.txt")"
# resume 輪不重送 prompt 本體: 提示新增/改變時必須退 fresh
printf 'spec v2\n' >> "$HR/spec.md"
HO="$(CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 hrun "$STUB/hs2" --hint-file "$STUB/hint.txt")"
ok "hint: 提示改變 → resume 退 fresh" has "定位提示與上一輪不同" "$HO"
printf 'spec v3\n' >> "$HR/spec.md"
HO="$(CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 hrun "$STUB/hs2" --hint-file "$STUB/hint.txt")"
ok "hint: 對照組 提示相同 → 不因提示退 fresh" hasnt "定位提示與上一輪不同" "$HO"

# --- --hint-file 的連結繞過與錯誤訊息(Codex r1) ---
# 名稱看起來無害的連結可以指向 .env 或工作根外;-e／-d 會跟隨連結,名稱檢查只看得到字面路徑。
mk_dirlink() { # $1=目標目錄 $2=連結路徑 → 0=建出 -L 認得的連結(Windows 沒有 symlink 權限時用 junction)
  MSYS=winsymlinks:nativestrict ln -s "$1" "$2" 2>/dev/null
  [ -L "$2" ] && return 0
  command -v cygpath >/dev/null 2>&1 && cmd //c mklink //J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null 2>&1
  [ -L "$2" ]
}
mk_filelink() { MSYS=winsymlinks:nativestrict ln -s "$1" "$2" 2>/dev/null; [ -L "$2" ]; }
reject_hint() { # $1=案例名 $2=提示行 $3=不得出現在輸出裡的字串(空=不驗)
  printf '%s\n' "$2" > "$STUB/hint-bad.txt"; rm -f "$STUB/args_hint.txt"
  local out rc
  out="$(hrun "$STUB/hs-bad-$pass-$fail" --hint-file "$STUB/hint-bad.txt")"; rc=$?
  ok "hint: $1 → exit 2"        test "$rc" -eq 2
  ok "hint: $1 → 沒叫到 codex"  test ! -e "$STUB/args_hint.txt"
  [ -z "$3" ] || ok "hint: $1 → 輸出不含原值" hasnt "$3" "$out"
}
mkdir -p "$STUB/outside"; echo 'K=v' > "$STUB/outside/plain.txt"
if mk_dirlink "$STUB/outside" "$HR/ext"; then
  reject_hint "父目錄連到工作根外" 'file: ext/plain.txt' ''
  reject_hint "路徑本身是目錄連結" 'test: ext' ''
else
  echo "SKIP: 這台建不出目錄連結,hint 父目錄越界案例未跑"
fi
if mk_filelink ../config/.env "$HR/src/notes.txt"; then
  reject_hint "檔案連結指向根內機密檔" 'file: src/notes.txt' ''
  mk_filelink "$STUB/outside/plain.txt" "$HR/src/out.go"
  reject_hint "檔案連結指向工作根外"   'schema: src/out.go' ''
  mk_filelink "$STUB/outside/nope"     "$HR/src/dangling.go"
  reject_hint "懸空連結"               'file: src/dangling.go' ''
else
  echo "SKIP: 這台建不出檔案符號連結,hint 檔案連結案例未跑"
fi
# 對照: 工作根內、經一般子目錄的一般檔案照常放行
printf 'file: src/a.go\n' > "$STUB/hint-ok.txt"
ok "hint: 對照組 一般檔案照常放行" has "hint=1條" "$(hrun "$STUB/hs-ok-link" --hint-file "$STUB/hint-ok.txt")"
# 錯誤訊息只報行號／欄位／原因: 呼叫端誤貼憑證時,stderr 常被收進 log(安全鐵律 2)
mkdir -p "$HR/LEAKMARKdir"
reject_hint "自由文字不回印"   'LEAKMARK1 自由文字'          'LEAKMARK1'
reject_hint "帶空白路徑不回印" 'file: a LEAKMARK2'           'LEAKMARK2'
reject_hint "機密路徑不回印"   'file: LEAKMARK3/.env'        'LEAKMARK3'
reject_hint "symbol 不回印"    'symbol: LEAKMARK4 x'         'LEAKMARK4'
reject_hint "focus 不回印"     'focus: LEAKMARK5'            'LEAKMARK5'
reject_hint "未知欄位不回印"   'leakmarksix: v'              'leakmarksix'
reject_hint "目錄路徑不回印"   'file: LEAKMARKdir'           'LEAKMARKdir'
printf '# 註解\n\nfocus: nope\n' > "$STUB/hint-bad.txt"
ok "hint: 錯誤訊息帶實際行號" has "第 3 行" "$(hrun "$STUB/hs-lineno" --hint-file "$STUB/hint-bad.txt")"

# --- state 與快照必須同一輪(Codex r1) ---
# 同一條線並行送審時,兩個檔各自原子替換但可交錯: state 是 A 的、快照是 B 的。模擬法: 把另一個帳本
# 算出的 B 快照蓋到 A 上。對不上 → 當作沒有上一輪快照(不 SKIP、不 resume)。
mk_stub 'printf "%s\n" "session id: 11111111-1111-1111-1111-111111111111" >&2; cat >/dev/null; printf "%s\n" "無重大補充" "收斂問句:無"'
il_doc() { { seq 1 200; printf '%s\n' "$1"; } > "$HR/spec.md"; }
il_doc v1; hrun "$STUB/il-a" >/dev/null; hrun "$STUB/il-r" >/dev/null; hrun "$STUB/il-c" >/dev/null
il_doc v2; hrun "$STUB/il-b" >/dev/null
cp "$STUB"/il-b/*.payload "$STUB"/il-a/
IL="$(hrun "$STUB/il-a")"
ok "快照錯配: 快照恰等於本輪內容也不 SKIP"  hasnt "SKIP: 送出內容與上一輪" "$IL"
ok "快照錯配: 照常送審"                      has "完成(" "$IL"
ok "快照錯配: 輪數照舊累計"                  has "round=2" "$IL"
ok "快照錯配: 明講原因"                      has "快照與 state 不是同一輪" "$IL"
cp "$STUB"/il-b/*.payload "$STUB"/il-r/
il_doc v3
IL="$(CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 hrun "$STUB/il-r")"
ok "快照錯配: 不 resume"                     hasnt "resume(11111111)" "$IL"
ok "快照錯配: 走 fresh"                      has "fresh round=2" "$IL"
IL="$(CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 hrun "$STUB/il-c")"
ok "快照錯配: 對照組 配對一致照常 resume"    has "resume(11111111)" "$IL"

# --- 上一輪副本的暫存檔建不出來 → 直接失敗,不退回可預測路徑(Codex r2) ---
# 共享暫存目錄裡,別人可以先建好 codex-prev-<pid>.txt 並保留寬權限,cp 進去就把完整上一輪 payload 交出去。
# doc 模式帳本段的 mktemp 依序是: 第 1 次=state 副本、第 2 次=快照副本(要有上一輪)。cp 間諜記下每個寫入目的地。
MK="$STUB/mkfail"; mkdir -p "$MK"
printf '%s\n' '#!/bin/sh' 'n=$(( $(cat "$MK_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$MK_COUNT"' \
  '[ "$n" -ne "$MK_FAIL_AT" ] || exit 1' \
  '[ "$n" -ne "${MK_BAD_AT:-0}" ] || { echo /nonexistent-eng-flow/x; exit 0; }' \
  "exec \"$(command -v mktemp)\" \"\$@\"" > "$MK/mktemp"
printf '%s\n' '#!/bin/sh' 'echo "$@" >> "$CP_LOG"' "exec \"$(command -v cp)\" \"\$@\"" > "$MK/cp"
chmod +x "$MK/mktemp" "$MK/cp"
mk_stub ': > "'"$STUB"'/mk_called"; cat >/dev/null; printf "%s\n" "無重大補充" "收斂問句:無"'
mkrun() { # $1=第幾次 mktemp 失敗(0=不失敗) $2=ledger 目錄
  rm -f "$MK/count" "$MK/cp.log" "$STUB/mk_called"; rm -rf "$MK/tmp"; mkdir -p "$MK/tmp"
  PATH="$MK:$PATH" TMPDIR="$MK/tmp" MK_COUNT="$MK/count" MK_FAIL_AT="$1" CP_LOG="$MK/cp.log" hrun "$2"
}
# 每一案各用自己的帳本(先跑過 m1),互不被別案留下的快照去重
il_doc m1; for at in 0 1 2; do hrun "$STUB/mk-ledger-$at" >/dev/null; done
il_doc m2
for at in 1 2; do
  MKO="$(mkrun "$at" "$STUB/mk-ledger-$at")"; mkrc=$?
  ok "mktemp 第 $at 次失敗: exit 1"              test "$mkrc" -eq 1
  ok "mktemp 第 $at 次失敗: 明講沒有複查"        has "FAILED: 無法建立暫存檔" "$MKO"
  ok "mktemp 第 $at 次失敗: 沒叫到 codex"        test ! -e "$STUB/mk_called"
  ok "mktemp 第 $at 次失敗: 不寫可預測的路徑"    hasnt 'codex-\(state\|prev\)-' "$(cat "$MK/cp.log" 2>/dev/null)"
  ok "mktemp 第 $at 次失敗: 不留暫存檔"          test -z "$(ls -A "$MK/tmp")"
done
MKO="$(mkrun 0 "$STUB/mk-ledger-0")"
ok "mktemp 對照組: 照常完成"                     has "完成(" "$MKO"
ok "mktemp 對照組: cp 間諜看得到快照複製"        has '[.]payload' "$(cat "$MK/cp.log" 2>/dev/null)"

# --- 其餘暫存檔同樣不退回可預測路徑(DIFF_ERR、PAY_TMP、codex 的四個輸出檔) ---
# 舊退路的檔名是 codex-<段>-<腳本 PID>.txt。`exec` 保留 PID,所以腳本起跑前就能用同一個 PID 預埋哨兵檔
# (扮演「別人先建好同名檔」);舊退路會把它截斷、覆寫或刪掉。
PLANT='for n in diff-err pay err rc json last; do echo sentinel > "$TMPDIR/codex-$n-$$.txt"; done; exec bash "$@"'
mkplant() { # $1=第幾次 mktemp 失敗(0=不失敗) $2=ledger 目錄 $3..=腳本參數
  rm -f "$MK/count" "$MK/cp.log" "$STUB/mk_called"; rm -rf "$MK/tmp"; mkdir -p "$MK/tmp"
  ( cd "$MKCWD" && PATH="$MK:$STUB:$PATH" TMPDIR="$MK/tmp" MK_COUNT="$MK/count" MK_FAIL_AT="$1" CP_LOG="$MK/cp.log" \
      CODEX_REVIEW_STATE="$2" CODEX_REVIEW_LOG="$STUB/uh.tsv" bash -c "$PLANT" _ "$SCRIPT" "${@:3}" 2>&1 )
}
planted_only() { # TMPDIR 裡只剩 6 個哨兵且內容原封不動(沒被寫、沒被刪,也沒有殘留的暫存檔)
  local f n=0
  for f in "$MK/tmp"/*; do
    case "${f##*/}" in codex-*.txt) ;; *) return 1 ;; esac
    [ "$(cat "$f")" = sentinel ] || return 1
    n=$((n + 1))
  done
  [ "$n" -eq 6 ]
}
mkfail_case() { # $1=標籤 $2=第幾次失敗;$MKO/$mkrc 由呼叫端先取好
  ok "$1: exit 1"                       test "$mkrc" -eq 1
  ok "$1: 明講沒有複查"                 has "FAILED: 無法建立暫存檔" "$MKO"
  ok "$1: 沒叫到 codex"                 test ! -e "$STUB/mk_called"
  ok "$1: 失敗點就是指定的那一次"       test "$(cat "$MK/count" 2>/dev/null)" = "$2"
  ok "$1: 不碰可預測路徑、不留暫存檔"   planted_only
}
# diff 模式的第 1 次 mktemp 是 DIFF_ERR(git diff 的 stderr 暫存)
HRM="$STUB/mkrepo"; mkdir -p "$HRM"
( cd "$HRM" && git init -q . && echo a > f.txt && git add f.txt \
  && git -c user.name=t -c user.email=t@example.invalid commit -qm base && echo b > f.txt )
MKCWD="$HRM"
MKO="$(mkplant 1 "$STUB/mk-diff" --severity required --base HEAD)"; mkrc=$?
mkfail_case "mktemp 失敗(diff 錯誤暫存)" 1
MKO="$(mkplant 0 "$STUB/mk-diff0" --severity required --base HEAD)"
ok "mktemp 哨兵對照組(diff): 照常完成"     has "完成(" "$MKO"
ok "mktemp 哨兵對照組(diff): 哨兵原封不動" planted_only
# doc 模式有上一輪時: 第 3 次=本輪 payload、第 4～7 次=codex 的 stderr／rc／JSON／回覆
il_doc m3; for at in 0 3 4 5 6 7 wr; do hrun "$STUB/mk-out-$at" >/dev/null; done
il_doc m4
MKCWD="$HR"   # 要與 hrun 同一個工作根,否則是另一條複查線、走不到 payload 暫存那一步
for at in 3 4 5 6 7; do
  MKO="$(mkplant "$at" "$STUB/mk-out-$at" --doc "$HR/spec.md" --kind spec --severity required)"; mkrc=$?
  mkfail_case "mktemp 第 $at 次失敗(payload／輸出暫存)" "$at"
done
MKO="$(mkplant 0 "$STUB/mk-out-0" --doc "$HR/spec.md" --kind spec --severity required)"
ok "mktemp 哨兵對照組(doc): 照常完成"      has "完成(" "$MKO"
ok "mktemp 哨兵對照組(doc): 哨兵原封不動"  planted_only
# payload 暫存檔建得出來但寫不進去(磁碟／配額滿): 不完整的檔不可拿去去重比對。第 3 次 mktemp 回一個寫不進去的路徑。
MKO="$(MK_BAD_AT=3 mkplant 0 "$STUB/mk-out-wr" --doc "$HR/spec.md" --kind spec --severity required)"; mkrc=$?
mkfail_case "payload 暫存寫入失敗" 3

# --- prompt 政策版本(2026-08-31,codex 複查抓到) ---
# 命題: resume 沿用舊 session 的對話歷史,而 resume 輪的 prompt 只說「規則同先前輪次」。
# 若那個 session 建立於舊版 access_note,新加的讀取範圍限制在該輪【等於不存在】,且外表
# 完全看不出來——省 token 不值得換掉這個,版本不符必須退 fresh。
mk_doc7 v5; : > "$ARGV"
run7 CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999 >/dev/null   # 先建立一個本版政策的 session
mk_doc7 v6
for f in "$LG7"/*.state; do   # 竄改成舊政策,模擬跨版本的 session。
  # 不用 sed -i,理由同 :326(BSD sed 需要備份後綴,在 macOS 直接報錯)。這裡更麻煩的是後果:
  # 腳本沒開 set -e,sed 失敗後 state 仍是現行版本,下面三條會實際走 resume 而失敗——
  # 紅的地方會指向 policy gate,但真正壞的是這一行,診斷會被帶往完全錯誤的方向。
  # 用【上一版】的版本號(5)而不是任意舊值: access_note 改了內容卻忘了 +1 時這三條會紅。
  { echo "prompt_policy=5"; grep -v '^prompt_policy=' "$f"; } > "$f.tmp" && mv "$f.tmp" "$f"
done
O_P="$(run7 CODEX_REVIEW_RESUME=1 CODEX_RESUME_TTL=9999)"
ok "policy: 版本不符要明講"       has "prompt 政策 v5" "$O_P"
ok "policy: 版本不符退 fresh"     has "fresh round=" "$O_P"
ok "policy: 版本不符不走 resume"  hasnt "resume(" "$O_P"

# --- 讀取範圍限制確實進入 prompt(而不是只寫在腳本註解裡) ---
# 【自己跑一輪確定的 fresh】,不可沿用上面那輪的 ARGV: 那樣就變成靠「上一個測試恰好走了
# fresh」才通過——實測過,把 policy 檢查停掉之後這三條會跟著紅,而它們根本不該對 policy
# 邏輯敏感。測試之間的隱性耦合會讓失敗指向錯的地方。
mk_doc7 v7; : > "$ARGV"
run7 IGNORE=1 >/dev/null
ok "範圍: prompt 有角色定位"      has "第二意見,不是分析者" "$(cat "$ARGV")"
ok "範圍: prompt 有負面清單"      has "session/rollout 記錄" "$(cat "$ARGV")"
# lockfile 的例外必須在場: 腳本的 CODEX_REVIEW_EXCLUDE 刻意【不】排除 lockfile(供應鏈完整性),
# 所以待審 diff 裡的 lockfile 變更會被送進去。若讀取範圍無條件寫「不要讀 lockfile」,
# prompt 就與 payload 自相矛盾——這正是本輪 codex 抓到的 Required。
ok "範圍: lockfile 例外在場"      has "必須照常審" "$(cat "$ARGV")"


# --- C1 回歸(2026-08-24 review 抓到的 Critical) ---
# 「上一輪有、本輪已還原」的檔案不會出現在本輪 diff 裡,所以 per-file delta 為空。
# 舊版拿 delta 是否為空當去重判準,於是把「照 codex 建議還原後再問一次」誤判成
# 「與上一輪完全相同」並 exit 0 —— 那正是最需要複查的一輪。去重必須直接比內容。
C1R="$STUB2/c1repo"; mkdir -p "$C1R"
( cd "$C1R" && git init -q . && git config user.email t@t.t && git config user.name t   && echo base > a.txt && echo base > b.txt && git add -A && git commit -qm i && git branch -M main ) >/dev/null 2>&1
mk_stub_json "cccccccc-0000-0000-0000-000000000000" 100 50 10 0
c1run() { ( cd "$C1R" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lgc1"             CODEX_REVIEW_LOG="$STUB2/uc1.tsv" bash "$SCRIPT" --severity required --base main 2>&1 ); }
( cd "$C1R" && echo changed > a.txt && echo changed > b.txt )
C1_1="$(c1run)"
( cd "$C1R" && echo base > b.txt )          # 還原 b.txt,a.txt 的變更還在
C1_2="$(c1run)"
( cd "$C1R" && : )                          # 什麼都不改
C1_3="$(c1run)"
ok "C1: 首輪正常送出"                 has "round=1" "$C1_1"
ok "C1: 還原某檔後仍須複查"           has "round=2" "$C1_2"
ok "C1: 還原某檔不得誤判為相同"       hasnt "完全相同" "$C1_2"
ok "C1: 真正沒改動才 SKIP"            has "SKIP: 送出內容與上一輪" "$C1_3"

# --- 工作根固定(2026-08-31,codex 第二輪複查指出缺測) ---
# 命題: 從 repo【子目錄】呼叫時,codex 的工作根必須被釘在 repo 根,而且 prompt 裡宣告的
# 路徑要與實際傳出去的一致。兩者都要驗——只驗其中一個,另一邊漂掉時測試照樣綠。
# 為什麼值得一條回歸: 症狀是「plan 的 `Spec:` 相對路徑落在子目錄」,而 prompt 還宣告工作根是
# repo 根;這種宣告與事實不符的狀態,只有真的花額度跑一次 codex 才看得出來,靜態上完全正常。
# `codex exec resume` 沒有 --cd 旗標(實測 0.148.0),所以腳本另外實際 cd 一次涵蓋它。
C1TOP="$( cd "$C1R" && git rev-parse --show-toplevel )"
mkdir -p "$C1R/sub"; : > "$ARGV"
CD_OUT="$( cd "$C1R/sub" && PATH="$STUB2:$PATH" CODEX_REVIEW_STATE="$STUB2/lgcd" \
           CODEX_REVIEW_LOG="$STUB2/ucd.tsv" bash "$SCRIPT" --severity required --base main 2>&1 )"
ok "cwd: 子目錄呼叫仍完成"        has "完成(" "$CD_OUT"
ok "cwd: fresh 分支帶 --cd"       has "^--cd$" "$(cat "$ARGV")"
ok "cwd: --cd 的值是 repo 根"     test "$(awk '/^--cd$/{getline; print; exit}' "$ARGV")" = "$C1TOP"
# 這一條【直接比對兩個值】,不是各自比對常數: 兩邊同時漂到別的路徑時,分別斷言會雙雙通過而
# 這條會紅——「宣告與事實不符」本來就是兩者之間的關係,不是任一方的絕對值。
# 抓法隨 access_note 的版式走(2026-09-07: 路徑從句中移到獨立一行,前面兩個空格縮排),
# 但斷言不變——比對的仍是「宣告」與「實傳」兩個值是否相等。
ok "cwd: prompt 宣告 == --cd 實傳" test \
  "$(awk '/工作根是:/{getline; gsub(/^[[:space:]]+/,""); gsub(/[[:space:]]+$/,""); print; exit}' "$ARGV")" \
  = "$(awk '/^--cd$/{getline; print; exit}' "$ARGV")"

rm -rf "$STUB2"

# --- 舊模型退路(2026-09-23 新增) ---
# 只剩執行期退回: 伺服器以「模型不可用」拒絕主模型時改用退路一次。client 版本前置檢查已於
# 2026-10-08 移除(環境一律保持最新版)。負控組的重點: 一般錯誤【不可】觸發退回(否則真失敗
# 會被舊模型掩蓋成成功)。
# 模型名一律從腳本讀出來斷言——映射表改了測試不必跟著改,也不會因為寫死舊值而恆綠;
# 裁定值另外用字面值鎖一次(只用 map 讀預期值的話,常數被改錯測試照樣綠)。
map() { sed -n "s/.*\(^\|; *\)$1=\"\([^\"]*\)\".*/\2/p" "$SCRIPT" | head -1; }
DOC_NEW="$(map DOC_MODEL)";   DOC_OLD="$(map DOC_LEGACY_MODEL)"
HARD_NEW="$(map HARD_MODEL)"; HARD_OLD="$(map HARD_LEGACY_MODEL)"
ok "退路: 映射表讀得到(否則以下斷言全部沒意義)" test -n "$DOC_NEW" -a -n "$DOC_OLD" -a -n "$HARD_NEW" -a -n "$HARD_OLD"
ok "裁定值(2026-12-04): doc 預設 gpt-6.2-sol"    test "$DOC_NEW" = "gpt-6.2-sol"
ok "裁定值: doc 退路 gpt-6.1-sol"                test "$DOC_OLD" = "gpt-6.1-sol"
ok "裁定值: --hard 用 gpt-6-astra"               test "$HARD_NEW" = "gpt-6-astra"
ok "裁定值: --hard 退路是預設的 sol"             test "$HARD_OLD" = "gpt-6.2-sol"
# 除了 HARD_MODEL 之外,任何模型常數都不得是 astra(不留下會自動選 astra 的路徑)
ok "靜態: 只有 HARD_MODEL 可以指向 astra"        test "$(grep -v '^[[:space:]]*#' "$SCRIPT" | grep -oE '[A-Z_]+="gpt-[0-9.]+-astra"')" = 'HARD_MODEL="gpt-6-astra"'

FB="$(tmpd)"; need_tmp "$FB" FB
cat > "$FB/codex" <<'STUBEOF'
#!/usr/bin/env bash
case "$1" in
  login) exit 0 ;;
  --version) [ -n "$FB_VER" ] && echo "codex-cli $FB_VER"; exit 0 ;;
  exec)
    m=""; e=""
    for a in "$@"; do case "$a" in model=*) m="${a#model=}" ;; model_reasoning_effort=*) e="${a#model_reasoning_effort=}" ;; esac; done
    echo "$m" >> "$FB_LOG"
    echo "$m/$e" >> "$FB_LOG.eff"   # 實際送出的模型/effort(不只看完成訊息的自述)
    case "$FB_MODE" in
      # 只拒絕呼叫端指名的那一個模型: 同一個模型在某檔是新模型、在另一檔是退路
      # (2026-10-27～28 間 gpt-6.1-terra 曾同時是主模型與退路),glob 表達不了。
      reject-new) if [ "$m" = "$FB_REJECT" ]; then
        echo '{"type":"error","status":400,"error":{"message":"The model is not supported when using Codex with a ChatGPT account."}}' >&2
        exit 1; fi ;;
      # 2026-10-27 實際收到的形狀(gpt-6.1-terra 發布隔天): --json 事件流裡的 error + turn.failed
      capacity) if [ "$m" = "$FB_REJECT" ]; then
        echo '{"type":"error","message":"Selected model is at capacity. Please try a different model."}'
        echo '{"type":"turn.failed","error":{"message":"Selected model is at capacity. Please try a different model."}}'
        exit 1; fi ;;
      reject-all) echo 'ERROR: The model is not supported when using Codex with a ChatGPT account.' >&2; exit 1 ;;
      generic)    echo 'ERROR: stream disconnected before completion' >&2; exit 1 ;;
    esac
    printf '%s\n' "無重大補充" "收斂問句:無"; exit 0 ;;
esac
exit 0
STUBEOF
chmod +x "$FB/codex"
FB_N=0
fb_run() { # $1=severity $2=版本(空=讀不出) $3=模式 [$4=kind,預設 spec] → 設 FB_OUT/FB_RC/FB_CALLS/FB_SENT
           # reject-new 模式要拒絕的模型由呼叫端以 FB_REJECT=<模型> fb_run ... 指名;FB_HARD=--hard 帶旗標
  FB_N=$((FB_N+1)); : > "$FB/log$FB_N"; : > "$FB/log$FB_N.eff"
  FB_OUT="$(PATH="$FB:$PATH" FB_VER="$2" FB_MODE="$3" FB_LOG="$FB/log$FB_N" FB_REJECT="${FB_REJECT:-}" \
    CODEX_REVIEW_STATE="$FB/state$FB_N" CODEX_REVIEW_LOG="$FB/usage.tsv" \
    bash "$SCRIPT" --doc "$STUB_DOC" --kind "${4:-spec}" --severity "$1" ${FB_HARD:-} 2>&1)"; FB_RC=$?
  FB_CALLS="$(tr '\n' ' ' < "$FB/log$FB_N" | sed 's/ $//')"
  FB_SENT="$(tr '\n' ' ' < "$FB/log$FB_N.eff" | sed 's/ $//')"
}

# 2026-10-08 起不做 client 版本前置判斷: 即使 --version 回報很舊的版本,也只送主模型、不降級
# (版本過舊時由伺服器拒絕、走執行期退回)。有人把前置降級加回來,這一組會轉紅。
fb_run required 0.150.0 ok
ok "不做版本前置: 舊版號也只送主模型"           test "$FB_CALLS" = "$DOC_NEW"
ok "不做版本前置: 不得出現改用舊模型"           hasnt "改用舊模型" "$FB_OUT"

FB_REJECT="$DOC_NEW" fb_run required 0.160.0 reject-new
ok "退路/執行期: 新模型被拒 → rc 0"             test "$FB_RC" -eq 0
ok "退路/執行期: 先問新模型再問舊模型"          test "$FB_CALLS" = "$DOC_NEW $DOC_OLD"
ok "退路/執行期: 有印出伺服器不接受的注意"       has "伺服器不接受 $DOC_NEW" "$FB_OUT"
ok "退路/執行期: 完成行標出已退回"             has "已退回舊模型" "$FB_OUT"
ok "退路/執行期: 退路 effort 是 medium"         has "模型=$DOC_OLD/medium" "$FB_OUT"

FB_REJECT="$DOC_NEW" fb_run required 0.160.0 capacity
ok "退路/容量已滿: rc 0"                        test "$FB_RC" -eq 0
ok "退路/容量已滿: 先問新模型再問退路"          test "$FB_CALLS" = "$DOC_NEW $DOC_OLD"
ok "退路/容量已滿: 完成行標出已退回"            has "已退回舊模型" "$FB_OUT"
ok "退路/容量已滿: 不得被當成額度用盡"          hasnt "RATE_LIMITED" "$FB_OUT"

fb_run required 0.160.0 reject-all
ok "退路/兩個都被拒: FAILED(rc 1)"              test "$FB_RC" -eq 1
ok "退路/兩個都被拒: 只退一次,不無限重試"        test "$FB_CALLS" = "$DOC_NEW $DOC_OLD"
ok "退路/兩個都被拒: 指出舊模型可能也已退役"      has "都被伺服器拒絕" "$FB_OUT"
# 不做版本判斷後,client 意外落後也是這個症狀;訊息要先叫人確認升級,不能只叫人改映射表
ok "退路/兩個都被拒: 提示先確認 codex CLI 最新"   has "codex CLI 意外落後" "$FB_OUT"

# 負控組 1: 一般錯誤不可觸發退回——否則「複查沒發生」會被偽裝成「用舊模型複查過了」
fb_run required 0.160.0 generic
ok "退路/負控(一般錯誤): 仍是 FAILED"            test "$FB_RC" -eq 1
ok "退路/負控(一般錯誤): 只問一次、不退回"        test "$FB_CALLS" = "$DOC_NEW"
ok "退路/負控(一般錯誤): 不得出現改用舊模型"      hasnt "改用舊模型" "$FB_OUT"

fb_run required 0.160.0 ok
ok "退路/正常: 模型可用 → 只用新模型"           test "$FB_CALLS" = "$DOC_NEW"
ok "退路/正常: 完成行不得標退回"                 hasnt "已退回舊模型" "$FB_OUT"

# --- doc 模式預設(2026-12-04 擁有者裁定): spec 與 plan、任何嚴重度都是 gpt-6.2-sol/medium ---
for kind in spec plan; do
  for sev in critical required optional nit fyi "" bogus; do
    fb_run "$sev" 0.160.0 ok "$kind"
    ok "doc/$kind/${sev:-未指定}: 實際送出 gpt-6.2-sol/medium、只問一次" test "$FB_SENT" = "gpt-6.2-sol/medium"
  done
done
fb_run "" 0.160.0 ok plan
ok "doc/未指定: 照樣警告呼叫端補傳"        has "未傳 --severity" "$FB_OUT"
ok "doc/未指定: 警告印出 doc 的 fallback"  has "fallback gpt-6.2-sol/medium" "$FB_OUT"
fb_run bogus 0.160.0 ok plan
ok "doc/未知嚴重度: 照樣警告"              has "未知 severity" "$FB_OUT"
# 沒有 --hard 時,主模型與退路都不得碰 astra(被拒、兩個都被拒皆然)
for kind in spec plan; do
  for sev in critical required optional ""; do
    FB_REJECT="gpt-6.2-sol" fb_run "$sev" 0.160.0 reject-new "$kind"
    ok "doc/$kind/${sev:-未指定}/退路: gpt-6.2-sol → gpt-6.1-sol/medium,不碰 astra" \
       test "$FB_SENT" = "gpt-6.2-sol/medium gpt-6.1-sol/medium"
  done
done

# --- --hard: astra 只在呼叫端明確要求時使用;effort 隨嚴重度 ---
for kind in spec plan; do
  for row in "critical high" "required medium" "optional low" "unset low"; do
    set -- $row; sev="$1"; [ "$sev" = unset ] && sev=""
    FB_HARD=--hard fb_run "$sev" 0.160.0 ok "$kind"
    ok "hard/$kind/$1: 實際送出 gpt-6-astra/$2" test "$FB_SENT" = "gpt-6-astra/$2"
  done
done
FB_HARD=--hard FB_REJECT="gpt-6-astra" fb_run critical 0.160.0 reject-new plan
ok "hard/退路: astra 被拒 → gpt-6.2-sol/medium(不沿用 --hard 的 effort)" \
   test "$FB_SENT" = "gpt-6-astra/high gpt-6.2-sol/medium"
ok "hard/退路: 完成行標出已退回"   has "已退回舊模型" "$FB_OUT"

# --- diff 模式專用映射(2026-11-18 真實 diff 重放＋使用者裁定) ---
# 字面值斷言是刻意的: 只用 map 讀預期值的話,常數改錯測試照樣綠;換模型時要同時改這裡。
DR="$FB/drepo"; mkdir -p "$DR"
( cd "$DR" && git init -q . && git config user.email t@t.t && git config user.name t \
  && echo base > a.txt && git add -A && git commit -qm i && git branch -M main && echo changed > a.txt ) >/dev/null 2>&1
fbd_run() { # $1=severity $2=模式 → 設 FB_OUT/FB_RC/FB_CALLS(diff 模式,--base main)
  FB_N=$((FB_N+1)); : > "$FB/log$FB_N"
  FB_OUT="$( cd "$DR" && PATH="$FB:$PATH" FB_MODE="$2" FB_LOG="$FB/log$FB_N" FB_REJECT="${FB_REJECT:-}" \
    CODEX_REVIEW_STATE="$FB/dstate$FB_N" CODEX_REVIEW_LOG="$FB/usage.tsv" \
    bash "$SCRIPT" --severity "$1" --base main 2>&1 )"; FB_RC=$?
  FB_CALLS="$(tr '\n' ' ' < "$FB/log$FB_N" | sed 's/ $//')"
  FB_SENT="$(tr '\n' ' ' < "$FB/log$FB_N.eff" 2>/dev/null | sed 's/ $//')"
}
for row in "critical gpt-6.2-sol medium" "required gpt-6.2-sol medium" "optional gpt-6.2-sol low" \
           "nit gpt-6.2-sol low" "fyi gpt-6.2-sol low" " gpt-6.2-sol low" "bogus gpt-6.2-sol low"; do
  set -- $row; [ $# -eq 2 ] && set -- "" "$1" "$2"
  fbd_run "$1" ok
  ok "diff/${1:-未指定}: 主模型 $2/$3、只問一次"  test "$FB_CALLS" = "$2"
  ok "diff/${1:-未指定}: 實際送出 $2/$3"          test "$FB_SENT" = "$2/$3"
  ok "diff/${1:-未指定}: 完成行模型 $2/$3"        has "模型=$2/$3" "$FB_OUT"
done
fbd_run "" ok
ok "diff/未指定: 警告印出 diff 的 fallback 名稱"  has "fallback gpt-6.2-sol/low" "$FB_OUT"
# 欄位: 嚴重度 退路模型 退路effort 主模型effort(主模型一律 gpt-6.2-sol)
for row in "critical gpt-6.1-sol medium medium" "required gpt-6.1-sol medium medium" \
           "optional gpt-6-luna high low" " gpt-6-luna high low"; do
  set -- $row; [ $# -eq 4 ] || set -- "" "$1" "$2" "$3"
  FB_REJECT="gpt-6.2-sol" fbd_run "$1" reject-new
  ok "diff/${1:-未指定}/退路: rc 0"               test "$FB_RC" -eq 0
  ok "diff/${1:-未指定}/退路: 先 6.2-sol 再 $2"    test "$FB_CALLS" = "gpt-6.2-sol $2"
  ok "diff/${1:-未指定}/退路: effort $3"          has "模型=$2/$3" "$FB_OUT"
  ok "diff/${1:-未指定}/退路: 實際送出兩次的模型/effort" test "$FB_SENT" = "gpt-6.2-sol/$4 $2/$3"
  ok "diff/${1:-未指定}/退路: 完成行標出已退回"     has "已退回舊模型" "$FB_OUT"
done
rm -rf "$FB"

rm -rf "$STUB"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
