---
name: jarvis-update
description: Bring this machine's Jarvis up to date. Pull main, relink the Skills, check the guards and statusline, and say what is left for the owner.
disable-model-invocation: true
---

# Update Jarvis

The full steps, one by one, are in `~/.Jarvis/docs/keep-machine-current.md`.

Applying a guard or the statusline writes the settings and hooks that hold the
agent back, so that step needs the owner's yes each time, through `update.sh`
and never through `bootstrap.sh` or an `apply-*.sh` script. It covers Jarvis only, no other
project.

## 1. Pull

First see that `git -C ~/.Jarvis symbolic-ref --short HEAD` prints `main`,
and note `git -C ~/.Jarvis rev-parse HEAD`. Then:

```sh
git -C ~/.Jarvis pull --ff-only
```

Where the checkout is not on `main`, do not pull. There, or where the pull is
refused, stop and tell the owner what `git -C ~/.Jarvis status -sb` shows. Do
not switch, stash or reset. After a pull, run that `status` too: where it shows
`main` ahead of `origin/main`, say so in the report.

## 2. Relink and check

```sh
~/.Jarvis/sync-personal-skills.sh
bash ~/.Jarvis/scripts/doctor.sh
```

## 3. Read what changed

Read what the pull added under `~/.Jarvis/docs/changelog/`:

```sh
git -C ~/.Jarvis diff <the noted commit> HEAD -- docs/changelog
```

Collect each "On this machine" step. Where the pull brought nothing, say so:
an earlier pull's steps are in the changelog, and `doctor.sh` still finds a
stale guard.

## 4. Hand over

Where `doctor.sh` reports a guard or the statusline as a `PROBLEM`, or a
changelog step names an apply script, `update.sh` installs it. In Claude Code,
say what the pull changed in the guard, then run this yourself, alone in its
call; the owner answers the permission prompt:

```sh
bash ~/.Jarvis/scripts/update.sh --agent
```

Where it refuses because files differ from `origin/main`, show the owner its
list and stop; where it says the rule that asks is not installed yet, ask the
owner to run it once. In Codex and agy, which cannot ask, the owner runs it in their
own terminal, without `--agent`. Then run step 2's check again.

Report in a few lines: what was pulled, what `doctor.sh` says (its `PROBLEM`
and `ERROR` lines, and how many are `UNVERIFIED`), and what only the owner can
do, such as trusting the Codex hook in `/hooks`, a changelog step, or starting
new sessions.
