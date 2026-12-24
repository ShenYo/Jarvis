---
name: session-notes
description: Show where this session stands and the files that belong to it, from its notes and the conversation. Changes nothing.
disable-model-invocation: true
---

# Show session notes

The owner wants to see at a glance where this session stands. Read and show:
write no file, start no work. To check every item against its source and then
carry on, there is [`pick-up`](../pick-up/SKILL.md); to save, there is
[`session-notes-sync`](../session-notes-sync/SKILL.md).

## 1. Read

The file is `docs/temp/session-notes/<session id>.md`, its backups are
`<session id>.*.bak.md` beside it, and handoffs are in `docs/temp/handoff/`, under the root that
`git rev-parse --show-toplevel` prints in the directory the session started in.
The session id is `${CLAUDE_SESSION_ID}`. Where that still reads as a placeholder,
as in Codex, it is the shell's `$CODEX_THREAD_ID`. With no such file, use the
conversation alone and say so.

What happened in the conversation after the last save wins over the notes.

## 2. Show

In the owner's language, short enough for one screen, in this order, leaving out
what is empty:

1. **Goal**, in one line.
2. **Waiting on you**: each decision or action, with its link and what to do.
3. **In progress**: a table of the work, where it stands, and the next step.
4. **Next**, in the agreed order.
5. **Done lately**: a few lines.
6. **Files**: the notes and their backups, then the handoffs, issues, pull requests
   and documents the open work uses, each with its path or link.
7. When the notes were last saved, and that states of pull requests, checks and
   agents are as of then unless seen since.

Name each thing by what it does, not only by its number. Show the file itself only
when asked, and give its path.

Done when every row of State and every Open item is shown, or counted in one line
such as "6 more, none urgent".
