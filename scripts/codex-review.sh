#!/usr/bin/env bash
# codex-review.sh — eng-flow 的 OpenAI Codex 跨家族交叉複查
#
# 兩種模式(互斥):
#   diff 模式(預設): code review 收尾的第二意見。第一輪(Claude / eng-flow 五軸)review
#        完成、該輪所有 required/critical 已修正後,對本分支相對 base 的「整體 diff」
#        跑一次非互動 codex review。純第二意見,不自動改 code。
#   doc 模式(--doc + --kind): 規劃設計階段的共議(co-design)。對 mao-brainstorm 的
#        design spec 或 mao-plan 的 implementation plan 跑一次共同設計諮詢;多輪收斂
#        狀態由呼叫端維護在文件尾端「## Cross-Check Log」小節。
#   兩者皆唯讀,腳本不改 repo 內任何檔(狀態與遙測只寫 $CODEX_REVIEW_STATE / $CODEX_REVIEW_LOG,
#   finding 帳本只寫 $CODEX_REVIEW_FINDINGS_LOG,見「成本治理」第 6 點)。
#   codex 子程序用審查專用 CODEX_HOME(CODEX_REVIEW_HOME,預設 ~/.codex-review;不存在就沿用原本的
#   home,設成空字串停用;一次性設定: CODEX_HOME=~/.codex-review codex login)。細節見下方「審查專用」段。
#
# 收斂機制:
#   每次諮詢的 prompt 都要求 codex 在回覆末尾附單獨一行「收斂問句:<最關鍵的一個未決問題>」
#   (已無足以改變產出的問題則「收斂問句:無」)。是否續輪由呼叫端(Claude)每輪判斷——
#   問句重複已處置議題、超出文件/變更範圍、或回答後不會改變產出,就收斂停止;續輪必須讓
#   未決集合變小。
#   【2026-12-04 擁有者裁定: Codex 有週用量上限,不可過量使用】同一條複查線預設上限
#   diff 模式 2 輪(MAX_ROUNDS_DIFF)、doc 模式 3 輪(MAX_ROUNDS_DOC)。只有 diff 模式可以自行加
#   【一輪】(合計 3),而且只在前一輪有新的 Required／Critical 且已全部修完時;doc 模式不自行加輪
#   (3 輪仍有新必修就是全域規則「修審三輪」的停點)。再超過只有使用者能決定。diff 另有一個不佔
#   輪數的例外: 計數輪次結束後,交付 HEAD 因併 main、CI 修正等又有沒複查過的差異,交付契約要求的
#   那一次差異補審照做(--base <上次審過的 commit>)。超過上限時本腳本印「超限警示」,
#   【不硬擋】: 腳本看不到前一輪的 finding 是否修完,硬擋會誤擋合法的那一輪。
#   細則見 references/model-routing.md 的「Convergence protocol」。
#
# Rate limit: 若 codex 回報用量/額度上限,印 RATE_LIMITED 並 exit 0。該次諮詢視為未發生
#   ——呼叫端不得重試、不為它補記 Cross-Check Log 的「### Round」(doc 模式),直接繼續
#   後續動作;下次需要諮詢時照常再呼叫本腳本。被擋的那次不推進輪數、不覆蓋 payload 快照。
#
# 依「來源嚴重度」選模型(嚴重度由呼叫端提供,腳本不自行分診):
#   複查深度應與風險相稱。嚴重度是【輸入】——
#     diff 模式: 第一輪五軸 review 對本次變更判定的最高原始嚴重度
#     doc  模式: Claude 對該設計/計畫的風險自評(規則見 mao-brainstorm / mao-plan skill)
#   現行映射(嚴重度用語同 mao-review taxonomy):
#   diff 模式(DIFF_* 常數,見下方【2026-11-18 真實 diff 重放(gpt-6.2)】):
#     critical          -> gpt-6.2-sol   / medium 退路 gpt-6.1-sol   / medium
#     required          -> gpt-6.2-sol   / medium 退路 gpt-6.1-sol   / medium
#     optional/nit/fyi  -> gpt-6.2-sol   / low    退路 gpt-6-luna    / high
#     未傳/未知         -> gpt-6.2-sol   / low    退路 gpt-6-luna    / high
#   doc 模式(--kind spec 與 plan,不分嚴重度;DOC_* 常數):
#     全部              -> gpt-6.2-sol   / medium 退路 gpt-6.1-sol   / medium
#   doc 模式加 --hard(HARD_* 常數;只在呼叫端判定「真正困難」時帶,判準見
#   references/model-routing.md 的「When to pass --hard」):
#     gpt-6-astra / critical=high、required=medium、其餘=low,退路 gpt-6.2-sol / medium
#
#   【2026-12-04 擁有者裁定】原話:「codex 的用量超過，幫我檢討使用量不可以過量使用，優先使用
#   sol medium，astra 保留給真正困難的問題，而不是每次都使用。」→ doc 模式(plan 原本一律 astra、
#   spec 依嚴重度)全部改為 gpt-6.2-sol/medium,astra 改成 --hard 明確選用;沒有 --hard 時主模型與
#   退路都不會選到 astra。6.2 在 doc 上仍【未實測】,這是裁定,不是量測結果。
#   下方各日期段落是歷史紀錄,描述當時的映射,不是現行值。
#
#   【2026-11-18 真實 diff 重放(gpt-6.2)】codex-cli 0.169.0,同 8 題(標準答案 15 條),凍結 eng-flow
#   1.49.2 腳本、只差模型,四組各 1 次、拉丁方輪替、兩位評分者盲評(2 題重疊,無 >0.5 分歧);
#   預登錄與數據在 C:/Users/markh/codex-effort-results/2026-11-18-replay-62/:
#     gpt-6.1-sol/medium  召回 11    額外成立 3   不成立 0  中位 60 秒  未快取 input 中位 7.4 萬
#     gpt-6.2-sol/medium  召回 13    額外成立 16  不成立 2  中位 87 秒  未快取 input 中位 7.8 萬
#     gpt-6.2-sol/low     召回 10    額外成立 9   不成立 5  中位 55 秒  未快取 input 中位 6.1 萬
#     gpt-6-luna/high     召回 3.5   額外成立 4   不成立 1  中位 95 秒  未快取 input 中位 7.8 萬
#   預登錄判定兩項都是「維持」:6.2-sol/medium 只卡耗時(1.45 倍 > 1.25 倍門檻),6.2-sol/low 只卡
#   不成立數(5 > 1+2;5 條都是規格已接受的設計窗口或防禦性建議)。使用者 2026-11-18 裁定放寬兩個
#   次要門檻:critical／required 換 6.2-sol/medium、optional 與未指定換 6.2-sol/low。critical 跟著換
#   推翻了預登錄「critical 不改」的規則,是同一次使用者裁定(critical 沒有獨立測資,與 required 同批推論)。
#   6.2 第一輪漏掉 1 條 6.1 抓到的 GT,依預登錄補跑第二輪 A/B:兩輪平均召回 B 12.5 對 A 11、
#   A 抓到而 B 漏掉的 GT 0 條、額外成立 17 對 3.5、不成立 1.5 對 0,兩輪合計耗時 1.32 倍 → 確認切換。
#   luna/high 在真實 diff 上只有 23% 召回,這是它第一次在真實 diff 上測,所以退路只當「有總比沒有好」。
#   doc/spec 與 plan 沒測,維持原映射。codex-decide 與 codex-advisor mod 未測,同日由使用者裁定
#   直接改用 gpt-6.2-sol、以日常使用觀察(decide 映射見該檔,與本檔 DIFF_* 同表)。
#
#   【2026-10-28 真實 diff 重放】(使用者原則:換不換以我們的實際應用場景實測為準,合成測資不算)
#   10-08～10-26 間由 sol 完成、finding 後來被採納並修掉的 8 次真實複查(Go 2、TS 3、PHP、Python、
#   shell 各 1;標準答案 15 條),在同一 head 狀態以同一份腳本、只差模型各重跑 1 次,盲評;
#   門檻事先寫在 C:/Users/markh/codex-effort-results/2026-10-28-replay/PREREG.md:
#     gpt-6.1-sol/medium    召回 11/15  額外 finding 成立 2   41～66 秒  input 約 21 萬～44 萬
#     gpt-6.1-terra/medium  召回  8/15  額外 finding 成立 5   16～25 秒  input 約 14 萬～23 萬
#   → T ≤ S−2,required 改回 sol;terra 召回 53% < 60%,optional 也改回 10-27 前的 luna/high。
#     退路改用 terra(terra/medium 是唯一有真實場景數據的次選;optional 的 terra/low 與 luna/high
#     都只有合成測資數據,真實 diff 上未測)。下方 10-27 合成測資的結論(terra 8 對 sol 7)
#     在真實 diff 上沒有重現:terra 讀得少(input 約一半)、快 2.5 倍;漏判是否源於讀得少未分析。
#     限制:每題 n=1;標準答案來自 sol 當時的輸出,天然偏向 sol(terra 額外成立的 5 條不計分)。
#     doc --kind plan   -> gpt-6-astra  / 依嚴重度 critical=high、required=medium、其餘=low
#                          退路 gpt-6-luna / high(使用者裁定:astra 留給計畫階段補全面性)
#
#   【2026-10-27 實測】同一份 8 缺陷測資與凍結的 2026-10-08 S0 prompt(只換工作根路徑),
#   codex 0.164.0、現行隔離旗標,每格 3 次、依序輪流、盲評(數據在
#   C:/Users/markh/codex-effort-results/2026-10-27/;成本以 API 單價換算,本機走訂閱額度,只作相對比較):
#     gpt-6.1-terra/low     recall 中位數 8 (8,8,8)  B6 3/3  未快取 20.3k  output 1.3k  44 秒  約 $0.030
#     gpt-6.1-terra/medium            8 (8,8,8)     3/3          17.7k         1.3k  38 秒  約 $0.027
#     gpt-6.1-terra/high              8 (7,8,8)     3/3          18.5k         1.4k  39 秒  約 $0.028
#     gpt-6.1-sol/medium              7 (8,7,7)     1/3          20.2k         1.5k  59 秒  約 $0.065
#     gpt-6-luna/high                 6 (6,6,6)     0/3          29.0k         3.5k  45 秒  約 $0.006
#   【以下結論已被 2026-10-28 真實 diff 重放推翻,映射已改回;保留作合成測資與真實場景落差的紀錄】
#   → 依事先定的門檻:Terra 比 Luna 多 ≥1 且不更慢,optional 改 terra;Terra 也抓到 B6,required
#     改 terra(約 sol 的一半成本、快約 20 秒)。critical 刻意維持 sol:這份測資 sol 已近天花板、
#     只有 B6 有鑑別力,單一測資不足以讓最高風險檔降級。terra 的 effort 對 token 幾乎沒影響,
#     optional 取 low、required 取 medium 留餘裕。限制:單一 Go 測資、n=3、植入缺陷集中在認證／契約。
#
#   【2026-10-08 實測】植入 8 缺陷測資(C:/Users/markh/codex-effort-fixture),每格 3 次、評分表
#   事先預登錄(數據在 C:/Users/markh/codex-effort-results/2026-10-08/,記憶
#   codex-review-model-constraint-experiment):
#     gpt-6.1-sol/medium  recall 中位數 8   未快取 25.8k  output 1.6k   64 秒
#     gpt-6.1-sol/low                 7          13.6k         1.2k   51 秒  (最難的 B6 0/3 對 2/3)
#     gpt-6-luna/max                  6          39.1k        16.5k  171 秒
#     gpt-6-luna/high                 6          30.3k         3.6k   61 秒
#   → required 由 low 升 medium(只多約 13 秒與 400 output,換回 B6 類;證據偏弱 p=0.24,取保守側);
#     luna 一律 max→high(recall 相同、耗時 1/2.8、output 1/4.6,範圍不重疊)。
#   同一輪也驗證:把讀檔指示改成「單一完成條件」或要求【已讀】附逐字原文,對 6.1-sol 無可辨別
#   效果,所以 prompt 不動。luna 的「無重大遺漏」不等價於 sol(sol 12/12 次 ≥7、luna 9/9 次 ≤6.5)。
#
#   【2026-10-05 改用 gpt-6.1-sol 的依據】使用者裁定,不是本機實測的結果。官方(2026-09-29 DevDay)
#   宣稱 6.1-sol 接近 astra 的能力、單價為 astra 的五分之一、cached input 比 6-sol 便宜一半。
#   effort 各降一階(critical high→medium、required medium→low)同屬裁定;下方 8 缺陷測資
#   當時尚未對 6.1-sol 重跑,所以下表的 recall 數字描述的是舊檔位(2026-10-08 已重跑,見上)。
#   --severity 未傳/未知 -> fallback gpt-6-luna / high 退路 gpt-6.1-sol / low
#                            (對齊最低一級:沒說嚴重度就不燒旗艦額度;腳本仍印警告要求呼叫端補傳,
#                            別靠 fallback 過日子。退路 2026-10-08 使用者裁定由 astra/low 改 sol/low;
#                            主模型 2026-10-27 隨 optional 改 terra/low、10-28 隨 optional 改回 luna/high)。
#   「退路」= 伺服器以「模型不可用」拒絕主模型(帳號 rollout 未輪到、模型下架)時改用的模型,機制見映射表下方。
#
#   【2026-09-23 改用 gpt-6-sol 的依據】沿用下方 09-07 的同一份 8 缺陷測資,但這次 prompt 取自
#   現行 access_note(v3,含絕對路徑指示),且測資副本【移除了 GROUND-TRUTH.md】——codex 在沙箱內
#   讀得到工作根任何檔案,答案檔留在原處它 ls 一下就能看到,recall 就沒有意義。各跑一次:
#     模型/effort          recall  未快取in  output  秒
#     gpt-5.6-terra/high    7/8    30,615    5,557  131   (舊 required,對照組)
#     gpt-6-sol/medium      7/8    21,267    2,459   69   (新 required)
#     gpt-6-sol/high        7.5/8  29,905    3,832  106   (新 critical)
#     gpt-6-luna/max        6.5/8  42,164   14,342  305   (SQLi 與 nil panic 被降成 Optional、漏 TOCTOU)
#   sol/medium 與 terra/high 抓到的一樣多,時間減半、未快取 input 少三成。sol/high 的 B6 只看到
#   「任意字串都能通過」的安全面(半分),【沒有看到部署時序面】——那一軸仍是 astra 獨有(見下),
#   所以當時 critical 的退路選 astra(2026-10-05 起改為 luna,見映射)。terra/high 在 09-07 是 7.5/8、這次 7/8,差在 B6 的
#   安全面這次沒提:同一組合兩次差半分,樣本數 1 的雜訊就是這個量級,判讀時別把半分當訊號。
#
#   【critical 改用 gpt-6-astra/low 的依據】(2026-09-07 實測,非推測)。方法: 一份植入 8 個
#   已知缺陷的 Go diff(7.6KB,難度分三層:單看 diff 可見 / 需讀本檔邏輯 / 需跨檔或跨版本時序
#   推理),同一份 prompt 對各檔位各跑一次,人工比對 recall 與誤報。全部零誤報,差異只在 recall:
#     模型/effort        recall  未快取in  output  往返  秒    相對單價
#     gpt-5.6-sol/medium  7/8    19,362   3,900    7   106   1.00  (原 critical 檔位)
#     gpt-5.6-terra/high  7.5/8  25,701   6,153    7   135   0.56  (現 required 檔位)
#     gpt-6-astra/low     8/8    12,425   1,447    7    67   1.04
#     gpt-6-astra/medium  8/8    14,338   1,402    5    66   1.12
#     gpt-6-astra/xhigh   8/8    17,717   3,134    8   113   1.58  (B6 的分析最深,見下)
#   兩邊都漏掉的那一個(B6)是「契約新增必填欄位卻在消費端無條件 fail-closed」——舊生產端不送
#   該欄位就全面 401,部署順序一顛倒即全區斷線。sol/medium 與 terra/high 都只從「任意字串都能
#   通過、證明不了韌體」的安全角度看它,沒有觸及部署時序;astra 全檔位都抓到,xhigh 更進一步指出
#   舊版 handler 的 DisallowUnknownFields 會讓【兩個方向的升級順序都存在不相容窗口】。
#   換言之 astra 買到的不是「更嚴格」,是【跨版本/跨服務時序】這一軸——正好是本專案最貴的缺陷類。
#   成本幾乎持平(1.04x)的原因: astra 往返少、一次讀到位,未快取 input 反而比另兩者低。
#   【沒有把 required 也換掉】: terra/high 7.5/8 只要 0.56 單價,而 required 佔實測呼叫量的
#   69%(critical 只佔 21%)。全換會讓每週 astra 呼叫從約 26 次跳到約 111 次,weekly limit 風險
#   不成比例。要調這裡之前先看 codex-usage.sh 的實際週用量。
#
# 成本治理(2026-08-24 新增,起因: 實測 5 天內被呼叫 129 次、diff 模式 107 次全無輪次計數):
#   1. 遙測 — 改用 `codex exec --json` 取 turn.completed 的 usage,每次呼叫(含 FAILED /
#      RATE_LIMITED)在 $CODEX_REVIEW_LOG 追加一列 TSV,含 cache hit rate。人類模式只印
#      `tokens used <總數>`,沒有 cached/input 拆分,所以無法用來量快取。報表: codex-usage.sh
#   2. payload 瘦身 — doc 模式只附最後一輪 Cross-Check Log(舊行為整份重送,實測讓 payload
#      在 12 輪內從 4,929 長到 26,758);diff 模式排除產生物/鎖檔並回報排除了什麼。
#   3. 輪次 ledger — 每條複查線(repo/模式/目標)記錄輪數,超過上限印【非阻斷】超限警示。
#      上限見「收斂機制」;ledger 閒置超過 CODEX_ROUND_RESET 秒歸零,協議上的上限不因此歸零。
#   4. 去重 — 同一工作根、同一比較基底下,送出內容與上一輪完全相同就 SKIP,不送。
#   5. session resume — TTL 內續用同一 session 只送 delta,讓歷史變成 cached input
#      (實測未快取 input 4,929 → 863)。【預設關閉】: 快取窗口實測只有數十秒,真實 review
#      節奏落在窗口外時 resume 反而更貴。CODEX_REVIEW_RESUME=1 開啟。去重不受此開關影響。
#      ★ resume 只讓【歷史】變 cached,新訊息永遠全價 ⇒ resume 輪一定要送 delta,不能送全文。
#   6. finding 帳本(2026-12-10 新增) — 每次走到 `完成(…)` 收尾,把 codex 的回覆全文連同 metadata
#      附加一列 JSON 到 $CODEX_REVIEW_FINDINGS_LOG(預設 ~/.claude/cache/codex-review-findings.jsonl),
#      供每週挖「同一形狀的 finding 在不同 PR 重複出現」。只有 `完成(…)` 寫;RATE_LIMITED、FAILED、
#      SKIP_DEDUP、TOO_LARGE 都不寫(複查沒發生)。零查證(OK_NOVERIFY: shell 全部啟動失敗,或發現行
#      全標【推論】)照寫但 verify=noverify,不得當成已查證的 finding 挖。
#      欄位: ts(UTC ISO8601)、repo、mode(diff|doc)、base(diff 模式為 --base;doc 模式為 --doc 的
#      文件路徑)、head(git rev-parse HEAD 完整 sha,不在 repo 時為空字串)、severity、model、effort、
#      round(數字)、verify(ok|noverify)、redaction(ok)、reply(【遮蔽後】的回覆全文;中文原樣保存,
#      控制字元依 JSON 跳脫)。
#      秘密遮蔽(2026-12-11,擁有者裁定「存，但寫入前遮蔽秘密，遮蔽失敗只存固定欄位」): 回覆寫入前先過
#      redact_secrets: 含秘密關鍵字(password、token、secret、api key、authorization 等,不分大小寫)的行
#      整行換成 [REDACTED:line](擁有者 2026-12-11 裁定「一行只要出現關鍵字就整行遮掉」);私鑰區塊、雲端
#      金鑰(AWS/Google/GitHub/GitLab/Slack/Stripe/npm/sk-)、JWT、Bearer/Basic token、URL 帳密、email、
#      電話依格式換成 [REDACTED:<類別>]。遮蔽失敗(指令錯誤、
#      結果不是合法 UTF-8)時該列只有 ts、severity、round、locations(回覆裡的 檔案:行號)與
#      redaction=failed,不寫回覆與其他自由文字。遮蔽是規則式、一定會漏,所以搭配下面的 0600 與 90 天清除。
#      環境變數: CODEX_REVIEW_FINDINGS=0 關閉;CODEX_REVIEW_FINDINGS_LOG 覆寫路徑;
#      CODEX_REVIEW_FINDINGS_TTL_DAYS 保留天數(預設 90,0=不清),每次寫入時順手清掉超過期限的列。
#      回覆可能含程式碼片段(遮蔽漏掉的秘密也在內): 只放本機 cache(檔案 0600、新建的父目錄 0700),
#      不進 git、不上傳。
#      寫帳本是盡力而為: 任何失敗只在 stderr 印一行注意,不改變離開碼與 `完成(` 那一行。
#
# 用法: bash codex-review.sh --severity <critical|required|optional|nit|fyi> [--base <branch>]
#        bash codex-review.sh --severity <...> --doc <path> --kind <spec|plan> [--hard]
#        --base 省略時自動偵測(origin/HEAD → main → master);--doc 與 --base 互斥。
#        --hard 只用於 --doc: 改用 gpt-6-astra(預設是 gpt-6.2-sol/medium)。astra 保留給真正困難的
#        問題,判準見 references/model-routing.md 的「When to pass --hard」;diff 模式傳它是 exit 2。
#
# 前置: 使用此 flow 的環境一律保持 codex client 最新版(2026-10-08 使用者裁定),腳本不做
#        client 版本判斷、也不為舊版留相容路徑。帳號須已 rollout 該模型;伺服器以「模型不可用」
#        拒絕時退回該檔位的退路一次(機制見映射表下方)。【模型目錄依 client 版本過濾】:
#        舊 client 的 models_cache.json 裡沒有某模型,不代表帳號沒有它(2026-10-05 實測)。
#        判別「有沒有某模型權限」最省的方法: 一次極小呼叫
#          printf 'reply OK' | codex exec -m gpt-6.1-sol --sandbox read-only --skip-git-repo-check -
#        通了就有(實測固定開銷約 15k tokens,可忽略)。
#
# 結束碼: 環境缺失(codex 未裝/未授權、diff 模式不在 repo) → 印提示並 exit 0(不阻斷);
#          用量/額度上限 → 印 RATE_LIMITED 並 exit 0(不阻斷、不重試、不計 round);
#          諮詢失敗(codex 非正常結束,或跑了但零輸出) → 印 FAILED 並 exit 1;
#          送出前就做不下去(輸入過長、暫存檔建不出來) → 印 FAILED 並 exit 1;
#          呼叫端合約錯誤(--doc 檔不存在、參數矛盾) → exit 2(顯錯,不可靜默)。
#
# FAILED 與其他 exit 0 分支的差別(刻意): 前面幾種都是「已知且已判定的狀況」,呼叫端照著
#   訊息處置即可;FAILED 是「複查根本沒發生」。舊版無論 codex 回什麼都印「完成」,呼叫端
#   因此以為複查過了——假成功比直接報錯危險得多,所以這一種給非零結束碼。
#   實測(codex 0.144.5): 非信任目錄 → exit 1、stdout 0 bytes、stderr 只有
#   "Not inside a trusted directory and --skip-git-repo-check was not specified."
set -uo pipefail

# 複查本身要用的暫存檔建不出來就結束,不退回可預測的檔名: 共享暫存目錄裡別人可以先建好同名檔(或指向
# 別處的連結)並保留寬權限,腳本照寫進去就是覆寫掉別的檔,或把 diff／payload／回覆交給對方。
# (finding 帳本的暫存檔另有處理: 建不出來只是不記帳,不影響已完成的複查。)
tmp_fail() {
  echo "[codex-review] FAILED: 無法建立暫存檔(檢查 TMPDIR 是否可寫、磁碟是否已滿)——複查沒有發生,呼叫端不得視為已複查。" >&2
  exit 1; }

