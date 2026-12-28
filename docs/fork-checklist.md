# Forking Jarvis

> **中文摘要**：這份清單給 fork Jarvis 的人：三個採用階段各加了什麼、clone 到 `~/.Jarvis`、
> 把 CODEOWNERS 換成自己、先發佈修改再套用 ruleset（記得啟用 Actions）、換掉
> `.agents/instructions.personal.md` 與 model table、哪些指向 owner 的地方仍在作用必須改、哪些是歷史紀錄可以留著，
> 以及 fork 不會得到 owner 的 machine account 與 GitHub 設定。fork 是一次性的快照，
> 不保證 upstream 日後能乾淨地 merge 進來。

Jarvis is built for one person's machine, and the repository reads that way. A
fork is a one-time snapshot: nothing here promises that upstream will merge
cleanly into it later. This page lists what a fork has to change, what it can
leave, and what it does not get.

Adoption has three stages, each optional after the one before
([setup guide](./setup-new-machine.md)):

- **Stage 1, instructions and Skills:** clone and bridge. You can stop here.
- **Stage 2, the guard:** refuses destructive Git and file operations. Skip it
  if you do not want it.
- **Stage 3, identity:** a GitHub account of your own for the agents. Optional,
  and last.

## 1. Clone to `~/.Jarvis`

