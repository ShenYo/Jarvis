# Agent Instructions

This repository is the machine-level home for personal AI-agent Skills. It is
**personal scope**: a catalog plus the symlink bridge that makes it visible to
Claude Code and Codex, the personal instructions linked as
`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md` and `~/.gemini/config/AGENTS.md`,
and the Claude Code guard that
`scripts/apply-claude-guard.sh` copies into `~/.claude/settings.json`. Read
this before changing anything here.

This file holds Jarvis's own rules, for working *in* this repository: the
vendored Skills are not ours to edit, the Git hooks are maintained here, the
two READMEs stay in parity, and scratch files stay out of commits. The rules
for every project are the personal instructions,
[`.agents/AGENTS.md`](./.agents/AGENTS.md), which every session already
loads; nothing here repeats them.

Nothing in this repository is a dependency of any project. A consumer project
must build, test, and pass CI on a machine that has no copy of it.
Jarvis depends on no other project or personal repository either: it
installs, tests and passes CI on a machine that has none of them. What it
fetches is third-party: the actions and tools its CI workflow names, and a
vendored Skill's upstream when that Skill is installed or updated.

## Most of this repository is not ours to edit

Every Skill under `.agents/skills/` but eight is installed by a CLI from an
upstream repository, recorded in
[`.agents/.skill-lock.json`](./.agents/.skill-lock.json) with the upstream tree
hash. As of 2026-10-24 every one of them is byte-identical to the tree recorded
at install time; keep it that way. The exceptions, `session-notes-sync`, `ship-pr`,
`pick-up`, `session-notes`, `session-notes-compact`, `session-notes-wrap-up`,
`project-recap` and `jarvis-update`, are written here, have no lock entry, and are named in
[`scripts/check-skill-lock.sh`](./scripts/check-skill-lock.sh).

- **Do not patch a vendored Skill**, not to fix a bug, not to add a project
  rule, not to adjust a prompt. The edit is invisible to the CLI, survives
  until the next update silently reverts it, and the lock will still claim the
  upstream hash.
- Install and update through the owning CLI, after reading the named upstream
  source. Then run
  [`sync-personal-skills.sh`](./sync-personal-skills.sh) -- the CLI writes the
  canonical copy and the lock entry but not the bridge, so a Skill it installs
  stays invisible until the bridge runs.

## The Git hooks are this repository's own

`.githooks/` holds three hooks maintained here. To change a rule, change the
hook and its rule in [`docs/git-guideline/`](docs/git-guideline/) (see the
[`docs/git.md`](docs/git.md) index) in the same commit, and add a case to
[`tests/githooks.sh`](tests/githooks.sh). Done when that case fails against the old hook and `bash tests/githooks.sh` reports
`all … passed`.

Do not reach for `--no-verify`; the Claude Code guard refuses that flag.

Every pull request is tested on ubuntu. One that changes a hook, a guard or a
script also starts `tests (macos-latest)`, which GitHub does not require: wait
for it before arming auto-merge. If it ran and failed, tell the owner, who
decides whether to merge without it. If no runner took it, after the one re-run
`review-loop.md` allows, or it is still queued an hour after that run was queued
(look at the hour yourself: the wait loop runs on), stop waiting: cancel a
queued run with `gh run cancel <run-id> -R ShenYo/Jarvis`, and judge whether the
job is needed. It is optional when every suite the change can affect passed on a
Mac at the same head; run the missing ones there, then finish the pull request
and give the job and the reason under "Not verified" in the closing comment.
Where they cannot be run, tell the owner. A change to `tests/` alone does not
start it; for that, or another change macOS may treat differently, run
`gh workflow run macos.yml -R ShenYo/Jarvis --ref <branch>`.

## Working rules

The general rules for how to work -- understand first, nothing speculative,
surgical changes, verify and say what you ran -- are the personal
instructions, [`.agents/AGENTS.md`](./.agents/AGENTS.md), which every session
already loads. These five are this repository's own:

1. **Scratch files go under `docs/temp/<purpose>/`**, which `.gitignore`
   ignores. Never stage one, and never reach for a blanket `git add -A` across
   a mixed tree to find out what is there.
2. Both READMEs, and both versions of `docs/setup-new-machine` and of
   `docs/keep-machine-current`, are checked for parity by [`scripts/check-readme-parity.py`](./scripts/check-readme-parity.py).
   An edit to one needs the matching edit to the other.
3. Never write to `~/.Jarvis` from inside a consumer project's workflow. This
   repository is optional for every project; a project that writes here has
   made it mandatory.
4. `.agents/AGENTS.md` is generated: edit
   `.agents/instructions.generic.md` (any owner) or
   `.agents/instructions.personal.md` (this owner's taste and tools), run
   `bash scripts/build-instructions.sh`, and commit the three together. Both
   are grouped by scope -- base behavior, coding, contracts, the owner's
   preferences -- and each scope opens with a comment naming what it is
   responsible for. A new rule goes under its scope. Write it out only when
   every turn needs it; reference that only some tasks reach goes in its own
   file under `docs/`, with a pointer that says when to read it. Codex does
   not expand `@` imports, so a rule behind one never reaches Codex.
5. **A release's pull request updates the changelog** (one file per major
   version under [`docs/changelog/`](./docs/changelog/), linked from
   [`CHANGELOG.md`](./CHANGELOG.md)), so the note is reviewed with the change; the entry is the tag's message and the
   GitHub Release's notes. Cut a tag or a GitHub Release only with the user's
   go-ahead, naming the tag and the commit
   ([Releases](./docs/releases.md)).

### Git

Read [`docs/git-guideline/safety-boundary.md`](docs/git-guideline/safety-boundary.md)
and [`docs/git-guideline/git-commit.md`](docs/git-guideline/git-commit.md)
before a Git operation here. They set out:

- which operations are the agent's own call
- which are reserved for a person
- which are prohibited even when explicitly asked
- the commit format the hooks enforce

They are the authority on Git in this repository.
