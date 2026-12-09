---
name: mao-brainstorm
description: 設計先行。新功能、跨元件/跨系統設計、需求不清時使用；單檔小改動、機械性修改、明確 bug fix 不適用。禁止未經設計就寫 code。
---

# Design Before Code

<HARD-GATE>
Once this skill applies, write no code, scaffold, or other implementation until you have presented a design and the user has approved it. Don't talk yourself out of the design step because the work feels simple — that is when unexamined assumptions cause the most wasted work.
</HARD-GATE>

## Process

### 1. Explore Context
- Read relevant code, docs, recent commits
- 不熟 / 大型 codebase → `repomix --compress`（或 `--include "<相關模組 glob>"` 打包子集）一次取得全庫上下文，勝過逐檔盲讀。見 `references/repomix.md`
- If request spans multiple independent subsystems → suggest decomposition first
- Each sub-project gets its own spec → plan → implementation cycle

### 2. Clarify (Batch by Dependency, Not One at a Time)
- Build a dependency tree of open questions. Each round, ask via AskUserQuestion every question whose prerequisites are already resolved (in chunks of ≤4 per call — the tool's limit), each with a suggested default. Questions depending on an unresolved answer wait for the next round.
- Facts you can check yourself (codebase/tools) — check them; only ask the user about decisions. Dispatch a subagent for lookups only when the volume is large.
- A decision the user's past rulings already cover (memory precedent) goes to Fable arbitration first (`references/decision-consensus.md`); only genuinely new requirements, and the reserved classes, reach the user. A critical requirement boundary (next bullet) still goes to the user unless precedent answers that very question. Arbitrate only questions that would really interrupt the user — each costs a question file, precedent searches and a Fable run against the shared weekly limit. List any arbitrated answers when you present the design.
- For critical requirement boundaries, construct a concrete edge-case scenario and let the user resolve it — don't self-select an interpretation.
- Focus on: purpose, constraints, success criteria
- Surface your assumptions before writing anything

### 2.5 Draft Stage — Fable 起草方案與設計骨架

**在 Clarify 收斂之後、向使用者提方案之前**，把方案探索交給 Fable（目前 `fable` 別名解析為 Fable 5.2）起草一次，之後它就退出。順序不可提前：Fable 是 subagent，**它沒有與使用者互動的通道**，所以需求還沒釐清時派工只會拿到一份建立在猜測上的設計。

**為什麼是這一步**：方案選錯**沒有快速的驗證迴路**——要等實作完才知道，而那時改架構的代價遠高於此刻多想一輪。判準與成本說明的完整版在 `references/model-routing.md` 的 D 層段落。

```
Agent(subagent_type: "eng-flow:tier-d",
      description: "Draft design approaches", prompt: <brief>)
```

**Brief 給目標，不要給模板。** Fable 對過度規定的 prompt 反而產出更差，所以不要寫輸出格式或行數上限（其他 tier 的 150 行限制不適用於 D 層）。給它：已釐清的需求與約束（Clarify 的**結論**，不是逐輪對話）、要動的模組**路徑**（讓它自己讀，不要貼程式碼）、明確的 out-of-scope，以及一句目標：**找出這個問題值得考慮的解法，並說明你推薦哪一個。**

**自我檢查用的完整性清單**——不是輸出格式，**順序也不代表章節順序**：

- 有哪些**實質不同**的走法？各自怎麼做、代價是什麼、什麼情況下它才是對的？
- 推薦哪一個、為什麼——尤其是它在哪些條件下會變成錯的選擇？
- 推薦方案的架構長什麼樣：元件邊界、資料流、錯誤路徑、狀態轉換、怎麼測？
- 有哪些**它無法自己決定、需要使用者裁決**的取捨？

不要求它寫成 spec 文字——成文是第 5 步的事，由主線做。

**你（Opus）接手**：先自己審一遍（不是照抄——它沒參與 Clarify 的對話，可能誤解了某個約束），再進第 3 步向使用者呈現。第 4、5 步的成文與逐節確認由你做，第 6 步的 codex 共議是你與 codex 兩方，**起草的 Fable 不參與後續任何一輪**，也不看 codex 的回覆。（共議結束仍有分歧時的 Fable 仲裁是另一個獨立派工，見 `references/decision-consensus.md`。）

**派工一律走 `eng-flow:tier-d`**，不要寫 `general-purpose` 加 `model` 的裸寫法：依 Claude Code 文件，subagent 跑在和主線不同的模型時，session 選的 effort 不套用，裸寫很可能落到 Fable 5.2 在 Claude Code 的預設 `medium`；tier-d 的 frontmatter 釘住檔位（數值見 `references/model-routing.md` 的 Tier 表），並拿掉 Agent tool，讓它無法再派 subagent。

**Fable 不可用或被換掉時**（詳見 `references/model-routing.md`）：ZDR 組織會回 400；題材涉及資安或生物時，安全分類器可能讓 subagent **靜默**改跑 Opus 4.8／Opus 5，主線不會看到提示。前者直接由你自己走第 3 步；後者在交付時註明「Fable 起草可能經過 fallback」，需要確認時看該 subagent transcript 的 `model` 欄位。兩種情況都講一句「本次未經 Fable 起草」或實際用到的模型——這是加速器不是必要條件。

### 3. Propose 2-3 Approaches
- 起點是 Draft Stage 的方案；你負責驗證與調整，不是原封轉述（Fable 沒聽過 Clarify 的對話）
- Present with trade-offs and your recommendation
- Lead with recommended option and explain why

### 4. Present Design
- Scale each section to its complexity
- Cover: architecture, components, data flow, error handling, testing, out of scope (explicitly list what's deliberately not being done; it must be disjoint from the covered requirements)
- Ask after each section if it looks right

### 5. Write Design Doc
Save to `docs/specs/YYYY-MM-DD-<topic>-design.md`

Write it complete and self-consistent in one pass — no TBD, TODO, or vague requirements, and no section contradicting another. Keep it focused enough for one plan. Match length to the design's complexity; do not pad with filler sections, redundant summaries, or boilerplate.

### 6. Codex Co-Design Loop

The spec the user reviews must be the **converged result of Claude and Codex co-designing** — not Claude's solo draft. Once the doc is saved, loop (each script call is **at most** one consultation — the script refuses a repeat whose payload is byte-identical to the previous round; apply the round's fixes first, or set `CODEX_REVIEW_FORCE=1` to deliberately re-ask the same content):

1. **Consult** — one cross-family co-design pass on the saved doc:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/codex-review.sh --doc docs/specs/YYYY-MM-DD-<topic>-design.md --kind spec --severity <level>
   ```
   Add `--hard` only when `references/model-routing.md` (*When to pass --hard*) applies, and note the reason in the round's log line.
   Set `<level>` **once** by your own risk assessment of this design and keep it for every round (severity is your input — never let the script re-triage it; over-estimate when unsure): cross-system / security-sensitive / data migration / irreversible operations → `critical`; normal feature → `required`; small local design → `optional`.
2. **Triage** — for each Codex item decide: **adopt** (revise the spec), **reject** (record why), or **user call** (genuine judgment call you can't settle). Never silently drop an item.
3. **Log** — append the round to a `## Cross-Check Log` section at the very end of the spec, one table per round, closed by the round's convergence line:
   ```markdown
   ### Round 1 — YYYY-MM-DD（<model>/<effort>）
   | # | Codex 提議（嚴重度） | 處置 | 理由 |
   |---|---------------------|------|------|

   > 收斂問句:<Codex 的問句> → 續輪 / 收斂（一句理由）
   ```
   The log is the loop's only state: Codex reads it next round, won't re-raise settled items, and may dissent once on a rejection (marked `[異議]`) — a dissent you can't resolve becomes *user call*. Keep the log after approval (decision record).
4. **Converge** — **at most 3 rounds** (Codex has a weekly usage limit; see `references/model-routing.md`, *Convergence protocol*). Codex ends every reply with one line, `收斂問句:<its single most important open question>` (or `無`). That question plus this round's adoptions drive your continue/stop call each round — and the loop's default is to stop:
   - **Continue** another round only if (a) this round adopted a Critical/Required change Codex hasn't seen yet, or (b) the 收斂問句 is substantive (answering it would change this spec), in scope, and not already dispositioned in the Cross-Check Log.
   - **Stop** in every other case: Codex replies「無重大補充」or 收斂問句 is 無; the question repeats a settled item; it expands scope beyond the spec's goal (record it as *user call* or out-of-scope — don't chase it); or answering it wouldn't change the doc.
   - **Convergence duty is yours, not Codex's:** every extra round must shrink the open-question set, never widen it. If Codex opens a new front unrelated to prior rounds, don't follow — log it, force-converge, hand the remainder to the user. The script prints a non-blocking `超限警示` once the Cross-Check Log already holds 3 `### Round` entries; do not go past it on your own: report what is still open and let the user decide.

