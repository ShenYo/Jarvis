# If the owner cannot maintain the repositories

> **中文摘要**：owner 暫時或永久無法維護 Jarvis 與 Friday 時，會停下什麼、第二位維護者需要哪些權限、接手時依序做什麼。
> owner 已決定採用 GitHub successor，並以 fork 為備案（2026-12-23）；人選尚未在帳號設定裡指定，進度在 [#91](https://github.com/ShenYo/Jarvis/issues/91)。
> 沒有人接手時，任何人都可以 fork 繼續用，不需要 owner 的任何帳號或密碼。

**The owner's decision (2026-12-23): a GitHub successor, with a fork as the fallback for everyone else** ([the arrangements](#arrangements-the-owner-can-choose)). The successor is not set yet: the owner names one in the GitHub account settings, and [#91](https://github.com/ShenYo/Jarvis/issues/91) tracks it. Until then only the fork holds. Neither covers a temporary absence: releases and merges wait for the owner. This document names nobody. It covers the two public repositories, ShenYo/Jarvis and [ShenYo/Friday](https://github.com/ShenYo/Friday). A suspended machine account is a different case, with the owner still there: see [Keeping a machine current](./keep-machine-current.md#f-the-machine-account-is-suspended-or-restored).

GitHub's documentation was read on 2026-12-23.

## What stops, and what does not

| | Without the owner |
| --- | --- |
| A machine that has Jarvis installed | Keeps working. Nothing calls home |
| A project that uses Friday | Keeps the release it last synced to. Its builds and tests need nothing from Friday |
| Merging into `main` of either repository | Stops. [`CODEOWNERS`](../.github/CODEOWNERS) names only the owner, the ruleset asks for a code owner's approval, and only an admin can bypass it |
| Releases | Stop: only the owner can authorize a tag, and a release is cut from `main` |
| The agents' machine account | Nobody else can sign in to it, renew its keys or answer GitHub about it |

## What the role needs

A repository owned by a personal account has [two permission levels][levels]: one owner, and collaborators, who can write. A collaborator cannot be given the owner's settings, so write access alone does not make a second maintainer.

| To do this | Needs | A collaborator can |
| --- | --- | --- |
| Review, push a branch, open a pull request | Write | Yes |
| Approve so that the ruleset counts it | Write, and a name in `CODEOWNERS`, which the owner adds beforehand | Yes, once named |
| Merge an approved pull request | Write | Yes, but GitHub lets nobody approve their own, so only what another account opened |
| Push a tag and publish a release ([Releases](./releases.md)) | Write | Yes; the authorization rule names the owner, so the owner has to extend it in writing |
| Change the ruleset, the required checks, auto-merge or collaborators | The repository's owner | No |
| Bring a change to a project that uses Friday | Write in that project, which its own owner gives | Only there |

**Naming a second code owner has a cost.** The [auto-merge check](./git-guideline/safety-boundary.md#arming-auto-merge) accepts several users in `CODEOWNERS`, and then either one's approval lets an agent's pull request merge.

What only the owner holds today:

- the GitHub account that owns both repositories, with their rulesets and settings;
- the sign-in, email and keys of the machine account;
- access to the projects that use Friday, where others own them.

Neither repository's workflows use a secret, so there is none to hand over. Passwords, recovery codes and keys never go into a repository, an issue or a handoff.

## Arrangements the owner can choose

| Arrangement | Covers | Leaves open |
| --- | --- | --- |
| **None: a fork** | Anyone can continue under the [license](../LICENSE), today, with the [fork checklist](./fork-checklist.md) | The original repositories stop. Projects that use Friday have to point at the fork |
| **A GitHub successor** | After the owner's death, the person [can archive the public repositories or transfer them][successor] to their own account or an organization, through GitHub Support, with proof and a waiting period of 7 or 21 days | An absence or an illness. Private repositories |
| **A collaborator who is also a code owner** | Reviewing and merging what another account opened while the owner is away, and releases if the owner allowed them in writing | Their own pull requests, and those of agents running as them: nobody is left to approve these, and only an admin can bypass that. It needs a machine account of theirs that the owner invited beforehand, or one that works from a fork. Settings. A second person whose approval merges agents' work |
| **An organization with two owners** | Everything, settings included | The repositories move to a new address, and links, the machine account's access and the rulesets need checking after the move |

They combine: a successor costs nothing day to day and can sit beside any other.

## Taking over

For whoever takes over, in this order:

1. Settle which arrangement applies. Without one, fork, and follow the [fork checklist](./fork-checklist.md).
2. Check your access: `gh api repos/ShenYo/Jarvis -q .permissions`, and the same for ShenYo/Friday.
3. Read each repository's `AGENTS.md`, [its Git rules](./git.md) and [Releases](./releases.md).
4. Look at what was in flight: open pull requests, then the open issues.
5. Treat the machine account as gone. Its open pull requests stay readable while the account exists. What agents can do then depends on your access:
   - **You own the repository** (a fork, a transfer, an organization): agents can run as you, by the review loop's [rules for that](./dispatch/review-loop.md#when-nothing-can-be-posted-as-the-agent), and you merge by hand.
   - **You are a collaborator:** agents need an account of their own ([how](./agent-identity.md#creating-the-machine-account)), so that you can approve what it opens. Only the owner can invite it. Without that invitation it can still open pull requests from a fork.
6. Tell the projects that use Friday who maintains it now, in an issue on each.

[levels]: https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/permission-levels-for-a-personal-account-repository
[successor]: https://docs.github.com/en/repositories/creating-and-managing-repositories/access-to-repositories#about-successors
