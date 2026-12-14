---
name: mao-review
description: 五軸 code review。合併前檢查、PR review、code quality 審查時使用。
---

# Five-Axis Code Review

## When to Use Which Review
- Quick working-tree diff review → built-in `/code-review`
- GitHub PR lifecycle review → built-in `/review` or the code-review plugin command
- This skill: five axes + ISO 27001 tags + severity taxonomy shared with mao-execute (merge gate)

## Approval Standard

Approve when the change **definitely improves overall code health**, even if it isn't perfect. Don't block because it isn't how you'd have written it.

## The Five Axes

### 1. Correctness
- Matches spec/task requirements?
- Edge cases handled (null, empty, boundary)?
- Error paths handled (not just happy path)?
- Tests cover the change adequately?
- Tests avoid tautological assertions (expected values from an independent source, not recomputed by the same logic)?
- Is the RED evidence valid per mao-tdd (expected/actual mismatch on the fixed behavior)?
- If the change adds a checker or gate tool: does it have known-bad controls for each error class it claims to catch, and does it fail closed when input is missing?
- New tests at the lowest pyramid level that expresses them — no duplicate coverage of what an existing/lower-level test already asserts, no obsolete tests left behind?
- Dev-environment breakage: renamed or new env vars, changed ports, moved secrets location, a new script that must be run? Skip when the break is within the PR's intent and its scope is controlled; report it anyway if the consequences may be underestimated.
- Features that were behind a feature flag and are now exposed? Same skip/report condition.

**跨服務接縫（改動觸及兩個以上服務/程序時必查）**
單側全綠是已知的假綠形態——A 服務測「我送出的形狀是這樣」、B 服務測「我收到這個形狀會正確處理」，
兩邊都測對了，但兩邊假設的形狀不同，中間沒有測試跨過去。mutation、`-race`、full suite 在設計上都攔不住。
- **有沒有任何一項驗證真的跨過了服務邊界？** 若「各服務都綠」是唯一證據，那還沒被驗證。
- **fixture 是不是消費端自造的？** 自造的 fixture 證明的只是「我對對端的假設自洽」；認證軸上等於沒證明。
  輸入必須來自對端實際產生的 bytes（golden fixture 由對端匯出）或真正的 e2e。
- **「欄位省略」與「送空字串」在對端會解成同一件事嗎？** 常見分歧：`nil` vs 指向空字串的指標 → SQL `NULL` vs `''`。
- **新增的契約欄位在消費端是不是無條件 fail-closed？** 「欄位不存在」會等同「尚未升級的對端」，
  部署順序一顛倒就全面拒收。readiness 要綁在「該功能是否真的啟用」，不是綁在欄位存在與否。
- **一端的判斷是否依賴另一端某個值的形狀**，而該形狀從未被同一份 bytes 驗證過？

> 實測依據（2026-08-07 單次量測，非持續更新）：一輪跨五 repo 的改造裡，這一類缺陷出現**五個實例**（欄位頂替、空字串 vs 省略、
> 快照鍵與查表鍵不一致、別名缺席語意、新欄位 readiness 的跨版本時序），返工佔總工時 48.5%。

### 2. Readability & Simplicity
- Names descriptive and consistent?
- Control flow straightforward?
- Could this be done in fewer lines?
- Abstractions earning their complexity?
- Dead code artifacts? (no-op vars, backwards-compat shims, `// removed` comments)

### 3. Architecture
- Follows existing patterns or justifies new ones?
- Clean module boundaries maintained?
- Code duplication that should be shared?
- Dependencies flowing correctly (no circular)?
- Deletion test — imagine deleting this module/function entirely. Complexity vanishes → it was just a pass-through, cut it. Complexity reappears at each call site → it was earning its keep.
- Single-implementation interfaces/wrappers are premature abstraction — don't extract yet. Only introduce one once two real, behaviorally-different implementations/cases exist.