If the script answers `[codex-review] RATE_LIMITED:` the consultation did not happen: do not retry it, do not log a `### Round` for it, and go straight to the Gate with the spec as it stands. Say so in one line. A later flow calls codex again as normal.

**Input too large.** If the script answers `[codex-review] FAILED: 輸入過長,未送出`, the consultation did **not** happen and this is *not* a quota problem — the document exceeds codex's input limit, so it will never be reviewed until it is split. Unlike RATE_LIMITED you must not just carry on. Note this is **doc mode**: `--base` is not available here (`--doc` and `--base` are mutually exclusive and the script exits 2) — split the document into sections and consult on each, which is what the script's own message says. Treating it as reviewed is a false pass.

**Cost discipline.** The script sends the document with the `## Cross-Check Log` **trimmed to its last round only** (earlier rounds still count as settled — the prompt says so). Do not paste earlier rounds back into the body to compensate; that was the exact behaviour that grew one plan's payload from 4,929 to 26,758 characters across 12 rounds. Session resume is **off by default** (measured server-side cache window is only tens of seconds — see `references/model-routing.md`). Identical content twice in a row is refused (`SKIP: 送出內容與上一輪...完全相同`): apply the round's fixes first. Per-call token usage and cache hit rate land in `$CODEX_REVIEW_LOG`; report with `scripts/codex-usage.sh`.

