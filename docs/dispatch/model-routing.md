# Model routing

> **中文摘要**：Commander 派工給 subagent 時，選 Tier 與模型的規則，Claude Code、Codex、agy 共用。
> 任務只對應 Tier，Tier 再對應各家模型；模型名稱只出現在第 2 節，模型有更新時手動執行
> `scripts/check-model-routing.py` 檢查。預設派給自家模型，跨廠商仍須使用者點名；
> CLI 內建的分工（如 agy Orchestrator）只當 Commander 的設定，不與派工疊用；
> Herdr `hc run` 開的 agent 也算派工，`hc send` 給 owner 開的 peer agent 只是協調。

This is the Commander's guideline for choosing a subagent's tier and model,
in Claude Code, Codex CLI and Antigravity CLI (`agy`). The Commander
delegates on its own judgment, within the personal instructions' rule "Hand
work to cheaper models, and verify it here"; [`policy.md`](./policy.md) owns
the roles, the brief, the report contract, workspace ownership and
escalation. This file does not choose the Commander's own model, which is the
owner's CLI setting.

Tasks map to a tier, never to a model name. Only section 2 names models.

## 1. Tiers

| Tier | For | Role ([policy](./policy.md#roles)) |
| --- | --- | --- |
| `fast` | Mechanical, small, easy to verify | Worker |
| `default` | Ordinary implementation | Implementer |
| `strong` | Reasoning, cross-file or high-risk work, independent review | Fresh verifier |
| `escalation` | Only after the Commander itself has failed | Asked of the user first; never dispatched unasked |

## 2. Tier → model

<!-- PERSONAL: the owner's preference; a fork replaces this. -->
Checked 2026-12-06: Claude Code 2.1.337, codex-cli 0.174.0, agy 1.5.25. Each
ID is what that CLI's model flag accepts.

<!-- routing-table:begin -->
| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high` | `Gemini 4 Neon (High)` |
| `escalation` | `fable` | `gpt-6.2-astra`, effort `high` | `Gemini 4 Carbon (High)` |
<!-- routing-table:end -->

1. **Claude Code** aliases follow the newest model of each family (on
   2026-12-06: `claude-haiku-5-5`, `claude-sonnet-5-5`, `claude-opus-5-5`,
   `claude-fable-5-2`). The Agent tool's `effort` takes
   `low|medium|high|xhigh|max`.
2. **agy** families map to Claude by the owner's table: Hydrogen ≈ Sonnet,
   Neon ≈ Opus, Carbon ≈ Fable (or Opus at high effort). agy has no
   Haiku-class model, so `fast` and `default` are the same model.
3. **Codex** families map to Claude by OpenAI's published positioning, read
   through third-party write-ups: Luna ≈ Haiku ("easier tasks"), Terra ≈
   Sonnet (balanced), Sol ≈ Opus ("everyday coding", the default), Astra ≈
   Fable ("hardest projects", four times Sol's price). The owner's unpaid
   ChatGPT account answers only `gpt-6-luna`; Codex is not the main agent.
   **TODO** (owner to re-check): that `gpt-6.1-terra` is still the newest
   Terra, and each tier's effort.
4. The **Commander or Planner** prefers its CLI's `strong` model. That is the
   owner's CLI setting (`~/.claude/settings.json`, `~/.codex/config.toml`,
   agy `settings.json`); this file only recommends it.
5. **Gemini CLI** (`gemini`) is not used; agy replaces it.

## 3. Task → tier

Dispatch goes to the Commander's own vendor. Another vendor only when the
user names it (Orca workers, `/orchestration`, Codex, Claude or agy); then
use the same tier on that vendor.

| Task | Tier |
| --- | --- |
| Pure lookup: find where something is, read it back, report | `fast` |
| Typo, rename, formatting, comments, batch edits already specified | `fast` |
| Unit tests for a clear spec; checks with a known pass condition | `fast` |
| Search and summarise; implement one specified feature | `default` |
| Read a large codebase or many files and summarise it | `default` |
| Debugging an unknown cause; cross-file refactor; architecture | `strong`, kept by the Commander |
| Independent review of this session's work, PR review | `strong`, a fresh agent that did not write it |
| Planning, splitting, accepting results, Git and GitHub under the safety rules, talking to the user | Commander only |

When unsure, use `default`. A resend after a wrong or `BLOCKED` result goes
one tier up from `fast`; the rest of escalation is in
[`policy.md`](./policy.md#escalation-and-de-escalation).

On a rate-limit error, retry once one tier down on the same vendor (`strong`
work never drops to `fast`), then stop and record the work as stuck in the
task's handoff. Moving it to another vendor needs the user, as above.

**TODO**: quota-driven dispatch, such as handing all implementation out at
70% of the Commander's 5-hour usage and stopping at 90%, needs a hook that
reports that usage; none exists yet.

## 4. Vendor-internal delegation

Some CLIs split a session's own work between models: agy's
`Orchestrator (<planner>)` plans on the planner (Neon, Carbon or Argon) and
executes on Hydrogen or Claude Sonnet 5.5, in the same context and
workspace. That is the Commander's own engine, not a dispatch target:

- **Choose by what the work needs.** Work that needs a worktree, parallel
  runs, a fresh context or independent verification is dispatched under this
  file. Work the Commander keeps for itself may run on an internal executor;
  dispatching a `default` subagent only to save cost is then unneeded.
- **Never stack the two.** A dispatched agy subagent runs a plain model, never
  an Orchestrator: its brief is already the plan. Review and acceptance never
  go to an internal executor, which is not a fresh agent.
- An Orchestrator's planner is the Commander's model, so note 4 of section 2
  applies to it.

## 5. Herdr agents

Herdr's `hc` runs agents that stay alive in their own terminals, and `hc send`
lets agents message each other. Ordinary delegation stays with the CLI's own
subagents; `hc` is for an agent the user asks to be interactive or watchable,
or for a cross-CLI agent the user names.

- **An agent the Commander starts with `hc run` is a dispatch**, under this
  file and [`policy.md`](./policy.md): the tier's model and effort go in the
  launch command (`claude --model <alias>`, `codex -m <model>`,
  `agy --model '<display name>'`), `--cwd` is its worktree, the brief carries
  the header in section 7, and its report, sent back with `hc send`, ends with
  `DONE`, `BLOCKED:` or `UNVERIFIED:`. It starts no agents of its own.
- **An agent the owner started is a peer**, not an assignee: its model is the
  owner's choice, and it may commit under its own task. Message it only about
  the task the owner gave it; handing it new work needs the user. Its reports
  are claims to verify.
- **Review goes to a fresh agent.** A long-lived Herdr agent that has seen the
  work is not one, unless it was started for that review.
- An `hc` template's `command` names a model; keep it on a section 2 row.

## 6. Commands

```sh
# Claude Code subagent: Agent tool, model=<alias>, effort=<effort>, isolation="worktree"
# Claude Code headless (Codex or agy as Commander), run in the assignee's worktree
claude -p --model <alias> "$(cat <brief>)"

# Codex, run in the assignee's worktree
codex exec -m <model> -c model_reasoning_effort=<effort> "$(cat <brief>)"

# agy: attach the prompt to -p, or -p swallows the next flag
agy --model '<display name>' -p="$(cat <brief>)"
```

## 7. Brief header and local files

A brief follows [`policy.md`](./policy.md#the-brief) and
[`prompt-templates.md`](./prompt-templates.md), and opens with:

```markdown
- Tier: <fast|default|strong>
- Assignee: <claude|codex|agy> / <model>
- Worktree: <path>; editable paths: <exact paths>; read-only: <paths>
```

Briefs, reports and handoffs are the agents' local memory and stay out of
Git, under the repository's ignored scratch directory (`docs/temp/` here):

| File | Path |
| --- | --- |
| Brief | `docs/temp/dispatch/<id>/brief.md` |
| Report | `docs/temp/dispatch/<id>/report.md` |
| Handoff | `docs/temp/handoff/<task>.md` |

## 8. Keeping models current

When a vendor ships or retires a model, the owner runs
[`scripts/check-model-routing.py`](../../scripts/check-model-routing.py). It
reads the section 2 table and fails a model the CLI no longer offers:

| CLI | Source | Costs tokens |
| --- | --- | --- |
| Claude Code | `claude -p --model <alias>` answers | With `--live` only |
| Codex | `codex debug models`; with `--live`, `codex exec -m <model>` answers | With `--live` only |
| agy | The model list agy prints for an unknown `--model` | No |

A model marked *Legacy* or hidden warns. It also compares the Claude Code and
Codex versions with npm's newest. On the owner's unpaid Codex account the
`default`, `strong` and `escalation` Codex rows fail by design of the account,
not of the table.