# --- 嚴重度 → 模型/effort 映射(集中一處,要調策略只改這裡) ---
# doc 模式(spec 與 plan): 不分嚴重度一律同一組(2026-12-04 擁有者裁定,見檔頭)。
DOC_MODEL="gpt-6.2-sol";           DOC_EFFORT="medium"
DOC_LEGACY_MODEL="gpt-6.1-sol";    DOC_LEGACY_EFFORT="medium"
# --hard(只限 doc 模式): astra 的唯一入口。不帶旗標時任何路徑(含退路)都不得選到 astra。
HARD_MODEL="gpt-6-astra"
HARD_LEGACY_MODEL="gpt-6.2-sol";   HARD_LEGACY_EFFORT="medium"   # astra 被拒時退回預設的 sol
# diff 模式(2026-11-18 真實 diff 重放＋使用者裁定,見檔頭)。
DIFF_CRIT_MODEL="gpt-6.2-sol";     DIFF_CRIT_EFFORT="medium"
DIFF_REQ_MODEL="gpt-6.2-sol";      DIFF_REQ_EFFORT="medium"
DIFF_LOW_MODEL="gpt-6.2-sol";      DIFF_LOW_EFFORT="low"
DIFF_FALLBACK_MODEL="gpt-6.2-sol"; DIFF_FALLBACK_EFFORT="low"
DIFF_CRIT_LEGACY_MODEL="gpt-6.1-sol";    DIFF_CRIT_LEGACY_EFFORT="medium"
DIFF_REQ_LEGACY_MODEL="gpt-6.1-sol";     DIFF_REQ_LEGACY_EFFORT="medium"
DIFF_LOW_LEGACY_MODEL="gpt-6-luna";      DIFF_LOW_LEGACY_EFFORT="high"
DIFF_FALLBACK_LEGACY_MODEL="gpt-6-luna"; DIFF_FALLBACK_LEGACY_EFFORT="high"

# --- 各檔位的退路模型(2026-09-23 新增) ---
# 為什麼要有: 伺服器會以同一句 400「not supported when using Codex with a ChatGPT account」
# 拒絕帳號尚未 rollout 的模型(或已下架的模型)。這時改用該檔位的退路重跑一次。
# 2026-10-08 起環境一律保持 codex client 最新版(使用者裁定),client 版本不再是考量,
# 退路只為 rollout/下架而設;選退路的原則是「與主模型不同、且有實測品質」。
# 退回只發生在【模型不可用】這一類錯誤;額度、網路、codex 崩潰照原路徑走 RATE_LIMITED/FAILED,
# 絕不被退回機制吞掉(否則「複查沒發生」會被偽裝成「用舊模型複查過了」)。
# 現行的退路常數在上面的映射表(DOC_LEGACY_*、HARD_LEGACY_*、DIFF_*_LEGACY_*)。
# --- 以下是歷史(描述 2026-12-04 以前 doc 模式的退路,該組常數已移除) ---
# 2026-10-05 使用者裁定: critical/required/plan 的退路一律 gpt-6-luna;2026-10-08 依實測 effort
# 由 max 降為 high(見檔頭)。optional 的主模型本身就是 luna,退到自己等於沒有退路;同日使用者
# 裁定 gpt-5.6 全面退出(最低 gpt-6),optional 改退 gpt-6-astra/low(09-07 同一份測資 8/8)。
# (被取代的舊安排: critical 退 astra/low——09-07 實測唯一抓到跨版本時序缺陷 B6 的檔位;
#  required 退 5.6-terra/high;plan 退 5.6-sol 同 effort。)
# 2026-10-27(使用者授權依實測調整): critical 退 terra/medium(同測資 8 對 luna 6);required 主模型
# 改 terra 後退回原主模型 sol/medium;optional 主模型改 terra 後退回原主模型 luna/high。
# 2026-10-28 真實 diff 重放後主模型改回(見檔頭):required 退 terra/medium、optional 退 terra/low——
# terra/medium 召回 8/15 不夠當主模型,但它是唯一有真實場景數據的次選。optional 退路取 low 是沿用
# 10-27 合成測資「terra 的 effort 幾乎不影響召回」,terra/low 本身【未在真實 diff 驗證】;
# optional 主模型 luna/high 也一樣只有合成測資數據(6/8),真實 diff 上未測。
# --- 歷史段結束 ---

# --hard 的 effort: low 起跳,因為 09-07 實測 astra/low 已經 8/8,再往上買到的是推理深度
# 而不是覆蓋率;astra 單價高,嚴重度高才加深(high 檔位要有理由)。
hard_effort_for() {
  case "$1" in
    critical) echo "high" ;;
    required) echo "medium" ;;
    *)        echo "low" ;;
  esac
}

# 模型不可用類錯誤。刻意只收這幾種形態,不收泛用的 400/invalid_request——那會把 prompt 太長、
# 參數錯誤之類的真失敗也吞進退回路徑,讓一個該修的呼叫端錯誤被舊模型掩蓋。
# 2026-10-27 加「Selected model is at capacity」: gpt-6.1-terra 發布隔天,required 複查以
# turn.failed「Selected model is at capacity. Please try a different model.」整輪 FAILED。
# 伺服器明說要換模型,改用退路模型完成複查是實際發生的複查,不是把失敗偽裝成成功;
# 額度用盡(RATE_LIMITED)是另一種訊息,不在此列。
MODEL_UNAVAILABLE_PAT="not supported when using Codex with a ChatGPT account|minimal_client_version|model_not_found|does not exist or you do not have access|Selected model is at capacity"
MAX_ROUNDS_DOC=3               # 同一條複查線的預設上限(2026-12-04 擁有者裁定要壓 Codex 用量)。
MAX_ROUNDS_DIFF=2              # 超過即印「超限警示」(不硬擋,見 header「收斂機制」)。

# --- 成本治理(2026-08-24 新增;全部可用環境變數覆寫,預設值即建議值) ---
# 背景(實測,非推測): 2026-08-20~24 五天內本腳本被真實執行 129 次,其中 diff 模式 107 次
# (83%),單一 session 最高 17 次、中位間隔 5.0 分鐘——即「每修一處就複查一次」,正是協議
# 禁止的用法;而 diff 模式當時完全沒有輪次計數,所以沒有任何一次被看見。
# 另一筆: 某份 plan 52 分鐘內 12 輪,payload 從 4,929 字元長到 26,758(每輪把新增的
# Cross-Check Log 連同全文再送一次),累計送出 181,335 字元 = 6.8x 冗餘。
CODEX_REVIEW_STATE="${CODEX_REVIEW_STATE:-$HOME/.claude/cache/codex-review}"   # ledger + payload 快照
CODEX_REVIEW_LOG="${CODEX_REVIEW_LOG:-$HOME/.claude/cache/codex-review-usage.tsv}"  # 用量遙測
# resume 預設【關閉】——理由是實測,不是保守。codex 的 session 歷史快取窗口遠短於文件講的
# 30 分鐘 exact TTL(那個數字描述 API 端的 prompt cache,不等於這裡觀察到的行為):
#     間隔  25s → cached 15,104/16,219 = 93.1%(命中歷史)
#     間隔 100s → cached  9,984/17,004 = 58.7%(只剩靜態 prefix,歷史沒命中)
#     fresh 基線                        = 64.7%
# 窗口之外 resume 會把歷史【連同上一輪的回覆】全額重送,實測比 fresh 貴約 30%。而真實的
# review 節奏(實測中位間隔 5 分鐘)幾乎永遠落在窗口外,預設開啟只會讓事情變差。
# CODEX_REVIEW_RESUME=1 可開啟,適用「連續兩輪相隔數十秒」——諷刺的是那正是本次要勸阻的
# per-fix 複查用法;開啟後仍有 per-line 的 TTL 自我校正兜底。
CODEX_REVIEW_RESUME="${CODEX_REVIEW_RESUME:-0}"
CODEX_REVIEW_FORCE="${CODEX_REVIEW_FORCE:-0}"   # 1=略過「與上一輪相同」的去重攔截,強制重問同一份內容
CODEX_RESUME_TTL="${CODEX_RESUME_TTL:-30}"        # 秒。上界由上面的實測夾出(25s 命中、100s 沒命中)
CODEX_WARN_CHARS="${CODEX_WARN_CHARS:-60000}"     # 軟性大小警示(硬守門是 1M,實務上等於沒有)
CODEX_ROUND_RESET="${CODEX_ROUND_RESET:-21600}"  # 秒。距上次諮詢超過這個間隔就視為新的一輪 review,輪數歸零(預設 6 小時)
CODEX_REVIEW_STATE_TTL_DAYS="${CODEX_REVIEW_STATE_TTL_DAYS:-7}"  # payload 快照保留天數,0=不清理
# finding 帳本(說明見檔頭「成本治理」第 6 點與 record_findings)
CODEX_REVIEW_FINDINGS="${CODEX_REVIEW_FINDINGS:-1}"   # 0=不寫帳本
CODEX_REVIEW_FINDINGS_LOG="${CODEX_REVIEW_FINDINGS_LOG:-$HOME/.claude/cache/codex-review-findings.jsonl}"
CODEX_REVIEW_FINDINGS_TTL_DAYS="${CODEX_REVIEW_FINDINGS_TTL_DAYS:-90}"  # 帳本保留天數,0=不清理

# diff 模式排除清單: 只排除【建置產物】—— 它們佔 diff 體積但幾乎不帶 review 價值。
# 測試檔【刻意不排除】(prompt 第一軸就含測試覆蓋)。
# lockfile 也【刻意不排除】(2026-08-24 codex 交叉複查指出): lockfile 才記錄實際解析到的
# 版本、transitive dependency 與 integrity hash,manifest 乾淨不代表 lockfile 沒被動過。
# 把它排掉等於在供應鏈這一軸開盲點,而「不知道有沒有被動」與「確認不需要審」是兩件事。
# 專案若真的受不了 lockfile 的 diff 體積,自行把它加進 CODEX_REVIEW_EXCLUDE。注意設定它會【整份取代】預設清單
# (沒有附加的寫法);要保留預設就把下面的預設清單整份抄進去再加一行——與預設逐字相同的條目不做「沒命中」檢查。
# 【必須帶 ,glob】: 沒有 glob magic 時 git 的 `**/` 不匹配根層檔案——實測
# `:(exclude)**/package-lock.json` 排得掉 sub/package-lock.json 卻排不掉根目錄那份。
# 【以換行分隔】(下方以 IFS=換行 切開)。呼叫端自己設定時,每一條都必須排掉至少一個變更檔,
# 否則印警示(2026-11-11 用空白分隔五條規則,整串變成一條什麼都比不到的 pathspec,送出量是預期的
# 3.5 倍而無任何提示——同一錯誤第二次發生,記憶擋不住,改由腳本把關)。預設清單不檢查: 多數 repo 本來就沒有 dist/vendor。
CODEX_REVIEW_EXCLUDE_GIVEN="${CODEX_REVIEW_EXCLUDE+1}"
CODEX_REVIEW_EXCLUDE_DEFAULT=':(exclude,glob)**/*.min.*
:(exclude,glob)**/dist/**
:(exclude,glob)**/build/**
:(exclude,glob)**/vendor/**
:(exclude,glob)**/node_modules/**
:(exclude,glob)**/__snapshots__/**'
CODEX_REVIEW_EXCLUDE="${CODEX_REVIEW_EXCLUDE-$CODEX_REVIEW_EXCLUDE_DEFAULT}"

# 疑似機密的檔案【不送出,但要大聲講】。兩條規則同時成立:
#   (a) 不該把金鑰/憑證內容送給外部服務;
#   (b) 這種檔案出現在 diff 裡本身就是安全鐵律 #1(secrets 不進版控)的違反,必須被看見。
# 所以這一類是「排除 + 警示」,不是靜默略過。
CODEX_REVIEW_SECRET_EXCLUDE="${CODEX_REVIEW_SECRET_EXCLUDE-:(exclude,glob)**/.env
:(exclude,glob)**/.env.*
:(exclude,glob)**/*.pem
:(exclude,glob)**/*.key
:(exclude,glob)**/*.p12
:(exclude,glob)**/*.pfx
:(exclude,glob)**/id_rsa*
:(exclude,glob)**/id_ed25519*}"

# --- Rate limit 判定 ---
# pattern 取自 codex 0.144.x binary 內實際的使用者可見字串。刻意不涵蓋「接近但仍可用」
# 的字樣: "Approaching rate limits"、"Remaining usage on the ... usage limit"(額度查詢)、
# "Hide future rate limit reminders"(偏好設定)——那些不代表本次被擋。
# 429 / too many requests 只在 stderr 且 codex 非正常結束時採信: review 內容(stdout)
# 本來就可能提到這些字或剛好有行號 429,拿來當訊號會誤判。
# 成功短路(2026-08-04 兩次 dogfood 實測誤判後加入): codex exec 的 transcript 會回顯
# prompt+stdin 原文,當 diff/doc 內容本身含限制字樣(例如本腳本的 rate limit 測試
# fixture)時,成功的諮詢會被誤判成 RATE_LIMITED。rc=0 且 stdout 有實質內容(>=200 個
# 非空白字元)＝諮詢確實發生,不可能同時是被擋;唯一例外是「stdout 極短且全是限制訊息、
# exit 仍為 0」——那種真被擋的情況輸出遠小於門檻,仍會被 pattern 攔到。
RATE_PAT_STRICT="you'?ve (hit|reached) your usage limit|you have (hit|reached) your usage limit|reached your workspace credit limit|out of credits|quota exceeded|rate limit reached"
RATE_PAT_ERR_ONLY='too many requests|(^|[^0-9.])429([^0-9]|$)'
# 輸入過長判定(2026-08-12 實測誤判後新增): codex 對超過模型輸入上限的 payload 會在
# turn/start 就拒絕,錯誤形如
#   Error: turn/start failed: Input exceeds the maximum length of 1048576 characters.
#   (code -32602), data: {"input_error_code":"input_too_large","max_chars":...,"actual_chars":...}
# 這**不是**額度問題,是「這份 diff 永遠不會被複查,除非縮小範圍」——必須走 FAILED,
# 不可走 RATE_LIMITED(後者的處置是「直接繼續、下次再叫」,會讓呼叫端以為只是暫時被擋)。
TOO_LARGE_PAT='input_too_large|Input exceeds the maximum length'

is_rate_limited() {  # $1=codex exit code  $2=stderr 檔  $3=stdout 檔
  # 成功證據二選一(round 4 共議: 短版有效回覆「無重大遺漏+收斂問句:無」遠小於長度門檻,
  # 不能只看長度): (a) stdout 有行首收斂問句合約行——真回覆才會有,prompt 回顯裡它永遠
  # 在行中;(b) 實質輸出量(>=200 非空白字元)。兩者都再要求尾端 1000 bytes 無限制字樣
  # ——「回顯完 payload 之後才被擋、exit 仍 0」的情況,限制訊息必然落在尾端(round 3)。
  local out_sz
  out_sz="$(tr -d '[:space:]' < "$3" 2>/dev/null | wc -c)"
  if [ "$1" -eq 0 ]; then
    if grep -qE "^收斂問句[:：]" "$3" 2>/dev/null || [ "${out_sz:-0}" -ge 200 ]; then
      tail -c 1000 "$3" 2>/dev/null | grep -qiE "$RATE_PAT_STRICT" || return 1
    fi
  fi
  grep -qiE "$RATE_PAT_STRICT" "$2" "$3" 2>/dev/null && return 0
  [ "$1" -ne 0 ] || return 1
  # 輸入過長不是 rate limit(見 TOO_LARGE_PAT 說明),讓它落到 FAILED 分支。
  grep -qiE "$TOO_LARGE_PAT" "$2" 2>/dev/null && return 1
  # 寬鬆的 429 規則**先剔除看起來像 diff 的行**再比對,不對整份 stderr 套用。
  # 2026-08-12 實測誤判: codex 0.144.x 會把 transcript(含被回顯的整份 diff)寫到 stderr,
  # 於是 diff 裡任何一個 429 都會命中——實際觸發的是一行 hunk header
  # `@@ -303,18 +429,23 @@`（`+429,` 命中 `[^0-9.]429[^0-9]`)。原註解假設「stderr 不與
  # review 內容混流」,那個前提對這個 codex 版本不成立。
  # 刻意用「排除 diff 行」而非「要求 Error 前綴」: 後者會漏掉 codex 直接印
  # `HTTP 429 Too Many Requests` 這種沒有前綴的訊息(既有測試涵蓋),收窄不可改壞既有行為。
  grep -vE '^(@@|\+\+\+|---|diff --git|index [0-9a-f]+\.\.|[+-])' "$2" 2>/dev/null     | grep -qiE "$RATE_PAT_ERR_ONLY"
}

# --- 成本治理工具函式(離線可測,不碰 codex) ---
now_ts() {
  date +%s 2>/dev/null || echo 0
}

# ledger key: repo/模式/目標三者決定一條複查線。sha1sum 缺席時退 cksum(仍具決定性)。
# 非密碼學用途: 只是把三元組壓成穩定的檔名,不作完整性或認證憑據(安全鐵律 #3 不適用)。
state_key() {
  printf '%s|%s|%s' "$1" "$2" "$3" | { sha1sum 2>/dev/null || cksum; } | awk '{print $1}'
}

stream_sha() { { sha1sum 2>/dev/null || cksum; } | awk '{print $1}'; }  # stdin → 雜湊

# 刻意用 grep 讀而不 source: state 檔是本機快取,但不該存在「被當成 shell 執行」的路徑。
state_get() {  # $1=state 檔 $2=欄位名
  [ -f "$1" ] || return 0
  grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2-
}

# doc 模式: 全文,但 Cross-Check Log 只保留最後一輪。
# 為什麼: 每輪把新增的 log 連同全文再送一次,是實測到的 payload 膨脹主因(4,929→26,758)。
# 已處置議題的語意不靠重送舊 log 維持——prompt 已明說「已處置的仍視為已處置」。
trim_crosscheck_log() {  # $1=doc 路徑
  local doc="$1" ccl last total
  # 取【最後】一個匹配: 本 repo 的 skill 文件本身就會示範這個協議,取第一個會從正文中間裁掉。
  ccl="$(grep -n '^## Cross-Check Log' "$doc" 2>/dev/null | tail -1 | cut -d: -f1)"
  if [ -z "$ccl" ]; then cat "$doc"; return 0; fi
  total="$(awk -v s="$ccl" 'NR>=s && /^### Round /{n++} END{print n+0}' "$doc")"
  if [ "${total:-0}" -le 1 ]; then cat "$doc"; return 0; fi
  last="$(awk -v s="$ccl" 'NR>=s && /^### Round /{l=NR} END{print l+0}' "$doc")"
  sed -n "1,${ccl}p" "$doc"
  printf '\n> (前 %s 輪的 Cross-Check Log 已省略以節省 token;只附最後一輪。已處置的議題仍視為已處置。)\n\n' "$((total-1))"
  sed -n "${last},\$p" "$doc"
}

