#!/usr/bin/env bash
# codex-decide.sh — 待決選項的跨家族第二意見(裁定,不是 review)
#
# 為什麼不塞進 codex-review.sh(2026-09-20 使用者裁定新寫一支):
#   那支的兩種模式問的都是「這份東西有沒有問題」——diff 模式問這段 code 對不對,
#   doc 模式問這份 spec 完不完整,prompt 全篇圍繞挑錯。這裡要問的是完全不同的一句話:
#   「這幾個選項,你選哪一個」。硬套 spec 模式會拿到一份針對需求完整性的回覆,對不上焦;
#   更關鍵的是【共識判定需要嚴格的契約行】,而 review 模式的自由格式輸出解析不了。
#
# 用在哪: 需要使用者裁決但使用者未回應時,先問 codex。
#   與呼叫端的傾向一致 → 共識,可逕行(exit 0)
#   不一致 / 沒問成 / codex 信心低 → 不得逕行(非 0)。呼叫端先依 references/decision-consensus.md
#   交 Fable 仲裁(eng-flow:tier-d-arbiter),仍不成立才交使用者;裁定「停下」另回 exit 5,直接交使用者、不仲裁
#   安全鐵律與不可逆操作【不適用本流程】,那五類一律停下等使用者,呼叫端自己把關,
#   不要送進來——本腳本只驗證呼叫端有沒有聲明,無法代替判斷。
#
# 用法:
#   bash codex-decide.sh --question <path> --prefer <選項代號> [--severity <level>]
#
# 【離開碼是唯一可靠的判定管道】,呼叫端不得改用解析 stdout 字串來決定要不要逕行:
#   0 = 共識成立,可依共識進行
#   3 = 無共識(codex 選了別的,或信心不足,或它的 shell 啟動失敗而沒有查證) → 不得逕行(先交 Fable 仲裁,仍不成立再交使用者)
#       【shell 啟動失敗即使帶 --allow-inference 也是 3】: --allow-inference 只放行「這個決定本來就沒有
#       程式碼可讀」,不放行「讀了但讀失敗」——後者的回覆格式仍可能完整、甚至把依據標成已讀。
#       代價: 計的是「啟動失敗過幾次」,codex 自己重試成功的間歇性失敗也會判 3、打斷使用者;
#       處置是排除成因後重跑,不是放寬這條檢查(成因與診斷見 codex-review.sh)。
#   4 = 沒問成(RATE_LIMITED) → 必須停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。【不得因為問不到就自己走】,
#       那會讓整條機制在額度用盡時靜默退化成「照自己的傾向做」——正是它要防的事。
#   1 = FAILED(諮詢根本沒發生)   2 = 呼叫端合約錯誤
#   5 = codex 裁定「停下」(它判定這個決定屬安全鐵律或不可逆操作) → 直接交使用者,【不經 Fable 仲裁】:
#       「屬不屬於排除類」本身就是不得仲裁的問題,不能讓兩個 Claude 家族模型推翻 codex 的安全旗標。
#
# codex 子程序用審查專用 CODEX_HOME(CODEX_REVIEW_HOME,預設 ~/.codex-review): 目錄不存在就沿用原本的
# home 並印一行提示,目錄存在但沒登入 → exit 3(不退回),設成空字串停用。規則同 codex-review.sh。
#
# 副作用: 每次結束(任何離開碼)在 $CODEX_DECIDE_LOG(預設 ~/.claude/cache/codex-decide-usage.tsv)
# 追加一列紀錄,寫不進去也不影響離開碼與輸出。欄位見 write_decide_log,報表: codex-usage.sh。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QUESTION=""; PREFER=""; SEVERITY="required"; ALLOW_INFERENCE=0

