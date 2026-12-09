# Model Routing (eng-flow shared rules)

Two knobs per `agent()` / Agent-tool dispatch, not per skill — **model**（能力）與 **effort**（推理預算）。**兩者成對選定、一律明寫**（2026-08-06 校準）：挑 tier 就把該 tier 的 effort 一起帶上，不靠 omit 繼承 session。B2 自 2026-10-28 起用 Haiku 5.5（見下方沿革），B1 維持 Sonnet 5.5。**2026-12-04 起子代理的 effort 預設是 sonnet `high`、opus `medium`、haiku `xhigh`**（擁有者裁定），只有開發困難時才提升（見 Rules 的 When unsure）；**2026-12-09 再依任務細分**：A 層 opus 依任務選 `medium`／`high`／`xhigh`，haiku 分成 B2／Explore／implementer 的 `xhigh` 與 C 層的 `medium`（見沿革）；Session 與 D 不變。

| Tier | Model | Effort | 用途 | How |
|------|-------|--------|------|-----|
| **Session** | 主線（settings.json `model`） | `high`（settings.json `effortLevel`） | 編排、架構決策、需求拆解 | 不由 `agent()` 設定；改 settings |
| **D** | fable（目前解析為 `claude-fable-5-2`） | `high` | **只有** mao-brainstorm 2.5 與 mao-plan Draft Stage 的起草（一次性，不參與後續），以及原本要交使用者的決定由 Fable 先行仲裁（技術分歧與有判例的需求題） | Agent tool：`subagent_type:"eng-flow:tier-d"`；仲裁用 `subagent_type:"eng-flow:tier-d-arbiter"` |
| **A** | opus（繼承主線） | 依任務選檔：`medium`（複雜 bug 排查、根因除錯）／`high`（跨模組重構、安全類 review）／`xhigh`（大型系統架構設計，旗艦配置）；`max` 只由使用者手動指定，不是任何預設 | 平行深度任務、跨模組驗證 — **節制使用** | Workflow：omit `model` + 依任務寫 `effort:'medium'`／`'high'`／`'xhigh'`；Agent tool：具名 agent `senior-reviewer`（安全類 review，`high`）／`root-cause-debugger`（`medium`），其他用途直接派時帶 `effort` 參數 |
| **B1** | sonnet | `high` | 複雜商業邏輯、演算法 — 執行層首選工程師 | Workflow：`agentType:'eng-flow:tier-b1'` + `model:"sonnet"` + `effort:'high'`；Agent tool：`subagent_type:"eng-flow:tier-b1"` |
| **B2** | haiku（Haiku 5.5） | `xhigh` | Spec 明確的實作、標準重構、預設 reviewer；規格明確且會改變行為的樣板、config、migration，簡單程式修改與單元測試 | Workflow：`agentType:'eng-flow:tier-b2'` + `model:"haiku"` + `effort:'xhigh'`；Agent tool：`subagent_type:"eng-flow:tier-b2"` |
| **C** | haiku（Haiku 5.5） | `medium` | 文件摘要、純文件整理、機械掃描、log 歸納、格式轉換（不需要設計判斷、不改變程式行為） | Workflow：`agentType:'eng-flow:tier-c'` + `model:"haiku"` + `effort:'medium'`；Agent tool 用 `eng-flow:tier-c` |

另有一個沒有對應 agent 的用途：**純分類、標籤、路由分派**用 Haiku 5.5 的 `low` 檔位（2026-12-09 擁有者裁定，依通用指數圖，見下方「檔位名稱跨模型不等值」段）。目前不新增 agent，這裡只定義用途與檔位；真的要派時，Agent tool 要明帶 haiku 與 `low`，不可落到 C 層的 `medium` 或 model 預設；裸寫 haiku 的派工寫法會被 `check-plugin.sh` 的 `dispatch-model` 規則攔下，寫進文件的範例要帶放行標記。

**檔位名稱跨模型不等值**（2026-10-06 依官方 prompting 指南整理，2026-12-04 更新預設值，未在本機 eval）：`opus` 解析為 Opus 5.5，API 預設是 `medium`，官方量測 5.5 的 `medium` 在 coding／知識工作上已追平或超過 Opus 5 的 `high`，A 層自 2026-12-04 起預設 `medium`，2026-12-09 起依任務分 `medium`／`high`／`xhigh`（安全類 review 用 `high`，擁有者裁定）；Session 仍是 `high`（使用者 2026-10-06 裁定維持，這次沒有改 settings.json）。`sonnet` 解析為 Sonnet 5.5，官方對 agentic coding 的起點是 `medium`（spec 明確）／`high`（較難較長），B1 自 2026-12-04 起用 `high`。`haiku` 解析為 Haiku 5.5，API 預設是 `medium`，官方建議大多數工作（含 agentic coding）從 `medium` 起步，`xhigh`／`max` 只在自家評測量到品質增益時用，並與 Sonnet 5.5 比較效能、成本與速度；B2 用 `xhigh` 是擁有者 2026-12-04 的裁定、C 在 2026-12-09 改回 `medium`（即官方建議的起點），**本機都尚未量測**增益、耗時或成本，且 `xhigh` 下不能關 thinking（`{type:"disabled"}` 回 400）。來源（Sonnet 5.5／Opus 5.5 於 2026-10-06 讀取，Haiku 5.5 於 2026-12-04 讀取）：`platform.claude.com/docs/en/build-with-claude/effort` 的各模型建議檔位，以及 `.../prompt-engineering/prompting-claude-opus-5-5`、`prompting-claude-opus-5`、`prompting-claude-sonnet-5-5`、`prompting-claude-sonnet-5`。

**2026-12-09 擁有者提供的能力／成本圖**（來源 AI Stats／Artificial Analysis，2026-12-03～08；是**通用智慧指數，不是純程式評測**，Opus、Sonnet 的數字含 default fallback，**本機未量測**）。每格是「指數／每任務成本（美元）」：

| Effort | Haiku 5.5 | Sonnet 5.5 | Opus 5.5 |
|---|---|---|---|
| low | 19／0.04 | 26／0.51 | 35／0.98 |
| medium | 25／0.09 | 31／0.78 | 48／2.45 |
| high | 30／0.16 | 41／1.64 | 52／3.46 |
| xhigh | 35／0.25 | 50／4.09 | 58／6.05 |
| max | 37／0.41 | 55／10.02 | 59／10.04 |

同一張圖給的情境對照：資料分類、標籤、路由分派 Haiku `low`；文件摘要、記憶整理 Haiku `medium`；簡單程式修改、單元測試 Haiku `xhigh`；日常功能開發 Sonnet `high`；複雜 bug 排查 Opus `medium`；跨模組重構 Opus `high`；大型系統架構設計 Opus `xhigh`；極高難度推理 Opus `max`。四個主要配置是經濟（Haiku `xhigh`）、標準（Sonnet `high`）、專業（Opus `medium`）、旗艦（Opus `xhigh`，約 `max` 的 98% 分數、60% 成本）。本檔 A、B、C 層的檔位依這張圖分配，**`max` 因為成本與分數增益都小，不設為任何預設**，只有使用者手動指定。另外圖上 Sonnet `xhigh`（50／4.09）被 Opus `high`（52／3.46）同時在分數與成本上支配，所以 B1 卡住時改為直接升 Opus `high`（見 Rules 的 When unsure）；這個判斷同樣只依通用指數，沒有在本機任務上驗證。

B1 vs B2 的判準是**任務不確定性**，不是任務大小：要自己想出解法（演算法、跨模組互動、狀態機、並行/交易邏輯）→ B1；解法已寫在 spec/plan 裡、只是落地成 code → B2。B2 與 C 同為 haiku，自 2026-12-09 起檔位分開：B2 `xhigh`，照 spec 落地並做核對（含預設 reviewer；規格明確且會改變行為的樣板、config、migration，簡單程式修改與單元測試都歸 B2），C 是 `medium`，只做文件摘要、純文件整理、機械掃描、log 歸納與格式轉換，遇到要判斷「怎樣才對」或會動到程式行為的步驟就回報 blocked。兩個 agent 名稱都保留。C 層的 effort 一樣明寫：Haiku 5.5 支援 effort、預設 medium，omit 時檔位不受 tier 控制（見下段）。

**B 層走 Agent tool 時必須指名 plugin agent**（2026-09-29）：預設檔位只能靠 agent 定義的 frontmatter 守住（2026-12-04 觀察到本機 Claude Code 2.1.336 的 Agent tool 定義已有 `effort` 參數，用途是在要求特定檔位時覆蓋單次派工；沒帶它時，下面的行為照舊）。沒在 agent 定義裡寫 `effort`、派工時也沒帶 `effort` 的 subagent，檔位就不受 tier 控制，而且沒有任何提示：和主線同模型時會繼承 session；跑在不同模型時，Claude Code 文件（model-config 的 Effort level of subagents and teammates，2026-11-10 讀取）說 session 選的檔位不套用、改用該模型自己的預設，但沒說 settings 裡存的 `effortLevel` 算不算在內。本機 transcript 也分辨不了，因為 lint 上線後 sonnet／haiku 派工全部走 tier agent，沒有裸寫的紀錄。不管是哪一種，B1、B2、C 都會偏離設計檔位（session 是 `high`，Sonnet 5.5 預設 `high`，Haiku 5.5 預設 `medium`）。2026-11-10 以前本段寫成「一律繼承 session 的 `effortLevel`」，那是未查證的推論；結論（用 frontmatter 釘住）不變。`agents/tier-b1.md`、`agents/tier-b2.md`、`agents/tier-c.md` 把 model + effort 寫在 frontmatter（plugin agent 支援這兩個欄位），隨 plugin 發佈，不依賴本機 `~/.claude/agents/`。A 層照舊 omit `model`，但 effort 自 2026-12-04 起不再等於 session 的 `high`，且 2026-12-09 起依任務分檔，所以 Agent tool 直接派 A 層要帶 `effort` 參數（複雜 bug 排查 `medium`；跨模組重構、安全類 review `high`；大型系統架構設計 `xhigh`），或改派 frontmatter 已寫好的具名 agent（安全類 review 派 `senior-reviewer`，根因除錯派 `root-cause-debugger`）；C 層自 Haiku 5.5 起支援 effort，直接寫 `model:"haiku"` 同樣不受控，所以也要用 `eng-flow:tier-c`。