# diff 模式 resume delta: 依 `diff --git` 切檔,只送內容有變的檔案區塊。
# 未變更的檔案不重送——它們的完整內容已在 resume 的對話歷史裡(這正是 resume 划算的前提)。
# 【必須同時回報「本輪已消失」的檔案】: 上一輪存在、本輪已還原的檔案不會出現在本輪 diff,
# 若不明講,codex 的歷史裡那份舊 diff 仍然成立,它會依過期資訊給意見。
diff_delta_per_file() {  # $1=上一輪 diff 快照 $2=本輪 diff
  awk -v snapf="$1" '
    /^diff --git /{
      key=$0
      if (FILENAME==snapf) { if (!(key in oseen)) { oorder[++no]=key; oseen[key]=1 } }
      else                 { if (!(key in seen))  { order[++nk]=key;  seen[key]=1 } }
    }
    key=="" { next }
    { if (FILENAME==snapf) old[key]=old[key] $0 "\n"; else cur[key]=cur[key] $0 "\n" }
    function name(k,  n) { n=k; sub(/^diff --git a\//,"",n); sub(/ b\/.*$/,"",n); return n }
    function join(arr, cnt,   i, s) {
      s=""
      for (i=1; i<=cnt && i<=40; i++) s = s (s?", ":"") arr[i]
      if (cnt>40) s = s sprintf(" ...(共 %d 檔)", cnt)
      return s
    }
    END{
      for (i=1;i<=nk;i++) {
        k=order[i]
        if (cur[k]!=old[k]) printf "%s", cur[k]
        else un[++nu]=name(k)
      }
      for (i=1;i<=no;i++) { k=oorder[i]; if (!(k in cur)) gone[++ng]=name(k) }
      if (ng>0) printf "\n(以下檔案的變更【已還原】,不再屬於本次變更,先前輪次對它們的意見已不適用: %s)\n", join(gone, ng)
      if (nu>0) printf "\n(以下檔案自上一輪起未變更,完整內容已在本對話先前輪次中,不再重送: %s)\n", join(un, nu)
    }' "$1" "$2"
}

# --- codex 能力邊界宣告(三種 prompt 共用;2026-08-31 新增) ---
# 為什麼要明講: 實測 codex 0.148.0 在 `--sandbox read-only` 下讀得到工作根內任何檔案、本機
# 其他 repo 的絕對路徑、以及 git log/show/blame——三項都逐一驗過(含未列入 config.toml
# `[projects]` trust 清單的 repo)。但 diff 模式的 prompt 從來沒告訴它這件事(doc 模式一直
# 都有那句「你有唯讀檔案權限」),於是它把自己當成「只拿到一份 diff 的 reviewer」,給出未經
# 查證的推論,甚至回報「沒有 repo 存取權」。能力一直都在,缺的只是宣告。
# 網路則是真的沒有: sandbox 內連 api.github.com:443 被拒(「存取權限不足」),所以 gh / 任何
# HTTP 一律不可用。要開網路得降到 danger-full-access,那等於放棄唯讀保證——不做,改成
# 明確告訴它「需要遠端資料就講出來,由呼叫端取」。
# 【已讀】/【推論】標註是本次改動的重點: 沒有它,查證與臆測在輸出裡長得一模一樣,呼叫端無從
# 分辨哪幾條需要自己回頭核對(這正是 verification-must-discriminate 的形態)。
#
# 【讀取範圍是 prompt 層的約束,不是沙箱層的】(2026-08-31 使用者裁定 + 實測)。
# 裁定: codex 的用途是第二意見,不是由它來做分析——所以查證要是少數幾次目標明確的讀取。
# 動機是實測到的成本形態: 決定 input 的不是 payload 大小,是它讀了什麼、往返幾次。同一份
# 遙測裡 sent=756,561 與 sent=1,588 兩筆的未快取 input 幾乎相同(402,617 / 375,216);而某次
# 為了查證一個問題去翻 \$CODEX_HOME/sessions 的 rollout jsonl,總 input 衝到 398 萬。
# 【硬性機制實測不生效,不要再試一次】: codex 0.148.0 認得 `permissions.filesystem` config
# (--strict-config 通過,對照組的不存在 key 會報 unknown configuration field),但實際行為
# 【完全沒有改變】——設了 permissions.filesystem."<絕對路徑>"="deny" 之後 codex 照樣讀到那個檔。
# `codex exec` 也沒有 `-P/--permission-profile`(那是 `codex sandbox` 的旗標)。
# 所以「config 被接受」在這件事上沒有鑑別力,不可據以宣稱已限制。
# 順帶: CODEX_REVIEW_EXCLUDE 只過濾【送出的 diff】,對 codex 主動去讀什麼一樣無效。
# prompt 政策版本: access_note 的內容(能力宣告、讀取範圍、依據標註)每次【實質】變更就 +1。
# 用途只有一個,但很關鍵(2026-08-31 codex 複查抓到): resume 沿用舊 session 的對話歷史,而 resume
# 輪的 prompt 只說「規則同先前輪次」——若那個 session 建立於舊政策,新加的讀取限制在那一輪
# 【等於不存在】,而且外表完全看不出來。版本不符就退 fresh 重送全文。
# 【2026-09-07 加入路徑寫法宣告,版本 2 → 3】。實測發現(四個模型、六次呼叫,無一例外):
# codex 的 shell 工具目前目錄是 C:\,【不是】--cd 指定的工作根,所以 access_note 舊版第一句
# 「shell 工具的工作根是 <path>」是錯的,而模型會照著它下相對路徑指令 → 全數失敗。
# 觀察到的代價分兩層:
#   (a) 成本: 每個模型都要燒 2-4 次往返自己試錯繞出來(astra 試了三次才改用 Get-Content
#       -LiteralPath 絕對路徑),而往返正是未快取 input 的主要來源。
#   (b) 品質: gpt-5.6-terra 撞兩次就【放棄並錯誤歸因】,在回覆裡寫「工作根的讀取權限被沙箱
#       拒絕」,然後全篇改用【推論】作答——recall 從 7.5/8 掉到 2/8,但輸出格式完整、收斂問句
#       照附、exit 0,呼叫端完全看不出這次複查是空的。同一份 diff 換到不受阻的路徑就恢復正常。
#       (該次的阻礙來自 Windows sandbox 擋掉 AppData\Local\Temp\claude;但 cwd=C:\ 這件事
#        與那個阻礙無關,在正常 repo 位置一樣成立。)
# 所以宣告裡三件事缺一不可: cwd 不是工作根、讀檔用絕對路徑、以及「存取被拒不等於沒有讀取權」。
# 第三點是針對 (b) 那種錯誤歸因——它比讀不到本身更危險。
# v4(2026-10-08): 改送 -c features.memories=false。舊 session 的對話歷史可能已含 Memory 區塊
# 與讀 ~/.codex/memories 的結果,resume 沿用它就等於旗標沒生效——升版讓 resume 退回 fresh。
# v5(2026-12-09): 2026-12-04 夢境實查 codex 0.173.0 的 codex exec,shell 已在 --cd 工作根執行、
# 相對路徑讀檔成功(只有一例,見全域記憶 codex-shell-cwd-not-workroot)。「cwd【不是】工作根」
# 的斷言因此改成「不一定是、不要依賴」——宣告與事實不符比不宣告更糟。絕對路徑寫法與失敗歸因
# 兩段不變: 新舊版本下都正確,而且是 (b) 那種錯誤歸因的防線。
# v6(2026-12-14 項目 444 A): 審查專用 home 沒有使用者的 AGENTS.md,所以把其中對審查有用的兩件事
# (作答語言、安全鐵律)寫進 access_note。
# (同項目試過「讀取最多 3 批」,召回重放 15 條標準答案只中 11 條、低於門檻 12,已拿掉,不上線。)
PROMPT_POLICY_VERSION=6

access_note() {  # $1=工作根絕對路徑
  cat <<EOF
你在唯讀沙箱內執行。本次要審的工作根是:
  $1

【路徑寫法 — 先讀完這段再下第一個指令】(2026-09-07 實測寫入,見下方註解)
你的 shell 目前目錄【不一定】是上面那個工作根(Windows 上曾實測是 C:\\,也觀察過就在工作根;
兩種都可能遇到)。所以【不要依賴相對路徑】: 目前目錄不對時,
'internal/api/foo.go' 會被當成 'C:\\internal\\api\\foo.go' 而找不到。
讀檔一律用【絕對路徑】,把工作根整串接在前面:
  PowerShell : Get-Content -LiteralPath '$1/<相對路徑>'
  POSIX shell: cat '$1/<相對路徑>'
搜尋也一樣要把工作根當成明確的搜尋起點,不要靠目前目錄:
  rg -n '<pattern>' '$1'
不要靠 cd / Set-Location 切進工作根——它在某些環境會被拒絕,而那【不代表】你不能讀那些檔案。

【失敗的歸因】: 若指令回報「存取被拒 / Access denied / 找不到路徑 / cannot find path」,
那幾乎都是【路徑寫法】的問題,不是沙箱禁止你讀取。換成上面的絕對路徑寫法重試一次。
在真的用絕對路徑試過之前,【不得】判定自己沒有檔案存取權,更【不得】據此改用純推論作答
——那會產出一份看起來完整、實際上沒有任何查證的複查,比明講讀不到更糟。

【作答語言與安全鐵律】用台灣正體中文作答(技術術語、識別字、路徑保留原文)。認證/授權/驗證路徑上,
「還不知道」與「確認不需要」是兩件事: 無法判斷時一律 fail-closed,放行未知狀態的寫法要指出;
secrets 與個資不得進版控或 log。

【你的角色是第二意見,不是分析者】——查證的目的是確認手上這份待審內容,不是理解整個系統。
所以查證應該是【少數幾次目標明確的讀取】,不是遍歷或探索。

該讀(需要就直接讀,不要只憑片段推論):
  - 待審內容實際觸及的檔案,以及它們的直接呼叫端、被呼叫者、型別定義、既有測試與設定
  - git log / git show / git blame — 針對上述檔案取歷史脈絡
【不要】讀(與本次判斷無關,只會拖長往返並淹沒重點):
  - log、session/rollout 記錄、dump、快取、暫存、任何工具的內部狀態目錄
  - 建置產物與相依目錄(dist / build / out / node_modules / vendor / target)、二進位
  - 【未被待審內容觸及的】lockfile。注意: 待審內容裡若【有】lockfile 變更,那是供應鏈完整性的
    一部分,必須照常審——只有 repo 裡沒被動到的 lockfile 不必去讀
  - 大型資料檔(數十 KB 以上的 JSON/JSONL/CSV/fixture)——需要知道它的形狀就讀開頭幾行,不要整份讀
  - 工作根【以外】的路徑,除非本訊息明確給了那個路徑
禁止修改任何檔案。
你【沒有網路】: GitHub 遠端、gh 指令、任何 HTTP 都連不上。
需要上面範圍外的東西(遠端 PR 討論、上游 repo、未 fetch 的分支、某個大檔的完整內容)時,
【講出你需要什麼、為什麼需要】,由呼叫端取來給你,不要自己繞路去找,也不要拿猜測當依據下結論。

每一項發現都要標明依據,標在嚴重度後面:
  【已讀】= 你實際讀過相關原始碼/歷史確認過; 【推論】= 僅由送進來的片段推得、未經查證。
範圍內能查證的一律去查,不要用【推論】規避查證;查了仍無法確定就標【推論】並說明卡在哪裡。
EOF
}

# JSON 取數(只取第一個匹配;usage 物件是扁平的整數欄位,不需要 jq)
jnum() {
  printf '%s' "$1" | grep -o "\"$2\":[0-9]*" | head -1 | cut -d: -f2
}

# 用量遙測: 旁路寫檔,絕不影響任何判定路徑,寫不成也不能讓複查失敗。
# 為什麼連 FAILED / RATE_LIMITED 也要記: 沒發生的複查照樣可能已經燒掉 input token,
# 只記成功的會低估成本,而低估成本正是當初沒人發現用量失控的原因。
# 欄位轉義: 路徑含 tab/換行會把後續欄位整體位移,而 codex-usage.sh 全靠位置定址讀取。
tsv() { local v="$1"; v="${v//$'\t'/ }"; v="${v//$'\n'/ }"; printf '%s' "$v"; }
# 已完成的 command_execution 事件行(`codex exec --json` stdout)。只認結構不做全文比對,理由見下方
# 「結構化偵測」段;那段的啟動失敗偵測與 emit_telemetry 的指令計數共用它,所以定義在這裡。
shell_cmd_events() { # $1=JSONL 檔
  grep -E '"type"[[:space:]]*:[[:space:]]*"item\.completed"' "$1" 2>/dev/null \
    | grep -E '"type"[[:space:]]*:[[:space:]]*"command_execution"'
}
emit_telemetry() {  # $1=狀態(OK|OK_NOVERIFY|FAILED|RATE_LIMITED|SKIP_DEDUP|TOO_LARGE)
  local usage in_t cin_t out_t rea_t hit
  # JSON_FILE 要到呼叫 codex 前才建立,而去重 SKIP／送出前長度守門在那之前就會記遙測——
  # 沒有預設值時 set -u 會讓這兩條路徑以 unbound variable 崩潰(2026-10-12 實際踩到)。
  usage="$(grep -o '"usage":{[^}]*}' "${JSON_FILE:-/dev/null}" 2>/dev/null | tail -1)"
  in_t="$(jnum "$usage" input_tokens)";  cin_t="$(jnum "$usage" cached_input_tokens)"
  out_t="$(jnum "$usage" output_tokens)"; rea_t="$(jnum "$usage" reasoning_output_tokens)"
  : "${in_t:=0}" "${cin_t:=0}" "${out_t:=0}" "${rea_t:=0}"
  hit="$(awk -v a="$cin_t" -v b="$in_t" 'BEGIN{ if (b>0) printf "%.1f", a*100/b; else printf "" }')"
  # shell_cmds / shell_output_chars(2026-12-11 項目 444 G): `--json` 沒有逐請求事件,看不出一次審查發了幾次
  # 模型請求;但成本主要是「請求次數 × 固定前綴」加上讀進來的工具輸出(實測小 diff 的 input 有 58% 是前綴
  # 重送),這兩欄讓之後不必重跑就分得出是讀太多還是查太多次。指令數含啟動失敗的;字元數是
  # aggregated_output 在 JSON 裡【逸出後】的長度(\n 算 2),只作相對比較。沒有事件時兩欄是 0。
  local cmd_n=0 cmd_chars=0
  if [ -s "${JSON_FILE:-/dev/null}" ]; then
    cmd_n="$(shell_cmd_events "$JSON_FILE" | grep -c .)"
    cmd_chars="$(shell_cmd_events "$JSON_FILE" \
      | grep -oE '"aggregated_output"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' \
      | sed -E 's/^"aggregated_output"[[:space:]]*:[[:space:]]*"//; s/"$//' \
      | awk '{ n += length($0) } END { print n+0 }')"
  fi
  case "$cmd_n" in ''|*[!0-9]*) cmd_n=0 ;; esac
  case "$cmd_chars" in ''|*[!0-9]*) cmd_chars=0 ;; esac
  local header='ts	repo	mode	target	severity	model	effort	sent_chars	input_tokens	cached_input_tokens	output_tokens	reasoning_tokens	cache_hit_pct	session_mode	round	status	rc	shell_cmds	shell_output_chars'
  mkdir -p "$(dirname "$CODEX_REVIEW_LOG")" 2>/dev/null || true
  # 既有 log 的表頭是 17 欄的舊版時補一行新表頭(只補一次): 報表跳過任何一行表頭,不靠它定位,
  # 但人工讀 log 時要看得出後面的列多了兩欄。
  if [ ! -f "$CODEX_REVIEW_LOG" ] || ! grep -qxF "$header" "$CODEX_REVIEW_LOG" 2>/dev/null; then
    printf '%s\n' "$header" >> "$CODEX_REVIEW_LOG" 2>/dev/null || true
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo '?')" "$(tsv "$REPO_ROOT")" "$MODE_NAME" \
    "$(tsv "$LEDGER_TARGET")" "$SEV_SHOWN" "$MODEL" "$EFFORT" "${PAYLOAD_CHARS:-0}" \
    "$in_t" "$cin_t" "$out_t" "$rea_t" "$hit" "$SESSION_MODE" "$ROUND_NO" "$1" "${RC:-}" \
    "$cmd_n" "$cmd_chars" \
    >> "$CODEX_REVIEW_LOG" 2>/dev/null || true
}

# ledger 只在【複查確實發生】時更新。RATE_LIMITED 依協議「不計 round」,FAILED 是複查沒發生
# ——兩者都不得推進輪數,也不得覆蓋 payload 快照(否則下一輪會拿錯的基準算 delta)。
#
# payload 快照存的是完整 diff 或完整文件全文。它是本次改動唯一新增的長期明文副本
# (先前三個 mktemp 在 EXIT 全刪),所以: 目錄 0700、檔案 0600、並設保留期限自動清理。
# 寫入一律 tmp + mv(同目錄內 rename 是原子的),任一檔都不會被讀到半份。但兩個檔是兩次寫入: 同一條線
# 並行送審時可能交錯(state 屬 A、快照屬 B)。所以 state 記下本輪快照的雜湊(payload_sha),讀取端對不上
# 就當作沒有上一輪快照(不去重、不 resume)。
# 注意: chmod 在 Windows/MSYS 的 NTFS 上是 no-op(實測仍是 755/644),那裡靠的是使用者
#       profile 目錄本身的 ACL。這幾行是給 Linux/WSL/macOS 用的,不要當成跨平台保證。
persist_ledger() {
  local sid tmp
  mkdir -p "$CODEX_REVIEW_STATE" 2>/dev/null || true
  chmod 700 "$CODEX_REVIEW_STATE" 2>/dev/null || true

  # 保留期限清理: 過期的只清 payload(體積大且敏感),state 很小且是輪次判斷依據,留著。
  if [ "${CODEX_REVIEW_STATE_TTL_DAYS:-7}" -gt 0 ] 2>/dev/null; then
    find "$CODEX_REVIEW_STATE" -maxdepth 1 -name '*.payload' -type f \
         -mtime "+${CODEX_REVIEW_STATE_TTL_DAYS:-7}" -delete 2>/dev/null || true
  fi

  sid="$(grep -o '"thread_id":"[^"]*"' "$JSON_FILE" 2>/dev/null | head -1 | cut -d'"' -f4)"
  [ -n "$sid" ] || sid="$(grep -oE '^session id: [0-9a-f-]{36}' "$ERR_FILE" 2>/dev/null | head -1 | awk '{print $3}')"
  [ -n "$sid" ] || sid="$RESUME_ID"   # 抓不到就沿用;仍抓不到則留空 → 下一輪自動 fresh

  # resume 是否真的吃到歷史快取: fresh 的基線約 65%(只有靜態 prefix),命中歷史會到 90%+,
  # 沒命中則掉回 40% 上下。0.8 這條線把兩種情況分得很開,不需要更精細的判準。
  local u ci ii hint
  hint="$(state_get "$STATE_FILE" resume_ttl_hint)"
  case "$hint" in ''|*[!0-9]*) hint="" ;; esac
  if [ "$SESSION_MODE" = "resume" ]; then
    u="$(grep -o '"usage":{[^}]*}' "$JSON_FILE" 2>/dev/null | tail -1)"
    ci="$(jnum "$u" cached_input_tokens)"; ii="$(jnum "$u" input_tokens)"
    : "${ci:=0}" "${ii:=0}"
    if [ "$ii" -gt 0 ] && [ "$(( ci * 100 / ii ))" -lt 80 ]; then
      hint=$(( RESUME_AGE / 2 )); [ "$hint" -lt 10 ] && hint=10
      echo "[codex-review] 注意: 本輪 resume 沒吃到歷史快取(cached ${ci}/${ii})。這條複查線的 resume 窗口收窄為 ${hint}s。" >&2
    else
      hint=""   # 命中 → 清掉修正值,回到全域 TTL
    fi
  fi

  tmp="$STATE_FILE.$$.tmp"
  if { echo "rounds=$ROUND_NO"
       echo "last_ts=$(now_ts)"
       echo "session_id=$sid"
       echo "model=$MODEL"
       echo "effort=$EFFORT"
       echo "prompt_policy=$PROMPT_POLICY_VERSION"
       echo "repo_root=$REPO_ROOT"
       echo "base_sha=${MB:-}"
       echo "payload_sha=$(printf '%s\n' "$PAYLOAD" | stream_sha)"
       echo "codex_home=$RUN_CODEX_HOME"
       echo "hint_sha=${HINT_SHA:-}"
       [ -n "$hint" ] && echo "resume_ttl_hint=$hint"
       true
     } > "$tmp" 2>/dev/null; then
    chmod 600 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$STATE_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi

  tmp="$SNAP_FILE.$$.tmp"
  if printf '%s\n' "$PAYLOAD" > "$tmp" 2>/dev/null; then
    chmod 600 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$SNAP_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
}

# --- --hint-file: 呼叫端給的【定位資訊】(2026-12-14 項目 444 C) ---
# 目的是少花一批讀取在猜路徑與寬搜尋上(重跑量測: 猜錯路徑一次 10.4k 字元、寬搜尋一次 35k 字元)。
# 風險是錨定: 跨家族複查的價值在於獨立,第一輪的結論一旦進了 prompt,codex 只會在 Claude 看過的地方
# 打轉。所以格式本身就寫不進結論: 每行「欄位: 值」,路徑欄位不得含空白、symbol 只收 ASCII 識別字、
# focus 只收固定詞彙。違反格式是呼叫端錯誤 → exit 2(不靜默丟掉半份提示)。
# 路徑指向疑似機密檔一律拒絕: 提示會引 codex 去讀它,內容就送出去了(diff 的同類檔案本來就排除)。
HINT_MAX_BYTES=4000
HINT_MAX_LINES=60
HINT_FOCUS_WORDS='correctness|security|data-integrity|concurrency|compatibility|api-contract|performance|tests'
hint_fail() { echo "[codex-review] 錯誤: --hint-file $*" >&2; exit 2; }
hint_bad_path() { # $1=值 → 0=不可接受
  case "$1" in
    *[[:space:]]*|*\\*|/*|'~'*|[A-Za-z]:*) return 0 ;;
    ..|../*|*/..|*/../*) return 0 ;;
  esac
  [ "${#1}" -le 200 ] || return 0
  return 1
}
hint_secret_path() { # $1=值 → 0=疑似機密檔(與 CODEX_REVIEW_SECRET_EXCLUDE 的預設同一組名稱,不分大小寫)
  case "$(printf '%s' "${1##*/}" | LC_ALL=C tr 'A-Z' 'a-z')" in
    .env|.env.*|*.pem|*.key|*.p12|*.pfx|id_rsa*|id_ed25519*) return 0 ;;
  esac
  return 1
}
hint_in_root() { # $1=repo 相對路徑 → 0=父目錄的實體位置仍在工作根內(解析不了就不算)
  local root dir
  case "$1" in */*) ;; *) return 0 ;; esac
  root="$(cd -P -- "$REPO_ROOT" 2>/dev/null && pwd -P)" || return 1
  dir="$(cd -P -- "$REPO_ROOT/${1%/*}" 2>/dev/null && pwd -P)" || return 1
  case "$dir/" in "$root"/*) return 0 ;; esac
  return 1
}
load_hint_file() { # $1=路徑 → 把通過格式檢查的行放進 HINT_LINES
  [ -f "$1" ] || hint_fail "找不到 '$1'。"
  # 錯誤訊息只報行號、欄位、原因,不回印該行內容: 呼叫端可能誤貼憑證,而 stderr 常被收進 log。
  local size n=0 ln=0 line key val at
  size="$(wc -c < "$1" | tr -d '[:space:]')"
  [ "${size:-0}" -le "$HINT_MAX_BYTES" ] || hint_fail "超過 ${HINT_MAX_BYTES} bytes(實際 $size)——提示只放位置,不放內容。"
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln+1)); at="第 $ln 行"
    line="${line%$'\r'}"; line="${line#$'\xef\xbb\xbf'}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac
    [[ "$line" =~ ^([a-z]+):\ (.+)$ ]] || hint_fail "$at: 不是「欄位: 值」格式。"
    key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
    case "$key" in
      file|test|schema|skip)
        hint_bad_path "$val" && hint_fail "$at: $key 只收 repo 相對路徑(正斜線、無空白、無 ..)。"
        [ "$key" = "skip" ] || ! hint_secret_path "$val" || hint_fail "$at: $key 指向疑似機密檔,不得引 codex 去讀。" ;;
      symbol)
        printf '%s' "$val" | LC_ALL=C grep -qE '^[][A-Za-z0-9_.:#$<>()*/,-]{1,120}$' \
          || hint_fail "$at: symbol 只收識別字(ASCII、無空白)。" ;;
      focus)
        [[ "$val" =~ ^($HINT_FOCUS_WORDS)$ ]] || hint_fail "$at: focus 只收 ${HINT_FOCUS_WORDS}。" ;;
      *) hint_fail "$at: 不認得的欄位(可用: file／test／schema／symbol／focus／skip)。" ;;
    esac
    n=$((n+1))
    [ "$n" -le "$HINT_MAX_LINES" ] || hint_fail "超過 ${HINT_MAX_LINES} 條。"
    HINT_LINES+=("$key: $val"); HINT_NOS+=("$ln")
  done < "$1"
}

# --- finding 帳本(2026-12-10 新增;用途、欄位與環境變數見檔頭「成本治理」第 6 點) ---
# 一列 JSON 的組裝。本腳本刻意不依賴 jq/python(見 jnum 與 shell 失敗偵測的註解),跳脫由 awk 自己做:
#  - LC_ALL=C 逐位元組處理: UTF-8 多位元組字元(中文)的每個位元組都 >= 0x80,不是 JSON 必須跳脫的
#    字元,原樣通過 → 中文原樣保存;也避免 locale 不同時 index/substr 在無效序列上表現不一。
#  - 不用 gsub: 取代字串裡的反斜線在 gawk/mawk/BWK awk 之間解讀不一,改用 index()+substr() 的
#    字面取代(lit),沒有 regex、也沒有取代字串的跳脫層。
#  - 不用 awk -v 傳值: -v 會解讀值裡的反斜線跳脫序列(repo 路徑、分支名含 \ 就被改寫),改讀 ENVIRON。
#  - NUL 位元組 awk 處理不了,先 tr -d 掉(codex 的文字回覆不會有 NUL);其餘 0x01-0x1f 依 JSON 跳脫,
#    \ " tab CR 用短形式,其他用 \u00XX。
#  - 換行: awk 以行為記錄,記錄之間接回 \n;最後一行有沒有結尾換行不保留(對挖 finding 沒有意義)。
#  - -v BINMODE=3: MSYS/Git Bash 的 gawk 預設以文字模式讀,會把行尾的 CR 吃掉(實測 'a\rb\r\n' 讀成
#    長度 3);BINMODE=3 讓 CR 原樣進來再跳脫成 \r。其他 awk 沒有這個內建變數,只是多一個沒用到的變數。
# metadata 由環境變數 FJ_* 給;round 由呼叫端保證是數字(輸出成 JSON number)。
# u8() 另放在 FINDINGS_U8_AWK: findings_json_line 用它修補 metadata,findings_utf8_ok 用它判斷遮蔽後的回覆
# 是不是合法 UTF-8(2026-12-11 R1),兩邊共用同一張判斷表,不各抄一份。
FINDINGS_U8_AWK='
    BEGIN { for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i }
    # 非法 UTF-8 位元組 → �(JSON 跳脫,2026-12-10 review 抓到): 回覆含 0xff、截斷的多位元組序列時,
    # 原樣寫出的列不是合法 UTF-8,每週挖礦以 UTF-8 嚴格讀整檔會直接失敗。依 RFC 3629 驗證: 拒絕 overlong
    # (C0/C1、E0 後 <A0、F0 後 <90)、surrogate(ED 後 >9F)、超過 U+10FFFF(F4 後 >8F、F5 以上)。
    # 不合法時只替換開頭那一個位元組,從下一個位元組重新判斷(後面殘留的接續位元組各自也會被替換)。
    # 只在遇到非法位元組時才串接,合法輸入原樣回傳——中文回覆不會因逐字串接變成 O(n^2)。
    # 輸入是 esc() 之後的字串: esc 只把 ASCII 換成 ASCII,不影響多位元組序列的判斷。
    function u8(s,   n, i, k, b, b2, need, lo, hi, out, st, good) {
      n = length(s); out = ""; st = 1; i = 1
      while (i <= n) {
        b = ORD[substr(s, i, 1)]
        if (b < 128) { i++; continue }
        need = 0; lo = 128; hi = 191
        if (b >= 194 && b <= 223) need = 1
        else if (b == 224) { need = 2; lo = 160 }
        else if (b == 237) { need = 2; hi = 159 }
        else if (b >= 225 && b <= 239) need = 2
        else if (b == 240) { need = 3; lo = 144 }
        else if (b >= 241 && b <= 243) need = 3
        else if (b == 244) { need = 3; hi = 143 }
        good = (need > 0 && i + need <= n)
        for (k = 1; good && k <= need; k++) {
          b2 = ORD[substr(s, i + k, 1)]
          if (k == 1) { if (b2 < lo || b2 > hi) good = 0 }
          else if (b2 < 128 || b2 > 191) good = 0
        }
        if (good) { i += need + 1; continue }
        out = out substr(s, st, i - st) "\\ufffd"; i++; st = i
      }
      return (st == 1) ? s : out substr(s, st)
    }
'
findings_json_line() {  # stdin=遮蔽後的回覆 → stdout 一列 JSON(不含結尾換行以外的東西)
  tr -d '\000' | LC_ALL=C awk -v BINMODE=3 "$FINDINGS_U8_AWK"'
    function j(s) { return u8(esc(s)) }
    function lit(s, from, to,   out, i) {
      out = ""
      while ((i = index(s, from)) > 0) { out = out substr(s, 1, i - 1) to; s = substr(s, i + length(from)) }
      return out s
    }
    function esc(s,   i, c) {
      s = lit(s, "\\", "\\\\"); s = lit(s, "\"", "\\\"")
      s = lit(s, "\t", "\\t");  s = lit(s, "\r", "\\r"); s = lit(s, "\n", "\\n")
      for (i = 1; i < 32; i++) {
        c = sprintf("%c", i)
        if (index(s, c) > 0) s = lit(s, c, sprintf("\\u%04x", i))
      }
      return s
    }
    { reply = reply (NR > 1 ? "\\n" : "") j($0) }
    END {
      printf "{\"ts\":\"%s\",\"repo\":\"%s\",\"mode\":\"%s\",\"base\":\"%s\",\"head\":\"%s\",\"severity\":\"%s\",\"model\":\"%s\",\"effort\":\"%s\",\"round\":%s,\"verify\":\"%s\",\"redaction\":\"ok\",\"reply\":\"%s\"}\n", \
        j(ENVIRON["FJ_TS"]), j(ENVIRON["FJ_REPO"]), j(ENVIRON["FJ_MODE"]), j(ENVIRON["FJ_BASE"]), \
        j(ENVIRON["FJ_HEAD"]), j(ENVIRON["FJ_SEV"]), j(ENVIRON["FJ_MODEL"]), j(ENVIRON["FJ_EFFORT"]), \
        ENVIRON["FJ_ROUND"], j(ENVIRON["FJ_VERIFY"]), reply
    }'
}

