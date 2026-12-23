# Dispatch policy

> **中文摘要**：派工的完整規則。三個 role（Commander、Implementer、Worker）、
> brief 三要素、回報格式、每個寫入的 subagent 各用一個 worktree，以及升降級。
> 選 Tier 與模型見 `model-routing.md`。personal instructions 的「Hand work to
> cheaper models」是短版且優先；哪些工作需要獨立驗證由各 repository 自己決定。

The short rule is in the personal instructions, under Base behavior: "Hand
work to cheaper models, and verify it here". It decides when to dispatch;
[`model-routing.md`](./model-routing.md) decides which tier and model each
dispatch gets. This file adds what a dispatch needs beyond them. Where they
disagree, the personal instructions win.

A repository's own rules decide which of its work needs independent
verification. This file decides only how that work is handed out and checked.

## Roles

| Role | Owns | Does not own |
| --- | --- | --- |
| Commander | Task framing, decisions, dependency order, integration, user communication | Bulk execution, or certifying its own work |
| Implementer | Bounded feature, fix, refactor, review or synthesis work | Task-wide policy, or edits that overlap another assignee's |
| Worker | Search, exact mechanical work, focused checks, read-back verification | Ambiguous design decisions, or broad implementation |

The Commander is the main session. The other roles get the tier of the task
they are given, in [`model-routing.md`](./model-routing.md); an Implementer
whose change still needs design is the Commander itself. A tool with no
separate execution facility keeps the role boundaries by using a bounded,
fresh execution context.

Split, parallel or fan-out work goes to these model subagents, whether the
session or the user starts it, even where the vendored `orchestration` Skill
says to use Orca workers. Only naming Orca counts as asking for it: Orca
workers, `/orchestration`, or another agent (Codex from Claude, or Claude from
Codex). A request to parallelize alone does not. A session dispatched as an
Orca worker is not splitting work; it follows that Skill's worker protocol.
The short form of this rule is in the personal instructions.

## The brief

Every dispatch carries all three:

1. **Goal and why**: one to three sentences, with the motivation the assignee
   needs for small decisions nobody anticipated.
2. **Acceptance criteria**: observable statements the assignee must
   demonstrate in its report.
3. **Report format**: maximum length, required structure, and the report
   contract below.

Start from the task-shaped briefs in
[`prompt-templates.md`](./prompt-templates.md).

## Report contract

Paste this into every brief:

- Return conclusions and `file:line` references; omit process narration and
  file dumps.
- When an authorized task needs an artifact over about 30 lines, put it in its
  proper file and return the path; report length never authorizes a write.
- A Claude Code subagent returns the report itself in its final message, at
  any length, never in a file.
- Never commit, push or change GitHub: the Commander does, after checking
  the report.
- End with exactly one of: `DONE`; `BLOCKED:` followed by the exact blocker;
  or `UNVERIFIED:` followed by what could not be checked and why.

Claude Code refuses its subagents a report file ("Subagents should return
findings as text, not write report files"); any other artifact still goes in
its file. Never name a report path in such a brief; when the report must
outlast the session, the Commander saves it.

## Workspace ownership

Every assignee that writes files works in its own Git worktree, on its own
branch, one writer per worktree. A verifier or reviewer that runs tests or
writes mutants is dispatched the same way in its own worktree or a throwaway
copy (such as a `git archive` directory), integrating nothing; a pure reader
needs none. In Claude
Code, dispatch with `isolation: "worktree"`; in Codex and agy, the Commander
creates the worktree and names its path in the brief. Before dispatch, give
each writer its exact editable paths and its read-only context paths inside
that worktree. Parallel writers are allowed only when their editable paths
do not overlap. A worktree starts from a commit, so the Commander commits the
base a writer needs before dispatching it. An assignee that finds it needs a
path outside its own stops and reports `BLOCKED` instead of editing.

An assignee never commits, pushes or writes to GitHub. The Commander checks
the report and the worktree's diff, then brings the change into the working
branch under the repository's Git rules.

An assignee removes no worktree and deletes no branch. The Commander cleans up
after integrating, under the repository's Git rules, or the
[Git safety boundary](../git-guideline/safety-boundary.md) where it has none:
`git worktree remove <path>`, then `git branch -D <branch>`, each after the
boundary's deletion check, which names the ignored files that go with the
worktree (`git -C <path> status --short --ignored`), and allowed by the user in
the permission prompt. A worktree with uncommitted or untracked files, such as a
writer's whose change was copied out, is refused without `--force`: name
`git worktree remove --force <path>` for the user to run, and delete its branch
through the prompt once the worktree is gone. In Codex and agy, which cannot
ask, the user runs them all.

## Escalation and de-escalation

- A subtask comes back wrong or `BLOCKED` once: send it again with the failure
  evidence, to an Implementer if a Worker had it.
- It comes back wrong or `BLOCKED` a second time: the Commander takes it over,
  with the complete trail of attempts, errors and diffs, and re-derives the
  approach rather than retrying it. Two rejected verifications, a
  specification that keeps moving, or a high-risk decision bring the work back
  to the Commander the same way.
- The Commander cannot solve it either: ask the user whether to use the
  [`escalation` tier](./model-routing.md#1-tiers); never dispatch it unasked.
- An assignee runs out of quota mid-task: the Commander writes the
  [handoff](../session-notes.md#notes-and-handoffs) itself, from the brief and
  the worktree's status, diff and new files (`git diff` leaves out untracked
  ones), since the assignee cannot answer. Once that assignee has stopped, the
  next one continues in the same worktree and checks what is there first: name
  its path in the brief, and in Claude Code dispatch without
  `isolation: "worktree"`, which would make a new one.
- Once a hard case yields an exact pattern, hand the repetition back to a
  Worker, on the tier its task gets.

A repository's own rules may add escalation triggers or stop-and-ask
conditions; follow them as well.

## Fresh verification

Work is never certified by the context that produced it. When a repository's
rules require independent verification, dispatch a fresh verifier that did not
write the work. It receives the acceptance criteria and the diff, not the
author's narrative, and it reports actual command output; an applicable check
it did not run is `UNVERIFIED`.