If codex is absent/unauthorized the script self-skips (`[codex-review] SKIP:`) — relay in one line and go to the Gate with the solo spec.

### 7. User Review Gate
> "Spec written to `<path>` — co-designed with Codex over N round(s): X adopted, Y rejected (reasons in Cross-Check Log), A settled by Fable arbitration (listed below), Z for your call. Please review."

Before presenting, send each *user call* item that is a technical disagreement between you and Codex, or an intent question the user's precedent covers, to Fable arbitration (`references/decision-consensus.md`); items it settles become decisions you list in the summary (positions, ruling, reason) and log in the `## Cross-Check Log`. Present the rest — and every item that needs requirements, authorization or scope only the user has — with all positions; the user is the final arbiter. Wait for approval. If changes requested, fix and re-review; a substantive redesign takes one more co-design round before re-presenting — it counts as a Critical/Required-level change Codex hasn't seen, and the same continue/stop rules govern any rounds after it.

### 8. Transition
After user approves → invoke `eng-flow:mao-plan` to create implementation plan.

## Anti-Patterns
- Skipping design for "simple" tasks — they're where assumptions bite hardest
- Cramming interdependent questions into the same round before their prerequisites are answered
- Splitting independent questions across multiple rounds when they could be batched
- Asking the user a fact they could have looked up themselves
- Proposing only one approach — always at least 2
- Starting code before user approves design
- Auto-adopting Codex suggestions without dispositioning them in the Cross-Check Log — every item gets adopt / reject / user call
- Following a scope-expanding 收斂問句 into another round — new fronts are *user call* material, not a reason to keep consulting

## Scope Decomposition
If spec covers multiple independent subsystems:
- Break into sub-projects
- Define relationships and build order
- Brainstorm the first sub-project through this full flow