# --- 寫入帳本前的秘密遮蔽(2026-12-11 R1;擁有者在項目 427 裁定「存，但寫入前遮蔽秘密，遮蔽失敗只存固定欄位」) ---
# codex 的回覆會引用 diff 片段,diff 裡若有 token、密碼、金鑰,原樣存進帳本就是把 secrets 寫進一份會被
# 每週挖礦讀取的檔案(全域安全鐵律 2)。eng-flow 既有的 hooks/iso-secret-lib.sh 只「偵測」(回報有沒有),
# 不「替換」,所以這裡另寫一個規則式遮蔽;金鑰樣式與該函式庫第 2 層對齊,另加關鍵字整行遮蔽、URL 帳密、
# email、電話。
# 【規則式一定會漏】(沒見過的金鑰格式、拆成兩行的值、不含關鍵字的秘密),所以帳本另以 0600 與 90 天
# 清除兜底;遮蔽是縮小外洩面,不是保證。寧可多遮: 誤遮只讓挖礦少看到一點內容,漏遮收不回來。
# 【關鍵字整行遮蔽】(擁有者 2026-12-11 項目 427 裁定「一行只要出現關鍵字就整行遮掉」): 一行只要出現
# 任一秘密關鍵字(pass(含 password/passwd/passphrase)、pwd、secret、token、credential、authorization、
# api／access／private／account／shared access + key),不分大小寫、不管前後是什麼字元,整行換成
# [REDACTED:line]。不解析鍵名或值的引號——逐條判斷引號邊界連續六輪都被找到新的外洩變形(反斜線結尾、
# 未閉合、同行多賦值、引號拼接、反斜線開頭、鍵名跳脫的 JSON)。複合關鍵字(api key 等)兩段之間允許
# 0～3 個非英數字元(api key、api.key、API_KEY、apiKey)或一個 URL／\u 編碼的字元(API%5FKEY,以及
# api 與 key 之間是 \u 加四位十六進位的底線)。
# 代價: 含 passed、tokens、bypass 這類字的正常行也整行遮掉,已接受。
# 實作: 單一 sed -E,LC_ALL=C 逐位元組比對。樣式全是 ASCII;值的字元類只在 ASCII 字元處停,而 UTF-8
# 接續位元組都 >= 0x80,所以替換不會切斷多位元組序列——輸入合法,輸出就合法;整行替換本來就不會切斷。
# 關鍵字不分大小寫: BSD sed 沒有 I 旗標,由 _redact_ci 展開成 [Pp][Aa]... 的字元類。
# 私鑰區塊(順序固定,2026-12-11 Codex 最後一輪: 單行區塊整行替換會吃掉同一行後面另一把私鑰的 BEGIN,
# 範圍規則認不到開頭,跨行內文外洩):
#   1. 同一行從第一個 BEGIN 到最後一個 END 換成內部標記 [REDACTED:key-inline];後面沒閉合的 BEGIN 留著。
#   2. 這一行若仍有 END 出現在某個 BEGIN 之前(-----END A----- x -----BEGIN C-----,上一把的結尾接著下一把
#      的開頭),刪掉這一行所有 END: 否則範圍規則在這一行就結束,C 的內文外洩。刪掉後這一行只剩沒閉合的
#      BEGIN,範圍繼續(或從這一行開始)到下一個 END 行。
#   3. 範圍規則: 從 BEGIN 行到 END 行每行換成 [REDACTED:key-block];沒有 END(被截斷)就一路遮到結尾。
#   4. 仍含 [REDACTED:key-inline] 的行(原本含 PRIVATE KEY 關鍵字)整行換成 [REDACTED:line]。
# 這些都必須在關鍵字規則之前: BEGIN 行含 PRIVATE KEY,先被整行遮掉的話區塊範圍就認不到開頭。
# 類型名稱允許數字(SSH2 ENCRYPTED、TSS2),否則 BEGIN/END 只被關鍵字規則整行遮掉、內文外洩。
# 電話樣式用「前後不是英數字」當邊界,相鄰兩個號碼共用一個邊界字元時第一遍
# 只換得到前一個,所以電話規則跑兩遍。
# 標記本身不含關鍵字([REDACTED:line]、[REDACTED:key-block]、[REDACTED:key-inline]),不會被關鍵字規則再改寫。
_redact_ci() {  # $1=只含小寫字母與 ERE 符號的樣式 → 每個字母展開成 [xX]
  # 整串只呼叫一次 tr(2026-12-11 審查: 逐字母 $(printf|tr) 在 Windows 上約 240 次 fork、每輪多 4 秒)。
  local s="$1" up out="" c i
  up="$(printf '%s' "$s" | tr a-z A-Z)" || return 1
  for (( i = 0; i < ${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in [a-z]) out="$out[$c${up:i:1}]" ;; *) out="$out$c" ;; esac
  done
  printf '%s' "$out"
}
redact_secrets() {  # stdin=回覆 → stdout=遮蔽後;非零離開碼=遮蔽失敗(呼叫端改寫只有固定欄位的列)
  local kw sep nb tel_mobile tel_land tel_intl
  # pass 涵蓋 password／passwd／passphrase 與 DB_PASS、SMTP_PASS(也會遮到 passed、bypass,寧可多遮)。
  # 樣式裡的 @ 是複合關鍵字兩段之間的分隔佔位,_redact_ci 之後才換成 $sep(sep 含大小寫字母的字元類,
  # 不能交給 _redact_ci 展開)。
  kw="$(_redact_ci 'pass|pwd|secret|token|credential|authorization|api@key|access@key|private@key|account@key')" || return 1
  [ -n "$kw" ] || return 1
  sep='([^0-9A-Za-z]{0,3}|%[0-9A-Fa-f]{2}|\\[uU]00[0-9A-Fa-f]{2})'
  # 用前後綴串接換掉每個 @,不用 ${kw//@/...}: 替換字串的引號處理跨版本不一致(bash <= 4.2 會把引號
  # 留在結果裡,複合關鍵字全部比對不到;5.2 的 patsub_replacement 又會改寫未加引號的 & 與 \)。
  while :; do
    case "$kw" in *@*) kw="${kw%%@*}$sep${kw#*@}" ;; *) break ;; esac
  done
  # fail-closed 自檢: 組好的樣式必須把每一類關鍵字整行遮掉。bash 版本、sed 實作(GNU/BSD/busybox)
  # 或樣式組裝有任何差異讓比對失手,就回非零,呼叫端改寫只有固定欄位的列,不寫回覆。
  [ "$(printf 'x pAsS y\nAPI_KEY=v\nprivate key: v\nAccountKey=v\naccess.key v\nmy_credential v\nAuthorization: v\n' \
    | LC_ALL=C sed -E "s/.*($kw).*/[REDACTED:line]/" | LC_ALL=C sort -u)" = '[REDACTED:line]' ] || return 1
  nb='(^|[^0-9A-Za-z])'
  tel_mobile="${nb}09[0-9]{2}[- ]?[0-9]{3}[- ]?[0-9]{3}([^0-9A-Za-z]|\$)"
  tel_land="${nb}\\(?0[2-8]\\)?[- ]?[0-9]{3,4}[- ]?[0-9]{4}([^0-9A-Za-z]|\$)"
  tel_intl='\+[0-9]{1,3}[- ]?[0-9]{1,4}[- ]?[0-9]{3,4}[- ]?[0-9]{3,4}'
  LC_ALL=C sed -E \
    -e 's/-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----.*-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----/[REDACTED:key-inline]/' \
    -e '/-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----.*-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----/s/-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----//g' \
    -e '/-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----/,/-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----/s/.*/[REDACTED:key-block]/' \
    -e 's/.*\[REDACTED:key-inline\].*/[REDACTED:line]/' \
    -e "s/.*($kw).*/[REDACTED:line]/" \
    -e 's/(AKIA|ASIA)[0-9A-Z]{16}/[REDACTED:aws-key]/g' \
    -e 's/AIza[0-9A-Za-z_-]{35}/[REDACTED:google-key]/g' \
    -e 's/ya29\.[0-9A-Za-z_-]{20,}/[REDACTED:google-oauth]/g' \
    -e 's/xox[baprs]-[0-9A-Za-z-]{10,}/[REDACTED:slack-token]/g' \
    -e 's/gh[pousr]_[0-9A-Za-z]{36,}/[REDACTED:github-token]/g' \
    -e 's/github_pat_[0-9A-Za-z_]{20,}/[REDACTED:github-token]/g' \
    -e 's/glpat-[0-9A-Za-z_-]{20,}/[REDACTED:gitlab-token]/g' \
    -e 's/npm_[0-9A-Za-z]{36}/[REDACTED:npm-token]/g' \
    -e 's/[sr]k_(live|test)_[0-9A-Za-z]{16,}/[REDACTED:stripe-key]/g' \
    -e 's/(^|[^0-9A-Za-z])sk-[0-9A-Za-z_-]{20,}/\1[REDACTED:api-key]/g' \
    -e 's/eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}/[REDACTED:jwt]/g' \
    -e 's#([Bb]earer)[[:blank:]]+[0-9A-Za-z._~+/=-]{8,}#\1 [REDACTED:token]#g' \
    -e 's#([Bb]asic)[[:blank:]]+[0-9A-Za-z+/]{16,}={0,2}#\1 [REDACTED:token]#g' \
    -e 's#([A-Za-z][0-9A-Za-z+.-]*://)[^/[:space:]:@]+:[^/[:space:]@]+@#\1[REDACTED:userinfo]@#g' \
    -e 's#(^|[[:blank:]])(-u|--user)[[:blank:]]+[^[:space:]:]+:[^[:space:]]+#\1\2 [REDACTED:userinfo]#g' \
    -e 's/[0-9A-Za-z._%+-]+@[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*\.[A-Za-z]{2,}/[REDACTED:email]/g' \
    -e "s/$tel_mobile/\\1[REDACTED:phone]\\2/g" -e "s/$tel_mobile/\\1[REDACTED:phone]\\2/g" \
    -e "s/$tel_land/\\1[REDACTED:phone]\\2/g" -e "s/$tel_land/\\1[REDACTED:phone]\\2/g" \
    -e "s/$tel_intl/[REDACTED:phone]/g"
}
findings_utf8_ok() {  # stdin → 離開碼 0=整段都是合法 UTF-8(u8 不改動任何一行)
  LC_ALL=C awk -v BINMODE=3 "$FINDINGS_U8_AWK"'
    u8($0) != $0 { bad = 1; exit }
    END { exit bad }'
}
# 遮蔽失敗時寫的列: 只有固定欄位(時間、嚴重度、輪數、檔案:行號),不含回覆、repo、base 等任何自由文字。
# 檔案:行號從 stdin 抽,呼叫端給的是【遮蔽後】的文字(遮蔽指令本身失敗時給空的,locations 就是 [])。
# 不從原回覆抽: 密碼值剛好長得像 檔案:行號(例如 build.prod:1234)時會原樣進帳本(2026-12-11 Codex
# 第 2 輪)。遮蔽後仍殘留的這類字串,成功路徑本來就整段寫進 reply,外洩面沒有變大。
# 字元類只有 ASCII 英數與 _ . / -,不含 @ 與引號,值不需要 JSON 跳脫;最多 50 個、去重。
# 先依空白切成字詞,丟掉含 @、:// 或 = 的字詞——那是連線字串、URL(user:pass@host:port)或賦值
# (token=a.b/c:9),不是檔案位置。檔案部分的最後一段必須有字母開頭的副檔名(foo.go:12、a/b.test.sh:3),
# 所以 10.0.0.5:6379 這類 IP:port 與 abc.def/ghi:99 這類值抽不出來。殘餘: 主機名剛好像副檔名
# (db.internal:5432)仍會被抽出;那是位址不是秘密,且整列另受 0600 與 90 天保護。
findings_fixed_line() {  # $1=ts $2=severity $3=round;stdin=遮蔽後的回覆(可為空)
  local locs
  locs="$(LC_ALL=C tr -s '[:space:]' '\n' 2>/dev/null | LC_ALL=C grep -av -e '@' -e '://' -e '=' \
    | LC_ALL=C grep -aoE '[0-9A-Za-z_][0-9A-Za-z_./-]*\.[A-Za-z][0-9A-Za-z]*:[0-9]+' 2>/dev/null \
    | LC_ALL=C awk '!seen[$0]++ && n < 50 { printf "%s\"%s\"", (n++ ? "," : ""), $0 }')" || locs=""
  case "$2" in critical|required|optional|nit|fyi) ;; *) set -- "$1" "" "$3" ;; esac
  case "$3" in ''|*[!0-9]*) set -- "$1" "$2" 0 ;; esac
  printf '{"ts":"%s","severity":"%s","round":%s,"locations":[%s],"redaction":"failed"}\n' "$1" "$2" "$3" "$locs"
}

# 附加一列到帳本,順手清掉超過保留期的列。呼叫端一律以 `( record_findings … ) 2>/dev/null || 注意`
# 在 subshell 跑: 這裡任何失敗(含 set -u 的未定義變數)都只結束 subshell,不影響離開碼與後續輸出。
#
# 【並發】兩個 session 同時寫時,不能弄壞或吃掉別人的列。改寫(清過期列)與附加在同一把鎖內完成:
#   - 鎖 = mkdir "$LOG.lock"(mkdir 是原子的,只有一個人建得成)。拿不到就等,上限 10 秒,
#     逾時放棄這一列(印注意),【不在沒鎖的情況下寫】——寧可少記自己這一列,也不冒險吃掉別人的。
#   - 持鎖期間讀整份帳本 → 寫同目錄 tmp(mktemp,0600)→ mv 蓋回。同目錄 rename 是原子的,
#     沒拿鎖的讀者(每週挖礦)只會看到舊檔或新檔,不會看到寫到一半的檔(理由同 persist_ledger)。
#   - 陳舊鎖: 持有者被 kill -9 或主機當機時 rmdir 沒機會跑。正常持鎖是毫秒級,鎖目錄 mtime 超過
#     2 分鐘就視為陳舊、rmdir 後重搶;rmdir 不掉(目錄裡有檔、被握住)就照常等,同受 10 秒期限約束。殘餘缺口(已知、刻意不補): 兩個等待者同時判定陳舊時,後 rmdir
#     的那個可能刪掉先搶到者剛建的新鎖;這要「持有者死掉」加上「兩個 session 在同一個毫秒窗口重搶」
#     同時發生,代價是最壞情況下丟掉其中一列,不會讓檔案變成無效 JSON(仍是整檔 rename)。
# 【權限】帳本 0600;父目錄不存在時才建立並設 0700——不 chmod 既有的 ~/.claude/cache(那裡有別的東西)。
#   chmod 在 Windows/MSYS 的 NTFS 上是 no-op(同 persist_ledger 的註解),那裡靠 profile 目錄本身的 ACL。
# 【保留期】TTL 天數換算成 UTC ISO8601 截止字串,與每列開頭的 "ts" 逐字比較(同格式字串的字典序=時序)。
#   date 兩種語法(GNU -d @秒、BSD -r 秒)都不支援時只是不清,不算失敗;ts 讀不出來的列保留(看不懂就不刪)。
record_findings() {  # $1=verify(ok|noverify)。回覆讀 $OUT_FILE(正常路徑就是 -o 的 $LAST_FILE)
  local log dir lock tmp line base head round cutoff now deadline ts red
  log="${CODEX_REVIEW_FINDINGS_LOG:-}"
  [ -n "$log" ] || return 1
  [ -f "${OUT_FILE:-}" ] || return 1
  dir="$(dirname "$log")"
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir" || return 1
    chmod 700 "$dir" 2>/dev/null || true
  fi
  # base: diff 模式是 --base;doc 模式沒有 base,填 --doc 的文件路徑(同一份文件的多輪才挖得到一起)。
  base="${BASE:-}"; [ "${MODE_NAME:-}" = "doc" ] && base="${DOC:-}"
  head="$(git -C "${REPO_ROOT:-.}" rev-parse --verify -q HEAD 2>/dev/null)" || head=""
  round="${ROUND_NO:-0}"; case "$round" in ''|*[!0-9]*) round=0 ;; esac
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  # 遮蔽(2026-12-11 R1): 回覆一律先過 redact_secrets 才進 JSON。遮蔽失敗(sed 非零、或結果不是合法
  # UTF-8——含回覆本身就有非法位元組的情況)時不寫任何自由文字,只寫固定欄位並標 redaction=failed。
  # 遮蔽後的內容只放在變數裡、經管線交給 findings_json_line,不落成暫存檔。
  # 固定欄位列的 locations 只從遮蔽後的文字抽;sed 失敗時它可能只輸出了一半(含未遮的原文),所以清空。
  line=""
  if red="$(redact_secrets < "$OUT_FILE")"; then
    if printf '%s\n' "$red" | findings_utf8_ok; then
      line="$(printf '%s\n' "$red" | FJ_TS="$ts" FJ_REPO="${REPO_ROOT:-}" FJ_MODE="${MODE_NAME:-}" \
              FJ_BASE="$base" FJ_HEAD="$head" FJ_SEV="${SEV_SHOWN:-}" FJ_MODEL="${MODEL:-}" \
              FJ_EFFORT="${EFFORT:-}" FJ_ROUND="$round" FJ_VERIFY="$1" \
              findings_json_line)" || line=""
    fi
  else
    red=""
  fi
  [ -n "$line" ] || line="$(printf '%s\n' "$red" | findings_fixed_line "$ts" "${SEV_SHOWN:-}" "$round")" || line=""
  red=""
  [ -n "$line" ] || return 1

  cutoff=""
  if [ "${CODEX_REVIEW_FINDINGS_TTL_DAYS:-90}" -gt 0 ] 2>/dev/null; then
    now="$(date -u +%s)"
    case "$now" in ''|*[!0-9]*) now="" ;; esac
    if [ -n "$now" ]; then
      now=$(( now - CODEX_REVIEW_FINDINGS_TTL_DAYS * 86400 ))
      cutoff="$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || cutoff=""
    fi
  fi

  lock="$log.lock"
  deadline=$(( $(date +%s) + 10 ))
  # 【每一輪都先過期限】(2026-12-10 review 抓到): 舊寫法只在「非陳舊」分支檢查期限,陳舊鎖 rmdir 失敗
  # (目錄裡有檔、Windows 被別的程序握住)時迴圈既不 sleep 也不逾時,整支腳本卡在 完成( 之前。
  # 陳舊分支只負責嘗試 rmdir;成功就立刻重搶,失敗照常 sleep,由期限收尾。
  until mkdir "$lock" 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    if [ -n "$(find "$lock" -maxdepth 0 -mmin +2 2>/dev/null)" ] && rmdir "$lock" 2>/dev/null; then
      continue
    fi
    sleep 0.1 2>/dev/null || sleep 1
  done
  # subshell 內的 EXIT trap 只管這個 subshell: 任何路徑離開都會放鎖、清 tmp。
  # 【trap 只能引用非 local 變數】(2026-12-10 實測踩到): EXIT trap 在 subshell 結束時才跑,那時函式
  # 已經 return、local 的 lock/tmp 都已離開作用域 → rmdir "" 失敗、鎖永遠留著,之後每一次都拿不到鎖。
  # 所以鎖與 tmp 路徑另存在 FINDINGS_LOCK/FINDINGS_TMP(只活在這個 subshell,不會漏回主程序)。
  FINDINGS_LOCK="$lock"; FINDINGS_TMP=""
  trap 'rm -f "${FINDINGS_TMP:-}"; rmdir "${FINDINGS_LOCK:-}"' EXIT
  FINDINGS_TMP="$(mktemp "$dir/.codex-review-findings.XXXXXX")" || return 1
  tmp="$FINDINGS_TMP"
  if [ -f "$log" ]; then
    # [{] 而不寫 \{: 各家 awk 對 ERE 裡跳脫大括號的解讀不一。
    LC_ALL=C awk -v cut="$cutoff" '
      cut != "" && match($0, /^[{]"ts":"[^"]*"/) { if (substr($0, 8, RLENGTH - 8) < cut) next }
      { print }' "$log" > "$tmp" || return 1
  fi
  printf '%s\n' "$line" >> "$tmp" || return 1
  chmod 600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$log" || return 1
  FINDINGS_TMP=""
  return 0
}

SEVERITY=""
BASE=""
DOC=""
KIND=""
LINE_ID=""
HINT_FILE=""
HINT_LINES=(); HINT_NOS=()
HARD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --hard) HARD=1; shift ;;
    --severity|--base|--doc|--kind|--line|--hint-file)
      # 缺值時 shift 2 不會位移(bash shift n > $# 失敗但不動參數),會變無限迴圈 → 先驗
      [ $# -ge 2 ] || { echo "[codex-review] 錯誤: $1 需要值。" >&2; exit 2; }
      # --line 的空字串會讓 key 退回預設辨識而呼叫端以為已宣告;--severity "" 是既有的「未指定」寫法,不在此列
      [ "$1" != "--line" ] || [ -n "$2" ] || { echo "[codex-review] 錯誤: --line 需要非空的值。" >&2; exit 2; }
      [ "$1" != "--hint-file" ] || [ -n "$2" ] || { echo "[codex-review] 錯誤: --hint-file 需要非空的值。" >&2; exit 2; }
      case "$1" in
        --severity)  SEVERITY="$2" ;;
        --base)      BASE="$2" ;;
        --doc)       DOC="$2" ;;
        --kind)      KIND="$2" ;;
        --line)      LINE_ID="$2" ;;
        --hint-file) HINT_FILE="$2" ;;
      esac
      shift 2 ;;
    -h|--help)
      echo "用法: bash codex-review.sh --severity <critical|required|optional|nit|fyi> [--base <branch>] [--line <id>] [--hint-file <path>]"
      echo "      bash codex-review.sh --severity <...> --doc <path> --kind <spec|plan> [--hard] [--hint-file <path>]"
      echo "      --hint-file: 只放位置資訊,每行「欄位: 值」,欄位 file／test／schema(repo 相對的檔案路徑,不收目錄與符號連結)、symbol(識別字)、"
      echo "      focus(${HINT_FOCUS_WORDS})、skip(通常不必讀的目錄)。不放結論。"
      echo "      doc 模式預設 gpt-6.2-sol/medium;--hard 改用 gpt-6-astra,只在真正困難時帶(判準見 references/model-routing.md)。"
      echo "      同一條複查線預設上限: diff 2 輪、doc 3 輪。"
      echo "      --line <id>(只用於 diff): 宣告這次屬於哪一條複查線。每輪開新 worktree 或每輪換 --base 時帶同一個 id,"
      echo "      輪數才會累計;不帶時以 base@分支 辨識(同一分支換 worktree 仍累計;detached HEAD 依工作根各自計)。"
      exit 0 ;;
    *) echo "[codex-review] 未知參數: $1" >&2; exit 2 ;;
  esac
done

# --- doc 模式呼叫端合約: 錯 = 呼叫端 bug → exit 2(刻意放在環境 gate 之前,可離線測試) ---
DOC_MODE=0
if [ -n "$DOC" ] || [ -n "$KIND" ]; then
  [ -n "$DOC" ]  || { echo "[codex-review] 錯誤: --kind 需搭配 --doc <path>。" >&2; exit 2; }
  [ -n "$KIND" ] || { echo "[codex-review] 錯誤: --doc 需搭配 --kind <spec|plan>。" >&2; exit 2; }
  [ -z "$BASE" ] || { echo "[codex-review] 錯誤: --doc 與 --base 互斥(doc 模式不看 diff)。" >&2; exit 2; }
  case "$KIND" in
    spec|plan) ;;
    *) echo "[codex-review] 錯誤: --kind 只接受 spec|plan,收到 '$KIND'。" >&2; exit 2 ;;
  esac
  [ -f "$DOC" ] || { echo "[codex-review] 錯誤: 找不到文件 '$DOC'(呼叫端應傳存在的檔案路徑)。" >&2; exit 2; }
  DOC_MODE=1
fi
if [ -n "$LINE_ID" ] && [ "$DOC_MODE" -eq 1 ]; then
  # doc 模式的複查線就是文件本身(輪數另以 Cross-Check Log 為權威),另給 id 只會讓兩份紀錄對不上
  echo "[codex-review] 錯誤: --line 只用於 diff 模式;doc 模式以文件本身辨識複查線。" >&2
  exit 2
fi
if [ "$HARD" -eq 1 ] && [ "$DOC_MODE" -ne 1 ]; then
  # 靜默忽略會讓呼叫端以為用了 astra,所以顯錯
  echo "[codex-review] 錯誤: --hard 只用於 --doc(--kind spec|plan);diff 模式固定用 sol。" >&2
  exit 2
fi
# 提示檔在這裡讀: 同樣屬呼叫端合約(離線可測),而且要在下方 cd 進工作根之前讀,相對路徑才照呼叫端的 cwd 解析
[ -z "$HINT_FILE" ] || load_hint_file "$HINT_FILE"