# --- 每次呼叫結束時留一行紀錄(2026-11-28 週回顧提案二,使用者裁定「做」) ---
# 為什麼: 1.51.0 換 gpt-6.2-sol 後要觀察 exit 3(例如契約行被加粗),但這支多半在背景跑、完成通知
# 沒人讀,又沒有用量檔,連兩週都量不到。比照 codex-review.sh 的 $CODEX_REVIEW_LOG 追加一列 TSV
# (同目錄、ts 同為 UTC、第一次寫入先寫表頭);報表見 codex-usage.sh 的「codex-decide」區塊。
# 【fail-open 只限紀錄這一行】: 寫不進去(目錄不可寫、磁碟滿)不得改變離開碼與任何輸出——離開碼是
# 唯一可靠的判定管道。所以整段在子殼裡跑、stdout／stderr 都丟掉;若改寫成 { …; } 2>/dev/null,
# 群組內 set -u 的展開錯誤會跳過後面的 return,把離開碼改掉。
# 隱私: 不寫問題內容、codex 的理由／異議。來源只記 repo 與問題檔的 basename。prefer 與 verdict 的原值
# 【一律不寫】(格式合法的代號也可能是姓名,例如 Alice_Smith),只寫 agree(裁定是否等於傾向)與
# verdict_kind(same／other_option／其他／停下／<nonstd>);severity／信心／依據只寫白名單內的值。
# token 欄只代表最後一次嘗試(退回舊模型時 JSONL 會清空重來);沒有 usage 就留空。
# DETAIL 是離開原因的固定代號,只給紀錄用,【不參與任何判定】。
# 沒有 HOME(env -i、部分排程)時紀錄路徑留空、不寫: 裸寫 $HOME 會在 set -u 下讓整支腳本在這裡就死掉。
CODEX_DECIDE_LOG="${CODEX_DECIDE_LOG:-${HOME:+$HOME/.claude/cache/codex-decide-usage.tsv}}"
DETAIL=""; OUT=""; ERR=""; JSONL=""
# 紀錄會讀到的變數一律先清空: 否則在選定模型之前就離開的路徑(參數錯誤、缺安全聲明)會記到
# 環境裡同名變數的值(MODEL 記錯、USED_LEGACY 含 tab 會讓欄位錯位)。後面的流程都會在使用前重新賦值。
MODEL=""; EFFORT=""; USED_LEGACY=0; REPO_ROOT=""; VERDICT=""; CONF=""; BASIS=""; REASON=""; DISSENT=""
decide_log_tsv() { local v="${1:-}"; v="${v//$'\t'/ }"; v="${v//$'\n'/ }"; v="${v//$'\r'/ }"; printf '%s' "$v"; }
decide_log_kind() { # $1=裁定 $2=傾向 → 裁定的類別(不含原值)
  case "${1:-}" in
    '') ;;
    其他|停下) printf '%s' "$1" ;;
    *) if [ -n "${2:-}" ] && [ "$1" = "$2" ]; then printf 'same'
       elif [[ "$1" =~ ^[A-Za-z0-9_-]{1,16}$ ]]; then printf 'other_option'
       else printf '<nonstd>'; fi ;;
  esac
}
write_decide_log() { # $1=腳本離開碼。只在 on_exit 的子殼裡呼叫
  local rc="$1" status repo q sev verdict agree usage
  [ -n "${CODEX_DECIDE_LOG:-}" ] || return 0
  case "$rc" in
    0) status=OK ;; 1) status=FAILED ;; 2) status=CONTRACT_ERROR ;; 3) status=NO_CONSENSUS ;;
    4) status=RATE_LIMITED ;; 5) status=STOP ;; *) status=OTHER ;;
  esac
  # 每個刻意的 exit 都先設 DETAIL;空的就是非預期離開(被 SIGTERM／TaskStop 砍掉、set -u 中止)。
  # signal 路徑上 EXIT trap 看到的 $? 是前一個指令的 0,照抄會把被砍掉的呼叫記成共識成立,
  # 所以改記 INTERRUPTED,rc 為 0 時留空(不宣稱一個沒發生的離開碼)。
  if [ -z "${DETAIL:-}" ]; then status=INTERRUPTED; [ "$rc" = 0 ] && rc=""; fi
  repo="${REPO_ROOT:-}"; [ -n "$repo" ] || repo="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  repo="${repo%/}"; repo="${repo##*[/\\]}"
  q="${QUESTION:-}"; q="${q##*[/\\]}"
  sev="$(printf '%s' "${SEVERITY:-}" | tr '[:upper:]' '[:lower:]')"
  case "$sev" in critical|required|optional|nit|fyi) ;; *) sev="<unknown>" ;; esac
  verdict="${VERDICT:-}"; [ "$rc" = 5 ] && verdict="停下"   # 停下在契約解析之前就離開,VERDICT 還沒有值
  # agree: 裁定是否等於傾向。停下也記 0(它本來就不是同意);算一致率時請以 status／verdict_kind 排除 STOP
  agree=""; if [ -n "$verdict" ]; then if [ "$verdict" = "${PREFER:-}" ]; then agree=1; else agree=0; fi; fi
  usage=""; [ -n "${JSONL:-}" ] && usage="$(grep -o '"usage":{[^}]*}' "$JSONL" 2>/dev/null | tail -1)"
  jn() { printf '%s' "$usage" | grep -o "\"$1\":[0-9]*" | head -1 | cut -d: -f2; }
  mkdir -p "$(dirname "$CODEX_DECIDE_LOG")" || return 0
  # 上一次寫到一半(磁碟滿、被砍)留下沒有換行的半列時先補換行,這一列才不會接在殘列後面而錯位
  # ($( ) 會吃掉結尾換行,所以「最後一個 byte 非空」就代表缺換行)
  if [ -s "$CODEX_DECIDE_LOG" ] && [ -n "$(tail -c1 "$CODEX_DECIDE_LOG")" ]; then printf '\n' >> "$CODEX_DECIDE_LOG"; fi
  if [ ! -s "$CODEX_DECIDE_LOG" ]; then   # 不存在或空檔都先寫表頭(依欄名取值的讀法要靠它)
    printf 'ts\trepo\tquestion\tseverity\tmodel\teffort\tused_legacy\tagree\tverdict_kind\tconfidence\tbasis\tallow_inference\tinput_tokens\tcached_input_tokens\toutput_tokens\treasoning_tokens\tstatus\tdetail\trc\n' \
      >> "$CODEX_DECIDE_LOG" || return 0
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo '?')" "$(decide_log_tsv "$repo")" "$(decide_log_tsv "$q")" \
    "$sev" "$(decide_log_tsv "${MODEL:-}")" "$(decide_log_tsv "${EFFORT:-}")" "${USED_LEGACY:-0}" \
    "$agree" "$(decide_log_kind "$verdict" "${PREFER:-}")" \
    "$(case "${CONF:-}" in 高|中|低) printf '%s' "$CONF" ;; '') ;; *) printf '<nonstd>' ;; esac)" \
    "$(case "${BASIS:-}" in 已讀|推論) printf '%s' "$BASIS" ;; '') ;; *) printf '<nonstd>' ;; esac)" \
    "${ALLOW_INFERENCE:-0}" "$(jn input_tokens)" "$(jn cached_input_tokens)" "$(jn output_tokens)" \
    "$(jn reasoning_output_tokens)" "$status" "$(decide_log_tsv "${DETAIL:-}")" "$rc" \
    >> "$CODEX_DECIDE_LOG"
}
on_exit() {
  local rc=$?
  ( write_decide_log "$rc" ) >/dev/null 2>&1 || :
  rm -f ${OUT:+"$OUT"} ${ERR:+"$ERR"} ${JSONL:+"$JSONL"} 2>/dev/null || :
  exit "$rc"
}
trap on_exit EXIT