### 4. Security & ISO 27001 Compliance
- User input validated and sanitized? Queries parameterized? Outputs encoded? [A.8.28]
- Secrets out of code, logs, version control? No PII/secrets in logs? [A.8.24/A.8.15]
- Auth/authz checked server-side where needed (not UI-only)? [A.8.3/A.8.5]
- TLS 1.2+ / AES-256, no banned crypto? [A.8.24]
- New/changed deps pinned + SCA-clean (no high/critical CVE)? [A.8.7/A.8.8]
- No `--no-verify`, no unmasked prod data in tests, no manual prod change? [A.8.32/A.8.33]
- Deeper pass → invoke `mao-comply` self-check.

### 5. Performance
- N+1 query patterns?
- Unbounded loops or data fetching?
- Synchronous ops that should be async?
- Large objects in hot paths?

## Severity Labels

| Prefix | Meaning | Author Action |
|--------|---------|---------------|
| *(none)* | Required | Must fix before merge |
| **Critical:** | Blocks merge | Security, data loss, broken functionality |
| **Nit:** | Optional | Author may ignore |
| **Optional:** | Suggestion | Worth considering |
| **FYI** | Informational | No action needed |

A Critical/Required finding that can name neither its triggering path nor direct evidence (a committed secret is evidence on its own) is downgraded to Optional and marked "unverified", not deleted. Auth, authorization, data-integrity and security findings are the exception: they keep their severity as "pending" until checked.

Deprecated: `Important`/`Minor` — do not reintroduce these words when editing any reviewer prompt.

## Change Sizing

- ~100 lines → Good
- ~300 lines → Acceptable if single logical change
- ~1000 lines → Too large, split it

**Splitting strategies:** Stack (sequential deps), By file group (cross-cutting), Horizontal (shared code first), Vertical (smaller full-stack slices).

## Review Process

1. **Understand context** — what is this change trying to accomplish? Find the spec, in order: commit message references → user-provided path → `docs/specs/*-design.md` → `docs/plans/*.md` → ask the user. If none found, state upfront "no spec available — Correctness axis reviewed against the code's own logic only."
2. **Review tests first** — tests reveal intent and coverage
3. **Review implementation** — walk through each file with 5 axes
4. **Categorize findings** — label severity on every comment
5. **Verify verification** — what tests ran? Build pass? Manual check? Is the RED evidence valid per mao-tdd? Evidence scales with the checkpoint: per-task/dev-loop changes need targeted results (affected test file(s) + directly dependent modules, output pasted) — do not demand a full-suite run per commit. Full-suite evidence is required only at integration points (final integration review, merge/push/release gate).

## Triaging Findings

Applies to findings the orchestrator receives, from a reviewer agent or from codex. Reviewers still report everything; triage happens only here.

**1. Check the evidence.**
- Hypotheticals ("what if null is passed") need tracing to a caller that proves it can happen. Exception: auth, authorization, data-integrity and security findings that you cannot disprove fail closed — keep them as "to verify", never dismiss.
- A claim of contract or test drift: run that test at the current tip first, then classify.
- A security or correctness finding from a single source still gets a hard look; do not drop it because only one side raised it.
- "I would write it differently" with no concrete defect: dismiss.