# --- doc 模式超限警示: Cross-Check Log 已記滿上限輪數,本次就是超限的那一次(不阻斷;離線可測) ---
# 迴圈狀態本來就由呼叫端記在文件的「## Cross-Check Log」小節,腳本只讀不寫。這條看的是文件紀錄,
# 不受下方 ledger 的閒置歸零影響。
over_limit_hint() { # $1=模式(doc|diff) $2=本次是第幾輪
  if [ "$1" = "diff" ] && [ "$2" -eq "$((MAX_ROUNDS_DIFF + 1))" ]; then
    echo "  超限後最多就加這一輪,而且只在前一輪有新的 Required／Critical 且已全部修完時;否則停止,未決事項依全域 AGENTS.md Response #3 處理。Codex 有週用量上限。" >&2
  else
    echo "  已超過上限,停止: 不自行再開輪;未決事項回報使用者,由使用者決定是否續。Codex 有週用量上限。" >&2
  fi
}
if [ "$DOC_MODE" -eq 1 ]; then
  ROUNDS="$(awk '/^## Cross-Check Log/{f=1} f && /^### Round /{n++} END{print n+0}' "$DOC")"
  if [ "$ROUNDS" -ge "$MAX_ROUNDS_DOC" ]; then
    echo "[codex-review] 超限警示: '$DOC' 的 Cross-Check Log 已有 $ROUNDS 輪,本次超過 doc 模式上限 $MAX_ROUNDS_DOC。" >&2
    over_limit_hint doc "$((ROUNDS + 1))"
  fi
fi

# --- 依模式與來源嚴重度決定模型/effort ---
# 兩種模式先各自把四檔填好再分派,警告訊息印出的 fallback 名稱才會一致。
if [ "$DOC_MODE" -eq 1 ]; then
  CRIT_MODEL="$DOC_MODEL";     CRIT_EFFORT="$DOC_EFFORT"
  REQ_MODEL="$DOC_MODEL";      REQ_EFFORT="$DOC_EFFORT"
  LOW_MODEL="$DOC_MODEL";      LOW_EFFORT="$DOC_EFFORT"
  FALLBACK_MODEL="$DOC_MODEL"; FALLBACK_EFFORT="$DOC_EFFORT"
  CRIT_LEGACY_MODEL="$DOC_LEGACY_MODEL";     CRIT_LEGACY_EFFORT="$DOC_LEGACY_EFFORT"
  REQ_LEGACY_MODEL="$DOC_LEGACY_MODEL";      REQ_LEGACY_EFFORT="$DOC_LEGACY_EFFORT"
  LOW_LEGACY_MODEL="$DOC_LEGACY_MODEL";      LOW_LEGACY_EFFORT="$DOC_LEGACY_EFFORT"
  FALLBACK_LEGACY_MODEL="$DOC_LEGACY_MODEL"; FALLBACK_LEGACY_EFFORT="$DOC_LEGACY_EFFORT"
else
  CRIT_MODEL="$DIFF_CRIT_MODEL";         CRIT_EFFORT="$DIFF_CRIT_EFFORT"
  REQ_MODEL="$DIFF_REQ_MODEL";           REQ_EFFORT="$DIFF_REQ_EFFORT"
  LOW_MODEL="$DIFF_LOW_MODEL";           LOW_EFFORT="$DIFF_LOW_EFFORT"
  FALLBACK_MODEL="$DIFF_FALLBACK_MODEL"; FALLBACK_EFFORT="$DIFF_FALLBACK_EFFORT"
  CRIT_LEGACY_MODEL="$DIFF_CRIT_LEGACY_MODEL";         CRIT_LEGACY_EFFORT="$DIFF_CRIT_LEGACY_EFFORT"
  REQ_LEGACY_MODEL="$DIFF_REQ_LEGACY_MODEL";           REQ_LEGACY_EFFORT="$DIFF_REQ_LEGACY_EFFORT"
  LOW_LEGACY_MODEL="$DIFF_LOW_LEGACY_MODEL";           LOW_LEGACY_EFFORT="$DIFF_LOW_LEGACY_EFFORT"
  FALLBACK_LEGACY_MODEL="$DIFF_FALLBACK_LEGACY_MODEL"; FALLBACK_LEGACY_EFFORT="$DIFF_FALLBACK_LEGACY_EFFORT"
fi
case "$(printf '%s' "$SEVERITY" | tr '[:upper:]' '[:lower:]')" in
  critical)         MODEL="$CRIT_MODEL"; EFFORT="$CRIT_EFFORT"; SEV_SHOWN="critical"
                    LEGACY_MODEL="$CRIT_LEGACY_MODEL"; LEGACY_EFFORT="$CRIT_LEGACY_EFFORT" ;;
  required)         MODEL="$REQ_MODEL";  EFFORT="$REQ_EFFORT";  SEV_SHOWN="required"
                    LEGACY_MODEL="$REQ_LEGACY_MODEL";  LEGACY_EFFORT="$REQ_LEGACY_EFFORT" ;;
  optional|nit|fyi) MODEL="$LOW_MODEL";  EFFORT="$LOW_EFFORT";  SEV_SHOWN="$SEVERITY"
                    LEGACY_MODEL="$LOW_LEGACY_MODEL";  LEGACY_EFFORT="$LOW_LEGACY_EFFORT" ;;
  "")  MODEL="$FALLBACK_MODEL"; EFFORT="$FALLBACK_EFFORT"; SEV_SHOWN="(未指定)"
       LEGACY_MODEL="$FALLBACK_LEGACY_MODEL"; LEGACY_EFFORT="$FALLBACK_LEGACY_EFFORT"
       echo "[codex-review] 警告: 未傳 --severity,fallback $FALLBACK_MODEL/$FALLBACK_EFFORT。呼叫端應依來源嚴重度指定(diff: 第一輪 review 最高判定;spec/plan: 設計風險自評)。" >&2 ;;
  *)   MODEL="$FALLBACK_MODEL"; EFFORT="$FALLBACK_EFFORT"; SEV_SHOWN="(未知:$SEVERITY)"
       LEGACY_MODEL="$FALLBACK_LEGACY_MODEL"; LEGACY_EFFORT="$FALLBACK_LEGACY_EFFORT"
       echo "[codex-review] 警告: 未知 severity '$SEVERITY',fallback $FALLBACK_MODEL/$FALLBACK_EFFORT。有效值: critical|required|optional|nit|fyi。" >&2 ;;
esac
# --hard: 改用 astra(嚴重度只決定 effort)。放在嚴重度分派之後覆寫,讓未知/未傳嚴重度的
# 警告照常印出——呼叫端漏傳嚴重度仍然是該被看見的呼叫端錯誤。
if [ "$HARD" -eq 1 ]; then
  EFFORT="$(hard_effort_for "$(printf '%s' "$SEVERITY" | tr '[:upper:]' '[:lower:]')")"
  MODEL="$HARD_MODEL"; LEGACY_MODEL="$HARD_LEGACY_MODEL"; LEGACY_EFFORT="$HARD_LEGACY_EFFORT"
fi
USED_LEGACY=0   # 本次諮詢是否已改用退路模型(執行期退回);退回最多一次

# --- Gate 1: 安裝偵測 ---
# 先查 PATH（Windows npm 版可能是 codex.cmd）；PATH 不全時（WSL/CI/git hook 等
# 非 login shell 不會把 ~/.local/bin 併進 PATH）再退查常見安裝路徑,避免明明裝了
# 卻因 command -v 找不到而誤 SKIP。
CODEX_BIN=""
for b in codex codex.cmd; do
  if command -v "$b" >/dev/null 2>&1; then CODEX_BIN="$b"; break; fi
done
if [ -z "$CODEX_BIN" ]; then
  for p in "$HOME/.local/bin/codex" \
           "$HOME/AppData/Local/Programs/OpenAI/Codex/bin/codex" \
           "$HOME/.codex/packages/standalone/current/bin/codex" \
           "/usr/local/bin/codex"; do
    if [ -x "$p" ]; then CODEX_BIN="$p"; break; fi
  done
fi
if [ -z "$CODEX_BIN" ]; then
  echo "[codex-review] SKIP: 未偵測到 codex CLI。"
  echo "  安裝: npm install -g @openai/codex   然後  codex login"
  exit 0
fi

# --- 審查專用 CODEX_HOME(2026-12-14 項目 444 A) ---
# 每個請求都重送的固定前綴約一半來自使用者的 home(全域 AGENTS.md、plugins、skills),審查用不到。
# 專用 home 只放登入憑證: 由使用者自己跑一次 CODEX_HOME=~/.codex-review codex login(【不要】複製
# auth.json,refresh token 會輪替)。實測固定前綴約 26.5k → 13.5k token。
# 目錄不存在 → 沿用原本的 home(其他機器／CI 不因此失去複查)並印一行提示;目錄存在但沒登入 → SKIP,
# 【不】退回原本的 home(退回等於靜默拿掉隔離)。CODEX_REVIEW_HOME 可改路徑,設成空字串停用。
# CODEX_HOME 只掛在 codex 子程序上;[windows] sandbox 仍從原本的 home 讀(專用 home 沒有 config.toml)。
USER_CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
REVIEW_HOME="${CODEX_REVIEW_HOME-${HOME:+$HOME/.codex-review}}"
DEDICATED_HOME=""; HOME_HINT=""
if [ -n "$REVIEW_HOME" ] && [ -d "$REVIEW_HOME" ]; then
  DEDICATED_HOME="$REVIEW_HOME"
  # 轉成絕對路徑(本腳本之後會 cd 到工作根);轉換失敗保留原值,理由同 NO_LOCALAPPDATA 的 cygpath
  _abs="$(cd "$REVIEW_HOME" 2>/dev/null && pwd)" && [ -n "$_abs" ] && DEDICATED_HOME="$_abs"
  if command -v cygpath >/dev/null 2>&1; then
    _cyg="$(cygpath -m "$DEDICATED_HOME" 2>/dev/null)" && [ -n "$_cyg" ] && DEDICATED_HOME="$_cyg"
  fi
  HOME_HINT="CODEX_HOME='$DEDICATED_HOME' "
elif [ -n "$REVIEW_HOME" ]; then
  echo "[codex-review] 注意: 沒有審查專用 home($REVIEW_HOME),沿用 $USER_CODEX_HOME(固定前綴較大)。" >&2
fi
RUN_CODEX_HOME="${DEDICATED_HOME:-$USER_CODEX_HOME}"

# --- Gate 2: 授權偵測 ---
# 只信任 codex 指令回報,不看 ~/.codex/auth.json —— 該目錄可能被其他工具佔用,
# 檔案存在不代表 OpenAI Codex 已登入。保守策略: 狀態指令成功才算已授權。
if ! ( if [ -n "$DEDICATED_HOME" ]; then export CODEX_HOME="$DEDICATED_HOME"; fi
       exec "$CODEX_BIN" login status ) >/dev/null 2>&1; then
  echo "[codex-review] SKIP: codex 已安裝但未授權(codex login status 失敗)。"
  echo "  登入: ${HOME_HINT}codex login   (CI 環境: 設 OPENAI_API_KEY 後 codex login --with-api-key)"
  exit 0
fi

# (Gate 3「client 版本前置檢查」已於 2026-10-08 移除: 使用此 flow 的環境一律保持最新版,
#  使用者裁定不考慮舊版支援。client 若真的過舊,伺服器會拒絕模型,由執行期退回處理。)

# --- git repo 檢查: diff 模式必須在 repo 內;doc 模式不在 repo 時加旗標續跑 ---
SKIP_GIT_FLAG=""
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if [ "$DOC_MODE" -eq 1 ]; then
    # codex exec 在非 git 目錄會報 "Not inside a trusted directory";sandbox 已是
    # read-only,續跑無風險。
    SKIP_GIT_FLAG="--skip-git-repo-check"
    # 2026-08-31 訂正: 舊註解與訊息都寫「codex 無 repo 上下文可讀/可交叉比對」,那是錯的
    # ——唯讀沙箱下它照樣讀得到本目錄與任何絕對路徑(實測)。真正缺的只有 git 歷史,以及
    # 「相對路徑基準不是 repo 根」(plan 的 `Spec:` 若寫相對路徑就會落空,寫絕對路徑則讀得到)。
    echo "[codex-review] 注意: 不在 git repo 內,doc 模式續跑(--skip-git-repo-check)。codex 仍可讀本目錄與絕對路徑,但沒有 git 歷史可查;plan 的 Spec: 上游檔請用絕對路徑。" >&2
  else
    echo "[codex-review] SKIP: 目前不在 git repo 內。" >&2
    exit 0
  fi
fi

# 工作根: 三種 prompt 的 access_note 都要用,所以在這裡就算好(原本定義在下方 ledger 段,
# 對 prompt 組裝而言太晚)。中間沒有任何改變 cwd 的動作,值與原位置相同。
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

# 提示裡的路徑要真的在工作根裡;不存在的丟掉並講明(常見於把已刪除的檔列進來),不因此擋下整次複查。
HINT_BLOCK=""; HINT_SHA=""; HINT_N=0
if [ "${#HINT_LINES[@]}" -gt 0 ]; then
  HINT_TEXT=""
  for i in "${!HINT_LINES[@]}"; do
    h="${HINT_LINES[$i]}"; at="第 ${HINT_NOS[$i]} 行: ${h%%:*}"; rel="${h#*: }"
    # file／test／schema 會引 codex 去讀: 機密檔名檢查只看字面名稱,而 -e／-d 跟隨連結,所以連結本身一律
    # 拒絕(含懸空的,要排在 -e 之前),父目錄解析後也必須仍在工作根內。
    case "$h" in
      file:\ *|test:\ *|schema:\ *)
        [ ! -L "$REPO_ROOT/$rel" ] || hint_fail "$at 不收符號連結。" ;;
    esac
    case "$h" in
      file:\ *|test:\ *|schema:\ *|skip:\ *)
        [ -e "$REPO_ROOT/$rel" ] || { echo "[codex-review] 注意: 提示的路徑不在工作根,略過: $h" >&2; continue; } ;;
    esac
    # 目錄只能給 skip: file／test／schema 指向目錄等於引 codex 把裡面的檔讀一遍,機密檔名檢查看不到它們。
    case "$h" in
      file:\ *|test:\ *|schema:\ *)
        [ -f "$REPO_ROOT/$rel" ] || hint_fail "$at 只收檔案,不收目錄。"
        hint_in_root "$rel" || hint_fail "$at 的實體位置不在工作根內。" ;;
    esac
    HINT_TEXT="${HINT_TEXT}  ${h}
"
    HINT_N=$((HINT_N+1))
  done
  if [ "$HINT_N" -gt 0 ]; then
    HINT_BLOCK="
【定位資訊(呼叫端提供)】
以下只說明相關的東西在哪裡,讓你第一批就讀對地方。它不是任何一輪的結論,不限縮你的審查範圍,也可能
不完整或過時: 照樣依待審內容獨立判斷,清單以外需要讀的照讀。skip 是通常不必讀的目錄,追查需要時仍可讀;
focus 是額外留意的面向,其餘面向照審。
${HINT_TEXT}
"
    HINT_SHA="$(printf '%s' "$HINT_TEXT" | { sha1sum 2>/dev/null || cksum; } | awk '{print $1}')"
  fi
fi

if [ "$DOC_MODE" -eq 1 ]; then
  # ---------- doc 模式: spec/plan 共議(co-design)諮詢 ----------
  if [ "$KIND" = "spec" ]; then
    read -r -d '' PROMPT_BODY <<'EOF'
你是第二位共同設計者(co-designer)。第一位設計者(Claude)已完成需求釐清並寫出這份設計文件
(design spec)草稿,即 stdin 的完整內容;文件路徑在本訊息開頭。你的能力邊界見本訊息開頭的說明
——設計是否落地得了,要靠實際讀 codebase 判斷,不要只憑文件內容想像。
你的任務不是挑錯,是把設計變得更好。請提出三類貢獻,每項都要給具體建議內容:
  a. 補充: 遺漏的需求、邊界情況、錯誤路徑、狀態轉換(附建議加入的條文)
  b. 替代: 更好的做法(附方案描述與取捨比較)
  c. 調整: 應改變的設計決策(附建議的修改文字與理由)
檢查面向:
  1. 需求完整性: 目標是否都有對應需求?有無漏掉的邊界條件與失敗路徑?
  2. 內部一致性: 章節之間有無矛盾(名詞、流程、數值、行為描述)?
  3. 模糊語義: 有無可兩種解讀的需求?指出兩種解讀各是什麼、建議採哪種寫法。
  4. 技術可行性: 方案在現有 codebase / 技術棧能否落地?必要時讀 repo 驗證。
  5. 安全與資料: 認證授權、敏感資料、資料遷移、不可逆操作是否被考慮?
  6. 可測試性: 成功準則能否客觀驗證?有無寫不出測試的需求?
  7. Out of Scope: 是否明確列出、且與正式需求互斥不重疊?
輸出格式: 逐項標明嚴重度,附「章節標題或引述原文片段 + 具體建議文字 + 理由」,順序由重到輕:
  Critical(不改會走錯方向) / Required(進 plan 前必改) / Optional(建議) / Nit(可忽略) / FYI
若文件尾端有「## Cross-Check Log」: 那是共議的處置紀錄(為節省 token 只附最後一輪;更早的輪次
同樣算已處置)。已處置的議題,除非你有新論據,
不要重提;對標記「不採納」的項目,你可提出一次異議(項目前加 [異議] 並給出新理由),之後尊重
第一位設計者的裁量。若無實質補充,直接回「無重大補充」(仍須附上收斂問句行)。
回覆最後必須以單獨一行作結:「收斂問句:<你認為最關鍵的一個未決問題>」——只能提一個,選對這份
設計影響最大者。若已無足以改變這份文件的問題,寫「收斂問句:無」;不要為了湊問題而發明新議題
或擴大範圍——這一行是收斂訊號,不是出題義務。你是唯讀的共同設計者,禁止修改任何檔案。
EOF
  else
    read -r -d '' PROMPT_BODY <<'EOF'
你是第二位共同設計者(co-designer)。第一位設計者(Claude)已依已核准的 spec 寫出這份實作計畫
(implementation plan)草稿,即 stdin 的完整內容;文件路徑在本訊息開頭。你的能力邊界見本訊息
開頭的說明。
第一步: 找到計畫開頭的「Spec:」行,讀取該 design doc 作為交叉比對基準;若沒有 Spec: 行或
檔案讀不到,明確註明這點,並僅就計畫本身共議。相對路徑請以本訊息開頭給的工作根為基準解析。
你的任務不是挑錯,是讓這份計畫更能被零上下文的執行者一次做對。請提出三類貢獻,每項都要給
具體建議內容:
  a. 補充: 遺漏的 task、步驟、測試或驗證(附建議加入的內容)
  b. 替代: 更好的任務拆分或排序(附替代方案與理由)
  c. 調整: 應改變的實作決策(附建議的修改文字與理由)
檢查面向:
  1. Spec 覆蓋率: design doc 每條需求都有對應 task?Out of Scope 的項目不應出現 task。
  2. 依賴順序: task 順序符合依賴圖(先建後用)?可平行的有沒有被無謂串行?
  3. Placeholder: 有無 TBD / TODO /「適當處理」/「同 Task N」/ 只描述不給實碼的步驟?
  4. 型別與簽章一致: 同一函式/型別/檔案路徑在不同 task 間的定義與引用是否吻合?
  5. 驗證完整: 每個 task 都有具體可執行的驗證步驟(指令與預期輸出)?
  6. 規模合理: 有無單一 task 過大該拆(8+ 檔、驗收超過三點講不完、標題含「and」)?
輸出格式: 逐項標明嚴重度,附「Task 編號或章節 + 具體建議文字 + 理由」,順序由重到輕:
  Critical(照做會做壞) / Required(執行前必改) / Optional(建議) / Nit(可忽略) / FYI
若文件尾端有「## Cross-Check Log」(為節省 token 只附最後一輪;更早的輪次同樣算已處置):
已處置議題除非有新論據不要重提;對「不採納」項目可提出
一次異議(項目前加 [異議] 並給出新理由),之後尊重第一位設計者的裁量。
若無實質補充,直接回「無重大補充」(仍須附上收斂問句行)。
回覆最後必須以單獨一行作結:「收斂問句:<你認為最關鍵的一個未決問題>」——只能提一個,選對這份
計畫影響最大者。若已無足以改變這份計畫的問題,寫「收斂問句:無」;不要為了湊問題而發明新議題
或擴大範圍——這一行是收斂訊號,不是出題義務。你是唯讀的共同設計者,禁止修改任何檔案。
EOF
  fi
  # 文件路徑經變數插值放在引導行,不進 heredoc —— prompt 本體保持零展開
  REVIEW_PROMPT="待審文件路徑: ${DOC}(類型: ${KIND})。stdin 為其完整內容。
$(access_note "$REPO_ROOT")
${HINT_BLOCK}${PROMPT_BODY}"
  # 只附最後一輪 Cross-Check Log(見 trim_crosscheck_log 的說明):
  # 舊行為是整份重送,實測讓 payload 在 12 輪內從 4,929 長到 26,758 字元。
  PAYLOAD="$(trim_crosscheck_log "$DOC")"
  DOC_FULL_CHARS="$(wc -m < "$DOC" | tr -d '[:space:]')"
  DOC_SENT_CHARS="$(printf '%s' "$PAYLOAD" | wc -m | tr -d '[:space:]')"
  if [ "${DOC_SENT_CHARS:-0}" -lt "${DOC_FULL_CHARS:-0}" ]; then
    # 與 diff 模式的排除回報同一個原則: 裁掉什麼一定要講,靜默截斷會讓呼叫端以為全都審過了。
    echo "[codex-review] 已裁切較早的 Cross-Check Log $(( DOC_FULL_CHARS - DOC_SENT_CHARS )) 字元(只送最後一輪)。" >&2
  fi
  SRC_INFO="doc=$DOC kind=$KIND"
else
  # ---------- diff 模式(預設): 相對 base 的整體 diff 第二意見 ----------
  # --- 決定 base branch ---
  if [ -z "$BASE" ]; then
    DETECT="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
    for c in "$DETECT" main master; do
      [ -n "$c" ] || continue
      if git rev-parse --verify -q "$c" >/dev/null 2>&1; then BASE="$c"; break; fi
    done
  fi
  if [ -z "$BASE" ] || ! git rev-parse --verify -q "$BASE" >/dev/null 2>&1; then
    echo "[codex-review] SKIP: 找不到可用的 base branch(試過 origin/HEAD、main、master)。" >&2
    echo "  用 --base <branch> 明確指定。" >&2
    exit 0
  fi

  # --- 產生整體 diff: merge-base 到工作區,涵蓋已 commit + 未 commit 的修正 ---
  MB="$(git merge-base "$BASE" HEAD 2>/dev/null)"
  [ -n "$MB" ] || MB="$BASE"
  DIFF_ALL="$(git diff "$MB")"
  if [ -z "$DIFF_ALL" ]; then
    echo "[codex-review] SKIP: $BASE 與工作區沒有差異,無需複查。"
    exit 0
  fi

  # --- 排除產生物/鎖檔(2026-08-24 新增) ---
  # set -f: 排除樣式含 * ,不關掉 glob 會在這裡被 pathname expansion 吃掉。
  EXCL=(); SECR=()
  set -f; OLDIFS="$IFS"; IFS='
