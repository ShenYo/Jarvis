---
name: pick-up
description: "Continue work from where it stopped: read this session's notes or the task's handoff, check what has changed since, and report where things stand before acting. Use when the owner asks to pick up or resume earlier work: after a compaction, a usage limit or a restart, or in a new session that continues a task. Not for a plain 'continue' while the work is still in context."
---

# Pick up

Read, check, report. This Skill writes nothing: no notes, no handoff, no file.
Writing is [`session-notes-sync`](../session-notes-sync/SKILL.md) and the handoff format
in `~/.Jarvis/docs/session-notes.md`: open it at that path. It works the same
in Claude Code, Codex and agy; no hook is assumed.

## 1. Find the record

Read: "The notes file", "Handoff format", "This worktree's handoff".

The notes file is `docs/temp/session-notes/${CLAUDE_SESSION_ID}.md`, under the
root `git rev-parse --show-toplevel` prints in the directory the session started
in. Where the id still reads as a placeholder, it is the shell's
`$CODEX_THREAD_ID`; with neither, as in agy, this session has no notes file.

Take the first row that fits:

| Here | Record |
| --- | --- |
| This session's notes file exists, and the owner named no other task | Read all of it. |
| There are handoffs, listed as "Picking up" in "Handoff format" says | When the owner named a task, read the newest section of its handoff; if it has none, say so and ask. Otherwise read that of the one that names this worktree. When none does, or several do, ask which, and wait. |
| Neither fits | Say so, and ask the owner what to continue. |

Done when you have read a record, or the owner has been asked.

## 2. Check what it names

A record is a claim made earlier. Check each thing it says is still open or in
progress against the source, with `git`, `gh` and the process list; leave out
what it lists as done:

- pull requests and issues: state, checks, new comments;
- branches and worktrees: they exist, their head, whether they are clean;
- agents and background tasks it lists: still running, finished, or gone;
- Claude Code only: the 5-hour figure in `/tmp/claude/statusline-usage-cache.json`
  (`five_hour.utilization`, percent used), when the file is there and
  `five_hour.resets_at` (epoch seconds) has not passed.

Done when every PR, issue, branch, worktree and task the record says is open
has a state read just now, or is marked unchecked with the reason.

## 3. Report, then act

Say, in this order: where the work stands; what changed since the record was
written; the next step; what is waiting on the owner.

Where the record lists work on hold or a decision for the owner, stop after the
report and wait. Otherwise take the next step, and start no long work while the
5-hour figure is 90 or more.

Done when the report is given, and the owner has answered if the record
awaited them.
