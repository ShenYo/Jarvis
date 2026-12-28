---
name: jarvis-update
description: Bring this machine's Jarvis up to date. Pull main, relink the Skills, check the guards and statusline, and say what is left for the owner.
disable-model-invocation: true
---

# Update Jarvis

The full steps, one by one, are in `~/.Jarvis/docs/keep-machine-current.md`.

This Skill never applies a guard or the statusline: those write the settings
and hooks that hold the agent back, so the owner runs that step. It covers
Jarvis only, no other project.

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
changelog step names an apply script, ask the owner to run this in their own
terminal, then run step 2's check again:

```sh
bash ~/.Jarvis/scripts/update.sh
```

Report in a few lines: what was pulled, what `doctor.sh` says (its `PROBLEM`
and `ERROR` lines, and how many are `UNVERIFIED`), and what only the owner can
do, such as trusting the Codex hook in `/hooks`, a changelog step, or starting
new sessions.