'
  for sp in ${CODEX_REVIEW_EXCLUDE:-};        do [ -n "$sp" ] && EXCL+=("$sp"); done
  for sp in ${CODEX_REVIEW_SECRET_EXCLUDE:-}; do [ -n "$sp" ] && SECR+=("$sp"); done
  IFS="$OLDIFS"; set +f
  ALL_SPECS=(${EXCL[@]+"${EXCL[@]}"} ${SECR[@]+"${SECR[@]}"})

  EXCLUDED_FILES=""; ARTIFACT_FILES=""; SECRET_FILES=""
  # pathspec 用 ':/'(repo 根)而非 '.'(cwd 相對)——實測在子目錄下執行時,'.' 會把同 repo
  # 其他目錄的變更整批濾掉,而且還被標成「產生物」,等於靜默縮小複查範圍又給出錯誤理由。
  if [ "${#ALL_SPECS[@]}" -gt 0 ]; then
    # stderr 另存,不可 2>&1: git 的警告(例如 CRLF 轉換)會變成 payload 的一部分送給 codex
    # (2026-10-08 實際送出過)。只在失敗時讀它取錯誤訊息;成功時同樣的警告上面 DIFF_ALL
    # 已直接印到 stderr,不再重複。
    DIFF_ERR="$(mktemp 2>/dev/null)" && [ -n "$DIFF_ERR" ] || tmp_fail
    if ! DIFF="$(git diff "$MB" -- ':/' "${ALL_SPECS[@]}" 2>"$DIFF_ERR")"; then
      # 不接 rc 的話,pathspec 壞掉會讓 DIFF 為空 → 落到「全部變更都落在排除清單內」+ exit 0,
      # 把 git 錯誤當成良性 SKIP。那是 fail-open: 呼叫端會以為不用複查。
      echo "[codex-review] FAILED: 排除 pathspec 無效,diff 產生失敗——複查沒有發生,呼叫端不得視為已複查。" >&2
      echo "  git 訊息: $(head -2 "$DIFF_ERR")" >&2
      echo "  檢查 CODEX_REVIEW_EXCLUDE / CODEX_REVIEW_SECRET_EXCLUDE;或設 CODEX_REVIEW_EXCLUDE= 停用後重跑。" >&2
      rm -f "$DIFF_ERR"
      exit 1
    fi
    rm -f "$DIFF_ERR"
    NAMES_ALL="$(git diff --name-only "$MB" -- ':/' | sort)"
    NAMES_KEPT="$(git diff --name-only "$MB" -- ':/' "${ALL_SPECS[@]}" | sort)"
    if [ "${#SECR[@]}" -gt 0 ]; then
      NAMES_NOSECRET="$(git diff --name-only "$MB" -- ':/' ${EXCL[@]+"${EXCL[@]}"} | sort)"
    else
      NAMES_NOSECRET="$NAMES_KEPT"
    fi
    EXCLUDED_FILES="$(comm -23 <(printf '%s\n' "$NAMES_ALL") <(printf '%s\n' "$NAMES_KEPT") | tr '\n' ' ')"
    ARTIFACT_FILES="$(comm -23 <(printf '%s\n' "$NAMES_ALL") <(printf '%s\n' "$NAMES_NOSECRET") | tr '\n' ' ')"
    SECRET_FILES="$(comm -23 <(printf '%s\n' "$NAMES_NOSECRET") <(printf '%s\n' "$NAMES_KEPT") | tr '\n' ' ')"
    # 呼叫端給的排除規則逐條核對: 單獨套用後變更檔清單與全部相同 = 這條沒有排掉任何東西。
    # 只警示、不中止(多送不會漏審,只是浪費額度與注意力);整體 pathspec 已在上面驗過有效。
    if [ "$CODEX_REVIEW_EXCLUDE_GIVEN" = 1 ]; then
      for sp in ${EXCL[@]+"${EXCL[@]}"}; do
        # 抄自預設清單的條目不檢查(多數 repo 本來就沒有 dist／vendor,檢查只會產生假警示而讓警示被習慣性忽略)
        case $'\n'"$CODEX_REVIEW_EXCLUDE_DEFAULT"$'\n' in *$'\n'"$sp"$'\n'*) continue ;; esac
        if [ "$(git diff --name-only "$MB" -- ':/' "$sp" 2>/dev/null | sort)" = "$NAMES_ALL" ]; then
          echo "[codex-review] 警示: CODEX_REVIEW_EXCLUDE 的這條規則沒有排掉任何變更檔案: $sp" >&2
          case "$sp" in
            [[:space:]]*) echo "  這條規則開頭有空白,git 不會把它當成 pathspec magic(縮排過的多行字串常見);把每行開頭的空白拿掉。" >&2 ;;
            # :( 長寫法與 :! :^ 短寫法都算(方括號內 ! 與 ^ 跳脫,免得被當成取反)
            *[[:space:]]:[\(\!\^]*) echo "  CODEX_REVIEW_EXCLUDE 以【換行】分隔;這條含空白又含第二個 pathspec magic,看起來是用空白分隔的多條規則被當成了一條。" >&2 ;;
          esac
        fi
      done
    fi
  else
    DIFF="$DIFF_ALL"
  fi
  if [ -z "$DIFF" ]; then
    echo "[codex-review] SKIP: 全部變更都落在排除清單內($EXCLUDED_FILES),本次不送出。" >&2
    echo "  要連這些檔案一起複查: CODEX_REVIEW_EXCLUDE= CODEX_REVIEW_SECRET_EXCLUDE= bash codex-review.sh ..." >&2
    exit 0
  fi
  if [ -n "$EXCLUDED_FILES" ]; then
    ALL_CH="$(printf '%s' "$DIFF_ALL" | wc -m | tr -d '[:space:]')"
    KEPT_CH="$(printf '%s' "$DIFF" | wc -m | tr -d '[:space:]')"
    [ -n "$ARTIFACT_FILES" ] && echo "[codex-review] 已排除 $(( ALL_CH - KEPT_CH )) 字元未送出;其中建置產物: $ARTIFACT_FILES" >&2
  fi
  if [ -n "$SECRET_FILES" ]; then
    # 這一類是「排除 + 大聲講」,不是靜默略過: 不把金鑰內容送給外部服務,
    # 但它出現在 diff 裡本身就是安全鐵律 #1(secrets 不進版控)的違反,必須被看見。
    echo "[codex-review] 警示: 本次變更含疑似機密檔案,內容【未送出】也【未被複查】: $SECRET_FILES" >&2
    echo "  secrets 不得進版控。請自行確認這些檔案該不該在 repo 裡;若是誤加,改用 secrets manager 或 env 並輪替已外洩的憑證。" >&2
  fi

  # --- 第二意見 review prompt(人類可讀) ---
  # 改用 PROMPT_BODY + 引導行組裝(對齊 doc 模式): 工作根路徑要插值,而 prompt 本體必須維持
  # quoted heredoc 的零展開——diff 內容裡的 $ 與反引號不能被 shell 碰到。
  read -r -d '' PROMPT_BODY <<'EOF'
你是獨立的第二位 code reviewer。第一輪五軸 review 已完成、所有 required/critical 已修正。
針對這次變更的 git diff(在 stdin),只回報「前一輪可能遺漏的問題」或「值得調整的建議」,不重述已明顯正確的部分。
diff 只是變更片段,不是全部事實: 改動點周圍的程式碼、呼叫端、既有測試與型別定義都在工作根裡,
判斷「這個改動會不會壞」通常需要讀它們——請善用工具查證後再下判斷。
逐項標明嚴重度並附「檔案:行 + 依據標註 + 具體理由」,順序由重到輕:
  Critical(阻斷合併) / Required(合併前必修) / Optional(建議) / Nit(可忽略) / FYI
五個檢查軸: 正確性(邊界、錯誤路徑、測試覆蓋) / 可讀性與簡潔 / 架構(重複、邊界、循環相依) /
  安全(硬編 secrets、輸入驗證、輸出編碼、authz、加密演算法) / 效能(N+1、無界迴圈、同步阻塞)。
若無實質遺漏,直接回「無重大遺漏」(仍須附上收斂問句行)。
回覆最後必須以單獨一行作結:「收斂問句:<你認為最關鍵的一個未決問題>」——只能提一個,選對這次
變更風險最大者。若已無足以改變這次變更的問題,寫「收斂問句:無」;不要為了湊問題而發明新議題。
你是唯讀第二意見,禁止修改任何檔案。
EOF
  REVIEW_PROMPT="$(access_note "$REPO_ROOT")
${HINT_BLOCK}${PROMPT_BODY}"
  PAYLOAD="$DIFF"
  SRC_INFO="base=$BASE (merge-base=${MB:0:12})"
  [ -z "$LINE_ID" ] || SRC_INFO="$SRC_INFO line=$LINE_ID"
fi
[ "$HINT_N" -eq 0 ] || SRC_INFO="$SRC_INFO hint=${HINT_N}條"

# --- 輪次 ledger 與 resume 決策(2026-08-24 新增) ---
# 為什麼腳本不再完全無狀態: codex 的 prompt_cache_key = session_id,每次 `codex exec` 都開
# 新 session ⇒ payload 永遠拿不到快取折扣。唯一能把上一輪內容變成 cached input 的做法是
# `codex exec resume <id>`。本機實測(gpt-5.6-luna,同一份 payload):
#     fresh : input 14,913 / cached  9,984 → 未快取 4,929
#     resume: input 14,943 / cached 14,080 → 未快取   863   (未快取 input 降 82%)
# 狀態只放在 $CODEX_REVIEW_STATE,不碰 repo、不碰待審文件——文件裡的 Cross-Check Log 仍是
# 收斂協議的權威來源,ledger 只補上 diff 模式先前完全沒有的輪次概念。
if [ "$DOC_MODE" -eq 1 ]; then
  MODE_NAME="doc"; LEDGER_TARGET="$DOC"; MAX_ROUNDS="$MAX_ROUNDS_DOC"
elif [ -n "$LINE_ID" ]; then
  MODE_NAME="diff"; LEDGER_TARGET="line=$LINE_ID"; MAX_ROUNDS="$MAX_ROUNDS_DIFF"
else
  MODE_NAME="diff"; LEDGER_TARGET="$BASE@$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"; MAX_ROUNDS="$MAX_ROUNDS_DIFF"
fi
# 複查線的 repo 部分用 git common dir,不用工作根(2026-12-11 項目 444 G): 工作根(show-toplevel)每個
# worktree 都不同,於是「每輪開新 worktree」的複查線每次都是第 1 輪,上限從不生效——434 這條線問了
# 4 次、加上同日的 442 共 5 次,合計 326 萬 input,一次超限警示都沒印。common dir 是同一 repo 所有
# worktree 共用的 .git,必須取絕對路徑(預設輸出在主工作樹是相對的 .git)。
# 這只讓既有上限真正生效,沒有放寬: 具名分支仍以 base@分支 各自成線(換分支 = 換複查線的既有裁定不變),
# 同一分支換到別的 worktree 仍是同一線;每輪換 --base 或每輪開新 detached worktree 的呼叫端用 --line
# 宣告延續。detached HEAD 沒有分支名可分辨,key 仍用工作根(2026-12-14 Home 裁定): 併成 base@HEAD 一線會把
# 不相干的複查算在一起,超限警示叫人停下就可能擋掉正常的審查;434 那幾輪每輪換 base,併線也併不到。
# ~/.claude 這類三個 repo 共用工作樹的情況: common dir 與產生 diff 的 git 呼叫看的是同一個 repo
# (都由 cwd 的 .git 決定),兩者一致。
# 已知殘餘: 同一條線兩個 worktree【同時】送審時,兩邊都讀到上一輪的輪數、各自寫回同一個值,少計一輪
# (state 與快照仍是 tmp+mv 原子寫入,不會半份)。方向是少警示不是誤擋,沒有加鎖。
LEDGER_REPO="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
[ -n "$LEDGER_REPO" ] || LEDGER_REPO="$REPO_ROOT"   # 不在 git repo(doc 模式)時退回工作根
if [ "$LEDGER_TARGET" = "$BASE@HEAD" ] && [ "$MODE_NAME" = "diff" ]; then
  LEDGER_REPO="$REPO_ROOT"
  echo "[codex-review] 提示: detached HEAD 的輪數只在這個工作根累計;若這是跨 worktree 的同一條複查線,每輪帶同一個 --line <id>。" >&2
fi
SKEY="$(state_key "$LEDGER_REPO" "$MODE_NAME" "$LEDGER_TARGET")"
STATE_FILE="$CODEX_REVIEW_STATE/$SKEY.state"
SNAP_FILE="$CODEX_REVIEW_STATE/$SKEY.payload"
# 上一輪的欄位一律讀同一份副本: 並行的另一輪中途換掉 state 時,不會拼出「A 的快照、B 的 session」。
STATE_VIEW="$(mktemp 2>/dev/null)" && [ -n "$STATE_VIEW" ] || tmp_fail
cp "$STATE_FILE" "$STATE_VIEW" 2>/dev/null || : > "$STATE_VIEW"
PREV_ROUNDS="$(state_get "$STATE_VIEW" rounds)"
case "$PREV_ROUNDS" in ''|*[!0-9]*) PREV_ROUNDS=0 ;; esac   # ledger 讀不到/損毀一律當 0,不阻斷
# 閒置重置: 輪次警示要抓的是「這一輪 review 裡問了幾次」,不是「這個 repo 歷史上問過幾次」。
# 沒有重置的話,一個 repo 用滿 3 次之後往後每一次 diff 複查都會警示,兩天內就退化成背景雜訊
# ——那等於沒解決原本的問題。一輪 review 的時間尺度是分鐘,隔了數小時的下一次就是新的一輪。
LEDGER_TS="$(state_get "$STATE_VIEW" last_ts)"
case "$LEDGER_TS" in ''|*[!0-9]*) LEDGER_TS=0 ;; esac
if [ "$LEDGER_TS" -gt 0 ] && [ "$(( $(now_ts) - LEDGER_TS ))" -gt "$CODEX_ROUND_RESET" ]; then
  PREV_ROUNDS=0
fi
ROUND_NO=$((PREV_ROUNDS + 1))

if [ "$ROUND_NO" -gt "$MAX_ROUNDS" ]; then
  echo "[codex-review] 超限警示: 這條複查線($MODE_NAME:$LEDGER_TARGET)本次是第 $ROUND_NO 次諮詢,超過上限 $MAX_ROUNDS。" >&2
  over_limit_hint "$MODE_NAME" "$ROUND_NO"
  if [ "$MODE_NAME" = "diff" ]; then
    echo "  diff 模式的協議是「一輪 review 一次」(not per file or per fix),而且只在要交付的 HEAD 送審。若這是「修一處就再叫一次」,請把該輪必修項全部修完後一次送出。" >&2
    echo "  例外: 計數輪次結束後,交付 HEAD 因併 main、CI 修正等又有沒複查過的差異時,交付契約要求的差異補審照做,用 --base <上次審過的 commit> 只送差異;它又出現新的必修就停下回報。" >&2
  else
    echo "  檢查是否在追新戰線而非收斂舊問題。" >&2
  fi
fi

# resume 只把【歷史】變成 cached(0.1x),新訊息永遠全價。所以 resume 輪一定要送 delta;
# 送全文 = 全價全文 + 額外的 cached 歷史,嚴格劣於 fresh。改這段前先讀懂這一句。
SESSION_MODE="fresh"; RESUME_ID=""; DELTA=""; RESUME_AGE=0
# 快照比對【與 resume 無關,永遠做】: 用途有兩個——去重(內容沒變就不送)與算 delta。
# 去重是獨立的成本攔截,不能因為 resume 預設關閉就跟著失效。
#
# 去重【必須直接比內容】,不可拿 delta 是否為空來判斷(2026-08-24 review 抓到的 Critical):
# per-file delta 只迭代【本輪】diff 裡出現的檔案,所以「上一輪有、本輪已還原」的檔案不會
# 產生任何區塊 → delta 為空 → 被誤判成「與上一輪完全相同」。實測: round1 改 a.txt 與
# b.txt;round2 還原 b.txt,實際仍有 a.txt 的變更,卻回報「完全相同」並 exit 0 ——
# 而那正是最需要複查的一輪(照 codex 建議還原後再問一次)。
# 快照也先複製再用,並核對它就是這份 state 記的那一輪(見 persist_ledger)。對不上(含舊 state 沒記雜湊、
# 複製失敗)一律當作沒有上一輪快照: 多送一次,不會漏送。
PREV_SNAP=""
if [ "$PREV_ROUNDS" -gt 0 ] && [ -s "$SNAP_FILE" ]; then
  PREV_SNAP="$(mktemp 2>/dev/null)" && [ -n "$PREV_SNAP" ] || { rm -f "$STATE_VIEW"; tmp_fail; }
  PREV_SHA="$(state_get "$STATE_VIEW" payload_sha)"
  if ! cp "$SNAP_FILE" "$PREV_SNAP" 2>/dev/null || [ -z "$PREV_SHA" ] || [ "$(stream_sha < "$PREV_SNAP")" != "$PREV_SHA" ]; then
    echo "[codex-review] 注意: 上一輪的快照與 state 不是同一輪(並行送審?),本輪視為沒有上一輪快照,走 fresh 送全文。" >&2
    rm -f "$PREV_SNAP"; PREV_SNAP=""
  fi
fi
if [ -n "$PREV_SNAP" ] \
   && [ "$(state_get "$STATE_VIEW" model)" = "$MODEL" ] \
   && [ "$(state_get "$STATE_VIEW" effort)" = "$EFFORT" ]; then
  PAY_TMP="$(mktemp 2>/dev/null)" && [ -n "$PAY_TMP" ] || { rm -f "$STATE_VIEW" "$PREV_SNAP"; tmp_fail; }
  # 寫不完整(磁碟／配額滿)的檔拿去比對,可能剛好等於上一輪而誤 SKIP,所以寫入失敗也結束。
  printf '%s\n' "$PAYLOAD" > "$PAY_TMP" || { rm -f "$PAY_TMP" "$STATE_VIEW" "$PREV_SNAP"; tmp_fail; }

  # 去重限同一工作根、同一比較基底: diff 逐位元相同時,沒出現在 diff 裡的呼叫端仍可能不同(輪數照複查線累計)。
  if [ "$CODEX_REVIEW_FORCE" != "1" ] && cmp -s "$PREV_SNAP" "$PAY_TMP" \
     && [ "$(state_get "$STATE_VIEW" repo_root)" = "$REPO_ROOT" ] \
     && [ "$(state_get "$STATE_VIEW" base_sha)" = "${MB:-}" ]; then
    rm -f "$PAY_TMP" "$PREV_SNAP" "$STATE_VIEW"
    echo "[codex-review] SKIP: 送出內容與上一輪(第 $PREV_ROUNDS 輪)完全相同,沒有新東西可複查。" >&2
    echo "  先套用修正再複查;若確定要重問同一份內容(上一輪回覆不完整、或想換角度再問),設 CODEX_REVIEW_FORCE=1 重跑。" >&2
    [ "$DOC_MODE" -eq 1 ] || echo "  註: git diff 看不到未追蹤的新檔,新增檔案請先 git add -N。" >&2
    emit_telemetry SKIP_DEDUP
    exit 0
  fi

  # delta 只有 resume 會用到,fresh 路徑(預設)不必算。
  if [ "$CODEX_REVIEW_RESUME" = "1" ]; then
    if [ "$DOC_MODE" -eq 1 ]; then
      DELTA="$(diff -u "$PREV_SNAP" "$PAY_TMP" 2>/dev/null | tail -n +3)"
    else
      DELTA="$(diff_delta_per_file "$PREV_SNAP" "$PAY_TMP" 2>/dev/null)"
      printf '%s' "$DELTA" | grep -q '^diff --git ' || DELTA=""   # 只有「未變更清單」不算 delta
    fi
    PREV_ID="$(state_get "$STATE_VIEW" session_id)"
    PREV_TS="$(state_get "$STATE_VIEW" last_ts)"
    PREV_POLICY="$(state_get "$STATE_VIEW" prompt_policy)"
    case "$PREV_TS" in ''|*[!0-9]*) PREV_TS=0 ;; esac
    AGE=$(( $(now_ts) - PREV_TS ))
    # 每條複查線各自的 TTL 修正值: 上一次 resume 沒吃到歷史快取時,由 persist_ledger 寫入
    # 「當時的間隔 / 2」,下次就用更短的窗口再試。命中就清掉,回到全域 TTL。
    # 註: 下限鉗在 10s,所以只有在使用者調高 CODEX_RESUME_TTL 時這條校正才會改變行為。
    TTL_HINT="$(state_get "$STATE_VIEW" resume_ttl_hint)"
    case "$TTL_HINT" in ''|*[!0-9]*) TTL_HINT="$CODEX_RESUME_TTL" ;; esac
    EFF_TTL="$CODEX_RESUME_TTL"
    [ "$TTL_HINT" -lt "$EFF_TTL" ] && EFF_TTL="$TTL_HINT"
    PREV_ROOT="$(state_get "$STATE_VIEW" repo_root)"
    if [ -n "$PREV_ROOT" ] && [ "$PREV_ROOT" != "$REPO_ROOT" ]; then
      # 複查線跨 worktree 共用之後(見 LEDGER_REPO),上一個 session 的 --cd 與 access_note 宣告的是
      # 另一個工作根;續用它會讓 codex 在舊工作根查證,而 resume 輪的 prompt 不再重送路徑。放在第一關。
      echo "[codex-review] 注意: 這條複查線的上一輪在另一個工作根($PREV_ROOT),本輪走 fresh 送全文。" >&2
    elif [ "$(state_get "$STATE_VIEW" codex_home)" != "$RUN_CODEX_HOME" ]; then
      # session 存在上一輪那個 home 的 session store 裡,換了 home 就接不到
      echo "[codex-review] 注意: 這條複查線的上一輪用的是另一個 codex home,本輪走 fresh 送全文。" >&2
    elif [ "$(state_get "$STATE_VIEW" hint_sha)" != "$HINT_SHA" ]; then
      # 舊 session 的歷史裡是上一份提示(或沒有提示),resume 輪不重送 prompt 本體
      echo "[codex-review] 注意: 定位提示與上一輪不同,本輪走 fresh 送全文。" >&2
    elif [ -z "$DELTA" ]; then
      # 內容有變(否則上面已 SKIP),但算不出可送的 delta —— 例如變更只是「某檔案被還原」。
      # 送半份比送全文危險,退 fresh。
      echo "[codex-review] 注意: 算不出可送的增量(可能是變更為「還原某檔案」),本輪走 fresh 送全文。" >&2
    elif [ "$(printf '%s' "$DELTA" | wc -m | tr -d '[:space:]')" -ge "$(printf '%s' "$PAYLOAD" | wc -m | tr -d '[:space:]')" ]; then
      # delta 不比全文小就沒有 resume 的意義(小文件的 unified diff 常比原文還長),退 fresh。
      echo "[codex-review] 注意: 增量不比全文小,resume 沒有效益,本輪走 fresh 送全文。" >&2
    elif [ "${PREV_POLICY:-}" != "$PROMPT_POLICY_VERSION" ]; then
      # 舊 session 的對話歷史裡是舊版 access_note,而 resume 輪只說「規則同先前輪次」——
      # 那一輪會沿用舊政策,新的讀取範圍限制靜默失效。省 token 不值得換掉這個。
      echo "[codex-review] 注意: 這條複查線的 session 建立於 prompt 政策 v${PREV_POLICY:-未記錄}(現行 v$PROMPT_POLICY_VERSION),本輪走 fresh 送全文——resume 會沿用舊政策的對話歷史,新的限制不會生效。" >&2
    elif [ -n "$PREV_ID" ] && [ "$AGE" -ge 0 ] && [ "$AGE" -lt "$EFF_TTL" ]; then
      SESSION_MODE="resume"; RESUME_ID="$PREV_ID"; RESUME_AGE="$AGE"
    elif [ -n "$PREV_ID" ]; then
      # 窗口之外 resume 反而更貴(歷史全額重送,還多帶上輪的回覆),直接退 fresh 送全文。
      echo "[codex-review] 注意: 距上一輪 ${AGE}s 已超出快取窗口(${EFF_TTL}s),本輪走 fresh 送全文。" >&2
    fi
  fi
  rm -f "$PAY_TMP"
fi
rm -f "$STATE_VIEW" ${PREV_SNAP:+"$PREV_SNAP"}

# resume 輪的指示: 歷史已在對話裡,這裡只描述「新增了什麼」與「要回報什麼」。
# 收斂問句合約行在這裡同樣必須要求——它是收斂協議唯一的機制載體(fresh 輪在 REVIEW_PROMPT)。
RESUME_PROMPT="這是同一份待審對象的下一輪諮詢(第 ${ROUND_NO} 輪)。先前輪次的完整內容已在本對話歷史中,不再重送;以下只給自上一輪以來的變更。
請沿用先前的檢查面向與輸出格式(嚴重度由重到輕),只回報兩類: (a) 這些變更帶來的新問題; (b) 先前指出但仍未解決的問題。已解決的不必重述。
若兩類都沒有,直接回「無重大遺漏」。
回覆最後必須以單獨一行作結:「收斂問句:<你認為最關鍵的一個未決問題>」——只能提一個;已無足以改變產出的問題就寫「收斂問句:無」,不要為了湊問題而擴大範圍。
角色、讀取範圍與依據標註規則同先前輪次(整段不重送以省 token): 你是第二意見不是分析者,
查證限於待審內容觸及的檔案及其直接關聯,不讀 log/產生物/大型資料檔/工作根以外的路徑;
需要範圍外的東西就講出來由呼叫端取;無網路;每項發現標【已讀】或【推論】。唯讀,禁止修改任何檔案。"

