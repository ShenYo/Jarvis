# Codex adapter

> **中文摘要**：Codex 派工與協作工具；各 tier 的模型與 effort 見 `model-routing.md`。native child 只讀，寫入的 child 以 `codex exec` 在自己的 worktree 執行。
> 2026-11-04 已確認 `!` 的 GitHub API／SSH 為 agent 身分；外部終端機仍使用 owner 身分。
> 覆寫 `shell_environment_policy` 會讓身分變數失效；實測紀錄見 [`codex-verification.md`](./codex-verification.md)。
> 尚待驗證的項目見 [`codex-pending-action-items.md`](./codex-pending-action-items.md)。

This adapter makes [`policy.md`](./policy.md) executable in Codex. The policy
owns the roles, the brief, the report contract and escalation; this file only
says which Codex tool carries each; [`model-routing.md`](./model-routing.md)
names the model and effort for each tier. What only Codex can still verify is
listed in [`codex-pending-action-items.md`](./codex-pending-action-items.md).

## Role routing

Each child gets the tier of its task, and that tier's Codex model and
effort, from [`model-routing.md`](./model-routing.md). The Commander is the
interactive session, so its model is the `model` in `~/.codex/config.toml`;
it prefers the `strong` model. An older CLI is the first thing to check when
a model errors: on codex-cli 0.153.4 a ChatGPT account was refused models
that 0.164.0 served.

## Native collaboration

`gpt-6.1-sol` reported these from its tool definitions on 2026-10-25:

- Children are started with `collaboration.spawn_agent`, which takes
  `task_name` and `message`, and optionally `fork_turns`, `model` and
  `reasoning_effort`. `collaboration.send_message`,
  `collaboration.followup_task`, `collaboration.wait_agent`,
  `collaboration.interrupt_agent` and `collaboration.list_agents` talk to
  them.
- `fork_turns` is `"all"` (the default) or `"none"`. `"all"` inherits the
  parent's model and effort and takes no override, so a child on another
  model or effort needs `"none"` and a self-contained brief. The tool accepts
  an override only on explicit instructions from the user, an applicable
  `AGENTS.md` or a Skill; [`model-routing.md`](./model-routing.md) is that
  instruction.
- Four agents may be active at once, the root included, so the Commander runs
  at most three children.

Root and children start in one working directory, and nothing confines a
native child's edits to another directory. So native children only read; a
writer, or a verifier that runs tests or mutants, gets its own worktree or
throwaway copy ([workspace ownership](./policy.md#workspace-ownership)) and
runs through [CLI fallback](#cli-fallback), which roots its
`workspace-write` sandbox there.

## Dispatch and integration

1. The Commander splits the task into independent file scopes and assigns
   each to an Implementer or a Worker.
2. Outside Herdr ([model-routing §5](./model-routing.md#5-herdr-agents)),
   children that write (Implementers, and Workers applying a proved
   mechanical pattern) run through `codex exec` in their own worktree, as in
   [CLI fallback](#cli-fallback). A verifier or reviewer that runs tests or
   writes mutants is dispatched the same way in its own worktree or a
   `git archive` copy, but the Commander integrates nothing from it. Native
   children only read: search, or inspect files without running writes.
3. Children report under the policy's contract. The Commander checks each
   writer's worktree diff, integrates it and reports to the user.
4. Where fresh verification is required, use a child that did not write the
   work, on the tier its task gets: a pure reader for inspection only, or a
   throwaway-copy `workspace-write` run (step 2) when verification runs
   tests or mutants.

Children may run scoped checks, and a `codex exec` writer may edit its
assigned files in its worktree. A child never
commits, pushes, opens pull requests, writes to GitHub, deletes files or
changes other external state
([workspace ownership](./policy.md#workspace-ownership)); the Commander does
what the task needs, after checking the report, under the repository's own
Git rules, or [`~/.Jarvis/docs/git.md`](../git.md) where it has none.

## CLI fallback

Outside Herdr ([model-routing §5](./model-routing.md#5-herdr-agents)), every
writing child and every verifier or reviewer that runs tests or writes mutants
runs this way, and so does any child when native collaboration is unavailable.
Keep the interactive session as Commander and use bounded headless runs:

```sh
# Writer in its own Git worktree:
codex exec -C <worktree> --sandbox workspace-write -m <model> \
  -c model_reasoning_effort=<effort> \
  "Implement only the named files and acceptance criteria in this invocation."
# Verifier or reviewer running tests in a git archive copy (not a Git repo):
codex exec -C <copy> --skip-git-repo-check --sandbox workspace-write \
  -m <model> -c model_reasoning_effort=<effort> \
  "Verify only the named scope and acceptance criteria in this invocation."
# Pure reader (inspection only; no tests or temp files):
codex exec --ephemeral --sandbox read-only -m <model> \
  -c model_reasoning_effort=<effort> \
  "Read and report only the named acceptance criteria in this invocation."
```

Take `<model>` and `<effort>` from the tier's row in
[`model-routing.md`](./model-routing.md).

The Commander runs `codex exec` (and `git worktree add`) outside its own
sandbox, with the user's approval, because the sandboxed shell has no network
and cannot write `~/.codex`.

Give `--sandbox workspace-write` only to a writer in its own worktree or to
a verifier or reviewer in a throwaway copy (such as a `git archive`
directory) from which nothing is integrated. On a `git archive` copy, pass
`--skip-git-repo-check` because `codex exec` refuses non-Git directories
without it (writers in a real worktree do not need it). Pure readers always
pass `--sandbox read-only` explicitly rather than relying on the default.
Because `codex exec` has no network (`gh` fails), for a Codex reviewer the
Commander puts the PR's CI state and diff (or the commit range in `<copy>`)
into the brief. The fallback keeps exclusive file ownership, the brief, the
report contract and fresh-verifier selection.

## Agent identity

Under the installed policy, commands Codex runs, approved escalated ones and the
owner's `!` included, keep the agent's Git identity; a `-c` or `--profile`
override of `shell_environment_policy` can drop it. The owner commits from an
external terminal ([how it is set up](../agent-identity.md)). What was run to
establish this is in [`codex-verification.md`](./codex-verification.md).
