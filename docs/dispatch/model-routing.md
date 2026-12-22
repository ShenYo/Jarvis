# Model routing

> **中文摘要**：Commander 派工給 subagent 時選 Tier 與模型的規則，Claude Code、Codex、agy 共用；
> Tier 對應模型只寫在第 2 節，模型有更新時手動執行 `scripts/check-model-routing.py` 檢查。
> 預設派給自家模型，跨廠商仍須使用者點名；agy Orchestrator 等 CLI 內建分工不與派工疊用；
> Herdr `hc run` 開的 agent 算派工，`hc send` 給 owner 開的 peer agent 只是協調。
> PR review 預設用 `strong`，符合硬性限制且由 Commander 判斷不改規則或行為的
> 小型純文件 PR 改用 `default`（不確定、owner 事前要求或 PR 自述改變行為時
> 直接用 `strong`；回報不確定 blocker 或流程中要求時改以 `strong` 重審該輪並
> 以 `strong` 報告為準，之後各輪維持 `strong`）；遇限流時審查與驗證不降級。

This is the Commander's guideline for choosing a subagent's tier and model,
in Claude Code, Codex CLI and Antigravity CLI (`agy`). The Commander
delegates on its own judgment, within the personal instructions' rule "Hand
work to cheaper models, and verify it here"; [`policy.md`](./policy.md) owns
the roles, the brief, the report contract, workspace ownership and
escalation. This file does not choose the Commander's own model, which is the
owner's CLI setting.

Tasks map to a tier, never to a model name. Only section 2 maps tiers to models.

## 1. Tiers

| Tier | For |
| --- | --- |
| `fast` | Mechanical, small, easy to verify |
| `default` | Ordinary implementation; review of small docs-only PRs |
| `strong` | Reasoning, cross-file or high-risk work, independent review |
| `escalation` | Only after the Commander itself has failed; asked of the user first, never dispatched unasked |