The path is fixed: `sync-personal-skills.sh` sets
`CANONICAL="$HOME/.Jarvis/.agents/skills"`. Clone your fork to `~/.Jarvis`, not
to another directory, and replace the upstream URL in the clone command of the
[setup guide](./setup-new-machine.md#2-clone-jarvis) with your fork's.

## 2. Replace the owner in CODEOWNERS

[`.github/CODEOWNERS`](../.github/CODEOWNERS) holds one rule, `* @ShenYo`.
Replace the login with yours. Until you do, the code-owner rule cannot be
satisfied in your fork, and the guard refuses to arm auto-merge (see
[Arming auto-merge](./git-guideline/safety-boundary.md#arming-auto-merge) in
`docs/git-guideline/safety-boundary.md`: it requires a CODEOWNERS file that GitHub reports no errors for).

The file is only half of it. A fork does not inherit repository settings. The
authority is the list headed "The owner applies these settings" in
[`docs/git-guideline/safety-boundary.md`](./git-guideline/safety-boundary.md);
recreate it in your own repository. That list covers four fields of the `pull_request` rule, the ones auto-merge depends on. The
ruleset on `main` upstream has four rules:

- `pull_request`: one approval, code-owner review, approval of the most recent
  push, stale approvals dismissed on push, required review-thread resolution,
  and an extra approval for unattributed changes;
- `required_status_checks`: `tests`, `skills` and `gitleaks`;
- `deletion` and `non_fast_forward`.

The ruleset is the file [`.github/rulesets/main.json`](../.github/rulesets/main.json).
The commands that apply it, the repository settings (`allow_auto_merge`,
`delete_branch_on_merge`) and how to update an existing ruleset are in
[Applying the ruleset and settings](./git-guideline/safety-boundary.md#applying-the-ruleset-and-settings)
in `docs/git-guideline/safety-boundary.md`. Apply it after you have published
your edits, not now ([Publish your edits](#publish-your-edits-then-apply-the-ruleset)).

Enable GitHub Actions on your fork, or the required checks never report and
nothing can merge.

## 3. Replace the personal instructions and the model table

Every session, wherever it starts, loads `.agents/AGENTS.md`: the bridge links
it as `~/.claude/CLAUDE.md` (Claude Code), `~/.codex/AGENTS.md` (Codex) and
`~/.gemini/config/AGENTS.md` (agy). Left as it is, a fork loads the owner's
taste as its own rules. The file is built from two others:

| File | Holds | A fork |
| --- | --- | --- |
| [`.agents/instructions.personal.md`](../.agents/instructions.personal.md) | The owner's: the reply language, with technical terms kept in English; documents in English opened by a Traditional Chinese summary; the vault, its path, the preferences read from it, and when to read and write it; when to use Orca | Replaces it |
| [`.agents/instructions.generic.md`](../.agents/instructions.generic.md) | Written rules win over auto memory; each note has one home; naming the repository a command runs in; handing work to cheaper models and the review loop; the five coding rules; claiming a change with a draft pull request; session notes and handoffs; deletions the user runs; Git in a repository without its own rules | Can leave it as upstream has it |

### Set it

1. Write your own rules into `.agents/instructions.personal.md`, over the
   owner's.
   Start with the default language. "Reply in the user's language" answers in
   whatever language you write, and says "reply in English, the default" for
   when you have written nothing yet: name your own language there.
2. Build, then commit the two files that changed:

   ```sh
   cd ~/.Jarvis
   bash scripts/build-instructions.sh
   git add .agents/instructions.personal.md .agents/AGENTS.md
   git commit -m "docs: use my own preferences" -m "Replaces the upstream owner's preferences with mine."
   ```

   Never edit `.agents/AGENTS.md` itself. `pre-commit` (once
   [set](./setup-new-machine.md)) and CI refuse it when it does not match the
   two sources; `bash scripts/build-instructions.sh --check` says the same at
   any time.
3. Check the link in each CLI you use: Claude Code, Codex and agy, in this
   order. Each command prints a path that ends in `.agents/AGENTS.md`; if one
   does not, run
   `bash ~/.Jarvis/sync-personal-skills.sh`:

   ```sh
   readlink ~/.claude/CLAUDE.md
   readlink ~/.codex/AGENTS.md
   readlink ~/.gemini/config/AGENTS.md
   ```

4. Start a **new** session in each CLI, since a running one may still hold the
   old text, and ask it: "Quote the headings under The owner's preferences in
   your personal instructions." It should name yours. In Claude Code, `/memory`
   also lists the instruction files the session loaded.
5. Put your own models in the table in section 2 of
   [`dispatch/model-routing.md`](./dispatch/model-routing.md#2-tier--model),
   marked `PERSONAL`. Keep the four tiers, the three CLI columns, also of a CLI
   you do not use, and the two `routing-table` marker lines. Then run `python3 scripts/check-model-routing.py`: exit 1 means a row
   needs an edit.

### An example to copy

Replies and documents in French, no vault and no Orca. This is the whole
`.agents/instructions.personal.md`:

````markdown
## The owner's preferences

<!-- Responsibility: the owner's taste and tools. A fork replaces this file. -->

### Reply and write in French

Reply in French, and write documents in French. Keep technical terms, such as
API, pull request, commit and hook, in English. Commit messages, pull request
bodies and code comments follow the language the repository already uses.
````

Built in a temporary copy, it gives an output that mentions neither the vault,
Orca nor Chinese.

### Leaving a rule out

A personal file may leave any rule out; it only has to hold some text, because
an empty one fails the build. What then holds:

| Left out | What holds |
| --- | --- |
| Reply language | Each CLI's own behaviour |
| Document language and summary | A repository's own convention, else the agent's choice |
| The vault | No preferences are read from one, and a long-term note useful only to you goes to auto memory, as the generic file says |
| Orca | Split or parallel work goes to subagents, as the generic file says |

### Taking later updates from upstream

Your changes to `instructions.personal.md` and upstream's to
`instructions.generic.md` do not overlap, so the generic file merges by itself.
The other two can conflict. Keep your own personal file, and build the output
again instead of resolving it by hand. Once, name the upstream:

```sh
git -C ~/.Jarvis remote add upstream https://github.com/ShenYo/Jarvis
```

Then, for each update:

```sh
cd ~/.Jarvis
git fetch upstream
git merge --no-ff --no-commit upstream/main
git show HEAD:.agents/instructions.personal.md > .agents/instructions.personal.md
git status
```

Resolve every file `git status` lists as unmerged, except
`.agents/instructions.personal.md` and `.agents/AGENTS.md`, and stage each one
by name. `git add .agents` would mark a conflict nobody resolved as resolved.
Do this before the build, which would copy conflict markers in
`instructions.generic.md` into the output. Then:

```sh
bash scripts/build-instructions.sh
git add .agents/instructions.personal.md .agents/AGENTS.md
git commit
```

The pre-push hook refuses a push of `main`. Publish the update from a branch,
with a merge commit, as in
[Publish your edits](#publish-your-edits-then-apply-the-ruleset).

A fork made before the two sources existed has no personal file of its own the
first time, so leave out the `git show` line. Move your own edits from your old
file, which `git show HEAD:.agents/AGENTS.md` prints, into
`.agents/instructions.personal.md`, then go on from `git status`.

Run all of it even when the merge reports no conflict: Git may join the two
outputs or the two personal files into something you never wrote, and a merge
that commits by itself does not run `pre-commit`. Tried in temporary
repositories, with a fork that had replaced the personal file and an upstream
that then changed both sources: the generic file merged by itself, the personal
file and the output conflicted, and the steps above kept the fork's preferences,
took upstream's generic change and passed `--check`.

Read what upstream changed in its personal file, in case you want some of it:
`git log -p HEAD..upstream/main -- .agents/instructions.personal.md`, before the
merge.

### What the personal file does not reach

- The documents already in the repository keep their Traditional Chinese
  summaries, and the Chinese README and guides stay.
- The documents behind the generic pointers still describe the owner's tools:
  [`session-notes.md`](./session-notes.md) the vault, and
  [`dispatch/`](./dispatch/policy.md) and the setup guides Orca.
- The model table in
  [`dispatch/model-routing.md`](./dispatch/model-routing.md) is the owner's
  too. It carries a `PERSONAL` marker: replace it there (step 5 of
  [Set it](#set-it)).
- The template in the
  [`session-notes-sync` Skill](../.agents/skills/session-notes-sync/SKILL.md)
  puts a `> **中文摘要**：` line in each session-notes file, whatever language you
  chose. Change that line there.
- `CODEOWNERS` and the GitHub settings (section 2).
- The guard and the Git hooks have no switches, by decision. If you change a
  rule that [`docs/git.md`](./git.md) or a hook also states, change them
  together.

## 4. Owner references: change the live ones, leave the history

The owner's login appears in many files. Run `git grep -n ShenYo` and sort the
hits. None is in `scripts/` or `.githooks/`.

Live references, which a fork must change or its agents keep acting on
upstream:

- [`.github/CODEOWNERS`](../.github/CODEOWNERS), section 2.
- [`AGENTS.md`](../AGENTS.md), whose paragraph on the macOS job gives agents
  `gh run cancel` and `gh workflow run` with `-R ShenYo/Jarvis`.
- The clone URL in the [setup guide](./setup-new-machine.md#2-clone-jarvis)
  and in the Quick start of the [README](../README.md#quick-start), and in
  the zh-TW twin of each.
- [`docs/dispatch/review-loop.md`](./dispatch/review-loop.md), where the owner
  "approves as **ShenYo** in a browser signed in as ShenYo", and which links
  upstream's issues. Every pull request an agent opens is told to follow it.
- [`docs/dispatch/codex-pending-action-items.md`](./dispatch/codex-pending-action-items.md),
  which gives Codex commands that name the upstream repository.
- The upstream Releases link in
  [`docs/keep-machine-current.md`](./keep-machine-current.md) and its zh-TW
  twin, which checks your tag against upstream's.
- [`docs/git-guideline/safety-boundary.md`](./git-guideline/safety-boundary.md),
  which names the owner in its CODEOWNERS setting.
- [`docs/if-the-owner-cannot.md`](./if-the-owner-cannot.md), whose takeover
  steps check access with `gh api repos/ShenYo/Jarvis`, and the same for
  `ShenYo/Friday`.

History, which records what happened upstream and can stay:
[`docs/history.md`](./history.md), the changelog, the Codex evidence in
`docs/dispatch/codex-verification.md`, and `tests/`. Links to upstream's issues, pull requests and
commits elsewhere are references, not instructions, and can stay too. The
`LICENSE` holds the upstream copyright line.

### Publish your edits, then apply the ruleset

Publish before you apply the ruleset (section 2). The code-owner rule reads
`CODEOWNERS` from `main`, and until your pull request is merged, that file
names the upstream owner.

The push goes over https, so sign in first: `gh auth login`, then
`gh auth setup-git`. An SSH remote of your own works too. Applying the ruleset
needs `gh` in any case.

The pre-push hook refuses a push of `main`, so use a branch and a pull request.
In your own terminal, add each file you changed by name. `git status` lists
them; the two in the `git add` line are only the start:

```sh
cd ~/.Jarvis
git switch -c my-fork-settings
git status
git add .github/CODEOWNERS AGENTS.md
git commit -m "chore: make this fork my own" -m "Point the owner references and personal settings at me."
git push -u origin my-fork-settings
gh pr create -R YOU/Jarvis --base main --head my-fork-settings --title "chore: make this fork my own" --body "My own settings for this fork."
```

Replace `YOU` with your login. Keep `-R`: in a fork, `gh` can open the pull
request against upstream. Without `gh`, open it on GitHub and set the base
repository to your fork. Merge it yourself in the browser with **Create a merge
commit**, so that your local `main`, with the commit from section 3, can
fast-forward:

```sh
git switch main
git pull --ff-only
```

Now [apply the ruleset](./git-guideline/safety-boundary.md#applying-the-ruleset-and-settings).
From then on a pull request needs an approval, and GitHub does not let you
approve your own. You can still merge it by hand as the repository admin, the ruleset's bypass actor
([section 5](#5-what-a-fork-does-not-get)).

## 5. What a fork does not get

- **The owner's machine account.** It is a GitHub account that only the owner
  controls. The [agent identity](./agent-identity.md) is optional and is the
  last adoption stage; if you want it, create your own machine account
  ([how](./agent-identity.md#creating-the-machine-account)). Stages 1 and 2
  install and work without one, but the pull request review loop posts its
  comments as the machine account: before it posts, it checks `gh api user`
  against `$JARVIS_AGENT_IDENTITY`, and when they differ or the check fails it
  stops, posts nothing, and tells the owner
  ([review-loop.md](./dispatch/review-loop.md#never-as-the-owner)). Without a
  machine account the loop therefore posts nothing on an agent-opened pull
  request. Once you tell your sessions that there is none, the result goes into
  the description instead; if none of your machines has one, you can say it
  once, in your fork's personal instructions
  ([how](./dispatch/review-loop.md#when-nothing-can-be-posted-as-the-agent)).
  The agents' pull requests are then your own: GitHub does not let an
  author approve their own pull request, so a recreated code-owner rule is met
  only when you merge as the admin bypass actor, and the guard never arms
  auto-merge for your login.
- **The owner's GitHub settings:** the ruleset and the required checks
  on `main`. Recreate what you want (section 2).
- **Support promises.** See the audience and support statement in the
  [README](../README.md).

## 6. Leaving

`scripts/uninstall.sh` removes what the installers added and nothing else, as a dry run first.
What it removes and what stays for you to do by hand: [Uninstalling Jarvis](./uninstall.md).