while [ $# -gt 0 ]; do
  case "$1" in
    --question|--prefer|--severity)
      [ $# -ge 2 ] || { DETAIL=args; echo "[codex-decide] 錯誤: $1 需要值。" >&2; exit 2; }
      case "$1" in
        --question) QUESTION="$2" ;;
        --prefer)   PREFER="$2" ;;
        --severity) SEVERITY="$2" ;;
      esac; shift 2 ;;
    --allow-inference) ALLOW_INFERENCE=1; shift ;;
    -h|--help) DETAIL=help; echo "用法: bash codex-decide.sh --question <path> --prefer <代號> [--severity <level>] [--allow-inference]"; exit 0 ;;
    *) DETAIL=args; echo "[codex-decide] 未知參數: $1" >&2; exit 2 ;;
  esac
done
[ -n "$QUESTION" ] || { DETAIL=args; echo "[codex-decide] 錯誤: 需要 --question <path>。" >&2; exit 2; }
[ -f "$QUESTION" ] || { DETAIL=no_question_file; echo "[codex-decide] 錯誤: 找不到 '$QUESTION'。" >&2; exit 2; }
[ -n "$PREFER" ]   || { DETAIL=args; echo "[codex-decide] 錯誤: 需要 --prefer <代號>(你自己的傾向;沒有傾向就不該走這條流程,直接問使用者)。" >&2; exit 2; }

# 【呼叫端必須聲明這不是安全鐵律/不可逆類】。這裡只驗證聲明【在場】,不驗證它正確——
# 正確性無法用程式判定。缺聲明就擋下,是要逼呼叫端在送出前實際想過這一步,
# 而不是讓「忘了想」與「想過並排除」長得一模一樣(fail-closed)。
if ! grep -qE '^##[[:space:]]*安全與可逆性聲明' "$QUESTION" 2>/dev/null; then
  echo "[codex-decide] 錯誤: '$QUESTION' 缺少「## 安全與可逆性聲明」小節。" >&2
  echo "  這條流程不適用於安全鐵律五條與不可逆操作——那些一律停下等使用者。" >&2
  echo "  請在問題檔加一節寫明: 這個決定為什麼不屬於那幾類、以及做錯了怎麼還原。" >&2
  DETAIL=no_safety_declaration; exit 2
fi

# 退路 = 伺服器以「模型不可用」拒絕主模型(帳號 rollout 未輪到、模型下架、容量不足)時改用的模型。
# 環境一律保持 codex client 最新版(2026-10-08 使用者裁定),不做 client 版本判斷。
# 2026-12-04 擁有者裁定優先使用 sol medium:本檔映射原本就是,只核對、未改。
# 2026-11-18 使用者裁定直接改用 gpt-6.2-sol,對齊 codex-review.sh 的 diff 映射(DIFF_* 常數):
# 裁決品質沒有實測,改由日常使用觀察。主模型被拒時退回原本的 gpt-6.1-sol/medium 或 luna/high。
# 未知 severity 仍走 required 檔位(與 codex-review 的 low 不同):這裡的結果決定能否逕行,寧深勿淺。
case "$(printf '%s' "$SEVERITY" | tr '[:upper:]' '[:lower:]')" in
  critical)         MODEL="gpt-6.2-sol";  EFFORT="medium"; LEGACY_MODEL="gpt-6.1-sol";   LEGACY_EFFORT="medium" ;;
  required)         MODEL="gpt-6.2-sol";  EFFORT="medium"; LEGACY_MODEL="gpt-6.1-sol";   LEGACY_EFFORT="medium" ;;
  optional|nit|fyi) MODEL="gpt-6.2-sol";  EFFORT="low";    LEGACY_MODEL="gpt-6-luna";    LEGACY_EFFORT="high" ;;
  *) echo "[codex-decide] 警告: 未知 severity '$SEVERITY',用 required 檔位。" >&2
     MODEL="gpt-6.2-sol"; EFFORT="medium"; LEGACY_MODEL="gpt-6.1-sol"; LEGACY_EFFORT="medium" ;;
esac
# 「Selected model is at capacity」2026-11-18 自 codex-review.sh 補齊(該檔 2026-10-27 起已收):
# 主模型換成剛上架的 gpt-6.2-sol,新模型發布初期的容量拒絕正是 terra 當時出事的形狀。
MODEL_UNAVAILABLE_PAT="not supported when using Codex with a ChatGPT account|minimal_client_version|model_not_found|does not exist or you do not have access|Selected model is at capacity"
USED_LEGACY=0