**2. Classify against the original requirement** (the task's acceptance criteria and the settled spec; user ruling 2026-11-26, global `rule:core-review-loop-ask-scope`). Judge every finding by its content, whatever severity or verdict the reviewer gave it, and keep the original severity on record for the codex `--severity` choice:
- **Must fix, until converged:** violates an acceptance criterion, a contract or the spec (including extra work the spec's Out of Scope excludes); an error or regression this change introduced or made worse, even when it surfaces in code the change did not touch; this change making existing unsafe code reachable or following a convention that is itself unsafe; security, authentication, authorization or data correctness — when unsure it counts, fail closed. Must-fix wins over every won't-fix class below.
- **Won't fix:** requests to add features, options or settings the requirement does not ask for; refactoring code this change did not touch; performance work without a measurement; style and wording; edge cases that need several unlikely preconditions at once; pre-existing issues unrelated to this change (including code the author did not touch and patterns matching existing convention). A list of only Nits does not block the merge.
- **Every Critical/Required you judge out of scope needs a ruling** — even when the reviewer itself wrote "outside the requirement"; that note is input, not a ruling. Neither fix it first nor settle it yourself: follow `references/decision-consensus.md` (Fable only with precedent, otherwise the user; a coordinator the user has explicitly authorized for this task may rule within what the user delegated, never on that file's reserved items — expanding authorization or scope, irreversible or production actions, the safety iron rules). Security-class findings are never out of scope. Until it is ruled on, the change is not integrated or delivered; only work that depends on it waits. A ruling that it is in scope makes it must-fix, back through the fix and re-review loop.
- **Only won't-fix left:** do not open another fix-and-review round or codex consultation for them, even when codex's convergence question about them is substantive — record it as an open item instead.
- **Whenever HEAD moves**, re-verify and re-review the diff since the last reviewed HEAD; this and the reviews the delivery contract requires happen regardless of the triage. Once a codex review of an earlier HEAD has actually completed (`完成(…)`; `RATE_LIMITED`, `FAILED` or zero-verification do not count), a later delta made up entirely of Optional/Nit fixes triaged as not must-fix, touching no security, authentication, authorization or data-correctness code (unsure counts as touching), is re-reviewed by Claude only (at most one `eng-flow:tier-b2` pass), never sent to codex (see *Convergence* below).
- **Three fix-and-review rounds still producing new must-fix findings:** stop and report the rounds, usage and open items to the user. Model consensus never substitutes for scope authorization.

Every dismissal and every won't-fix gets a written, specific one-line reason. It goes in the PR description under the heading `## 未處理的審查意見` (write `無` when there are none); only when there is no PR does it go in the review report; the local task log holds just a pointer to the PR or report. List the ones worth tracking as follow-up candidates for the user (do not open them yourself). For every reviewed PR, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/check-acceptance-evidence.sh"` on its description before integrating (e.g. piped from `gh pr view N --json body -q .body`): with `--reviewed -` when the description carries the acceptance-evidence table (PRs from mao-execute *Handling Implementer Status*), and with `--reviewed --review-only -` when it does not (that checks only that the `## 未處理的審查意見` section exists). It checks format only, exit 0 means it passed, exit 1 means fix the description, and any other exit code means the check did not run.

## Closing Cross-Check (Codex second opinion)

After the five axes are complete AND the author has fixed every must-fix finding (see *Triaging Findings*) and every Critical/Required judged out of scope has been ruled on — **once per review round**, not per file or per fix — run one cross-family second opinion:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/codex-review.sh --severity <level>
```

**Location hints (optional, saves reads).** Pass `--hint-file <path>` with one `key: value` per line: `file` / `test` / `schema` (repo-relative paths of regular files — no directories or symlinks: callers, callees, tests and migrations that are *not* obvious from the diff), `symbol` (identifiers), `focus` (one of `correctness`, `security`, `data-integrity`, `concurrency`, `compatibility`, `api-contract`, `performance`, `tests`), `skip` (directories that normally need no reading). Say only **where things are**: never your findings, verdicts or conclusions — the value of this pass is its independence, and the script rejects free text (exit 2). If each round runs in a new detached worktree or with a different `--base`, also pass the same `--line <id>` so the round ledger sees one review line.

Set `<level>` to the **highest original severity this review assigned** to the change (Critical/Required/Optional/Nit/FYI — even if now fixed; the risk area remains). The script maps severity → model/effort; use `scripts/codex-review.sh` as the executable source of truth and `references/model-routing.md` for its rationale. Do not duplicate the model table here. Severity is your input from this review — never let the script re-triage it. Over-estimate when unsure (an omitted or unknown severity lands on the lowest tier, the same model as `optional` — anything that might matter belongs at `required` or above).

Follow `references/decision-consensus.md`: resolve material choices with Codex first; implement evidence-backed consensus within existing authorization, then verify. Escalate only unresolved decisions or missing user-only intent/authorization. Explicit review-only tasks remain read-only. If codex is absent/unauthorized the script self-skips (`[codex-review] SKIP:`) — relay the reason in one line, do not install anything.

**Convergence (at most 2 diff rounds per review line):** at most one extra round (3 in total), and only when the previous one produced a new Required／Critical and all of them are fixed; past that, stop and report open items per `references/decision-consensus.md` — only the user decides on more. Outside the count: once the counted rounds are over, if the delivery HEAD carries a still-unreviewed diff for another reason (merging main, a CI fix), send that delta once with `--base <last reviewed commit>`; a new must-fix there means stop and report (details: `references/model-routing.md`, *Convergence protocol*). Codex ends each reply with a single line, `收斂問句:<its most important open question>` (or `無`). One consultation per review **round** is the default — *round*, not per file and not per fix: apply every must-fix fix from this round first (see *Triaging Findings*), then consult once on the combined result; within the cap, consult **again** only if a fix-and-review round produced must-fix fixes codex hasn't seen. The question alone never opens another diff round: a substantive, in-scope, unsettled question with no must-fix behind it is recorded as an open item (same rule as `references/model-routing.md`, *Convergence protocol*). Otherwise close the review: 收斂問句 of `無`, a repeated/settled question, a scope-expanding one (report it to the user as an open question instead of chasing it), or a round whose findings all triage as won't-fix all end the loop. Every extra consultation must shrink the open-question set, never widen it. **Optional-only fixes on non-sensitive code do not go back to codex** (owner ruling 2026-12-04): once a codex review of an earlier HEAD has actually completed (`完成(…)`; `RATE_LIMITED`, `FAILED` or zero-verification do not count), a later delta made up entirely of Optional/Nit fixes triaged as not must-fix (a regression labelled Optional is must-fix) that touches no security, authentication, authorization or data-correctness code (unsure counts as touching) is not consulted on again — not as a round, not as the delivery re-review; it gets the Claude check instead, and its cross-family axis is recorded as `optional-only fix, Claude-reviewed` (an exemption, not a cross-family pass). If that check finds a must-fix item, the normal rules apply again. Every other unreviewed delta follows the rules above (`references/model-routing.md`, *Convergence protocol*).

**Cost discipline.** Codex has a weekly usage limit: review the HEAD you intend to deliver, not every push, and combine what one call can cover. The script keeps a per-review-line round ledger and prints a **non-blocking** warning from the 3rd consultation on the same base: `[codex-review] 超限警示: 這條複查線(diff:<base>@<branch>)本次是第 N 次諮詢,超過上限 2。` That warning means you are consulting per fix instead of per round — the correct response is to finish **all** of this round's must-fix fixes and consult once, not to consult again immediately. Two related behaviours: identical content twice in a row is refused outright (`SKIP: 送出內容與上一輪...完全相同`), session resume exists but is **off by default** (measured: the server-side cache window is only tens of seconds, so at a normal review cadence resuming costs more than a fresh call — see `references/model-routing.md`). Token usage per call, including cache hit rate, is appended to `$CODEX_REVIEW_LOG`; `scripts/codex-usage.sh` reports it.

**Zero-verification:** if the script answers `[codex-review] 警示: 本輪【零查證】`, the consultation happened but codex read **no files** — every finding is inference from the diff alone, and the script still exits 0 with a normal `完成(...)` line. Do **not** report this as a completed codex review. Present the findings as **hypotheses to verify**, check each one against the actual code yourself, and say in one line that this round was unverified. The usual cause is a path problem, not a real permission problem — the script's own note says so. (Known gap: "read nothing *and* found nothing" does not trigger this warning.)

**Rate limit:** if the script answers `[codex-review] RATE_LIMITED:`, that consultation did not happen — do not retry it, and close the review with the findings you already have, saying so in one line. The next review calls codex again as normal.

**Input too large.** If the script answers `[codex-review] FAILED: 輸入過長,未送出`, the consultation did **not** happen and this is *not* a quota problem — the diff exceeds codex's input limit, so it will never be reviewed until the scope is narrowed. Unlike RATE_LIMITED you must not just carry on: re-run with a tighter `--base` (per-commit or per-theme), or review the high-risk files separately from the test-file bulk. Treating it as reviewed is a false pass.

## Subagent Dispatch

**Pre-dispatch check (orchestrator runs this, before spawning the reviewer):**
- `git rev-parse <base>` and `git rev-parse HEAD` — invalid ref → stop, report to the user, do not dispatch
- Compute `git merge-base <base> HEAD` — this is BASE_SHA (the true comparison point, not the base branch tip)
- `git diff <BASE_SHA>..HEAD --stat` — empty diff → stop, report to the user, do not dispatch

For automated review, run a reviewer via Workflow `agent()` (or Agent tool directly for a single-file review) using the template at `mao-execute/code-reviewer-prompt.md`:
- Model & effort: default **B2** (Workflow `agent()`: `opts.agentType` `eng-flow:tier-b2` with the `model` and `effort` the Tier table in `references/model-routing.md` gives; via the Agent tool use `subagent_type:"eng-flow:tier-b2"`, whose frontmatter carries them). High-risk changes (security/auth/data) → **A** (omit `model`, inherits the session model; `effort` per the *Stage routing* table; via the Agent tool: `senior-reviewer`, or pass `effort` explicitly). Same routing as mao-execute; values live only in `references/model-routing.md`. Before dispatching a reviewer, read that file's *Tier* table and *Stage routing* table to get the model and effort; if it cannot be read, do not dispatch — report BLOCKED
- Provide git SHAs (BASE_SHA from the merge-base above, and HEAD)
- Include task/plan requirements
- List changed files
- List the repo's documented standards file paths (CONTRIBUTING / CODING_STANDARDS / AGENTS.md / CLAUDE.md), if present
- 大型 / 跨檔改動：`repomix --include-diffs --include "<相關檔 glob>"` 把 diff + 周邊上下文打成單檔餵給 reviewer agent()，勝過只給 SHA 讓它逐檔撈。見 `references/repomix.md`

## Dead Code Hygiene

After refactoring, check for orphaned code. List it explicitly and ask before deleting.

Ending a consultation loop is not approval: if a material objection remains, use the decision-consensus
escalation rule. RATE_LIMITED/SKIP permits only already-decided authorized work to continue.

## Improvement evidence

When this task exposes recurring friction, keep one compact entry in the existing closing report:
source incident → failure class → intervention (if any) → verification result → next applicable
case to observe. Distinguish unverified inference, tool failure, and confirmed defects. Count
independent incidents, not repeated findings in the same review loop. A passing review or fewer
tokens alone does not prove improved outcomes. Feed this evidence to the user's existing
retrospective when available; do not create a new mandatory workflow or global rule per finding.
When the same shape of finding shows up a second time in a different PR, record it as a lint
candidate and name its detectable shape (a pattern a grep or lint rule could express).
Candidates go to the weekly mining roundup (once a week, at most 3, the owner picks which to
adopt); do not add a mechanism for them inside the current review.
The raw material is the local codex findings ledger (`~/.claude/cache/codex-review-findings.jsonl`,
written by `scripts/codex-review.sh` on every `完成(…)`). Replies are passed through a secret
redaction step before they are written: any line that contains a secret keyword (password, token,
secret, api key, authorization and the like, case-insensitive) is replaced whole by `[REDACTED:line]`,
so ordinary lines that merely mention such a word are lost too; private-key blocks, cloud key formats,
JWTs, URL credentials, emails and phone numbers become `[REDACTED:<kind>]`. If redaction fails, the row
keeps only fixed fields (time, severity, round, file:line locations) and is marked
`redaction=failed`. Redaction is rule-based and will miss things, which is why the ledger also
stays owner-only (0600), local, and is purged after 90 days — do not copy ledger rows into PRs,
issues or shared reports without reading them first.

## Red Flags
- PRs merged without review
- "LGTM" without evidence of actual review
- No regression tests with bug fix PRs
- Large PRs that skip proper review
- Accepting "I'll fix it later"
