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
- a lesson: propose its home, as "Promoting lessons" in
  `~/.Jarvis/docs/session-notes.md` says. It stays in the notes until it is there;
- a settled lesson, background of a decision, or story that only the owner needs:
  write it as a draft, as "Vault drafts" below says;
- an open item that is done: check the source (`gh`, `git`), then move it to Done.

Done when everything finished about that work is in Done. What still waits on
someone, such as a merge or a proposal, stays in Open.

### Vault drafts

Where the vault the personal instructions name does not exist, skip this and
propose as above. What any contributor needs goes to the repository's docs, not
the vault.

- **Where.** `projects/<owner>/<repo>/`, from the GitHub `origin` remote:
  `lessons.md`, `decisions/<topic>.md` or `stories/<topic>.md`; `general/lessons.md`
  for what holds everywhere. With no GitHub remote, propose instead.
- **Format.** The vault's `templates/`; for a kind with no template, an existing
  note of that kind. A new file has `status: draft` in its properties; an entry
  added to a file carries `- **Status:** draft`. Revise an entry that already
  covers the point. Write in the language the personal instructions give for
  the vault, in your own words, with no secrets.
- **Commit** in the vault, naming only your files:
  `git -C <vault> add <files>`, then `git -C <vault> commit -m <message> -- <files>`.
  Never push. Where a file holds a change that is not yours, or the write or
  commit is refused, hand the owner the entry instead.

A committed draft counts as written in its home.

## 2. Save and trim

Run the [`session-notes-sync`](../session-notes-sync/SKILL.md) Skill. Its trim rules and
its soft limit are the only ones.

## 3. Report

Say the size before and after, what was dropped or moved and where to, and the
proposals waiting for the owner. Name anything still running or half-done: a
compaction costs more there. List the vault drafts, for the owner to confirm
together. Then suggest `/compact`, which only the owner can run.