### Context 與快取：subagent 成本的主要來源（2026-10-16）

每一次請求都會重送 agent 的整份 context，所以 subagent 的成本由「context 多大」乘以「跑幾回合」決定，再加上快取過期後的整份重寫。2026-10-12～16 一週的本機量測（`~/.claude/scripts/claude-usage-report.py`；金額是 API 牌價等值，不等於訂閱扣法）：

- 68 個 B1 agent、8,387 次請求，平均每個 123 次（B2 是 30 次）；單一 agent 的 context 最高 966k。Sonnet 5.5 預設 1M window，要到約 967K 才 compact，所以沒有任何東西會擋住 context 長大。
- 撐大 context 的是 agent 自己讀進來的內容：`Read` 佔工具輸出字元的 71%，brief 中位數只有 2.5k 字元。冷啟基線約 100k（CLAUDE.md 匯入鏈），每一回合都要重讀。
- subagent 的 prompt cache 預設 5 分鐘 TTL，主線在訂閱方案下是 1 小時。10-05 起 subagent 有 198 次單一 Bash 呼叫阻塞超過 5 分鐘（多半是 `until …; do sleep N; done` 在等 CI、mutation 或實驗），每次都讓幾十萬 token 的快取整份重寫。

對應的設定與判準：

- **compact 視窗**：tier-b1 的 frontmatter 設 `autoCompactWindow: 300000`。選 300k 而不是 200k：模擬顯示 200k 的 compact 次數是 300k 的 2.7 倍，任務中途失去細節的風險較高。原本 b1／b2 一起試點，回退條件是：一週後量測，若 `DONE_WITH_CONCERNS`／`BLOCKED` 比例或 review 打回率明顯上升，或每個完成 task 的總 token 沒有下降，就移除該 tier 的這一行。2026-10-23 的量測結果：B1 每 agent 總 token p50 −15.7%，保留；B2 +9.0%（2.54M → 2.77M），命中回退條件，而且 B2 的 ctx p90 只有 227k、幾乎碰不到這個視窗，所以 2026-10-27 依使用者裁定從 tier-b2 移除。B2 的上升可能是 task 組成不同造成的雜訊，這次移除只是少一個沒有效益的變因，不代表 compact 視窗對 B2 有害。
- **快取 TTL**：只有 tier-b1 設 `experimental.cacheTtl: 1h`。1h 的寫入單價是 2 倍（5m 是 1.25 倍），只有在長時間等待之後還要繼續的 agent 才划算：試算 10-05 起 tier-b1 開 1h 約省 $250，但 senior-reviewer 開 1h 反而多花約 $60，B2 也是淨增。所以不用全域的 `subagentPromptCacheTtl`。動用 usage credits 時，平台會忽略 frontmatter 的 1h。
- **等待紀律**：優先用 `run_in_background` 加完成通知；需要輪詢時，所有 agent 單次阻塞等待都不超過 270 秒（回來一次只付一次快取讀取，約是重寫成本的 1/12）。tier-b1 也一樣，因為動用 usage credits 時平台會把它的 1h 降成 5m，而 agent 無從判斷；B1 的 1h 保護的是無法切段的單一長指令。完整 CI、mutation 與長實驗留給主線的整合節點，不寫進 implement brief。
- **切片上限**：一個 task 要能在約 250k context 內做完（見 mao-plan 的 Size Tasks）。brief 用原文寫目標、驗收條件與約束，其他內容給指標，按需載入。
- **併發**：每個 session 最多 3 個，`CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=3` 管 Agent tool，`CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS=3` 管 Workflow，兩者分開計數。
- **還沒採用**：`omitClaudeMd` 可拿掉每回合約 50～60k 的基線，但 agent 會看不到全域與專案的 AGENTS.md；使用者裁定等這輪的量測結果出來再評估。`maxTurns` 不設，因為撞到上限時會回傳 partial，可能停在 red→green 中途。

### D 層的判準：有沒有快速的驗證迴路

（2026-09-01 訂定，**同日修正**——初版把判準寫成「成本形狀」，那是錯的框架，理由見下方成本段。）

**判準只有一條：這個判斷做完之後，多久會知道它是對是錯。**

- **沒有驗證迴路 → D。** 錯了不會當場報錯，要等一整輪實作、跨服務兩側都蓋完、或部署之後才浮現的決策：垂直切片的邊界、跨服務契約的形狀、資料遷移方案、大型重構的順序。這類錯誤的成本以「天」和「返工比例」計——本 repo 的實測是一次切片方向錯誤讓 675 分鐘裡的 48.5% 變成返工（見 mao-plan）。
- **有驗證迴路 → 不要用 D，用主線多跑幾次。** 能寫測試、能跑起來看、能 grep 驗證的工作，**反饋本身比模型能力更有價值**。一次 D 的預算約等於兩次主線，而在有反饋的迴路裡，跑兩次帶著真實錯誤訊息的主線幾乎一定勝過一次閉眼想很久的 D。

**推論（反直覺但好用）：規格寫得出來，就不需要 D。** 能寫出一份精確到可以交付的規格，代表判斷已經做完了，剩下的是執行——那該**往下**路由到 B1/B2，不是往上。升 tier 的理由是「解法還沒想出來」，不是「這件事很重要」。

**任務難度不是判準。** 難但可驗證的東西（複雜演算法、棘手的並行邏輯）走 A/B1，它們有測試可以收斂。D 是階段性的路由，不是難度階梯上的一格。

目前有三個合法呼叫點：mao-brainstorm 的 Draft Stage（方案取捨＋設計骨架）、mao-plan 的 Draft Stage（依賴圖＋切片＋task 骨架），以及 2026-11-10 使用者裁定加入的**共議仲裁**——Claude 主線與 codex 對技術決策無法收斂、或 codex 沒問成時，交使用者之前先由 `eng-flow:tier-d-arbiter` 裁決一次（流程、放行條件與不適用範圍見 `references/decision-consensus.md`）。選用理由（不是流程分支，流程只看 codex-decide 的離開碼）：codex 反對時的分歧同樣通過上面那條判準——會走到這一步的，本來就是證據與實驗都定不出來的，能用實驗定的，流程要求先做實驗並重跑 codex-decide；codex 沒問成時則是可用性問題，不屬這條判準，是使用者另外裁定的用途。要新增呼叫點，先用上面那條判準檢查。

### D 層的 brief 要給目標，不要給模板

Fable 5.1 與 5.2 的官方指引都明寫：**為舊模型寫的 prompt 往往過度規定，反而降低它的輸出品質**。所以 D 層的 brief 規則與其他 tier 相反——

- **給**：目標、判準、資料位置（給路徑讓它自己讀，不要貼內容）、已定案的約束、明確的 out-of-scope。
- **不給**：輸出欄位模板、逐步指示、行數上限。其他 tier 的「brief 控制在 150 行內」是為了壓 subagent 的冷啟成本，**對 D 不適用**——它本來就要深想，把它框進填表格式等於付了長時程推理的錢卻只買到短程執行。
- 完整性要求用「你的產出要能回答哪些問題」表達，**不要**用「你要填哪些欄位」。格式由主線接手時整理。

**D 層一次性、不參與後續**：起草交付後 Fable 就退出，codex 共議、收斂、修訂全部由主線負責。它也不看 codex 的回覆——共議是主線與 codex 兩方。

### 成本：次要變數，不是判準

| | Tier | Input $/MTok | Output $/MTok | Cache read $/MTok |
|---|---|---|---|---|
| `claude-fable-5-2` | D | 8.00 | 40.00 | 0.20 |
| `claude-opus-5-5` | Session / A | 4.00 | 20.00 | 0.20 |
| `claude-sonnet-5-5` | B1 | 2.00 | 10.00 | 0.20 |
| `claude-haiku-5-5` | B2 / C | 0.10（prompt > 100K：0.50） | 0.50（> 100K：2.50） | 0.01（> 100K：0.05） |

（價格來源：claude-api skill 的模型表，cached 2026-09-25；Fable 5.2 一列取自 2026-11-10 讀取的官方 Models overview（5.1 為 $10／$50、cache read $0.25）；Haiku 5.5 一列取自 2026-10-06 的同一張表（B2 Haiku 實驗 rubric M7 所用，cache read 為 input 的 0.1 倍），價格依 prompt 是否超過 100K tokens 分兩段；Anthropic first-party API 牌價。`sonnet` 別名在 Anthropic API 上解析為 Sonnet 5.5。）

Fable 5.2 的 input／output 單價是 Opus 的 2 倍（5.1 是 2.5 倍），cache read 則同價，所以 context 大多命中快取時實際價差小於 2 倍。但**把這個當主判準會做出錯的決定**：一次 plan 起草約 200k input / 15k output（未快取），D 是 $2.20（5.1 時是 $2.75）、主線是 $1.10，**差 $1.10**——對照一份要指導好幾天實作的 plan、以及切片錯誤造成的 48.5% 返工，這個價差不成比例。

**B 層與 A 層**：Sonnet 的 input／output 單價都是 Opus 的一半，同樣 200k / 15k 的量在 Sonnet 上是 $0.55（假設兩邊 token 數相同；實際 output 量隨 effort 與模型而變）。但 **cache read 兩者同價（$0.20）**，所以 context 大多命中快取的派工，實際價差會比「一半」小。這個價差是 A「節制使用」的成本面理由，**不是**選 tier 的判準——B1/B2/A 之間照樣依任務不確定性選，也不要為了省錢把該走 A 的降到 B（見 Rules 的 When unsure）。

成本只在**高頻、可重跑**的任務上才是主要變數，而那類任務照上面的判準本來就不該走 D。仍然要知道的兩件事：

**不要讓 D 做「用 output 換判斷」的工作**——寫完整程式碼、把已定案的內容成文、複述它自己剛講過的東西。**這不是在限制產出長度**（初版寫成「不要產出長文件」，那個說法沒有定義、而且會與「不給行數上限」互相拉扯）：一份跨三個 repo、八個 task 的骨架天然就長，該長就長。要看的是**每個 output token 帶多少判斷**這個比值，低的就別交給 D。

**不要拿它做瑣事**——它會為小任務投入大量推理（實測：一個「讀一節文件、回答兩個問題」的驗證派工燒掉 73,328 tokens）。

