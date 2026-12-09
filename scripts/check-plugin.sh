#!/usr/bin/env bash
# check-plugin.sh — eng-flow plugin 的自我一致性檢查（唯讀，不改任何檔案；hermetic，
# 只讀 plugin 根目錄之下的檔案，不碰 ~/.claude 等外部設定）。
#
# 為什麼要有這支：這個 plugin 有幾組「同一件事寫在好幾個地方」的事實——tier 的
# model/effort 同時出現在 agent frontmatter、references/model-routing.md 的 Tier 表（文字權威）
# 與文件的表格、派工範例（description 與 skills 已改成只寫 tier 名稱、不複述數值）；
# hooks.json、hooks/*.sh、tests/ 三者要互相對得上；文件裡指向檔案的路徑會隨檔案搬動
# 而過時。這些在改的當下都看起來「只是改一個地方」，漏掉的那一處不會報錯，只會讓某天的
# 派工悄悄走錯檔位（派工時沒帶 effort 的話，寫錯的下場是檔位不受 tier 控制：
# 同模型繼承 session，不同模型落到該模型的預設）。
# 一條什麼都沒比對到的檢查和「通過」外表一模一樣，所以每條檢查在 tests/check-plugin.test.sh
# 都有一個會讓它失敗的 fixture。
#
# 用法：
#   bash scripts/check-plugin.sh                 對工作樹跑檢查 1～4
#   bash scripts/check-plugin.sh --pre-push [<remote> [<url>]]
#                                                給 git pre-push hook（git 會把 remote 名稱與 url 放在 $1 $2，
#                                                githooks/pre-push 原樣轉交）。對每個被推送的 commit
#                                                （不是工作樹）跑檢查 1～4，再核對推往 refs/heads/main 的 ref
#                                                有沒有把版本嚴格調大。
#                                                stdin 為 <local ref> <local sha> <remote ref> <remote sha>
#   --root DIR                                   指定 plugin 根目錄（預設：本檔所在目錄的上一層）
#
# 離開碼：0 全過；1 發現問題（印 file:line 與規則）；2 環境不足或無法判斷
#   （缺 jq/awk/git、根目錄不對、pre-push 求不出比較基準）。一律 fail-closed，不會 SKIP 後回 0。
#
# 檢查項（括號內是輸出裡的規則 id）：
#   1. tier 一致性：機制是 agents/tier-*.md frontmatter 的 model:／effort:，
#      文字上的唯一權威是 references/model-routing.md 的 Tier 表；兩者必須相同（tier-authority）。
#      (tier-frontmatter) frontmatter 缺 model 或 effort
#      (tier-authority)   references/model-routing.md 的 Tier 表缺某個 tier 的列（tier-d-arbiter 對應 D 列）、
#                         同一個 tier 有兩列，或該列的 model／effort 與 frontmatter 不同。
#                         tier-table 只檢查「有寫出來的列」，缺一列照樣通過；這條補上「一定要有」。
#                         表格結構也要成立：表頭下一行是欄數相同的分隔列；列標籤粗體、反引號或純文字
#                         的 B1 都算同一個 tier（重複就失敗）；出現第二張同表頭的表就失敗（只讀第一張，
#                         第二張不會被核對）。
#      (tier-desc)        description 不得再寫「（<model> + effort <effort>）」這類 model + effort 配對
#                         （不分大小寫，空白與反引號不拘）：
#                         數值只放在 frontmatter 與 Tier 表，description 只寫 tier 名稱與用途
#      (tier-line)        skills/ references/ agents/ 裡，同一組寫法（以 + 或 , 相連的
#                         eng-flow:tier-X / model:V / effort:V，順序不限）的值與該 tier 不符；
#                         表格列首格是 tier 標籤時，該列引用的 eng-flow:tier-X 也必須屬於同一列的 tier
#                         （整組範例換成別的 tier 時組內仍自洽，要靠列首格才抓得到）
#      (tier-table)       表格列首格為 tier 標籤（B1／B2／C／D，由 agents/tier-*.md 檔名推得；粗體、反引號、純文字皆可）時，
#                         第 2、3 格要等於該 tier 的 model、effort
#      (tier-unknown)     引用了不存在的 eng-flow:tier-X
#   2. 派工寫法 lint（skills/ references/ agents/）：
#      (dispatch-model)   model 值為 sonnet／haiku／fable 時，同一行必須有 eng-flow:tier-
#                         （fable 也算：依 Claude Code 文件，subagent 跑在和主線不同的模型時
#                         session 選的 effort 不套用，裸寫 model:"fable" 會落到 Fable 在 Claude Code 的預設檔位）
#      (dispatch-prefix)  subagent_type／agentType 的值是 tier 名稱時必須帶 eng-flow: 前綴
#      文件刻意舉的反例，在同一行行尾加放行標記：<!-- check-plugin: allow dispatch -->
#   3. hooks：(hooks-json) (hooks-missing) (hooks-unregistered) (hooks-no-test)
#   4. 散文路徑：(prose-path) 反引號內以 scripts/ hooks/ references/ skills/ agents/ tests/
#      templates/ 開頭的相對路徑必須存在於根目錄之下；不含 fenced code block。
#      指的是使用者專案裡的路徑時，在同一行行尾加：<!-- check-plugin: allow path -->
#      (version-sync)    Codex manifest 存在時，兩份 manifest 的非空字串版本必須相同
#   5. --pre-push：(version-bump) 推往 refs/heads/main 的範圍內動到 plugin 內容，version 卻沒有嚴格變大
#      （不變或降版都拒絕）。
#      --pre-push 的檢查 1～4 對象是「被推送的 commit」：每個 sha 用 read-tree + checkout-index（不套用 export-ignore）解到暫存目錄，再以本腳本
#      --root 檢查那棵樹，輸出以 <sha7>: 開頭。不看工作樹——工作樹與被推送的內容常常不同（git push
#      origin side:main、修正只留在工作樹、工作樹有未提交的半成品），看工作樹會在兩個方向都出錯。
#      只檢查每次推送的 tip，不逐一檢查中間的 commit：claude plugin update 安裝的是 tip，中間的 commit
#      送不到任何已安裝的副本（版本核對另外比對整段範圍的淨差異）。
#      檢查 1～4 與版本核對都只套用在 refs/heads/main 的推送；其他 ref（tag、feature branch）與刪除 ref
#      一律放行（marketplace 走預設分支發佈，且禁用 --no-verify，誤擋沒有正當出路）。
set -u
export LC_ALL=C

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
SELF="$SELF_DIR/${BASH_SOURCE[0]##*/}"     # 絕對路徑：--pre-push 會對解出來的樹再叫自己一次，而那時已 cd 走了
ROOT="$(cd "$SELF_DIR/.." && pwd)" || exit 2
JQ="${CHECK_PLUGIN_JQ:-jq}"        # 測試用：指向不存在的指令即可模擬「環境缺 jq」
GIT="${CHECK_PLUGIN_GIT:-git}"     # 測試用：指向會讓特定子指令失敗的包裝程式，驗證 fail-closed 分支
MODE=check

