# Git safety boundary

Whose call each Git operation is, which operations are never an agent's, and
how the owner arms auto-merge and applies the settings it depends on. The
[Claude Code guard](../guard.md#claude-code-guard) enforces the operation
boundaries for Claude Code sessions on this machine, and the `pre-push` hook in
[`.githooks/`](../../.githooks) points here when it refuses something. The
commit rules are in [`git-commit.md`](./git-commit.md).

## Whose call an operation is

| Operation | Whose call |
| --- | --- |
| Reading history, diffs, PRs and CI | The agent's, whenever relevant |
| Committing; pushing a non-default branch; opening a pull request | The agent's, under [the commit rules](./git-commit.md). A pull request opens as a draft ([review loop](../dispatch/review-loop.md#open-it-as-a-draft)). |
| Merging, closing or reopening a pull request | A person's. They name the PR in their own message. |
| Arming auto-merge (`gh pr merge <n> --auto`) | The agent's, but only where the base branch's rules require the code owner's approval: at least one approval, code-owner review, stale approvals dismissed on push, and last-push approval. The guard checks this at the moment of use, for a single `gh pr merge <n> --auto -R owner/repo` command ([Arming auto-merge](#arming-auto-merge)). The owner's Approve still decides the merge. |
| Pushing directly to the default branch | A person's. `pre-push` refuses it. |
| Approving a pull request that contains the agent's own work | Nobody's. Only the owner approves, as the code owner; a reviewer agent comments ([review loop](../dispatch/review-loop.md)). |
| Changing branch protection, rulesets or repository settings | A person's |
| Installing a merged guard on this machine (`bash ~/.Jarvis/scripts/update.sh --agent`) | The agent's, once the person allows it in the permission prompt (Claude Code). The script then installs only what `origin/main` holds ([guard](../guard.md#databases-env-files-and-the-guard-itself)). `bootstrap.sh` and the `apply-*.sh` scripts are a person's. |
| Pushing a tag; publishing, editing or uploading to a GitHub Release | A person's. They name the tag and the commit in their own message. |

Deletions and other destructive operations fall into two classes: those Git or
a backup can undo, which the person allows in a prompt, and those nothing
undoes or that skip a check, which the person runs.

| Recoverable operation | Whose call |
| --- | --- |
| Deleting a local branch or tag: `git branch -d`/`-D`, `git tag -d` | The agent's, once the person allows it in the permission prompt (Claude Code) |
| Removing a clean worktree: `git worktree remove` without `--force`/`-f` (`--f` is `--force` too). Its ignored files go with it and are irreversible: run `git -C <worktree> status --short --ignored` first and name every one | The agent's, once the person allows it in the permission prompt (Claude Code) |
| `git rm` without `-f`/`--force`, `--cached` included | The agent's, once the person allows it in the permission prompt (Claude Code) |
| Removing or rewriting a remote: `git remote remove`/`rm`/`set-url` | The agent's, once the person allows it in the permission prompt (Claude Code) |
| `rm -r` alone on the line, run as `rm`, `/bin/rm` or `/usr/bin/rm` with no assignment or wrapper (`sudo`, `doas`, `env`, `nice`, `time`, `xargs`, `nocorrect`, `-`, `=rm`, …) before it, with none of `<` `>` `(` `)` `!` `{` `}` `\` `$'` `$"` on the line and no word starting with `-` after the first target, whose every target is a literal absolute path, with no zsh glob character, that, symlinks resolved, lies strictly under `$TMPDIR` or the Claude Code scratchpad (`/private/tmp/claude-<uid>/`), each a directory this user owns and only this user can write, not the root itself | The agent's, once the person allows it in the permission prompt (Claude Code) |

| Destructive operation | Whose call |
| --- | --- |
| Force push, `reset --hard`, rewriting pushed history | **Never the agent's**, even when asked |
| Discarding uncommitted work: `git clean`, `stash drop`/`clear`, `worktree remove --force`, `git rm -f`/`--force`, `restore`/`checkout --` | **Never the agent's**, even when asked |
| Deleting a remote branch or tag, a ref through `update-ref -d`, or a GitHub Release | **Never the agent's**, even when asked. `pre-push` refuses it from an agent, and asks a person to type the name in [their own terminal](../git-hooks.md#deleting-a-remote-branch-or-tag); `!` in an agent session is refused too. |
| Deleting files: `rm -r` anywhere else, of a target that is not a literal absolute path, through `xargs` or another wrapper, or beside another command on the line; under `sudo` or `doas`, which is the owner's to run; `find -delete` | **Never the agent's**, even when asked |
| Rewriting a remote URL through `git config`; GitHub API `DELETE`; deleting a repository | **Never the agent's**, even when asked |

Before a recoverable operation, the agent's message states the intent, why it
is needed, what the deletion check found (the target exists and is what it
should be, nothing uses it, the command reaches only what is meant) and anything
to watch for; then the person answers the prompt. Codex and agy cannot ask, so
there a recoverable operation is handled like a "never" one.

For a "never" operation, the agent states the exact command and its target,
and the person runs it.

Skipping the hooks is never the agent's either: `--no-verify` in any
abbreviation, `commit -n`, a one-off `-c core.hooksPath`, or unsetting it.

## Deletions

This holds in every repository, for any deletion, whether the agent runs it or
hands it to the person to run. Which of the two is in
[the tables above](#whose-call-an-operation-is).

Check the command first, and say what the check found:

- each target exists and is what it should be: tracked or not, a file or a
  link, with no uncommitted edit the command would lose;
- nothing still uses it: code, CI, hooks, configuration, or a document that
  links to it;
- the command reaches only what is meant: quoted paths, no stray glob, the
  right repository and branch.

Name any risk before the command. When it removes many files or a whole
directory tree, say so plainly, list or count what goes, and ask the person to
double-check before running it.

When the command needs `sudo`, or cannot be undone, open with a warning line
above the check and the command: **Needs sudo** says what the elevated command
reaches beyond the user's own files; **Irreversible** says what nothing will
bring back. Irreversible means neither Git history nor a backup can recover it:
an untracked or ignored file, a remote branch or tag, a force push, data
outside any repository.

## Asked or refused

The guard asks only where there is something to decide. A command it merely
cannot read (a push whose directory or branch Git cannot look up, an auto-merge
in another form, a `gh api` body it cannot open) is refused with the way to
rewrite it, and the agent sends it again
([guard](../guard.md#asked-or-refused)).

## Arming auto-merge

GitHub merges a pull request armed with `gh pr merge <n> --auto` once its
requirements are met. That is safe to leave to an agent only when the owner's
approval is one of them; with no approval required, or no ruleset at all, the
pull request merges as soon as the checks pass. So the
[guard](../guard.md#claude-code-guard) lets an agent arm auto-merge only after
it has asked GitHub, with the agent's own login, about the pull request's base
branch, and found all of:

- a `pull_request` rule (`repos/{owner}/{repo}/rules/branches/{base}`) with
  `required_approving_review_count` of at least one, `require_code_owner_review`,
  `dismiss_stale_reviews_on_push` and `require_last_push_approval` on;
- that rule's ruleset (`repos/{owner}/{repo}/rulesets/{id}`) says
  `enforcement` is `active` and `current_user_can_bypass` is `never` for the
  agent's login, so the rule is in force and binds the agent (`evaluate`,
  `exempt`, anything else, a missing field or an error is a refusal);
- a CODEOWNERS file on the base branch (`.github/CODEOWNERS`, `CODEOWNERS` or
  `docs/CODEOWNERS`) that `codeowners/errors` reports no errors for, and whose
  content is read (base64, through the contents API) and is exactly one rule,
  `*` followed by one or more GitHub users, none of them the agent's own login
  (`gh api user`). A path rule, a second rule, a section header, a team, an email,
  no owner or the agent among the owners is a refusal that names the line: any of
  them leaves paths unowned or lets an approval count that is not the owner's.

On any error, timeout, unreadable answer or missing piece the guard does not let
the command through: it asks the owner (Codex and agy refuse), and names what
failed. Until the pull request that adds `.github/CODEOWNERS` has
merged, `--auto` is not let through on a repository, which is the intended order.

**It comes after the pull request is ready.** A draft cannot be merged, so an
agent arms auto-merge only once it has marked its draft ready, or has removed
its `draft` label
([review loop](../dispatch/review-loop.md#how-it-ends)).

**The form is exact.** The accepted forms are the whole command, nothing around
it:

- `gh pr merge <n> --auto -R owner/repo`, with at most one of `--squash`,
  `--merge` or `--rebase`;
- `gh pr merge <n> --disable-auto`, with `-R owner/repo` if wanted (it reduces
  what merges, so it asks GitHub nothing).

`<n>` is a pull request number, or a `https://github.com/<owner>/<repo>/pull/<n>`
URL in place of both `<n>` and `-R`. `--auto` always names its repository: `-R`
beats `GH_REPO`, `GIT_DIR`, `gh repo set-default` and the remotes, so the
guard cannot be pointed at one repository while `gh` acts on another, and it
refuses while `GH_REPO`, `GH_HOST`, `GH_TOKEN` or `GITHUB_TOKEN` (or an enterprise
token) is set in its environment, because the merge would act on, or as, something other than
what was checked (with one of these set, the guard asks). The checks run in the environment the merge will use: the identity
record's `GH_CONFIG_DIR` only when the identity is applied (the marker with a record the
environment matches in Claude Code, a verified record in Codex), else the process's own. The command is refused, with the
single command to send instead, if it has anything else: another command (`;`, `&&`, `||`, a pipe, a
subshell or substitution), an assignment, a wrapper (`env`, `xargs`, `command`,
`find -exec`), a path to `gh`, a function or alias, quoting, or any other flag.
A direct merge, `--admin`, `--delete-branch` and the GraphQL merge mutations
stay a person's too.

Retargeting a pull request (`gh pr edit --base`/`-B`, a `gh api` write to
`pulls/{n}` with a `base` field, or the GraphQL `updatePullRequest` with `baseRefName`) is a merge checkpoint as well: GitHub keeps auto-merge enabled for
a writer, so it would follow the pull request to a branch whose rules the guard
never checked. The same holds however `gh` is given the request: a short option with
its value attached (`-fbase=dev`, `-fquery=…`), an `--input` body (read as JSON and
decoded, so `"b\u0061se"` and `\u006dergePullRequest` count; a body that is not JSON, or
cannot be read, is refused on `graphql` and on `pulls/{n}` and `issues/{n}`
writes, and one that cannot be read on any other write too; a body file only too large
to check, 256 KB or more, is asked), or a percent-encoded path (`pulls/%31%32` is `pulls/12`). That applies to the
API merge, close, approve and release checkpoints as well, and an option's value
(`--preview nebula`, `--template -f`) is never taken for the endpoint or for an option.

The owner applies these settings, from their own terminal with their own login,
not from an agent session:

- On the default branch's ruleset, the `pull_request` rule with the four fields above.
  The ruleset is the file [`.github/rulesets/main.json`](../../.github/rulesets/main.json);
  [Applying the ruleset and settings](#applying-the-ruleset-and-settings) applies it.
- [`.github/CODEOWNERS`](../../.github/CODEOWNERS) with `* @ShenYo`, so the code-owner
  review that counts is the owner's, not that of an App that approves.
- `allow_auto_merge` on, or there is nothing to arm, and `delete_branch_on_merge`
  on, since the agent never passes `--delete-branch`. Set them with the
  second command below.
- A bypass actor for the repository admin role, in `pull_request` mode, so the
  owner can still merge by hand. The agent's own account must never be one, and
  the guard checks that through `current_user_can_bypass`. With the identity
  switch off, the agent's `gh` may be the owner's admin login; the check then
  refuses, which is correct.

### Applying the ruleset and settings

Run these from the repository's root, in your own terminal with your own admin
login, never from an agent session. In a fork, first replace `* @ShenYo` in
[`.github/CODEOWNERS`](../../.github/CODEOWNERS) and enable GitHub Actions; the
required checks' `integration_id` 15368 is GitHub Actions.

```sh
gh api --method POST repos/OWNER/REPO/rulesets --input .github/rulesets/main.json
gh api --method PATCH repos/OWNER/REPO -F allow_auto_merge=true -F delete_branch_on_merge=true
```

POST adds a new ruleset every time it runs, so run it once. If
`gh api repos/OWNER/REPO/rulesets` already lists a ruleset for the default
branch, replace that one by its ID instead, its `bypass_actors` included:

```sh
gh api --method PUT repos/OWNER/REPO/rulesets/ID --input .github/rulesets/main.json
```

The file's `bypass_actors` entry is the admin role in `pull_request` mode.

Release tags have a ruleset of their own,
[`.github/rulesets/release-tags.json`](../../.github/rulesets/release-tags.json):
it blocks moving and deleting a `v*` tag, and leaves creating one free. Run the
first command once; the second lists the rulesets with their IDs, and the third
reads this one back:

```sh
gh api --method POST repos/OWNER/REPO/rulesets --input .github/rulesets/release-tags.json
gh api repos/OWNER/REPO/rulesets
gh api repos/OWNER/REPO/rulesets/ID
```

A wrong tag then needs a new version, or the owner's bypass (the admin role, in
`always` mode).

## Limits

`core.hooksPath` is per-clone configuration that a clone does not carry, so a
fresh clone runs no hook until it is set again:

```sh
git config core.hooksPath .githooks
```

The hooks and the guard catch the ordinary spelling of a mistake. They are not
a security boundary against someone using the same credentials on purpose.
The server-side ruleset is the part that holds when they are skipped.