### D 層的派工：`eng-flow:tier-d`（2026-11-10 起）

**Effort 寫在 `agents/tier-d.md` 的 frontmatter（`high`）。** 原本的寫法是 `general-purpose` 加 `model:"fable"`，文件說它「繼承 session 的 effortLevel」，這個說法沒有根據（見上方「B 層走 Agent tool 時必須指名 plugin agent」一段）。依 Claude Code 文件，subagent 跑在和主線不同的模型時，session 選的檔位不套用，沒寫 `effort` 就落到該模型自己的預設。Fable 5.1 在 Claude Code 的預設是 `high`，本機 2026-10-10 之後的 Fable 5.1 subagent 紀錄也都是 `high`，但這和繼承 session 分辨不出來。Claude Code v2.1.321 起 `fable` 別名改解析為 Fable 5.2，而 5.2 的預設是 `medium`，所以裸寫很可能靜默降一檔；只有 settings 的 `effortLevel` 也會套用時才不會降，而文件沒說明這一點。官方對 5.2 的建議是從 `high` 起步：`low`／`medium` 在長任務上較容易做到一半收工，`xhigh` 只在量測過有增益時用。所以 tier-d 固定 `high`。`CLAUDE_CODE_EFFORT_LEVEL` 環境變數與組織的 effort 上限仍然會覆蓋它。**Fable 的 thinking 恆開**（`{type:"disabled"}` 與 `budget_tokens` 都回 400）。 <!-- check-plugin: allow dispatch -->

**`disallowedTools: Agent`**：Claude Code 預設允許 subagent 再往下派三層。Fable 5.2 在 `xhigh`／`max` 下會自己派 subagent 審查自己的工作，而 D 層的定位是「一次性、不參與後續」，審查由主線與 codex 負責。拿掉 Agent tool 之後，這條界線由工具權限保證，不靠 brief 的文字。

**別名會跟著 Claude Code 版本走**：`model: fable` 和 B、C 層的 `sonnet`／`haiku` 一樣用別名，Claude Code 升級時會自動換到新版 Fable。provider、gateway 或 `ANTHROPIC_DEFAULT_FABLE_MODEL` 會改變它的解析結果。要釘版本就改 frontmatter 的 `model`。 <!-- check-plugin: allow dispatch -->

`scripts/check-plugin.sh` 的 `dispatch-model` 規則會攔下沒有走 tier agent 的裸 `model:"fable"` 寫法，和 sonnet／haiku 一樣。 <!-- check-plugin: allow dispatch -->

### D 層不可用或被換掉的三種情況

**ZDR 組織不可用**：Fable 要求 30 天資料保留，未經 Anthropic 明確授權的零資料保留組織呼叫它會回 `400 invalid_request_error`。症狀是硬失敗而非靜默降級，所以好診斷；但這條流程若搬到有 ZDR 設定的環境，Draft Stage 會整段失效——照各 skill 的「Fable 不可用時」分支走主線自己做即可。

**安全分類器 fallback**：Fable 的安全分類器擋下請求時，Claude Code 會依類別重跑在別的模型上（資安改跑 Opus 4.8、生物改跑 Opus 5）。主線會顯示提示，但 Agent tool 派出的 subagent 在預設設定（`/config` 的 Switch models when a message is flagged 為自動切換）下會**靜默**改跑，主線看不到。設成 Ask each time（`switchModelsOnFlag: false`）時，subagent 改成失敗，回 `Agent terminated early due to an API error`。起草題材涉及資安或生物時，交付要註明「Fable 起草可能經過 fallback」；需要確認時看該 subagent transcript 的 `model` 欄位。Anthropic 表示 5.2 的不必要攔截比 5.1 少 55%，這是廠商數字，本機未量測。

**usage credits**：依方案與席次，Fable 的用量可能改扣 usage credits，而不是方案內含的額度。`/model` 選單的 Fable 列標有「Requires usage credits」就代表會改扣。在 `-p` 非互動模式下，Claude Code 會直接扣，不會先問。

### Stage routing（mao-execute／mao-review 的派工對照）

**這張表和上方 Tier 表是 eng-flow 內 tier／effort 的唯一權威**：skills 與 agents 的 description 只寫 tier 名稱與用途，不複述 model 或 effort 數值，要查就回到這裡。`scripts/check-plugin.sh` 的 `tier-authority` 規則逐一核對每個 `agents/tier-*.md` 的 frontmatter 與 Tier 表（`tier-d-arbiter` 對應 D 列），表上的列缺了或不同都會失敗。

| Stage | Tier | A 層 effort |
|-------|------|-------------|
| implement：要自己想出解法（複雜商業邏輯、演算法、跨模組互動） | B1 | — |
| implement：解法已寫在 spec／plan，只是落地（含會改變行為的樣板、config、migration，簡單程式修改、單元測試） | B2 | — |
| spec-review／code-review（一般五軸） | B2 | — |
| 文件摘要、純文件整理、機械掃描、log 歸納、格式轉換（不改變行為） | C | — |
| 複雜 bug 排查、根因除錯 | A | `medium` |
| plan 標記 architecture-level／high-uncertainty 的 stage，含其 review；任何安全相關的 stage（implement、機械掃描、設定變更等，不限 implement），含其 review | A | `medium` |
| 跨模組重構 | A | `high` |
| 安全／認證／授權／資料完整性相關的 spec-review／code-review | A | `high` |
| 大型系統架構設計（設計本身是交付物，少見） | A | `xhigh` |

**安全優先於 B、C 列**（擁有者 2026-12-09 裁定，項目 399）：任何安全相關的 stage，包含機械掃描與設定變更，即使同時符合 B 或 C 的列，一律走 A，不降到 B 或 C；其中安全類 review 用 `high`（見上表安全審查列）。

一個 stage 同時符合 A 層多列時取最高 effort（例如高不確定性的跨模組重構用 `high`，安全審查用 `high`）；Workflow 與 Agent tool fallback 同一規則。`max` 不是任何列的預設，只由使用者在單次派工指定。

## Rules

