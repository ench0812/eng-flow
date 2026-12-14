---
name: mao-execute
description: Subagent 驅動執行。有 plan 需要逐 task 實作時使用。每 task 一個 subagent + 兩階段 review。
---

# Subagent-Driven Execution

<SUBAGENT-STOP>
If you are executing a specific task with defined inputs and expected outputs (dispatched via Agent tool OR a Workflow agent()), do NOT author a nested Workflow — nesting is not allowed. Run implement → spec-review → code-review sequentially via Agent tool instead.
</SUBAGENT-STOP>

One fresh subagent per task. Two-stage review after each: spec compliance first, then code quality. Continuous execution — do not pause between tasks; this binds within a single turn / a single Workflow run. A completion condition that spans turns is the user's `/goal` (see mao-plan's Execution Handoff). Put what the agent must not get wrong in the brief verbatim — the task's goal, acceptance criteria, and binding constraints — and give everything else as pointers (plan/spec path + section anchor, file path + symbol) that the agent opens only when a step needs it. Never paste the whole plan, and never tell the agent to read the whole plan; every request re-sends the agent's full context, so each extra page costs on every turn (2026-10-16: B1 agents averaged 123 requests with context up to 966k, driven by what they read, not by the ~2.5k-char briefs).

## Process

Before dispatching: if the plan contains a `## Not yet specified` section, never dispatch against the unspecified items themselves; only tasks that depend on them wait — when unsure whether a task depends on one, treat it as dependent. Dispatch every other task as usual, then confirm the open items with the user as the last action of that turn, per `references/decision-consensus.md` (pause only dependent work).

Default: author a Workflow that runs each task through a three-stage pipeline (this is the default whenever the Workflow tool is available — it does not depend on `ultracode`). Each stage is one `agent()` call; prompts come from the three templates in this directory; returns are schema-validated.

```
implement    (implementer-prompt.md,   schema: implementerStatus)
  → spec-review  (spec-reviewer-prompt.md, schema: reviewVerdict)
    → code-review (code-reviewer-prompt.md, schema: reviewVerdict)
review result → triage its issues (What drives a fix round, below) →
                 only must-fix items go back to implement → re-review
                 (at most two fix rounds per task)
All tasks done → final integration review: run the FULL test suite first
                 (per-task commits only ran targeted scopes — this is the one
                 place cross-task regressions surface), then review cross-task
                 seams, shared interfaces, and anything no single task's diff
                 could show. A failing full suite is a REQUEST_CHANGES back to
                 the owning task (a failure already present at the base and
                 unrelated to this work is only reported — see What drives a
                 fix round); re-run the full suite after the fix — it
                 passes when it runs to completion and nothing fails
                 beyond the recorded pre-existing failures. Do not
                 re-review internals each task's spec-review and code-review
                 already approved. Check the full-suite runtime against
                 the mao-tdd budget (default 10 min; >20% growth where
                 the project keeps a runtime ledger) — over → file a
                 test-debt item in the closing report; never block this
                 integration on it.
```

Model + effort routing: **`references/model-routing.md` is the single source** — its *Tier* table gives each tier's model and effort and how to dispatch it, and its *Stage routing* table says which tier a stage takes (and which effort an A-tier stage takes). This skill does not restate those values. Model and effort are chosen as a pair and always written explicitly. **Before dispatching any stage, read both tables in that file to get the model and effort; if it cannot be read, do not dispatch — report BLOCKED.**

| Stage | Tier |
|-------|------|
| implement — 要自己想出解法（複雜商業邏輯 / 演算法 / 跨模組互動） | **B1** |
| implement — spec 明確、只是落地（含會改變行為的樣板、config、migration，簡單程式修改、單元測試） | **B2** |
| spec-review / code-review（一般五軸） | **B2** |
| 文件摘要、純文件整理、機械掃描、log 歸納、格式轉換這類不改變行為的機械高量 stage | **C** |
| 複雜 bug 排查 / 根因除錯、architecture-level / high-uncertainty、安全相關（含其 review）、跨模組重構、大型系統架構設計 | **A**（effort 依 *Stage routing* 表選檔） |

Workflow `agent()`: for B1 / B2 / C write `opts.agentType` (the tier agent) together with `opts.model` and `opts.effort` as the Tier table's *How* column gives them; for A omit `model` and write the `effort` the *Stage routing* table gives. When a stage matches more than one A-tier row, use the highest effort among them; Workflow and the Agent-tool fallback follow the same rule. `effort:'max'` is never a default for any tier: only the owner picks it, per dispatch.

`agentType` makes Workflow stages run the same tier agent the Agent-tool fallback uses, so its frontmatter (compact window, prompt-cache TTL) and body (context and waiting discipline) apply on both paths; `model` + `effort` stay written explicitly so the tier pairing never depends on how a stage resolves its definition.