CODEX_BIN=""
for b in codex codex.cmd; do command -v "$b" >/dev/null 2>&1 && { CODEX_BIN="$b"; break; }; done
if [ -z "$CODEX_BIN" ]; then
  for p in "$HOME/.local/bin/codex" "$HOME/AppData/Local/Programs/OpenAI/Codex/bin/codex" \
           "$HOME/.codex/packages/standalone/current/bin/codex" "/usr/local/bin/codex"; do
    [ -x "$p" ] && { CODEX_BIN="$p"; break; }
  done
fi
# 【環境缺失也要停下】,不同於 codex-review.sh 的自我略過(那裡 review 只是加值,
# 這裡 codex 的意見是「可不可以逕行」的唯一依據,缺了就沒有共識可言)。
if [ -z "$CODEX_BIN" ]; then
  echo "[codex-decide] SKIP: 未偵測到 codex CLI —— 沒有第二意見就沒有共識,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL=no_codex; exit 3
fi
# 審查專用 CODEX_HOME(2026-12-14 項目 444 A): 規則與理由見 codex-review.sh 同名段落。
USER_CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
REVIEW_HOME="${CODEX_REVIEW_HOME-${HOME:+$HOME/.codex-review}}"
DEDICATED_HOME=""
if [ -n "$REVIEW_HOME" ] && [ -d "$REVIEW_HOME" ]; then
  DEDICATED_HOME="$REVIEW_HOME"
  _abs="$(cd "$REVIEW_HOME" 2>/dev/null && pwd)" && [ -n "$_abs" ] && DEDICATED_HOME="$_abs"
  if command -v cygpath >/dev/null 2>&1; then
    _cyg="$(cygpath -m "$DEDICATED_HOME" 2>/dev/null)" && [ -n "$_cyg" ] && DEDICATED_HOME="$_cyg"
  fi
elif [ -n "$REVIEW_HOME" ]; then
  echo "[codex-decide] 注意: 沒有審查專用 home($REVIEW_HOME),沿用 $USER_CODEX_HOME(固定前綴較大)。" >&2
fi
RUN_CODEX_HOME="${DEDICATED_HOME:-$USER_CODEX_HOME}"
if ! ( if [ -n "$DEDICATED_HOME" ]; then export CODEX_HOME="$DEDICATED_HOME"; fi
       exec "$CODEX_BIN" login status ) >/dev/null 2>&1; then
  echo "[codex-decide] SKIP: codex 未授權 —— 停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  [ -z "$DEDICATED_HOME" ] || echo "  審查專用 home 需要登入: CODEX_HOME='$DEDICATED_HOME' codex login(要停用: CODEX_REVIEW_HOME=)" >&2
  DETAIL=no_auth; exit 3
fi

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
SKIP_GIT=""; git rev-parse --is-inside-work-tree >/dev/null 2>&1 || SKIP_GIT="--skip-git-repo-check"

read -r -d '' PROMPT <<EOF
你要做的是【在幾個選項之間選一個】,不是審查文件、也不是挑錯。stdin 是待決問題的完整內容。

情境: 第一位決策者(Claude)在自動執行中遇到一個需要人類裁決的分歧,但使用者當下不在。
規則是: 你與它的判斷一致才可以逕行,不一致就停下等使用者。所以【你的不同意見很有價值】
——如果你認為它的傾向是錯的,直說,那會讓這件事正確地停下來等人,不會有人因此怪你。
反過來,為了讓流程順暢而附和一個你並不真的支持的選項,是這條機制最糟的失效方式。

你在唯讀沙箱內執行,工作根是:
  $REPO_ROOT
你的 shell 目前目錄【不一定】是上面那個工作根(Windows 上曾實測是 C:\\),不要依賴相對路徑。讀檔一律用絕對路徑
把工作根整串接在前面;存取被拒通常是路徑寫法問題,不代表你沒有讀取權,不得據此改用純推論作答。
需要看實際程式碼才能判斷就去讀,但【只讀與這個決定直接相關的】,不要遍歷探索。
你沒有網路。禁止修改任何檔案。

判斷時請特別注意三件事:
  1. 選項是否窮盡 —— 有沒有一個更好的第三條路兩邊都沒想到?有就講,並選「其他」。
  2. 傾向的理由是否成立 —— 它給的理由有沒有事實錯誤或站不住的假設?
  3. 不可逆性 —— 這個決定做錯了能不能還原?若你認為它其實屬於不可逆或安全相關,
     直接講出來並選「停下」,那比選任何一個選項都重要。

理由與異議用台灣正體中文寫(技術術語、識別字、路徑保留原文)。安全鐵律: 認證/授權/驗證路徑上,
「還不知道」與「確認不需要」是兩件事,無法判斷時一律 fail-closed;secrets 與個資不得進版控或 log。

回覆最後必須以【五行】作結,每行獨立一行,格式完全照抄(冒號用半形),五行缺一不可
——【少任何一行都會被判定為無共識而停下】,寧可寫得保守也不要省略:
裁定:<選項代號,或 其他,或 停下>
信心:<高|中|低>
依據:<已讀|推論>
理由:<一句話,不超過 60 字>
異議:<無,或具體寫出你不同意第一位決策者哪一點>