# 不需要測試檔、也不需要註冊的 hooks 輔助檔（lib）。明文清單，不放寬規則。
HOOK_LIBS="iso-secret-lib.sh"

# 需要 bump version 的 plugin 內容（相對根目錄）。tests/、README.md、.gitattributes、
# githooks/、dist/ 不在其中：改那些不影響安裝 plugin 的人拿到的行為。
CONTENT_PATHS="skills hooks agents scripts references templates .claude-plugin .codex-plugin .agents"

MARK_DISPATCH='<!-- check-plugin: allow dispatch -->'
MARK_PATH='<!-- check-plugin: allow path -->'

FOUND=0
ENV_ERR=0

die_env() { echo "check-plugin: 環境不足：$*" >&2; exit 2; }
soft_env() { echo "check-plugin: 無法判斷（fail-closed）：$*" >&2; ENV_ERR=1; }
bad() { # bad <file> <line> <rule> <msg>
  printf '%s:%s: [%s] %s\n' "$1" "$2" "$3" "$4" >&2
  FOUND=$((FOUND + 1))
}
emit() { # emit <awk 輸出的多行 findings>（格式已是 file:line: [rule] msg）
  [ -n "$1" ] || return 0
  printf '%s\n' "$1" >&2
  FOUND=$((FOUND + $(printf '%s\n' "$1" | grep -c '')))
}
usage() { sed -n '2,/^set -u/p' "${BASH_SOURCE[0]}" | sed '$d;s/^# \{0,1\}//' >&2; }

POS=()      # --pre-push 的位置參數：git 傳給 pre-push hook 的 <remote 名稱> <url>
while [ $# -gt 0 ]; do
  case "$1" in
    --pre-push) MODE=prepush ;;
    --root) shift; [ $# -gt 0 ] || die_env "--root 需要一個目錄"; ROOT="$(cd "$1" 2>/dev/null && pwd)" || die_env "--root 目錄不存在：$1" ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "check-plugin: 不認得的參數：$1（用 --help 看用法）" >&2; exit 2 ;;
    *) POS+=("$1") ;;
  esac
  shift
done
# 位置參數只有 --pre-push 吃，且最多兩個（remote 名稱、url）；其餘一律當不認得的參數
if [ "${#POS[@]}" -gt 0 ] && { [ "$MODE" != prepush ] || [ "${#POS[@]}" -gt 2 ]; }; then
  echo "check-plugin: 不認得的參數：${POS[0]}（位置參數只給 --pre-push 用，格式是 <remote 名稱> [<url>]；用 --help 看用法）" >&2
  exit 2
fi
REMOTE="${POS[0]:-}"        # url（POS[1]）不使用

# ---------- 環境（fail-closed）----------
command -v "$JQ" >/dev/null 2>&1 || die_env "找不到 jq（$JQ）；hooks.json 與版本比對都靠它，沒有就不能宣稱通過"
"$JQ" -n '1' >/dev/null 2>&1 || die_env "jq 無法執行（$JQ）"
for t in awk grep sed find sort; do
  command -v "$t" >/dev/null 2>&1 || die_env "找不到 $t"
done
if [ "$MODE" = prepush ]; then
  command -v "$GIT" >/dev/null 2>&1 || die_env "找不到 git（$GIT）；--pre-push 需要它"
  command -v mktemp >/dev/null 2>&1 || die_env "找不到 mktemp"
fi
cd "$ROOT" || die_env "無法進入根目錄 $ROOT"

finish() { # 依 ENV_ERR／FOUND 收尾並離開
  if [ "$ENV_ERR" = 1 ]; then
    echo "check-plugin: 有無法判斷的項目（fail-closed，離開碼 2）" >&2
    exit 2
  fi
  if [ "$FOUND" -gt 0 ]; then
    echo "check-plugin: $FOUND 個問題" >&2
    exit 1
  fi
  if [ "$MODE" = prepush ]; then
    if [ "$PUSHED_CHECKED" -eq 0 ]; then
      echo "check-plugin: OK（沒有需要檢查的 commit：stdin 沒有 ref，或只有刪除、非 main 的 ref）"
    else
      echo "check-plugin: OK（被推送的 commit 的 tier 一致性、派工寫法、hooks、散文路徑、版本同步、版本核對）"
    fi
  else
    echo "check-plugin: OK（tier 一致性、派工寫法、hooks、散文路徑、版本同步）"
  fi
  exit 0
}

# =====================================================================
# --pre-push：檢查「被推送的 commit」（規則 5 與規則 1～4 的 commit 版）
# =====================================================================
is_zero() { case "$1" in ''|*[!0]*) return 1 ;; *) return 0 ;; esac; }
is_sha()  { case "$1" in ''|*[!0-9a-f]*) return 1 ;; *) [ "${#1}" -ge 40 ] ;; esac; }
plugin_version() { # plugin_version <commit> → 印 version；讀不到就回非 0
  local j v
  # 兩段各自檢查離開碼（不接管線，理由同下方 git diff）。
  j="$("$GIT" show "$1:.claude-plugin/plugin.json" 2>/dev/null)" || return 1
  v="$("$JQ" -r '.version // empty' <<<"$j" 2>/dev/null)" || return 1
  v="${v%$'\r'}"                                          # 保險：jq 輸出 CRLF 時的尾端 \r（Git Bash 的 $(...) 本來就會清掉，測不出差異）
  [ -n "$v" ] || return 1
  printf '%s' "$v"
}