Long verification stays with the orchestrator: never put the full suite, full CI, mutation runs, or long experiments into an implement brief. They run at the final integration review (below), in the background. An implementer that cannot bound its targeted scope names the full verification it needs in `concerns`, and the integration gate does not pass until the orchestrator has run it on the same commit.

The tables are the default. When the development is genuinely hard (a fix round does not converge, a review bounces it again, the solution cannot be found), escalate along the path in `references/model-routing.md` (*When unsure*; owner ruling 2026-12-09): a stuck B2 or C stage goes straight to B1, a stuck B1 stage goes straight to A at the effort that section names, a stuck A stage climbs its effort one step at a time. `max` is only ever chosen by the owner. Never omit `effort`, tier C included — an omitted effort silently falls to the session level or the model default and the layering stops meaning anything.

**Fallback:** if the Workflow tool is not in your available tools, fall back to the legacy flow — dispatch implement → spec-review → code-review sequentially via Agent tool *within* each task. Tasks that may run in parallel (see Parallel vs Sequential) still run concurrently: send their Agent calls in one message, with `isolation: "worktree"` when they write files or commit in the same working tree. Losing Workflow is not a reason to serialize independent tasks. Dispatch B-tier stages by plugin agent instead of `model:"sonnet"`, so the default effort comes from the agent's frontmatter (pass the Agent tool's `effort` parameter only to raise it for hard work): B1 → `subagent_type:"eng-flow:tier-b1"`, B2 → `subagent_type:"eng-flow:tier-b2"`, C → `subagent_type:"eng-flow:tier-c"` (their frontmatter carries the model + effort pair). A plain `model:"sonnet"` or `model:"haiku"` would silently run at the session's effort level or the model default. A-tier stages sent through the Agent tool need `effort` set explicitly, picked by the *Stage routing* table in `references/model-routing.md` (the highest matching effort wins) — or dispatch the named agent that already carries it: `root-cause-debugger` for root-cause work, `senior-reviewer` for security / auth / authorization / data-integrity reviews; an omitted effort takes the session level.

**What drives a fix round:** before any fix round, Workflow or fallback, triage every review's `issues` per mao-review *Triaging Findings* — never branch on the raw verdict alone. Two separate gates follow from the triage, whatever the verdict:
- **Re-dispatch** exactly when the must-fix list is non-empty, with only those items in the fix brief. So a regression labelled Optional goes back even beside an out-of-scope Required, and a review whose findings are all won't-fix starts no fix round (record each reason; follow-up candidates go to the closing report).
- **Integration** waits while any Critical/Required judged out of scope awaits its ruling (as that section says) or any test failure awaits attribution; tasks that depend on it wait, independent tasks go on.

Test and full-suite failures are triaged the same way, against the base — the commit this mao-execute run started from. A failure this change caused or made worse is must-fix, built from its failure output. A failure the base already shows for the same test with the same error is pre-existing (won't-fix) when the test does not cover code this change touched, or when it does and the investigation shows the change did not worsen it; list it in the report with the base run (and that analysis) as evidence, never dispatch it. A failure that cannot be attributed (the base cannot be re-run, or the cause stays unclear) holds integration and goes to the user as BLOCKED with its evidence. A re-run clears the test gate only when it ran to completion (no fail-fast stop) and nothing fails beyond the recorded pre-existing failures.

A Workflow cannot obtain those rulings mid-run, so in a Workflow script either end the task's pipeline with the review result and let the orchestrator triage and re-dispatch, or run the triage as its own `agent()` stage right after each review (same tier as the review, given the task's acceptance criteria and *Triaging Findings*) that returns `mustFix`, `outOfScope` (Critical/Required judged out of scope, plus test failures not yet attributed) and `wontFix` (each with its reason). The script re-dispatches only `mustFix`; a non-empty `outOfScope` ends that task's pipeline unintegrated — even with `mustFix` also non-empty, which the orchestrator then re-dispatches itself — and hands it to the orchestrator. Before integrating any task, the orchestrator reads every `wontFix` reason.

**Fix-loop cap:** each task gets at most two fix rounds — a round is any implement → re-review cycle triggered by must-fix items, whatever the reviewer's verdict was. When the first round's fix did not converge, the second round may instead shrink or split the task or move it up a tier; that counts as the second round, and the resulting tasks inherit the cumulative count (no reset). Must-fix items left after the second round mean BLOCKED to the user with evidence. The cap limits re-dispatch only: an out-of-scope Critical/Required still awaiting its ruling keeps its own route (`references/decision-consensus.md`, Fable first where precedent covers it), and the task stays unintegrated until then. Fix rounds from the final integration review are counted separately, at most two, then BLOCKED. Never treat an unresolved issue as a pass. In a Workflow script, encode the cap in the control flow (a counter on the fix loop); when triage happens outside the Workflow, the orchestrator keeps the count in the task log. This cap covers the per-task fix loop only; the Closing Cross-Check has its own consultation cap (below).