- **mao-execute pipeline**: stage 對應哪個 tier、A 層用哪一檔 effort，都以上方「Stage routing」表為準；mao-execute 只寫 tier 名稱，不複述 effort 數值。
- **mao-review reviewer dispatch**: 預設 B2，高風險變更（安全、認證、資料完整性）走 A；檔位與派工寫法見上方「Stage routing」與 Tier 表（A 列 Agent tool 用 `senior-reviewer`）。
- **Plugin agents** (`agents/`, invoked as `eng-flow:<name>`): tier-b1=B1, tier-b2=B2, tier-c=C, tier-d=D（起草）, tier-d-arbiter=D（仲裁，唯讀）。B、C、D 層在 Agent tool 路徑上的預設檔位就寫在這些檔的 frontmatter（D 只走 Agent tool，不用於 Workflow）；Workflow `agent()` 自 2026-10-16 起也用 `opts.agentType` 指名它們，讓 compact 視窗、快取 TTL 與本文的讀檔／等待紀律在兩條路徑都生效，同時照舊明寫 `model` + `effort`（tier 配對不依賴 agentType 怎麼解析）。
- **Named user-level agents** (`~/.claude/agents/`): senior-reviewer=A, root-cause-debugger=A, implementer=B2（其定義就是「依明確 spec 落地」）, mechanical-scanner=C；另有同名覆蓋內建版的 `Explore`（Haiku 5.5，2026-10-09）。frontmatter 的 effort：senior-reviewer 是 `high`（只收安全、認證、授權、資料完整性審查與 ISO 27001／合規稽核；一般五軸 review 派 `eng-flow:tier-b2`），root-cause-debugger 是 `medium`，implementer、Explore 是 `xhigh`（2026-12-04 起；Explore 維持 `xhigh` 是為了程式搜尋的召回率），mechanical-scanner 自 2026-12-09 起是 `medium`（與 tier-c 一致）。These apply to Agent-tool dispatch only — Workflow `agent()` does NOT consult them; route Workflow stages explicitly with the table above.
- **Effort 寫在哪**：Workflow `agent()` 用 `opts.effort`；agent 定義檔（plugin `agents/*.md` 或 `~/.claude/agents/*.md`）用 frontmatter `effort:`；Agent tool 的 `effort` 參數只在要偏離定義檔檔位時帶（開發困難要提升、或直接派沒有定義檔的 A 層；A 層依任務帶 `medium`／`high`／`xhigh`，安全類 review 帶 `high`，`max` 只在使用者明講時帶），它對 frontmatter 的覆蓋行為以該次 subagent transcript 核對，不要假設。每一層都明寫——omit 時 stage 的檔位不受 tier 控制（繼承 session 或落到該模型的預設，見上方 B 層段落），分層就失去意義。
- **Draft stage dispatch**: mao-brainstorm 2.5 與 mao-plan Draft Stage 走 D（`subagent_type:"eng-flow:tier-d"`），一次，之後不再出現。Fable 不可用時由主線自己走完該階段並在交付時講一句，**不要為此停下來問使用者**——它是加速器不是必要條件。
- **Arbitration dispatch**: 原本要交使用者的決定先走 D 仲裁（`subagent_type:"eng-flow:tier-d-arbiter"`），每個決定一次：`codex-decide.sh` 回 1／3／4 的技術分歧（doc／diff 共議留下的分歧先寫成問題檔跑一次 codex-decide，回 0 就是共識），以及有使用者判例可循的需求／意圖題。Fable 信心中以上、依據已讀就執行，異議只記錄；不可逆／破壞性／正式環境操作、授權或範圍擴大、安全鐵律與回 5（codex 裁定「停下」）照舊直接交使用者；交付前的跨家族複查不受影響。每次仲裁寫一筆紀錄，使用者推翻的寫成裁定記憶，成為下次的判例。細則見 `references/decision-consensus.md`。
- When unsure / 開發困難（2026-12-04 擁有者裁定，原話：「claude 開發所用模型，幫我調整 sonnet high, opus medium, haiku xhigh 的 effort 作為預設，除非開發困難才考慮提升 effort。」）：預設照上表。開發困難（同一片工作做不收斂、review 打回後仍錯、解法找不出來）時依下列路徑升檔（2026-12-09 擁有者裁定，原話：「改成直接升 Opus high」，取代 12-04 的「先在同一 tier 提升 effort」）：**Haiku（B2、C）卡住直接升 B1**（Sonnet `high`）；**Sonnet（B1）卡住不再先升 `xhigh`，直接升 Opus `high`**（依據：能力／成本圖上 Sonnet `xhigh` 為 50 分／4.09 美元，被 Opus `high` 的 52 分／3.46 美元同時支配；通用指數、本機未量測）；**Opus 卡住依序 `medium`→`high`→`xhigh`（旗艦）**；`max` 只由使用者手動指定（`/effort max` 或單次派工明帶），不是任何升檔路徑的一環。任務本身一看就需要自己想解法時照 B1／B2 的判準直接選高的 tier，不必先失敗一次。不要用降 model 來省成本（能力降級是反向操作）；確定機械化才進 C。**D 不在這條階梯上**——它是階段性的路由，不是「A 之上的一格」，任務難度再高也不是升 D 的理由。
- **沿革**：2026-08-05 曾把 implement stage 單獨校準為 `effort:'high'`（理由：high→xhigh 對範疇明確任務邊際效益遞減、每輪思考延遲照付，平行化省下的時間不該被吃回去）。該結論已被本版吸收成 **B1**——差別是現在由「任務不確定性」決定 implement 走 B1 還是 B2，而不是整條 implement stage 一律 high。2026-09-29 使用者裁定 B1 改為 `xhigh`（sonnet 解析為 Sonnet 5.5，其 effort 檔位相對 Sonnet 5 重新校準；B2 維持 `medium`），並新增 `tier-b1`／`tier-b2` plugin agent 讓 Agent tool 路徑也守得住這組配對。2026-10-06 依 Sonnet 5.5／Opus 5.5 官方 prompting 指南調整派工 prompt（**effort 值全部不變**，使用者裁定 B1 保留 `xhigh`、Session／A 保留 `high`）：(1) Sonnet 5.5 在 `xhigh`／`max` 做完後會自行開審查與強化輪、甚至派 reviewer subagent，官方實測加一段「做完且檢查通過就停、不自行開審查輪」可省約三分之一成本且品質不變——已加進 `tier-b1.md` 與 `mao-execute/implementer-prompt.md`（後者讓 Workflow 路徑同樣受約束，Workflow 不讀 agent 本文）；(2) Sonnet 5.5 在 `low`／`medium` 的長任務容易做到一半停下來確認，而 subagent 沒有中途提問的管道，停下＝半成品——`tier-b2.md`、`implementer-prompt.md` 與本機 `implementer.md` 加了「做到完」段，並把「對正確性沒把握就停」收窄成「測試也分辨不出時才停」；(3) Sonnet 5／Opus 5 會照「別挑剔」類指令字面壓低 reviewer 的回報量（recall 下降而能力沒變），`code-reviewer-prompt.md` 與 `senior-reviewer.md` 改成「找到的全數回報、以嚴重度標籤分級」，分流交給呼叫端；(4) 驗證段改用官方措辭：只做語法檢查、或檢查指令根本沒起來，都不算驗證。以上四點都是廠商指南的聲稱，本機沒有前後對照量測。
- **2026-10-28 B2 改用 Haiku 5.5（effort 仍為 `medium`）**：依 72 次重放實驗（D:/Data/b2-haiku-exp-preserved-2026-10-16，結論見其 STATUS.md）與 15 次派工的 Phase 4 試行；試行通過事先登記的驗收條件（phase4/CRITERIA.md）後才合併本變更。B1 維持 Sonnet 5.5／`xhigh`，C 維持 Haiku 5.5／`low`，A 不變。`tier-b2` 的 frontmatter、各 skill 的派工寫法與本檔表格同步改為 haiku。回退：把 `agents/tier-b2.md` 的 `model` 與上述派工寫法改回 `sonnet`，`scripts/check-plugin.sh` 會檢查文件與 frontmatter 一致。
- **2026-11-10 D 層改走 `eng-flow:tier-d`（Fable 5.2 發布後）**：Fable 5.2 於 2026-11-09 發布，Claude Code v2.1.321 起 `fable` 別名解析為它。新增 `agents/tier-d.md`（`fable` + `high`、`disallowedTools: Agent`），兩份 skill 的派工改指名它，`check-plugin.sh` 的 `dispatch-model` 改為也攔裸 `fable`。理由見上方「D 層的派工」一節：舊寫法在 5.2 上會靜默降到 `medium`。D 層的判準與兩個呼叫點不變；Session／A／B1／B2／C 也不變（Fable 是否擴大用途，依本機實際場景量測決定，尚未量測）。改版當下本機 transcript 只有 Fable 5.1 的紀錄，還沒有 5.2 的實際派工。回退：刪掉 `agents/tier-d.md`、把兩份 skill 的派工改回 `general-purpose` 加 `model:"fable"`，並移除 `dispatch-model` 對 fable 的檢查。
- **2026-11-10 D 層加入共議仲裁**（使用者裁定）：Claude 主線與 codex 無法收斂時，先交 Fable 裁決再問使用者。使用者同時選定三點：Fable 可以提新方案，但新方案要再經 codex-decide 同意才執行；codex 沒問成時由 Fable 代替 codex 當第二意見（只限決策共議，不含交付前的跨家族複查）；由 Fable 裁決後直接執行的項目在收尾回報列出。新增唯讀的 `agents/tier-d-arbiter.md`（`fable` + `high`，工具白名單 `tools: Read, Grep, Glob`），流程寫在 `references/decision-consensus.md`。同日審查後收斂成單一放行規則：Fable 的裁定等於主線傾向才直接執行，其他任何裁定（含 Codex 選的、第三個既有選項與新方案）都要先對排除清單複核，再經 codex-decide 回 0；另要求「異議:無」、每次檢查 transcript 的 model 與讀檔結果、doc／diff 分歧先寫成問題檔並先跑一次 codex-decide。codex-decide 在契約行合法時多印一行 `codex 立場:`，只供轉述給仲裁者、不參與判定；並新增 exit 5：codex 裁定「停下」（含帶附註的寫法，優先於 shell 啟動失敗與契約檢查）直接交使用者、不仲裁，以及仲裁 agent 改用工具白名單（只留 Read／Grep／Glob，擋得住寫入型 MCP 工具），transcript 檢查要求每個指定檔案都有成功取得內容的讀取。回退：刪掉 `agents/tier-d-arbiter.md` 與 decision-consensus.md 的 Fable arbitration 一節；把 mao-brainstorm、mao-plan、mao-issue 的升級字句與 `scripts/codex-decide.sh` 的訊息改回直接交使用者，並移除 `codex 立場:` 那一行、exit 5 的「停下」分支與它們的測試；再改回 `~/.claude/AGENTS.md` 的 Response #3 與模型策略表 D 列。
- **2026-11-10 仲裁放寬並加入學習**（使用者裁定：門檻太嚴就失去讓 Fable 接手的用意）：Fable 單獨裁定即可執行，信心中以上、依據已讀，異議只記錄不擋，不再要求與主線一致或另經 codex-decide 確認；有使用者判例可循的需求／意圖題也交 Fable（仲裁前以 `memory search` 取使用者裁定、habits 與過往仲裁紀錄當判例，契約多一行「判例」）；保留給使用者的只剩不可逆／破壞性／正式環境操作、授權或範圍擴大、安全鐵律與 codex 裁定「停下」。每次仲裁寫一筆 `~/.claude/cache/arbitration/*.json`，使用者推翻的寫成裁定記憶。定期校準（週回顧重播過往問答量一致率）另做。回退：把 decision-consensus.md 的 Fable 一節與 authorization 那句、`agents/tier-d-arbiter.md`、本檔的 D 列／Arbitration dispatch 一段、mao-brainstorm（Clarify 與 user call）、mao-plan（交接句）、mao-issue 的升級句改回上一版（1.47.0），並改回 `~/.claude/AGENTS.md` 的 Response #3、D 列，以及 `~/.claude/skills/retro/SKILL.md` 的 0b 節（`~/.claude/scripts/arbitration-calibrate.py` 可留可刪）。
- **2026-12-04 effort 預設改為 sonnet high、opus medium、haiku xhigh**（擁有者裁定）：tier-b1 `xhigh`→`high`、tier-b2 `medium`→`xhigh`、tier-c `low`→`xhigh`；`~/.claude/agents/` 的 implementer `medium`→`xhigh`、mechanical-scanner `low`→`xhigh`、Explore `medium`→`xhigh`、senior-reviewer 與 root-cause-debugger `high`→`medium`；A 層的寫法改為 `effort:'medium'`。升檔規則從「只升 tier、不拉 effort」改為「開發困難時先在同一 tier 提升 effort，仍不夠再升 tier」。Session（settings.json `effortLevel`）與 D 層不變。haiku 的 `xhigh` 高於官方建議的起點，本機未量測；安全／認證／資料完整性的 review 仍走 A，但 A 的預設檔位因此比先前低一級。回退：還原上述 frontmatter、本檔表格與各 skill 的派工寫法（`scripts/check-plugin.sh` 會檢查 tier 文件與 frontmatter 一致）。
- **2026-12-04 安全類審查維持 high**（擁有者裁定，原話：「安全類審查維持 high，根因除錯照 medium、卡住再提升」）：上一條讓安全／認證／授權／資料完整性的 review 隨 A 降到 `medium`，本條改回 `high`：`~/.claude/agents/senior-reviewer.md` `medium`→`high`，這類 review 的 Workflow 寫法是 omit `model` + `effort:'high'`。A 的其他用途與 root-cause-debugger 維持 `medium`、卡住再提升；一般五軸 review 的派工（mao-review／mao-execute）仍是 B2。當時 `senior-reviewer` 的 description 還收一般 review 的觸發語，同日裁定收窄（下一條）。回退：還原該 frontmatter 與本版各處的 `high` 註記。
- **2026-12-04 senior-reviewer 只收安全與合規稽核**（擁有者裁定，原話：「收窄，只收安全與合規稽核」）：`~/.claude/agents/senior-reviewer.md` 的 description 拿掉一般 code review、合併前檢查、架構決策覆核的觸發語，一般五軸 review 改用 `eng-flow:tier-b2`（mao-review）。frontmatter 的 model、effort 與本文不變：收窄的是什麼變更派給它，本文仍是完整五軸，因為 mao-review 的高風險變更派到它時照五軸審。回退：還原該 description。
- **2026-12-09 依 Claude 5.5 能力／成本圖調整配置**（擁有者裁定，圖與數字見上方「檔位名稱跨模型不等值」段後的表）：(1) A 層 opus 依任務選檔：複雜 bug／根因除錯 `medium`（root-cause-debugger 不變）、跨模組重構 `high`、大型系統架構設計 `xhigh`，安全類 review 仍是 `high`（senior-reviewer 不變），`max` 不設為任何預設；(2) Haiku 細分：tier-c 與 `~/.claude/agents/mechanical-scanner.md` 由 `xhigh` 改 `medium`，用途收斂為文件摘要、純文件整理、機械掃描、log 歸納與格式轉換；規格明確且會改變行為的樣板、config、migration，簡單程式修改與單元測試歸 B2（`xhigh` 不變）；純分類、標籤、路由分派寫明 haiku `low`（沒有對應 agent、不新增）；Explore 與 implementer 維持 `xhigh`；(3) 開發困難的升級路徑改為：Haiku 卡住直接升 B1，Sonnet 卡住直接升 Opus `high`（不再先升 Sonnet `xhigh`），Opus 卡住 `medium`→`high`→`xhigh`，`max` 只由使用者手動指定，取代 12-04 的「先在同一 tier 提升 effort」。不動：Session、B1 `high`、B2 `xhigh`、D 層。**數字是通用智慧指數，不是純程式評測，本機未量測**；C 層 `medium` 與 Sonnet 跳過 `xhigh` 都沒有本機前後對照。回退：還原 `agents/tier-c.md`、`~/.claude/agents/mechanical-scanner.md` 的 effort 與 description、本檔表格與 When unsure、`skills/mao-execute/SKILL.md` 的派工表與升級句、`~/.claude/AGENTS.md` 的模型策略段（`scripts/check-plugin.sh` 會檢查 tier 文件與 frontmatter 一致）。

