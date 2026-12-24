---
name: close-session
description: Before leaving a session for good, hand over what is open, then move its notes to the Trash.
disable-model-invocation: true
---

# Close session

The owner calls this before `/exit`, when they will not come back to this
session. The notes serve only this session, so they go with it, after everything
in them that outlives it has a home. For a restart or a break, the notes stay:
say so and stop.

## 1. Find the notes

The files are `docs/temp/session-notes/<session id>.md` and its backups,
`<session id>.*.bak.md`, under the root that `git rev-parse --show-toplevel`
prints in the directory the session started in. The session id is
`${CLAUDE_SESSION_ID}`. Where that still reads as a placeholder, as in Codex, it
is the shell's `$CODEX_THREAD_ID`. With neither, or with no such file, say so and
go on with step 2, leaving out step 4.

Done when each file is named by its full path, and each name starts with this
session's id.

## 2. Account for what is open

Read the notes in full and check the live state: uncommitted or unpushed work,
running agents and background tasks, open pull requests, State and Open.

Unfinished work gets a handoff in the format of `~/.Jarvis/docs/session-notes.md`,
"Handoff format". It copies what it needs; it never links the notes. List what is
still running: leaving ends or orphans it.

Done when every open item is finished, in a handoff or an issue, or dropped by
the owner.

## 3. Give the rest a home

Each Learned item, each decision recorded "only here" and each standing
instruction that outlasts the session: write it where "Where a note goes" in the
same document says, or propose it where that needs the owner's word.

Done when each has a home that holds it, or the owner dropped it.

## 4. Move the notes to the Trash

Show the owner the files with their sizes, where each thing went, and what would
be lost. Git does not hold these files. Ask, and wait for a yes: calling this
Skill is not that yes.

Then run `trash` on the literal paths, one call, nothing else on the line. Where
there is no `trash` command, hand the owner the `rm` line instead.

Done when the files are gone from `docs/temp/session-notes/`, or the owner kept
them.

## 5. Finish

Tell the owner to run `/exit` now, which only they can. Save no notes after this,
even when a hook asks: a new file would outlive the session.