## Parallel vs Sequential

**Parallel** (via `pipeline()`/`parallel()`): tasks with independent files AND independent type/interface contracts. Use `isolation:'worktree'` when parallel agents write files or commit in the same working tree; every stage of that task (implement, spec-review, code-review, re-dispatches) works in the same task worktree — pass its path to each — and the task's whole branch is integrated after review passes (no must-fix item left and no out-of-scope Critical/Required awaiting a ruling). Concurrency is capped at 3 per session on both paths, enforced by the platform through `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=3` (Agent tool) and `CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS=3` (Workflow; excess calls queue). The two limits count separately, so the orchestrator doesn't dispatch extra Agent-tool work while its own Workflow run is active. This binds the orchestrator only: a stage agent that runs the pipeline itself per `<SUBAGENT-STOP>` still dispatches its implement → spec-review → code-review via the Agent tool, one stage at a time. With more than 3 ready tasks, dispatch in priority order and refill as each one completes.

**Must be sequential:** tasks sharing files, database migrations, dependency chains, or where task B's spec depends on task A's output types/interfaces.

**Pilot first:** when a batch of same-shaped tasks shares one not-yet-validated brief template or acceptance command, run the first task alone (the template is unvalidated when no task using it has gone green yet); fill the concurrency only after it is green. If the pilot is red, fix the template or acceptance command before releasing the rest. A batch with an already validated template runs in parallel.

**Frozen-contract exception:** when the *only* dependency between two tasks is a type/interface contract, and they modify no files in common, freezing that contract in the plan before dispatch (fields, types, nullability, omitted-vs-empty, absent-field handling) lets both run in parallel; the cross-seam check runs when both land. It never lifts the other conditions above — shared files, migrations and real execution dependencies stay sequential.

## Handling Implementer Status

**DONE:** Proceed to spec review.
**DONE_WITH_CONCERNS:** Read concerns. If correctness/scope issue → address first. If observation → note and proceed.
**NEEDS_CONTEXT:** Provide missing context and re-dispatch.
**BLOCKED:** Assess: context problem → provide context. Task too large → split. "Needs B2" (a tier-C agent found the work changes program behavior but the spec already settles it) → re-dispatch to B2. "Needs a higher tier" (a tier-C or B2 agent hit a judgment call the spec does not settle) → re-dispatch straight to B1 (B2 stops on the same judgment calls, so C does not go through B2). This is separate from the fix-round escalation path above, which applies when development stays hard after a stage ran. Plan wrong → escalate to user.

**`acceptanceEvidence`:** at integration, copy every task's entries into one table in the PR description — under the heading `## Acceptance evidence`, a markdown table with the header `| criterion | source | evidence | status |` followed by `|---|---|---|---|`, one row per entry (escape a literal `|` inside a cell as `\|`). Rows with `source` `agent` or `status` `not-verified` are the exceptions the owner must see; do not drop or merge them. Before integrating, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/check-acceptance-evidence.sh" -` on the description (add `--reviewed` when it was reviewed, which also requires the `## 未處理的審查意見` section from mao-review *Triaging Findings*); exit 0 means it passed, exit 1 means fix the description, and any other exit code means the check did not run.

**A dispatched agent fails or dies mid-run:** first sweep leftovers, whatever the failure shape (`git status`, files added or changed this run, run the tests once to confirm it did not stop mid red→green). Then:
- Context limit, stream idle timeout or OOM: re-dispatch with a smaller scope.
- Network or transient error: retry once as-is.
- Tool or environment error: fix the environmental cause, then re-dispatch.
- Cause unknown: retry once only.
- To continue the original agent, use `SendMessage` only if its latest context is under ~150k; otherwise start a new agent with the goal, acceptance criteria, required constraints, plus the diff and review comments.
- The same unit fails twice: stop; re-plan around it or report to the user.

## Prompt Templates

All templates in this directory (use as the `agent()` prompt string; replace [bracketed] placeholders):
- `implementer-prompt.md` — task implementation
- `spec-reviewer-prompt.md` — spec compliance check
- `code-reviewer-prompt.md` — quality review (five-axis)

## Closing Cross-Check (Codex second opinion)