# ver_cmp <a> <b> → 設 VCMP 為 -1／0／1（a 小於／等於／大於 b）；格式不是純數字點分就回 1。
# 不用 sort -V（BSD sort 沒有，且對 1.0.2 與 1.0.10 以外的怪格式行為不一）；逐段當十進位整數比，缺的段當 0，
# 所以 1.0.2 與 1.0.2.0 相等。每段限 9 位數以內，避免 bash 算術溢位後比出錯誤的大小。
ver_cmp() {
  local a="$1" b="$2" i n x y
  local -a va vb
  [[ "$a" =~ ^[0-9]+([.][0-9]+)*$ ]] && [[ "$b" =~ ^[0-9]+([.][0-9]+)*$ ]] || return 1
  IFS=. read -r -a va <<<"$a"
  IFS=. read -r -a vb <<<"$b"
  n=${#va[@]}; [ "${#vb[@]}" -le "$n" ] || n=${#vb[@]}
  for ((i = 0; i < n; i++)); do
    x="${va[i]:-0}"; y="${vb[i]:-0}"
    if [ "${#x}" -gt 9 ] || [ "${#y}" -gt 9 ]; then return 1; fi
    x=$((10#$x)); y=$((10#$y))
    if [ "$x" -gt "$y" ]; then VCMP=1; return 0; fi
    if [ "$x" -lt "$y" ]; then VCMP=-1; return 0; fi
  done
  VCMP=0
}

PUSHED_CHECKED=0
PP_TD=""
CHECKED=" "
# 把 sha 的內容展開到暫存目錄，再以本腳本 --root 檢查那棵樹（檢查 1～4）。
# 為什麼不直接檢查工作樹：被推送的內容常常不是工作樹——git push origin side:main、壞內容已 commit
# 而修正只留在工作樹、工作樹有未提交的半成品；看工作樹在兩個方向都會判錯。
# 為什麼不用 git archive：它會套用該 commit 自己的 .gitattributes（與本機 .git/info/attributes）的
# export-ignore，同一個 commit 就能新增壞檔案、再標 export-ignore 把它從檢查裡藏掉，而安裝的人拿到的
# git 內容裡有它。read-tree + checkout-index 展開 index 的內容，不套用 export-ignore。
# 不接管線，每一步各自檢查離開碼，失敗一律 fail-closed；暫存目錄由函式內每條路徑清掉。
check_pushed_tree() { # check_pushed_tree <sha>
  local sha="$1" s7="${1:0:7}" td out rc l n=0
  case "$CHECKED" in *" $sha "*) return 0 ;; esac        # 同一個 sha 推到多個 ref，只檢查一次
  CHECKED="$CHECKED$sha "
  PUSHED_CHECKED=$((PUSHED_CHECKED + 1))
  td="$(mktemp -d 2>/dev/null)" && [ -n "$td" ] && [ -d "$td" ] || { soft_env "mktemp -d 失敗，無法檢查 $s7 的內容"; return 0; }
  PP_TD="$td"                                              # 被信號中斷時由 pre_push 的 trap 清掉
  if ! mkdir "$td/tree" \
     || ! GIT_INDEX_FILE="$td/idx" "$GIT" read-tree "$sha" 2>/dev/null \
     || ! GIT_INDEX_FILE="$td/idx" "$GIT" checkout-index -a --prefix="$td/tree/" 2>/dev/null; then
    rm -rf "${td:?}"; soft_env "展開 $s7 的內容失敗（git read-tree／checkout-index），無法檢查被推送的內容"; return 0
  fi
  out="$(bash "$SELF" --root "$td/tree" 2>&1 </dev/null)"; rc=$?
  rm -rf "${td:?}"; PP_TD=""
  case "$rc" in
    0) ;;
    1)
      while IFS= read -r l; do
        printf '%s:%s\n' "$s7" "$l" >&2
        case "$l" in check-plugin:*) ;; *) n=$((n + 1)) ;; esac
      done <<<"$out"
      [ "$n" -gt 0 ] || n=1
      FOUND=$((FOUND + n))
      ;;
    *)
      while IFS= read -r l; do printf '%s:%s\n' "$s7" "$l" >&2; done <<<"$out"
      soft_env "被推送的 $s7 無法判斷（對它跑檢查的離開碼是 $rc）"
      ;;
  esac
  return 0
}

pre_push() {
  local input line lref lsha rref rsha extra base changed bv lv shown
  # 每條路徑都在函式內清暫存目錄；這個 trap 是給「展開到一半被 Ctrl-C／TERM 中斷」留的後路。
  trap '[ -z "${PP_TD:-}" ] || rm -rf "${PP_TD:?}"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  input="$(cat)" || { soft_env "讀不到 pre-push 的 stdin"; return 0; }
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [ -n "$line" ] || continue
    extra=""
    read -r lref lsha rref rsha extra <<<"$line"
    if [ -z "$rsha" ] || [ -n "$extra" ]; then soft_env "pre-push stdin 的格式不是 4 欄：$line"; continue; fi
    if is_zero "$lsha"; then continue; fi                    # 刪除 ref：沒有被推送的內容
    # 只管 refs/heads/main，其他 ref（tag、feature branch）一律放行、什麼都不檢查：marketplace 走預設分支發佈，
    # tag 與 feature branch 不會送到已安裝的副本；而 AGENTS.md 禁用 --no-verify，被誤擋（例如在舊 commit 上
    # 建新 tag）時沒有正當出路，所以不為它們設閘。
    [ "$rref" = "refs/heads/main" ] || continue
    if ! is_sha "$lsha"; then soft_env "local sha 不是合法的 sha：$lsha"; continue; fi
    if ! "$GIT" cat-file -e "${lsha}^{commit}" 2>/dev/null; then soft_env "local sha $lsha 不在本機物件庫"; continue; fi
    check_pushed_tree "$lsha"                                # 檢查對象是被推送的 commit，不是工作樹
    if is_zero "$rsha"; then
      # 新建遠端 main：以 refs/remotes/<remote>/main 求比較基準（remote 名稱由 git 傳給 hook 的 $1，
      # 不假設叫 origin），求不出來就拒絕（不猜）
      if [ -z "$REMOTE" ]; then
        soft_env "refs/heads/main 是新建的遠端 ref，需要比較基準，但沒收到 remote 名稱（git 的 pre-push 會把它放在 \$1，githooks/pre-push 會轉交）；無法判斷"
        continue
      fi
      if ! base="$("$GIT" merge-base "$lsha" "refs/remotes/$REMOTE/main" 2>/dev/null)" || [ -z "$base" ]; then
        # 首次發佈到空的遠端：沒有任何比較基準，fetch 也變不出 tracking ref，而 --no-verify 被禁用。
        # 具名宣告只在「本機也沒有 refs/remotes/<remote>/main」時生效（有 tracking ref 卻求不出基準是
        # 歷史不相關，照樣拒絕），而且只跳過版本核對：檢查 1～4 在上面已經對被推送的 commit 跑過。
        if [ "${CHECK_PLUGIN_INITIAL_PUSH:-0}" = 1 ] && ! "$GIT" rev-parse -q --verify "refs/remotes/$REMOTE/main" >/dev/null 2>&1; then
          echo "check-plugin: 首次發佈到 $REMOTE（CHECK_PLUGIN_INITIAL_PUSH=1）：遠端沒有 main，跳過版本核對"
          continue
        fi
        soft_env "refs/heads/main 是新建的遠端 ref，但求不出 $lsha 對 refs/remotes/$REMOTE/main 的比較基準；先 git fetch $REMOTE 再推（遠端還沒有任何 main 的首次發佈，改用 CHECK_PLUGIN_INITIAL_PUSH=1）"
        continue
      fi
    else
      if ! is_sha "$rsha" || ! "$GIT" cat-file -e "${rsha}^{commit}" 2>/dev/null; then
        soft_env "remote sha $rsha 不在本機物件庫，無法比較版本；先 git fetch 再推"
        continue
      fi
      base="$rsha"
    fi
    # 不接管線：管線的離開碼是最後一段的，`git diff | tr` 會把 git 的失敗吞掉、changed 變空字串而被當成
    # 「沒動到 plugin 內容」放行（fail-open）。也不用 -z：bash 變數放不了 NUL，這裡只需要知道有沒有變動與列前幾個檔名。
    if ! changed="$("$GIT" diff --name-only --no-renames "$base" "$lsha" -- $CONTENT_PATHS 2>/dev/null)"; then
      soft_env "git diff $base $lsha 失敗"; continue
    fi
    [ -n "$changed" ] || continue                            # 只動 tests/、README.md、.gitattributes 等：不需要 bump
    if ! bv="$(plugin_version "$base")"; then soft_env "讀不到 $base 的 .claude-plugin/plugin.json version"; continue; fi
    if ! lv="$(plugin_version "$lsha")"; then soft_env "讀不到 $lsha 的 .claude-plugin/plugin.json version"; continue; fi
    # version 要「嚴格變大」：不變或降版都拒絕（降版會讓已安裝新版的人拿不到更新）
    shown="$(printf '%s\n' "$changed" | head -n 5 | tr '\n' ' ')"
    if [ "$bv" = "$lv" ]; then
      bad .claude-plugin/plugin.json 1 version-bump "推往 refs/heads/main 的 ${base:0:7}..${lsha:0:7} 動到 plugin 內容（$(printf '%s\n' "$changed" | grep -c '') 個檔：${shown% }），但 version 仍是 $lv，請先 bump"
    elif ! ver_cmp "$lv" "$bv"; then
      soft_env "version 從「$bv」變成「$lv」，格式不是純數字點分（如 1.2.3），無法判斷是不是變大；改成純數字點分，或先 bump 成可比較的版本"
    elif [ "$VCMP" -lt 0 ]; then
      bad .claude-plugin/plugin.json 1 version-bump "推往 refs/heads/main 的 ${base:0:7}..${lsha:0:7} 動到 plugin 內容（${shown% }），但 version 從 $bv 降到 $lv，必須嚴格變大"
    elif [ "$VCMP" -eq 0 ]; then
      bad .claude-plugin/plugin.json 1 version-bump "推往 refs/heads/main 的 ${base:0:7}..${lsha:0:7} 動到 plugin 內容（${shown% }），但 version 從 $bv 變成 $lv，數值相同，必須嚴格變大"
    fi
  done <<<"$input"
}

