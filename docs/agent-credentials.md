# Agent credentials on GitHub

> **中文摘要**：agent 應該用哪一種 GitHub 憑證：machine account、GitHub App、fine-grained token、短效 token 的比較與決定。
> owner 2026-12-23 決定：維持 machine account；GitHub App 發的短效 token 列為後續方向（#233），出現觸發條件時提前處理。
> 換憑證擋不住本機上的惡意 process；真正的硬邊界是 GitHub 端的 ruleset。

**Decided by the owner on 2026-12-23** ([#93](https://github.com/ShenYo/Jarvis/issues/93)): keep the machine account. The successor to consider is a short-lived GitHub App user token, tracked in [#233](https://github.com/ShenYo/Jarvis/issues/233). The [decision](#6-decision) has the reasons, the conditions and what would reopen it. How the machine account is set up is in [Agent identity](./agent-identity.md).

GitHub's documentation was read on 2026-12-23. `UNVERIFIED` marks what it does not confirm. "Inference" marks a conclusion drawn from documented facts that no page states outright. No App, token or key was created for this comparison.

## 1. The situation

Coding agents (Claude Code, Codex, agy) act on GitHub as one **machine account**, a second GitHub user that belongs to the owner. This makes the agent the author of its pull requests, so the owner can review them: [an author cannot approve their own pull request][approve].

- **Reach.** The account has Write on every repository it was invited to. Today that is public and private repositories, under more than one owner.
- **Credentials.** Each runtime on each machine has its own SSH key for Git. The `gh` login is shared by the runtimes on a machine.
- **Server-side rule.** On the public repositories a ruleset requires the code owner's approval, dismisses it on a new push, and requires approval of the last push. The agent may only arm auto-merge. The agent's account is not on the bypass list.
- **No such rule on the private repositories.** They are on a free plan, and [rulesets on private repositories need a paid plan][rulesets].
- **What went wrong.** GitHub suspended the account once. API calls answered 403, its pull requests answered 404, and the review loop stopped until GitHub restored it.

So there are two separate problems: the credential is **too broad**, and it is a **single point of failure**. No option solves both cheaply.

## 2. The options

| | Option | In one line |
| --- | --- | --- |
| **A** | Machine account (today) | A second user with Write; SSH keys and a `gh` login that do not expire on a schedule |
| **B** | GitHub App, acting as itself | A bot (`<app>[bot]`) installed on chosen repositories; a private key mints 1-hour tokens |
| **C** | Fine-grained personal access token | A token of one user, limited to chosen repositories and permissions |
| **D1** | Per-session token from the App | B, with each token narrowed to one repository and fewer permissions |
| **D2** | App user token, authorized by the machine account | The machine account still acts, but through an App that limits it; the token lasts 8 hours |

D is the "short-lived token" option. GitHub offers two mechanisms for it, and they behave differently enough to compare separately.

## 3. Comparison

### 3.1 Permissions and reach

| | Can be limited to | Cannot be limited |
| --- | --- | --- |
| **A** | Which repositories the account is invited to | On a personal repository a collaborator [always gets read and write][machine-users]. That includes [merging, reviews that count, releases, and arming auto-merge][collab] |
| **B** | [Chosen repositories][install] and [each permission][app-perms] | Push and merge go together: the [merge endpoint needs the same `Contents: write`][app-endpoints] as a push |
| **C** | One resource owner, chosen repositories, each permission | **Does not reach these repositories**; see 3.2 |
| **D1** | As B, and per token: [a subset of repositories and permissions][iat] | As B |
| **D2** | [Only what both the App and the user may do, on repositories both can reach][uat]. That this covers a repository where the user is only a collaborator is an inference. The device-flow sign-in can also [limit the token to one repository][uat]; whether a refresh keeps that limit: `UNVERIFIED` | As B |

What narrowing gains in practice:

- An agent needs `Contents`, `Pull requests` and `Issues` write. That already allows pushing and merging, so **no credential replaces the ruleset** on `main`.
- One useful cut is `Workflows`. An App without it [should not be able to edit `.github/workflows`][app-git], so an agent could not weaken CI. It would also block legitimate CI work.
- On the private repositories without a ruleset, every option that can push a branch can also push `main` (inference). Today only the local guard stands there.

### 3.2 Why a fine-grained token does not work here

- GitHub lists as unsupported: ["contribute to repositories where the user is an outside or repository collaborator"][pat-limits]. That is exactly the machine account's position on the personal repositories.
- Each token is also [limited to resources owned by a single user or organization][pat], so several owners would mean several tokens.
- The **owner** could issue one from their own account. The [token acts on behalf of its user][pat], so the agent's pull requests would be the owner's, and the owner could no longer approve them. The owner's admin bypass would also be in play (inference). This defeats the purpose.
- A classic token does reach collaborator repositories but cannot be limited per repository, so it is no improvement on A.

GitHub says these gaps "will be solved over time", so C is worth rechecking later.

### 3.3 Pull requests, approval, auto-merge, bypass

| | Open a PR | Approve a PR | Arm auto-merge | Be a bypass actor |
| --- | --- | --- | --- | --- |
| **A** | Yes | Not its own. On others' PRs, [its review counts][collab] | [Yes][collab]; in use today | Yes, by [role or by user][rules-api]. Must stay off the list |
| **B, D1** | [Yes][app-endpoints], as the bot | The [review endpoint accepts App tokens][app-endpoints]. Whether the approval counts toward a required review: `UNVERIFIED` | `UNVERIFIED` (below) | [Yes, Apps are eligible][bypass]. Must stay off the list |
| **C** | Not on these repositories | Same | Same | An actor is a user or role, not a token (inference) |
| **D2** | [Yes][app-endpoints], as the machine account | As A (inference) | `UNVERIFIED` (below) | As A; whether an App's own bypass would apply to a user token: `UNVERIFIED` |

- **The gate holds in every option.** The ruleset requires the *code owner's* approval, and [code owners are users or teams][codeowners], named in CODEOWNERS as `* @ShenYo`. A bot's approval would not satisfy that rule, whatever it counts for otherwise (inference).
- **Arming auto-merge from an App.** The documentation says [people with write permission][automerge] may do it, and the [GraphQL mutation][gql] states neither a permission nor whether App tokens are accepted. Test this before choosing B or D.
- **An extra approval for Apps?** The ruleset's "unattributed changes" option is documented for [Copilot pull requests][unattributed] only. That it ignores other Apps is an inference.

### 3.4 Commit attribution and signing

| | Who the activity belongs to | Signing |
| --- | --- | --- |
| **A** | The machine account; commits link through its email | [An SSH key can also be added as a signing key][sig]. Not set up today |
| **B, D1** | API activity is [attributed to the App][app-auth]. Pushed commits show whatever author Git was given; the bot is linked by the address `<bot user id>+<app>[bot]@users.noreply.github.com` ([GitHub's own action][create-token], not the docs site) | GitHub [verifies bot commits][bot-sig] only when made through the API as the App with no custom author. An ordinary `git commit` and push does not qualify |
| **D2** | The machine account, with [the App's badge][uat-attr]. Commit email unchanged | As A |

Under B, the three runtimes' separate author names could remain on commits, but not together with GitHub's bot verification. The ruleset does not require signed commits, so signing does not decide this.

### 3.5 Creating, revoking, suspension, recovery

| | Who creates and revokes | If suspended | Recovery |
| --- | --- | --- | --- |
| **A** | The owner, signed in as the account. One key can be revoked alone | Everything the agent does stops, on every repository and machine (observed) | [Appeal form][appeal]; GitHub staff decide, no time given. A free spare is not available: [one free machine account per person][tos] |
| **B, D1** | The App's owner registers it and makes keys ([up to 25, no expiry][app-keys]). Each repository owner installs or uninstalls it | *By a person*: that installation [loses access][app-suspend] and the others continue. *By GitHub*: effect on the App, or on an App whose owner account is suspended: `UNVERIFIED` | A person's suspension is lifted by [the same side that made it][app-suspend] |
| **C** | The token's user; an organization [may require approval][pat] | Tied to its user, so it stops with the account (inference) | As its user |
| **D2** | App as in B. The machine account authorizes it, and [revoking the authorization revokes its tokens][expiry] | Stops with the machine account **or** the installation (inference) | As A, plus as B |

- B is the only option that could keep working while the machine account is suspended, provided the App belongs to the *owner's* account. That independence is an inference: installation tokens are [decoupled from any GitHub user][machine-users].
- It moves the risk rather than removing it. GitHub may [suspend any access at any time][tos], and an App owned by the personal account ties agent behaviour to that account.

### 3.6 Setup and upkeep

| | Once | Per machine | Ongoing | What only the owner can do |
| --- | --- | --- | --- | --- |
| **A** | Done | One SSH key per runtime, one `gh` login; scripted today | None on a schedule | Invite the account, accept, add keys |
| **B, D1** | Register the App and install it for each repository owner | A private key, plus a **token broker** that does not exist yet | A new token [every hour][iat]; manual key rotation | Register, download keys, ask the other owners to install |
| **C** | n/a | One token per resource owner | Renewal at expiry | Issue every token |
| **D2** | As B | A [device-flow sign-in][uat], plus a broker that refreshes | Refresh every 8 hours; sign in again after [6 months unused][refresh] | As B, plus one sign-in per machine |

- **The App must be public**, for two reasons. Public means anyone may install or authorize it, not that anyone gets its credentials.
  - *To be installed (B, D1, D2).* A [private App installs only on the account that owns it][app-vis], and the repositories have more than one owner. For B and D1 the alternative is one private App per owner.
  - *To be authorized (D2).* The machine account must authorize an App that it does not own. A private App of an organization [can be authorized only by its members][app-vis]; that one of a personal account refuses other users too is an inference. So D2 needs a public App even with a single repository owner.
- **B puts a stronger secret on each laptop.** The private key [reaches every account the App is installed on][app-best] and never expires, so the 1-hour token limits a leaked *token*, not a leaked *key*. For software on a user's device GitHub says plainly: ["You should not generate installation access tokens"][app-best]; use user access tokens. That is D2.
- **D2 needs no private key or client secret on the machine**: [a device-flow refresh does not require the secret][refresh]. But a refresh invalidates the previous token at once, so parallel sessions need one locked broker per machine. GitHub also documents a limit of [ten tokens per user, application and scope][expiry], under a heading about OAuth apps; whether it applies here is `UNVERIFIED`.
- **Adopters.** A costs an adopter a second account. B and D2 cost an App registration and a broker, which is more to set up and explain.

## 4. What each option changes in Jarvis

| | The guard (`bash-guard.py`) | `apply-agent-identity.sh` |
| --- | --- | --- |
| **A** | Nothing | Nothing |
| **B, D1** | Large. See below | Large: new config keys (App id, installation ids, key path); a broker; checks 2 to 5 rewritten |
| **C** | As B for token handling | Moderate: a token per owner instead of a key; expiry warnings |
| **D2** | Moderate: token handling as B, but the identity checks still hold | Moderate: the login, email and repository checks stay; SSH checks become token and HTTPS checks; adds a broker |

**In the guard**, for B, C and D:

- It refuses GitHub writes when `GH_TOKEN` or a similar variable is set, because today that means another account's credential. Tokens would have to arrive another way, such as a wrapper around `gh`, or the rule would need to recognise the broker's token. Keeping the refusal and using a wrapper is the safer choice.
- It refuses command-level overrides of `credential.*`, `url.*` and `http.*`, and compares the environment with the applied record. The rules stay; the recorded values change.
- The auto-merge check asks GitHub whether "the agent's login" can bypass the ruleset (`current_user_can_bypass`). What that returns for an App token is `UNVERIFIED`. The guard must keep refusing on any answer but `never`.

**In the identity script**, for B, C and D:

- Today it forces Git onto SSH and empties the credential helper, so that nothing falls back to the owner's keychain. App tokens work for [HTTP-based Git][app-auth], so this reverses: force HTTPS, with exactly one helper, the broker. It must be done three times, since Claude Code, Codex and agy each receive their environment differently.
- For B, `ssh -T` ("Hi login!") and `gh api user` stop being usable identity checks. [`GET /user` is not on the list of endpoints for installation tokens][iat-endpoints].
- For D2, the machine account's old SSH keys and broad `gh` login must be **removed** from the machine and the account. If they stay, the narrow token adds nothing.

## 5. The ceiling

**No option here makes the boundary hard against a hostile local process.**

The agent, the local hooks and the credential all live under the same user on the same machine. An agent that can edit its own configuration can remove the hook. An agent that can read files or start programs can use any other credential on that machine, including the owner's own `gh` login or SSH key. Narrowing the agent's token does nothing about that, and a broker the agent can call will hand it tokens.

Least-privilege tokens limit the damage from mistakes and from a leaked token. Server-side rules hold whatever the machine does, as long as the agent does not hold the owner's credential. Those two are the most this design can add. The 2026-11-13 review put the ceiling for the hard security boundary at about 8 of 10, from 4 at the time. Going further needs a separate operating-system user or machine for agents, which is outside this comparison.

## 6. Decision

The owner decided four points on 2026-12-23 ([record](https://github.com/ShenYo/Jarvis/issues/93#issuecomment-7983353572)):

- **Keep the machine account (A).** The successor to consider is D2.
- **Follow the GitHub App in [#233](https://github.com/ShenYo/Jarvis/issues/233)**, after the planned enhancement work, or sooner on one of its triggers. It is not tested now.
- **Agents may keep changing CI workflow files.** On the public repositories the owner's approval covers those changes.
- **The private repositories stay without a ruleset**, and the gap is accepted. There, nothing on GitHub's side keeps an agent from pushing to `main`; only the local guard does.

The rest of this section is the comparison's reasoning and advice behind that. It also advises against B and C as the agent's everyday identity.

Why:

1. **The strongest control is already in place and does not depend on the credential.** On the public repositories the owner's approval is enforced by GitHub for all five variants.
2. **The gain is small for this owner.** With a handful of repositories, all used by the agent, per-repository scoping removes little. Push and merge cannot be separated in any option.
3. **The cost is real.** A broker, HTTPS in three runtimes, guard changes and installs by the other owners, all kept working by one person. A broker that fails stops every agent write.
4. **When narrowing is worth it, D2 fits better than B.** It keeps the author, the email, the review flow and most checks, and leaves no permanent App key on a laptop.
5. **Suspension needs a procedure first.** The degraded mode planned in [#91](https://github.com/ShenYo/Jarvis/issues/91) works for any credential. D2 does not help with suspension, and B's help is unverified.

Recommended conditions for keeping A:

- The account stays at Write, on no bypass list, and only on repositories the agent uses.
- The ruleset stays active on every repository that can have one.
- #91's degraded mode is written, so a suspension slows work instead of stopping it.
- Keys of retired machines and runtimes are removed from the account.

What would reopen the choice before then, as #233 lists it:

| Trigger | Then consider |
| --- | --- |
| A key or the `gh` login leaks, or an agent acts on a repository it had no task in | D2 |
| The account needs access to a repository where Write is too much | D2, or B if the bot should be a separate actor |
| The account is suspended a second time | Reconsider B, owned by the owner's account, as a fallback identity |
| The reviewer agent should be able to request changes formally, which it cannot do today because it shares the author's account ([#58](https://github.com/ShenYo/Jarvis/issues/58)) | B, for the reviewer only |
| A second adopter wants an agent identity but cannot have a machine account | B or D2, designed for them |
| GitHub lifts the collaborator limit on fine-grained tokens | Recheck C; it needs no App |

## 7. Follow-up work

| Work | Waits for | Dimension it raises |
| --- | --- | --- |
| Degraded mode while the account is suspended ([#91](https://github.com/ShenYo/Jarvis/issues/91)) | Nothing | Single point of failure and recovery |
| Review the account: its repositories, its keys, and any key of a retired machine | The owner, signed in as the account | Hard security boundary |
| Test an App on a throwaway repository, then decide on D2 ([#233](https://github.com/ShenYo/Jarvis/issues/233)) | The planned enhancement work, or a trigger | Verification and evidence |
| Token broker, and D2 in the identity script and the guard | That test, and the owner's yes | Hard security boundary |
| Fallback App owned by the owner's account, used only while the machine account is suspended | #91, the test, and a second suspension | Single point of failure and recovery |

## 8. Not verified

- Whether an App token (B, D1 or D2) can arm auto-merge.
- Whether a personal account's private App refuses to be authorized by another user, and whether refreshing a D2 token keeps its limit to one repository.
- D2 end to end on a repository where the machine account is only a collaborator. The documented rule implies it works.
- Whether an App's approval counts toward a required review that does not ask for a code owner.
- What GitHub does to an App, or to an App owned by a suspended account, when it acts against abuse.
- What `current_user_can_bypass` returns for an App token, and whether an App's bypass applies to its user tokens.
- How the whole `gh` command set behaves with App tokens.
- Why the machine account was suspended. The records read for this comparison do not say, so no option can be claimed to avoid a repeat.

[approve]: https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/reviewing-changes-in-pull-requests/approving-a-pull-request-with-required-reviews
[rulesets]: https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets
[machine-users]: https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys
[collab]: https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/permission-levels-for-a-personal-account-repository
[install]: https://docs.github.com/en/apps/using-github-apps/installing-a-github-app-from-a-third-party
[app-perms]: https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app
[app-git]: https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app#choosing-permissions-for-git-access
[app-endpoints]: https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps
[iat]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app
[iat-endpoints]: https://docs.github.com/en/rest/authentication/endpoints-available-for-github-app-installation-access-tokens
[uat]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
[uat-attr]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-with-a-github-app-on-behalf-of-a-user
[refresh]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens
[pat]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
[pat-limits]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens#fine-grained-personal-access-tokens-limitations
[rules-api]: https://docs.github.com/en/rest/repos/rules
[bypass]: https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository#granting-bypass-permissions-for-your-branch-or-tag-ruleset
[codeowners]: https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners
[automerge]: https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/automatically-merging-a-pull-request
[gql]: https://docs.github.com/en/graphql/reference/pulls
[unattributed]: https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets
[sig]: https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification
[bot-sig]: https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification#signature-verification-for-bots
[app-auth]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-as-a-github-app-installation
[create-token]: https://github.com/actions/create-github-app-token
[app-keys]: https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/managing-private-keys-for-github-apps
[app-suspend]: https://docs.github.com/en/apps/maintaining-github-apps/suspending-a-github-app-installation
[app-vis]: https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/making-a-github-app-public-or-private
[app-best]: https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/best-practices-for-creating-a-github-app
[expiry]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/token-expiration-and-revocation
[appeal]: https://docs.github.com/en/site-policy/acceptable-use-policies/github-appeal-and-reinstatement
[tos]: https://docs.github.com/en/site-policy/github-terms/github-terms-of-service
