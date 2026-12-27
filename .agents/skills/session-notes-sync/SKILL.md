---
name: session-notes-sync
description: Save this session's working state to its notes file in the project's docs/temp, revising the same file each run, so a compaction keeps what matters. Use when the session-notes hook reports a large context and the work is at a boundary, or when the user is about to compact or step away.
---

# Sync session notes

Compaction keeps a summary and drops the rest. This skill writes what the
summary would lose into one notes file per session, which outlives every
compaction. Each run revises that file to the current state; it never starts a
second one.

## 1. Find the file

The file is `docs/temp/session-notes/<session id>.md`, under the root that
`git rev-parse --show-toplevel` prints in the directory the session started in.
The session id is `${CLAUDE_SESSION_ID}`. Where that still reads as a
placeholder, as in Codex, it is the shell's `$CODEX_THREAD_ID`. If neither gives
an id, write nothing and tell the user.

Run `git check-ignore -q <path>` from that root. If the path is not ignored, or
the session is not in a repository, write nothing and tell the user: whether
`docs/temp/` is ignored is the repository's decision.

Done when you have the path and Git ignores it.

## 2. Read what is there

If the file exists, read all of it. You are revising it, not appending to it.

## 3. Write the current state

```markdown
# Session notes: <topic in a few words>

> **中文摘要**：<two to four lines: what this session is doing and where it stands>

Updated <date and time>, session `<session id>`.

## Goal
## Standing instructions
## Decisions
## State
## Open
## Learned
## Done
```

| Section | Holds |
| --- | --- |
| Goal | What the user is after, and the current intent, in their words where the wording matters. |
| Standing instructions | Rules the user gave in this session that no file records, verbatim. A rule a file records gets a link instead. |
| Decisions | Each decision, why, and where it is recorded (issue, PR, document), or "only here". |
| State | Branches and worktrees, open pull requests, running agents and background tasks, what is mid-flight, and the exact next step. |
| Open | Pending work and questions waiting on the user, each with its owner. |
| Learned | What would be expensive to find again: gotchas, approaches that failed and why, facts verified, with the command that verified them. Promoted in step 4. |
| Done | One line per finished item, with its date and link. |

How to revise:

- Link issues, pull requests, commits and documents rather than copying them.
  The notes carry what lives nowhere else.
- State and Open describe now. Rewrite them, and move what finished to Done.
- When the vault the personal instructions name exists and has a `RULES.md`, and
  this work has a story there or is large enough for one, State has the line
  `Story: <path>, up to <date and time>`. The time is the one up to which the
  story lacks nothing. Where the line is missing, add it in this save, or
  `Story: none yet`.
- Leave out secrets and tokens.

Trim at every run, by what is still needed; only Done goes by age. One rule comes
before the list: a decision, a failed attempt or a mistake that the story does not
hold yet stays, with its reason, even when it is linked, finished or proved wrong.
With `Story: none yet`, that is all of them.

- Done: drop what finished more than 7 days ago.
- Decisions: one that an issue, pull request or document records becomes one
  line with its link, or goes once nothing ahead depends on it. One recorded
  "only here" stays until it stops holding.
- Learned: drop a lesson once it is written in its home (merged, or
  committed in the vault), or proved wrong. One only proposed stays.
- Standing instructions and Open items stay until they stop holding or are done.

About 25 KB is a soft limit: above it, trim harder, but keep what matters.
Git does not hold this file, so before a trim that drops much, copy it to
`docs/temp/session-notes/<session id>.<date and time>.bak.md`, after the same
`git check-ignore -q` on that path.

Done when everything in progress in the conversation is in State or Open with
its next step, every decision still needed or recorded only here is in
Decisions, the trim has run, and nothing in State or Open has finished.

## 4. Hand over

If a held automatic compaction asked for these notes, carry on with the work: it
runs by itself. Otherwise tell the user the path and, unless auto-compact is on,
suggest they run `/compact` now: only they can.

With a `Story:` line in State, bring the story up to date from these notes, or
start it: what was decided, what failed, what turned out wrong, and why. Write as
"Vault drafts" in
[`session-notes-compact`](../session-notes-compact/SKILL.md#vault-drafts) says, then
set the line to the story's path and the present time, once the commit there is
made. When this save was asked
for because the session is idle, a compaction is held or a usage limit is near,
leave the vault alone, and the line as it is: the next save goes on from there.

Then look for expired notes, from the same root:
`find docs/temp/session-notes -name '*.md' -mtime +29`. A file not saved for 30
days has expired: list it to the user, who decides. Never delete one yourself.

Before the session's task ends, or when you write a handoff, propose a home
for each "Learned" item, or drop it, and note which:
[`~/.Jarvis/docs/session-notes.md`](../../../docs/session-notes.md#promoting-lessons).

After a compaction, when you need a detail the summary lacks, read this file
before looking for it anywhere else.
