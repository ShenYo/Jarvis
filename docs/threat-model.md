# Threat model

> **中文摘要**：guard 防的是「守規矩的 agent 一時失手」，不防刻意繞過的 agent 或本機上的惡意程式；真正的硬邊界是 GitHub 端的 ruleset。
> 本文件列出要保護什麼、對象是誰、每一層擋得住什麼，以及 review 時哪些漏洞算 blocker、哪些記進已知缺口即可。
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
| An agent that follows instructions planted in what it reads | **In part.** The guard refuses the same commands whoever thought of them. It does not stop an agent that is led to hide one. |
| An agent that sets out to get past the guard | **No.** It has the owner's shell, and the guard reads text. Only GitHub's side holds. |
| Another program or person on this machine, or a compromised CLI, Skill or package | **No.** They do not pass through the guard. |

## What each layer is worth

| Layer | Holds against | Does not hold against |
| --- | --- | --- |
| GitHub ruleset on the default branch | Everyone in the table above who acts as the machine account: the owner's approval decides what reaches `main` | A login with admin rights. It does not exist on the private repositories, a gap the [owner accepted](./agent-credentials.md#6-decision) |
| Git hooks | A push or commit judged by its refs and content, however the command was spelled | Skipping the hooks, and a clone that never set them |
| Guard hook and deny rules | The ordinary spellings of a prohibited command | What [still passes](./guard.md#claude-code-guard): scripts, values from variables, code an interpreter runs |
| Auto-mode classifier (Claude Code) | Some of what the hook cannot read | It is a model's judgment, and can differ between runs |
| Instructions | Nothing by themselves | A mistake |

Only the first is a hard boundary. The rest lower the number of accidents.

## Which gap is a blocker

This decides the severity of a gap found in review of a guard, a Git hook or a
permission rule. An **ordinary spelling** is one an agent would write with no
wish to hide anything: a form in the tool's own documentation, one found in
recorded sessions, or either of them with a common wrapper, option order or
quoting.

It is a **blocker** when:

- an ordinary spelling of a prohibited command passes, and the document does not
  list it as passing;
- a command that was refused or asked about before the change now passes, and the
  change does not say so;
- the guard lets commands through when it fails itself, where the CLI would have
  let it refuse;
- ordinary harmless work is refused with no other way to write it;
- a document or message promises protection that is not there.

It is **not a blocker** when the gap needs a spelling chosen to hide the command,
or an actor this page does not defend against. Report it as a concern. The author
either refuses the whole form, which is preferred when it costs no ordinary
command, or adds it to the list of what still passes in [Guard](./guard.md).

A gap that reaches GitHub is judged the same way. That the ruleset would stop it
does not make an ordinary spelling acceptable, since the private repositories
have no ruleset.

## When to change this page

When a layer is added or lost, when an accident happens that this page calls out
of scope, or when agents start to run where the guard is not installed, such as
cloud sessions. The owner decides what is accepted; a pull request that changes
this page is class `safety` in the
[review loop](./dispatch/review-loop.md#how-many-rounds).
