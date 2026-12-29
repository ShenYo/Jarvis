# Jarvis

**English** · [繁體中文](./README.zh-TW.md)

> **繁中摘要**：Jarvis 是這台機器的個人 AI agent Skills 版本庫。它讓
> `~/.Jarvis/.agents` 成為唯一 canonical copy，透過 `~/.agents` 與 Claude
> Code／Codex 的 symlink 共用；它也保管個人指示與 Claude Code guard。專案
> 本身必須不依賴 Jarvis 仍可重現。歷史與觀察記錄在 `docs/history.md`。

Jarvis is the version-controlled, machine-level home for one canonical copy of
personal AI-agent Skills.

## Who it is for

People who want a personal-scope Skills and guard layer for their own machine.
It is meant to be forked and adopted; the [fork checklist](./docs/fork-checklist.md)
says what to change. A fork is a one-time snapshot, and there is no promise that
upstream merges cleanly into it.

Support: macOS and Claude Code first. Codex is pending; agy (CLI last fully
live-checked on 1.5.22, partial guard reruns on 1.5.26 and 1.5.30, identity
observed on 1.5.21 and checked through the wrapper on 1.5.26 and 1.5.30;
Antigravity IDE 2.36.0) has personal instructions, native Skills discovery
(`~/.agents/skills/`), the guard (CLI user hooks fail open on hook errors from
1.5.25 at the latest), and CLI wrapper identity (Antigravity IDE stays on the
owner's identity); Gemini CLI is out of scope. Linux and Windows are not
supported ([#168](https://github.com/ShenYo/Jarvis/issues/168)): CI runs the
tests on ubuntu for pull requests, and on macOS after a merge and for a pull
request that changes a hook, a guard or a script.

## What it solves

Jarvis addresses four related scenarios:

- **Personal Skills versioning:** machine-wide Skills have history, review,
  and recovery rather than living only in an untracked home-directory folder.
- **New-machine bootstrap:** one clone and one bridge command restore the
  canonical layout for supported local tools.
- **Claude/Codex bridge checks:** the script ensures the Claude bridge
  directory exists, creates or replaces missing or dangling canonical-name
  links, and prunes owned dangling links into `.agents/skills/` on a normal run
  (`--check` only reports them); foreign dangling non-reserved bridge entries
  fail visibly and are left alone.
- **Claude Code guard:** one versioned set of rules, copied into
  `~/.claude/settings.json`, refuses destructive Git and file operations in
  every project on this machine.

## Scope and ownership

| Layer | Owns | Does not own |
| --- | --- | --- |
| **Jarvis** | This machine's canonical personal Skills, bridge script, and personal Skill provenance; the personal instructions linked as `~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md` and `~/.gemini/config/AGENTS.md`; the [Claude Code guard](./docs/guard.md#claude-code-guard) it copies into `~/.claude/settings.json` | A project's `.agents/`, project policy, or any other personal setting |
| **Shared baseline** | A reviewed baseline that a consumer may pin and adopt | This machine's personal catalog or a consumer's conflict resolution |
| **Consumer project** | Its `.agents/` seed, overlays, integrations, tests, and recorded baseline provenance | Jarvis's personal Skills or a shared baseline's vendor payload |

A consumer project must build, test, and pass CI on a machine that has no
personal layer at all -- a CI runner or another person's laptop has no copy of
this repository. So whatever a project requires belongs in that project or in
a shared baseline it adopted, never here. Jarvis can help an agent work on a
project; it must not become a hidden project dependency. Personal helpers such
as [TDD](./.agents/skills/tdd/) or [Wayfinder](./.agents/skills/wayfinder/) may
assist, but a project-required outcome lives in that project's own
documentation, tests or automation, and a missing helper must not block it.

This constrains consumer projects, not Jarvis. Jarvis is expected to be present
on this machine, and an agent working here may rely on it.

## Status (2026-11-02)

In place:

- **Personal instructions.** [`.agents/AGENTS.md`](./.agents/AGENTS.md) is
  linked as `~/.claude/CLAUDE.md` for Claude Code, `~/.codex/AGENTS.md` for
  Codex, and `~/.gemini/config/AGENTS.md` for agy (CLI 1.5.18 and Antigravity
  IDE 2.24.0, without touching `~/.gemini/GEMINI.md`), so each loads it in
  every session. It is grouped by scope: *Base
  behavior* (written rules over auto memory, handing work to cheaper models),
  *Coding* (understand first, nothing speculative, surgical changes, verify,
  write decisions where they live), *Contracts* (session notes and handoffs,
  Git in a repository without its own rules) and *The owner's preferences*
  (reply language, documents in English with a Chinese summary). It is
  generated: edit
  [`instructions.generic.md`](./.agents/instructions.generic.md) or
  [`instructions.personal.md`](./.agents/instructions.personal.md), which a
  fork replaces, then run `scripts/build-instructions.sh`. To make the
  personal rules your own, follow the
  [fork checklist](./docs/fork-checklist.md#3-replace-the-personal-instructions-and-the-model-table).
- **Dispatch docs.** [`docs/dispatch/`](./docs/dispatch/policy.md) holds the
  policy, the prompt templates, the Codex adapter, the
  [review loop](./docs/dispatch/review-loop.md) and
  [model routing](./docs/dispatch/model-routing.md): one tier table for Claude
  Code, Codex and agy, checked by `scripts/check-model-routing.py`.
- **Claude Code guard.** The [guard](./docs/guard.md#claude-code-guard) refuses the
  permanently prohibited Git and file operations and asks at the human-review
  checkpoints, including before a push that may carry a tag. A deletion Git or
  a backup can undo (a local branch or tag, a clean worktree, `git rm`, a
  remote, `rm -r` under the temporary directory) asks too.
- **Codex guard.** The same guard runs as a user-level Codex hook, refusing
  where Claude Code would ask, because Codex cannot ask ([Codex](./docs/guard.md#codex)).
- **agy guard.** The same guard runs as a user-level agy hook on `run_command`,
  refusing where Claude Code would ask; the owner live-checked it on 2026-11-30
  in agy CLI 1.5.20 and Antigravity IDE 2.36.0, CLI rows were fully rerun on
  2026-12-03 (1.5.22), and partial CLI reruns covered 2026-12-08 (1.5.26:
  rows 16–23 refused live; rows 24–27, the allowed and broken-hook rows)
  and 2026-12-14 (1.5.30: row 15 refused live, row 1 declined by model).
  From agy CLI 1.5.25
  at the latest (1.5.23–1.5.24 not checked), user and workspace hooks fail open
  on hook errors, so against a session that breaks its own hook the agy guard
  is advisory and `doctor.sh` / `--check` detect tampering only after the fact
  ([agy](./docs/guard.md#agy)).
- **Git hooks and CI.** The three [local hooks](./docs/git-hooks.md) run in this
  clone. The [`CI`](.github/workflows/ci.yml) workflow runs on every pull
  request, and its three checks (the tests on ubuntu, the Skills check,
  and the secret scan) are required on `main`.
- **Releases.** Jarvis is versioned from v1.0.0, the first tag; each release's
  notes are in [`CHANGELOG.md`](./CHANGELOG.md) (see [Releases](./docs/releases.md)).
- **Agent identity.** Claude Code and Codex act on GitHub as a machine account
  of their own, set up per machine, and the guard can refuse a runtime whose
  identity is not applied (v1.2.0,
  [#13](https://github.com/ShenYo/Jarvis/issues/13)). agy CLI gets the same
  identity through a wrapper
  ([#16](https://github.com/ShenYo/Jarvis/issues/16), unreleased; observed on
  1.5.21), where the guard refuses only overrides inside a wrapped session and
  `--require-identity` stays off because Antigravity IDE shares `hooks.json` and
  stays on the owner's identity. See [Agent identity](./docs/agent-identity.md).
- **Session notes.** Before a compaction, the
  [`session-notes-sync`](./.agents/skills/session-notes-sync/SKILL.md) Skill saves the
  session's working state to one file per session, and Claude Code hooks
  tell the agent when to update it and when to read it back (and warn it when the
  usage limit is close, if a status line writes the usage file); at startup or
  resume, the same hook lists the repository's active and flagged task handoffs,
  and a new agy session (not a resumed one) gets the same list
  ([Session notes](./docs/session-notes.md)).
- **Statusline.** Claude Code's and agy CLI's statusline scripts and Codex's
  `[tui]` statusline settings are kept under `statusline/` and installed or
  checked with `scripts/apply-statusline.sh` ([Statusline](./docs/statusline.md)).

Pending:

- Agent identity live acceptance for agy on this machine: [#16](https://github.com/ShenYo/Jarvis/issues/16).
- Codex Skill Phase B as a whole remains **UNVERIFIED**; do not infer
  completion from individual probes or bridge entries.

What happened on the way, with dates, and the measurements behind some rules,
are in [`docs/history.md`](./docs/history.md).

## Current inventory

This checkout has 40 canonical `SKILL.md` files, 40 Claude bridge links, 40
Codex bridge links, and 32 lock entries. Every canonical Skill but
`session-notes-sync`, `ship-pr`, `pick-up`, `session-notes`, `session-notes-compact`,
`session-notes-wrap-up`, `project-recap` and `jarvis-update`, which are written here, is
CLI-managed, and all are reachable from Claude Code and Codex through the
bridge, and from agy natively. The last command below prints those eight and
nothing else.

The `skills` CLI writes the canonical copy and the lock entry but does not
create the bridge, so a Skill it installs stays invisible to Claude Code and
Codex until [`sync-personal-skills.sh`](./sync-personal-skills.sh) runs:
install with the CLI, then bridge
([history](./docs/history.md#inventory-and-unreachable-skills)). `agy` (CLI
1.5.18 and Antigravity IDE 2.24.0) discovers `~/.agents/skills/` natively
through `~/.agents`, so it needs no Skill bridge under `~/.gemini/config/skills/`
(which leaves Orca's links there untouched). A real directory rather than
a symlink in the Claude bridge directory belongs to another tool, and the
bridge script deliberately leaves it alone.

These numbers are a count, not a cache; recount rather than trusting them:

```sh
find ~/.Jarvis/.agents/skills -mindepth 1 -maxdepth 2 -name SKILL.md -type f | wc -l
find ~/.claude/skills -maxdepth 1 -type l | wc -l
find "${CODEX_HOME:-$HOME/.codex}/skills" -maxdepth 1 -type l | wc -l
jq '.skills | length' ~/.Jarvis/.agents/.skill-lock.json
comm -23 \
  <(find ~/.Jarvis/.agents/skills -mindepth 1 -maxdepth 2 -name SKILL.md -type f \
    -exec sed -n 's/^name:[[:space:]]*//p' {} \; | sort) \
  <(jq -r '.skills | keys[]' ~/.Jarvis/.agents/.skill-lock.json | sort)
```

## Quick start

Not the owner? Fork Jarvis and read the [fork checklist](./docs/fork-checklist.md)
first, then clone your fork instead.

On a machine that has Git and access to the Jarvis remote, and no `~/.Jarvis` yet:

```sh
git clone https://github.com/ShenYo/Jarvis.git ~/.Jarvis
git -C ~/.Jarvis config core.hooksPath .githooks
~/.Jarvis/sync-personal-skills.sh
```

That is the whole bridge: one canonical copy under `~/.Jarvis/.agents`, linked
into Claude Code and Codex. The guards and the agent identity come next;
[Setting up a new machine](./docs/setup-new-machine.md) walks through every
step in order, with a check after each.

## Documents

| Document | Read it when |
| --- | --- |
| [Forking Jarvis](./docs/fork-checklist.md) | You are adopting your own fork: what to change, what can stay, and what a fork does not get. |
| [Setting up a new machine](./docs/setup-new-machine.md) | You are installing Jarvis on a machine for the first time: every step in order, with its check. |
| [Keeping a machine current](./docs/keep-machine-current.md) | Jarvis has changed and a machine that already has it should catch up: the situations, and the steps for each. |
| [Architecture](./docs/architecture.md) | You want to know how the layout and the symlink chain work, what is CLI-managed, and what the bridge does not prove. |
| [Guard](./docs/guard.md) | You want to know what the Claude Code, Codex and agy guards refuse, or to turn the agent-identity switch on. |
| [Agent identity](./docs/agent-identity.md) | You need the reference for the agent's GitHub account: creating it, the config file, the checks, Codex and the known limits. |
| [Maintenance](./docs/maintenance.md) | You are adding, updating, removing or verifying a Skill, or the bridge misbehaves. |
| [Local Git hooks](./docs/git-hooks.md) | A hook refused something, or you are changing one. |
| [Releases](./docs/releases.md) | You are choosing a version or cutting a release. |
| [If the owner cannot](./docs/if-the-owner-cannot.md) | The owner is away or gone, and someone has to maintain the repositories: what stops, what the role needs, and how to take over. |
| [Git rules](./docs/git.md) | You are about to run a Git operation here. |
| [History](./docs/history.md) | You want the story and the measurements behind a rule. |
| [Dispatch policy](./docs/dispatch/policy.md) | You are handing work to another model. |
| [Model routing](./docs/dispatch/model-routing.md) | You are choosing a subagent's model, or a vendor shipped or retired one. |
| [Session notes](./docs/session-notes.md) | You want to know when to compact a session, what the session-notes-sync Skill and its hooks do, or where a note for later belongs (including the owner's vault). |
| [Improvement loop](./docs/improvement-loop.md) | An improvement needs a second look later, or a mistake repeats. |
| [Statusline](./docs/statusline.md) | You want to know how Claude Code, Codex, and agy CLI statusline scripts and settings are managed and applied. |
| [Changelog](./CHANGELOG.md) | You want to know what changed in a release and what to do on this machine. |

The setup guide comes in English and in [Traditional Chinese](./docs/setup-new-machine.zh-TW.md);
every other document is in English, with a Chinese summary at the top.

## Not in this repo

- Project-level `.agents/` — see the note at the top; it stays in its project.
- `~/.claude/skills/*` and the configured Codex skills directory (by default
  `~/.codex/skills/*`) — generated bridge entries; the script creates or
  replaces canonical-name entries only when they are missing or dangling, and
  prunes dangling links into `.agents/skills/` left by a removed Skill.
- `~/.claude/settings.json`, `~/.codex/config.toml`, `~/.gemini/antigravity-cli/settings.json` — machine settings that may
  contain tokens or paths are not tracked whole; Jarvis merges only the
  specific keys it manages (guard, agent identity, statusline).