## Codex Cross-Family Consultation

`scripts/codex-review.sh` keeps a small local ledger under `$CODEX_REVIEW_STATE` (round count + payload snapshot per review line); it still writes nothing inside the repo. One call is **at most** one consultation — a repeat whose payload is byte-identical to the previous round is refused outright (`CODEX_REVIEW_FORCE=1` overrides). Two modes; the doc mode has three call sites (issue intake / spec / plan):

| Mode | Semantics / caller | Invocation | Severity source |
|------|--------------------|------------|-----------------|
| diff (default) | **Second opinion** at mao-review / mao-execute closing, after every must-fix finding is fixed and every out-of-scope Critical/Required is ruled on (mao-review *Triaging Findings*) — once per review round, extra rounds convergence-gated (see below) | `--severity <level> [--base <branch>]` | Highest original severity from the first-pass five-axis review (even if already fixed) |
| spec (issue) | **Issue intake** in mao-issue, when a card moves 待處理 → 進行中, before any implementation — reviews the *requirement*, which the diff-mode second opinion structurally cannot catch (it confirms you implemented a wrong thing precisely, all green) | `--doc <issue-N.md> --kind spec --severity <level>` | Same design-risk self-assessment; auth / data-integrity issues → critical |
| spec | **Co-design loop** in mao-brainstorm, once the design doc is saved, before the User Review Gate (convergence-gated; loop state lives in the doc's `## Cross-Check Log`) | `--doc <spec.md> --kind spec --severity <level>` | Claude's design-risk self-assessment: cross-system / security / data migration / irreversible → critical; normal feature → required; small local → optional |
| plan | **Co-design loop** in mao-plan, once the plan file is saved, before Execution Handoff; Codex follows the plan's `Spec:` line to cross-check coverage against the design doc | `--doc <plan.md> --kind plan --severity <level>` | Same design-risk self-assessment |

**Convergence protocol — capped by default (2026-12-04 owner ruling: Codex has a weekly limit and usage was driven by how often and how many rounds we consulted).** Per review line: diff mode at most **2** rounds, doc mode (spec / plan, `--hard` included) at most **3**. Beyond the cap, only diff mode may take **at most one** extra round (3 in total), and only when the previous round produced a **new** Required／Critical finding (triaged must-fix) and all of them are fixed. Doc mode takes none: three rounds that still produce new must-fix findings are exactly the stop point of the global rule below. Past that, stop regardless and handle what is still open per Response #3 (`references/decision-consensus.md`); another round happens only when the user decides. Send a PR for review at the HEAD you intend to deliver, not after every push. One thing sits outside the count (diff mode only): after the counted rounds are over, if the delivery HEAD carries a diff no review has covered for another reason (merging main, a CI fix), the delivery contract's re-review still happens — once HEAD has settled, delta only (`--base <last reviewed commit>`); if it surfaces a new must-fix, stop and report instead of opening another round yourself. Resubmitting after fixing the previous round's must-fix findings always counts as a round, never as this exception. **Optional-only fixes on non-sensitive code do not go back to codex** (2026-12-04 owner ruling, verbatim: 「把重要的問題修正後才可以再問，若是修正optional的問題，就由claude自行判斷就好」; global rule: AGENTS.md 完成與驗收契約「純非必修修正」; Claude mainline): after a codex review of an earlier HEAD that actually completed (`完成(…)`; `RATE_LIMITED`, `FAILED` or zero-verification do not count), a later delta that consists **entirely** of applying Optional/Nit findings triaged as not must-fix (must-fix is judged by content — a regression labelled Optional is still must-fix) and touches no security, authentication, authorization or data-correctness code (unsure counts as touching; fail-closed) is not sent to codex again — neither as a counted round nor as the delivery re-review. Claude checks it instead — the fixing agent re-verifies it, with at most one `eng-flow:tier-b2` pass — and its cross-family axis is recorded as `optional-only fix, Claude-reviewed` (an exemption by ruling, not a cross-family pass); the earlier codex review plus this check satisfies the delivery contract's cross-family axis for the current HEAD, while the other three axes must still cover the current HEAD. If that check finds a must-fix item, the delta no longer qualifies: send it to codex under the normal rules (it counts as a round) or stop and report. Any other unreviewed delta (must-fix fixes, merging main, CI fixes) follows the rules above unchanged. Per the triage rule, Optional findings are normally recorded as won't-fix; if fixed, fix them all in one go. A different `--base` is a new ledger line, so the script's warning does not fire there: the caller keeps the round count in the local task log. The script reviews one git repo per call: combine what can be combined (several subdirectories of one repo, one integrated branch) into a single call; independent repos cannot be combined, so say that in the report. The global rule that three fix-and-review rounds still producing new must-fix findings go back to the user still applies. The script's ledger resets after 6 idle hours; the protocol cap does not. Every consultation prompt makes codex end its reply with a single line, `收斂問句:<its most important open question>` — or `收斂問句:無` when nothing left would change the artifact. Within the cap, Claude judges continue/stop each round, and stop is the default: continue **only** when the round adopted Critical/Required changes (in diff mode: must-fix fixes, see below) codex hasn't seen, or — in doc mode (spec / plan) only — the question is substantive (answering it would change the doc) AND in scope AND not already settled. In diff mode the question alone never opens another round. A `無`, repeated, or scope-expanding question ends the loop (scope-expanding ones become *user call* / open questions for the user — never another round). Every extra round must shrink the open-question set. For code (diff mode), findings are triaged against the original requirement first (mao-review *Triaging Findings*, global `rule:core-review-loop-ask-scope`): only must-fix findings justify another round, a round left with only won't-fix findings ends the loop even when its question is substantive (record it as an open item), and re-verification and re-review whenever HEAD moves still happen (for an optional-only delta that re-review is the Claude check above, not codex). Ending discussion is not approval: unresolved material objections follow `references/decision-consensus.md`; verified consensus within the authorized task proceeds without another user gate. Tripwire: the script prints a non-blocking `超限警示` when a call exceeds the cap (round ledger in both modes; in doc mode also when the Cross-Check Log already holds 3 `### Round` entries) — it does not block, because it cannot see whether the previous findings were fixed. Per-skill wording lives in mao-issue / mao-brainstorm / mao-plan / mao-review / mao-execute.

**Rate limit.** If codex reports a usage/credit limit the script prints `[codex-review] RATE_LIMITED:` and exits 0. That consultation did not happen: do **not** retry it, do **not** log a round for it, and continue only already-decided, authorized work. A disputed decision remains unresolved; apply `references/decision-consensus.md` rather than treating the skipped consultation as agreement. The next time a consultation is due, call the script again as normal — being rate-limited once never disables codex for the rest of the flow.

**Input too large.** If the script answers `[codex-review] FAILED: 輸入過長,未送出`, the consultation did **not** happen and this is *not* a quota problem — the diff exceeds codex's input limit, so it will never be reviewed until the scope is narrowed. Unlike RATE_LIMITED you must not just carry on: re-run with a tighter `--base` (per-commit or per-theme), or review the high-risk files separately from the test-file bulk. Treating it as reviewed is a false pass.

**Zero-verification (`OK_NOVERIFY`, added 2026-09-07).** A consultation can finish cleanly — exit 0, complete formatting, convergence question attached, script printing `完成(...)` — while codex read **no files at all**, because the tool never crashed: it hit a path failure, gave up, and answered the whole review from inference. `stderr` stays empty in that case, so the existing `exec_command failed` detector cannot see it. The script now judges from the reply itself: findings labelled `【推論】` with **zero** findings labelled `【已讀】` sets the telemetry status to `OK_NOVERIFY` and prints a warning. It deliberately does **not** escalate to FAILED — inference-only findings can still be real (that measured run surfaced two genuine defects) — but the caller must treat that output as a **set of hypotheses, not conclusions**, verify each one before acting, and **must not tell the user codex review is complete**. In doc mode the same condition prints a softer note instead: a spec/plan consultation legitimately has nothing to read. Known gap, left in on purpose: "read nothing **and** found nothing" (`無重大遺漏`) has both counts at zero and does not fire — that is the fail-quiet side of the deliberate no-false-alarm design. **`OK_NOVERIFY` has two sources** (second added 2026-10-14): (1) the content-based rule above; (2) a structural one — every `command_execution` item in the `--json` event stream failed to launch (`status=failed`, `exit_code=-1`, output starting with `Failed to create unified exec process` / `CreateProcess…failed`), i.e. codex's shell never started once. For (2) the script prints the same `[codex-review] 警示: 本輪【零查證】` line (the caller reads one contract, in doc mode too) and the `完成(…)` line carries `警示=codex shell 啟動失敗 N 次…本輪結論全為推論`. If only some shell calls failed to launch, telemetry stays `OK` but the `完成(…)` line still carries `警示=…部分結論為推論`. The `codex-decide.sh` counterpart is stricter — any launch failure is exit `3` (see `references/decision-consensus.md`).

Severity is an **input decided by the source** — never re-triaged by a weaker model. When in doubt, over-estimate — under-calling sends work that deserves deep review to a cheaper tier. There are **two mapping tables**: diff mode (`DIFF_*` constants in `codex-review.sh`) and doc mode (`DOC_*`, plus `HARD_*` behind `--hard`).

**Codex has a weekly usage limit (2026-12-04 owner ruling).** Prefer `gpt-6.2-sol` / medium; `astra` and any `high` effort need a stated reason.

**Diff mode (2026-11-18, real-diff replay + user decision):**

| Source severity | Codex model / effort | Legacy fallback |
|---------------------|----------------------|-----------------|
| Critical | `gpt-6.2-sol` / medium | `gpt-6.1-sol` / medium |
| Required | `gpt-6.2-sol` / medium | `gpt-6.1-sol` / medium |
| Optional / Nit / FYI | `gpt-6.2-sol` / low | `gpt-6-luna` / high |
| (unspecified) | fallback `gpt-6.2-sol` / low | `gpt-6-luna` / high |

**2026-11-18 diff mapping.** `gpt-6.2-sol` and `gpt-6.2-astra` appeared in the codex 0.169.0 catalog on 2026-11-17. The same eight real diffs as the 10-28 replay (15 adopted findings) were replayed through one frozen copy of eng-flow 1.49.2's `codex-review.sh` differing only in the model, four arms, once each, Latin-square order, two blind graders with two overlapping cases (no disagreement above 0.5). Pre-registration and data: `C:/Users/markh/codex-effort-results/2026-11-18-replay-62/`. Recall /15, extra findings confirmed valid / invalid on reading, median wall time, median uncached input: 6.1-sol/medium 11, 3/0, 60 s, 74k; 6.2-sol/medium 13, 16/2, 87 s, 78k; 6.2-sol/low 10, 9/5, 55 s, 61k; 6-luna/high 3.5, 4/1, 95 s, 78k. Both pre-registered verdicts were "keep", each failing one secondary gate only: 6.2-sol/medium on wall time (1.45× against a 1.25× gate), 6.2-sol/low on invalid extras (5 against luna's 1+2; all five were reasoned design disputes such as a residual window the spec already accepts, none fabricated). The user waived both secondary gates on 2026-11-18: Critical and Required move to 6.2-sol/medium, Optional and unspecified move to 6.2-sol/low. Moving Critical overrides the pre-registered "Critical stays" rule and is part of the same user decision (Critical has no separate fixture and is inferred from the same run). A second A/B replicate was run because 6.2 missed one ground truth that 6.1 caught in round one (the pre-registered borderline rule): over both rounds B averaged 12.5 against A's 11, no ground truth was caught by A and missed by B, extras confirmed valid averaged 17 against 3.5 (invalid 1.5 against 0), and wall time across both rounds was 1.32× — switch confirmed. Luna/high recalled only 23% on its first real-diff measurement, so as a fallback it is "better than no review", not an equivalent. The 6.2 base instructions write locations as Markdown links with absolute paths instead of plain `path:line`; the `--json` event fields the zero-verification detector depends on (`command_execution`, `aggregated_output`, `exit_code`) are unchanged in 0.169.0.

