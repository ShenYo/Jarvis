# Keeping a machine current

**English** · [繁體中文](./keep-machine-current.zh-TW.md)

> **中文摘要**：Jarvis 更新之後，讓每一台已經導入的機器跟上最新狀態。先找出符合你狀況的情境，再照該情境的步驟做，每一步都附有檢查方式。
>
> guard 是複製進去的，不是 symlink，所以每次更新都要重跑 apply 腳本。Codex 只在 hook 定義改變時才需要重新信任。這台機器的身分設定檔 `config-local` 不會被更新動到。

Use this on a machine that already went through
[Setting up a new machine](./setup-new-machine.md). Find the situation that
matches, and follow its steps. Run every command in a normal terminal, not with
`!` inside Claude Code or Codex.

Some of what Jarvis installs is a link and follows `~/.Jarvis` by itself: the
personal instructions and every Skill. The rest is copied or merged in, and stays
as it was until you re-run its script: the Claude Code, Codex, and agy guards,
and the statusline scripts and settings. The agent
identity's config file, `~/.Jarvis/config-local/agent-identity`, belongs to
this machine. No update touches it.

## Which situation are you in?

| Situation | Go to |
| --- | --- |
| Jarvis's `main` has moved: a pull request merged, or a release was cut | [A. Routine update](#a-routine-update) |
| The release notes name a step for this machine | [B. A release asks for a step](#b-a-release-asks-for-a-step) |
| `--check` or `--trust` reports a problem after an update | [C. A check fails after an update](#c-a-check-fails-after-an-update) |
| A Skill was added or removed | [D. A Skill was added or removed](#d-a-skill-was-added-or-removed) |
| You are not sure whether this machine is current | [E. Is this machine current?](#e-is-this-machine-current) |
| GitHub suspended the agents' machine account, or restored it | [F. The machine account is suspended or restored](#f-the-machine-account-is-suspended-or-restored) |

## A. Routine update

Do this on each machine after Jarvis's `main` moves. Every step is safe to
repeat.

The short way: `bash ~/.Jarvis/scripts/update.sh` pulls, applies only what is
out of date and runs `doctor.sh`. It stops at a step only you can do, such as
trusting the Codex hook. Run it in your own terminal, or
let `/jarvis-update` run it in Claude Code once you allow it in the permission
prompt, which you can answer from the Claude app on your phone. From an agent it
installs only what `origin/main` holds. In Codex, `/jarvis-update` asks you to
run it. Then do steps 5 and 6 below. The steps one by one:

1. Update the clone:

   ```sh
   git -C ~/.Jarvis switch main
   git -C ~/.Jarvis pull --ff-only
   ```

   Check: `git -C ~/.Jarvis status -sb` shows `## main...origin/main` with
   nothing ahead or behind. If `pull --ff-only` refuses, this clone has local
   commits or edits. Look at them before you do anything else.
2. Re-run the bridge:

   ```sh
   ~/.Jarvis/sync-personal-skills.sh
   ```

   Check: the last line starts `checks passed:`.
3. Re-run the guard and statusline scripts. They copy the current guards and
   statusline in, and keep the agent-identity switch and unrelated settings as they are:

   ```sh
   bash ~/.Jarvis/scripts/apply-claude-guard.sh
   bash ~/.Jarvis/scripts/apply-codex-guard.sh
   bash ~/.Jarvis/scripts/apply-agy-guard.sh   # when ~/.gemini/config exists
   bash ~/.Jarvis/scripts/apply-statusline.sh
   ```

   Check: the last line of the Codex run is
   `trust: OK - Codex trusts the Jarvis guard entry …`. If it says
   `UNTRUSTED` or `DISABLED`, the hook's definition changed: go to
   [C](#c-a-check-fails-after-an-update).
4. Check the agent identity, for both runtimes:

   ```sh
   bash ~/.Jarvis/scripts/apply-agent-identity.sh --check
   bash ~/.Jarvis/scripts/apply-agent-identity.sh --check --codex
   ```

   Check: both print `state: applied`. If the switch is on, both also print
   `agent-identity switch: Claude Code on, Codex on`. `bash ~/.Jarvis/scripts/doctor.sh`
   runs these two and the other checks in one go and repairs nothing; it counts
   an identity as `ok` only when `state:` is `applied`.
5. Start a new Claude Code session, and restart Codex, so both load the new
   guard.
6. Read what changed. Open [`CHANGELOG.md`](../CHANGELOG.md), which links the file for
   each major version, and read every entry newer than the version this machine was on. If any entry says what to
   do on this machine, go to [B](#b-a-release-asks-for-a-step).

## B. A release asks for a step

Each MINOR or MAJOR entry in the changelog (linked from [`CHANGELOG.md`](../CHANGELOG.md)) ends with what
the owner must do on this machine. Do steps 1–4 of [A](#a-routine-update)
first, then the entry's own steps, in release order, oldest first. Typical
ones:

- **Re-run an apply script.** This is already covered by A.
- **Trust the Codex hook again in `/hooks`.** It is needed only when the hook's
  definition changed. `bash ~/.Jarvis/scripts/apply-codex-guard.sh --trust`
  tells you whether it changed.
- **Turn something on.** For example `--require`. Follow the linked document,
  such as [Turning the switch on](./guard.md#turning-the-switch-on).

Check: run steps 3 and 4 of A again. Every check is clean.

## C. A check fails after an update

| What you see | What to do |
| --- | --- |
| `trust: UNTRUSTED` or `DISABLED` from `apply-codex-guard.sh` | Open Codex, run `/hooks`, select **Codex guard: checking the command**, and trust it, or enable it for `DISABLED`. Then `bash ~/.Jarvis/scripts/apply-codex-guard.sh --trust` prints `trust: OK`. Until then Codex skips the guard. |
| `MISSING`, `WRONG` or `CONFLICT` from `apply-agent-identity.sh --check` | Do what its `fix:` line says, and follow its `Next:` line. Then run `--check` again. Details are in [Agent identity](./agent-identity.md). |
| `state: ready`, not `applied` | The identity needs writing again, for example after a new key was added. Run `bash ~/.Jarvis/scripts/apply-agent-identity.sh`, or the same with `--codex`. |
| `sync-personal-skills.sh` exits non-zero | Read its message. [Maintenance](./maintenance.md) has the recovery steps, among them [Recover a `~/.agents` conflict](./maintenance.md#recover-a-agents-conflict). |
| The guard refuses every GitHub write after the update | The switch is on and this runtime's identity is not applied. Fix the identity using the check output above. To turn the switch off meanwhile, run `bash ~/.Jarvis/scripts/apply-agent-identity.sh --unrequire`. |

## D. A Skill was added or removed

Skills are links. A change to a Skill's own content reaches every machine with
`git pull` alone. Adding or removing a Skill changes the set of links, so run
steps 1 and 2 of [A](#a-routine-update): `git pull --ff-only`, then
`sync-personal-skills.sh`. Then start a new session so the runtimes see the
new set.

Check: the bridge prints `checks passed:`. The new Skill exists as
`~/.claude/skills/<name>`, and as `~/.codex/skills/<name>` when Codex is
installed. A removed one is gone from both.

## E. Is this machine current?

```sh
git -C ~/.Jarvis fetch -q && git -C ~/.Jarvis status -sb | head -1
git -C ~/.Jarvis describe --tags --abbrev=0
bash ~/.Jarvis/scripts/doctor.sh
```

This machine is current when all three hold:

- the first line shows no `behind`;
- the tag is the newest on [Releases](https://github.com/ShenYo/Jarvis/releases);
- `doctor.sh` exits 0, which means it printed no `PROBLEM` and no `ERROR` line.
  It runs each guard's `--check` command, the bridge check and the identity
  checks, and repairs nothing (the identity check's SSH probe may add
  `github.com` to `~/.ssh/known_hosts` once). Exit 0 still allows `UNVERIFIED`
  lines: read each one. `codex-guard` `UNVERIFIED` means Codex's trust could not
  be read: `python3` on `PATH` has no `tomllib` module. An `identity-codex` `UNVERIFIED` means either the
  same missing `tomllib` (the identity in `config.toml` went unchecked), or
  warnings that say something was not checked, such as unreadable rulesets or an
  unreachable network; an `identity` `UNVERIFIED` is the second kind. In every case
  give `python3` the `tomllib` module, or settle the warnings, and run it again.
  A switch that is on in one runtime and off in the other, or a stale switch
  record, is a `PROBLEM`, not `UNVERIFIED`. The `live-callback` line is always
  `UNVERIFIED`, and only a probe in a new session settles it. A `dup-skills` or
  `dup-codex` `UNVERIFIED` lists each Skill name offered by more than one provider
  (personal Skills, enabled plugins, Skills Anthropic syncs; Codex's `.system`
  Skills): two descriptions of one name cost context and let the wrong copy
  trigger. Keep one: disable the plugin or bundle, or remove the vendored Skill
  (a reviewed Git change, see [Remove](./maintenance.md#remove)) and rerun
  `sync-personal-skills.sh` (a normal run prunes owned dangling bridge links
  into `.agents/skills/`, while `--check` only reports them); never edit a
  vendored Skill. The check reads only
  what is on disk and does not read project Skills, plugins enabled in a project's
  own settings, or Codex plugin Skills under `~/.codex/plugins`. It counts every
  file on disk: turning off a synced plugin or bundle may leave its files there, so
  the line may not clear; read it as known. If `settings.json` or
  `installed_plugins.json` is not JSON (or `jq` is missing), the line is
  `UNVERIFIED` and says plugin Skills went unchecked. A `dup-agy` `UNVERIFIED`
  lists Skill names agy gets both natively from `~/.agents/skills/` and from
  `~/.gemini/config/skills/` or `~/.gemini/config/plugins/*/skills/`. agy needs
  no Skill bridge, so keep one copy (remove the extra link or plugin), or read a known
  overlap, such as Orca's links, as known.

Otherwise do [A](#a-routine-update).

## F. The machine account is suspended or restored

While GitHub suspends the agents' machine account, agents act as this
machine's operator instead: the account this machine's own `gh` login and SSH
key belong to. No login is written down here, because each machine has its
own operator. Find it in a normal terminal with `gh api user -q .login`.

You know the account is suspended when an agent's `gh api user` answers
`HTTP 403` with "Your account was suspended", and the pull requests it opened
answer `404`. You know it is back when
`bash ~/.Jarvis/scripts/apply-agent-identity.sh --check` passes: SSH answers
`Hi <login>!` and `gh` is logged in as the `login` of the identity config.

### What keeps working

| While the account is suspended | State | Who acts instead |
| --- | --- | --- |
| Editing, tests, local commits | Works | |
| The Git hooks and the guard | Work: they run on this machine and need no account | |
| Agents and subagents, fresh reviewers included | Work | |
| Reading GitHub, in a session that has not switched | Fails with `403` | The operator's account, after the switch below |
| Pushing, opening a pull request, writing to an issue | Fails as the agent. With `--require` on and the identity removed, the guard refuses it | The operator's account, after the switch below |
| Pull requests the account opened | Answer `404` until it is restored | An agent opens a new one from the same branch |
| Review comments and the closing comment | Not posted | The agent writes them into the pull request's description |
| Arming auto-merge | Refused: the check needs a login that cannot bypass the ruleset | The owner merges by hand |
| Approving | GitHub refuses the author's own approval | The owner merges as the ruleset's bypass actor. In a repository someone else owns, another code owner approves |
| [Appealing the suspension](https://docs.github.com/en/site-policy/acceptable-use-policies/github-appeal-and-reinstatement) | Possible for six months | The owner, signed in as the machine account, or through GitHub Support when it cannot sign in |

### Switch to the operator's account

On every machine with the identity applied:

```sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unrequire
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply --codex
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply --agy
```

1. Leave out the `--agy` line if the identity was never applied to agy. Turn the
   switch off first: with it on and no identity applied, the guard refuses every
   GitHub write.
2. The switch changes the Codex hook's command, so trust the guard again in
   Codex `/hooks` ([C](#c-a-check-fails-after-an-update)).
3. Start new Claude Code, Codex and agy sessions. A running session keeps the
   agent's environment, and so does every background session until the
   background daemon restarts ([Agent identity](./agent-identity.md#what-a-run-writes)).
4. Check, in a new session: `gh api user -q .login` prints the operator's
   login, the same as in a normal terminal, and `git var GIT_AUTHOR_IDENT`
   names the operator.
5. Tell each session that the machine account is suspended. Reviews then follow
   the review loop's section
   [When nothing can be posted as the agent](./dispatch/review-loop.md#when-nothing-can-be-posted-as-the-agent).
   No file has to change first.

### Switch back to the machine account

On every machine, once `--check` passes:

```sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh --codex
bash ~/.Jarvis/scripts/apply-agent-identity.sh --agy
bash ~/.Jarvis/scripts/apply-agent-identity.sh --require
```

1. Skip `--agy` if the identity was not applied to agy before the suspension, and
   `--codex` if Codex was never unapplied; `--check --codex` reports
   `state: applied` then.
2. Trust the guard again in Codex `/hooks`, as in step 2 above. `--require`
   refuses while Codex does not trust the guard, so trust it first if
   `--check --codex` reports `UNTRUSTED`, and again after `--require`.
3. Start new sessions, as in step 3 above.
4. Check, in a new session: `gh api user -q .login` prints the identity
   config's `login`, while a normal terminal still prints the operator's.
   `--check --codex` reports `agent-identity switch: Claude Code on, Codex on`.
5. Tell each session that the account is back. A pull request opened under the
   operator's account keeps that author and is finished the way it was started.
   Look for notes about the suspension in the agents' memory of each project
   (`~/.claude/projects/*/memory/`), and remove them.
