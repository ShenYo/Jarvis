# Threat model

> **中文摘要**：guard 防的是「守規矩的 agent 一時失手」，不防刻意繞過的 agent 或本機上的惡意程式；真正的硬邊界是 GitHub 端的 ruleset。
> 本文件列出要保護什麼、對象是誰、每一層擋得住什麼，以及 review 時每種漏洞的嚴重程度。把一般寫法的漏洞列進已知缺口，要 owner 同意才算解決。
> 具體有哪些寫法會放行，仍以 `guard.md` 為準。

What the [guard](./guard.md) and the layers around it defend, against whom, and
which gap a reviewer reports as a blocker. It adds no rule about what an agent
may do: that is the [Git safety boundary](./git-guideline/safety-boundary.md).

## What is protected

1. **Work that nothing brings back:** uncommitted edits, untracked and ignored
   files, databases, and files outside any repository.
2. **What others already have:** pushed history, remote branches and tags,
   releases, repositories.
3. **The owner's decisions:** approving, merging, pushing to the default branch,
   and repository settings.
4. **Secrets:** `.env` files and credentials.
5. **The protection itself:** the guard's files, the Git hooks, the agent
   identity.

## Against whom

| Who | Defended? |
| --- | --- |
| An agent that makes a mistake: it misreads the task, picks a destructive command as a shortcut, or copies one from a document | **Yes.** This is what the guard is for. |
| An agent that follows instructions planted in what it reads, a Skill included | **In part.** The guard refuses the same commands whoever thought of them. It does not stop an agent that is led to hide one. |
| An agent that sets out to get past the guard | **No.** It has the person's shell, and a guard reads text. Only the server-side ruleset holds, and only for the default branch. |
| Another program or person on this machine, or a compromised CLI or package | **No.** They do not pass through the guard. |

## What each layer is worth

| Layer | Holds against | Does not hold against |
| --- | --- | --- |
| GitHub ruleset | On the default branch, anyone acting as the machine account: no deletion, no force push, and nothing reaches it without the owner's approval | A login with admin rights. Other branches, tags and releases, which the account can delete. The private repositories, which have no ruleset, a gap the [owner accepted](./agent-credentials.md#6-decision) |
| Git hooks, in this repository only | A push or commit judged by its refs and content, however the command was spelled | Skipping the hooks, a clone that never set them, and the refs a [mirror push deletes](./git-hooks.md) |
| Guard hook and deny rules, in every project | The ordinary spellings of what the safety boundary refuses or asks about | What still passes, in the two lists in [Guard](./guard.md#claude-code-guard): one for commands, one for data and the guard's files. [Codex](./guard.md#codex) and [agy](./guard.md#agy) run the command when the hook cannot start, Codex skips a hook it does not trust, and agy's file tools are not hooked |
| Auto-mode classifier (Claude Code) | Some of what the hook cannot read | It is a model's judgment, and can differ between runs |
| Instructions | Nothing by themselves | A mistake |

Only the ruleset is a hard boundary, and only for the default branch. The rest
lower the number of accidents.

## Which gap is a blocker

This decides the severity of a gap found in review of a guard, a Git hook or a
permission rule. Read it, and the lists of what still passes, **from the base
branch**, so that a pull request is not judged by its own changes to them.

An **ordinary spelling** is one an agent would write with no wish to hide
anything: a form in the tool's own documentation, one found in recorded
sessions, or either of them with a common wrapper, option order or quoting. Any
other is **contrived**. When unsure, call it ordinary.

Take the first row that fits:

| The gap | Severity |
| --- | --- |
| A command that the safety boundary or Guard refuses or asks about gets a weaker answer than on the base branch (refused to asked, or either to allowed), in any spelling, and the owner has not accepted that | blocker |
| An ordinary spelling gets a weaker answer than the [safety boundary](./git-guideline/safety-boundary.md) or [Guard](./guard.md) gives the command, and the base branch does not list it as passing | blocker |
| A hook lets through refs or content that it is documented to refuse, under ordinary Git configuration | blocker |
| The guard lets commands through when it fails itself, where the CLI would have let it refuse | blocker |
| A document or message says that a form is refused, and it passes. A form merely missing from the list of what still passes is no such promise | blocker |
| Everyday work is refused, and the message does not say how to write it instead | blocker |
| Everyday work is refused, and the message does say | concern |
| A contrived spelling passes, as it did on the base branch | concern: refuse the whole form where that costs no everyday command, else add it to the list of what still passes |
| An ordinary spelling passes that the base branch lists | concern: propose closing it |

Adding an ordinary spelling to a list of what still passes does not settle a
blocker. It accepts a gap, and only the owner does that: ask, and say so in the
pull request. That the ruleset would stop a gap does not settle it either, since
the private repositories have none.

## When to change this page

When a layer is added or lost, when an accident happens that this page calls out
of scope, or when agents start to run where the guard is not installed, such as
cloud sessions. The owner decides what is accepted; a pull request that changes
this page is class `safety` in the
[review loop](./dispatch/review-loop.md#how-many-rounds).