**codex-decide and the codex-advisor mod (2026-11-18, user decision, unmeasured).** Neither was covered by the replay above, which measures defect recall, not decision or advice quality. The user chose to switch both directly and judge the change in everyday use instead of running a separate measurement. `codex-decide.sh` now uses the same table as diff mode: Critical, Required and unknown severity → `gpt-6.2-sol` / medium (fallback `gpt-6.1-sol` / medium); Optional / Nit / FYI → `gpt-6.2-sol` / low (fallback `gpt-6-luna` / high). Unknown severity stays on the Required tier there, unlike diff review, because its answer decides whether work may proceed. The advisor mod (`~/.claude/mods/codex-advisor`, machine repo) moves `gpt-6.1-sol` → `gpt-6.2-sol` at its existing medium effort; it has no fallback, so a refusal of the model surfaces as FAILED. To revert, restore the previous constants in both files and their tests. Since 1.53.0 every `codex-decide.sh` call, whatever its exit code, appends one row to `~/.claude/cache/codex-decide-usage.tsv` (`CODEX_DECIDE_LOG`; time, exit code, model/effort, fallback flag, and a fixed `detail` code such as `missing_fields:<field>`), so the observation no longer depends on reading background completion notices: `bash scripts/codex-usage.sh --since <date>` prints the exit-code summary.

**Doc mode** (`--kind spec` and `--kind plan`, 2026-12-04 owner ruling; gpt-6.2 is **unmeasured** on documents):

| Source severity | Codex model / effort | Legacy fallback |
|---------------------|----------------------|-----------------|
| any severity, or unspecified | `gpt-6.2-sol` / medium | `gpt-6.1-sol` / medium |
| with `--hard`: critical | `gpt-6-astra` / high | `gpt-6.2-sol` / medium |
| with `--hard`: required | `gpt-6-astra` / medium | `gpt-6.2-sol` / medium |
| with `--hard`: optional / nit / fyi / unspecified | `gpt-6-astra` / low | `gpt-6.2-sol` / medium |

**2026-12-04 doc mapping (user decision, not a measurement).** Owner, verbatim: 「codex 的用量超過，幫我檢討使用量不可以過量使用，優先使用 sol medium，astra 保留給真正困難的問題，而不是每次都使用。」 Every `--kind plan` consultation used to go to astra regardless of severity; now doc mode defaults to sol / medium for both kinds and all severities, and astra is reachable only through `--hard` (neither the primary nor the fallback picks it otherwise). Diff mode has no astra path and `--hard` there is exit 2. In the seven days before the ruling (`codex-usage.sh --since 2026-11-27`) the ledger shows 596 `codex-review.sh` calls and 30.8M uncached input tokens. By uncached input: diff mode at required severity (sol / medium, 464 calls) 25.0M or 81%, diff optional (sol / low, 82 calls) 2.7M, astra plan reviews (23 calls) about 1.5M or 5%. So the volume problem is the number of calls (393 review lines, the longest asked 6 times), not mainly the unit price: the cap bounds long lines, and "review only the HEAD you deliver, combine what one call can cover" targets the call count; neither effect is measured yet. Moving plan reviews off astra removes the most expensive unit price. Revert by restoring the previous constants and their tests.

#### When to pass --hard

`--hard` is the caller's judgement that the question is **truly difficult**; severity alone never qualifies. Pass it only when at least one holds, and say which in the Cross-Check Log line:

1. The change is about **cross-version or cross-service deployment ordering** (a contract gains a field the consumer fail-closes on, mixed old/new builds, migration order). This is the one axis astra caught and the 5.6 tiers missed on the 2026-09-07 fixture.
2. The **same plan or spec has had two sol rounds** and a material question is still unresolved. The `--hard` round is the third one and counts against the doc cap.
3. The **owner asks for it**.

Not a reason: the document is long, the severity is critical, or the change feels important.

**(History) 2026-10-28 mapping — real-diff replay overrides the 10-27 fixture result.** User principle: whether to switch models is decided by measurements on *our own* usage, not on external reviews or a synthetic fixture. Eight real diff reviews from 10-08..10-26 that `gpt-6.1-sol` had completed and whose findings were later adopted and fixed (Go ×2, TS ×3, PHP, Python, shell; 15 adopted findings as ground truth) were rebuilt at their head commit and replayed once per arm through one frozen copy of `codex-review.sh` differing only in the Required model, then blind-scored. Thresholds were written before the run (`C:/Users/markh/codex-effort-results/2026-10-28-replay/PREREG.md`). Result: sol/medium recalled 11/15, terra/medium 8/15 (T ≤ S−2 → revert Required; terra recall 53% < 60% → revert Optional too). Terra read about half the input and ran ~2.5× faster (16–25 s vs 41–66 s); whether its misses are caused by the shallower reading was not analysed. It did report more extra findings confirmed valid on reading (5 vs 2), but the ground truth comes from sol's own past output and so favours sol — that bias is why terra's extras are reported, not scored. Terra becomes the legacy fallback for Critical, Required and Optional because terra/medium is the only second choice with real-scenario data; the Optional pair (luna/high primary, terra/low fallback) has fixture data only and is **unmeasured on real diffs**. Limits: n=1 per case. The 10-27 paragraph below is kept as the record of how far a synthetic fixture can diverge from real use.

**(Superseded 2026-10-28 — see above.)** **2026-10-27 mapping (local measurement; user asked for a price/capability balance and authorized the change).** `gpt-6.1-terra` (released 2026-10-26; API list price $1 / $5 per 1M, about half of `gpt-6.1-sol`, ten times `gpt-6-luna`) was run on the same planted 8-defect fixture with the frozen 2026-10-08 S0 prompt (only the work-root path rewritten), codex 0.164.0 with today's isolation flags, 3 runs per cell, round-robin, blind-scored against the 2026-10-08 rubric. Same-day controls were re-run because the client and flags had changed since 10-08. Recall medians: terra/low 8 (8,8,8), terra/medium 8 (8,8,8), terra/high 8 (7,8,8), sol/medium 7 (8,7,7), luna/high 6 (6,6,6). The deployment-ordering defect B6 was caught 9/9 by terra versus 1/3 by sol and 0/3 by luna. Cost per review at API prices: terra ~$0.027–0.030, sol ~$0.065, luna ~$0.006; wall time terra 38–44 s, sol 59 s, luna 45 s. Terra's effort level barely moved its token use. The thresholds were fixed before the run: terra beat luna by ≥1 defect without being slower, so Optional and the unspecified fallback move to terra/low; terra also caught B6, so Required moves to terra/medium at about half sol's cost. **Critical deliberately stays on sol**: sol is near the ceiling on this fixture and only B6 discriminates, which is not enough evidence to downgrade the highest-risk tier. Fallbacks follow the "different model, measured quality" rule: Critical → terra/medium, Required → sol/medium, Optional → luna/high. `codex-decide.sh` and the codex-advisor mod were **not** changed — this fixture measures defect recall, not decision quality. Limits: one Go fixture, n=3, defects concentrated in auth and contract changes; plan/doc reviews were not measured on terra. Data: `C:/Users/markh/codex-effort-results/2026-10-27/`.