其中【依據】的意思: 你實際讀過相關檔案或歷史來支撐這個裁定就寫「已讀」;完全只憑本訊息
提供的內容推得、沒有查證任何東西就寫「推論」。誠實標註——標錯比標保守糟得多。
EOF

OUT="$(mktemp)"; ERR="$(mktemp)"; JSONL="$(mktemp)"   # 由開頭的 on_exit 清除(先寫紀錄、再刪暫存檔)

# features.memories=false: 理由同 codex-review.sh 的 NO_MEMORIES_FLAG(注入 7.3k Memory 區塊、
# luna 會因此讀工作根以外的檔)。
# --ignore-user-config ＋ 帶回使用者的 [windows] sandbox: 理由同 codex-review.sh 的 ISOLATE_ARGS
# (桌面版往共用 ~/.codex 注入的 MCP 拉起 node_repl.exe,與 sandbox setup 互鎖,shell 全失敗)。
CODEX_CFG="$USER_CODEX_HOME/config.toml"
# 解析規則與 codex-review.sh 相同(容得下行尾註解、略過多行字串、值只接受單純的模式字)。
USER_WIN_SANDBOX="$(awk '
  { n=gsub(/"""|\047\047\047/,"&") }
  ml || n%2==1 { if (n%2==1) ml=!ml; next }
  /^[[:space:]]*\[/ { h=$0; sub(/#.*/,"",h); gsub(/[[:space:]]/,"",h); s=(h=="[windows]"); next }
  s && /^[[:space:]]*sandbox[[:space:]]*=/ {
    v=$0; sub(/^[^=]*=[[:space:]]*/,"",v)
    if (match(v,/^"[^"]*"/) || match(v,/^\047[^\047]*\047/)) v=substr(v,2,RLENGTH-2)
    else { sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v) }
    if (v ~ /^[A-Za-z0-9_-]+$/) print v
    exit
  }' "$CODEX_CFG" 2>/dev/null)"
# --disable plugins: 理由同 codex-review.sh(--ignore-user-config 擋不住桌面版裝在 ~/.codex/plugins/cache
# 的遠端 app plugin 自帶 MCP,如 firecrawl 每次啟動並認證失敗;2026-10-17 實測關掉後 0 行且 shell 正常)。
# --disable apps 與 skills.bundled.enabled=false: 前綴瘦身(444 A),理由見 codex-review.sh。
ISOLATE_ARGS=(--ignore-user-config --disable plugins --disable apps -c skills.bundled.enabled=false)
[ -n "$USER_WIN_SANDBOX" ] && ISOLATE_ARGS+=(-c "windows.sandbox=\"$USER_WIN_SANDBOX\"")
# 只給 codex 子程序一個【不存在】的 LOCALAPPDATA: 理由同 codex-review.sh 的 NO_LOCALAPPDATA
# (0.162.1 的 sandbox setup refresh 會走訪 %LOCALAPPDATA%\OpenAI\Codex\runtimes 整棵樹,桌面版常駐的
# codex-computer-use-swift.exe 鎖住其中的 VCRUNTIME140_1.dll → os error 32 → shell 全失敗,
# --ignore-user-config 管不到)。覆寫只掛在 codex 子程序上,非 Windows 時什麼都不做。
# 判斷 Windows 看 OS／uname,【不看 LOCALAPPDATA 有沒有值】(沒設時上游會退回
# %USERPROFILE%\AppData\Local,又走回同一棵樹),細節與已知殘餘見 codex-review.sh。
NO_LOCALAPPDATA=""
case "${OS:-}|$(uname -s 2>/dev/null)" in
  *Windows_NT*|*MINGW*|*MSYS*|*CYGWIN*)
    NO_LOCALAPPDATA="$RUN_CODEX_HOME/eng-flow-no-localappdata"
    # cygpath 失敗或印出空字串時保留原路徑(否則 NO_LOCALAPPDATA 變空、覆寫靜默失效,理由同 codex-review.sh)
    if command -v cygpath >/dev/null 2>&1; then
      _cyg="$(cygpath -m "$NO_LOCALAPPDATA" 2>/dev/null)" && [ -n "$_cyg" ] && NO_LOCALAPPDATA="$_cyg"
    fi ;;
esac
codex_cmd() {
  (
    if [ -n "$DEDICATED_HOME" ]; then export CODEX_HOME="$DEDICATED_HOME"; fi
    if [ -n "$NO_LOCALAPPDATA" ]; then export LOCALAPPDATA="$NO_LOCALAPPDATA"; fi
    exec "$CODEX_BIN" "$@"
  )
}
run_codex() {
  # --json: stdout 變成 JSONL 事件流(落在 $JSONL),最終訊息改由 -o 寫進 $OUT。事件流才有「shell 呼叫
  # 根本沒啟動」的結構化訊號(見下方 shell_launch_failures);stderr 的字樣不保證每個版本都在。
  printf '%s\n\n---\n\n%s\n' "$PROMPT" "$(cat "$QUESTION")" \
    | codex_cmd exec "${ISOLATE_ARGS[@]}" -m "$MODEL" -c model_reasoning_effort="$EFFORT" \
        -c features.memories=false \
        --sandbox read-only $SKIP_GIT --cd "$REPO_ROOT" --json -o "$OUT" - >"$JSONL" 2>"$ERR"
  RC=$?
  # stdout 不是 JSONL(測試用的 stub 或舊行為把純文字印在 stdout)而 -o 檔又是空的 → 退回 stdout,
  # 同 codex-review.sh 的判定。stdout 以 {"type": 起頭才算 JSONL: 那時 -o 檔空就是真的沒有輸出,
  # 留給後面的零輸出 FAILED,不能把一坨 JSONL 當成裁定。
  if [ ! -s "$OUT" ] && ! head -c 16 "$JSONL" 2>/dev/null | grep -q '^{"type":'; then cp "$JSONL" "$OUT" 2>/dev/null; fi
  # --json 之後 codex 的錯誤(額度被擋、模型不可用…)可能只以 stdout 的 {"type":"error",…} 或
  # {"type":"turn.failed","error":{"message":…}} 事件出現,stderr 是空的。把這兩種事件行併入 $ERR,
  # 之後的「模型不可用 → 退回舊模型」與額度判定都只看 $ERR／$OUT。只併事件行,不併整份 JSONL
  # (模型回覆內容不能帶進判定: agent_message 可能引用這些字樣)。
  grep -oE '"type":"(error|turn\.failed)"[^}]*}' "$JSONL" 2>/dev/null >> "$ERR" || true
}
# --- 明確的「裁定:停下」優先於其他所有判定(模型退回、額度、非零結束、shell 啟動失敗、契約不完整) → exit 5 ---
# codex 判定這件事屬安全鐵律或不可逆。就算它的查證不完整或程序沒有正常結束,直接交使用者也只會更保守;
# 若讓後面的處理先回 1／3,或退回舊模型時清空輸出重問,這個安全旗標就會被送去 Fable 仲裁或被蓋掉。
# 所以每次 run_codex 之後、任何清空或判定之前都先檢查。
# 不經 xargs: xargs 會解析引號,「停下(owner's approval required)」這種帶單引號的附註會變成空值而
# 掉回可仲裁的分支。前綴比對也涵蓋「停下(屬不可逆)」這類帶附註的寫法。
# 正規化: 依序去掉所有空白(含全形)、markdown 與表格符號(* _ ` > # | +)、行首的 - 與編號(1. 1)),
# 最後才去掉引號與括號(半形/全形)——順序不能反: 先刪 ) 會讓「1) 裁定」變成「1裁定」而漏判。
# 再比 `^裁定(:|：)?停下`(表格寫法會讓冒號消失,所以冒號可有可無)。
# 全形字元一律用交替 (a|b) 而不放進 [...]: C locale 下字元類逐 byte 比對,（ 的前兩個 byte 會連帶刪掉
# ： 的前兩個 byte。範本行「裁定:<選項代號,或 其他,或 停下>」正規化後以 < 開頭,不會命中。
STOP_NORM_SED='s/[[:space:]]+//g; s/　//g; s/[*_`>#|+]//g; s/^-+//; s/^[0-9]+[.)]//; s/("|「|」|『|』|（|）|\(|\)|•|'"'"')//g'
exit_if_stop() {
  # 掃【所有】裁定行: 先列同意、最後更正為停下的回覆,只看第一行就會漏掉安全旗標。
  # 比契約行寬鬆是刻意的: 誤判只會更保守,漏判會讓安全旗標進仲裁。
  # 不用 grep -q: 它一命中就結束,仍在輸出的 sed 會吃 SIGPIPE,在 pipefail 下整條管線回 141 而漏判;
  # 導向 /dev/null 讓 grep 讀完全部輸入。
  if sed -E "$STOP_NORM_SED" "$OUT" 2>/dev/null | grep -E '^裁定(:|：)?停下' >/dev/null; then
    cat "$OUT"; [ -n "$(tail -c1 "$OUT")" ] && echo
    echo "[codex-decide] 停下: codex 判定此決定屬安全鐵律或不可逆操作,直接交使用者(不經 Fable 仲裁)。" >&2
    DETAIL=stop; exit 5
  fi
}
run_codex
exit_if_stop
# 伺服器以「模型不可用」拒絕時用舊模型重問【一次】;其他錯誤照原路徑走 FAILED/RATE_LIMITED,
# 不被退回機制吞掉——那會把「沒問成」偽裝成「用舊模型問過了」,而這裡的離開碼決定能不能逕行。
if [ "$RC" -ne 0 ] && [ "$USED_LEGACY" -eq 0 ] && [ "$LEGACY_MODEL" != "$MODEL" ] \
   && grep -qE "$MODEL_UNAVAILABLE_PAT" "$ERR" "$OUT" 2>/dev/null; then
  echo "[codex-decide] 注意: 伺服器不接受 $MODEL,改用舊模型 $LEGACY_MODEL/$LEGACY_EFFORT 重問一次。" >&2
  MODEL="$LEGACY_MODEL"; EFFORT="$LEGACY_EFFORT"; USED_LEGACY=1
  : > "$OUT"; : > "$ERR"; : > "$JSONL"
  run_codex
  exit_if_stop
fi

cat "$OUT"
# -o 寫出的最後一則訊息沒有結尾換行(舊版從 stdout 捕獲時有);補上,維持原本的輸出形狀。
# $( ) 會吃掉結尾換行,所以「非空」即代表缺換行。
[ -s "$OUT" ] && [ -n "$(tail -c1 "$OUT")" ] && echo

RATE_PAT="you'?ve (hit|reached) your usage limit|you have (hit|reached) your usage limit|reached your workspace credit limit|out of credits|quota exceeded|rate limit reached"
if grep -qiE "$RATE_PAT" "$ERR" "$OUT" 2>/dev/null && ! grep -qE '^裁定[:：]' "$OUT" 2>/dev/null; then
  echo "[codex-decide] RATE_LIMITED: 諮詢沒有取得結果。沒有第二意見就沒有共識——停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL=rate_limited; exit 4
fi
if [ "$RC" -ne 0 ] || [ ! -s "$OUT" ]; then
  echo "[codex-decide] FAILED: codex 非正常結束(exit=$RC)或零輸出,諮詢根本沒發生。" >&2
  tail -n 20 "$ERR" >&2
  if [ "$RC" -ne 0 ]; then DETAIL=codex_exit; else DETAIL=empty_output; fi; exit 1
fi

# --- codex 的 shell 起得來嗎(2026-10-14) ---
# shell 呼叫根本沒啟動時 codex 【不會中止】,它拿送進去的問題檔繼續作答——格式完整、五行契約齊全、
# exit 0,甚至會把「依據」標成已讀。這裡的裁定決定要不要逕行,「沒有查證」的裁定不能當共識,所以
# 只要事件流裡出現過一次啟動失敗就一律無共識(exit 3)。這符合「工具失敗不算共識」,也比靠 codex 自律
# 標註【推論】可靠: 它可能根本沒意識到讀檔失敗,或失敗後仍照樣標已讀。
# 偵測方式與 codex-review.sh 同一套(那邊有完整的取樣來源、五個條件的理由與殘餘缺口):
# 只認 `codex exec --json` 事件流裡的結構——item.completed ＋ command_execution ＋ status=failed ＋
# exit_code=-1 ＋ aggregated_output【以】啟動錯誤開頭;不做全文比對(agent_message 會引用這些字串),
# 不依賴欄位順序與 jq。只取錯誤類型到第一個「 | 」為止(其後是 cwd=／cmd=,命令列可能帶 token),
# 且遇到任何反斜線就停(`[^"\\=]*`): 否則會跨過 JSON 逸出序列(\n 之後接命令列與 token)整段印出;
# 遇到 `=` 也停——已知錯誤類型都不含 `=`,而 `--token=…`、`password=…` 這類值就此切掉。
shell_cmd_events() { # $1=JSONL 檔 → 已完成的 command_execution 事件行
  grep -E '"type"[[:space:]]*:[[:space:]]*"item\.completed"' "$1" 2>/dev/null \
    | grep -E '"type"[[:space:]]*:[[:space:]]*"command_execution"'
}
shell_launch_failures() { # stdin=shell_cmd_events 的輸出 → 每個啟動失敗印一行錯誤類型
  grep -E '"status"[[:space:]]*:[[:space:]]*"failed"' \
    | grep -E '"exit_code"[[:space:]]*:[[:space:]]*-1[[:space:]]*[,}]' \
    | grep -oE '"aggregated_output"[[:space:]]*:[[:space:]]*"(Failed to create unified exec process|CreateProcess[A-Za-z]* failed)[^"\\=]*' \
    | sed -E 's/^"aggregated_output"[[:space:]]*:[[:space:]]*"//; s/ \| .*$//; s/[[:space:]]+(cwd|cmd)=.*$//' \
    | tr -d '\r' | cut -c1-120
}
SHELL_CMD_EVENTS="$(shell_cmd_events "$JSONL")"
LAUNCH_FAIL_TYPES="$(printf '%s\n' "$SHELL_CMD_EVENTS" | shell_launch_failures)"
LAUNCH_FAIL_N="$(printf '%s\n' "$LAUNCH_FAIL_TYPES" | grep -c .)"
SHELL_CMD_N="$(printf '%s\n' "$SHELL_CMD_EVENTS" | grep -c .)"
case "$LAUNCH_FAIL_N" in ''|*[!0-9]*) LAUNCH_FAIL_N=0 ;; esac
case "$SHELL_CMD_N" in ''|*[!0-9]*) SHELL_CMD_N=0 ;; esac
if [ "$LAUNCH_FAIL_N" -gt 0 ]; then
  SHELL_RAN_N=$((SHELL_CMD_N - LAUNCH_FAIL_N)); [ "$SHELL_RAN_N" -ge 0 ] || SHELL_RAN_N=0
  echo "[codex-decide] 無共識: codex 的 shell 啟動失敗 ${LAUNCH_FAIL_N} 次(另有 ${SHELL_RAN_N} 次正常啟動)——它沒有(完整)讀到相關檔案,這份裁定的「依據」不可信,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  echo "  錯誤類型(不含 cwd／命令列):" >&2
  printf '%s\n' "$LAUNCH_FAIL_TYPES" | sort | uniq -c | awk '{ $1=$1; printf "    %s\n", $0 }' >&2
  echo "  復發診斷(不花額度): codex sandbox \"C:\\Program Files\\PowerShell\\7\\pwsh.exe\" -NoProfile -Command \"Get-Location\";" >&2
  echo "  沙箱能跑但 exec 仍失敗時看 $RUN_CODEX_HOME/.sandbox/setup_error.json 與當天 sandbox.<日期>.log 的 os error 32(詳見 codex-review.sh)。" >&2
  DETAIL=launch_fail; exit 3
fi

# 裁定行不只一行 = 回覆自相矛盾(例如先同意後改口),field() 只取第一行會誤判成共識 → 無共識
VERDICT_LINES="$(grep -cE '^裁定(:|：)' "$OUT" 2>/dev/null)"
case "$VERDICT_LINES" in ''|*[!0-9]*) VERDICT_LINES=0 ;; esac
if [ "$VERDICT_LINES" -gt 1 ]; then
  echo "[codex-decide] 無共識: 回覆有 ${VERDICT_LINES} 個裁定行,無法判定採哪一個,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL=multi_verdict; exit 3
fi
field() { grep -m1 -E "^$1(:|：)" "$OUT" | sed -E "s/^$1(:|：)[[:space:]]*//" | tr -d '\r' | xargs; }  # (:|：) 與 locale 無關
VERDICT="$(field 裁定)"; CONF="$(field 信心)"; BASIS="$(field 依據)"
REASON="$(field 理由)"; DISSENT="$(field 異議)"

# 【五個欄位全部必填,且值域要驗】(2026-09-21 codex 複查抓到的 fail-open,實際存在):
# 原版只把「裁定」當必填,於是一份只有 `裁定:A` 的截斷回覆會讓 CONF 與 DISSENT 都是空字串
# ——空字串既不等於「低」也不是非空,兩個阻擋條件【同時失效】,直接 exit 0 放行。
# 缺欄位與值不合法一律視為無共識:這裡的預設必須是「不放行」,因為放行才是不可逆的那一邊。
MISSING=""
for f in 裁定:VERDICT 信心:CONF 依據:BASIS 理由:REASON 異議:DISSENT; do
  eval "v=\${${f#*:}}"
  [ -n "$v" ] || MISSING="$MISSING ${f%%:*}"
done
if [ -n "$MISSING" ]; then
  echo "[codex-decide] 無共識: 回覆缺少契約行:$MISSING。格式不完整無法判定,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL="missing_fields:$(printf '%s' "${MISSING# }" | tr ' ' ',')"; exit 3
fi
case "$CONF" in 高|中|低) ;; *)
  echo "[codex-decide] 無共識: 信心值「$CONF」不在 高|中|低 之內,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2; DETAIL=bad_confidence; exit 3 ;;
esac
case "$BASIS" in 已讀|推論) ;; *)
  echo "[codex-decide] 無共識: 依據值「$BASIS」不在 已讀|推論 之內,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2; DETAIL=bad_basis; exit 3 ;;
esac
# 契約行完整且值域合法時才印這一行,摘要 codex 的立場,供呼叫端在 Fable 仲裁時轉述給仲裁者
# (references/decision-consensus.md)。【它不參與任何判定】: 要不要逕行仍只看離開碼,
# 呼叫端不得依這一行決定放行或選擇處理方式。
echo "[codex-decide] codex 立場: 裁定=$VERDICT 信心=$CONF 依據=$BASIS 異議=$DISSENT" >&2

if [ "$VERDICT" != "$PREFER" ]; then
  echo "[codex-decide] 無共識: codex 裁定「$VERDICT」,我方傾向「$PREFER」。停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  [ "$DISSENT" != "無" ] && echo "  codex 異議: $DISSENT" >&2
  DETAIL=mismatch; exit 3
fi
# 選了同一個但信心低 = 兩邊都不確定,不該當成可以逕行的依據。
if [ "$CONF" = "低" ]; then
  echo "[codex-decide] 無共識: codex 同選「$VERDICT」但信心低——兩邊都不確定,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL=low_confidence; exit 3
fi
if [ "$DISSENT" != "無" ]; then
  echo "[codex-decide] 無共識: codex 雖同選「$VERDICT」但提出異議,停下(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  echo "  codex 異議: $DISSENT" >&2
  DETAIL=dissent; exit 3
fi
# 【純推論預設不構成共識】,對齊 decision-consensus.md 的 "unverified inference are not
# consensus"。但不無條件擋死: 有一類決定(先做哪張卡、優先序)本來就沒有原始碼可讀,
# 那時標「推論」是誠實的。所以放寬要由呼叫端【明確】聲明,而不是靜默容許——
# 預設 fail-closed,例外要具名,這是安全鐵律第 4 條的形狀。
if [ "$BASIS" = "推論" ] && [ "$ALLOW_INFERENCE" != "1" ]; then
  echo "[codex-decide] 無共識: codex 標【推論】(未查證任何檔案),依預設不構成共識。" >&2
  echo "  這個決定若本來就不需要讀程式碼(例如純優先序),呼叫端加 --allow-inference 重跑;" >&2
  echo "  若它其實需要查證,那就是不得逕行的情況(先依 decision-consensus.md 交 Fable 仲裁,仍不成立再交使用者)。" >&2
  DETAIL=inference_not_allowed; exit 3
fi

NOTE=""; [ "$BASIS" = "推論" ] && NOTE=" 【注意: 無查證共識,呼叫端已聲明本決定不需查證】"
[ "$USED_LEGACY" -eq 1 ] && NOTE="$NOTE 【已退回舊模型】"
echo "[codex-decide] 共識成立: 裁定=$VERDICT 信心=$CONF 依據=$BASIS (模型=$MODEL/$EFFORT)。可依共識進行。$NOTE" >&2
DETAIL=consensus; exit 0
