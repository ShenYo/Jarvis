---
name: session-notes-wrap-up
description: The last step before leaving a session for good. Hand over what is open, then clear what the session leaves behind, its notes included.
disable-model-invocation: true
---

# Wrap up session

The owner calls this before `/exit`, when they will not come back to this
session. The notes serve only this session, so they go with it, after everything
in them that outlives it has a home. For a restart or a break, the notes stay:
say so and stop.

## 1. Save, then find the notes

Run the [`session-notes-sync`](../session-notes-sync/SKILL.md) Skill first, so the file holds
the conversation up to now. Where it can write no file, take the same items from the
conversation itself in steps 2 and 3; step 4 then has no notes to clear.

The files are `docs/temp/session-notes/<session id>.md` and its backups,
`<session id>.*.bak.md`, under the root that `git rev-parse --show-toplevel`
prints in the directory the session started in. The session id is
`${CLAUDE_SESSION_ID}`. Where that still reads as a placeholder, as in Codex, it
is the shell's `$CODEX_THREAD_ID`.

Done when the notes hold this conversation, or you said why they cannot; and each
file is named by its full path, with a name that starts with this session's id.

## 2. Account for what is open

Read the notes and every backup in full, and check the live state: uncommitted or
unpushed work, running agents and background tasks, open pull requests, State and
Open.

Unfinished work gets a handoff in the format of `~/.Jarvis/docs/session-notes.md`,
"Handoff format". It copies what it needs; it never links the notes. List what is
still running: leaving ends or orphans it.

Done when every open item is finished, in a handoff or an issue, or dropped by
the owner.

## 3. Give the rest a home

Each Learned item, each decision recorded "only here" and each standing
instruction that outlasts the session: write it where "Where a note goes" in the
same document says, or propose it where that needs the owner's word. A settled
lesson, background of a decision, or story that only the owner needs becomes a
draft, as "Vault drafts" in
[`session-notes-compact`](../session-notes-compact/SKILL.md#vault-drafts) says;
list the drafts for the owner to confirm together.

Done when each has a home that holds it, or the owner dropped it.

## 4. Clear what the session leaves behind

Look for what this session made and nothing needs any more:

- its notes and backups, and its own scratch files under `docs/temp/`; never a
  handoff;
- background tasks and terminals it started that have finished. One still running
  is shown with what it is doing, and stopped only when the owner names it;
- worktrees whose pull request merged. Run
  `git -C <worktree> status --short --ignored` and name each file it lists: they go
  with the worktree. One with uncommitted work, a handoff or another session's
  notes stays;
- local branches whose tip is the merged pull request's head
  (`gh pr view <n> --json headRefOid`). Any other holds commits that did not merge,
  and stays.

What another session or a handoff uses, or what you cannot tell, stays and is named.

Show the owner the list with sizes, where each thing of value went, and what would
be lost. Git does not hold the notes. Ask, and wait for a yes: calling this Skill
is not that yes. `~/.Jarvis/docs/git-guideline/safety-boundary.md` says who runs
each removal, worktrees and branches included.

For the notes and scratch files: in Claude Code, run `trash` on the literal paths,
one call, nothing else on the line. In Codex and agy, hand the owner that line.
Where there is no `trash` command, hand them an `rm` line under the warning
**Irreversible**: nothing brings these files back.

Done when each thing on the list is gone, handed to the owner as a command, or
kept by the owner.

## 5. Finish

Tell the owner to run `/exit` now, which only they can. When the notes are gone,
save no notes after this, even when a hook asks: a new file would outlive the
session. If the owner goes on working here instead, the notes start again.