**(History) 2026-10-08 mapping (local measurement + user decision).** On the planted 8-defect fixture, 3 runs per cell with a pre-registered rubric: `gpt-6.1-sol/medium` recall median 8 (25.8k uncached, 64 s) vs `/low` 7 (13.6k, 51 s — misses the deployment-ordering defect B6, 0/3 vs 2/3), so Required moves low→medium (weak evidence, p=0.24; cost ~13 s and ~400 output tokens). `gpt-6-luna/max` vs `/high`: same recall (6), but max took 2.8× the wall time and 4.6× the output, ranges not overlapping — every luna tier and fallback moves max→high. Prompt variants (single stopping condition, verbatim quote per 【已讀】) showed no distinguishable effect on 6.1-sol, so the prompt is unchanged. Every call now passes `-c features.memories=false`: with memories on, codex injects ~7.3k chars of Memory block and luna read `~/.codex/memories/MEMORY.md` (outside the work root) in 5/9 runs. The user retired gpt-5.6 entirely (minimum gpt-6) the same day: Optional now falls back to `gpt-6-astra/low` (a different model from its luna primary; 8/8 at low on 09-07).

**(History) 2026-10-05 mapping (user decision, not a local measurement; the fixture was re-run on `gpt-6.1-sol` on 2026-10-08, see above).** Critical and Required move from `gpt-6-sol` to `gpt-6.1-sol` (released 2026-09-29; OpenAI states near-astra capability at one fifth of astra's price, cached input half of `gpt-6-sol`'s), each one effort step lower (high→medium, medium→low). Every legacy fallback except Optional's becomes `gpt-6-luna` / max; Optional keeps `gpt-5.6-luna` because falling back from luna to luna is no fallback. Two consequences carried knowingly: Critical no longer falls back to astra (the only tier that caught B6's deployment-ordering axis on 09-07), and the recall tables below describe the **previous** tiers — the 8-defect fixture has not yet been re-run on `gpt-6.1-sol`.

**(History) 2026-09-23 mapping (user decision).** Critical and Required both move to `gpt-6-sol`, differing only in effort; Optional moves to `gpt-6-luna`. `gpt-6-astra` is kept for the **planning stage** — every `--kind plan` consultation uses it regardless of severity, to round out the plan's coverage; severity only picks its effort. Spec (`--kind spec`) consultations stay on the severity mapping. Re-measured on the same 8-defect fixture, this time with the current v3 access note and with `GROUND-TRUTH.md` **removed from the copy codex reviews** (codex can read any file under the work root in its read-only sandbox, so leaving the answer key there would make recall meaningless):

| Model / effort | recall | uncached in | output | sec |
|---|---|---|---|---|
| `gpt-5.6-terra` / high (old Required, control) | 7/8 | 30,615 | 5,557 | 131 |
| `gpt-6-sol` / medium (new Required) | 7/8 | 21,267 | 2,459 | 69 |
| `gpt-6-sol` / high (new Critical) | 7.5/8 | 29,905 | 3,832 | 106 |
| `gpt-6-luna` / max | 6.5/8 | 42,164 | 14,342 | 305 |

`sol/medium` matches `terra/high` at half the wall time and ~30% less uncached input. `sol/high` scored half of B6 (it saw "any non-empty hash passes") but, like every non-astra tier on 09-07, **not** the deployment-ordering consequence — that axis is still astra-only, which is why Critical's legacy fallback was astra rather than a 5.6 model until 2026-10-05. `luna/max` was slowest, most verbose, rated SQL injection and a nil-deref panic as Optional, and missed the TOCTOU. `terra/high` scored 7.5/8 on 09-07 and 7/8 here (B6's security angle went unmentioned this time): half a defect of drift between two runs of the same pair is the noise floor at n=1.

**Legacy fallback (added 2026-09-23; client-version gate removed 2026-10-08).** The server refuses a model the account's staged rollout has not reached (or a retired model) with the 400 `not supported when using Codex with a ChatGPT account`; a newly released model can also be refused with `Selected model is at capacity` (matched by `codex-review.sh` since 2026-10-27 and by `codex-decide.sh` since 2026-11-18). When that model-unavailable message comes back, `codex-review.sh` and `codex-decide.sh` re-run the call **once** on the tier's fallback model, fresh (a resumed session belongs to the other model). Only that message class triggers it — quota, network and crash failures keep their RATE_LIMITED / FAILED paths, because swallowing them would turn "no review happened" into "reviewed with the old model". Every fallback is announced on stderr when it happens; `codex-review.sh` also marks it in the final `完成(...)` line (`已退回舊模型`), while `codex-decide.sh` marks it only on its `共識成立` line (`【已退回舊模型】`). **Environments using this flow always run the latest codex client (user decision, 2026-10-08)**, so the scripts no longer read `codex --version` or keep per-model client floors, and no compatibility path for old clients is maintained; a stale client simply gets the server refusal and the runtime fallback. On this machine two `CODEX_HOME`s (`~/.codex` and the one Orca injects) can still drift apart; the user-config repo's `~/.claude/scripts/memory-session-context.sh` (not part of this plugin) prints `<codex-version-drift>` at session start when their `current` versions differ — fix it by reinstalling, not in the scripts.

**(History, 2026-09-07.)** **Why Critical moved to `gpt-6-astra`/low (measured 2026-09-07, not extrapolated).** Method: one Go diff (7.6 KB) with 8 planted defects across three difficulty tiers — visible in the diff alone / needs the surrounding file's logic / needs cross-file or cross-version reasoning — sent to each tier once with the identical prompt, scored by hand against the known answer key. Zero false positives everywhere; the whole spread is recall.

| Model / effort | recall | uncached in | output | tool round-trips | sec | rel. price |
|---|---|---|---|---|---|---|
| `gpt-5.6-sol` / medium (was Critical) | 7/8 | 19,362 | 3,900 | 7 | 106 | 1.00 |
| `gpt-5.6-terra` / high (Required) | 7.5/8 | 25,701 | 6,153 | 7 | 135 | 0.56 |
| `gpt-6-astra` / low | **8/8** | 12,425 | 1,447 | 7 | 67 | 1.04 |
| `gpt-6-astra` / medium | 8/8 | 14,338 | 1,402 | 5 | 66 | 1.12 |
| `gpt-6-astra` / xhigh | 8/8 (deepest) | 17,717 | 3,134 | 8 | 113 | 1.58 |

The defect both 5.6 tiers missed is the one this codebase pays most for: a contract gains a required field and the consumer fail-closes on it unconditionally, so any producer still on the old build gets a blanket 401 the moment deployment order slips. `sol` and `terra` both saw that line but only from the "any non-empty string passes, so it proves nothing" angle — neither reached the deployment-ordering consequence. Every astra tier got it; `xhigh` went further and noticed the *old* handler's `DisallowUnknownFields` makes **both** upgrade orders incompatible. So astra is not buying strictness, it is buying the cross-version / cross-service timing axis — exactly the seam-defect class in the user's AGENTS.md (formerly CLAUDE.md) rule 9.

Cost is near-parity (1.04x) because astra needs fewer round-trips and reads the right files first try, so its *uncached* input is the lowest of the three despite the highest unit price. Within astra, raising effort bought depth on that one timing axis rather than extra findings — so `low` is the default and `xhigh` is for changes that *are themselves* a cross-service contract or deployment-order change.

**How much weight this table carries.** Each cell is **one run** against **one** 8-defect fixture. A 7/8-vs-8/8 gap at n=1 is inside sampling noise, so read the recall column as "no tier was obviously worse", not as a measured ranking — the honest claim is that astra/low is *at least as good* at near-identical cost, which is enough to justify the switch given it is trivially reversible (one line in this file). The cwd finding below rests on much stronger evidence (four models, six calls, no exceptions). The fixture and its answer key are kept at `C:\Users\markh\codex-effort-fixture` so this can be re-run with more samples, or against a new model, without rebuilding it.

**(Superseded 2026-09-23 — kept as history; see the mapping table above.)** **Required deliberately stayed on `terra`/high.** It scores 7.5/8 at 0.56 relative price, and Required is 69% of real call volume against Critical's 21% (measured over 246 consultations, 14 days). Moving it too would take astra calls from ~26/week to ~111/week — disproportionate weekly-limit exposure for half a defect. Re-check `codex-usage.sh` before revisiting this.

**(History, 2026-08-07 → 2026-09-22; the current mapping is the table above, which keeps one model — `gpt-6.1-sol` since 2026-10-05 — for Critical and Required and separates them by effort.)** The ladder walks the **model** down with severity (sol → terra → luna) and walks **effort** up to compensate. The previous mapping put both Critical and Required on the flagship's most expensive tiers (`sol/max`, `sol/high`), which was the dominant token cost. Caveat carried knowingly: `gpt-5.6-luna` is the nano tier — extra reasoning effort does not buy it flagship-level review depth, so anything that might actually matter should be called `required` or above, not left on luna. The unspecified-severity fallback now lands on that same bottom rung (it used to be the flagship): omitting `--severity` no longer buys a deep review, it buys the shallowest one. The script still prints a warning on omission — treat that warning as a caller bug to fix, not as a default to lean on.

**Effort ceilings per model** (source: the model catalog bundled in codex 0.146.0 — `supported_reasoning_levels` per slug, not a blog post; several third-party write-ups get this wrong):

| Model | Supported efforts | Default |
|---|---|---|
| `gpt-5.6-sol` | low, medium, high, xhigh, max, **ultra** | low |
| `gpt-5.6-terra` | low, medium, high, xhigh, max, **ultra** | medium |
| `gpt-5.6-luna` | low, medium, high, xhigh, max | medium |
| `gpt-6-astra` | low, medium, high, xhigh, max, ultra † | not established |
| `gpt-6-sol` | medium, high ‡ | not established |
| `gpt-6-luna` | high, max ‡ (high measured 2026-10-08) | not established |
| `gpt-6.1-sol` | low, medium, high, xhigh, max, ultra § | low § |
| `gpt-6.2-sol` | low, medium, high, xhigh, max, ultra ¶ | low ¶ |
| `gpt-6.2-astra` | low, medium, high, xhigh, max, ultra ¶ | low ¶ |

