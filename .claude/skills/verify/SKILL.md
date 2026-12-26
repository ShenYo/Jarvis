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

List what changed: `git -C <repo> diff --name-only HEAD`, plus the commits of the
branch when you are about to call the work done. Take every row that fits. When
only "Anything else" fits, do what it says and stop there.

| Changed | Suites | Live check |
| --- | --- | --- |
| `.agents/claude-guard/*.py`, `guard.json` | each suite in `tests/` that names the file (`grep -l`) | step 3 |
| `scripts/*.sh`, `scripts/*.py`, `sync-personal-skills.sh`, `statusline/` | the same | run the script's `--check`, or the script itself in a sandbox `HOME` |
| `.githooks/` | `githooks` | a commit on your branch runs the hook you changed |
| `.agents/instructions.*.md`, a Skill written here | `build-instructions`, `maintained-skills` | none |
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
2. Find the row that proves the event you changed, in the table under
   [Live hook check](../../../docs/guard.md#live-hook-check). Show that the row
   can fail: `--mutant break=<Event>`, for the events that table's section lists.
3. No row for it, or the hook runs in Codex or agy: say so in the report. For
   agy, follow the [live check](../../../docs/guard.md#live-check); for Codex, see
   [Codex](../../../docs/guard.md#codex). Both use the real `HOME`, so tell the
   owner before you start one.

Done when each changed event has a live row that passed and was seen to fail, or
a line under "Not verified".

## 4. Wait the real wait once

For a change that acts after a time (the idle save, a timeout, an expiry), a
shortened wait is enough while you develop. Before you call the work done, run it
once at the length it ships with, in the background, and read what happened.

Done when that run is over, or its absence is under "Not verified".

## 5. Report

In the pull request's description, or your reply where there is none:

```markdown
- Suites: <name>: <last line>, …
- Live: <row>: ok, and failed with `--mutant …`
- Real wait: <length, result> | not needed
- Not verified: <what, and why> | nothing
```