if [ "$MODE" = prepush ]; then
  pre_push
  finish
fi

# ---------- version-sync（屬於工作樹與被推送 commit 共用的檢查 1～4）----------
if [ -e .codex-plugin/plugin.json ] || [ -L .codex-plugin/plugin.json ]; then
  # -s 拒絕多個 JSON 值；-e 拒絕空值／錯誤型別。不能把兩個解析失敗當成版本相等。
  version_query='if length == 1 then .[0] | select(type == "object") | .version | select(type == "string" and length > 0) else empty end'
  claude_version="$("$JQ" -er -s "$version_query" .claude-plugin/plugin.json 2>/dev/null)" \
    || die_env "[version-sync] 讀不到 .claude-plugin/plugin.json 的非空字串 version"
  codex_version="$("$JQ" -er -s "$version_query" .codex-plugin/plugin.json 2>/dev/null)" \
    || die_env "[version-sync] 讀不到 .codex-plugin/plugin.json 的非空字串 version"
  [ "$claude_version" = "$codex_version" ] \
    || bad .codex-plugin/plugin.json 1 version-sync "Claude 與 Codex manifest 的 version 必須相同"
fi
# ---------- version-sync 結束 ----------

# 待掃描的文件：skills/ references/ agents/ 下的 .md（規則 1、2、4）；規則 4 另加 README.md。
DOCS=()
for d in skills references agents; do
  [ -d "$d" ] || continue
  # find 的失敗不能被後面的 sort 吞掉（少掃檔案卻照樣通過是 fail-open），所以先收進變數檢查離開碼再排序
  fl="$(find "$d" -type f -name '*.md')" || die_env "find $d 失敗"
  [ -n "$fl" ] || continue
  while IFS= read -r f; do DOCS+=("$f"); done < <(sort <<<"$fl")
done
[ "${#DOCS[@]}" -gt 0 ] || die_env "在 $ROOT 底下找不到任何 skills/ references/ agents/ 的 .md（根目錄不對？）——掃描零個檔案不能算通過"
PROSE=("${DOCS[@]}")
[ -f README.md ] && PROSE+=(README.md)