‡ 2026-09-23: only the levels listed were actually run (each against the full review fixture, codex 0.156.1). Other levels were **not** probed — third-party write-ups claim Luna tops out at `max` and Sol offers `ultra`, but that is not verified here. (The 0.160.0 catalog read on 2026-10-05 lists `gpt-6-sol` as low…ultra and `gpt-6-luna` as low…max.)

§ 2026-10-05: read from the `models_cache.json` catalog fetched by codex 0.160.0 (`supported_reasoning_levels` / `default_reasoning_level`), not run level by level.
¶ 2026-11-18: read from the codex 0.169.0 catalog; only 6.2-sol low and medium were actually run (real-diff replay). Context window per catalog: 6.2-sol 500k, 6.2-astra 272k.

† The astra row is **server-probed, not catalog-read** (2026-09-07): each value was sent in a minimal `codex exec` call and none was rejected. That proves the server accepts the parameter, *not* that each level behaves distinctly — `ultra` in particular was never exercised on a real review here, so treat it as untested rather than endorsed. The five levels below it were each run against the full review fixture (see the recall table above).

So `luna/max` is luna's ceiling — `ultra` is not a valid setting there. `ultra` exists on sol *and* terra (it is not sol-exclusive), but it spawns parallel subagents and burns quota fast, which runs against the point of this mapping — do not reach for it without deciding the cost is worth it. Note the CLI does not validate effort against this catalog locally: an unsupported pair is sent to the server, so a bad combination surfaces as a request error at consultation time, not at call time.

Doc mode skips the base-branch / empty-diff gates; outside a git repo it continues with `--skip-git-repo-check` (sandbox is read-only — codex merely loses repo context). A missing `--doc` file or contradictory flags is a caller bug → exit 2, loud (environment gaps SKIP with exit 0, never blocking). The current mapping assumes the latest codex client (user decision, 2026-10-08 — no old-client support) plus the account's rollout of each model; a model the account cannot use falls back once to the tier's fallback model (see "Legacy fallback" above). Note the catalog is filtered by client version: a model missing from an old client's `models_cache.json` may still be available to the account. Self-skips when codex is absent/unauthorized.

**One thing the prompt has to say on Windows, or every tier pays for it** (measured 2026-09-07 across four models, six calls, no exceptions): codex's shell cwd is `C:\`, **not** the `--cd` working root. Every model's first command used a relative path and every one of them failed. Strong models burned 2-4 round-trips discovering `Get-Content -LiteralPath '<abs>'` for themselves; `terra` gave up after two, wrote "the working root is denied by the sandbox" into its reply, and answered the whole review from inference — recall fell from 7.5/8 to 2/8 with a complete-looking output, a convergence question, and exit 0. `access_note` (policy version 3) now states the cwd caveat, gives the absolute-path form, and explicitly says a denied/not-found result means the path spelling, not a missing read permission. **Update 2026-12-09:** a 2026-12-04 check of codex 0.173.0 found the shell already running in the `--cd` root with a relative read succeeding (one sample), so policy version 5 softens the claim to "may not be the working root; don't rely on it" while keeping the absolute-path form and the misattribution warning unchanged.

## Codex payload cost & telemetry (v1.17.0)

The model ladder above decides the **per-token price**. It says nothing about **how many tokens you send**, and measurement showed that was the dominant term: over 2026-08-20~24 the script ran 129 times, 107 of them diff mode with no round counting at all (median gap between calls on one branch: 5.0 minutes — i.e. per fix, not per round). One plan document was consulted 12 times in 52 minutes while its payload grew 4,929 → 26,758 characters, because each round's `## Cross-Check Log` entry was written back into the same file and the whole file was resent: 181,335 characters sent for a 26,758-character document.

Four mechanisms now bound that, all in `scripts/codex-review.sh`:

| Mechanism | What it does | Where it shows |
|---|---|---|
| Round ledger | counts consultations per review line (repo/mode/target) | non-blocking `超限警示` above the cap: doc 3, diff 2 |
| Payload trim | doc: only the last Cross-Check Log round; diff: excludes **build artifacts only** (`dist`/`build`/`vendor`/`node_modules`/minified/snapshots) | `已排除 N 字元未送出;其中建置產物: <files>` — never silent |
| Secret-shaped files | `.env*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `id_rsa*`, `id_ed25519*` are withheld from the payload **and** flagged | `警示: 本次變更含疑似機密檔案,內容【未送出】也【未被複查】: <files>` |
| Dedup | refuses to send content identical to the previous round | `SKIP: 送出內容與上一輪...完全相同` |
| Session resume | **off by default**; when enabled, inside `CODEX_RESUME_TTL` (default **30s**, tightened from the 1500s originally planned — see the measurements below) resumes the same session and sends only the delta | header `resume(<id>) delta A/B 字元` |

**Why resume is off by default.** Codex sets `prompt_cache_key = session_id` and 0.148.0 exposes no override, so a fresh `codex exec` can never reuse the previous round's payload at the cached rate — resume is the only cache lever that exists. It also turns out to be unusable at the cadence reviews actually run at. Measured on `gpt-5.6-luna`:

| gap since previous round | session | input | cached | uncached | hit |
|---|---|---|---|---|---|
| — | fresh | 15,348 | 9,984 | 5,364 | 65.1% |
| 25 s | resume | 16,219 | 15,104 | **1,115** | **93.1%** |
| 100 s | resume | 17,004 | 9,984 | 7,020 | 58.7% |

At 25 s the history is cached and uncached input drops 79%. At 100 s only the static prefix is still cached, and because resume re-sends the history *including the previous assistant reply*, it costs ~30% **more** than a fresh call. The observed real-world gap between consultations is ~5 minutes, i.e. always in the losing region — so `CODEX_REVIEW_RESUME` defaults to `0`. Set it to `1` only for back-to-back rounds seconds apart (which is the per-fix pattern this release is trying to discourage). When enabled, each review line self-corrects: a resume round whose hit rate lands under 80% halves that line's resume window for next time.

Three things these measurements rule out, so nobody re-litigates them:

**(a) Payload layout / prefix alignment is not the problem.** The obvious hypothesis — that the short static instruction block (150–300 tokens, under the 1,024-token minimum) sits between the cached system prefix and a volatile payload, so nothing of ours ever forms a cacheable prefix — was tested directly: two **fresh** calls five seconds apart sharing an identical ~15,900-token prefix, differing only in a one-line tail. Both returned `cached_input_tokens: 9,984` — the system block and nothing else. A perfectly aligned, far-over-threshold identical prefix cached **zero** of our content. Reordering the payload (stable files first, changed files last) would therefore buy nothing.

**(b) Keeping a codex CLI process alive does not help.** The 100 s call resumed the session successfully and produced a coherent continuation, and still missed — the cache is server-side, not process-local.

**(c) A long-lived process saves no re-sending either.** Round 2's input ≈ round 1's input + round 1's output + delta, so codex re-sends the full history every turn; it does not use server-side conversation storage.

Taken together the operative rule is: **the same `prompt_cache_key` (i.e. the same session, i.e. resume) is a necessary condition for any of our content to cache, and even then the window is tens of seconds.** The always-warm 9,984-token block is codex's own system+tools prefix, shared by every codex user — not something a caller can earn.

**The constraint that makes resume work when it works:** it only turns *history* into cached input; the new message is always full price. A resume round must therefore send a **delta**, never the full payload. Do not "simplify" that away.

**Lockfiles are deliberately NOT excluded.** They were, in the first cut, purely for payload size. Codex's own cross-check flagged that as a supply-chain blind spot and it was right: the lockfile is where the resolved versions, transitive dependencies and integrity hashes live, so a clean manifest says nothing about whether the lockfile was tampered with. "We don't know whether it changed" is not the same as "it doesn't need review". Verified after the change: a planted `left-pad@0.0.0-evil` with `integrity: sha512-SUSPICIOUS` was caught on the first real run. A project that genuinely cannot afford its lockfile churn can add it to `CODEX_REVIEW_EXCLUDE` itself — that is an explicit, local decision, not a silent default. Setting the variable **replaces** the default list wholesale (there is no append form) and its entries are **newline-separated**; to keep the defaults, copy them in and add the lockfile line. Every caller-supplied entry that excludes nothing triggers a warning (entries identical to a default line are exempt), because a space-separated list silently collapses into one pathspec that matches nothing — that happened twice.

**Secret-shaped files are withheld but never silent.** Two rules apply at once and they point in opposite directions: don't ship key material to an external service, and a `.env`/`*.pem` showing up in a diff is itself a violation worth surfacing. So those paths are kept out of the payload *and* reported loudly, rather than quietly dropped.

**Dedup is independent of resume.** The payload snapshot is written and compared on every call regardless of `CODEX_REVIEW_RESUME`; sending content identical to the previous round is refused outright. Turning resume off must not turn that off.

**Telemetry.** `codex exec --json` is used because human mode prints only `tokens used <total>` with no cached/input split — without the split there is no hit rate to speak of. Each call (including `FAILED` and `RATE_LIMITED`, which still burn input tokens) appends a row to `$CODEX_REVIEW_LOG` (default `~/.claude/cache/codex-review-usage.tsv`): `sent_chars, input_tokens, cached_input_tokens, output_tokens, reasoning_tokens, cache_hit_pct, session_mode, round, status, rc`. Read it with `bash scripts/codex-usage.sh [--since YYYY-MM-DD]`. **Track uncached input (`input − cached`), not total input** — that is the number that is actually billed at full rate.

**Security note.** `codex exec resume` has no `-s/--sandbox` flag (0.148.0), so the resume branch passes `-c sandbox_mode="read-only"` explicitly. A user `config.toml` may carry e.g. `[windows] sandbox = "elevated"`; leaving the sandbox to the environment on an unattended review call is a fail-open. Verified by the header codex prints for that call: `sandbox: read-only`. (Note `--strict-config` does **not** validate `-c` overrides — it only rejects unknown fields in `config.toml`, so it is not evidence that the key took effect; the header is.)
