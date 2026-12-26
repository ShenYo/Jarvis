# Memory: overview and follow-up

> **中文摘要**：agent 記憶機制的總覽與 follow-up 入口：每一層 cover 什麼、2026 年 12 月做了什麼、還有什麼沒做。
> 核心原則是每件事只記在一個地方，放哪裡看它要維持多久。規則本身在 `docs/session-notes.md`，兩邊不一致時以那份為準。
> 試跑到 2027-01-11。期間看到「Signals」表裡的情況，就在 #147 留一行；回顧時照「The review」的步驟做。

This page is the place to start when following up on how agents remember things
here. It describes; the rules are in [Session notes](./session-notes.md), which
wins where the two differ. The full record is the epic,
[#147](https://github.com/ShenYo/Jarvis/issues/147).

## The layers

Each thing is written down once, in the layer that matches how long it stays
true ([Where a note goes](./session-notes.md#where-a-note-goes)).

| Layer | Holds for | Covers | Read by |
| --- | --- | --- | --- |
| Rules: the personal instructions (edit their [sources](../.agents), then run `scripts/build-instructions.sh`), a repository's `AGENTS.md` and docs | Always | What must be followed, and lessons any contributor needs | Every agent |
| [The vault](./session-notes.md#the-vault) | Long-term | Lessons only the owner needs | An agent that is stuck, or about to change what a lesson names |
| Auto memory | Long-term | The owner's preferences | Claude Code only |
| [Handoff](./session-notes.md#handoff-format), one file per task | Until the task ends | A task's current state and next step; its decisions go to the issue or pull request | The next session, in any tool |
| [Session notes](./session-notes.md#the-notes-file), one file per session, trimmed at each save, cleared by `session-notes-wrap-up` or listed 30 days after the last save | This session only | Working state | The same session, after a compaction |

When a task ends, its lessons move up from the session notes, or are dropped
([Promoting lessons](./session-notes.md#promoting-lessons)).

## What was done (December 2026)

| Change | Where |
| --- | --- |
| One question decides where a note goes; the vault; promoting lessons | [#152](https://github.com/ShenYo/Jarvis/pull/152) |
| One handoff file per task, with a status header and a section per day; listed at session start in Claude Code, then agy | [#150](https://github.com/ShenYo/Jarvis/pull/150), [#153](https://github.com/ShenYo/Jarvis/pull/153) |
| The current worktree's handoff marked in that list | [#161](https://github.com/ShenYo/Jarvis/pull/161) |
| The list checked live: Claude Code, then the agy CLI and Antigravity IDE | [#184](https://github.com/ShenYo/Jarvis/pull/184), [#182](https://github.com/ShenYo/Jarvis/pull/182) |
| `pick-up`, one Skill for continuing after an interruption or in a new session | [#193](https://github.com/ShenYo/Jarvis/pull/193) |
| Session notes trimmed by what is still needed, with a soft limit and an expiry; `session-notes`, `session-notes-compact` and `session-notes-wrap-up` | [#253](https://github.com/ShenYo/Jarvis/pull/253) |
| The vault recalled with `project-recap`, and filled with drafts by `session-notes-compact` and `session-notes-wrap-up` | [#261](https://github.com/ShenYo/Jarvis/pull/261) |
| Auto memory cleaned of repeated rules and short-lived state | [#149](https://github.com/ShenYo/Jarvis/issues/149) |
| The epic's own lessons moved into the docs | [#222](https://github.com/ShenYo/Jarvis/pull/222), [#227](https://github.com/ShenYo/Jarvis/pull/227) |

## Not done

- Codex does not list handoffs at session start
  ([#154](https://github.com/ShenYo/Jarvis/issues/154), deferred). Its session
  calls the [`pick-up`](../.agents/skills/pick-up/SKILL.md) Skill instead.
- Only the function has been checked, not whether it helps over time. That is
  what the trial is for.

## The trial, until 2027-01-11

The mechanism stays as it is during the trial, except for what the owner asks
for: on 2026-12-24, the trimming and clearing of session notes. A session that notices one of
these signals adds a one-line comment to
[#147](https://github.com/ShenYo/Jarvis/issues/147), with the date and a link.
The issue is closed; comments still work. The signals come from Phase 5 of the
[plan](https://github.com/ShenYo/Jarvis/issues/147#issuecomment-7487580036).

### Signals

| Signal | Points to |
| --- | --- |
| An agent wrote task state (ids, pull request state) into auto memory | The routing rule is unclear |
| The owner had to tell a session that a handoff exists | The list missed it, or that runtime has none |
| A handoff was listed as `stale` or `oversized` | Handoffs are not being retired or kept short |
| Writing both notes and a handoff felt like busywork | Reconsider merging the two |
| A trim dropped something that was needed later, or notes stayed far above 25 KB | The trim rules in the `session-notes-sync` Skill |
| Auto memory disagreed with a written rule, or Codex or agy missed what only Claude Code remembered | Reconsider shrinking auto memory, or turning it off |
| A lesson from one repository was needed in another | Whether the vault's `general/` lessons are enough |

The plan has one more signal, about the handoff format in a repository outside
this one; read it there.

### The review

1. Count the signals reported in the comments on #147.
2. Check the size of each project's index,
   `~/.claude/projects/*/memory/MEMORY.md`. Claude Code loads only its first
   200 lines or 25 KB, so flag one past about 150 lines or 20 KB.
3. Compare with the "Future optimization points" table in #147, which gives
   each option its pros, cons and the trigger that reopens it.
4. Post a recommendation on #147: keep it as is, adjust the wording, or open an
   issue for one option. The owner decides.
5. Update this page with the outcome.
