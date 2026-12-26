---
name: verify
description: "Check a Jarvis change in the program that uses it, not only in the test suites. Use before a commit, and before saying that a change to a hook, a guard, a script or a Skill works."
---

# Verify a Jarvis change

A suite feeds a hook the input its author expected. In #258 and #255 every suite
passed and the installed hook then did nothing, or failed after the real wait.
So a changed hook is **live-checked**: run in the CLI that calls it.

Run everything from the worktree that holds the change; `<repo>` below is its
absolute path.

## 1. Pick the rows

List what changed: `git -C <repo> status --short`, which shows new files too, plus
the commits of the branch when you are about to call the work done. Take every
row that fits. When only "Anything else" fits, do what it says and stop there.

| Changed | Suites | Live check |
| --- | --- | --- |
| `.agents/claude-guard/*.py`, `guard.json` | each `tests/*.sh` that names the file, except `live-hooks.sh` | step 3 |
| `scripts/*.sh`, `scripts/*.py`, `sync-personal-skills.sh`, `statusline/` | the same | run the script itself in a sandbox `HOME`; its `--check` alone only when that is what you changed |
| `.githooks/` | `githooks` | first see that `git -C <repo> rev-parse --git-path hooks` prints `.githooks` or `<repo>/.githooks`: an absolute `core.hooksPath` runs another checkout's hooks. Then a commit on your branch runs the commit hooks, and a push runs `pre-push`. Where it names another folder, report it as not verified |
| `.agents/instructions.*.md`, a Skill written here under `.agents/skills/` | `build-instructions`, `maintained-skills` | none |
| `.claude/skills/` | `claude plugin validate <repo>/.claude/skills` | none |
| Anything else, documents included | the check `ci.yml` runs on that file, if any | none |

Done when each changed file has a row.

## 2. Run the suites side by side

Start each suite as its own background command in one message, at most four at a
time: `agent-identity`, `bash-guard`, `doctor` and `agy-idle` each take minutes.
A suite passed when its last line says so and it exited 0.

At a commit in the middle of the work, run only the suites of the files in that
commit. Before you call the work done, run every suite the branch touches.

## 3. Live-check a hook

1. `bash <repo>/tests/live-hooks.sh` installs the guard from `<repo>` into a
   sandbox and starts real `claude` runs against a mock model. It takes under a
   minute and costs nothing. `SKIPPED` is not a pass.
2. Find the row that exercises the entry and the behaviour you changed, in the
   table under [Live hook check](../../../docs/guard.md#live-hook-check). The same
   event is not enough: `precompact-hold` runs one `Stop` entry and says nothing
   about the `--idle` one, and the `PreToolUse` rows show that the guard is
   called, not that a new rule in it works.
3. Show that the row can fail: break the changed behaviour in a scratch copy of
   the repository and run the check there. `--mutant break=<Event>` breaks every
   entry of the event, so it proves only that the event is called.
4. No row for it: say so in the report.
5. agy: its [live check](../../../docs/guard.md#live-check) covers the command
   guard and the handoff listing only, and its commands install from the main
   checkout. Run `<repo>/scripts/apply-agy-guard.sh` instead, and the main
   checkout's copy afterwards to put the old hooks back. Any other agy hook needs a
   real session that fires its event. For Codex, see
   [Codex](../../../docs/guard.md#codex). Both use the real `HOME`: ask the owner
   before you start one.

Done when each changed entry or behaviour has a live row that passed and was seen
to fail, or a line under "Not verified".

## 4. Wait the real wait once

For a change that acts after a time (the idle save, a timeout, an expiry), a
shortened wait is enough while you develop. Before you call the work done, run it
once at the length it ships with, started by the installed hook in a real session
and not by calling the script yourself, and read what happened. Installing it in
the real `HOME` needs the owner's yes for Claude Code too, and the main checkout's
`scripts/apply-claude-guard.sh` afterwards to put the old hooks back.

Done when that run is over, or its absence is under "Not verified".

## 5. Report

In the pull request's description, or your reply where there is none:

```markdown
- Suites: <name>: <last line>, …
- Live: <row>: ok, and failed with <what was broken>
- Real wait: <length, result> | not needed
- Not verified: <what, and why> | nothing
```