# --- 送出前的輸入長度守門(2026-08-12 新增) ---
# 為什麼要在送出前擋: codex 對超長 payload 是在 turn/start 就拒絕,跑都沒跑。等它回錯誤才發現,
# 已經白等一輪(實測 admin 那份 136 萬字元的 diff 等了 9 分鐘才拿到錯誤),而且錯誤訊息容易被
# 誤讀成額度問題。先量再送:超標時直接印出實際大小、上限與可行的縮小做法,exit 1(＝複查沒有
# 發生,呼叫端不得放行),不浪費一次往返。
# 上限取 codex 回報的 max_chars(1048576);字元數以 wc -m 計(非位元組)——錯誤訊息講的是
# characters,中文註解在 UTF-8 下一字 3 bytes,用 wc -c 會高估到誤擋。
# 保留 2% 餘裕: PAYLOAD 之外 codex 還會附上 REVIEW_PROMPT 與自身的系統訊息。
CODEX_MAX_CHARS=1048576
# resume 輪送的是 delta,守門與遙測都要量【實際送出的東西】,不是完整 payload。
if [ "$SESSION_MODE" = "resume" ]; then SEND_PAYLOAD="$DELTA"; else SEND_PAYLOAD="$PAYLOAD"; fi
PAYLOAD_CHARS="$(printf '%s' "$SEND_PAYLOAD" | wc -m | tr -d '[:space:]')"
FULL_CHARS="$(printf '%s' "$PAYLOAD" | wc -m | tr -d '[:space:]')"
CODEX_SAFE_CHARS=$(( CODEX_MAX_CHARS * 98 / 100 ))
if [ "${PAYLOAD_CHARS:-0}" -gt "$CODEX_SAFE_CHARS" ]; then
  echo "[codex-review] FAILED: 輸入過長,未送出——複查沒有發生,呼叫端不得視為已複查。" >&2
  echo "  實際 ${PAYLOAD_CHARS} 字元 / 安全上限 ${CODEX_SAFE_CHARS}(codex 硬上限 ${CODEX_MAX_CHARS})。" >&2
  if [ -n "$DOC" ]; then
    echo "  縮小做法: 該文件已超過單次諮詢可容納的長度,請拆節後分次諮詢。" >&2
  else
    echo "  縮小做法(擇一):" >&2
    echo "    1. 縮小 --base 範圍(逐 commit 或逐主題複查,而非一次比整輪):" >&2
    echo "       bash codex-review.sh --severity <sev> --base <較近的 commit>" >&2
    echo "    2. 排除測試檔等佔比高但風險低的路徑後另行複查(測試檔往往佔 diff 大半)。" >&2
    echo "    3. 分批: 先複查高風險檔案,再單獨複查其餘。" >&2
  fi
  emit_telemetry TOO_LARGE
  exit 1
fi

# --- 軟性大小警示: 硬守門是 1M 字元,實務上等於沒有(實測最大一次只有 54,302) ---
if [ "${PAYLOAD_CHARS:-0}" -gt "$CODEX_WARN_CHARS" ]; then
  echo "[codex-review] 警示: 本次送出 ${PAYLOAD_CHARS} 字元(軟性警示線 ${CODEX_WARN_CHARS})。" >&2
  echo "  這個量級的 payload 每輪都會全額計費。考慮縮小 --base 範圍、或先分主題複查。" >&2
fi

# --- codex 諮詢: 模型由來源嚴重度決定,唯讀 ---
if [ "$SESSION_MODE" = "resume" ]; then
  SEND_INFO="round=$ROUND_NO resume(${RESUME_ID:0:8}) delta ${PAYLOAD_CHARS}/${FULL_CHARS} 字元"
else
  SEND_INFO="round=$ROUND_NO fresh 全文 ${PAYLOAD_CHARS} 字元"
fi
echo "[codex-review] $SRC_INFO | 來源嚴重度=$SEV_SHOWN → $MODEL / $EFFORT | $SEND_INFO" >&2
# 輸出邊串流給使用者、邊留存一份,供事後判斷是否被用量上限擋下。
# stderr 另存不與 review 內容混流,才能只對 stderr 套用較寬鬆的 429 判定。
# trap 先掛: 任何一個建不出來,前面已建的也要清掉。先清空,免得刪到環境裡同名變數指的檔。
ERR_FILE=""; RC_FILE=""; JSON_FILE=""; LAST_FILE=""
trap 'rm -f "$ERR_FILE" "$RC_FILE" "$JSON_FILE" "$LAST_FILE"' EXIT
ERR_FILE="$(mktemp 2>/dev/null)" && [ -n "$ERR_FILE" ] || tmp_fail
RC_FILE="$(mktemp 2>/dev/null)" && [ -n "$RC_FILE" ] || tmp_fail
JSON_FILE="$(mktemp 2>/dev/null)" && [ -n "$JSON_FILE" ] || tmp_fail
LAST_FILE="$(mktemp 2>/dev/null)" && [ -n "$LAST_FILE" ] || tmp_fail

# --- 把 codex 的工作根釘在 repo 根(2026-08-31 加入;2026-09-07 訂正下方的因果) ---
# 【2026-09-07 訂正】本段原本寫「codex exec 的 cwd 是呼叫端的 cwd,所以 --cd 之後相對路徑就
# 會落在 repo 根」。那個因果是錯的,而且與 PROMPT_POLICY_VERSION=3 上方的實測直接矛盾——
# 實測(四模型六次呼叫、無一例外): codex 的【shell 工具】cwd 是 C:\,--cd 並沒有改變它,
# 相對路徑一律解析到 C:\ 而失敗。所以相對路徑的問題【不是】這裡修好的,是 access_note v3
# 在 prompt 層要求絕對路徑才修好的。兩段講的是不同層次,別再把它們混為一談。
# 【2026-12-09 補註】cwd 現況與 access_note v5 的改動見 PROMPT_POLICY_VERSION=5 上方的註解。
# 那 --cd 與這次 cd 實際買到什麼(仍然要保留): codex 的 trust/git-repo 判定與相對 pathspec
# 的解析基準,以及讓 access_note 宣告的路徑與 codex 認定的工作根一致——宣告與事實不符
# 比不宣告更糟。`codex exec resume` 【沒有】--cd 旗標(實測 --help 只有 --skip-git-repo-check
# / --ephemeral),所以另外實際 cd 一次把兩條路徑都蓋住。
# 此時 PAYLOAD 已算完,後續只寫絕對路徑的 state,cd 安全。
# fail-closed: 工作根進不去代表宣告的前提不成立,不可帶著錯的宣告去諮詢。
if ! cd "$REPO_ROOT" 2>/dev/null; then
  echo "[codex-review] FAILED: 無法進入工作根 $REPO_ROOT,複查沒有發生——呼叫端不得視為已複查。" >&2
  emit_telemetry FAILED
  exit 1
fi

# 為什麼改用 --json: 人類模式只印 `tokens used <總數>`,拿不到 cached/input 拆分,
# 沒有拆分就沒有 cache hit rate 可言。--json 的 turn.completed 事件帶
# {input_tokens, cached_input_tokens, cache_write_input_tokens, output_tokens,
#  reasoning_output_tokens},而 review 本體改由 -o 取得(乾淨的最後一則訊息)。
# 附帶好處: --json 不再回顯 prompt/payload,先前那一整類「transcript 回顯把限制字樣/
# hunk header 的 429 帶進判定」的誤判來源直接消失(判定邏輯仍保留,不靠這個假設)。
# stderr 仍即時透出(codex 一開跑就寫 "Reading additional input from stdin..."),
# 另用 awk 把事件名轉成進度行,取代舊版靠 transcript 串流看「還在跑」。
#
# resume 分支【必須】明確帶 -c sandbox_mode="read-only":
# `codex exec resume` 沒有 -s/--sandbox 旗標(實測 0.148.0),而使用者 config.toml 可能有
# [windows] sandbox = "elevated" 這種設定。不明確壓回唯讀就等於把沙箱交給環境決定——
# 認證/權限路徑上「還不知道」與「確認不需要」是兩件事,一律 fail-closed。
# 已實測: `exec resume <id> - -c sandbox_mode="read-only" --strict-config` rc=0 且
# header 顯示 `sandbox: read-only`。
# resume 關閉(預設)時 session 檔永遠不會被用到,沒有理由把整份 diff/文件連同回覆永久
# 寫進 ~/.codex 的 session store。只有開啟 resume 才需要落地。
EPHEMERAL_FLAG=""
[ "$CODEX_REVIEW_RESUME" = "1" ] || EPHEMERAL_FLAG="--ephemeral"
# 關掉 codex 的 memories(2026-10-08 實測): 使用者 config 開著 features.memories 時,每次都注入
# 約 7.3k 字元的 Memory 區塊,而 gpt-6-luna 有 5/9 次因此去讀工作根以外的
# ~/.codex/memories/MEMORY.md(sol 0/12)。複查不需要它;以非 ephemeral rollout 前後比對驗證
# 這個旗標確實讓區塊消失(不是只看 config 被接受)。下面的 --ignore-user-config 之後使用者
# config 本來就不讀,這行仍保留:codex 的 memories 預設值不保證是關的。
NO_MEMORIES_FLAG="features.memories=false"
# 不讀使用者的 config.toml(2026-10-13 新增,取代「點狀覆寫就好」的舊判斷):
# ~/.codex 是 CLI 與 Codex 桌面版【共用】的 home,桌面版的 computer-use 會自己往裡面寫
# notify(codex-computer-use.exe)、[mcp_servers.node_repl] 與 unified-computer-use plugin
# (cua_repl MCP)。於是每次 `codex exec` 一啟動就拉起 cua_node 的 node_repl.exe,而 0.162.1
# 的 sandbox setup 要【獨佔】同一個檔改 ACL → os error 32 → setup refresh had errors →
# 每一次 shell 呼叫都失敗,複查全程讀不到檔(實測: 監看程序清單看到 codex.exe 拉起
# node_repl.exe;關掉這三項後 shell 立即恢復)。點狀關閉擋不住「明天桌面版又注入一個新的」,
# 而無人值守的複查本來就不需要使用者的任何 MCP/plugin/notify,所以整份不讀。
# 唯一需要沿用的是 [windows] sandbox(沙箱修復依賴它):從使用者 config 讀出原值帶回,
# 不寫死——使用者日後改它時這裡跟著走;讀不到就不帶,交給 codex 預設。
CODEX_CFG="$USER_CODEX_HOME/config.toml"
# 解析要容得下 TOML 的行尾註解(`[windows] # x`、`sandbox = "elevated" # x`,2026-10-13 codex
# 複查抓到第一版會把後者讀成 elevated#x);值只接受單純的模式字,因為要拼進 -c 覆寫。
# 多行字串("""／''')裡的行可能長得像段落或鍵(例如 developer_instructions 裡的範例),整段略過。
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
# --disable plugins(2026-10-17): codex-cli 0.162.1 的 --ignore-user-config 只忽略 config.toml,
# 擋不住 ~/.codex/plugins/cache/ 下桌面版安裝的遠端 app plugin 自帶的 MCP(實例 firecrawl:每次
# codex exec 都啟動並認證失敗,stderr 出現 rmcp::transport::worker ... mcp.firecrawl.dev)。
# 對照實驗(照本腳本隔離參數、read-only sandbox、讀探針檔)重複兩次: 基準組 firecrawl/rmcp 各 1 行,
# --disable plugins 組 0 行且 shell 正常。--disable remote_plugin、--disable apps 對這個 MCP 實測無效。
# exec 與 exec resume 都接受 --disable。
# --disable apps 與 skills.bundled.enabled=false(2026-12-14 項目 444 A)是另一個目的: 拿掉審查用不到的
# app connector 與內建 skill 的前綴,不是用來擋上面的 MCP(--disable plugins 仍不可少)。
ISOLATE_ARGS=(--ignore-user-config --disable plugins --disable apps -c skills.bundled.enabled=false)
[ -n "$USER_WIN_SANDBOX" ] && ISOLATE_ARGS+=(-c "windows.sandbox=\"$USER_WIN_SANDBOX\"")

# 只給 codex 子程序一個【不存在】的 LOCALAPPDATA(2026-10-14,--ignore-user-config 管不到這條):
# codex-cli 0.162.1 每次 shell 前都先跑 sandbox setup refresh,而 refresh 會無條件走訪
# %LOCALAPPDATA%\OpenAI\Codex\runtimes 整棵樹重設 ACL,任何一個檔打不開整次 refresh 就算失敗。
# Codex 桌面版常駐的 codex-computer-use-swift.exe 正握著該樹內的 VCRUNTIME140_1.dll →
# os error 32 → "setup refresh had errors" → codex 的每一次 shell 呼叫都失敗(讀不到任何檔),
# 輸出格式卻完整、本腳本照印 完成(…)。本腳本的複查用不到桌面版的任何 runtime,所以讓子程序
# 看到的 LOCALAPPDATA 底下沒有那棵樹(路徑刻意【不建立】,走 NotFound 分支略過那一步)。
# 只略過 ACL 授權的走訪,沙箱沒有放寬。覆寫只掛在 codex 子程序上(見 codex_cmd),腳本自己與
# 其他子程序的環境不變;非 Windows 時什麼都不做。
# 【判斷 Windows 不能看 LOCALAPPDATA 有沒有值】: 上游 local_app_data_root()(windows-sandbox-rs
# setup_runtime_bin.rs)在 LOCALAPPDATA 沒設時會退回 %USERPROFILE%\AppData\Local,又走回出問題的樹。
# 所以 Windows 上一律覆寫(不管原本有沒有設),改看 OS=Windows_NT(Git Bash 繼承自 Windows)或
# uname 是 MINGW／MSYS／CYGWIN。WSL／Linux／macOS 兩者皆非,不動。
# 實測對照(只差這個變數): 無覆寫 → sandbox.<日期>.log 出現 os error 32、codex 回 SHELL-FAILED;
# 有覆寫 → shell 正常,讀到探針檔內容。
# 已知殘餘: refresh 另外還會走訪 %USERPROFILE%\.cache\codex-runtimes(上游 runtime_paths 的第二條),
# 那棵樹不受 LOCALAPPDATA 影響;目前沒有程序鎖它,哪天被鎖會是同一個症狀、需要另外處理。
NO_LOCALAPPDATA=""
case "${OS:-}|$(uname -s 2>/dev/null)" in
  *Windows_NT*|*MINGW*|*MSYS*|*CYGWIN*)
    # 路徑刻意【不建立】(NotFound 才會略過那一步),名稱帶 no-localappdata 以便在 log 裡辨認。
    NO_LOCALAPPDATA="$RUN_CODEX_HOME/eng-flow-no-localappdata"
    # 原生 Windows 程式要 Windows 形式的路徑;Git Bash 才有 cygpath,沒有就原樣用。
    # cygpath 失敗或印出空字串時【保留原路徑】: 直接把 $(cygpath …) 的結果賦值會讓 NO_LOCALAPPDATA
    # 變空,codex_cmd 於是走不覆寫的分支——覆寫靜默失效,症狀就是 shell 全失敗卻照印 完成(…)。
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
{ { if [ "$SESSION_MODE" = "resume" ]; then
      printf '%s\n\n%s\n' "$RESUME_PROMPT" "$DELTA" \
        | codex_cmd exec resume "$RESUME_ID" - --json -o "$LAST_FILE" "${ISOLATE_ARGS[@]}" \
            -c sandbox_mode="read-only" $SKIP_GIT_FLAG -c "$NO_MEMORIES_FLAG" \
            -c model="$MODEL" -c model_reasoning_effort="$EFFORT"
    else
      printf '%s\n' "$SEND_PAYLOAD" \
        | codex_cmd exec --sandbox read-only --json -o "$LAST_FILE" $EPHEMERAL_FLAG $SKIP_GIT_FLAG \
            "${ISOLATE_ARGS[@]}" --cd "$REPO_ROOT" -c "$NO_MEMORIES_FLAG" \
            -c model="$MODEL" -c model_reasoning_effort="$EFFORT" "$REVIEW_PROMPT"
    fi
    echo "${PIPESTATUS[1]}" > "$RC_FILE"
  } 2>&1 1>&3 | tee "$ERR_FILE" >&2 ; } 3>&1 | tee "$JSON_FILE" \
  | awk 'match($0,/"type":"[a-z._]+"/){
           t=substr($0,RSTART+8,RLENGTH-9)
           if (t=="thread.started"||t=="turn.started"||t=="item.completed"||t=="turn.completed"||t=="error")
             printf "[codex-review] . %s\n", t > "/dev/stderr"
         }' 2>/dev/null

RC="$(cat "$RC_FILE" 2>/dev/null)"
case "$RC" in ''|*[!0-9]*) RC=1 ;; esac   # RC_FILE 沒寫成(內層整個被砍)一律當失敗
}
run_codex

# --- 執行期退回(2026-09-23 新增) ---
# 伺服器拒絕模型(帳號 rollout 沒輪到、模型已退役;環境意外落後時 client 過舊也是同一句)
# → 用該檔位的舊模型重跑【一次】。只認模型不可用這一類錯誤,且只在失敗時(RC 非 0)才看;
# 模型可用時的任何輸出都不會觸發,review 內容裡剛好提到這些字也不會(那時 RC=0)。
# 換了模型就不接續舊 session(resume 的歷史屬於另一個模型),一律 fresh 並送完整內容。
if [ "$RC" -ne 0 ] && [ "$USED_LEGACY" -eq 0 ] && [ -n "$LEGACY_MODEL" ] && [ "$LEGACY_MODEL" != "$MODEL" ] \
   && grep -qE "$MODEL_UNAVAILABLE_PAT" "$ERR_FILE" "$JSON_FILE" 2>/dev/null; then
  # resume 輪原本只送 delta,改 fresh 就得送完整內容——而前面的長度守門量的是 delta。完整內容
  # 超過上限時不退回,讓它照原路徑走 FAILED(2026-09-23 codex 複查抓到:否則退回呼叫會繞過守門,
  # 送出一份注定在 turn/start 就被拒的內容)。
  if [ "$SESSION_MODE" = "resume" ] && [ "${FULL_CHARS:-0}" -gt "$CODEX_SAFE_CHARS" ]; then
    echo "[codex-review] 注意: 伺服器不接受 $MODEL,但完整內容 ${FULL_CHARS} 字元超過安全上限,無法改用舊模型 fresh 重送。" >&2
  else
    echo "[codex-review] 注意: 伺服器不接受 $MODEL(帳號尚未開通、client 版本不足或模型容量已滿),本輪改用舊模型 $LEGACY_MODEL/$LEGACY_EFFORT 重跑一次。" >&2
    echo "  判別: printf 'reply OK' | ${HOME_HINT}codex exec -m $MODEL --sandbox read-only --skip-git-repo-check -" >&2
    MODEL="$LEGACY_MODEL"; EFFORT="$LEGACY_EFFORT"; USED_LEGACY=1; LEGACY_REASON="runtime"
    SESSION_MODE="fresh"; SEND_PAYLOAD="$PAYLOAD"; PAYLOAD_CHARS="$FULL_CHARS"
    : > "$LAST_FILE"; : > "$JSON_FILE"; : > "$ERR_FILE"; : > "$RC_FILE"
    run_codex
  fi
fi

# review 本體來源: -o 檔(真實 codex)。stub 或 codex 沒寫成 -o 檔時退回 stdout 捕獲的內容
# ——後續所有判定(rate limit 短路、零輸出 FAILED、收斂問句在場)都沿用 OUT_FILE,不必分支。
# fallback 存在是為了讓測試用的 stub(印純文字、不寫 -o 檔)照舊可用。但它不能把
# 「真 codex 印了 JSONL、-o 卻落空」也一起吞掉——那會讓呼叫端拿到一坨 JSON 當第二意見,
# 外加一句「完成」,正是本腳本 header 說「假成功比直接報錯危險」要防的那一類。
# --json 之後 codex 的錯誤(含額度被擋)可能只以 stdout 的 {"type":"error",...} 或
# {"type":"turn.failed","error":{"message":...}} 事件出現(stderr 是空的),而 rate-limit 判定看的是
# stderr 與 review 本體 —— 不補這一步,額度被擋會被誤判成 FAILED,而兩者處置方向相反
# (RATE_LIMITED 不重試直接繼續;FAILED 不得放行)。只併入這兩種事件行,不併整份 JSONL,避免把模型
# 回覆內容帶進判定造成誤判。
# 【必須在下面的 OUT_FILE 分流之前】(2026-10-14): 先前這段在分流之後,而 -o 落空＋stdout 是 JSONL 的分支
# 一律直接 FAILED,於是 JSONL 模式下額度被擋(stdout 只有事件、-o 空)永遠被分成 FAILED,這段併入形同死碼。
grep -oE '"type":"(error|turn\.failed)"[^}]*}' "$JSON_FILE" 2>/dev/null >> "$ERR_FILE" || true

if [ -s "$LAST_FILE" ]; then
  OUT_FILE="$LAST_FILE"
elif head -c 16 "$JSON_FILE" 2>/dev/null | grep -q '^{"type":'; then
  if is_rate_limited "$RC" "$ERR_FILE" "$LAST_FILE"; then
    # 額度被擋: -o 空、stdout 只有事件流。OUT_FILE 指向(空的)-o 檔,交給下面的 RATE_LIMITED 分支處置。
    OUT_FILE="$LAST_FILE"
  else
    echo "[codex-review] FAILED: codex 有輸出但 -o 檔是空的,取不到 review 本體(exit=$RC)。" >&2
    echo "  這不是「無重大遺漏」,是複查沒有拿到結果——呼叫端不得視為已複查。" >&2
    echo "  codex stderr(末 20 行):" >&2
    tail -n 20 "$ERR_FILE" >&2
    emit_telemetry FAILED
    exit 1
  fi
else
  OUT_FILE="$JSON_FILE"
fi
cat "$OUT_FILE"
# -o 寫出的最後一則訊息沒有結尾換行,不補的話後續 stderr 狀態行會黏在 review 的最後一行上
# (症狀: `收斂問句:...[codex-review] 用量: ...`)。$( ) 會吃掉結尾換行,所以「非空」即代表缺換行。
[ -s "$OUT_FILE" ] && [ -n "$(tail -c1 "$OUT_FILE")" ] && echo

if is_rate_limited "$RC" "$ERR_FILE" "$OUT_FILE"; then
  echo "[codex-review] RATE_LIMITED: codex 回報用量/額度上限,本次諮詢沒有取得結果(codex exit=$RC)。" >&2
  echo "  處置: 不要重試、不要為本次補記 Cross-Check Log 的「### Round」(doc 模式),直接繼續後續動作。" >&2
  echo "  下次需要諮詢時照常再呼叫本腳本——不會因為這次被擋就永久跳過。" >&2
  emit_telemetry RATE_LIMITED
  exit 0
fi

# --- 諮詢是否真的取得結果(順序在 rate limit 之後: 被擋下也是零輸出,但那有專屬處置) ---
# codex 可能跑都沒跑就拒絕(實測: 非信任目錄),或非正常結束而輸出截斷。舊版兩種都印「完成」。
OUT_TRIMMED="$(tr -d '[:space:]' < "$OUT_FILE" 2>/dev/null)"
if [ -z "$OUT_TRIMMED" ] || [ "$RC" -ne 0 ]; then
  if [ -z "$OUT_TRIMMED" ]; then
    echo "[codex-review] FAILED: codex 沒有產出任何 review 內容(exit=$RC, stdout 零個非空白字元)。" >&2
    echo "  這不是「無重大遺漏」,是複查根本沒有發生——呼叫端不得視為已複查、不得據此放行。" >&2
  else
    echo "[codex-review] FAILED: codex 非正常結束(exit=$RC),已產出的 ${#OUT_TRIMMED} 個字元可能是截斷的半份 review。" >&2
    echo "  不可當成完整的第二意見;要嘛重跑,要嘛明講這一輪複查未完成。" >&2
  fi
  if grep -qiE "$TOO_LARGE_PAT" "$ERR_FILE" 2>/dev/null; then
    echo "  已知原因: 輸入超過 codex 的長度上限,codex 在 turn/start 就拒絕、跑都沒跑。" >&2
    echo "  這不是額度問題——縮小 --base 範圍或分批複查後重跑(見送出前守門的說明)。" >&2
  fi
  if grep -qi 'trusted directory' "$ERR_FILE" 2>/dev/null; then
    echo "  已知原因: codex 拒絕在非信任目錄執行。改在 git repo 內呼叫本腳本,或讓 codex 信任該目錄。" >&2
  fi
  # 走到這裡而錯誤仍是「模型不可用」,代表執行期退回已經試過(或該檔位沒有退路)、舊模型也被拒。
  # 這時不是版本或 rollout 的問題能解釋的,要人看——舊模型可能也已退役,映射表需要更新。
  if grep -qiE 'invalid_request|minimal_client_version|unknown model|model_not_found|not supported when using Codex' "$ERR_FILE" 2>/dev/null; then
    if [ "${LEGACY_REASON:-}" = "runtime" ]; then
      echo "  已知原因: 新模型與舊模型 '$MODEL' 都被伺服器拒絕——舊模型可能也已退役,需要更新檔案開頭的映射表。" >&2
      echo "            也可能是 codex CLI 意外落後(環境應保持最新版):先確認 codex --version 是最新版、兩個" >&2
      echo "            home 的 packages/standalone/current 一致,升級後再判斷要不要改映射表。" >&2
    else
      echo "  已知原因: server 不接受模型 '$MODEL',且該檔位沒有可退回的舊模型。" >&2
    fi
    echo "  判別(成本可忽略): printf 'reply OK' | ${HOME_HINT}codex exec -m $MODEL --sandbox read-only --skip-git-repo-check -" >&2
  fi
  echo "  codex stderr(末 20 行):" >&2
  tail -n 20 "$ERR_FILE" >&2
  emit_telemetry FAILED
  exit 1