A [role](./policy.md#roles) has no tier of its own: a Worker, an Implementer
or a fresh verifier gets the tier of the task it is given, in section 3.

## 2. Tier → model

<!-- PERSONAL: the owner's preference; a fork replaces this. -->
Checked 2026-12-22: Claude Code 2.1.354, codex-cli 0.179.0, agy 1.6.1. Each
ID is what that CLI's model flag accepts.

<!-- routing-table:begin -->
| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `Gemini Hydrogen (Medium)` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium`, TODO | `Gemini Hydrogen (Medium)` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high`, TODO | `Gemini Neon (High)` |
| `escalation` | `fable`, effort chosen with the user | `gpt-6.2-astra`, effort `high`, TODO | `Gemini Carbon (High)` |
<!-- routing-table:end -->

1. **Claude Code** aliases follow the newest model of each family (on
   2026-12-22: `claude-haiku-5-5`, `claude-sonnet-5-6`, `claude-opus-5-6`;
   `fable` answered only that Fable 5.2 requires usage credits). The Agent
   tool's `effort` takes `low|medium|high|xhigh|max`.
2. **agy** families map to Claude by the owner's table: Hydrogen ≈ Sonnet,
   Neon ≈ Opus, Carbon ≈ Fable (or Opus at high effort). agy has no
   Haiku-class model, so `fast` and `default` are the same model.
3. **Codex** families map to Claude by OpenAI's published positioning, read
   through third-party write-ups: Luna ≈ Haiku ("easier tasks"), Terra ≈
   Sonnet (balanced), Sol ≈ Opus ("everyday coding", the default), Astra ≈
   Fable ("hardest projects", four times Sol's price). Codex is not the main
   agent. **TODO** (owner to re-check): the IDs marked TODO in the table.
   Of the table's IDs, the owner's unpaid ChatGPT account answers only
   `gpt-6-luna`, so the others could not be confirmed: `codex debug models`
   does not list them, and `codex exec -m` refuses them as "not supported
   when using Codex with a ChatGPT account", which does not say whether they
   exist. Also each tier's effort.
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
| Typo, rename, formatting, comments | `fast` |
| Unit tests for a clear spec | `fast` |
| Batch edits already made elsewhere; tests or checks with a known pass condition | `default` |
| Search and summarise; implement one specified feature | `default` |
| Read a large codebase or many files and summarise it | `default` |
| Debugging an unknown cause; cross-file refactor; architecture | `strong`, kept by the Commander |
| Independent review of this session's work | `strong`, fresh, not the author |
| PR review | `strong`, fresh, not author (`default`: eligible docs-only PR) |
| Planning, splitting, accepting results, Git and GitHub under the safety rules, talking to the user | Commander only |

Small docs-only PR eligibility and when review returns to `strong` are defined
in [`review-loop.md`](./review-loop.md#who-reviews). Eligibility is the
exception to "When unsure, use `default`" below: when eligibility is unclear,
review uses `strong`.

When unsure, use `default`. A resend after a wrong or `BLOCKED` result goes
one tier up from `fast`; the rest of escalation is in
[`policy.md`](./policy.md#escalation-and-de-escalation).

On a rate-limit error, retry once one tier down on the same vendor (`strong`
work never drops to `fast`), then stop and record the work as stuck in the
task's handoff. `fast` work, review and verification never step down below
their chosen tier: they wait, or stop and are recorded the same way. Moving
work to another vendor needs the user, as above.

**TODO**: quota-driven dispatch, such as handing all implementation out at
70% of the Commander's 5-hour usage and stopping at 90%, needs a hook that
reports that usage; none exists yet.

## 4. Vendor-internal delegation

Some CLIs split a session's own work between models: agy's
`Orchestrator (<planner>)` plans on one model and executes on another, in
the same context and workspace. That is the Commander's own engine, not a dispatch target:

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
  file and [`policy.md`](./policy.md): launch it as
  `hc run --bg --name <name> --cwd <worktree> <command>`, where `<command>`
  is the interactive form in section 6, carrying the tier's model and effort
  and the brief. Its report, sent back with `hc send`, ends with `DONE`,
  `BLOCKED:` or `UNVERIFIED:`. It starts no agents of its own.
- **An agent the owner started is a peer**, not an assignee: its model is the
  owner's choice, and it may commit under its own task. Message it only about
  the task the owner gave it; handing it new work needs the user. Its reports
  are claims to verify.
- **Review goes to a fresh agent.** A long-lived Herdr agent that has seen the
  work is not one, unless it was started for that review.
- An `hc` template's `command` names a model; keep it on a section 2 row.

## 6. Commands

A writer runs in its own worktree with edits allowed. A verifier or reviewer
that runs tests or writes mutants runs the same way in its own worktree or a
`git archive` copy, integrating nothing. A pure reader runs read-only with no
worktree. `<brief>` is the brief's absolute path in the Commander's checkout,
so it reads from any worktree.

```sh
# Claude Code subagent: Agent tool, model=<alias>, effort=<effort>;
# a writer, or a verifier that runs tests or mutants, adds
# isolation="worktree" (or the brief names a throwaway copy)
# Claude Code headless writer in its own Git worktree:
cd <worktree> && claude -p --model <alias> --effort <effort> \
  --permission-mode auto "$(cat <brief>)"
# Claude Code headless verifier running tests in a throwaway copy:
cd <copy> && claude -p --model <alias> --effort <effort> \
  --permission-mode auto "$(cat <brief>)"
# Claude Code headless pure reader (explicit read-only mode):
claude -p --model <alias> --effort <effort> --permission-mode plan \
  "$(cat <brief>)"

# Codex writer in its own Git worktree
codex exec -C <worktree> --sandbox workspace-write -m <model> \
  -c model_reasoning_effort=<effort> "$(cat <brief>)"
# Codex verifier running tests in a git archive copy (not a Git repo)
codex exec -C <copy> --skip-git-repo-check --sandbox workspace-write \
  -m <model> -c model_reasoning_effort=<effort> "$(cat <brief>)"
# Codex pure reader (explicit read-only; no tests or temp files)
codex exec --ephemeral --sandbox read-only -m <model> \
  -c model_reasoning_effort=<effort> "$(cat <brief>)"

# agy writer; effort is part of the display name. Attach the prompt as
# -p=, or agy takes the next flag as the prompt.
cd <worktree> && agy --model '<display name>' --mode auto \
  -p="$(cat <brief>)"
# agy verifier running tests in a throwaway copy (TMPDIR inside copy):
cd <copy> && mkdir -p .tmp && TMPDIR="$PWD/.tmp" \
  agy --model '<display name>' --mode auto -p="$(cat <brief>)"
# agy pure reader (explicit read-only mode):
agy --model '<display name>' --mode plan -p="$(cat <brief>)"
```

Claude writers and test-running verifiers use `--permission-mode auto`
because `acceptEdits` denies shell commands in `-p`. Codex `exec` runs with
no network (`gh` fails), so for a Codex reviewer the Commander puts the
PR's CI state and diff (or the commit range in `<copy>`) into the brief. It
is UNVERIFIED whether `agy` forwards `TMPDIR` to the shell that runs
commands (a long-lived `agy --hub` may run them), so the brief must also
tell the agent to `export TMPDIR=<copy>/.tmp` itself before running tests.

Under Herdr the agent stays interactive, so each command gives the brief as
its first prompt instead of printing (a pure reader uses
`--permission-mode plan`, `--sandbox read-only` or `--mode plan`):

```sh
claude --model <alias> --effort <effort> --permission-mode auto \
  "$(cat <brief>)"
codex --no-daemon -m <model> -c model_reasoning_effort=<effort> --sandbox workspace-write "$(cat <brief>)"  # hc needs --no-daemon
agy --model '<display name>' --mode auto -i="$(cat <brief>)"
```

## 7. Brief header and local files

A brief follows [`policy.md`](./policy.md#the-brief) and
[`prompt-templates.md`](./prompt-templates.md), and opens with:

```markdown
- Tier: <fast|default|strong|escalation>
- Assignee: <claude|codex|agy> / <model>
- Worktree: <path; none for a reader; isolation for a Claude Code subagent>
- Editable paths: <exact paths, or none>; read-only: <paths>
```

Briefs, reports and handoffs are the agents' local memory and stay out of
Git, in the Commander's checkout under the repository's ignored scratch
directory (`docs/temp/` here). The Commander writes the brief and saves the
assignee's final output as its report; an assignee in a worktree writes
neither, since that worktree is removed after integration.

| File | Path |
| --- | --- |
| Brief | `docs/temp/dispatch/<id>/brief.md` |
| Report | `docs/temp/dispatch/<id>/report.md` |
| Usage | `docs/temp/dispatch/<id>/usage.md` |
| Handoff | `docs/temp/handoff/<task>.md` |

Once a Claude Code assignee has finished, the Commander saves its token use
as `usage.md`, so the tier and effort choices above can be measured by cost
per completed task:

```sh
# Claude Code subagent: its agentId from the Agent tool's result
~/.Jarvis/scripts/dispatch-usage.py --agent <agentId> \
  ~/.claude/projects/<project>/"$CLAUDE_CODE_SESSION_ID".jsonl \
  > docs/temp/dispatch/<id>/usage.md
# Headless `claude -p` run: that run's own transcript
~/.Jarvis/scripts/dispatch-usage.py \
  ~/.claude/projects/<project>/<run session id>.jsonl \
  > docs/temp/dispatch/<id>/usage.md
```

It counts requests and tokens by billing class: uncached input, cache writes,
cache reads and output, thinking included, with the sub-agents an assignee
started itself. A Codex or agy assignee has no
such script yet; its `usage.md` says `UNVERIFIED: not recorded`.

## 8. Keeping models current

When a vendor ships or retires a model, the owner runs
[`scripts/check-model-routing.py`](../../scripts/check-model-routing.py). It
reads the section 2 table and fails a model the CLI does not offer, so exit 1
means the table needs an edit:

| CLI | Source | Costs tokens |
| --- | --- | --- |
| Claude Code | `claude -p --model <alias>` answers | With `--live` only |
| Codex | `codex debug models`; with `--live`, `codex exec -m <model>` answers | With `--live` only |
| agy | `agy models` | No |

A model marked *Legacy* or hidden warns, and so does a Claude Code or Codex
CLI older than npm's newest. A cell marked TODO that the CLI does not offer is
UNVERIFIED rather than a failure: it waits for the owner's re-check. A missing
tier fails, and an agy Orchestrator cell fails (section 4), even when
marked TODO or when `agy models` cannot be read.