# ---------- awk 程式（獨立成變數；用 quoted heredoc，反斜線與引號原樣保留）----------
# 解析 agent frontmatter：輸出 model|model行|effort|effort行|description行|desc裡的model|desc裡的effort
IFS= read -r -d '' AWK_FRONTMATTER <<'AWK' || true
{ sub(/\r$/, "") }
FNR == 1 { if ($0 != "---") exit; infm = 1; next }
infm && $0 == "---" { exit }
infm && /^model:/ && !ml { v = $0; sub(/^model:[ ]*/, "", v); gsub(/["' ]/, "", v); model = v; ml = FNR }
infm && /^effort:/ && !el { v = $0; sub(/^effort:[ ]*/, "", v); gsub(/["' ]/, "", v); effort = v; el = FNR }
infm && /^description:/ && !dl {
  dl = FNR
  # 比對前先轉小寫，空白（含無空白、tab）與反引號都允許，所以大小寫不同、`<model>`+effort `<effort>` 這類寫法同樣會被抓；
  # model 允許一個附加詞（如版本號）。括號可能是全形（　）或半形；用 alternation 而不是 bracket，byte 模式下才不會把三個 byte 當成三個字元
  d = tolower($0)
  if (match(d, /(（|[(])[[:space:]`]*[a-z0-9.-]+([[:space:]`]+[a-z0-9.-]+)?[[:space:]`]*[+][[:space:]`]*effort[[:space:]`]+[a-z]+[[:space:]`]*(）|[)])/)) {
    s = substr(d, RSTART, RLENGTH)
    sub(/^(（|[(])/, "", s); sub(/(）|[)])$/, "", s)
    i = index(s, "+")
    dmodel = substr(s, 1, i - 1)
    deffort = substr(s, i + 1)
    sub(/^[[:space:]`]*effort/, "", deffort)
    gsub(/[[:space:]`]+/, " ", dmodel); sub(/^ /, "", dmodel); sub(/ $/, "", dmodel)
    gsub(/[[:space:]`]+/, "", deffort)
  }
}
END { printf "%s|%d|%s|%d|%d|%s|%s\n", model, ml, effort, el, dl, dmodel, deffort }
AWK

# 規則 1（tier-line／tier-table／tier-unknown）與規則 2（dispatch-*）。
# 變數：TIERS="tier-b1:<model>:<effort>;tier-b2:<model>:<effort>;..."（格式範例，
# 實際值由 agents/tier-*.md frontmatter 即時組出）  MARK=放行標記
IFS= read -r -d '' AWK_DOCSCAN <<'AWK' || true
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function firstword(s) { if (match(s, /[a-z][a-z0-9]*/)) return substr(s, RSTART, RLENGTH); return "" }
function bad(rule, msg) { printf "%s:%d: [%s] %s\n", FILENAME, FNR, rule, msg }
# tier 名稱 → 所屬列標籤：去掉 tier- 前綴、取第一個 - 之前、轉大寫（tier-b1→B1，tier-d-arbiter→D）
function famlabel(name,   t) { t = toupper(substr(name, 6)); sub(/-.*/, "", t); return t }
function valof(t,   v) {
  v = t
  sub(/^[a-zA-Z_]+["'`]?[ ]*[:=][ ]*["'`]?/, "", v)        # 鍵名後可能跟一個引號（JSON："model": "sonnet"）
  sub(/[._-]+$/, "", v)
  return v
}
# 把一行切成 token：T=eng-flow:tier-X（可帶 agentType:／subagent_type: 前綴）、M=model:V、E=effort:V
function tokenize(l,   rest, off, s, t, rs, rl, prev) {
  nt = 0; rest = l; off = 0
  while (match(rest, tokre)) {
    rs = RSTART; rl = RLENGTH
    t = substr(rest, rs, rl)
    s = off + rs
    prev = (s > 1) ? substr(l, s - 1, 1) : ""
    if (prev ~ /[A-Za-z0-9_-]/) { off += rs; rest = substr(rest, rs + 1); continue }   # 字的一部分（如 submodel:）
    nt++
    ts[nt] = s; te[nt] = s + rl - 1
    if (index(t, "eng-flow:tier-") > 0) { tt[nt] = "T"; tv[nt] = substr(t, index(t, "eng-flow:") + 9) }
    else if (t ~ /^model/)             { tt[nt] = "M"; tv[nt] = valof(t) }
    else                               { tt[nt] = "E"; tv[nt] = valof(t) }
    off += rs + rl - 1
    rest = substr(rest, rs + rl)
  }
}
BEGIN {
  n = split(TIERS, tl, ";")
  for (i = 1; i <= n; i++) {
    split(tl[i], f, ":")
    tmodel[f[1]] = f[2]; teffort[f[1]] = f[3]
    names = names (i > 1 ? "|" : "") f[1]
    bylabel[toupper(substr(f[1], 6))] = f[1]          # tier-b1 -> B1
  }
  # 鍵名後面都允許跟一個引號（[\"'`]?）：JSON 寫法 {"subagent_type": "tier-b1", "model": "sonnet"} 的鍵是帶引號的，
  # 少了這個，整段 lint 對 JSON 形式的派工範例完全沒有反應（掃描不到和通過外表一樣）
  # 引用值取完整：tier- 後面緊接的大小寫英數與連字號全併入，再查是否為已知 agent（含 tier-d-arbiter 這種多段名）。
  # 只取一段或只收小寫，會把 tier-d-arbiter-typo、-TYPO、--typo 讀成已知前綴，拼錯的引用就逃過 tier-unknown 與表格列歸屬檢查
  keyt = "((agentType|subagent_type)[\"'`]?[ ]*[:=][ ]*[\"'`]?)?"
  tokre = "(" keyt "eng-flow:tier-[A-Za-z0-9-]+|model[\"'`]?[ ]*[:=][ ]*[\"'`]?[a-z0-9._-]+|effort[\"'`]?[ ]*[:=][ ]*[\"'`]?[a-z0-9._-]+)"
  gapre = "^[ `'\"+,{}()]*$"                            # 同一組寫法的 token 之間只允許這些字元
  prefre = "(subagent_type|agentType)[\"'`]?[ ]*[:=]?[ ]*[\"'`]?(" names ")([^a-z0-9-]|$)"
}
{
  line = $0
  sub(/\r$/, "", line)
  if (FNR == 1) infm = (line == "---" && index(FILENAME, "agents/") == 1) ? 1 : 0
  else if (infm && line == "---") infm = 0

  tokenize(line)

  for (i = 1; i <= nt; i++)
    if (tt[i] == "T" && !(tv[i] in tmodel))
      bad("tier-unknown", "引用了不存在的 tier agent「eng-flow:" tv[i] "」（agents/ 底下沒有對應檔）")

  # 規則 1：以 + 或 , 相連的 token 視為同一組寫法（run）；run 裡有 tier 時，model／effort 要與該 tier 一致。
  k = 1
  while (k <= nt) {
    j = k
    while (j < nt && substr(line, te[j] + 1, ts[j + 1] - te[j] - 1) ~ gapre) j++
    ntier = 0; tier1 = ""; nvals = 0
    for (m = k; m <= j; m++) {
      if (tt[m] == "T") { if (tier1 == "") { tier1 = tv[m]; ntier = 1 } else if (tv[m] != tier1) ntier++ }
      else nvals++
    }
    if (tier1 != "" && nvals > 0) {
      if (ntier > 1) bad("tier-line", "同一組寫法混了多個 tier，無法判斷 model／effort 屬於誰")
      else if (tier1 in tmodel) {
        for (m = k; m <= j; m++) {
          if (tt[m] == "M" && tv[m] != tmodel[tier1])
            bad("tier-line", tier1 " 的 model 寫成「" tv[m] "」，agents/" tier1 ".md frontmatter 是「" tmodel[tier1] "」")
          if (tt[m] == "E" && tv[m] != teffort[tier1])
            bad("tier-line", tier1 " 的 effort 寫成「" tv[m] "」，agents/" tier1 ".md frontmatter 是「" teffort[tier1] "」")
        }
      }
    }
    k = j + 1
  }

  # 規則 1：表格列首格為 tier 標籤（**B1**、`B1`、B1 皆可）時，第 2、3 格是 model、effort
  if (line ~ /^[ ]*[|]/) {
    nc = split(line, c, "|")
    lab = trim(c[2])
    L = lab; gsub(/[*`]/, "", L); L = trim(L)          # 與 tier-authority 同一套正規化：粗體、反引號、純文字的 B1 都算同一個標籤
    if (L ~ /^[A-Za-z0-9]+$/) {
      L = toupper(L)
      if (L in bylabel) {
        tn = bylabel[L]
        # 先轉小寫再取第一個字：firstword 的字元類只收小寫，「Sonnet」會被讀成「onnet」而誤報
        mw = firstword(tolower(c[3])); ew = firstword(tolower(c[4]))
        if (mw != tmodel[tn])
          bad("tier-table", "表格列 " lab " 的 model 欄是「" mw "」，agents/" tn ".md frontmatter 是「" tmodel[tn] "」")
        if (ew != teffort[tn])
          bad("tier-table", "表格列 " lab " 的 effort 欄是「" ew "」，agents/" tn ".md frontmatter 是「" teffort[tn] "」")
        # 該列引用的 eng-flow:tier-X 必須屬於同一列的 tier（tier-d-arbiter 屬 D 列）。整組寫法換成別的 tier 時，
        # 上面「run 內 model／effort 對得上 tier」的檢查看起來是自洽的，只有列首格能證明這一列寫的是哪一層。
        for (i = 1; i <= nt; i++)
          if (tt[i] == "T" && (tv[i] in tmodel) && famlabel(tv[i]) != L) {
            bad("tier-line", "表格列 " lab " 屬 " L " 層，卻引用 eng-flow:" tv[i] "（屬 " famlabel(tv[i]) " 層）；整組範例換成別的 tier 時 model／effort 仍會自洽，只有列首格能抓到")
            break                                        # 一列只報一次，不為同一列的每個引用各印一行
          }
      }
    }
  }

  # 規則 2：派工寫法 lint（agent frontmatter 自己的 model: 行是來源，不檢查）
  if (index(line, MARK) == 0) {
    if (!(infm && line ~ /^model:/)) {
      for (i = 1; i <= nt; i++) {
        if (tt[i] == "M" && (tv[i] == "sonnet" || tv[i] == "haiku" || tv[i] == "fable") && index(line, "eng-flow:tier-") == 0) {
          bad("dispatch-model", "model 值為 " tv[i] " 的派工寫法同一行沒有 eng-flow:tier-*（沒帶 effort 時檔位不受 tier 控制：同模型繼承 session，不同模型落到該模型的預設）；若是刻意舉的反例，行尾加 " MARK)
          break
        }
      }
    }
    if (match(line, prefre))
      bad("dispatch-prefix", "subagent_type／agentType 的值缺少 eng-flow: 前綴，會解析不到 plugin agent；應為 eng-flow:tier-*")
  }
}
AWK

# 規則 1（tier-authority）：references/model-routing.md 的 Tier 表是 tier 檔位的文字權威。
# 變數：TIERS="tier-b1:<model>:<effort>;..."（同上）。tier 名稱 → 列標籤：去掉 tier- 前綴、取第一個 - 之前、轉大寫
# （tier-b1→B1，tier-d-arbiter→D：仲裁與起草同屬 D 列）。逐檔比對、不以標籤當 key 覆蓋，所以兩個 D 檔各自核對。
# 只讀第一張表頭為「| Tier | Model | Effort |」的表，到第一個非表格行為止。
IFS= read -r -d '' AWK_AUTH <<'AWK' || true
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function firstword(s) { if (match(s, /[a-z][a-z0-9]*/)) return substr(s, RSTART, RLENGTH); return "" }
function bad(msg, ln) { printf "%s:%d: [tier-authority] %s\n", FILENAME, ln, msg }
# 表格列的欄數（去掉頭尾的 |）；分隔列的每一格都只由 - 與選擇性的 : 組成
function ncells(s,   t) { t = s; sub(/^[ \t]*[|]/, "", t); sub(/[|][ \t]*$/, "", t); return split(t, tmpc, "|") }
function issep(s,   t, n, k) {
  t = s; sub(/^[ \t]*[|]/, "", t); sub(/[|][ \t]*$/, "", t)
  n = split(t, tmpc, "|")
  for (k = 1; k <= n; k++) if (trim(tmpc[k]) !~ /^:?-+:?$/) return 0
  return 1
}
BEGIN {
  nn = split(TIERS, tl, ";")
  for (i = 1; i <= nn; i++) {
    split(tl[i], f, ":")
    names[i] = f[1]; tmodel[f[1]] = f[2]; teffort[f[1]] = f[3]
    lab = toupper(substr(f[1], 6)); sub(/-.*/, "", lab)
    labof[f[1]] = lab
  }
  state = 0; hdr = 1; sepwait = 0
}
{
  line = $0; sub(/\r$/, "", line)
  # fenced code block 內的表頭與表列只是範例，不是文件裡的表：不讀、不算第二張。fence 行本身會結束一張進行中的表。
  # 只有同字元、長度不小於開頭、行尾只剩空白的 fence 行才關閉（CommonMark 的規則）；漏關或混用 ``` 與 ~~~ 時不能靜默吃掉其後的內容，
  # 所以 END 會對「結束時 fence 仍開著」報錯。
  # fence 的開與關都限制最多縮排三格（CommonMark：縮排四格以上是縮排式程式碼，不是 fence）。
  # 寫成三個 [ ]? 相連：不用 {0,3}（舊版 mawk 不支援區間運算式），也不用 (|[ ]|…) 的空分支（mawk 1.3.4 實測會讓四格縮排也匹配）。
  # 已知取捨：清單內縮排四格以上的真 fence 會被當成一般內容，其間的表頭與表列照常讀取，可能大聲誤報（fail-closed）；
  # 反過來若放寬縮排，頂層縮排四格的反引號行會誤開 fence、靜默吞掉其後真正的第二張表，那是漏報，所以選前者。
  # 同理的另一半：頂層縮排四格的縮排式程式碼區塊裡若放了同表頭的範例，表頭會被讀成表、報「第二張同表頭的表」，也是大聲誤報（fail-closed），
  # 這個報錯來自本分支新增的重複表檢查（main 沒有，對同一輸入靜默通過、也會漏掉真正衝突的第二張表）。
  # 表頭偵測（下方 Tier 表頭判斷）刻意不限縮排：限三格會讓清單內縮排四格以上的真第二張表被靜默略過。
  if (line ~ /^[ ]?[ ]?[ ]?(```+|~~~+)/) {
    match(line, /(```+|~~~+)/)
    ftok = substr(line, RSTART, RLENGTH); frest = substr(line, RSTART + RLENGTH)
    if (!fence) {
      # 反引號 fence 的 info string 不可含反引號（CommonMark）：「```x``` 說明」只是行內 code，不是 fence 的開頭，照一般行處理
      if (!(substr(ftok, 1, 1) == "`" && index(frest, "`") > 0)) {
        fence = 1; fch = substr(ftok, 1, 1); fln = length(ftok); fstart = FNR
        if (state == 1) {
          if (sepwait) bad("Tier 表缺少分隔列（表頭下一行必須是 |---|…| 形式）", FNR)
          sepwait = 0; state = 2
        }
        next
      }
    } else {
      if (substr(ftok, 1, 1) == fch && length(ftok) >= fln && frest ~ /^[ \t]*$/) fence = 0
      next
    }
  }
  if (fence) next
  if (line ~ /^[ ]*[|][ ]*Tier[ ]*[|][ ]*Model[ ]*[|][ ]*Effort[ ]*[|]/) {
    if (state == 0) { state = 1; hdr = FNR; hn = ncells(line); sepwait = 1 }
    else bad("出現第二張同表頭的表（第 " hdr " 行已有一張）：只讀第一張，第二張不會被核對，唯一權威不能有兩份", FNR)
    next
  }
  if (state == 0) next
  if (state == 1) {
    if (line !~ /^[ ]*[|]/) {
      if (sepwait) bad("Tier 表缺少分隔列（表頭下一行必須是 |---|…| 形式）", FNR)
      sepwait = 0; state = 2; next
    }
    if (sepwait) {
      sepwait = 0
      if (issep(line)) {
        if (ncells(line) != hn) bad("Tier 表分隔列有 " ncells(line) " 欄，表頭有 " hn " 欄；欄數對不上，後面的列不可信", FNR)
        next
      }
      bad("Tier 表缺少分隔列（表頭下一行必須是 |---|…| 形式）", FNR)
    }
    split(line, c, "|")
    lab = trim(c[2])
    L = lab; gsub(/[*`]/, "", L); L = trim(L)          # 粗體、反引號或純文字的 B1 都算同一個標籤
    if (L ~ /^[A-Za-z0-9]+$/) {
      L = toupper(L)
      cnt[L]++
      if (cnt[L] == 1) { rl[L] = FNR; rm[L] = firstword(tolower(c[3])); re[L] = firstword(tolower(c[4])) }
      else bad("Tier 表有兩列 " lab "，唯一權威不能有兩個答案", FNR)
    }
  }
}
END {
  if (fence) bad("未關閉的 fenced code block（第 " fstart " 行開始）：其後的內容都被略過，缺列與第二張表都可能漏報", fstart)
  if (state == 0) { bad("找不到 Tier 表（表頭需為「| Tier | Model | Effort |」）；沒有權威就無法核對 agents/tier-*.md", 1); exit }
  if (sepwait) bad("Tier 表缺少分隔列（表頭之後沒有任何內容）", hdr)
  for (i = 1; i <= nn; i++) {
    t = names[i]; L = labof[t]
    if (!(L in cnt)) { bad("Tier 表缺少 " L " 列，但 agents/" t ".md 存在（" t " 對應 " L " 列）", hdr); continue }
    if (rm[L] != tmodel[t]) bad("Tier 表 " L " 列的 model 是「" rm[L] "」，agents/" t ".md frontmatter 是「" tmodel[t] "」", rl[L])
    if (re[L] != teffort[t]) bad("Tier 表 " L " 列的 effort 是「" re[L] "」，agents/" t ".md frontmatter 是「" teffort[t] "」", rl[L])
  }
}
AWK

# 規則 4：抽出反引號內以 plugin 目錄開頭的路徑候選，輸出 file<TAB>line<TAB>token，存在性交給 shell 判斷。
IFS= read -r -d '' AWK_PROSE <<'AWK' || true
FNR == 1 { fence = 0 }
{ line = $0; sub(/\r$/, "", line) }
line ~ /^[ ]*(```|~~~)/ { fence = !fence; next }
fence { next }
index(line, MARK) > 0 { next }
{
  rest = line
  while (match(rest, /`[^`]+`/)) {
    span = substr(rest, RSTART + 1, RLENGTH - 2)
    rest = substr(rest, RSTART + RLENGTH)
    n = split(span, w, /[ \t]+/)
    for (i = 1; i <= n; i++) {
      tok = w[i]
      sub(/^[("']+/, "", tok)
      sub(/^[$][{]CLAUDE_PLUGIN_ROOT[}]"?\//, "", tok)
      sub(/[].,;:)"']+$/, "", tok)
      if (tok ~ /^(scripts|hooks|references|skills|agents|tests|templates)\//)
        printf "%s\t%d\t%s\n", FILENAME, FNR, tok
    }
  }
}
AWK

# =====================================================================
# 規則 1：tier 一致性
# =====================================================================
TIERS_SPEC=""
tier_files=()
for f in agents/tier-*.md; do [ -f "$f" ] && tier_files+=("$f"); done
if [ "${#tier_files[@]}" -eq 0 ]; then
  bad agents 1 tier-frontmatter "找不到任何 agents/tier-*.md（tier 一致性的唯一來源）"
fi
for f in ${tier_files[@]+"${tier_files[@]}"}; do
  name="${f##*/}"; name="${name%.md}"
  fm="$(awk "$AWK_FRONTMATTER" "$f")" || die_env "awk 解析 $f 失敗"
  IFS='|' read -r t_model t_ml t_effort t_el t_dl t_dm t_de <<<"${fm%$'\r'}"
  ok=1
  [ -n "$t_model" ]  || { bad "$f" 1 tier-frontmatter "frontmatter 缺少 model:"; ok=0; }
  [ -n "$t_effort" ] || { bad "$f" 1 tier-frontmatter "frontmatter 缺少 effort:"; ok=0; }
  [ "$ok" = 1 ] || continue
  TIERS_SPEC="${TIERS_SPEC:+$TIERS_SPEC;}$name:$t_model:$t_effort"
  # description 不複述數值（去重）：複述的那份沒有人比對，漂移後 Agent tool 的 agent 清單會顯示過時檔位。
  # 不論寫的值對不對都拒絕（相符也拒絕），否則下一次改檔位時只改了 frontmatter 的人會被引回「兩處都要改」。
  if [ -n "$t_dm" ] || [ -n "$t_de" ]; then
    bad "$f" "${t_dl:-1}" tier-desc "description 括號寫了 model + effort 配對（「$t_dm + effort $t_de」）；數值只放 frontmatter 與 references/model-routing.md 的 Tier 表，description 改成只寫 tier 名稱與用途"
  fi
done

# 規則 1 的文件掃描 + 規則 2
if [ -n "$TIERS_SPEC" ]; then
  out="$(awk -v "TIERS=$TIERS_SPEC" -v "MARK=$MARK_DISPATCH" "$AWK_DOCSCAN" "${DOCS[@]}")" || die_env "awk 掃描派工寫法失敗"
  emit "$out"
  # tier-authority：權威表一定要在、每個 tier 一定要有列（tier-table 只檢查有寫出來的列）
  if [ ! -f references/model-routing.md ]; then
    bad references/model-routing.md 1 tier-authority "找不到 references/model-routing.md（tier 檔位的唯一權威）"
  else
    out="$(awk -v "TIERS=$TIERS_SPEC" "$AWK_AUTH" references/model-routing.md)" || die_env "awk 核對 Tier 表失敗"
    emit "$out"
  fi
fi

# =====================================================================
# 規則 3：hooks.json
# =====================================================================
if [ ! -f hooks/hooks.json ]; then
  bad hooks/hooks.json 1 hooks-json "hooks/hooks.json 不存在"
else
  if ! cmds="$("$JQ" -r '.. | objects | select(has("command")) | .command' hooks/hooks.json 2>&1)"; then
    bad hooks/hooks.json 1 hooks-json "jq 無法解析：${cmds%%$'\n'*}"
    cmds=""
  fi
  # 迴圈內全用 bash 內建（不開子行程）：Windows 上每個 fork 約 30～100 ms，這段原本佔掉執行時間的一半
  HJ=()   # 只用來找行號（子字串比對），行尾 \r 不影響結果；清掉是保險
  while IFS= read -r l || [ -n "$l" ]; do HJ+=("${l%$'\r'}"); done < hooks/hooks.json
  hj_line() { # hj_line <needle> → HJ_LN = hooks.json 中第一個含 needle 的行號（找不到 1）
    local i=0 l
    HJ_LN=1
    for l in ${HJ[@]+"${HJ[@]}"}; do
      i=$((i + 1))
      case "$l" in *"$1"*) HJ_LN=$i; return 0 ;; esac
    done
  }
  ref_re='CLAUDE_PLUGIN_ROOT[}]?"?/([A-Za-z0-9._/-]+)'
  REFS=()      # hooks.json 裡引用的 plugin 內相對路徑（去重）
  while IFS= read -r cmd; do
    cmd="${cmd%$'\r'}"                                  # 保險：ref_re 的字元集本來就不含 \r，這行沒有行為差異（mutation 驗證過）
    rest="$cmd"
    while [[ "$rest" =~ $ref_re ]]; do
      ref="${BASH_REMATCH[1]}"; whole="${BASH_REMATCH[0]}"
      rest="${rest#*"$whole"}"
      seen=0
      for r in ${REFS[@]+"${REFS[@]}"}; do [ "$r" = "$ref" ] && seen=1; done
      [ "$seen" = 1 ] || REFS+=("$ref")
    done
  done <<<"$cmds"

  REGISTERED=()   # 註冊的 hooks/<檔名>（檔名，不含目錄）
  for ref in ${REFS[@]+"${REFS[@]}"}; do
    if [ ! -e "$ref" ]; then
      hj_line "$ref"; bad hooks/hooks.json "$HJ_LN" hooks-missing "hooks.json 引用的 $ref 不存在"
      continue
    fi
    case "$ref" in hooks/*) REGISTERED+=("${ref#hooks/}") ;; esac
  done

  # 每支 hooks/*.sh 都要註冊，或列在 HOOK_LIBS
  for f in hooks/*.sh; do
    [ -f "$f" ] || continue
    b="${f##*/}"
    reg=0
    for r in ${REGISTERED[@]+"${REGISTERED[@]}"}; do [ "$r" = "$b" ] && reg=1; done
    for l in $HOOK_LIBS; do [ "$l" = "$b" ] && reg=1; done
    [ "$reg" = 1 ] || bad "$f" 1 hooks-unregistered "$b 沒有在 hooks/hooks.json 註冊，也不在 HOOK_LIBS 清單（$HOOK_LIBS）"
  done

  # 每支 hooks/*.py 也要有人用：hooks.json 直接引用它，或某支「已註冊的 .sh」會呼叫它（內容裡提到它的檔名）。
  # 只放行這兩種：no-heredoc-backslashes.sh 呼叫 no-heredoc-backslashes.py 不能報成未註冊，但沒人用的 .py
  # 是 dead code 或漏註冊的 hook。「提到檔名」是近似判斷（註解裡提到也算），刻意往寬鬆的方向；未註冊的 .sh 提到它不算。
  for f in hooks/*.py; do
    [ -f "$f" ] || continue
    b="${f##*/}"
    reg=0
    for r in ${REGISTERED[@]+"${REGISTERED[@]}"}; do
      if [ "$r" = "$b" ]; then reg=1; break; fi
      case "$r" in
        *.sh)
          if ! src="$(<"hooks/$r")"; then bad hooks/hooks.json 1 hooks-unregistered "讀不到已註冊的 hooks/$r，無法判斷 $b 是不是被它呼叫"; reg=1; break; fi
          case "$src" in *"$b"*) reg=1; break ;; esac
          ;;
      esac
    done
    [ "$reg" = 1 ] || bad "$f" 1 hooks-unregistered "$b 沒有在 hooks/hooks.json 註冊，也沒有任何已註冊的 .sh 提到它（沒人用的 .py 是 dead code，或是漏註冊的 hook）"
  done

  # 每支註冊的 hook 都要有測試檔。名稱對不上的例外用明文對照表，不放寬規則。
  hook_test_candidates() { # → CANDS（陣列）
    case "$1" in
      no-heredoc-backslashes) CANDS=("tests/test_heredoc_backslashes.py") ;;
      *) CANDS=("tests/$1.test.sh" "tests/test_${1//-/_}.py") ;;
    esac
  }
  for b in ${REGISTERED[@]+"${REGISTERED[@]}"}; do
    name="${b%.*}"
    hook_test_candidates "$name"
    found=0; cands=""
    for c in "${CANDS[@]}"; do
      cands="${cands:+$cands 或 }$c"
      [ -f "$c" ] && found=1
    done
    if [ "$found" != 1 ]; then
      hj_line "hooks/$b"
      bad hooks/hooks.json "$HJ_LN" hooks-no-test "已註冊的 hook「$name」沒有測試檔（期望 $cands）"
    fi
  done
fi

# =====================================================================
# 規則 4：散文路徑
# =====================================================================
out="$(awk -v "MARK=$MARK_PATH" "$AWK_PROSE" "${PROSE[@]}")" || die_env "awk 擷取散文路徑失敗"
while IFS=$'\t' read -r pfile pline ptok; do
  [ -n "$pfile" ] || continue
  p="${ptok%%#*}"                                            # 去掉 #錨點
  if [[ "$p" =~ ^(.*[^:]):[0-9]+(-[0-9]+)?$ ]]; then p="${BASH_REMATCH[1]}"; fi   # 去掉 :行號
  p="${p%/}"
  case "$p" in
    *'<'*|*'>'*|*'{'*|*'}'*|*'$'*|*'['*|*'...'*)             # 佔位符：只驗到佔位符之前的目錄
      stat="$(printf '%s' "$p" | sed -E 's/([<>{}$[]|[.][.][.]).*$//')"
      d="${stat%/*}"
      [ -d "$d" ] && continue
      ;;
    *'*'*|*'?'*)                                             # 萬用字元：至少要有一個符合
      compgen -G "$p" >/dev/null 2>&1 && continue
      ;;
    *)
      [ -e "$p" ] && continue
      ;;
  esac
  bad "$pfile" "$pline" prose-path "反引號內的路徑 $ptok 不存在於 plugin 根目錄；若指的是使用者專案或使用者設定 repo 的路徑，改寫成 ~/... 或在行尾加 $MARK_PATH"
done <<<"$out"

# ---------- 結果 ----------
finish
