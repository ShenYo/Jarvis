---
name: session-notes-compact
description: Settle a milestone, then save and trim this session's notes, ready for /compact.
disable-model-invocation: true
---

# Compact session notes

The owner calls this when a piece of work is done but the session goes on. The
plain save is the [`session-notes-sync`](../session-notes-sync/SKILL.md) Skill; this one
first moves out what the finished work no longer needs.

## 1. Settle the milestone

Note the size of the notes file. Then, for each item in it that the finished work
covers:

- a decision recorded "only here" that others need: write it to its issue or
  pull request;
- a project's history, the story behind a decision, or a lesson of the owner's:
  write it as a draft, as "Vault drafts" below says;
- a lesson any contributor needs: propose its home, as "Promoting lessons" in
  `~/.Jarvis/docs/session-notes.md` says. It stays in the notes until it is there;
- an open item that is done: check the source (`gh`, `git`), then move it to Done.

Done when everything finished about that work is in Done. What still waits on
someone, such as a merge or a proposal, stays in Open.

### Vault drafts

Where the vault the personal instructions name does not exist, propose instead,
as "Promoting lessons" says. Otherwise first read "The vault" in
`~/.Jarvis/docs/session-notes.md`: what goes where, the language, statuses and
secrets. Then, for each file:

1. **Before editing**, run `git -C <vault> status --short -- <file>`. If it is not
   clean, someone else is at work there: hand the owner the entry instead.
2. **Write** from the vault's `templates/`, or an existing note of that kind.
   Revise an entry that already covers the point; a confirmed one whose meaning
   you change becomes a draft again.
3. **Commit** only your files: `git -C <vault> add <files>`, read
   `git -C <vault> diff --cached -- <files>` for secrets and for changes that are
   not yours, then `git -C <vault> commit -m <message> -- <files>`. Never push.
4. **If you find either, or the commit is refused**, unstage with
   `git -C <vault> restore --staged -- <files>`, take only your own text back out
   with an edit, and hand the owner the entry, without the secret. Name a new
   file this leaves empty.

A committed draft counts as written in its home.

## 2. Save and trim

Run the [`session-notes-sync`](../session-notes-sync/SKILL.md) Skill. Its trim rules and
its soft limit are the only ones.

## 3. Report

Say the size before and after, what was dropped or moved and where to, and the
proposals waiting for the owner. Name anything still running or half-done: a
compaction costs more there. List the vault drafts, for the owner to confirm
together. Then suggest `/compact`, which only the owner can run.