After the **final integration review** passes (all tasks done, every must-fix finding fixed and every out-of-scope Critical/Required ruled on — mao-review *Triaging Findings*) — **once**, not per task — run one cross-family second opinion:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/codex-review.sh --severity <level>
```

You may add `--hint-file <path>` (location-only `key: value` lines — see mao-review *Closing Cross-Check*, "Location hints"; never findings or conclusions).

Set `<level>` to the **highest original severity** surfaced across this implementation's spec/code reviews (Critical/Required/Optional/Nit/FYI — even if now fixed). The script maps severity → model/effort; use `scripts/codex-review.sh` as the executable source of truth and `references/model-routing.md` for its rationale. Do not duplicate the model table here. Severity is your input — never let the script re-triage it; over-estimate when unsure (an omitted or unknown severity lands on the lowest tier, the same model as `optional` — anything that might matter belongs at `required` or above). Follow `references/decision-consensus.md`: resolve material choices with Codex first; implement evidence-backed consensus within existing authorization, then verify. Escalate only unresolved decisions or missing user-only intent/authorization. Explicit review-only tasks remain read-only. Self-skips if codex is absent/unauthorized. **At most 2 diff rounds** on the same review line (`references/model-routing.md`, *Convergence protocol*: at most one extra, 3 in total, only when the previous round produced a new Required／Critical and all are fixed; outside the count, once those rounds are over, a still-unreviewed diff on the delivery HEAD from another cause is sent once with `--base <last reviewed commit>`, and a new must-fix there means stop and report) — codex ends each reply with `收斂問句:<one question>` (or `無`); within the cap, consult again only if a fix-and-review cycle produced must-fix fixes (mao-review *Triaging Findings*) codex hasn't seen. The question alone never opens another diff round: a substantive, in-scope, unsettled question with no must-fix behind it is recorded as an open item — same convergence rules as mao-review's closing cross-check. A `無`, repeated, or scope-expanding question closes the loop (report scope-expanding ones to the user as open questions), and so does a round whose findings all triage as won't-fix.

**Optional-only fixes on non-sensitive code do not go back to codex** (owner ruling 2026-12-04): once a codex review of an earlier HEAD has actually completed (`完成(…)`; `RATE_LIMITED`, `FAILED` or zero-verification do not count), a later delta made up entirely of Optional/Nit fixes triaged as not must-fix (a regression labelled Optional is must-fix) that touches no security, authentication, authorization or data-correctness code (unsure counts as touching) is not sent again — not as an extra round, not as the delivery re-review; re-verify it yourself (at most one `eng-flow:tier-b2` pass) and record its cross-family axis as `optional-only fix, Claude-reviewed` (an exemption, not a cross-family pass). If that check finds a must-fix item, the normal rules apply again. Every other unreviewed delta follows the convergence rules above (`references/model-routing.md`, *Convergence protocol*).

**Cost discipline.** Codex has a weekly usage limit. One consultation per implementation, **not per task**, on the HEAD you intend to deliver — the script keeps a round ledger and prints a non-blocking `超限警示` from the 3rd call on the same base, which means you are consulting per fix. Identical content twice in a row is refused (`SKIP: 送出內容與上一輪...完全相同`); session resume is **off by default** (the server-side cache window is only tens of seconds — see `references/model-routing.md`). Per-call token usage and cache hit rate land in `$CODEX_REVIEW_LOG` (report: `scripts/codex-usage.sh`).

If the script answers `[codex-review] RATE_LIMITED:`, that consultation did not happen: do not retry it, and close out with what you have, saying so in one line.

**Input too large.** If the script answers `[codex-review] FAILED: 輸入過長,未送出`, the consultation did **not** happen and this is *not* a quota problem — the diff exceeds codex's input limit, so it will never be reviewed until the scope is narrowed. Unlike RATE_LIMITED you must not just carry on: re-run with a tighter `--base` (per-commit or per-theme), or review the high-risk files separately from the test-file bulk. Treating it as reviewed is a false pass.

Ending a consultation loop is not approval: if a material objection remains, use the decision-consensus
escalation rule. RATE_LIMITED/SKIP permits only already-decided authorized work to continue.

## Improvement evidence

When this task exposes recurring friction, keep one compact entry in the existing closing report:
source incident → failure class → intervention (if any) → verification result → next applicable
case to observe. Distinguish unverified inference, tool failure, and confirmed defects. Count
independent incidents, not repeated findings in the same review loop. A passing review or fewer
tokens alone does not prove improved outcomes. Feed this evidence to the user's existing
retrospective when available; do not create a new mandatory workflow or global rule per finding.

## Red Flags
- Dispatching multiple agents that write files or commit in the same working tree without worktree isolation
- Skipping spec review ("it looks fine")
- Skipping code review ("spec passed, good enough")
- Ignoring BLOCKED/NEEDS_CONTEXT escalations
- Treating the implementer's DONE report as a substitute for actual review
- Starting a task that depends on this one while its review has open must-fix items or an out-of-scope Critical/Required awaiting a ruling (won't-fix items with recorded reasons do not hold it; independent tasks are not blocked; this task's own merge/integration still waits for review to clear)