fi

# --- 收斂問句在場檢查: 缺行不算失敗(review 內容仍是有效的第二意見),但要告知呼叫端 ---
# 依協議缺行視為「收斂問句:無」=保守收斂停止,不得據此續輪。不用 FAILED——那會連帶丟棄
# 已取得的有效 findings,懲罰過當。
# 行首錨定是關鍵: transcript 會回顯 prompt,而 prompt 裡「收斂問句」只出現在行中
# (「…作結:「收斂問句:…」)。codex 依指示輸出的是「單獨一行」=行首。不錨定會永遠命中。
if ! grep -qE "^收斂問句[:：][[:space:]]*[^[:space:]]" "$OUT_FILE" 2>/dev/null; then
  echo "[codex-review] 注意: 回覆未附行首「收斂問句:」行(協議要求)。視為「收斂問句:無」——依預設收斂停止,不得據此續輪。" >&2
fi

# --- codex 的 shell 工具是否失敗過(2026-08-31 新增) ---
# 為什麼要偵測: 工具呼叫失敗時 codex 【不會中止】,它拿手上的 diff/文件繼續作答——輸出看起來
# 完全正常、照樣有嚴重度與收斂問句,只是所有「需要讀原始碼才能確認」的判斷都退化成臆測。
# 這台機器上實測遇過兩種,根因不同:
#   CreateProcessAsUserW failed: 5              WindowsApps 版 pwsh 的 ACL(已修,但升版/換機會復發)
#   CreateProcessWithLogonW failed: 267 +
#   "Failed to create unified exec process"     間歇性;同一目錄重跑即恢復,不是路徑或 ACL 問題
# 刻意【不】升成 FAILED: review 本體仍是有效的第二意見,丟掉它懲罰過當;要的是讓呼叫端知道
# 「這一輪的查證深度打折」。與 prompt 裡的【已讀】/【推論】標註互補——那個靠 codex 自律,
# 這個是腳本的客觀觀測,兩者對不上時以這裡為準。
TOOL_FAIL_PAT='exec_command failed for|CreateProcess[A-Za-z]* failed|Failed to create unified exec process'
# 【必須先剔除看起來像 diff 的行】,理由與 is_rate_limited 的 429 判定完全相同(見該函式註解):
# 待審 diff 本身可能含這些字串——本次改動的 diff 就含,因為註解裡引用了實際錯誤訊息。
# 0.148.0 的 --json 模式不把 payload 回顯到 stderr,但既有測試記錄 0.144.x 會,而腳本要能
# 跨版本用;靠「當前版本剛好不回顯」等於把正確性寄託在一個沒人保證的實作細節上。
TOOL_FAIL_LINES="$(grep -vE '^(@@|\+\+\+|---|diff --git|index [0-9a-f]+\.\.|[+-])' "$ERR_FILE" 2>/dev/null \
                   | grep -E "$TOOL_FAIL_PAT" 2>/dev/null)"

# 【結構化偵測】(2026-10-14 新增,取代原本「已知的偵測缺口」的暫緩): 看 `codex exec --json` 的
# stdout(JSON_FILE)裡的事件,不看 stderr、也不做全文比對。樣本取自 codex 0.162.1 的三次真實呼叫
# (stdout.jsonl 原樣,啟動失敗的那一行):
#   {"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"…",
#    "aggregated_output":"Failed to create unified exec process: helper_unknown_error: setup refresh had errors",
#    "exit_code":-1,"status":"failed"}}
# 【為什麼不能全文比對 JSON_FILE】: review 本體(item.completed 的 agent_message)也在同一份 JSONL
# 裡,而回覆完全可能引用這些字串——codex 失敗後的回覆自己就會(同一批樣本:
# "SHELL-FAILED\nexec_command failed: CreateProcess {…Failed to create unified exec process…}")。
# 所以只認一個【結構】,五個條件缺一不可:
#   item.completed          item.started 的 exit_code 是 null、status 是 in_progress
#   type=command_execution  agent_message 等其他 item 不算
#   status=failed           指令跑完是 completed;輸出剛好印出那句話也不算
#   exit_code=-1            指令真的跑過、失敗時是 1、2…;-1 是 codex 自己填的「根本沒起來」
#   輸出【以】啟動錯誤開頭  錯誤字串出現在輸出中段、或前面還有別的輸出,都不算
# 不依賴欄位順序,也不解析 JSON 字串逸出: 字串內的引號一律寫成 \",所以【未逸出】的 "key":"value"
# 序列只可能是真正的 JSON 鍵——這是用 grep 而不用 jq 的前提(本腳本其他地方也不依賴 jq,usage 物件
# 同樣用 grep 取;jq 缺席時偵測會整個關掉,那是靜默的)。
# 只取錯誤類型到第一個「 | 」為止: 啟動錯誤之後 codex 可能附上 cwd=…／cmd=…(整條命令列,
# 可能含 token),印出去就踩安全鐵律 #2;另外再切掉任何殘留的 cwd=／cmd=,縱深防禦。
# 【遇到任何反斜線或 `=` 就停】(`[^"\\=]*`,2026-10-14 A 層審查抓到;`=` 讓 `--token=…` 這類值不被印出): 擷取若用 `[^"]*` 會跨過 JSON 逸出序列——
#   "…process: boom\nrunning: pwsh -c Get-Secret --token=SEKRET99" 實測整段印出,cut -c1-120 擋不住。
# 真實的錯誤類型是單行純文字,不含反斜線;停在第一個反斜線同時消除 \n／\r\n 與 \" 的字面殘留。
# 反斜線之前仍可能有自由文字——靠「 | 」與 cwd=／cmd= 的切除、長度上限擋,不是白名單。
# shell_cmd_events 定義在 emit_telemetry 前面(遙測也要用它計指令數),條件同這裡講的前兩項。
shell_launch_failures() { # stdin=shell_cmd_events 的輸出 → 每個啟動失敗印一行錯誤類型
  grep -E '"status"[[:space:]]*:[[:space:]]*"failed"' \
    | grep -E '"exit_code"[[:space:]]*:[[:space:]]*-1[[:space:]]*[,}]' \
    | grep -oE '"aggregated_output"[[:space:]]*:[[:space:]]*"(Failed to create unified exec process|CreateProcess[A-Za-z]* failed)[^"\\=]*' \
    | sed -E 's/^"aggregated_output"[[:space:]]*:[[:space:]]*"//; s/ \| .*$//; s/[[:space:]]+(cwd|cmd)=.*$//' \
    | tr -d '\r' | cut -c1-120
}
SHELL_CMD_EVENTS="$(shell_cmd_events "$JSON_FILE")"
LAUNCH_FAIL_TYPES="$(printf '%s\n' "$SHELL_CMD_EVENTS" | shell_launch_failures)"
LAUNCH_FAIL_N="$(printf '%s\n' "$LAUNCH_FAIL_TYPES" | grep -c .)"
SHELL_CMD_N="$(printf '%s\n' "$SHELL_CMD_EVENTS" | grep -c .)"
case "$LAUNCH_FAIL_N" in ''|*[!0-9]*) LAUNCH_FAIL_N=0 ;; esac
case "$SHELL_CMD_N" in ''|*[!0-9]*) SHELL_CMD_N=0 ;; esac
SHELL_RAN_N=$((SHELL_CMD_N - LAUNCH_FAIL_N)); [ "$SHELL_RAN_N" -ge 0 ] || SHELL_RAN_N=0
SHELL_NOTE=""; SHELL_ALL_FAILED=0
if [ "$LAUNCH_FAIL_N" -gt 0 ]; then
  if [ "$SHELL_RAN_N" -eq 0 ]; then
    # 一次都沒起來 = 這一輪沒有任何查證,結論只能是從送進去的內容推得的假說。
    SHELL_ALL_FAILED=1
    SHELL_NOTE=", 警示=codex shell 啟動失敗 ${LAUNCH_FAIL_N} 次、沒有任何一次正常啟動,本輪結論全為推論"
  else
    SHELL_NOTE=", 警示=codex shell 啟動失敗 ${LAUNCH_FAIL_N} 次(另有 ${SHELL_RAN_N} 次正常啟動),部分結論為推論"
  fi
fi

if [ -n "$TOOL_FAIL_LINES" ] || [ "$LAUNCH_FAIL_N" -gt 0 ]; then
  echo "[codex-review] 警示: codex 的 shell 工具至少失敗過一次——它可能【沒有真的讀到 repo】,本輪意見的查證深度要打折。" >&2
  if [ "$LAUNCH_FAIL_N" -gt 0 ]; then
    echo "  結構化偵測(codex --json 事件流): shell 呼叫啟動失敗 ${LAUNCH_FAIL_N} 次、正常啟動 ${SHELL_RAN_N} 次。錯誤類型(不含 cwd／命令列):" >&2
    printf '%s\n' "$LAUNCH_FAIL_TYPES" | sort | uniq -c | awk '{ $1=$1; printf "    %s\n", $0 }' >&2
    [ "$SHELL_ALL_FAILED" -eq 1 ] && echo "  本輪不更新去重快照,排除故障後以相同內容重跑會重新送審(不會被 SKIP 擋下)。" >&2
  fi
  if [ -n "$TOOL_FAIL_LINES" ]; then
    # 【不印原始行】: 那些訊息帶著失敗指令的完整命令列(形如 error=exec_command failed for
    # `<整條指令>`),而指令參數可能含 token/密碼——印出去就是把憑證寫進 console 與呼叫端的
    # 記錄,踩安全鐵律 #2。只印錯誤類型與 OS 錯誤碼: 那是診斷真正需要的部分(5=ACL、
    # 267=ERROR_DIRECTORY),且不含任何使用者資料。
    echo "  stderr 的失敗類型與次數(刻意不印原始指令,避免把含憑證的命令列寫進 log):" >&2
    printf '%s\n' "$TOOL_FAIL_LINES" | grep -oE "$TOOL_FAIL_PAT" | sort | uniq -c \
      | awk '{ $1=$1; printf "    %s\n", $0 }' >&2
    CODES="$(printf '%s\n' "$TOOL_FAIL_LINES" | grep -oE 'failed: [0-9]+' | sort -u | tr '\n' ' ')"
    [ -n "$CODES" ] && echo "    OS 錯誤碼: $CODES" >&2
  fi
  echo "  處置: 標【推論】的項目照常看待;標【已讀】的項目要自己回頭核對,它可能根本沒讀成。" >&2
  echo "  復發診斷(不花額度): codex sandbox \"C:\\Program Files\\PowerShell\\7\\pwsh.exe\" -NoProfile -Command \"Get-Location\"" >&2
  echo "  沙箱能跑但 exec 仍失敗時: 看 $RUN_CODEX_HOME/.sandbox/setup_error.json 與當天 sandbox.<日期>.log 的 os error 32——" >&2
  echo "    那是某個程序正握著 setup 要改 ACL 的檔(2026-10-13 實例: 桌面版注入的 MCP 拉起的 node_repl.exe;" >&2
  echo "    2026-10-14 實例: 桌面版常駐的 codex-computer-use-swift.exe 鎖住 runtimes 樹內的 VCRUNTIME140_1.dll," >&2
  echo "    本腳本已對 codex 子程序覆寫 LOCALAPPDATA 避開——若仍出現,先確認 codex_cmd 還有被呼叫)。" >&2
fi
# 【結構化偵測的殘餘缺口】(原本的「只掃 stderr、等失敗樣本」已於 2026-10-14 取得樣本並補上):
#   1. 指令【有起來】但因別的原因讀不到(路徑錯、權限、檔案不存在)不算啟動失敗——那一類仍由
#      下面的【已讀】/【推論】計數負責。
#   2. 事件格式若改名(command_execution、aggregated_output、exit_code 任一個),偵測會【靜默】
#      失效而不是報錯。樣本是 codex 0.162.1,測試鎖的就是這個形狀;升大版後要重看一份真實 stdout。
#   3. 計的是「啟動失敗過幾次」,不是「最終沒讀成幾次」: 同一指令第一次失敗、重試成功也會計入,
#      所以警示措辭是「失敗過」,全數失敗與部分失敗分開講(SHELL_RAN_N)。

# --- 這一輪到底有沒有查證過(2026-09-07 新增;與上面的工具失敗偵測【互補,不重疊】) ---
# 上面那段掃的是工具【崩潰】——stderr 裡的字樣(exec_command failed / CreateProcess failed)與
# --json 事件流裡啟動失敗的 command_execution item(結構化偵測)。
# 實測遇到的更隱蔽形態是工具【沒有】崩潰,是 codex 自己【放棄】: 它用相對路徑讀檔失敗
# (cwd 不是工作根,見 PROMPT_POLICY_VERSION=3 的註解),撞兩次就在回覆裡宣稱「工作根的讀取
# 權限被沙箱拒絕」,然後全篇改用推論作答。那一次 stderr 沒有任何 exec_command failed、
# exit 0、格式完整、收斂問句照附、腳本照印「完成」——上面那段一個都抓不到,recall 卻從
# 7.5/8 掉到 2/8。這是本腳本 header 說「假成功比直接報錯危險」的最純粹形態。
# 判定改看【產出本身】: prompt 要求每項都標【已讀】或【推論】,所以「一個【已讀】都沒有、
# 卻有【推論】」就是不依賴任何 stderr pattern 的客觀零查證訊號。
# 兩者都沒有(codex 根本沒照協議標註)時【不觸發】——無法判斷就不報,寧可漏報也不要誤報,
# 誤報幾次之後這行警示會被當雜訊略過,比沒有還糟(理由同上面結構化偵測為什麼不做全文比對)。
# 刻意【不】升成 FAILED: 純推論的發現仍可能是真的(該次實測就抓到兩個真缺陷),丟掉過當;
# 要的是讓呼叫端知道「這一份不得當成已查證」——它是假說集,不是結論集。
# 【必須錨在「發現行」上,不可裸數字樣】(2026-09-07 複查抓到,實測會漏報):
# 裸 grep -c '【已讀】' 數的是「出現過這四個字的行」,不是「有發現被標成已讀」。於是 codex
# 只要在回覆裡寫一句自白——「本輪未能讀取任何檔案,因此沒有任何一項達到【已讀】等級」——
# 計數就變成 1,偵測整個關掉。而那句話正是這個偵測唯一想抓的情境下【最自然的寫法】。
# 標註說明式的 legend 行(「【已讀】=已查證 / 【推論】=未查證」)也會造成同樣的關閉。
# 實測(stub,doc 模式,其餘條件相同): 全推論 → 觸發; 全推論＋上述自白句 → 不觸發。
# 【錨在嚴重度上,不是清單前綴】(2026-09-07 codex 複查抓到,第一版修正沒補乾淨):
# 先前改成「清單前綴 + 標註」仍有兩個洞,兩個都實測過:
#   - `- 標註說明: 【已讀】=已查證` —— legend 只要自己帶清單前綴就又被算成發現 → 漏報
#   - `### Required【推論】`        —— 標題式發現沒有清單前綴,兩個計數都是 0 → 漏報
# 真正的不變量是「一則發現必然帶嚴重度標籤」(prompt 的輸出格式行強制要求),legend 與自白
# 散文都不會帶。所以錨嚴重度、放寬呈現格式(清單/編號/標題/粗體都涵蓋)。
# `[^【]{0,80}` 限制嚴重度與標註之間的距離,避免散文裡偶然提到 Required 又在遠處出現標註
# 而誤判;80 是量出來的——最長的實際寫法是「- Critical — `path/to/file.go:57-58`【已讀】」。
# 【兩邊必須對稱】: 只改一邊會破壞「兩者都沒有就不觸發」那條刻意的寧漏勿誤設計。
FINDING_LINE='(Critical|Required|Optional|Nit|FYI)[^【]{0,80}'
FINAL_STATUS=OK
ZERO_VERIFY_WARNED=0   # 下面 diff 模式的「警示: 本輪【零查證】」印過就設 1,shell 全失敗的補印據此去重
# 【不可在這裡接 `.*`】(2026-09-07 codex 第二輪抓到): 接了之後 `[^【]{0,80}` 那段距離限制
# 完全失效——`.*` 能跨過任意內容包含另一個標註。實測漏報:
#   「- Required【推論】 foo.go:1 尚未讀檔,因此不能標為【已讀】」
# 這一行會【同時】命中兩種標註,VERIFIED_N 變 1 → 全推論的回覆仍得到 OK、不發警示。
# 正確語意是「嚴重度之後 80 字元內、且中間不再出現任何標註開頭」,那正是 FINDING_LINE 本身。
VERIFIED_N="$(grep -cE "${FINDING_LINE}【已讀】" "$OUT_FILE" 2>/dev/null)"
INFERRED_N="$(grep -cE "${FINDING_LINE}【推論】" "$OUT_FILE" 2>/dev/null)"
case "$VERIFIED_N" in ''|*[!0-9]*) VERIFIED_N=0 ;; esac
case "$INFERRED_N" in ''|*[!0-9]*) INFERRED_N=0 ;; esac
if [ "$VERIFIED_N" -eq 0 ] && [ "$INFERRED_N" -gt 0 ]; then
  FINAL_STATUS=OK_NOVERIFY
  # 【已知邊界,刻意不補】: 「讀不到檔案 + 回無重大遺漏」不會觸發這個內容式判定——沒有任何發現時
  # 兩個計數都是 0,落在「寧漏勿誤」那一側。其中【shell 根本沒啟動】的成因已由上面的結構化偵測
  # 接手(事件流的 command_execution 啟動失敗,與回覆寫了什麼無關,SHELL_ALL_FAILED);剩下沒補的是
  # shell 有起來、但讀不到檔(路徑錯、權限)又回「無重大遺漏」。方向是漏報不是誤報,先留著。
  # 兩種模式的失效意義不同,措辭要分開——diff 模式的零查證幾乎一定是故障,doc 模式不是。
  if [ "$MODE_NAME" = "doc" ]; then
    echo "[codex-review] 注意: 本輪回覆的 $INFERRED_N 行發現全標【推論】,沒有任何一行標【已讀】。" >&2
    echo "  doc 模式這【未必】是故障: 對還沒落地的設計提補充/替代/調整,本來就常常沒有原始碼可讀。" >&2
    echo "  但若這份 spec/plan 明確指到既有程式(例如 plan 的 Spec: 行),那就代表它沒讀成——自己核對一次。" >&2
  else
    echo "[codex-review] 警示: 本輪【零查證】——$INFERRED_N 行發現標【推論】,沒有任何一行標【已讀】。" >&2
    echo "  codex 很可能一個檔案都沒讀成,所有意見都只從送進去的片段推得。" >&2
    echo "  處置: 不得視為已查證的第二意見。把每一項當成【待驗證的假說】,自己回頭核對後再決定處置;" >&2
    echo "        也不可據此對使用者稱「已完成 codex 複查」。" >&2
    ZERO_VERIFY_WARNED=1
  fi
  # 最常見的成因是路徑寫法,不是真的沒有權限——這一句是要打斷「存取被拒 ⇒ 我沒有讀取權」的
  # 錯誤歸因,那個歸因會讓人跑去查沙箱設定,而真正該做的是確認 access_note 的絕對路徑指引。
  if grep -qE '(沙箱|sandbox)[^。]{0,40}(拒絕|denied)|讀取權[限]?被[^。]{0,20}拒絕|沒有[^。]{0,10}(讀取|存取)權' "$OUT_FILE" 2>/dev/null; then
    echo "  註: 回覆裡出現「沙箱拒絕/沒有讀取權」這類宣稱。實測這幾乎都是【相對路徑】造成的" >&2
    echo "      (codex 的 shell cwd 可能不是工作根),不是沙箱真的禁止讀取。先確認 access_note 的" >&2
    echo "      絕對路徑指引有送到(PROMPT_POLICY_VERSION >= 3),再去懷疑沙箱設定。" >&2
  fi
fi

# shell 全部啟動失敗 = 零查證的【結構化】證據: 與上面內容式判定(全標【推論】)落在同一個 telemetry
# 狀態,報表看得出來這一輪沒有任何查證。部分失敗不降級(仍有指令真的起來)。
# 【呼叫端只認一份契約】: skills/mao-review/SKILL.md 教呼叫端看到 `警示: 本輪【零查證】` 就不得稱複查完成,
# 所以這裡也印同一句,不另發明第二種說法。diff 模式的內容式判定已印過就不重複(ZERO_VERIFY_WARNED);
# doc 模式內容式只印較軟的「注意」(對還沒落地的設計提意見本來就常常沒有原始碼可讀),但 shell 全部
# 起不來在 doc 模式也是故障,不能套用那個寬容,所以這裡一定補印。
if [ "$SHELL_ALL_FAILED" -eq 1 ]; then
  FINAL_STATUS=OK_NOVERIFY
  if [ "$ZERO_VERIFY_WARNED" -ne 1 ]; then
    echo "[codex-review] 警示: 本輪【零查證】——codex 的 shell 全部啟動失敗(${LAUNCH_FAIL_N} 次、沒有任何一次正常啟動),所有結論都只從送進去的內容推得。" >&2
    echo "  處置: 不得視為已查證的第二意見。把每一項當成【待驗證的假說】,自己回頭核對後再決定處置;" >&2
    echo "        也不可據此對使用者稱「已完成 codex 複查」。" >&2
  fi
fi

# 複查確實發生 → 推進 ledger、留 payload 快照給下一輪算 delta,並記一筆用量。
# 【shell 全部啟動失敗時不推進 ledger、不覆蓋快照】(2026-10-14 codex 收尾抓到): 這一輪沒有任何查證,
# 若照樣記下「這份內容審過了」,排除故障後以相同內容重跑會被去重 SKIP 擋下(內容與快照逐位元組相同),
# 永遠沒機會重新查證。不記就等於這一輪沒發生過——輪數不累加、快照維持上一次【真的審過】的內容。
# 部分失敗仍有指令真的起來、查證只是打折,維持原行為(照常記)。telemetry 照記(OK_NOVERIFY),報表要看得到。
if [ "$SHELL_ALL_FAILED" -ne 1 ]; then
  persist_ledger
fi
emit_telemetry "$FINAL_STATUS"

# finding 帳本: 只有這條 `完成(…)` 路徑寫(RATE_LIMITED／FAILED／SKIP_DEDUP／TOO_LARGE 都在前面就 exit 了)。
# shell 全部啟動失敗也照寫(不像 ledger 那樣跳過),但與內容全標【推論】同樣標 noverify——兩者都是
# FINAL_STATUS=OK_NOVERIFY。subshell + 2>/dev/null: 帳本寫不成只印下面這一行,離開碼與後續輸出不變。
if [ "$CODEX_REVIEW_FINDINGS" != "0" ]; then
  FINDINGS_VERIFY=ok; [ "$FINAL_STATUS" = "OK_NOVERIFY" ] && FINDINGS_VERIFY=noverify
  ( record_findings "$FINDINGS_VERIFY" ) 2>/dev/null \
    || echo "[codex-review] 注意: finding 帳本沒寫成($CODEX_REVIEW_FINDINGS_LOG),本次複查結果不受影響。" >&2
fi

USAGE_SHOWN="$(grep -o '"usage":{[^}]*}' "$JSON_FILE" 2>/dev/null | tail -1)"
if [ -n "$USAGE_SHOWN" ]; then
  _in="$(jnum "$USAGE_SHOWN" input_tokens)"; _cin="$(jnum "$USAGE_SHOWN" cached_input_tokens)"
  _out="$(jnum "$USAGE_SHOWN" output_tokens)"
  echo "[codex-review] 用量: input ${_in:-?}(cached ${_cin:-?}) / output ${_out:-?} | $(awk -v a="${_cin:-0}" -v b="${_in:-0}" 'BEGIN{ if (b>0) printf "cache hit %.1f%%", a*100/b; else printf "cache hit n/a" }') | 明細見 $CODEX_REVIEW_LOG" >&2
fi
LEGACY_NOTE=""; [ "$USED_LEGACY" -eq 1 ] && LEGACY_NOTE=", 已退回舊模型"
# SHELL_NOTE 放在括號內(行首仍是「完成(」,呼叫端依該標記判斷「真的問到了」的做法不受影響),
# 但 shell 啟動失敗時同一行就帶「警示=…本輪結論全為推論」,不會只看這一行就以為是正常的查證。
echo "[codex-review] 完成(嚴重度=$SEV_SHOWN, 模型=$MODEL/$EFFORT$LEGACY_NOTE, $SESSION_MODE round=$ROUND_NO, codex exit=$RC$SHELL_NOTE)。唯讀諮詢,腳本未改 repo 內任何檔。" >&2
exit 0
